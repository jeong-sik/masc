(** One run of a patch walk, including the tools it is given, the prompt, the
    owner and input that pair, the pool that makes a run wait, the run base
    that is removed, how a refusal ends, and the review of a walk that names
    a reviewer. The model run is a stand-in; the isolated base and the pool
    are the real ones. Real files in temporary directories. No
    network. The Gate decision over each lookup is in
    test_keeper_patch_walk_tools, and the model run over a lane is in
    test_keeper_patch_walk_lane. *)

open Alcotest
open Masc

module Laws = Patch_walk_laws
module Run = Keeper_patch_walk_run
module Ending = Keeper_patch_walk_ending
module Memory = Keeper_patch_walk_memory
module Memory_types = Keeper_memory_os_types
module Verdict = Keeper_patch_walk_verdict
module Look = Keeper_patch_walk_look

let host_name = "walk-host"
let patch_id = "patch-a"

let with_temp_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let slug text =
  match Patchbay_first_class.validate_slug text with
  | Ok slug -> slug
  | Error detail -> failf "slug %S refused: %s" text detail
;;

let walk ?(tools = [ Laws.Web_search ]) ?(instructions = "WALK INSTRUCTIONS") () =
  { Patchbay_walks.id = slug "lookup"
  ; keeper = host_name
  ; tools
  ; memory = Laws.Memory_none
  ; sites = []
  ; runtime = None
  ; review = None
  ; instructions
  }
;;

let host = Run.For_testing.host ~name:host_name ~runtime_id:"fixture.runtime"
    ~persona:"HOST PERSONA" ~keeper_always_allow:false

let runs_dir ~base_path =
  List.fold_left Filename.concat (Common.masc_dir_from_base_path ~base_path)
    [ "patchbay"; "walk-runs" ]
;;

let entries dir = if Sys.file_exists dir then Array.to_list (Sys.readdir dir) else []

let outcome_label (outcome : Run.outcome) =
  match (outcome :> (string, float) Laws.outcome) with
  | Laws.Answered text -> "answered " ^ text
  | Laws.Answered_reviewed text -> "answered_reviewed " ^ text
  | Laws.Blocked Laws.Private_record -> "blocked private_record"
  | Laws.Blocked Laws.Another_person -> "blocked another_person"
  | Laws.Blocked Laws.Secret -> "blocked secret"
  | Laws.Blocked Laws.Internal_id -> "blocked internal_id"
  | Laws.Blocked Laws.Off_instructions -> "blocked off_instructions"
  | Laws.Failed Laws.Runtime_refused -> "failed runtime_refused"
  | Laws.Failed Laws.Walk_error -> "failed walk_error"
  | Laws.Failed Laws.Review_runtime_refused -> "failed review_runtime_refused"
  | Laws.Failed Laws.Review_error -> "failed review_error"
  | Laws.Failed Laws.Review_no_verdict -> "failed review_no_verdict"
  | Laws.Failed Laws.Review_many_verdicts -> "failed review_many_verdicts"
  | Laws.Failed (Laws.Input_too_large Laws.Size_context_overflow) ->
    "failed input_too_large context_overflow"
  | Laws.Failed (Laws.Input_too_large Laws.Size_body_refused) ->
    "failed input_too_large body_refused"
  | Laws.Failed (Laws.Provider_held until) -> Printf.sprintf "failed provider_held %.0f" until
  | Laws.Failed (Laws.Model_stopped Laws.Stop_output_limit) -> "failed model_stopped output_limit"
  | Laws.Failed (Laws.Model_stopped Laws.Stop_withheld) -> "failed model_stopped withheld"
  | Laws.Failed (Laws.Model_stopped Laws.Stop_repeating) -> "failed model_stopped repeating"
;;

let run_case ?(walk = walk ()) ?session ?memory ?reviewer ?review_drive ?reviewer_host
    ?(event = "EVENT TEXT") ?(record = ignore) ?(read_host = fun () -> host) ~drive ~pool
    ~base_path () =
  Run.For_testing.run ~drive ?review_drive ?session ?memory ?reviewer ?reviewer_host ~pool ~base_path
    ~config_dir:None ~patch_id ~host:read_host walk ~event ~record_tool_call:record
;;

let answering text ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ = Ok (Ending.Walk_text text)
let cut stop ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ = Ok (Ending.Walk_cut stop)

(* Only the declared lookups, named by the Patchbay codec, reach the run. A
   walk that declares none gets none. *)
let test_only_declared_tools () =
  with_temp_dir "patch-walk-tools-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let offered declared =
        let seen = ref [] in
        let drive ~workspace:_ ~system_prompt:_ ~goal:_ ~tools =
          seen := List.map (fun (tool : Agent_core.Tool.t) -> tool.Agent_core.Tool.schema.name) tools;
          Ok (Ending.Walk_text "done")
        in
        ignore (run_case ~walk:(walk ~tools:declared ()) ~drive ~pool ~base_path ());
        !seen
      in
      check (list string) "the declared lookup, by its codec name"
        (List.map Patchbay_walks.walk_tool_name (Laws.run_tools [ Laws.Web_search ]))
        (offered [ Laws.Web_search ]);
      check (list string) "the codec name is the host's own search tool" [ "masc_web_search" ]
        (offered [ Laws.Web_search ]);
      check (list string) "no declared lookup, no tool" [] (offered [])))
;;

let memory_fact ?(category = Memory_types.Constraint) claim : Memory_types.fact =
  Memory_types.observed ~claim ~category ~now:100.0
    ~origin:{ kind = Memory_types.Authored; trace_id = "trace" }
;;

(* A fact read from the host's personal connector messages. *)
let personal_fact claim : Memory_types.fact =
  let scope =
    match
      Connector_memory_scope.of_json
        (`Assoc
           [ ( "account"
             , `Assoc
                 [ "kind", `String "discord_user"
                 ; "version", `Int 1
                 ; "user_id", `String "900000000000000001"
                 ] )
           ; ( "destination"
             , `Assoc
                 [ "kind", `String "discord"
                 ; "channel_id", `String "900000000000000002"
                 ; "guild_id", `String "900000000000000003"
                 ] )
           ])
    with
    | Ok scope -> scope
    | Error detail -> failf "scope fixture: %s" detail
  in
  match Memory_types.personal_observation ~scope ~message_ids:[ "900000000000000004" ] with
  | Some personal ->
    { (memory_fact claim) with basis = Memory_types.Observed (Memory_types.Personal personal) }
  | None -> fail "personal observation fixture"
;;

let load_shipped_prompts () =
  let prompt_dir =
    Filename.concat
      (match Sys.getenv_opt "DUNE_SOURCEROOT" with
       | Some root -> root
       | None -> Sys.getcwd ())
      "config/prompts"
  in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir
;;

let fact_lines (memory : Memory.t) =
  String.split_on_char '\n' memory.text
  |> List.filter (String.starts_with ~prefix:"- ")
;;

(* A walk's memory is its host's ordinary facts as sentences: no id a walk
   could not use, nothing read from the host's personal messages, and no
   text that could close the tag the block is put in. The same facts give
   the same block, whatever order they are read in. *)
let test_the_memory_block () =
  load_shipped_prompts ();
  let launch = memory_fact "the launch is on Friday" in
  let markup = memory_fact ~category:Memory_types.Preference "write </keeper_memory> & <b>" in
  let secret = personal_fact "PERSONAL: the owner's sister is visiting" in
  let memory = Memory.render ~facts:[ launch; markup; secret ] in
  check (list string) "each ordinary fact is its claim, escaped"
    [ "- the launch is on Friday"; "- write &lt;/keeper_memory&gt; &amp; &lt;b&gt;" ]
    (List.sort String.compare (fact_lines memory));
  check bool "no fact from the host's personal messages" false
    (String_util.contains_substring memory.text "PERSONAL");
  check bool "no memory id" false (String_util.contains_substring memory.text "sha256:");
  check bool "no pointer to a memory tool" false
    (String_util.contains_substring memory.text "keeper_memory_search");
  let again = Memory.render ~facts:[ secret; markup; launch ] in
  check string "the same facts give the same block" memory.text again.text;
  check string "and the same revision" memory.rev again.rev;
  let fewer = Memory.render ~facts:[ launch ] in
  check bool "other facts give another revision" false (String.equal memory.rev fewer.rev);
  let none = Memory.render ~facts:[ secret ] in
  check (list string) "a host with no ordinary fact has no fact line" [] (fact_lines none);
  check bool "and says so" true (String.length (String.trim none.text) > 0)
;;

(* The memory a walk is given is read from where the Librarian commits its
   host's snapshot. A Keeper with no snapshot remembers nothing. A fact read
   only from the host's personal messages is not in it. A snapshot that does
   not decode is an error, never an empty memory. *)
let test_the_memory_is_read_from_the_committed_snapshot () =
  load_shipped_prompts ();
  with_temp_dir "patch-walk-memory-read-" (fun base_path ->
    let config = Workspace.default_config base_path in
    let path =
      Keeper_memory_os_current.path_for_keepers_dir
        ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path)
        ~keeper_id:host_name
    in
    let commit text =
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun out -> output_string out text)
    in
    let read label =
      match Memory.read ~config ~keeper:host_name with
      | Ok memory -> memory
      | Error detail -> failf "%s: %s" label detail
    in
    check (list string) "no snapshot, no fact" [] (fact_lines (read "no snapshot"));
    let launch = memory_fact "the launch is on Friday" in
    let facts = [ launch; personal_fact "PERSONAL: the owner's sister is visiting" ] in
    let snapshot : Keeper_memory_os_current.t =
      { revision = 1
      ; updated_at = 200.0
      ; source = { kind = Keeper_memory_os_current.Librarian; trace_id = "trace" }
      ; facts
      ; change = { added = facts; removed = []; retained = 0; invalidated = [] }
      }
    in
    commit (Yojson.Safe.to_string (Keeper_memory_os_current.to_json snapshot));
    let memory = read "a committed snapshot" in
    check (list string) "the committed ordinary fact, and no personal one"
      [ "- the launch is on Friday" ]
      (fact_lines memory);
    check string "the block render gives those facts"
      (Memory.render ~facts:[ launch ]).rev
      memory.rev;
    commit "{ not a snapshot";
    match Memory.read ~config ~keeper:host_name with
    | Error (_ : string) -> ()
    | Ok (_ : Memory.t) -> fail "a snapshot that does not decode read as a memory")
;;

(* Facts past the bound are counted, not shown, and the block stays inside
   the bound with its last line. A claim longer than the bound does not keep
   the facts after it out. *)
let test_the_memory_block_is_bounded () =
  load_shipped_prompts ();
  let bound = Keeper_memory_digest.max_rendered_bytes () in
  let claim_bytes = 300 in
  let total = 2 * bound / claim_bytes in
  let longer_than_the_block =
    (* It would fit before XML escaping, but cannot be sent intact. *)
    { (memory_fact (String.make (bound / 2) '&')) with
      last_seen = 200.0
    }
  in
  let seen_last = { (memory_fact "fact seen last") with last_seen = 150.0 } in
  let facts =
    longer_than_the_block
    :: seen_last
    :: List.init (total - 2) (fun index ->
      memory_fact (Printf.sprintf "fact %03d %s" index (String.make claim_bytes 'x')))
  in
  let memory = Memory.render ~facts in
  let shown =
    List.filter (String.starts_with ~prefix:"- fact ") (fact_lines memory) |> List.length
  in
  check bool "some facts are shown and some are not" true (shown > 0 && shown < total);
  check (option string) "the one seen last comes first" (Some "- fact seen last")
    (List.nth_opt (fact_lines memory) 0);
  check bool "the block stays inside the bound" true
    (String.length memory.text <= bound);
  (* The wording config/prompts ships, so a line a missing section leaves
     is not taken for it. *)
  let shipped key values =
    match
      Keeper_memory_os_render.resolved_fragment_line
        (Keeper_memory_os_render.resolve_fragment ~variables:(List.map fst values) key)
        values
    with
    | Ok line -> line
    | Error failure -> failf "the shipped wording did not resolve: %s" failure
  in
  let lines = String.split_on_char '\n' memory.text in
  check string "the first line is the shipped header"
    (shipped Prompt_names.keeper_patch_walk_memory_header
       [ "fact_count", string_of_int total ])
    (List.hd lines);
  check string "the last line counts the facts left out, in the shipped wording"
    (shipped Prompt_names.keeper_patch_walk_memory_more
       [ "omitted", string_of_int (total - shown) ])
    (List.nth lines (shown + 1));
  check int "and nothing follows it" (shown + 2) (List.length lines)
;;

(* The walk's instructions come first, then the host's persona, then the
   memory the walk was taken with; the event is the user message and never
   part of the system prompt. *)
let test_system_prompt_order () =
  check string "instructions, then persona"
    "WALK INSTRUCTIONS\n\n<persona>\nHOST PERSONA\n</persona>"
    (Run.system_prompt ~instructions:"WALK INSTRUCTIONS" ~persona:"HOST PERSONA"
       ~memory:None);
  check string "a blank persona is left out" "WALK INSTRUCTIONS"
    (Run.system_prompt ~instructions:"WALK INSTRUCTIONS" ~persona:"  " ~memory:None);
  let memory = Memory.render ~facts:[ memory_fact "the launch is on Friday" ] in
  check string "the memory comes last, in its own tag"
    ("WALK INSTRUCTIONS\n\n<persona>\nHOST PERSONA\n</persona>\n\n<keeper_memory>\n"
     ^ memory.text
     ^ "\n</keeper_memory>")
    (Run.system_prompt ~instructions:"WALK INSTRUCTIONS" ~persona:"HOST PERSONA"
       ~memory:(Some memory));
  with_temp_dir "patch-walk-memory-prompt-" (fun base_path ->
    Eio_main.run (fun _env ->
      let seen = ref "" in
      let drive ~workspace:_ ~system_prompt ~goal:_ ~tools:_ =
        seen := system_prompt;
        Ok (Ending.Walk_text "done")
      in
      ignore
        (run_case ~memory ~drive ~pool:(Run.For_testing.pool ~max_concurrent:1) ~base_path ());
      check bool "a run given a memory puts it in the system prompt" true
        (String.ends_with
           ~suffix:("<keeper_memory>\n" ^ memory.text ^ "\n</keeper_memory>")
           !seen)));
  with_temp_dir "patch-walk-prompt-" (fun base_path ->
    Eio_main.run (fun _env ->
      let seen = ref ("", "") in
      let drive ~workspace:_ ~system_prompt ~goal ~tools:_ =
        seen := (system_prompt, goal);
        Ok (Ending.Walk_text "done")
      in
      ignore (run_case ~drive ~pool:(Run.For_testing.pool ~max_concurrent:1) ~base_path ());
      let system_prompt, goal = !seen in
      check string "the run gets that system prompt"
        "WALK INSTRUCTIONS\n\n<persona>\nHOST PERSONA\n</persona>" system_prompt;
      check string "the event is the user message" "EVENT TEXT" goal))
;;

(* A patch walk takes only its own input, and its input goes to no other
   owner. *)
let test_owner_and_input_pair () =
  let owner =
    Keeper_turn_driver.For_testing.patch_walk_owner ~patch_id ~walk_id:(slug "lookup")
      ~host:host_name
  in
  let pairs walk_owner input =
    Result.is_ok (Keeper_turn_driver.For_testing.walk_input_pairing walk_owner input)
  in
  let open Keeper_request_source in
  check bool "a patch walk takes its event" true (pairs owner (Sessionless Patch_walk));
  List.iter
    (fun input -> check bool "a patch walk takes nothing else" false (pairs owner input))
    [ Sessionless Fork_snapshot; Sessionless Completion_review;
      Keeper_history { trace_id = "trace-1" } ];
  check bool "a one-shot walk does not take a patch walk's event" false
    (pairs Keeper_walk_owner.One_shot_walk (Sessionless Patch_walk));
  (* A patch walk stays on its host's own assignment, as a fork walk does. *)
  match Keeper_walk_owner.spill_of_walk_owner owner with
  | Runtime.Own_assignment_only -> ()
  | Runtime.Operator_keeper_spill -> fail "a patch walk spilled into the spare lane"
;;

(* With one slot, a second run waits for the first to end, and then runs. Its
   host is read only then, so it starts on what the host is at that time. *)
let test_a_full_pool_waits () =
  with_temp_dir "patch-walk-pool-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let first_started, set_first_started = Eio.Promise.create () in
      let release_first, set_release_first = Eio.Promise.create () in
      let second_started = ref false in
      let host_read = ref false in
      let read_host () =
        host_read := true;
        host
      in
      let first ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Eio.Promise.resolve set_first_started ();
        Eio.Promise.await release_first;
        Ok (Ending.Walk_text "first")
      in
      let second ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        second_started := true;
        Ok (Ending.Walk_text "second")
      in
      Eio.Switch.run (fun sw ->
        let a = Eio.Fiber.fork_promise ~sw (fun () -> run_case ~drive:first ~pool ~base_path ()) in
        Eio.Promise.await first_started;
        let b = Eio.Fiber.fork_promise ~sw (fun () ->
          run_case ~read_host ~drive:second ~pool ~base_path ()) in
        for _ = 1 to 20 do Eio.Fiber.yield () done;
        check bool "the second run has not started" false !second_started;
        check bool "the second run has not read its host" false !host_read;
        check bool "the second run has not ended" true (Option.is_none (Eio.Promise.peek b));
        Eio.Promise.resolve set_release_first ();
        let a = Eio.Promise.await_exn a and b = Eio.Promise.await_exn b in
        check string "the first answered" "answered first" (outcome_label a.Run.outcome);
        check string "the second answered after waiting" "answered second"
          (outcome_label b.Run.outcome))))
;;

(* The run's base exists while the model runs and is gone after, whether the
   run answered or raised; a raise gives its pool slot back. *)
let test_the_run_base_is_removed () =
  with_temp_dir "patch-walk-base-" (fun base_path ->
    Eio_main.run (fun env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let during = ref None in
      let drive ~workspace ~system_prompt:_ ~goal:_ ~tools:_ =
        let path = Keeper_isolated_walk.canonical_walk_base workspace in
        during := Some (path, Sys.file_exists path);
        Ok (Ending.Walk_text "done")
      in
      let finished = run_case ~drive ~pool ~base_path () in
      (match !during with
       | Some (path, existed) ->
         check bool "the base existed during the run" true existed;
         check bool "the base is gone after" false (Sys.file_exists path)
       | None -> fail "the model run did not start");
      check bool "the clean-up succeeded" true (Result.is_ok finished.Run.cleanup);
      check (list string) "no run base is left" [] (entries (runs_dir ~base_path));
      let raising ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ = failwith "model run raised" in
      (match run_case ~drive:raising ~pool ~base_path () with
       | (_ : Run.finished) -> fail "the raise was swallowed"
       | exception Failure _ -> ());
      check (list string) "no run base is left after a raise" [] (entries (runs_dir ~base_path));
      let again =
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
          run_case ~drive:(answering "again") ~pool ~base_path ())
      in
      check string "the slot came back" "answered again" (outcome_label again.Run.outcome)))
;;

let looking =
  match Url_host.of_name "docs.example.com" with
  | Ok site -> { (walk ~tools:[ Laws.Browser_look ] ()) with sites = [ site ] }
  | Error detail -> failf "site refused: %s" detail
;;

(* What a walk opened is closed when it ends, answered or raised. A run that the
   server's stop cancels leaves it: the run that takes its place has the same
   task space. *)
let test_what_a_walk_opened_is_closed () =
  with_temp_dir "patch-walk-browser-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let closed = ref 0 in
      let session =
        { Look.ready = (fun () -> ())
        ; browse = (fun (_ : string) -> fail "this model opens nothing")
        ; finish = (fun () -> incr closed)
        }
      in
      let run drive = run_case ~walk:looking ~session ~drive ~pool ~base_path () in
      ignore (run (answering "found") : Run.finished);
      check int "after an answer" 1 !closed;
      (match run (fun ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ -> failwith "raised") with
       | (_ : Run.finished) -> fail "the raise was swallowed"
       | exception Failure _ -> ());
      check int "after a raise" 2 !closed;
      (match
         Eio.Cancel.sub (fun cancel ->
           run (fun ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ ->
             Eio.Cancel.cancel cancel Exit;
             Eio.Fiber.check ();
             Ok (Ending.Walk_text "late")))
       with
       | (_ : Run.finished) -> fail "the run was not cancelled"
       | exception Eio.Cancel.Cancelled _ -> ());
      check int "not after the server's stop" 2 !closed))
;;

(* The browser gets ready while the model thinks, and is closed once it was
   ready, also when the model ended first. A walk that opens no pages has none
   to get ready. *)
let test_the_browser_gets_ready_beside_the_model () =
  with_temp_dir "patch-walk-ready-" (fun base_path ->
    Eio_main.run (fun env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let happens ~walk ends =
        let happened = ref [] in
        let did what = happened := what :: !happened in
        let thinks, think = Eio.Promise.create () in
        let session =
          { Look.ready =
              (fun () ->
                did "gets ready";
                Eio.Promise.await thinks;
                did "is ready")
          ; browse = (fun (_ : string) -> fail "this model opens nothing")
          ; finish = (fun () -> did "is closed")
          }
        in
        let drive ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
          did "the model thinks";
          Eio.Promise.resolve think ();
          ends ()
        in
        (match
           Eio.Time.with_timeout (Eio.Stdenv.clock env) 5. (fun () ->
             match run_case ~walk ~session ~drive ~pool ~base_path () with
             | (_ : Run.finished) -> Ok ()
             | exception Failure _ -> Ok ())
         with
         | Ok () -> ()
         | Error `Timeout -> fail "the browser and the model waited for each other");
        List.rev !happened
      in
      let beside = [ "gets ready"; "the model thinks"; "is ready"; "is closed" ] in
      check (list string) "an answer" beside (happens ~walk:looking (fun () -> Ok (Ending.Walk_text "found")));
      check (list string) "a raise" beside (happens ~walk:looking (fun () -> failwith "raised"));
      check (list string) "no pages" [ "the model thinks"; "is closed" ]
        (happens ~walk:(walk ()) (fun () -> Ok (Ending.Walk_text "found")))))
;;

(* A run that is started again has the space of the one it replaces, and no
   other run has it. *)
let test_a_run_has_its_own_task_space () =
  let name run_id = Run.For_testing.space_name ~walk:looking ~run_id in
  check string "the same run" (name "0123456789abcdef") (name "0123456789abcdef");
  check bool "another run" false (String.equal (name "0123456789abcdef") (name "fedcba9876543210"))
;;

(* A walk that opens pages does not take the slot that the review of a guest's
   answer waits for. *)
let test_a_looking_walk_leaves_the_other_slots () =
  with_temp_dir "patch-walk-looking-slot-" (fun base_path ->
    Eio_main.run (fun env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let looks, set_looks = Eio.Promise.create () in
      let seen, set_seen = Eio.Promise.create () in
      let looks_on ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Eio.Promise.resolve set_looks ();
        Eio.Promise.await seen;
        Ok (Ending.Walk_text "found")
      in
      Eio.Switch.run (fun sw ->
        let looking =
          Eio.Fiber.fork_promise ~sw (fun () ->
            run_case ~walk:looking ~drive:looks_on ~pool ~base_path ())
        in
        Eio.Promise.await looks;
        let other =
          Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
            run_case ~drive:(answering "at once") ~pool ~base_path ())
        in
        check string "the other walk answered meanwhile" "answered at once"
          (outcome_label other.Run.outcome);
        Eio.Promise.resolve set_seen ();
        check string "and the looking one after" "answered found"
          (outcome_label (Eio.Promise.await_exn looking).Run.outcome))))
;;

let required_tools_error reason =
  Keeper_required_tools.to_core_error { Keeper_required_tools.runtime_id = "lane.candidate"; reason }
;;

let native_none_refused =
  required_tools_error Keeper_required_tools.Native_tools_cannot_be_disabled
;;

(* The failure of a lane whose candidates ended with [attempts], returning the
   last one's error. *)
let lane_failure ?(held = []) attempts =
  { Keeper_turn_driver.error = List.nth attempts (List.length attempts - 1)
  ; attempt_errors = attempts
  ; held
  }
;;

let ending_label failure =
  match Ending.of_failure failure with
  | Laws.Walk_refused -> "refused"
  | Laws.Walk_too_large Laws.Size_context_overflow -> "too large for the window"
  | Laws.Walk_too_large Laws.Size_body_refused -> "too large a body"
  | Laws.Walk_held until -> Printf.sprintf "held until %.0f" until
  | Laws.Walk_stopped (_ : Laws.model_stop) -> "stopped"
  | Laws.Walk_crashed -> "crashed"
  | Laws.Walk_answer (_ : string) -> "answer"
;;

let waiting until = { Keeper_runtime_walk_evidence.runtime_id = "busy.model"; until }

let window_overflow =
  Agent_core.Error.Api
    (Agent_core.Retry.ContextOverflow { message = "the window is full"; limit = None })
;;

let body_refused =
  Agent_core.Error.Api
    (Agent_core.Retry.InvalidRequest
       { message = "the body is too large"
       ; reason = Agent_core.Retry.Request_body_refused_by_provider { status = 413 }
       })
;;

(* A walk is refused only when every candidate refused it. One that failed
   some other way could have run the walk, whatever the last candidate said. *)
let test_only_a_whole_lane_of_refusals_is_a_refusal () =
  let down = Agent_core.Error.Internal "provider down" in
  let no_tools = required_tools_error Keeper_required_tools.Model_tools_disabled in
  check string "every candidate refused" "refused"
    (ending_label (lane_failure [ no_tools; native_none_refused ]));
  check string "one was down before the last refused" "crashed"
    (ending_label (lane_failure [ down; native_none_refused ]));
  check string "the last was down after one refused" "crashed"
    (ending_label (lane_failure [ native_none_refused; down ]))
;;

(* The other two ends a lane can state for this input: a smaller input is
   needed, or a provider named the time to ask it again. Either is lost as
   soon as one candidate could simply be asked again. *)
let test_a_lane_says_what_would_let_the_walk_run () =
  let down = Agent_core.Error.Internal "provider down" in
  let ends ?held attempts = ending_label (lane_failure ?held attempts) in
  check string "the window was too small" "too large for the window" (ends [ window_overflow ]);
  check string "the body was too large" "too large a body" (ends [ body_refused ]);
  check string "a refusal beside a size" "too large for the window"
    (ends [ native_none_refused; window_overflow; body_refused ]);
  check string "a size, and one that was down" "crashed" (ends [ window_overflow; down ]);
  check string "the soonest of the stated times" "held until 20"
    (ends ~held:[ waiting 30.0; waiting 20.0; waiting 40.0 ] [ native_none_refused ]);
  check string "a size beside a stated time" "held until 20"
    (ends ~held:[ waiting 20.0 ] [ window_overflow ]);
  check string "one was down beside a stated time" "crashed"
    (ends ~held:[ waiting 20.0 ] [ native_none_refused; down ]);
  check string "every candidate waits and none was called" "held until 20"
    (ending_label
       { Keeper_turn_driver.error = down; attempt_errors = []; held = [ waiting 20.0 ] });
  check string "a time that never comes" "crashed"
    (ends ~held:[ waiting 20.0; waiting Float.infinity ] [ native_none_refused ])
;;

(* Which error of one candidate is a refusal, and how each ends the run:
   [Failed Runtime_refused] for a refusal, a walk error for any other. *)
let test_refusals_end_as_runtime_refused () =
  let ends error = ending_label (lane_failure [ error ]) in
  check string "native tools that cannot be turned off" "refused" (ends native_none_refused);
  check string "an installed client that keeps its own tools" "refused"
    (ends
       (required_tools_error
          (Keeper_required_tools.Installed_client_keeps_native_tools "the client is too old")));
  check string "a model that carries no tools" "refused"
    (ends (required_tools_error Keeper_required_tools.Model_tools_disabled));
  check string "a binding that carries no tools" "refused"
    (ends (required_tools_error Keeper_required_tools.Binding_tools_unsupported));
  check string "a run given no tools" "crashed"
    (ends (required_tools_error Keeper_required_tools.No_tools_supplied));
  let undecided =
    [ Keeper_account_refusal.Authorization_zone_uncertain
    ; Keeper_account_refusal.Authorization_not_bootstrapped
    ]
  in
  List.iter
    (fun refusal ->
       let expected =
         if List.exists (Keeper_account_refusal.equal refusal) undecided then "crashed"
         else "refused"
       in
       check string (Keeper_account_refusal.to_string refusal) expected
         (ends (Keeper_account_refusal.core_error refusal)))
    Keeper_account_refusal.all;
  check string "any other error" "crashed" (ends (Agent_core.Error.Internal "boom"));
  with_temp_dir "patch-walk-refused-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let outcome drive = outcome_label (run_case ~drive ~pool ~base_path ()).Run.outcome in
      let refusing ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Error (lane_failure [ native_none_refused ])
      in
      check string "every candidate refused" "failed runtime_refused" (outcome refusing);
      let failing ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Error (lane_failure [ Agent_core.Error.Internal "boom" ])
      in
      check string "a failed request" "failed walk_error" (outcome failing);
      check string "no complete answer" "failed walk_error" (outcome (cut Ending.Unfinished));
      check string "the window filled while it answered" "failed input_too_large context_overflow"
        (outcome (cut Ending.Window_full));
      check string "the output limit" "failed model_stopped output_limit"
        (outcome (cut (Ending.Model_stop Laws.Stop_output_limit)));
      let waits ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Error (lane_failure ~held:[ waiting 20.0 ] [ native_none_refused ])
      in
      check string "a provider's stated time" "failed provider_held 20" (outcome waits);
      check string "an answer" "answered ANSWER" (outcome (answering "ANSWER"));
      check (list string) "no run base is left" [] (entries (runs_dir ~base_path))))
;;

(* ── Review ───────────────────────────────────────────────────────── *)

let review_host_name = "review-host"

let review_host =
  Run.For_testing.host ~name:review_host_name ~runtime_id:"fixture.review-runtime"
    ~persona:"REVIEWER PERSONA" ~keeper_always_allow:false
;;

let checker () =
  { Patchbay_walks.id = slug "checker"
  ; keeper = review_host_name
  ; tools = []
  ; memory = Laws.Memory_none
  ; sites = []
  ; runtime = None
  ; review = None
  ; instructions = "REVIEW INSTRUCTIONS"
  }
;;

(* The walk under review: it searches, and names [checker]. *)
let reviewed () = { (walk ()) with review = Some (slug "checker") }
let reviewer ?memory () = { Run.walk = checker (); memory }
let pass = `Assoc [ "verdict", `String "pass" ]
let block reason = `Assoc [ "verdict", `String "block"; "reason", `String reason ]

let tool_names tools =
  List.map (fun (tool : Agent_core.Tool.t) -> tool.Agent_core.Tool.schema.name) tools
;;

(* A reviewer's model run: it sends [calls] to the verdict tool it was
   given, in order, and ends as [ending]. *)
let judging ?(ending = Ending.Turn_ended) calls ~workspace:_ ~system_prompt:_ ~goal:_ ~tools =
  (match
     List.find_opt
       (fun (tool : Agent_core.Tool.t) ->
          String.equal tool.Agent_core.Tool.schema.name Verdict.name)
       tools
   with
   | None -> fail "the reviewer was not given the verdict tool"
   | Some tool ->
     List.iter
       (fun input -> ignore (Agent_core.Tool.execute tool input : Agent_core.Types.tool_result))
       calls);
  Ok ending
;;

let review_case ?(walk = reviewed ()) ?(reviewer = reviewer ()) ?(drive = answering "DRAFT")
    ~review_drive ~pool ~base_path () =
  run_case ~walk ~reviewer ~review_drive ~reviewer_host:(fun () -> review_host) ~drive ~pool
    ~base_path ()
;;

(* What the verdict tool reads of one call. A call it cannot read records
   nothing. *)
let test_what_a_verdict_call_holds () =
  let read input =
    match Verdict.verdict_of_input input with
    | Ok Laws.Pass -> "pass"
    | Ok (Laws.Block Laws.Private_record) -> "block private_record"
    | Ok (Laws.Block Laws.Another_person) -> "block another_person"
    | Ok (Laws.Block Laws.Secret) -> "block secret"
    | Ok (Laws.Block Laws.Internal_id) -> "block internal_id"
    | Ok (Laws.Block Laws.Off_instructions) -> "block off_instructions"
    | Error (_ : string) -> "refused"
  in
  check string "pass" "pass" (read pass);
  List.iter
    (fun reason -> check string reason ("block " ^ reason) (read (block reason)))
    [ "private_record"; "another_person"; "secret"; "internal_id"; "off_instructions" ];
  check string "block without a reason" "refused" (read (`Assoc [ "verdict", `String "block" ]));
  check string "pass with a reason" "refused"
    (read (`Assoc [ "verdict", `String "pass"; "reason", `String "secret" ]));
  check string "a reason no law names" "refused" (read (block "rude"));
  check string "a verdict no law names" "refused" (read (`Assoc [ "verdict", `String "maybe" ]));
  check string "no verdict" "refused" (read (`Assoc []));
  check string "a member the tool does not read" "refused"
    (read (`Assoc [ "verdict", `String "pass"; "draft", `String "REWRITTEN" ]));
  check string "a pass and a block in one call" "refused"
    (read (`Assoc [ "verdict", `String "pass"; "verdict", `String "block" ]));
  check string "the same verdict twice in one call" "refused"
    (read (`Assoc [ "verdict", `String "pass"; "verdict", `String "pass" ]));
  check string "not an object" "refused" (read (`String "pass"))
;;

(* The names a reviewer is shown in the tool's definition are the ones the
   tool reads. *)
let test_the_verdict_definition_lists_what_the_tool_reads () =
  let schema = (Tool_definition_embedded.load Verdict.name).Tool_definition_toml.schema in
  let enum param =
    match
      Yojson.Safe.Util.(
        schema.Masc_domain.input_schema |> member "properties" |> member param |> member "enum")
    with
    | `List names ->
      List.map
        (function
          | `String name -> name
          | other -> failf "enum holds %s" (Yojson.Safe.to_string other))
        names
    | other -> failf "%s has no enum: %s" param (Yojson.Safe.to_string other)
  in
  List.iter
    (fun name ->
       match Verdict.verdict_of_input (`Assoc [ "verdict", `String name; "reason", `String "secret" ]),
             Verdict.verdict_of_input (`Assoc [ "verdict", `String name ])
       with
       | Ok _, _ | _, Ok _ -> ()
       | Error _, Error _ -> failf "the tool reads no verdict named %s" name)
    (enum "verdict");
  check (list string) "every block reason, and no other"
    [ "private_record"; "another_person"; "secret"; "internal_id"; "off_instructions" ]
    (enum "reason");
  List.iter
    (fun reason ->
       match Verdict.verdict_of_input (block reason) with
       | Ok (Laws.Block _) -> ()
       | Ok Laws.Pass | Error _ -> failf "the tool does not read the reason %s" reason)
    (enum "reason")
;;

(* A reviewed walk's answer leaves only when its review ended with exactly
   one verdict, and that one is a pass. *)
let test_only_one_pass_sends_the_draft () =
  with_temp_dir "patch-walk-review-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let ends ?walk ?reviewer ?drive review_drive =
        outcome_label
          (review_case ?walk ?reviewer ?drive ~review_drive ~pool ~base_path ()).Run.outcome
      in
      check string "one pass" "answered_reviewed DRAFT" (ends (judging [ pass ]));
      check string "one block" "blocked secret" (ends (judging [ block "secret" ]));
      check string "no verdict" "failed review_no_verdict" (ends (judging []));
      check string "a call the tool could not read is no verdict" "failed review_no_verdict"
        (ends (judging [ `Assoc [ "verdict", `String "block" ] ]));
      check string "two passes" "failed review_many_verdicts" (ends (judging [ pass; pass ]));
      check string "a pass, then a block" "failed review_many_verdicts"
        (ends (judging [ pass; block "secret" ]));
      check string "a pass from a review that was cut" "failed review_error"
        (ends (judging ~ending:(Ending.Turn_cut Ending.Unfinished) [ pass ]));
      check string "a pass from a reviewer whose model stopped" "failed review_error"
        (ends (judging ~ending:(Ending.Turn_cut (Ending.Model_stop Laws.Stop_withheld)) [ pass ]));
      check string "a pass from a reviewer whose window filled"
        "failed input_too_large context_overflow"
        (ends (judging ~ending:(Ending.Turn_cut Ending.Window_full) [ pass ]));
      let then_failed calls failure ~workspace ~system_prompt ~goal ~tools =
        ignore (judging calls ~workspace ~system_prompt ~goal ~tools);
        Error failure
      in
      check string "a pass from a review whose lane failed" "failed review_error"
        (ends (then_failed [ pass ] (lane_failure [ Agent_core.Error.Internal "boom" ])));
      check string "every candidate refused the review" "failed review_runtime_refused"
        (ends (then_failed [ pass ] (lane_failure [ native_none_refused ])));
      check string "the draft was too large for the reviewer"
        "failed input_too_large body_refused"
        (ends (then_failed [] (lane_failure [ body_refused ])));
      check string "the reviewer's provider stated a time" "failed provider_held 20"
        (ends (then_failed [] (lane_failure ~held:[ waiting 20.0 ] [ native_none_refused ])));
      (* An Agent Core run reports a turn the provider closed with no content
         as a failure. After a verdict it is the reviewer with nothing to
         add. *)
      let empty_turn stop_reason =
        lane_failure
          [ Agent_core.Error.Provider
              (Llm_provider.Error.EmptyCompletion
                 { provider = "fixture"; stop_reason; detail = "empty assistant turn" })
          ]
      in
      let nothing_said = empty_turn Llm_provider.Types.EndTurn in
      check string "a pass, then a turn closed with nothing said" "answered_reviewed DRAFT"
        (ends (then_failed [ pass ] nothing_said));
      check string "a block, then a turn closed with nothing said" "blocked secret"
        (ends (then_failed [ block "secret" ] nothing_said));
      check string "two passes, then a turn closed with nothing said"
        "failed review_many_verdicts"
        (ends (then_failed [ pass; pass ] nothing_said));
      check string "nothing said and no verdict" "failed review_error"
        (ends (then_failed [] nothing_said));
      check string "a pass, then an empty turn the provider cut short" "failed review_error"
        (ends (then_failed [ pass ] (empty_turn Llm_provider.Types.MaxTokens)));
      check (list string) "no run base is left" [] (entries (runs_dir ~base_path))))
;;

(* The reviewer is the walk the reviewed walk names. Without it, or with
   another, the draft is not sent; and a walk that did not answer is not
   reviewed. *)
let test_only_the_named_reviewer_reviews () =
  with_temp_dir "patch-walk-reviewer-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let reviews = ref 0 in
      let counting ~workspace ~system_prompt ~goal ~tools =
        incr reviews;
        judging [ pass ] ~workspace ~system_prompt ~goal ~tools
      in
      let label (finished : Run.finished) = outcome_label finished.Run.outcome in
      check string "no reviewer was given" "failed review_runtime_refused"
        (label
           (run_case ~walk:(reviewed ()) ~review_drive:counting ~drive:(answering "DRAFT") ~pool
              ~base_path ()));
      let stranger = { (reviewer ()) with Run.walk = { (checker ()) with id = slug "stranger" } } in
      check string "another walk was given as the reviewer" "failed review_runtime_refused"
        (label (review_case ~reviewer:stranger ~review_drive:counting ~pool ~base_path ()));
      check string "the walk did not answer" "failed walk_error"
        (label
           (review_case ~drive:(cut Ending.Unfinished) ~review_drive:counting ~pool ~base_path ()));
      check int "no review ran" 0 !reviews;
      check string "a walk that names no reviewer is not reviewed" "answered ANSWER"
        (label
           (run_case ~walk:(walk ()) ~reviewer:(reviewer ()) ~review_drive:counting
              ~drive:(answering "ANSWER") ~pool ~base_path ()));
      check int "still no review ran" 0 !reviews))
;;

let connector_answer_case ~review_drive ~pool ~base_path () =
  Run.For_testing.review_connector_answer ~review_drive ~reviewer:(reviewer ())
    ~reviewer_host:(fun () -> review_host) ~pool ~base_path ~config_dir:None ~patch_id
    ~event:"GUEST WORDS" ~draft:"ANSWER" ~record_tool_call:ignore
;;

(* The Keeper's own turn wrote a connector answer, so only the reviewer runs. It
   is told what the guest wrote and the answer, and the answer leaves on one
   pass alone. *)
let test_a_connector_answer_needs_one_pass () =
  with_temp_dir "patch-walk-guest-answer-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let ends review_drive =
        outcome_label (connector_answer_case ~review_drive ~pool ~base_path ()).Run.outcome
      in
      let seen = ref [] in
      check string "one pass" "answered_reviewed ANSWER"
        (ends (fun ~workspace ~system_prompt ~goal ~tools ->
           seen := (goal, tool_names tools) :: !seen;
           judging [ pass ] ~workspace ~system_prompt ~goal ~tools));
      (match !seen with
       | [ goal, tools ] ->
         check (list string) "the reviewer holds the verdict tool alone" [ Verdict.name ] tools;
         List.iter
           (fun text ->
              check bool ("the reviewer is told " ^ text) true
                (String_util.contains_substring goal text))
           [ "GUEST WORDS"; "ANSWER" ]
       | [] | _ :: _ :: _ -> fail "the reviewer runs once");
      check string "one block" "blocked private_record"
        (ends (judging [ block "private_record" ]));
      check string "no verdict" "failed review_no_verdict" (ends (judging []));
      check string "two passes" "failed review_many_verdicts" (ends (judging [ pass; pass ]));
      check (list string) "no run base is left" [] (entries (runs_dir ~base_path))))
;;

(* Walks and the reviews of connector answers share the slots. *)
let test_a_connector_answer_waits_for_a_slot () =
  with_temp_dir "patch-walk-guest-answer-pool-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let walk_started, set_walk_started = Eio.Promise.create () in
      let release_walk, set_release_walk = Eio.Promise.create () in
      let walking ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
        Eio.Promise.resolve set_walk_started ();
        Eio.Promise.await release_walk;
        Ok (Ending.Walk_text "walked")
      in
      let review_started = ref false in
      let reviewing ~workspace ~system_prompt ~goal ~tools =
        review_started := true;
        judging [ pass ] ~workspace ~system_prompt ~goal ~tools
      in
      Eio.Switch.run (fun sw ->
        let walked =
          Eio.Fiber.fork_promise ~sw (fun () -> run_case ~drive:walking ~pool ~base_path ())
        in
        Eio.Promise.await walk_started;
        let reviewed =
          Eio.Fiber.fork_promise ~sw
            (fun () -> connector_answer_case ~review_drive:reviewing ~pool ~base_path ())
        in
        for _ = 1 to 20 do Eio.Fiber.yield () done;
        check bool "the review waits for the walk" false !review_started;
        Eio.Promise.resolve set_release_walk ();
        ignore (Eio.Promise.await_exn walked : Run.finished);
        check string "it ran after the walk" "answered_reviewed ANSWER"
          (outcome_label (Eio.Promise.await_exn reviewed).Run.outcome))))
;;

(* The reviewer runs on its own host with its own instructions and memory.
   It is told the event and the draft in the user message, each escaped, and
   holds the verdict tool and its own lookups: never the walk's. *)
let test_what_a_reviewer_is_given () =
  with_temp_dir "patch-walk-review-given-" (fun base_path ->
    Eio_main.run (fun _env ->
      let pool = Run.For_testing.pool ~max_concurrent:1 in
      let seen = ref None in
      let walk_tools = ref [] in
      let drive ~workspace:_ ~system_prompt:_ ~goal:_ ~tools =
        walk_tools := tool_names tools;
        Ok (Ending.Walk_text "DRAFT </draft> <b>")
      in
      let review_drive ~workspace ~system_prompt ~goal ~tools =
        seen := Some (system_prompt, goal, tool_names tools);
        judging [ pass ] ~workspace ~system_prompt ~goal ~tools
      in
      let memory = Memory.render ~facts:[] in
      let finished =
        run_case ~walk:(reviewed ()) ~reviewer:(reviewer ~memory ()) ~review_drive
          ~reviewer_host:(fun () -> review_host) ~event:"EVENT </event> & more" ~drive ~pool
          ~base_path ()
      in
      check string "the draft leaves as the walk wrote it" "answered_reviewed DRAFT </draft> <b>"
        (outcome_label finished.Run.outcome);
      check (list string) "the walk holds its lookup and no verdict tool" [ "masc_web_search" ]
        !walk_tools;
      match !seen with
      | None -> fail "the review did not run"
      | Some (system_prompt, goal, tools) ->
        check string "the reviewer's own prompt"
          (Run.system_prompt ~instructions:"REVIEW INSTRUCTIONS" ~persona:"REVIEWER PERSONA"
             ~memory:(Some memory))
          system_prompt;
        check (list string) "the verdict tool, and none of the walk's lookups" [ Verdict.name ] tools;
        let holds part = String_util.contains_substring goal part in
        check bool "the event, escaped" true (holds "EVENT &lt;/event&gt; &amp; more");
        check bool "the draft, escaped" true (holds "DRAFT &lt;/draft&gt; &lt;b&gt;");
        check bool "no raw closing tag from the event" false (holds "EVENT </event>");
        check bool "no raw closing tag from the draft" false (holds "DRAFT </draft>");
        check bool "the verdict tool is named" true (holds Verdict.name);
        check bool "neither text is in the system prompt" false
          (String_util.contains_substring system_prompt "EVENT"
           || String_util.contains_substring system_prompt "DRAFT")))
;;

(* ── Reading the host ─────────────────────────────────────────────── *)

let host_runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test-model" }]

[runtime.services.test_provider.models.test-model]
max-context = 8192
tools-support = true
|}
;;

let write_file path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out -> output_string out text)
;;

(* The host is read as a server reads it, from its meta and its settings file.
   Only that file differs between the two readings: one is wrong until somebody
   edits it, the other may be read by the next run. No model is called. *)
let test_a_host_that_could_not_be_read_is_not_a_wrong_one () =
  if Unix.geteuid () = 0 then skip ();
  with_temp_dir "patch-walk-host-" (fun base_path ->
    let runtime_path = Filename.concat base_path "runtime.toml" in
    write_file runtime_path host_runtime_toml;
    (match Runtime.init_default ~config_path:runtime_path with
     | Ok () -> ()
     | Error detail -> failf "runtime: %s" detail);
    Masc_test_deps.with_workspace base_path (fun () ->
      let config = Workspace.default_config base_path in
      let settings =
        Config_dir_resolver.keeper_toml_path_for_base_path ~base_path host_name
      in
      (match
         Masc_test_deps.meta_of_json_fixture
           (`Assoc [ "name", `String host_name; "trace_id", `String "trace-walk-host" ])
       with
       | Error detail -> failf "meta fixture: %s" detail
       | Ok meta ->
         (match Keeper_meta_store.replace_snapshot config meta with
          | Ok () -> ()
          | Error detail -> failf "meta: %s" detail));
      let endings () =
        Eio_main.run (fun _env ->
          let pool = Run.For_testing.pool ~max_concurrent:1 in
          let walked =
            Run.run ~pool ~config ~patch_id ~run_id:"walk-host" (walk ()) ~memory:None ~reviewer:None
              ~event:"EVENT TEXT" ~record_tool_call:ignore
          in
          let reviewed =
            Run.review_connector_answer ~pool ~config ~patch_id
              ~reviewer:{ Run.walk = { (checker ()) with keeper = host_name }; memory = None }
              ~event:"EVENT TEXT" ~draft:"DRAFT" ~record_tool_call:ignore
          in
          outcome_label walked.Run.outcome, outcome_label reviewed.Run.outcome)
      in
      write_file settings "[keeper]\ninstructions = [\n";
      check (pair string string) "settings that are wrong"
        ("failed runtime_refused", "failed review_runtime_refused")
        (endings ());
      write_file settings "[keeper]\ninstructions = \"Answer the question.\"\n";
      Unix.chmod settings 0o000;
      Fun.protect
        ~finally:(fun () -> Unix.chmod settings 0o644)
        (fun () ->
          check (pair string string) "settings that could not be read"
            ("failed walk_error", "failed review_error")
            (endings ()))))
;;

let () =
  run "keeper_patch_walk_run"
    [ ( "run"
      , [ test_case "only declared tools" `Quick test_only_declared_tools
        ; test_case "system prompt order" `Quick test_system_prompt_order
        ; test_case "the memory block" `Quick test_the_memory_block
        ; test_case "the memory block is bounded" `Quick test_the_memory_block_is_bounded
        ; test_case "the memory is read from the committed snapshot" `Quick
            test_the_memory_is_read_from_the_committed_snapshot
        ; test_case "owner and input pair" `Quick test_owner_and_input_pair
        ; test_case "a full pool waits" `Quick test_a_full_pool_waits
        ; test_case "the run base is removed" `Quick test_the_run_base_is_removed
        ; test_case "what a walk opened is closed" `Quick test_what_a_walk_opened_is_closed
        ; test_case "the browser gets ready beside the model" `Quick
            test_the_browser_gets_ready_beside_the_model
        ; test_case "a run has its own task space" `Quick test_a_run_has_its_own_task_space
        ; test_case "a looking walk leaves the other slots" `Quick
            test_a_looking_walk_leaves_the_other_slots
        ; test_case "only a whole lane of refusals is a refusal" `Quick
            test_only_a_whole_lane_of_refusals_is_a_refusal
        ; test_case "a lane says what would let the walk run" `Quick
            test_a_lane_says_what_would_let_the_walk_run
        ; test_case "refusals end as runtime_refused" `Quick test_refusals_end_as_runtime_refused
        ] )
    ; ( "review"
      , [ test_case "what a verdict call holds" `Quick test_what_a_verdict_call_holds
        ; test_case "the verdict definition lists what the tool reads" `Quick
            test_the_verdict_definition_lists_what_the_tool_reads
        ; test_case "only one pass sends the draft" `Quick test_only_one_pass_sends_the_draft
        ; test_case "only the named reviewer reviews" `Quick test_only_the_named_reviewer_reviews
        ; test_case "what a reviewer is given" `Quick test_what_a_reviewer_is_given
        ; test_case "a connector answer needs one pass" `Quick test_a_connector_answer_needs_one_pass
        ; test_case "a connector answer waits for a slot" `Quick test_a_connector_answer_waits_for_a_slot
        ] )
    ; ( "host"
      , [ test_case "a host that could not be read is not a wrong one" `Quick
            test_a_host_that_could_not_be_read_is_not_a_wrong_one
        ] )
    ]
;;
