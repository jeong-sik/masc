(* RFC keeper-checkpoint-cost-follows-what-a-turn-touches §4 S3f: a turn reads
   its saved history back to where its requests start, not whole. A closed-turn
   boundary that cannot start a tail gives way to an earlier one, what a turn
   takes from the tail is what the whole history gives, and what the tail
   cannot give reads the whole history. *)

open Alcotest
open Masc
module T = Agent_core.Types
module Window = Runtime_model_input_tail_window
module Store = Keeper_checkpoint_store
module History = Keeper_turn_history
module Reach = Keeper_history_reach
module Start = Keeper_turn_start
module Continued = Keeper_continued_history
module Repetition = Keeper_repetition_snapshot
module Ledger = Keeper_model_input_ledger
module Host = Keeper_official_client_host
module Front = Model_input_front.Stored

let () = Server_startup_state.mark_state_ready ()
let keeper_name = "turn-start-tail"
let trace_id = "trace-" ^ keeper_name
let runtime_id = "fixture.turn-start-model"
let unwrap = function Ok value -> value | Error detail -> fail detail

let message ?turn role content : T.message =
  { origin = T.Conversation
  ; role
  ; content
  ; name = None
  ; tool_call_id = None
  ; metadata =
      Option.fold turn ~none:[] ~some:(fun turn ->
        [ Keeper_turn_ref_metadata.canonical_key, `String (Printf.sprintf "%s#%d" trace_id turn) ])
  }
;;

let asks ?turn text = message ?turn T.User [ T.Text text ]
let says text = message T.Assistant [ T.Text text ]

let calls ids =
  message T.Assistant
    (List.map (fun id -> T.ToolUse { id; name = "masc_probe"; input = `Assoc [] }) ids)
;;

let answers id =
  { (message
       T.Tool
       [ T.ToolResult
           { tool_use_id = id
           ; content = "ok"
           ; outcome = T.Tool_succeeded
           ; json = None
           ; content_blocks = None
           }
       ])
    with
    tool_call_id = Some id
  }
;;

let body (message : T.message) =
  List.map
    (function
      | T.Text text -> text
      | T.ToolUse { id; _ } -> "calls " ^ id
      | T.ToolResult { tool_use_id; _ } -> "answers " ^ tool_use_id
      | T.Thinking _ | T.RedactedThinking _ | T.ReasoningDetails _ | T.ToolReference _ | T.Image _
      | T.Document _ | T.Audio _ -> fail "a fixture message holds text, a call or a result")
    message.content
  |> String.concat ", "
;;

let bodies = List.map body

let save_turns ~session_dir messages ends =
  Closed_turns_fixture.save ~keeper_name ~session_dir ~session_id:trace_id messages ends
;;

let with_files f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let previous_fs = Fs_compat.get_fs_opt () in
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Masc_test_deps.setup_test_workspace () in
  Eio.Switch.on_release sw (fun () ->
    Masc_test_deps.cleanup_test_workspace base_path;
    match previous_fs with
    | Some fs -> Fs_compat.set_fs fs
    | None -> Fs_compat.clear_fs ());
  f ~sw ~base_path
;;

(* --- the boundary a tail starts at ------------------------------------- *)

type read_back =
  { label : string
  ; messages : T.message list
  ; ends : int list
  ; from : int
  ; first_message : int  (** 0 for the whole history. *)
  }

(* Four turns of a question and its answer: messages 0 and 1, 2 and 3, and so
   on. A turn of [unnamed] has a question that names no turn. *)
let four_turns ?(unnamed = []) () =
  List.concat_map
    (fun turn ->
       let text = Printf.sprintf "question %d" turn in
       [ (if List.mem turn unnamed then asks text else asks ~turn text)
       ; says (Printf.sprintf "answer %d" turn)
       ])
    [ 1; 2; 3; 4 ]
;;

let every_two = [ 2; 4; 6; 8 ]

let read_backs =
  [ { label = "the closed turn before the message starts it"
    ; messages = four_turns ()
    ; ends = every_two
    ; from = 5
    ; first_message = 4
    }
  ; { label = "past the closed messages the last closed turn is still read"
    ; messages = four_turns ()
    ; ends = every_two
    ; from = 8
    ; first_message = 6
    }
  ; { label = "before the first turn's end it is the whole history"
    ; messages = four_turns ()
    ; ends = every_two
    ; from = 1
    ; first_message = 0
    }
  ; { label = "message 0 is the whole history"
    ; messages = four_turns ()
    ; ends = every_two
    ; from = 0
    ; first_message = 0
    }
  ; { label = "a first message that names no turn is passed"
    ; messages = four_turns ~unnamed:[ 3 ] ()
    ; ends = every_two
    ; from = 5
    ; first_message = 2
    }
  ; { label = "boundaries that name no turn are passed down to message 0"
    ; messages = four_turns ~unnamed:[ 2; 3 ] ()
    ; ends = every_two
    ; from = 5
    ; first_message = 0
    }
  ; { label = "a first message that joins the atom before it is passed"
    ; messages =
        [ asks ~turn:1 "question 1"; says "answer 1"; asks ~turn:2 "question 2"; calls [ "c" ]
        ; answers "c"; says "answer 2"; asks ~turn:3 "question 3"; says "answer 3"
        ]
    ; ends = every_two
    ; from = 5
    ; first_message = 2
    }
  ; { label = "a result whose call is before the tail is passed"
    ; messages =
        [ asks ~turn:1 "question 1"; says "answer 1"; asks ~turn:2 "question 2"; calls [ "c" ]
        ; asks ~turn:3 "question 3"; answers "c"; says "answer 3"; asks ~turn:4 "question 4"
        ; says "answer 4"
        ]
    ; ends = [ 2; 4; 7; 9 ]
    ; from = 5
    ; first_message = 2
    }
  ]
;;

let test_read_back { label; messages; ends; from; first_message } () =
  with_files
  @@ fun ~sw:_ ~base_path ->
  let session_dir = Filename.concat base_path "session" in
  save_turns ~session_dir messages ends;
  match History.load ~keeper_name ~session_dir ~session_id:trace_id ~from with
  | Error error -> fail (Store.checkpoint_load_error_to_string error)
  | Ok history ->
    check int "the first message read" first_message (History.first_message history);
    check bool "the whole history is read as one" (first_message = 0)
      (match history with
       | History.Full _ -> true
       | History.Tail _ -> false);
    check (list string) label
      (bodies (List.drop first_message messages))
      (bodies (History.checkpoint history).messages)
;;

(* --- a call an earlier turn left open ----------------------------------- *)

(* The fifth turn stopped with a call out: its messages are open in the
   stored head, which names a journal that cannot be read. The next turn reads
   its history from message 4 and closes the call there. The stored history
   keeps the messages before that and answers the call once, and the turn goes
   on from message 4 with the answer. *)
let test_an_open_call_is_closed_over_the_tail () =
  with_files
  @@ fun ~sw:_ ~base_path ->
  let session_dir = Filename.concat base_path "session" in
  let closed = four_turns () in
  save_turns ~session_dir closed every_two;
  let read label =
    match History.load ~keeper_name ~session_dir ~session_id:trace_id ~from:5 with
    | Error error -> failf "%s: %s" label (Store.checkpoint_load_error_to_string error)
    | Ok history ->
      check int label 4 (History.first_message history);
      history
  in
  let stopping = read "the turn that stops reads from message 4" in
  let asked = [ asks ~turn:5 "question 5"; calls [ "open" ] ] in
  let stopped =
    let held = History.checkpoint stopping in
    { held with
      Agent_core.Checkpoint.turn_count = held.turn_count + 1
    ; messages = held.messages @ asked
    }
  in
  let collected : Agent_core.Agent.checkpoint_snapshot =
    { stage = After_assistant_collected
    ; checkpoint = stopped
    ; turn = stopped.turn_count
    ; timestamp = 0.0
    }
  in
  Keeper_native_result_link.wrap ~trace_id ~call_id:"unreadable-journal"
    (fun (linked : Agent_core.Agent.checkpoint_snapshot) ->
       History.save ~keeper_name ~session_dir ~history_retained:1
         ~boundary:Agent_core.Checkpoint_objects.Turn_continues
         (History.with_checkpoint stopping linked.checkpoint)
       |> Result.map (fun (_ : Store.save_agent_core_outcome) -> ()))
    collected
  |> unwrap;
  let interrupted = read "the next turn reads from message 4" in
  let recovered =
    match
      Keeper_transcript_tail_recovery.recover_before_turn ~base_path ~keeper_name ~session_dir
        ~trace_id:(unwrap (Keeper_id.Trace_id.of_string trace_id)) interrupted
    with
    | Ok history -> history
    | Error error -> fail (Store.checkpoint_load_error_to_string error)
  in
  let answered = bodies (closed @ asked) @ [ "answers open" ] in
  (match Store.load_agent_core_exact_snapshot_with_boundary ~session_dir ~session_id:trace_id with
   | Error error -> fail (Store.checkpoint_ref_load_error_to_string error)
   | Ok (stored, (boundary : Store.canonical_history_boundary)) ->
     check (list string) "the stored history keeps every message and answers the call" answered
       (bodies (Store.exact_snapshot_messages stored));
     check int "the interrupted turn is closed" 0 boundary.open_messages);
  check int "the turn goes on from the message it read" 4 (History.first_message recovered);
  check (list string) "the turn holds the answer" (List.drop 4 answered)
    (bodies (History.checkpoint recovered).messages)
;;

(* --- a turn's start ----------------------------------------------------- *)

(* Five turns that end after messages 100, 236, 240, 250 and 260. The grid a
   lane counts its capacity cut on has lines at 0, 120 and 240. *)
let turn_ends = [ 100; 236; 240; 250; 260 ]

let history =
  let turn_from turn ~start ~stop =
    asks ~turn (Printf.sprintf "question %d" turn)
    :: List.init (stop - start - 1) (fun step -> says (Printf.sprintf "turn %d step %d" turn (step + 1)))
  in
  List.combine (0 :: List.take (List.length turn_ends - 1) turn_ends) turn_ends
  |> List.mapi (fun index (start, stop) -> turn_from (index + 1) ~start ~stop)
  |> List.concat
;;

let openings = Window.openings history

type world =
  { sw : Eio.Switch.t
  ; config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  }

let runtime_toml ~own_grid =
  Printf.sprintf
    {|[runtime]
default = "main"
[providers.fixture]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime.orders.main]
steps = [{ service = "fixture", model = "turn-start-model"%s }]
[runtime.services.fixture.models.turn-start-model]
max-context = 4096
tools-support = false
|}
    (Option.fold own_grid ~none:"" ~some:(Printf.sprintf ", tail-window-messages = %d"))
;;

let models_toml =
  {|[[models]]
model_id = "turn-start-model"
provider_name = "fixture"
base = "openai_chat"
max_context_tokens = 4096
max_output_tokens = 128
supports_tools = true
|}
;;

let write_file path contents =
  Out_channel.with_open_bin path (fun out -> output_string out contents)
;;

(* A Keeper with [history] saved, and a turn log whose turns closed where the
   saves did. [log_trace] is the trace the turn log names; [None] writes no
   turn log. *)
let with_world ?own_grid ?(log_trace = Some trace_id) ?(history = history)
      ?(turn_ends = turn_ends) f () =
  with_files
  @@ fun ~sw ~base_path ->
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
  Ledger.Table.For_testing.reset ();
  Eio.Switch.on_release sw (fun () ->
    Ledger.Table.For_testing.reset ();
    Llm_provider.Catalog_snapshot.publish catalog_snapshot;
    Runtime_config_commit.For_testing.restore runtime_snapshot);
  let catalog_path = Filename.concat base_path "models.toml" in
  write_file catalog_path models_toml;
  let models = Llm_provider.Model_catalog.load_file catalog_path |> unwrap in
  Llm_provider.Catalog_snapshot.publish
    (Masc_test_deps.admit_catalogs ~models:(Some models));
  let config_path = Filename.concat base_path "runtime.toml" in
  write_file config_path (runtime_toml ~own_grid);
  (match Runtime.init_default_degraded_report ~config_path with
   | Ok () -> ()
   | Error error -> fail error);
  let config = Workspace.default_config base_path in
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "trace_id", `String trace_id ])
    |> unwrap
  in
  Keeper_meta_store.replace_snapshot config meta |> unwrap;
  save_turns ~session_dir:(Keeper_types_support.keeper_session_dir config trace_id) history turn_ends;
  let closings =
    match log_trace with
    | None -> []
    | Some trace_id ->
      Masc_test_deps.write_closed_turn_log
        ~keepers_dir:(Workspace.keepers_runtime_dir config)
        ~keeper_name ~trace_id turn_ends
  in
  f { sw; config; meta } closings
;;

(* The last request on [runtime_id] carried the history from the atom that
   message [front] opens. *)
let last_request_from ?(runtime_id = runtime_id) front =
  let atom_count = Window.openings_atom_count openings in
  let digest_at = Window.opening_digest openings in
  let first_atom =
    match Window.atom_opened_by openings ~message:front with
    | Some atom -> atom
    | None -> failf "message %d opens an atom" front
  in
  let ends =
    match digest_at first_atom, digest_at (atom_count - 1) with
    | Some front_digest, Some end_digest -> Ledger.Carried_atoms { front_digest; end_digest }
    | None, (Some _ | None) | Some _, None -> fail "the fixture history opens both ends"
  in
  let request : Ledger.request =
    { prefix_digest = "turn-start-prefix"
    ; first_atom
    ; atom_count
    ; ends
    ; tail_bytes = 100
    ; turn_context = false
    ; turn_boundary = None
    ; finished_turn = Ledger.Carried_whole
    ; demote_before = 0
    ; working_state = None
    }
  in
  ignore
    (Ledger.Table.observe ~keeper_name ~runtime_id ~session_id:trace_id ~openings ~request
       ~usage:(Some { Ledger.input_tokens = 1_000; cache_read_input_tokens = None })
     : Ledger.observation)
;;

(* Another runtime of the same history that has to read it from message 0. *)
let a_runtime_needs_the_whole_history () = last_request_from ~runtime_id:"fixture.other-model" 0

let start world =
  match
    Start.read ~config:world.config ~meta:world.meta
      ~base_dir:(Keeper_types_support.session_base_dir_ world.config)
      ~runtime_id ~model_choice:None
  with
  | Ok start -> start
  | Error error -> fail (Store.checkpoint_load_error_to_string error)
;;

let saved_history (start : Start.t) =
  match start.saved with
  | Start.Loaded history -> history
  | Start.Absent | Start.Superseded -> fail "the turn's history is saved"
;;

let first_message_read start = History.first_message (saved_history start)

let system_source (start : Start.t) =
  match start.system_source with
  | Start.Recorded _ -> "recorded"
  | Start.Rendered_on Keeper_turn_system.Without_basis -> "no basis"
  | Start.Rendered_on (Keeper_turn_system.Agent_core { runtime_id; front }) ->
    Printf.sprintf "%s, %s" runtime_id
      (match front with
       | Keeper_turn_system.Same_front -> "same front"
       | Keeper_turn_system.Moved_front -> "moved front"
       | Keeper_turn_system.No_previous_request -> "no previous request")
;;

(* What a turn takes from the tail it read is what it takes from the whole
   history. Reads the turn's start twice: as it is, and once another runtime
   needs the whole history. *)
let check_same_as_whole world =
  let tail = start world in
  let first_message = first_message_read tail in
  a_runtime_needs_the_whole_history ();
  let whole = start world in
  check int "the other runtime has the whole history read" 0 (first_message_read whole);
  check (list string) "the tail is the end of the whole history"
    (bodies (List.drop first_message (History.checkpoint (saved_history whole)).messages))
    (bodies (History.checkpoint (saved_history tail)).messages);
  check (list string) "the turns after the last save are the same" (bodies whole.unsaved)
    (bodies tail.unsaved);
  check string "the first request opens the same way" (system_source whole) (system_source tail);
  tail
;;

let test_a_turn_reads_back_to_the_line_before_its_requests front ~first_message ~opens =
  with_world
  @@ fun world _ ->
  last_request_from front;
  let tail = check_same_as_whole world in
  check int "the turn reads back to there" first_message (first_message_read tail);
  check string "its first request" (runtime_id ^ ", " ^ opens) (system_source tail)
;;

let test_the_newest_closed_turn_is_always_read =
  with_world
  @@ fun world _ ->
  let tail = check_same_as_whole world in
  check int "the turn's end is a place too" 240 (first_message_read tail)
;;

(* Memory read the first two turns, past the front of the last request: the
   next range opens where it read to. *)
let memory_read_two_turns world = function
  | _ :: second :: _ ->
    Masc_test_deps.commit_memory_read ~config:world.config ~keeper_name ~trace_id
      ~working_state:Librarian_answer.Keep second
  | _ -> fail "the fixture's turn log closes five turns"
;;

let check_reaches_the_memory_read_end world =
  match Reach.read ~config:world.config ~keeper_name ~trace_id with
  | Reach.Back_to { message; place = Reach.Memory_read_end } ->
    check int "Memory read to the second turn's end" 236 message
  | (Reach.Back_to _ | Reach.Whole_history _) as reach -> fail (Reach.to_string reach)
;;

let test_the_memory_read_end_is_read_past =
  with_world
  @@ fun world closings ->
  memory_read_two_turns world closings;
  let (_ : Librarian_writer.view) =
    Masc_test_deps.booted_memory_writer_view ~sw:world.sw ~config:world.config keeper_name
  in
  check_reaches_the_memory_read_end world;
  let tail = check_same_as_whole world in
  check int "the turn reads back past it" 100 (first_message_read tail)
;;

(* The first turn after a server start: nothing has asked the Memory writer
   yet, and it opens while the turn is on its way to its first request. *)
let test_the_memory_read_end_is_known_before_its_writer_opens =
  with_world
  @@ fun world closings ->
  memory_read_two_turns world closings;
  Masc_test_deps.ensure_memory_writer ~sw:world.sw ~config:world.config keeper_name;
  check_reaches_the_memory_read_end world;
  let writers =
    Option.get (Keeper_memory_writers.find ~base_path:world.config.Workspace.base_path)
  in
  check int "asking where it read to starts no writer" 0
    (List.length (Librarian_writers.statuses writers));
  check int "the turn reads back past it" 100 (first_message_read (start world))
;;

let test_the_newest_answered_front_is_read_past =
  with_world
  @@ fun world _ ->
  let answered : Turn_record.t =
    let front =
      match Option.bind (Window.atom_opened_by openings ~message:238) (Window.opening_witness openings) with
      | Some witness -> Front.At_atom witness
      | None -> fail "message 238 opens an atom"
    in
    let window =
      { Turn_record.transmitted_atoms = 22; measurement = Turn_record.Wire_shape
      ; model_input_front = front }
    in
    { request_observations = []
    ; execution_ids = []
    ; keeper = keeper_name
    ; agent_name = "turn-start-tail-agent"
    ; turn_kind = Turn_record.Direct
    ; trace_id
    ; absolute_turn = 5
    ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:5
    ; prompt_link = Prompt_capture_link.Legacy_prompt_link
    ; blocks = []
    ; input_components = None
    ; tool_surface_ref = None
    ; runtime_profile = runtime_id
    ; selected_model = None
    ; finish_reason = Some "completed"
    ; context_window = None
    ; provider_context_window = None
    ; price_input_per_million = None
    ; price_output_per_million = None
    ; request_latency_ms = None
    ; ttfrc_ms = None
    ; request_wire_observation = None
    ; model_input_window = Some window
    ; response_observed_model_input = Some { runtime_profile = runtime_id; window }
    ; refused_model_input = None
    ; raw_trace_run_ref = None
    ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
    ; usage =
        { input_tokens = None
        ; output_tokens = None
        ; cache_creation_input_tokens = None
        ; cache_read_input_tokens = None
        ; scope = Runtime_usage_scope.Per_request
        ; input_provenance = None
        }
    ; turn_output_tokens = None
    ; causal_origin = None
    ; ts = 1_787_600_000.
    }
  in
  let records = Keeper_types_support.keeper_turn_record_store world.config keeper_name in
  Eio.Switch.on_release world.sw (fun () -> Dated_jsonl.close records);
  Dated_jsonl.append records (Turn_record.to_json answered);
  (match Reach.read ~config:world.config ~keeper_name ~trace_id with
   | Reach.Back_to { message; place = Reach.Answered_front } ->
     check int "the answered request opened there" 238 message
   | (Reach.Back_to _ | Reach.Whole_history _) as reach -> fail (Reach.to_string reach));
  let tail = check_same_as_whole world in
  check int "the turn reads back past it" 100 (first_message_read tail)
;;

(* A runtime may count its capacity cut on a grid of its own: 250's line on a
   grid of 50 is message 200, before the common grid's 240. *)
let test_every_runtimes_grid_line_is_read_past =
  with_world ~own_grid:50
  @@ fun world _ ->
  last_request_from 250;
  let tail = check_same_as_whole world in
  check int "the turn reads back past the line before both" 100 (first_message_read tail)
;;

(* What an official client is sent of the history [start] read and the messages
   [adds] after it, with room for [capacity_bytes]. *)
let sent_to_a_client world (start : Start.t) ~adds ~capacity_bytes =
  let first_message = first_message_read start in
  let messages = (History.checkpoint (saved_history start)).messages @ start.unsaved @ adds in
  let { Keeper_turn_continuity.boundary = turn_start; _ } =
    Keeper_turn_continuity.turn_starts ~config:world.config ~keeper_name ~trace_id
      ~openings:(Window.openings_from ~first_message messages)
  in
  match
    Host.start_range_projection
      ~input_source:(Keeper_request_source.Keeper_history { trace_id })
      ~capacity_bytes ~unbounded_capacity_bytes:max_int ~reserved_bytes:0 ~turn_start
      ~first_message ~base_path:world.config.Workspace.base_path ~keeper_name ~runtime_id ~finish:Result.ok
      messages
  with
  | Ok sent ->
    bodies (List.filter (fun message -> not (Window.is_synthetic_preamble message)) sent)
  | Error error -> fail (Agent_core.Error.to_string error)
;;

(* Turn 3 calls two tools at message 239 and ends at 241, before the second
   result. The line before its end, 240, is inside the call's atom. A history
   read from there has no atom on that line, so its capacity cut lands past the
   call, where the whole history's lands at 120 and leaves the call in. *)
let ends_inside_an_atom = [ 100; 236; 241 ]

let history_that_ends_inside_an_atom =
  List.take 236 history
  @ [ asks ~turn:3 "question 3"; says "turn 3 step 1"; says "turn 3 step 2"; calls [ "c"; "d" ]
    ; answers "c"
    ]
;;

let test_a_turn_that_ends_inside_an_atom_starts_at_its_call =
  let history = history_that_ends_inside_an_atom in
  with_world ~history ~turn_ends:ends_inside_an_atom
  @@ fun world _ ->
  check int "the line before the turn's end is inside the atom" 240
    (Reach.from (Reach.read ~config:world.config ~keeper_name ~trace_id));
  let tail = check_same_as_whole world in
  check int "the turn reads back past the line before the call" 100 (first_message_read tail);
  (* Room for the history from the line at 120, and not for the whole. *)
  let capacity_bytes =
    List.drop 60 history
    |> List.fold_left (fun total message -> total + Host.measure_message_bytes message) 0
  in
  let sent start =
    sent_to_a_client world start ~adds:[ answers "d"; asks "go on" ] ~capacity_bytes
  in
  let from_the_call = [ "calls c, calls d"; "answers c"; "answers d"; "go on" ] in
  check (list string) "the whole history's request starts at the call" from_the_call
    (sent (start world));
  check (list string) "and so does the tail's" from_the_call (sent tail)
;;

let commit_stored_turn world turn ~asks ~says =
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:world.config.Workspace.base_path
  in
  Fs_compat.mkdir_p keepers_dir;
  match
    Keeper_canonical_turn_store.commit_turn ~keepers_dir ~keeper_id:keeper_name
      ~turn_id:(Ids.Turn_id.of_string (Printf.sprintf "%s#%d" trace_id turn))
      ~runtime_kind:Keeper_canonical_turn_store.Agent_core_http ~runtime_id ~user_input:asks
      ~input_speaker:None ~tool_calls_json:(`List []) ~assistant_output:says ~usage_json:(`Assoc [])
      ~created_at:(float_of_int turn) ()
  with
  | Ok (_ : Keeper_canonical_turn_store.canonical_turn) -> ()
  | Error error -> fail (Keeper_canonical_turn_store.store_error_to_string error)
;;

(* Turn 6 ran where no checkpoint was saved. The tail holds turn 5, so it
   tells where the stored turns go on from. *)
let test_a_stored_turn_goes_after_the_tail =
  with_world
  @@ fun world _ ->
  commit_stored_turn world 5 ~asks:"question 5" ~says:"turn 5 step 9";
  commit_stored_turn world 6 ~asks:"question 6" ~says:"answer 6";
  let tail = check_same_as_whole world in
  check int "the turn still reads its tail" 240 (first_message_read tail);
  check (list string) "and takes the stored turn" [ "question 6"; "answer 6" ] (bodies tail.unsaved)
;;

(* The tail holds none of the stored turns, so only the whole history tells
   that turn 1 is in it. *)
let test_a_tail_that_cannot_tell_gives_way_to_the_whole_history =
  with_world
  @@ fun world _ ->
  commit_stored_turn world 1 ~asks:"question 1" ~says:"turn 1 step 99";
  commit_stored_turn world 6 ~asks:"question 6" ~says:"answer 6";
  let whole = start world in
  check int "the whole history is read" 0 (first_message_read whole);
  check (list string) "and turn 1 is not taken again" [ "question 6"; "answer 6" ]
    (bodies whole.unsaved)
;;

(* --- the history of a call that a stop cut ------------------------------ *)

(* The end of the history read back to [from], where a closed turn ends at
   message [starts_at], judged against the canonical in [session_dir]: every
   save of the call goes over that one. *)
let judge_cut_call ?(from = 240) ?(starts_at = 240) world ~session_dir =
  let saved_in = Keeper_types_support.keeper_session_dir world.config trace_id in
  match History.load ~keeper_name ~session_dir:saved_in ~session_id:trace_id ~from with
  | Error error -> fail (Store.checkpoint_load_error_to_string error)
  | Ok (History.Full _) -> failf "the history has a closed turn that ends at message %d" starts_at
  | Ok (History.Tail tail) ->
    check int "the tail starts there" starts_at tail.base.base_messages;
    Start.judge_cut_call_tail ~config:world.config ~keeper_name ~trace_id
      ~session_dir:(Option.value session_dir ~default:saved_in)
      ~reach:(Reach.read ~config:world.config ~keeper_name ~trace_id)
      ~runtime_id tail
;;

let judged = function
  | Start.Stands -> "stands"
  | Start.Starts_too_late { from } -> Printf.sprintf "starts too late, read from %d" from
  | Start.Needs_whole_history _ -> "needs the whole history"
;;

let test_a_cut_call_goes_on_from_the_end_of_its_history =
  with_world
  @@ fun world _ ->
  check string "the canonical holds the messages before it" "stands"
    (judged (judge_cut_call world ~session_dir:None))
;;

(* The line before the turn's end is inside its last call, so the end read from
   there starts too late. Read back to where that says, it stands. *)
let test_a_cut_call_that_starts_too_late_is_read_from_further_back =
  with_world ~history:history_that_ends_inside_an_atom ~turn_ends:ends_inside_an_atom
  @@ fun world _ ->
  match judge_cut_call world ~starts_at:236 ~session_dir:None with
  | Start.Starts_too_late { from } ->
    check string "from there on it stands" "stands"
      (judged (judge_cut_call world ~from ~starts_at:100 ~session_dir:None))
  | (Start.Stands | Start.Needs_whole_history _) as other ->
    failf "an end that starts inside the last call %s" (judged other)
;;

(* The messages are the same, but no turn closed at message 240. *)
let test_a_canonical_without_the_closed_turn_needs_the_whole_history =
  with_world
  @@ fun world _ ->
  let session_dir = Filename.concat world.config.base_path "closed-elsewhere" in
  save_turns ~session_dir history [ 100; 260 ];
  check string "a save could not go on from the tail" "needs the whole history"
    (judged (judge_cut_call world ~session_dir:(Some session_dir)))
;;

let test_a_missing_canonical_needs_the_whole_history =
  with_world
  @@ fun world _ ->
  let session_dir = Filename.concat world.config.base_path "never-saved" in
  check string "nothing holds the messages before the tail" "needs the whole history"
    (judged (judge_cut_call world ~session_dir:(Some session_dir)))
;;

(* --- the history a stopped request goes on from ------------------------- *)

let operation_id =
  Keeper_chat_operation.Operation_id.of_string "turn-start-operation" |> Result.get_ok
;;

let operation_scope = Keeper_execution_scope_id.direct_operation operation_id

let operation_frame =
  Repetition.admit Repetition.empty (Repetition.Fresh operation_scope)
  |> Result.map_error Repetition.error_to_string
  |> unwrap
;;

let session_dir world = Keeper_types_support.keeper_session_dir world.config trace_id

(* The head a request keeps when it stops at the end of [messages]. *)
let stops_at world ~turn_count messages =
  let session_dir = session_dir world in
  let snapshot =
    Closed_turns_fixture.checkpoint ~keeper_name ~session_id:trace_id ~turn_count messages
    |> Store.exact_snapshot_of_value
         ~expected_session_id:(unwrap (Keeper_id.Trace_id.of_string trace_id))
    |> Result.map_error Store.checkpoint_ref_load_error_to_string
    |> unwrap
  in
  match Store.require_confirmed_installation (Store.retain_exact_snapshot ~session_dir snapshot) with
  | Error (_ : Store.checkpoint_installation) -> fail "the head the request stopped at was not kept"
  | Ok reference ->
    Store.load_retained_exact_head ~session_dir ~reference
    |> Result.map_error Store.checkpoint_cas_error_to_string
    |> unwrap
;;

let read_on world ~from stopped_at =
  let session_dir = session_dir world in
  Continued.read ~session_dir ~session_id:trace_id ~from:(fun () -> from) ~operation_id
    ~stopped_in:session_dir ~stopped_at ~scope:operation_frame
;;

let refused = function
  | Continued.Current_unavailable error ->
    "the current history is unavailable: " ^ Store.checkpoint_ref_load_error_to_string error
  | Continued.Stopped_at_unavailable error ->
    "the head it stopped at is unavailable: " ^ Store.checkpoint_cas_error_to_string error
  | Continued.Not_continued -> "the current history is another one"
  | Continued.Scope_unrestored error -> Repetition.error_to_string error
;;

let stored_messages world =
  match
    Store.load_agent_core_exact_snapshot ~session_dir:(session_dir world) ~session_id:trace_id
  with
  | Ok snapshot -> Store.exact_snapshot_messages snapshot
  | Error error -> fail (Store.checkpoint_ref_load_error_to_string error)
;;

(* The request that stopped at [stopped_at] goes on: the history it holds, and
   the whole one that is stored. *)
let goes_on world ~from stopped_at =
  let before = bodies (stored_messages world) in
  let continued =
    match read_on world ~from stopped_at with
    | Ok continued -> continued
    | Error refusal -> fail (refused refusal)
  in
  let installed =
    match Continued.install ~keeper_name ~session_dir:(session_dir world) ~adds:[] continued with
    | Ok installed -> installed
    | Error (_ : Store.checkpoint_installation) -> fail "the history it goes on from was not stored"
  in
  let held = History.installed_history installed in
  check (list string) "the stored history keeps every message" before
    (bodies (stored_messages world));
  check (list string) "the request holds the end of it"
    (List.drop (History.first_message held) before)
    (bodies (History.checkpoint held).messages);
  (match Keeper_repetition_scope.load (History.checkpoint held).context with
   | Error error -> fail (Repetition.error_to_string error)
   | Ok frame ->
     check bool "the request's scope is the active one" true
       (Option.equal Keeper_execution_scope_id.equal (Some operation_scope)
          (Repetition.active frame)));
  installed
;;

let first_message_held installed = History.first_message (History.installed_history installed)

let start_on world installed =
  Start.of_admitted ~config:world.config ~meta:world.meta
    ~base_dir:(Keeper_types_support.session_base_dir_ world.config)
    ~runtime_id ~model_choice:None (Start.Saved_checkpoint installed)
;;

let started = function
  | Ok start -> start
  | Error error -> fail (Store.checkpoint_load_error_to_string error)
;;

(* It stopped at message 240, and two more turns closed since. *)
let test_a_stopped_request_goes_on_from_the_end_of_the_history =
  with_world
  @@ fun world _ ->
  last_request_from 250;
  let stopped_at = stops_at world ~turn_count:3 (List.take 240 history) in
  let held = goes_on world ~from:240 stopped_at in
  check int "it reads the history back to there" 240 (first_message_held held);
  let tail = started (start_on world held) in
  check int "its turn starts from what it read" 240 (first_message_read tail);
  let whole = goes_on world ~from:0 stopped_at in
  check int "message 0 is the whole history" 0 (first_message_held whole);
  check string "the first request opens as it does over the whole history"
    (system_source (started (start_on world whole)))
    (system_source tail)
;;

let test_a_history_that_starts_too_late_is_read_from_further_back =
  let history = history_that_ends_inside_an_atom in
  with_world ~history ~turn_ends:ends_inside_an_atom
  @@ fun world _ ->
  let held = goes_on world ~from:240 (stops_at world ~turn_count:2 (List.take 236 history)) in
  check int "the last closed turn before the line starts it" 236 (first_message_held held);
  let start = started (start_on world held) in
  check int "the turn reads back past the line before the call" 100 (first_message_read start);
  check (list string) "and holds every message from there on" (bodies (List.drop 100 history))
    (bodies (History.checkpoint (saved_history start)).messages)
;;

(* The runtime's last request carried message 50, which the end the request
   read does not hold. *)
let test_an_end_that_cannot_tell_gives_way_to_the_whole_history =
  with_world
  @@ fun world _ ->
  let held = goes_on world ~from:240 (stops_at world ~turn_count:3 (List.take 240 history)) in
  last_request_from 50;
  let start = started (start_on world held) in
  check int "the turn holds the whole history" 0 (first_message_read start);
  check (list string) "with every message" (bodies history)
    (bodies (History.checkpoint (saved_history start)).messages);
  check string "and its first request opens where the last one did" (runtime_id ^ ", same front")
    (system_source start)
;;

(* The places that say where to start were read when the request read its
   history, and cannot be read when its turn starts. *)
let test_an_end_that_no_place_vouches_for_gives_way_to_the_whole_history =
  with_world ~log_trace:None
  @@ fun world _ ->
  let held = goes_on world ~from:240 (stops_at world ~turn_count:3 (List.take 240 history)) in
  check int "the request read the end" 240 (first_message_held held);
  check int "its turn holds the whole history" 0 (first_message_read (started (start_on world held)))
;;

(* The turn holds only the end, and what it saves is the whole history. *)
let test_a_turn_that_went_on_saves_the_whole_history =
  with_world
  @@ fun world _ ->
  let held =
    goes_on world ~from:240 (stops_at world ~turn_count:3 (List.take 240 history))
    |> start_on world |> started |> saved_history
  in
  check int "the turn holds the end" 240 (History.first_message held);
  let checkpoint = History.checkpoint held in
  let adds = [ calls [ "e" ]; answers "e"; says "the rest of the answer" ] in
  let save ~turns ~boundary messages =
    match
      History.save ~keeper_name ~session_dir:(session_dir world) ~history_retained:0 ~boundary
        (History.with_checkpoint held
           { checkpoint with
             Agent_core.Checkpoint.turn_count = checkpoint.turn_count + turns
           ; messages = checkpoint.messages @ messages
           })
    with
    | Ok (Store.Saved _) -> ()
    | Ok (Store.Stale_noop _) -> fail "the turn's save was stale"
    | Error detail -> fail detail
  in
  save ~turns:1 ~boundary:Agent_core.Checkpoint_objects.Turn_continues (List.take 2 adds);
  check (list string) "a save during the turn keeps every message before the end"
    (bodies (history @ List.take 2 adds))
    (bodies (stored_messages world));
  save ~turns:2 ~boundary:Agent_core.Checkpoint_objects.Turn_closes adds;
  check (list string) "and so does the save that ends it" (bodies (history @ adds))
    (bodies (stored_messages world))
;;

(* Another turn closed after the request stored its history, and the end is not
   enough: the messages before it are no longer read from what was stored. *)
let test_a_history_replaced_before_it_is_read_back_is_refused =
  with_world
  @@ fun world _ ->
  let held = goes_on world ~from:240 (stops_at world ~turn_count:3 (List.take 240 history)) in
  last_request_from 50;
  Closed_turns_fixture.checkpoint ~keeper_name ~session_id:trace_id ~turn_count:6
    (history @ [ asks ~turn:6 "question 6"; says "answer 6" ])
  |> Store.save_agent_core_for_keeper ~keeper_name ~session_dir:(session_dir world)
       ~history_retained:0 ~boundary:Agent_core.Checkpoint_objects.Turn_closes
  |> Result.map (fun (_ : Store.save_agent_core_outcome) -> ())
  |> unwrap;
  match start_on world held with
  | Error (Store.Store_error _) -> ()
  | Error error -> fail (Store.checkpoint_load_error_to_string error)
  | Ok start -> failf "the turn started from message %d" (first_message_read start)
;;

(* Another build's bytes give other chains for the same messages. The end does
   not show them, so the whole history is read and the messages decide. *)
let test_messages_decide_when_the_chain_does_not_show_them =
  with_world
  @@ fun world _ ->
  let stopped_at = stops_at world ~turn_count:3 (List.take 240 history) in
  let elsewhere = stops_at world ~turn_count:2 (List.take 236 history) in
  let held =
    goes_on world ~from:240 { stopped_at with Store.retained_chain = elsewhere.Store.retained_chain }
  in
  check int "the request holds the whole history" 0 (first_message_held held)
;;

let test_a_history_that_does_not_go_on_from_the_request_is_refused =
  with_world
  @@ fun world _ ->
  let stopped_at =
    stops_at world ~turn_count:3 (List.take 239 history @ [ says "an answer nobody kept" ])
  in
  let before = bodies (stored_messages world) in
  (match read_on world ~from:240 stopped_at with
   | Error Continued.Not_continued -> ()
   | Error refusal -> fail (refused refusal)
   | Ok (_ : Continued.t) -> fail "the request went on from another history");
  check (list string) "the stored history is as it was" before (bodies (stored_messages world))
;;

let check_reads_whole expected world =
  check string "why nothing says where to start" expected
    (Reach.to_string (Reach.read ~config:world.config ~keeper_name ~trace_id));
  check int "the whole history is read" 0 (first_message_read (start world))
;;

let test_a_history_without_a_turn_log_is_read_whole =
  with_world ~log_trace:None
  @@ fun world _ -> check_reads_whole "whole history: the turn log has no line" world
;;

let test_a_history_whose_turn_log_ends_on_another_trace_is_read_whole =
  with_world ~log_trace:(Some "another-trace")
  @@ fun world _ ->
  check_reads_whole "whole history: the turn log's last unit ends on trace another-trace" world
;;

let () =
  run "keeper_turn_start_tail"
    [ ( "the boundary a tail starts at"
      , List.map (fun case -> test_case case.label `Quick (test_read_back case)) read_backs )
    ; ( "a call an earlier turn left open"
      , [ test_case "is closed over the tail the turn read" `Quick
            test_an_open_call_is_closed_over_the_tail
        ] )
    ; ( "how far back a turn reads"
      , [ test_case "a request from message 250 is read from the line at 240" `Quick
            (test_a_turn_reads_back_to_the_line_before_its_requests 250 ~first_message:240
               ~opens:"same front")
        ; test_case "a request from message 241 is read from the line at 240" `Quick
            (test_a_turn_reads_back_to_the_line_before_its_requests 241 ~first_message:240
               ~opens:"same front")
        ; test_case "a request from the line is read from before the line at 120" `Quick
            (test_a_turn_reads_back_to_the_line_before_its_requests 240 ~first_message:100
               ~opens:"same front")
        ; test_case "with no request the newest closed turn is read" `Quick
            test_the_newest_closed_turn_is_always_read
        ; test_case "the Memory read end is read past" `Quick test_the_memory_read_end_is_read_past
        ; test_case "the Memory read end is known before its writer opens" `Quick
            test_the_memory_read_end_is_known_before_its_writer_opens
        ; test_case "the newest answered front is read past" `Quick
            test_the_newest_answered_front_is_read_past
        ; test_case "every runtime's grid line is read past" `Quick
            test_every_runtimes_grid_line_is_read_past
        ; test_case "a turn that ends inside an atom starts at its call" `Quick
            test_a_turn_that_ends_inside_an_atom_starts_at_its_call
        ] )
    ; ( "what a turn takes from the tail"
      , [ test_case "a stored turn goes after the tail" `Quick test_a_stored_turn_goes_after_the_tail
        ; test_case "a tail that cannot tell gives way to the whole history" `Quick
            test_a_tail_that_cannot_tell_gives_way_to_the_whole_history
        ] )
    ; ( "the history of a call that a stop cut"
      , [ test_case "is read from its last closed turns" `Quick
            test_a_cut_call_goes_on_from_the_end_of_its_history
        ; test_case "is read from further back when it starts too late" `Quick
            test_a_cut_call_that_starts_too_late_is_read_from_further_back
        ; test_case "is whole when the canonical closed no turn there" `Quick
            test_a_canonical_without_the_closed_turn_needs_the_whole_history
        ; test_case "is whole when there is no canonical" `Quick
            test_a_missing_canonical_needs_the_whole_history
        ] )
    ; ( "the history a stopped request goes on from"
      , [ test_case "is read from its last closed turns" `Quick
            test_a_stopped_request_goes_on_from_the_end_of_the_history
        ; test_case "is read from further back when it starts too late" `Quick
            test_a_history_that_starts_too_late_is_read_from_further_back
        ; test_case "is whole when its end cannot tell" `Quick
            test_an_end_that_cannot_tell_gives_way_to_the_whole_history
        ; test_case "is whole when no place vouches for its end" `Quick
            test_an_end_that_no_place_vouches_for_gives_way_to_the_whole_history
        ; test_case "is whole in what the turn saves" `Quick
            test_a_turn_that_went_on_saves_the_whole_history
        ; test_case "is refused when another turn replaced it" `Quick
            test_a_history_replaced_before_it_is_read_back_is_refused
        ; test_case "is whole when the chain does not show where it stopped" `Quick
            test_messages_decide_when_the_chain_does_not_show_them
        ; test_case "is refused when it is another history" `Quick
            test_a_history_that_does_not_go_on_from_the_request_is_refused
        ] )
    ; ( "the whole history"
      , [ test_case "a history without a turn log" `Quick
            test_a_history_without_a_turn_log_is_read_whole
        ; test_case "a turn log that ends on another trace" `Quick
            test_a_history_whose_turn_log_ends_on_another_trace_is_read_whole
        ] )
    ]
;;
