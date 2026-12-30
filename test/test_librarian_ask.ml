(* One ask of a reading question (RFC librarian-call-only-proposes §7.1, §7.2,
   §13 G4) against a fake provider on loopback: a slot answers, refuses for
   the input's size, or says nothing; Memory bytes other than the log names
   end the ask before any call; a direct write that commits while the ask
   reads Memory is read again, not named diverged; and however long the ask
   waits for a seat, the body deadline is not shorter. *)

open Alcotest
open Masc
module Ask = Librarian_ask
module Machine = Librarian_machine
module Store = Librarian_store
module Read_result = Librarian_read_result
module Registry = Runtime_exact_output_registry
module Fixture = Exact_output_fixture
module Turn_log = Keeper_turn_log
module Turn_store = Keeper_turn_log_store
module Digest = Agent_core.Checkpoint_objects

let keeper_id = "keeper-a"
let session = "session-1"
let slot_id = "openrouter.z-ai-glm-5.3-flash"
let prompt = "You keep one Keeper's Memory."
let schema = `Assoc [ "type", `String "object" ]
let schemas = { Librarian_memory_lane.range = schema; item_alone = schema; room = schema }
let chat_text = "the release train leaves on Friday"
let claim = "the port is 8935"

(* The deadline every request of the fixture's provider carries, from its
   dispatch. *)
let body_deadline_s = 60.0

(* How many body deadlines pass on the ask's clock while its seat is held. *)
let waited_deadlines = 10.0

(* How often the test looks at the seat's queue. *)
let poll_s = 0.001

let boot_at = 100.0
let write_at = 101.0

let runtime_toml ~endpoint ~binding ~cli =
  let client_step, client =
    match cli with
    | None -> "", ""
    | Some command ->
      ( {|  { service = "claude-code", model = "claude-sonnet-5" },
|}
      , Printf.sprintf
          {|[providers.claude_code]
protocol = "claude-code"
command = "%s"
max-concurrent = 1
[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 200000
|}
          command )
  in
  Printf.sprintf
    {|[runtime]
default = "main"
[runtime.exact_output_lanes.librarian_memory]
steps = [
  { service = "openrouter", model = "z-ai/glm-5.3-flash" },
%s]
max_output_tokens = 1024
[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "%s"
connect-timeout-s = %.1f
exact-body-timeout-s = %.1f
%s
[providers.openrouter.credentials]
type = "env"
key = "OPENROUTER_API_KEY"
[runtime.orders.main]
steps = [{ service = "openrouter", model = "z-ai/glm-5.3-flash" }]
[runtime.services.openrouter.models."z-ai/glm-5.3-flash"]
tools-support = true
max-context = 128000
%s
|}
    client_step
    endpoint
    body_deadline_s
    body_deadline_s
    binding
    client
;;

let log_id =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let mark ~chat_bytes : Turn_log.mark =
  { trace = session
  ; closed_messages = 0
  ; session
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes
  ; external_rows = 0
  }
;;

let append path at_end line =
  match Turn_store.append ~path ~at_end (line, []) with
  | Ok appended -> appended
  | Error (_ : Turn_store.append_error) -> fail "the fixture's turn log was not written"
;;

(* One closed turn whose own items are one chat row. *)
let write_turn ~turns_dir ~base_dir =
  let speaker : Keeper_chat_store.speaker =
    { speaker_id = Some "owner"; speaker_name = Some "Owner"; speaker_authority = Owner }
  in
  Keeper_chat_store.append_user_message ~base_dir ~keeper_name:keeper_id ~content:chat_text ~speaker ();
  let chat_bytes = (Unix.stat (Keeper_chat_store.chat_path ~base_dir ~keeper_name:keeper_id)).st_size in
  let path = Turn_store.path_for_keepers_dir ~keepers_dir:turns_dir ~keeper_id in
  let started = append path 0 (Log_started { id = log_id; at = 50.0; mark = mark ~chat_bytes:0 }) in
  let opened =
    append path started.new_end
      (Opened
         { at = 51.0
         ; turn_ref = Ids.Turn_ref.make ~trace_id:session ~absolute_turn:1
         ; runtime = slot_id
         ; task = No_task
         ; stimuli = []
         ; baseline = mark ~chat_bytes:0
         })
  in
  ignore
    (append path opened.new_end
       (Closed
          { turn = opened.last_at
          ; at = 52.0
          ; outcome = Completed
          ; after = mark ~chat_bytes
          ; unattributed = []
          ; own = []
          })
     : Turn_store.appended)
;;

type fixture =
  { env : Ask.env
  ; place : Machine.place
  ; stores : Librarian_unit_content.stores
  ; lane : Librarian_memory_lane.t
  ; resolved : Registry.resolved_lane
  ; server : Fixture.test_server
  ; clock : float Eio.Time.clock_ty Eio.Resource.t (** The real clock. *)
  ; domain_mgr : Eio.Domain_manager.ty Eio.Resource.t
  }

(* A Keeper with one unread turn, and a registry whose one Librarian slot is
   a fake provider that answers with [reply]. *)
let with_fixture ?(binding = "") ?cli reply f =
  Eio_main.run
  @@ fun stdenv ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs stdenv);
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net stdenv in
  let clock = Eio.Stdenv.clock stdenv in
  Adopted_workspace.with_adopted None @@ fun () ->
  Masc_test_deps.with_process_env "OPENROUTER_API_KEY" (Some "synthetic-loopback") @@ fun () ->
  let root = Filename.temp_dir "librarian-ask-" "" in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () ->
      (match Registry.unpublish () with
       | Ok () -> ()
       | Error (_ : Registry.publication_error) -> fail "the fixture registry was not unpublished");
      Runtime_config_commit.For_testing.restore previous_runtime;
      Runtime_startup_state.set previous_startup;
      Llm_provider.Catalog_snapshot.publish previous_catalog;
      Fs_compat.remove_tree root)
  @@ fun () ->
  Llm_provider.Catalog_snapshot.reset ();
  let server = Fixture.start_server ~sw ~net ~clock (Fixture.Reply_with reply) in
  let config_path = Filename.concat root "runtime.toml" in
  Fs_compat.save_file config_path (runtime_toml ~endpoint:server.base_url ~binding ~cli);
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "runtime initialization: %s" detail);
  Server_runtime_bootstrap.publish_exact_output_registry ();
  let registry =
    match Registry.current () with
    | Ok registry -> registry
    | Error (_ : Registry.publication_error) -> fail "no registry was published"
  in
  let lane, resolved =
    match Librarian_memory_lane.resolve ~prompt ~answer_schemas:schemas registry with
    | Ok declared -> declared
    | Error why -> failf "the Librarian lane: %s" (Librarian_memory_lane.show_unavailable why)
  in
  let directory name =
    let path = Filename.concat root name in
    Fs_compat.mkdir_p path;
    path
  in
  let base_dir = directory "base" in
  let session_dir = directory "session" in
  let place : Machine.place =
    { memory_dir = directory "memory"; turns_dir = directory "turns"; keeper_id }
  in
  write_turn ~turns_dir:place.turns_dir ~base_dir;
  f
    { env = { net; clock; base_dir }
    ; place
    ; stores = { session_dir = (fun ~session:_ -> session_dir); base_path = base_dir; keeper_name = keeper_id }
    ; lane
    ; resolved
    ; server
    ; clock
    ; domain_mgr = Eio.Stdenv.domain_mgr stdenv
    }
;;

let input fixture tail : Ask.input =
  { place = fixture.place
  ; stores = fixture.stores
  ; tail
  ; lane = fixture.lane
  ; resolved = fixture.resolved
  ; asked = Read_range All
  ; bottom = Librarian_bottom.empty
  }
;;

(* A writer that holds no lane value, so its boot asks nothing. *)
let boot fixture =
  ref
    (Machine.booted fixture.place ~at:boot_at ~lane:None ~last_ask:0
       (Machine.boot fixture.place ~at:boot_at))
;;

(* The tail an open writer shows, as [Librarian_writer.status] does. *)
let tail_of (state : Machine.t ref) () : Librarian_log.line option =
  let value = !state in
  match value.state with
  | Idle { store; seen_turns = (_ : Machine.turn_version option) }
  | Asking { store; asking = (_ : Machine.asking) }
  | Resting store
  | Refused_at_bottom store -> Some (Store.tail store)
  | Stopped (_ : Store.stop) -> None
;;

let snapshot_path (place : Machine.place) =
  Keeper_memory_os_current_layout.path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id
;;

(* --- The fake provider --- *)

(* Each message of an OpenAI chat request: its role and its text. *)
let messages body =
  let open Yojson.Safe.Util in
  Yojson.Safe.from_string body
  |> member "messages"
  |> to_list
  |> List.map (fun message ->
    let text =
      match member "content" message with
      | `String text -> text
      | `List parts -> String.concat "" (List.map (fun part -> member "text" part |> to_string) parts)
      | _ -> fail "a message carries no text"
    in
    member "role" message |> to_string, text)
;;

(* What follows [label] on the question's line that starts with it. *)
let labelled label text =
  let prefix = label ^ ": " in
  match List.find_opt (String.starts_with ~prefix) (String.split_on_char '\n' text) with
  | Some line -> String.sub line (String.length prefix) (String.length line - String.length prefix)
  | None -> failf "the question has no %s line" label
;;

(* A model that reads the question and writes back its two halves, changing
   nothing. *)
let echo (_ : int) body =
  let text = String.concat "\n" (List.map snd (messages body)) in
  match Librarian_question_id.of_halves ~front:(labelled "question" text) ~back:(labelled "question-end" text) with
  | Some question ->
    `OK, Fixture.openai_response (Librarian_answer.to_json { question; ops = []; working_state = Keep })
  | None -> fail "the question's halves are not an id"
;;

let refuse status (_ : int) (_ : string) =
  status, {|{"error":{"message":"refused by the fixture","type":"invalid_request_error"}}|}
;;

(* --- What an ask ended with --- *)

let outcome_text : Librarian_slot_outcome.unanswered -> string = function
  | Refused (Sized Input_too_large) -> "Refused (Sized Input_too_large)"
  | Refused (Sized Output_over_reserve) -> "Refused (Sized Output_over_reserve)"
  | Refused (Sized Window_reached) -> "Refused (Sized Window_reached)"
  | Refused Unsized -> "Refused Unsized"
  | Silent Not_called -> "Silent Not_called"
  | Silent Unavailable -> "Silent Unavailable"
  | Silent Busy -> "Silent Busy"
  | Silent Overdue -> "Silent Overdue"
  | Silent Lost -> "Silent Lost"
  | Silent (Unusable rejection) -> "Silent (Unusable " ^ Librarian_answer.rejection_kind rejection ^ ")"
;;

let failed_text : Read_result.failed -> string = function
  | Raised -> "raised"
  | Flow_stopped -> "flow stopped"
  | Read_failed -> "read failed"
;;

let hex (digest : Digest.digest) = (digest :> string)

let fault_text : Librarian_snapshot_fault.t -> string = function
  | Absent -> "absent"
  | Not_a_snapshot_file -> "not a snapshot file"
  | Not_read -> "not read"
;;

let result_text : Read_result.t -> string = function
  | Answered { slot; answer; question = _ } ->
    Printf.sprintf "answered by %s with %d ops" slot (List.length answer.ops)
  | Nothing_to_ask -> "nothing to ask"
  | No_answer { slots; question = _ } ->
    "no answer: "
    ^ String.concat "; "
        (List.map
           (fun ((key : Librarian_memory_lane.slot_key), outcome) -> key.id ^ " " ^ outcome_text outcome)
           slots)
  | Nothing_readable _ -> "nothing readable"
  | Span_unknown _ -> "span unknown"
  | Memory_diverged { expected; observed } ->
    Printf.sprintf "memory diverged: the log names %s, the file is %s" (hex expected) (hex observed)
  | Snapshot_fault fault -> "snapshot fault: " ^ fault_text fault
  | Input_fault _ -> "input fault"
  | Ask_failed failed -> "ask failed: " ^ failed_text failed
;;

let question_of : Read_result.t -> Read_result.question = function
  | Answered { question; _ } -> question
  | ( Nothing_to_ask | No_answer _ | Nothing_readable _ | Span_unknown _ | Memory_diverged _
    | Snapshot_fault _ | Input_fault _ | Ask_failed _ ) as result ->
    failf "no question was answered: %s" (result_text result)
;;

let answered = Printf.sprintf "answered by %s with 0 ops" slot_id

(* --- The cases --- *)

let reading_metric ?(operation = "read_range") ?(transport = "http") ~outcome metric detail () =
  let labels =
    [ "lane", "librarian_memory"; "operation", operation; "transport", transport
    ; "outcome", outcome; detail ]
  in
  Otel_metric_store.metric_value_or_zero (Keeper_metrics.to_string metric) ~labels ()
;;

let refusals ?(coverage = "unreported") status () =
  let labels =
    [ "lane", "librarian_memory"; "operation", "read_range"
    ; "coverage", coverage; "status_group", status ]
  in
  Otel_metric_store.metric_value_or_zero Keeper_metrics.(to_string MemoryModelHttpRefusals)
    ~labels ()
;;

(* Run through the real seat, one-shot parser, lane validator and capture.
   Only the command that would contact a supplier is replaced. *)
let test_cli_outcomes () =
  let module Slots = Exact_lane_slots in
  let module Exact = Agent_core.Exact_output in
  let exception Interrupted in
  with_fixture ~cli:"/usr/bin/true" echo
  @@ fun fixture ->
  let slots = Librarian_memory_lane.matching_slots fixture.lane fixture.resolved
    |> List.filter (function Slots.Cli_slot _ -> true | Http_slot _ -> false)
  in
  let requirement = Exact.make_output_requirement ~schema ~minimum_guarantee:Exact.Json_syntax in
  let proceed _ = Ok () in
  let invoke answer =
    let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ = Ok (answer ()) in
    Memory_lane_usage.observe Read_range (fun () ->
      Slots.walk ~runner ~net:fixture.env.net ~clock:fixture.env.clock ~base_dir:fixture.env.base_dir
        ~admission_class:Llm_provider.Admission_class.Standard ~messages:[] ~requirement
        ~cli_request:(Some { Slots.system_prompt = ""; prompt = "Return the decision." })
        ~before_measurement_dispatch:proceed ~on_measurement_terminal:proceed
        ~before_dispatch:proceed
        ~validate_http:(fun _ -> Exact.Reject_and_advance "unused")
        ~validate_cli:(fun json -> if json = `Assoc [] then Ok () else Error "unexpected key")
        ~before_cli_visit:(fun ~runtime_id:_ -> Ok ())
        ~on_failed:(fun ~failed:_ -> Ok ()) ~on_advance:(fun ~failed:_ ~next:_ -> Ok ())
        slots)
  in
  let outcomes = [ "accepted"; "rejected"; "failed"; "unresolved" ] in
  let read coverage outcome =
    reading_metric ~transport:"cli" ~outcome MemoryModelVisits ("coverage", coverage) ()
  in
  let expect label f =
    let deltas coverage =
      let before = List.map (read coverage) outcomes in
      fun () -> List.map2 (fun outcome n -> read coverage outcome -. n) outcomes before
    in
    let unreported, reported = deltas "unreported", deltas "reported" in
    f ();
    check (list (float 0.)) "the local runner supplies no usage" [0.; 0.; 0.; 0.] (reported ());
    check (list (float 0.)) ("one unreported visit, " ^ label)
      (List.map (fun name -> if String.equal name label then 1. else 0.) outcomes)
      (unreported ())
  in
  expect "rejected" (fun () -> ignore (invoke (fun () -> {|{"extra":1}|})));
  expect "failed" (fun () -> ignore (invoke (fun () -> "invalid JSON")));
  expect "unresolved" (fun () ->
    check_raises "an interrupted client still raises" Interrupted
      (fun () -> ignore (invoke (fun () -> raise Interrupted))));
  expect "accepted" (fun () ->
    match invoke (fun () -> "{}") with
    | Exact_lane_walk.Answered { value = Slots.Cli_answered _; _ } -> ()
    | Answered { value = Http_answered _; _ } | Exhausted _ | Stopped _ ->
      fail "the accepted CLI answer did not reach the caller");
  check int "no fallback or extra HTTP cost" 0 (Fixture.post_count fixture.server)
;;

let test_a_slot_answers () =
  let reply index body =
    let status, json = echo index body in
    let fields = Yojson.Safe.from_string json |> Yojson.Safe.Util.to_assoc in
    let usage =
      `Assoc [ "prompt_tokens", `Int 17; "completion_tokens", `Int 4; "total_tokens", `Int 21 ]
    in
    status, Yojson.Safe.to_string (`Assoc (("usage", usage) :: List.remove_assoc "usage" fields))
  in
  with_fixture reply
  @@ fun fixture ->
  let state = boot fixture in
  let visits = reading_metric ~outcome:"accepted" MemoryModelVisits ("coverage", "reported") in
  let tokens field = reading_metric ~outcome:"accepted" MemoryModelTokens ("field", field) () in
  let seen, inputs, outputs = visits (), tokens "input", tokens "output" in
  let result = Ask.run fixture.env (input fixture (tail_of state)) in
  check string "the slot answers" answered (result_text result);
  check (float 0.) "one metered range answer" 1. (visits () -. seen);
  check (float 0.) "reported input" 17. (tokens "input" -. inputs);
  check (float 0.) "reported output" 4. (tokens "output" -. outputs);
  check int "one unit was asked about" 1
    (match (question_of result).shown with
     | Range { units; _ } | Item_alone { units } -> List.length units);
  check int "one request" 1 (Fixture.post_count fixture.server);
  match Fixture.request_bodies fixture.server with
  | [ body ] ->
    let sent = messages body in
    check bool "no message is a system prompt" false
      (List.exists (fun (role, _) -> String.equal role "system") sent);
    (match sent with
     | (role, text) :: _ ->
       check string "the question is a user message" "user" role;
       check bool "the question's text starts with the lane's prompt" true
         (String.starts_with ~prefix:prompt text)
     | [] -> fail "the request carries no message")
  | bodies -> failf "%d requests reached the provider" (List.length bodies)
;;

(* A provider stop is evidence even when the body is empty. Neither a
   complete JSON value nor the declared reserve establishes usage. *)
let test_output_limit_usage () =
  let complete = `Assoc [ "prompt_tokens", `Int 27; "completion_tokens", `Int 14 ] in
  let partial = `Assoc [ "prompt_tokens", `Int 29 ] in
  let reply ~usage ~content _ _ =
    let message = `Assoc [ "role", `String "assistant"; "content", `String content ] in
    let choice =
      `Assoc [ "index", `Int 0; "message", message; "finish_reason", `String "length" ]
    in
    `OK, Yojson.Safe.to_string
      (`Assoc [ "id", `String "limit"; "model", `String "fixture"
              ; "choices", `List [ choice ]; "usage", usage ])
  in
  let check_stop ~content ~usage ~reported =
    with_fixture (reply ~usage ~content)
    @@ fun fixture ->
    let state = boot fixture in
    let visits outcome coverage =
      reading_metric ~outcome MemoryModelVisits ("coverage", coverage) ()
    in
    let tokens field =
      reading_metric ~outcome:"output_limit" MemoryModelTokens ("field", field) ()
    in
    let sample () =
      [ visits "output_limit" "reported"; visits "output_limit" "unreported"
      ; visits "failed" "reported"; visits "failed" "unreported"
      ; tokens "input"; tokens "output" ]
    in
    let prior = sample () in
    let read_refusals = refusals ~coverage:(if reported then "reported" else "unreported") "other" in
    let baseline = read_refusals () in
    let ask = input fixture (tail_of state) in
    let stopped (result : Read_result.t) =
      match result with
      | No_answer { question; slots } ->
        let expected = [ Librarian_slot_outcome.Refused (Sized Output_over_reserve) ] in
        if List.map snd slots <> expected
        then failf "unexpected slot verdict: %s" (result_text result);
        question.id, slots
      | Answered _ | Nothing_to_ask | Nothing_readable _ | Span_unknown _
      | Memory_diverged _ | Snapshot_fault _ | Input_fault _ | Ask_failed _ ->
        failf "unexpected terminal outcome: %s" (result_text result)
    in
    let question, slots = stopped (Ask.run fixture.env ask) in
    let bottom = Librarian_bottom.learn Librarian_bottom.empty With_memory question slots in
    let expected =
      if reported then [ 1.; 0.; 0.; 0.; 27.; 14. ] else [ 0.; 1.; 0.; 0.; 0.; 0. ]
    in
    let check_counts () =
      check (float 0.) "an output stop is not an HTTP refusal" baseline (read_refusals ());
      check (list (float 0.)) "only the reported pair enters the output-limit subtotal"
        expected (List.map2 ( -. ) (sample ()) prior)
    in
    check_counts ();
    let same, _ = stopped (Ask.run fixture.env { ask with bottom }) in
    check bool "the remembered stop belongs to this question" true
      (Librarian_question_id.equal question same);
    check int "remembering this stop consumes no second visit" 1 (Fixture.post_count fixture.server);
    check_counts ()
  in
  check_stop ~content:"" ~usage:complete ~reported:true;
  check_stop ~content:"{}" ~usage:complete ~reported:true;
  check_stop ~content:"{" ~usage:partial ~reported:false
;;

let test_a_size_refusal_is_the_slots_outcome () =
  with_fixture (refuse `Request_entity_too_large)
  @@ fun fixture ->
  let state = boot fixture in
  check string "the slot refused for the input's size"
    ("no answer: " ^ slot_id ^ " Refused (Sized Input_too_large)")
    (result_text (Ask.run fixture.env (input fixture (tail_of state))))
;;

(* §7.4 「묻기는 bottom 을 받는다」: a slot with a size fact under the
   question's id is not called, and its fact is its outcome. *)
let test_a_slot_with_a_fact_is_not_called () =
  with_fixture (refuse `Request_entity_too_large)
  @@ fun fixture ->
  let state = boot fixture in
  let refused = "no answer: " ^ slot_id ^ " Refused (Sized Input_too_large)" in
  let visits = reading_metric ~outcome:"failed" MemoryModelVisits ("coverage", "unreported") in
  let tokens = reading_metric ~outcome:"failed" MemoryModelTokens ("field", "input") in
  let seen, inputs, previous = visits (), tokens (), refusals "other" () in
  let first = Ask.run fixture.env (input fixture (tail_of state)) in
  check string "the first ask" refused (result_text first);
  check int "calls the slot" 1 (Fixture.post_count fixture.server);
  check (float 0.) "the HTTP refusal has no report" 1. (visits () -. seen);
  check (float 0.) "no estimate for the missing input" inputs (tokens ());
  let bottom =
    match first with
    | No_answer { question; slots } ->
      Librarian_bottom.learn Librarian_bottom.empty With_memory question.id slots
    | Answered _ | Nothing_to_ask | Nothing_readable _ | Span_unknown _ | Memory_diverged _
    | Snapshot_fault _ | Input_fault _ | Ask_failed _ -> fail "the first ask had an answer"
  in
  let again = Ask.run fixture.env { (input fixture (tail_of state)) with bottom } in
  check string "the same question again" refused (result_text again);
  check int "calls nothing" 1 (Fixture.post_count fixture.server);
  check (float 0.) "a remembered refusal costs no second visit" 1. (visits () -. seen);
  check (float 0.) "the size receipt is not counted again" 1. (refusals "other" () -. previous);
  let other_window =
    match first with
    | No_answer { question; slots } ->
      let previous =
        List.map
          (fun ((key : Librarian_memory_lane.slot_key), result) ->
             { key with window = key.window / 2 }, result)
          slots
      in
      Librarian_bottom.learn Librarian_bottom.empty With_memory question.id previous
    | Answered _ | Nothing_to_ask | Nothing_readable _ | Span_unknown _ | Memory_diverged _
    | Snapshot_fault _ | Input_fault _ | Ask_failed _ -> fail "expected a refusal"
  in
  let again = Ask.run fixture.env { (input fixture (tail_of state)) with bottom = other_window } in
  check string "new response" refused (result_text again);
  check int "same name, changed window" 2 (Fixture.post_count fixture.server);
  check (float 0.) "a fresh refusal counts again" 2. (visits () -. seen)
;;

let test_cli_replaced_before_walk () =
  with_fixture ~cli:"/usr/bin/true" (refuse `Request_entity_too_large)
  @@ fun fixture ->
  let state = boot fixture in
  let config_path = Filename.concat fixture.env.base_dir "replacement.toml" in
  Fs_compat.save_file config_path
    (runtime_toml ~endpoint:fixture.server.base_url ~binding:"" ~cli:(Some "/usr/bin/false"));
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "runtime replacement: %s" detail);
  let result = Ask.run fixture.env (input fixture (tail_of state)) in
  check int "the original HTTP slot is called" 1 (Fixture.post_count fixture.server);
  match result with
  | No_answer
      { slots =
          [ _, Refused (Sized Input_too_large)
          ; { id = "claude_code.claude-sonnet-5"; _ }, Silent Not_called
          ] as slots
      ; question = _
      } ->
    (match Librarian_bottom.fold fixture.lane slots with
     | Not_all -> ()
     | Input | All_not_input -> fail "the replacement did not give a size fact")
  | Answered _ | No_answer _ | Nothing_to_ask | Nothing_readable _ | Span_unknown _
  | Memory_diverged _ | Snapshot_fault _ | Input_fault _ | Ask_failed _ ->
    failf "expected only an HTTP refusal, got %s" (result_text result)
;;

let test_question_id_and_snapshot_after_a_write () =
  with_fixture (refuse `Request_entity_too_large)
  @@ fun fixture ->
  let state = boot fixture in
  let ask bottom asked =
    match Ask.run fixture.env { (input fixture (tail_of state)) with bottom; asked } with
    | No_answer { question; slots } -> question, slots
    | Answered _ | Nothing_to_ask | Nothing_readable _ | Span_unknown _ | Memory_diverged _
    | Snapshot_fault _ | Input_fault _ | Ask_failed _ -> fail "expected a refusal"
  in
  let range, slots = ask Librarian_bottom.empty (Read_range All) in
  let bottom = Librarian_bottom.learn Librarian_bottom.empty With_memory range.id slots in
  let alone, slots = ask bottom Read_item_alone in
  let bottom = Librarian_bottom.learn bottom Alone alone.id slots in
  check int "two questions" 2 (Fixture.post_count fixture.server);
  let next, result =
    Machine.write fixture.place !state ~at:write_at ~by:Librarian_effects.Keeper ~trace:session
      (Librarian_direct.Remember
         { claim
         ; category = Keeper_memory_os_types.Constraint
         ; basis = Keeper_memory_os_types.(Observed Transcript)
         })
  in
  (match result with
   | Written _ -> state := next
   | Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _ | Recovery_required _
   | Unavailable _ -> fail "the direct write was not committed");
  let after, _ = ask bottom Read_item_alone in
  check bool "the same item alone" true (Librarian_question_id.equal alone.id after.id);
  check bool "new basis" false (String.equal (alone.basis :> string) (after.basis :> string));
  check int "the size fact holds for the item alone" 2 (Fixture.post_count fixture.server);
  let after, _ = ask bottom (Read_range All) in
  check bool "the new fact is shown" false (Librarian_question_id.equal range.id after.id);
  check int "the new range is sent" 3 (Fixture.post_count fixture.server)
;;

(* §7.4 「항목만 읽기」: the question shows the head item and neither Memory
   nor the working state. *)
let test_the_item_alone_is_sent_without_memory () =
  with_fixture echo
  @@ fun fixture ->
  let state = boot fixture in
  let visits =
    reading_metric ~operation:"read_item_alone" ~outcome:"accepted"
      MemoryModelVisits ("coverage", "reported")
  in
  let seen = visits () in
  let result =
    Ask.run fixture.env { (input fixture (tail_of state)) with asked = Read_item_alone }
  in
  check string "the slot answers" answered (result_text result);
  check (float 0.) "the item alone is a separate operation" 1. (visits () -. seen);
  check bool "no fact is named" true
    (match (question_of result).shown with
     | Item_alone _ -> true
     | Range _ -> false);
  match Fixture.request_bodies fixture.server with
  | [ body ] ->
    let lines = String.split_on_char '\n' (String.concat "\n" (List.map snd (messages body))) in
    let labelled label = List.exists (String.starts_with ~prefix:label) lines in
    check bool "no memory line" false (labelled "memory:");
    check bool "no working state line" false (labelled "working_state:");
    check bool "the units line" true (labelled "units:")
  | bodies -> failf "%d requests reached the provider" (List.length bodies)
;;

let test_a_slot_says_nothing () =
  let exercise reply expected_429 expected_other =
    with_fixture reply
    @@ fun fixture ->
    let state = boot fixture in
    let failed = reading_metric ~outcome:"failed" MemoryModelVisits ("coverage", "unreported") in
    let prior = failed (), refusals "429" (), refusals "other" () in
    check string "the slot leaves the writer busy"
      ("no answer: " ^ slot_id ^ " Silent Busy")
      (result_text (Ask.run fixture.env (input fixture (tail_of state))));
    check int "one generation request" 1 (Fixture.post_count fixture.server);
    let visits, limited, other = prior in
    check (float 0.) "one failure, regardless of status" 1. (failed () -. visits);
    check (float 0.) "only the HTTP 429 is counted here" expected_429
      (refusals "429" () -. limited);
    check (float 0.) "other provider refusals stay distinct" expected_other
      (refusals "other" () -. other)
  in
  exercise (refuse `Internal_server_error) 0. 1.;
  exercise (refuse `Too_many_requests) 1. 0.;
  (* These two bodies change the verdict's status in opposite directions.
     The first supplies a 429 on HTTP 200. The last yields Hard_quota,
     whose typed cause no longer carries the response status. *)
  exercise (fun _ _ -> `OK, {|{"error":{"code":429,"message":"rate limited"}}|}) 0. 0.;
  exercise
    (fun _ _ ->
      `Too_many_requests,
      {|{"error":{"code":"insufficient_quota","type":"insufficient_quota","message":"You exceeded your current quota"}}|})
    1. 0.
;;

let test_other_bytes_end_the_ask_before_a_call () =
  with_fixture echo
  @@ fun fixture ->
  let state = boot fixture in
  let named =
    match tail_of state () with
    | Some (Started { snapshot; _ }) -> snapshot
    | Some (Committed _) | None -> fail "a first boot leaves a Started line"
  in
  let path = snapshot_path fixture.place in
  let other = In_channel.with_open_bin path In_channel.input_all ^ "\n" in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel other);
  check string "Memory diverged"
    (Printf.sprintf "memory diverged: the log names %s, the file is %s" (hex named)
       (hex (Digest.digest_of_bytes other)))
    (result_text (Ask.run fixture.env (input fixture (tail_of state))));
  check int "no request" 0 (Fixture.post_count fixture.server)
;;

(* A snapshot the store would not open ends the ask with the store's fault
   and before a call. The writer stops for it as boot does (§8.6); it does
   not rest and ask again on every pulse. *)
let test_a_snapshot_the_store_would_not_open () =
  with_fixture echo
  @@ fun fixture ->
  let state = boot fixture in
  let path = snapshot_path fixture.place in
  let ask () = result_text (Ask.run fixture.env (input fixture (tail_of state))) in
  Sys.remove path;
  check string "no file" "snapshot fault: absent" (ask ());
  Sys.mkdir path 0o700;
  check string "a directory" "snapshot fault: not a snapshot file" (ask ());
  Sys.rmdir path;
  check int "no request" 0 (Fixture.post_count fixture.server)
;;

(* The writer commits a direct write right after the ask's first read of the
   tail, so the ask reads the new snapshot's bytes under the old line. *)
let test_a_direct_write_during_the_read_is_read_again () =
  with_fixture echo
  @@ fun fixture ->
  let state = boot fixture in
  let reads = ref 0 in
  (* Kept and read after the ask: a failure raised inside it would be its
     [Ask_failed Raised]. *)
  let written : Machine.write_answer option ref = ref None in
  let tail () =
    let line = tail_of state () in
    incr reads;
    if Int.equal !reads 1
    then (
      let next, answer =
        Machine.write fixture.place !state ~at:write_at ~by:Librarian_effects.Keeper ~trace:session
          (Librarian_direct.Remember
             { claim
             ; category = Keeper_memory_os_types.Constraint
             ; basis = Keeper_memory_os_types.(Observed Transcript)
             })
      in
      state := next;
      written := Some answer);
    line
  in
  let result = Ask.run fixture.env (input fixture tail) in
  (match !written with
   | Some (Written (_ : Librarian_log.commit)) -> ()
   | Some
       ( Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _ | Recovery_required _
       | Unavailable _ )
   | None -> fail "the direct write was not committed");
  check string "the slot answers" answered (result_text result);
  check int "two rounds of tail, bytes and tail" 4 !reads;
  check (option int) "the question shows the written fact" (Some 1)
    (match (question_of result).shown with
     | Range { memory; _ } -> Some (List.length memory)
     | Item_alone _ -> None)
;;

(* --- The pool --- *)

let jobs_named suffix =
  let open Yojson.Safe.Util in
  let counted = Pool_wait.to_json () in
  List.concat_map
    (fun lane -> counted |> member lane |> member "by_name" |> to_list)
    [ "read"; "background" ]
  |> List.filter (fun job -> String.ends_with ~suffix (job |> member "name" |> to_string))
  |> List.fold_left (fun sum job -> sum + (job |> member "count" |> to_int)) 0
;;

(* An ask reads Memory as one pool job and makes its question as another.
   [tail] waits for the writer, so it stays on the domain that asks. *)
let test_an_ask_makes_its_question_on_the_pool () =
  with_fixture echo
  @@ fun fixture ->
  let state = boot fixture in
  let asking = Domain.self () in
  let tail_domains = ref [] in
  let tail () =
    tail_domains := Domain.self () :: !tail_domains;
    tail_of state ()
  in
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 fixture.domain_mgr);
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  let names =
    [ "Librarian_ask.read_memory"
    ; "Librarian_ask.compose"
    ; "Librarian_ask.compose_room"
    ; "World_memory_librarian_index.read"
    ; "decode_chunk"
    ]
  in
  let jobs_of ask =
    let before = List.map jobs_named names in
    ask ();
    List.map2 (fun name before -> jobs_named name - before) names before
  in
  check (list int) "a reading ask: Memory, then the question" [ 1; 1; 0; 0; 0 ]
    (jobs_of (fun () ->
       check string "the slot answers" answered
         (result_text (Ask.run fixture.env (input fixture tail)))));
  let ask_room operation molt_trigger =
    let visits =
      reading_metric ~operation ~outcome:"accepted" MemoryModelVisits ("coverage", "reported")
    in
    let before = visits () in
    let ask () =
      match
        Ask.run_room fixture.env
          { place = fixture.place
          ; tail
          ; lane = fixture.lane
          ; resolved = fixture.resolved
          ; asked = { trace = session; molt_trigger; category_filter = None }
          }
      with
      | Room_answered { slot; _ } -> check string "the slot answers" slot_id slot
      | Room_not_answered _ | Room_memory_diverged _ | Room_snapshot_fault _ | Room_failed _ ->
        fail "the question that makes room was not answered"
    in
    check (list int) (operation ^ ": Memory, then the question") [ 1; 0; 1; 0; 0 ] (jobs_of ask);
    check (float 0.) (operation ^ " has its own usage") 1. (visits () -. before)
  in
  ask_room "make_room" None;
  ask_room "molt" (Some (Librarian_lifecycle.Compaction_epoch_advanced {epoch_id = 1}));
  check bool "the tail is read where the ask runs" true
    (List.for_all (fun domain -> domain = asking) !tail_domains)
;;

(* G4. Ten body deadlines pass on the ask's clock while another request
   holds the slot's one seat. The request sent once the seat frees still has
   its whole deadline, so it answers. *)
let test_a_seat_wait_does_not_shorten_the_body_deadline () =
  with_fixture ~binding:"max-concurrent = 1" echo
  @@ fun fixture ->
  let config =
    match Runtime_agent_core_runner.resolve_runtime_providers_for_turn ~runtime_id:slot_id () with
    | Ok [ config ] -> config
    | Ok (_ : Llm_provider.Provider_config.t list) | Error (_ : string) ->
      fail "the slot's binding did not resolve to one config"
  in
  check (option int) "the binding declares one seat" (Some 1) config.max_concurrent_requests;
  let ask_clock = Eio_mock.Clock.make () in
  let env : Ask.env =
    { fixture.env with clock = (ask_clock :> float Eio.Time.clock_ty Eio.Resource.t) }
  in
  let state = boot fixture in
  let occupied, set_occupied = Eio.Promise.create () in
  let freed, set_freed = Eio.Promise.create () in
  let result = ref None in
  let await_queued () =
    let deadline = Eio.Time.now fixture.clock +. Fixture.fixture_wait_seconds in
    let rec look () =
      match Llm_provider.Provider_admission.snapshot_for ~config with
      | Some snapshot when snapshot.queue_length >= 1 -> ()
      | Some (_ : Llm_provider.Slot_scheduler.snapshot) | None ->
        if Eio.Time.now fixture.clock > deadline then fail "the ask never waited for the seat";
        Eio.Time.sleep fixture.clock poll_s;
        look ()
    in
    look ()
  in
  Eio.Fiber.all
    [ (fun () ->
        Llm_provider.Provider_admission.with_admission ~config (fun () ->
          Eio.Promise.resolve set_occupied ();
          Eio.Promise.await freed))
    ; (fun () ->
        Eio.Promise.await occupied;
        result := Some (Ask.run env (input fixture (tail_of state))))
    ; (fun () ->
        Eio.Promise.await occupied;
        await_queued ();
        Eio_mock.Clock.set_time ask_clock (waited_deadlines *. body_deadline_s);
        Eio.Promise.resolve set_freed ())
    ];
  (match !result with
   | Some result -> check string "the slot answers after the wait" answered (result_text result)
   | None -> fail "the ask did not end");
  check int "one request, after the seat freed" 1 (Fixture.post_count fixture.server)
;;

let () =
  run "librarian_ask"
    [ ( "slots"
      , [ test_case "a slot answers" `Quick test_a_slot_answers
        ; test_case "provider output stops and missing usage" `Quick test_output_limit_usage
        ; test_case "CLI outcomes and missing usage" `Quick test_cli_outcomes
        ; test_case "a size refusal is the slot's outcome" `Quick test_a_size_refusal_is_the_slots_outcome
        ; test_case "a slot with a fact is not called" `Quick test_a_slot_with_a_fact_is_not_called
        ; test_case "question ids across a direct write" `Quick test_question_id_and_snapshot_after_a_write
        ; test_case "CLI replaced before the walk" `Quick test_cli_replaced_before_walk
        ; test_case "the item alone is sent without Memory" `Quick
            test_the_item_alone_is_sent_without_memory
        ; test_case "a slot says nothing" `Quick test_a_slot_says_nothing
        ] )
    ; ( "memory"
      , [ test_case "other bytes end the ask before a call" `Quick test_other_bytes_end_the_ask_before_a_call
        ; test_case "a snapshot the store would not open" `Quick
            test_a_snapshot_the_store_would_not_open
        ; test_case "a direct write during the read is read again" `Quick
            test_a_direct_write_during_the_read_is_read_again
        ] )
    ; ( "pool"
      , [ test_case "an ask makes its question on the pool" `Quick
            test_an_ask_makes_its_question_on_the_pool
        ] )
    ; ( "deadline"
      , [ test_case "a seat wait does not shorten the body deadline" `Quick
            test_a_seat_wait_does_not_shorten_the_body_deadline
        ] )
    ]
;;
