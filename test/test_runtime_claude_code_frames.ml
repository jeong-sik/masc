open Alcotest
open Test_runtime_claude_code_fixture

let test_unknown_stream_type_fails_closed () =
  let unknown =
    {|{"type":"future_magic","session_id":"__SESSION__","uuid":"future-1"}|}
  in
  with_fixture [ Emit unknown ] (fun path ->
    match run_fixture ~admission_timeout_s:window_outlasting_process_start_s path with
    | Error (Runtime_claude_error.Protocol_error _) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "unknown stream type was silently ignored")
;;

let heartbeat_frame ?(uuid="heartbeat-1") ?(parent="native-call-1") ?(session="__SESSION__") ?(tool_name="Read") ?(seconds=30) () =
  Yojson.Safe.to_string (`Assoc ["type",`String "tool_progress"; "heartbeat",`Bool true;
    "session_id",`String session; "uuid",`String uuid; "tool_use_id",`String "opaque-progress-id";
    "parent_tool_use_id",`String parent; "tool_name",`String tool_name;
    "elapsed_time_seconds",`Int seconds])
;;

let test_root_heartbeat_owns_only_current_call () =
  let heartbeat = heartbeat_frame () in
  let change key value frame = match Yojson.Safe.from_string frame with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc ((key,value)::List.remove_assoc key fields))
    | _ -> fail "object fixture expected" in
  let seen = ref [] in
  let wrong_parent_result = change "parent_tool_use_id" (`String "child-parent") native_tool_result in
  let malformed = [change "elapsed_time_seconds" (`Int (-1)) heartbeat;
    change "parent_tool_use_id" `Null heartbeat;
    change "heartbeat" (`String "true") heartbeat;
    change "uuid" (`String "") heartbeat] in
  let duplicated = List.map (fun (key,value) ->
    match Yojson.Safe.from_string (heartbeat_frame ~uuid:("duplicate-" ^ key) ()) with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc ((key,value)::fields))
    | _ -> fail "object fixture expected")
    ["heartbeat",`Bool false; "parent_tool_use_id",`String "native-call-1";
     "session_id",`String "__SESSION__"; "uuid",`String "another";
     "tool_use_id",`String "opaque-progress-id"; "tool_name",`String "Bash";
     "elapsed_time_seconds",`Int 30] in
  with_fixture ([Emit (heartbeat_frame ~uuid:"before-start" ()); Emit native_tool_assistant;
      Emit native_tool_assistant; (* active replay must not repeat observer/trace events *)
      Emit (heartbeat_frame ~uuid:"before-start" ());
      Emit (heartbeat_frame ~uuid:"other-session" ~session:"wrong" ());
      Emit (heartbeat_frame ~uuid:"unknown-parent" ~parent:"missing" ());
      Emit wrong_parent_result; Emit heartbeat; Emit heartbeat;
      Emit (heartbeat_frame ~seconds:31 ()); (* same UUID, conflicting payload *)
      Emit (heartbeat_frame ~uuid:"heartbeat-2" ~seconds:3 ())]
    @ List.map (fun frame -> Emit frame) (malformed @ duplicated)
    @ [Emit native_tool_result; Emit (heartbeat_frame ~uuid:"late" ());
       Emit native_tool_assistant; Emit (heartbeat_frame ~uuid:"replayed-start" ());
       Emit assistant; Emit result])
    (fun path -> match run_fixture ~on_stream_event:(fun event -> seen := event :: !seen) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ ->
        let reports = List.rev !seen |> List.filter_map (function
          | Runtime_claude_stream_event.Native_tool_progress {identity=Call_id id;progress=Heartbeat_reported {elapsed_seconds}} -> Some (id,elapsed_seconds)
          | _ -> None) in
        check (list (pair string int)) "UUID replay and scope validation retain only exact root facts"
          ["native-call-1",30;"native-call-1",3] reports;
        check int "active and completed replays emit only one native start" 1
          (List.length (List.filter (function Runtime_claude_stream_event.Native_tool_started _ -> true | _ -> false) !seen));
        check int "active replay keeps the real completion observable exactly once" 1
          (List.length (List.filter (function Runtime_claude_stream_event.Native_tool_finished _ -> true | _ -> false) !seen)))
;;

let test_heartbeat_exception_cannot_relax_auth_json () =
  with_fixture
    ~auth_json:{|{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","type":"tool_progress","heartbeat":true,"loggedIn":false}|}
    [] (fun path -> match run_fixture path with
      | Error (Runtime_claude_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "stream heartbeat exception admitted ambiguous authentication")
;;

let agent_retry_frame ?(uuid="retry-1") ?(progress_id="opaque-one")
    ?(parent="parent-agent") ?(session="__SESSION__") ?(agent_type="Explore")
    ?(agent_id="child-agent") ?(attempt=1) ?(clear=false) () =
  Yojson.Safe.to_string (`Assoc (["type",`String "tool_progress";
    "session_id",`String session;"uuid",`String uuid;"tool_use_id",`String progress_id;
    "parent_tool_use_id",`String parent;"tool_name",`String "Agent";
    "elapsed_time_seconds",`Int 0;"subagent_type",`String agent_type]
    @ if clear then [] else ["subagent_retry",`Assoc ["agent_id",`String agent_id;
      "attempt",`Int attempt;"max_retries",`Int 3;"retry_delay_ms",`Int 1500;
      "error_status",`Int 529;"error_category",`String "overloaded"]]))
;;

let test_agent_retry_observation_exception_is_narrow () =
  let fields = match Yojson.Safe.from_string (agent_retry_frame ()) with
    | `Assoc fields -> fields | _ -> fail "object expected" in
  List.iter (fun extra ->
    let malformed = Yojson.Safe.to_string (`Assoc (extra @ fields)) in
    with_fixture [Emit malformed;Emit assistant;Emit result] (fun path ->
      match run_fixture ~native:Runtime_native_tools.Native_full path with
      | Error (Runtime_claude_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "retry exception admitted an unrelated ambiguous envelope"))
    [["type",`String "tool_progress"];
     ["heartbeat",`Bool false;"tool_name",`String "Agent"];
     ["unknown",`Int 1;"unknown",`Int 2]];
  let auth_json = Yojson.Safe.to_string (`Assoc
    (("loggedIn",`Bool true)::("loggedIn",`Bool false)::fields)) in
  with_fixture ~auth_json [] (fun path -> match run_fixture path with
    | Error (Runtime_claude_error.Protocol_error _) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail "retry exception admitted ambiguous authentication")
;;

let test_agent_retry_identity_clear_and_uuid_interleaving () =
  let change key value frame = match Yojson.Safe.from_string frame with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc ((key,value)::List.remove_assoc key fields))
    | _ -> fail "object expected" in
  let malformed = match Yojson.Safe.from_string (agent_retry_frame ()) with
    | `Assoc fields ->
        let note = match List.assoc "subagent_retry" fields with
          | `Assoc note -> `Assoc (("attempt",`Int 9)::note) | _ -> fail "retry expected" in
        [Yojson.Safe.to_string (`Assoc (("parent_tool_use_id",`String "other")::fields));
         Yojson.Safe.to_string (`Assoc (("tool_name",`String "Agent")::fields));
         Yojson.Safe.to_string (`Assoc (("tool_name",`String "Read")::fields));
         change "subagent_retry" note (agent_retry_frame ());
         change "subagent_retry" `Null (agent_retry_frame ());
         change "elapsed_time_seconds" (`Float 0.5) (agent_retry_frame ())]
    | _ -> fail "object expected" in
  let first = agent_retry_frame () in
  let second = agent_retry_frame ~uuid:"retry-2" ~progress_id:"opaque-two" ~attempt:2 () in
  let finished = change "message" (`Assoc ["role",`String "user";"content",`List
      [`Assoc ["type",`String "tool_result";"tool_use_id",`String "parent-agent";
        "content",`String "done"]]]) native_tool_result in
  let reports = ref [] in
  let frames = [agent_retry_frame ~uuid:"before" ();parent_tool_assistant;
      agent_retry_frame ~uuid:"before" ();agent_retry_frame ~uuid:"clear-before-note" ~clear:true ();
      agent_retry_frame ~session:"foreign" ();]
    @ malformed @ [first;first;agent_retry_frame ~attempt:9 ();
      heartbeat_frame ~uuid:"retry-1" ~parent:"parent-agent" ~tool_name:"Agent" ();
      heartbeat_frame ~uuid:"heartbeat-shared" ~parent:"parent-agent" ~tool_name:"Agent" ();
      agent_retry_frame ~uuid:"heartbeat-shared" ();second;
      agent_retry_frame ~uuid:"wrong-agent" ~agent_id:"other-child" ();
      agent_retry_frame ~uuid:"late-clear-one" ~clear:true ();
      agent_retry_frame ~uuid:"wrong-type" ~progress_id:"opaque-two" ~agent_type:"Plan" ~clear:true ();
      agent_retry_frame ~uuid:"clear-two" ~progress_id:"opaque-two" ~clear:true ();
      agent_retry_frame ~uuid:"clear-twice" ~progress_id:"opaque-two" ~clear:true ();
      agent_retry_frame ~uuid:"retry-3" ~progress_id:"opaque-two" ~attempt:3 ();
      finished;agent_retry_frame ~uuid:"closed-clear" ~progress_id:"opaque-two" ~clear:true ();
      parent_tool_assistant;agent_retry_frame ~uuid:"closed-replay" ();assistant;result] in
  with_fixture (List.map (fun frame -> Emit frame) frames) (fun path ->
    match run_fixture ~native:Runtime_native_tools.Native_full
        ~on_stream_event:(function
          | Runtime_claude_stream_event.Native_tool_progress {identity=Call_id "parent-agent";progress} ->
              reports := progress :: !reports
          | _ -> ()) path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn ->
        check string "malformed retry observations leave the healthy turn intact" "MASC_CLAUDE_OK" turn.text;
        let labels = List.rev !reports |> List.map (function
          | Runtime_native_tools.Retry_observed (Retry_reported note) -> Printf.sprintf "retry:%d:%s" note.attempt note.agent.agent_id
          | Retry_observed (Retry_cleared agent) -> "clear:" ^ agent.agent_id
          | Heartbeat_reported {elapsed_seconds} -> Printf.sprintf "heartbeat:%d" elapsed_seconds
          | Output_observed _ | Message_reported _ -> "unexpected") in
        check (list string) "only current owned retry clear is visible; UUID ownership spans kinds"
          ["retry:1:child-agent";"heartbeat:30";"retry:2:child-agent";"clear:child-agent";"retry:3:child-agent"] labels)
;;

let test_agent_retry_requires_root_native_full () =
  let child = match Yojson.Safe.from_string parent_tool_assistant with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc (("parent_tool_use_id",`String "outer")::
        List.remove_assoc "parent_tool_use_id" fields))
    | _ -> fail "object expected" in
  let conflicting = match Yojson.Safe.from_string parent_tool_assistant with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc (("uuid",`String "conflicting-owner")::
        List.remove_assoc "uuid" fields))
    | _ -> fail "object expected" in
  List.iter (fun (native,starts,parent) ->
    let reports = ref [] in
    with_fixture (List.map (fun start -> Emit start) starts @
      [Emit (agent_retry_frame ~parent ());Emit (agent_retry_frame ~parent ~uuid:"clear" ~clear:true ());
       Emit assistant;Emit result]) (fun path ->
        match run_fixture ~native ~on_stream_event:(function
          | Runtime_claude_stream_event.Native_tool_progress progress -> reports := progress.progress :: !reports
          | _ -> ()) path with
        | Error error -> fail (Runtime_claude_error.error_to_string error)
        | Ok _ -> check bool "unowned Agent retry cannot update observations" true (!reports=[])))
    [Runtime_native_tools.Native_read,[parent_tool_assistant],"parent-agent";
     Native_none,[parent_tool_assistant],"parent-agent";
     Native_full,[child],"parent-agent";
     Native_full,[native_tool_assistant],"native-call-1";
     Native_full,[parent_tool_assistant;conflicting],"parent-agent"]
;;

let test_child_heartbeat_and_unknown_result_scope_are_unowned () =
  List.iter (fun frames ->
    let reports = ref [] in
    with_fixture (frames @ [Emit assistant;Emit result]) (fun path ->
      match run_fixture ~on_stream_event:(function
        | Runtime_claude_stream_event.Native_tool_progress report -> reports := report.progress :: !reports
        | _ -> ()) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> check int "unowned progress neither publishes nor fails the turn" 0 (List.length !reports)))
    [[Emit child_tool_assistant; Emit (heartbeat_frame ~parent:"child-read" ~tool_name:"Read" ())];
     [Emit native_tool_assistant;
      Emit (match Yojson.Safe.from_string native_tool_assistant with
        | `Assoc fields -> Yojson.Safe.to_string (`Assoc (("uuid",`String "different-owner")::List.remove_assoc "uuid" fields))
        | _ -> fail "object expected");
      Emit (heartbeat_frame ())];
     [Emit native_tool_assistant;
      Emit (match Yojson.Safe.from_string native_tool_result with `Assoc fields -> Yojson.Safe.to_string (`Assoc (List.remove_assoc "parent_tool_use_id" fields)) | _ -> fail "object expected");
      Emit (heartbeat_frame ())]]
;;

let test_tasks_survive_native_return_without_changing_root_response () =
  let second_call = `Assoc ["type",`String "tool_use";"id",`String "second-agent";
    "name",`String "Agent";"input",`Assoc []] in
  let starts = match Yojson.Safe.from_string parent_tool_assistant with
    | `Assoc fields ->
        let message = match List.assoc "message" fields with `Assoc fields -> fields | _ -> fail "message" in
        let content = match List.assoc "content" message with `List blocks -> blocks | _ -> fail "content" in
        let redacted = `Assoc ["type", `String "redacted_thinking";
          "data", `String "DO_NOT_EXPOSE_NATIVE_REDACTION"] in
        replace_wire_field "message" (`Assoc (("content",`List (redacted :: (content @ [second_call])))::
          List.remove_assoc "content" message)) parent_tool_assistant
    | _ -> fail "assistant" in
  let events = ref [] in
  with_fixture [Emit starts; Emit (agent_launch_result "parent-agent");
    Emit {|{"type":"system","subtype":"background_tasks_changed","uuid":"level-before","session_id":"__SESSION__","tasks":[{"task_id":"task-one","run_id":"alpha","task_type":"local_agent","description":"level membership only"}]}|};
    (* A legal first registration can arrive after the native return. *)
    Emit (task_wire ~uuid:"start-one" "task_started" (("awaited",`Bool true)::task_start_payload));
    Emit (task_wire ~task_id:"task-two" ~call_id:(Some "second-agent") ~uuid:"start-two"
      "task_started" (("awaited",`Bool false)::("is_backgrounded",`Bool false)::List.remove_assoc "is_backgrounded" task_start_payload));
    Emit {|{"type":"system","subtype":"background_tasks_changed","uuid":"empty-level","session_id":"__SESSION__","tasks":[]}|};
    Emit (task_wire ~uuid:"progress-one" "task_progress" (task_progress_payload (`Int 30)));
    Emit (task_wire ~task_id:"task-two" ~uuid:"background-two" "task_updated"
      ["patch",`Assoc ["is_backgrounded",`Bool true]]);
    Emit (agent_launch_result "second-agent");
    Emit (task_wire ~uuid:"progress-decrease" "task_progress" (task_progress_payload (`Float 3.)));
    Emit (task_wire ~uuid:"state-one" "task_updated" ["patch",`Assoc
      ["status",`String "completed";"end_time",`Float 2000.;"total_paused_ms",`Int 9]]);
    Emit (task_wire ~uuid:"terminal-one" "task_notification" (task_terminal_payload "completed"));
    Emit (task_wire ~uuid:"terminal-metadata" "task_updated"
      ["patch",`Assoc ["end_time",`Int 2001;"is_backgrounded",`Bool true]]);
    Emit (task_wire ~task_id:"task-two" ~call_id:(Some "second-agent") ~uuid:"terminal-two"
      "task_notification" (task_terminal_payload "stopped" @ ["reason",`String "worker_restart"]));
    Emit assistant;Emit result_with_usage]
    (fun path -> match run_fixture ~native:Runtime_native_tools.Native_full
        ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
          check string "task metadata cannot replace root body" "MASC_CLAUDE_OK" turn.text;
          check string "task counters cannot change measured root model" "claude-fixture" turn.model;
          check (option int) "task usage never replaces root result usage" (Some 123456)
            (Option.map (fun (u:Runtime_claude_turn.turn_usage) -> u.input_tokens) turn.usage.turn_total);
          check int "only the two native results finish native calls" 2
            (List.length (List.filter (function Runtime_claude_stream_event.Native_tool_finished _ -> true | _ -> false) !events));
          check int "only the root result ends the turn" 1
            (List.length (List.filter (function Runtime_claude_stream_event.Turn_finished _ -> true | _ -> false) !events)))
;;

let test_tool_progress_keeps_stream_open () =
  with_fixture [ Emit tool_progress; Emit assistant; Emit result ] (fun path ->
    match run_fixture ~admission_timeout_s:window_outlasting_process_start_s path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn -> check string "text" "MASC_CLAUDE_OK" turn.text)
;;

module Input_evidence = Runtime_claude_input_attribution

let input_stamp primary consumed =
  ["user_message_uuid", `String primary;
   "user_message_uuids", `List (List.map (fun id -> `String id) consumed)]

let input_own_stamp = input_stamp "__INPUT_UUID__" ["__INPUT_UUID__"]

let with_input_fields line fields =
  match Yojson.Safe.from_string line with
  | `Assoc original -> Yojson.Safe.to_string (`Assoc (fields @ original))
  | _ -> fail "fixture envelope must be an object"

let input_partial ?(uuid=Some "partial-input") event fields =
  let identity = Option.to_list (Option.map (fun value -> "uuid", `String value) uuid) in
  Yojson.Safe.to_string (`Assoc (identity @ fields @ ["type",`String "stream_event";
    "parent_tool_use_id",`Null; "session_id",`String "__SESSION__";
    "event",Yojson.Safe.from_string event]))

let input_begin uuid message_id fields =
  input_partial ~uuid:(Some uuid)
    (Yojson.Safe.to_string (`Assoc ["type",`String "message_start";
      "message",`Assoc ["id",`String message_id;"model",`String "claude-fixture"]])) fields

let input_tick ?uuid fields =
  input_partial ?uuid {|{"type":"message_delta","delta":{"stop_reason":null},"usage":{"output_tokens":1}}|} fields

let input_frame_uuid = function
  | Input_evidence.Partial_start {uuid;_} | Partial_fragment {uuid} | Partial_stop {uuid}
  | Assistant {uuid;_} | Result {uuid;_} -> uuid

let input_observed uuid observations =
  List.find (fun (o : Input_evidence.observation) ->
    Option.bind o.frame input_frame_uuid=Some uuid) observations

let run_input_success steps =
  let observations = ref [] in
  with_fixture (Bind_input_uuid :: steps) (fun path ->
    match run_fixture ~on_input_observation:(fun value -> observations := value :: !observations) path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn -> check string "single-shot authored body unchanged" "MASC_CLAUDE_OK" turn.text);
  let observations = List.rev !observations in
  (match observations with
   | prepared :: written :: _ ->
       check bool "prepared then fully written" true
         (prepared.phase=Input_evidence.Prepared && written.phase=Input_evidence.Written)
   | _ -> fail "input write evidence missing");
  observations

let test_input_uuid_is_serialized_and_fresh_on_resume () =
  let run () =
    let observations = ref [] in
    with_fixture [Bind_input_uuid;Emit (with_input_fields assistant input_own_stamp);
        Emit (with_input_fields result input_own_stamp)] (fun path ->
      match run_fixture ~session_mode:(Runtime_claude_turn.Resume {session_id="11111111-1111-4111-8111-111111111111"})
          ~on_input_observation:(fun o -> observations := o :: !observations) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn -> check string "same prompt body" "MASC_CLAUDE_OK" turn.text);
    match !observations with
    | last :: _ ->
        check bool "matching explicit result settles" true (last.phase=Input_evidence.Settled Provider_success);
        last.ticket
    | [] -> fail "ticket missing" in
  let first=run () in let second=run () in
  check string "same provider session" first.session_id second.session_id;
  check bool "fresh process generation" true (first.receiver_generation<>second.receiver_generation);
  check bool "same prompt does not identify input" true (first.client_uuid<>second.client_uuid)

let test_input_attribution_partial_group_updates_and_absent_result () =
  let folded = input_stamp "__INPUT_UUID__" ["__INPUT_UUID__";"folded-client"] in
  let complete =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"complete-input","message":{"id":"input-message","role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"MASC_CLAUDE_OK"}]}}|} in
  let observations = run_input_success [
    Emit (input_begin "p1" "input-message" input_own_stamp);
    Emit (input_begin "p1" "input-message" input_own_stamp);
    Emit (input_tick ~uuid:(Some "p2") folded);
    Emit (input_tick ~uuid:(Some "p3") []);
    Emit complete;Emit result] in
  check int "identical root stamp replay emits once" 1
    (List.length (List.filter (fun (o : Input_evidence.observation) -> Option.bind o.frame input_frame_uuid=Some "p1") observations));
  let inherited = input_observed "p3" observations in
  (match inherited.attribution with
   | Input_evidence.Inherited group ->
       check (list string) "complete consumed group and original primary retained"
         [inherited.ticket.client_uuid;"folded-client"] group.consumed;
       check string "primary need not be last" inherited.ticket.client_uuid group.primary
   | _ -> fail "missing stamp did not inherit exact occurrence");
  check bool "complete envelope inherits only matching response" true
    ((input_observed "complete-input" observations).attribution=inherited.attribution);
  let last=input_observed "turn-fixture-1" observations in
  check bool "result cannot inherit consumed input" true
    (last.attribution=Input_evidence.Unattributed && last.phase=Input_evidence.Consumed)

let test_input_optional_malformed_foreign_and_child_metadata () =
  let malformed = [
    ["user_message_uuid",`String "__INPUT_UUID__";"user_message_uuids",`Null];
    input_stamp "__INPUT_UUID__" ["foreign-client"];
    input_stamp "__INPUT_UUID__" ["__INPUT_UUID__";"__INPUT_UUID__"];
    ["user_message_uuids",`List [`String "__INPUT_UUID__"]]] in
  List.iter (fun fields ->
    let observations=run_input_success [Emit (with_input_fields assistant fields);Emit (with_input_fields result fields)] in
    let last=input_observed "turn-fixture-1" observations in
    check bool "malformed optional metadata never consumes or settles" true
      (last.phase=Input_evidence.Written && match last.attribution with Rejected _ -> true | _ -> false)) malformed;
  let observations=run_input_success [Emit (with_input_fields child_tool_assistant input_own_stamp);
    Emit assistant;Emit (with_input_fields result (input_stamp "other-generation-client" ["other-generation-client"]))] in
  check bool "child envelope never adopts root ticket" false
    (List.exists (fun (o : Input_evidence.observation) -> Option.bind o.frame input_frame_uuid=Some "child-assistant") observations);
  check bool "unknown client member never settles current ticket" true
    ((input_observed "turn-fixture-1" observations).phase=Input_evidence.Written)

let test_input_error_and_batch_membership () =
  let observations=run_input_success [Emit assistant;
    Emit (with_input_fields result (input_stamp "other-primary" ["__INPUT_UUID__";"other-primary"]))] in
  check bool "non-primary member settles on explicit group" true
    ((input_observed "turn-fixture-1" observations).phase=Input_evidence.Settled Provider_success);
  List.iter (fun attributed ->
    let observations=ref [] in
    let failure={|{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"__SESSION__","uuid":"input-error","errors":["fixture failure"]}|} in
    let failure=with_input_fields failure (if attributed then input_own_stamp else []) in
    with_fixture [Bind_input_uuid;Emit failure] (fun path ->
      match run_fixture ~on_input_observation:(fun o -> observations := o :: !observations) path with
      | Error (Runtime_claude_error.Turn_failed_with_observation _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "provider failure lost");
    let last=input_observed "input-error" !observations in
    check bool "error ownership requires explicit membership" true
      (last.phase=(if attributed then Input_evidence.Settled Provider_error else Written))) [false;true]

let test_input_typed_command_owns_unstamped_agent_tool_round () =
  let first =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"first-command-assistant","message":{"id":"command-model-1","role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"First response stays original."}]}}|} in
  let second =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"second-command-agent","message":{"id":"command-model-2","role":"assistant","model":"claude-fixture","content":[{"type":"tool_use","id":"second-root-agent","name":"Agent","input":{"description":"fixture","prompt":"fixture-only task","subagent_type":"general-purpose"}}]}}|} in
  let tool_result =
    {|{"type":"user","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"second-command-agent-result","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"second-root-agent","is_error":false,"content":"fixture Agent returned"}]}}|} in
  List.iter (fun (initial_stamp, owned_command) ->
    let observations=ref [] in
    let native_inputs=ref [] in
    with_fixture [Bind_input_uuid;
      Emit (input_begin "first-command-partial" "command-model-1" initial_stamp);
      Emit (with_input_fields first initial_stamp);
      Emit (input_partial ~uuid:(Some "first-command-stop") {|{"type":"message_stop"}|} []);
      Emit (input_begin "second-command-partial" "command-model-2" []);
      Emit second;
      Emit {|{"type":"assistant","parent_tool_use_id":"second-root-agent","session_id":"__SESSION__","uuid":"command-child-read","message":{"id":"child-request","role":"assistant","model":"child-fixture","content":[{"type":"tool_use","id":"child-read","name":"Read","input":{"file_path":"/tmp/fixture"}}]}}|};
      Emit {|{"type":"user","parent_tool_use_id":"second-root-agent","session_id":"__SESSION__","uuid":"command-child-read-result","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"child-read","is_error":false,"content":"child fixture"}]}}|};
      Emit tool_result;
      Emit (input_partial ~uuid:(Some "second-command-stop") {|{"type":"message_stop"}|} []);
      Emit assistant;
      Emit (with_input_fields result input_own_stamp)] (fun path ->
      let on_stream_event = function
        | Runtime_claude_stream_event.Native_tool_started {identity=Some (Runtime_native_tools.Call_id "second-root-agent");_} ->
            (* Assertions run after the callback: runtime observers deliberately
               isolate ordinary callback exceptions. *)
            native_inputs := List.find_opt (fun (o : Input_evidence.observation) ->
              Option.bind o.frame input_frame_uuid=Some "second-command-agent") !observations :: !native_inputs
        | _ -> () in
      match run_fixture ~native:Runtime_native_tools.Native_full ~on_stream_event
          ~on_input_observation:(fun o -> observations := o :: !observations) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn -> check string "canonical single-shot result preserved" "MASC_CLAUDE_OK" turn.text);
    let own_link label (o : Input_evidence.observation) =
      check bool label owned_command
        (match o.attribution with Input_evidence.Command_inherited witness ->
          witness.stamp_uuid="first-command-assistant"
          && witness.group.primary=o.ticket.client_uuid
          && witness.group.consumed=[o.ticket.client_uuid]
         | _ -> false);
      if not owned_command then check bool "unwitnessed/foreign/malformed command stays unknown" true
        (o.attribution=Input_evidence.Unattributed) in
    own_link "later model start carries command proof only" (input_observed "second-command-partial" !observations);
    own_link "unstamped Agent envelope retains typed command" (input_observed "second-command-agent" !observations);
    own_link "complete-only root keeps command after child tool envelopes" (input_observed "assistant-fixture-1" !observations);
    check bool "child assistant cannot acquire root input attribution" false
      (List.exists (fun (o : Input_evidence.observation) -> Option.bind o.frame input_frame_uuid=Some "command-child-read") !observations);
    (match !native_inputs with
     | [Some observation] -> own_link "exact input association arrives before native start" observation
     | _ -> fail "native Agent start did not see its exact assistant envelope observation");
    check bool "final result settles by its explicit own group" true
      ((input_observed "turn-fixture-1" !observations).phase=Input_evidence.Settled Provider_success))
    [input_own_stamp,true;
     [],false;
     input_stamp "foreign-primary" ["__INPUT_UUID__";"foreign-primary"],false;
     ["user_message_uuid",`String "__INPUT_UUID__";"user_message_uuids",`Null],false]

let test_input_command_recovers_after_unowned_partial_start () =
  List.iter (fun parent ->
    let unowned_start =
      match Yojson.Safe.from_string (input_begin "unowned-start" "child-model" input_own_stamp) with
      | `Assoc fields ->
          let fields=List.remove_assoc "parent_tool_use_id" fields in
          let ownership=Option.to_list (Option.map (fun id -> "parent_tool_use_id", `String id) parent) in
          Yojson.Safe.to_string (`Assoc (ownership @ fields))
      | _ -> fail "partial fixture must be an object" in
    List.iter (fun (initial_stamp, witnessed) ->
      let observations=run_input_success [
        Emit (input_begin "root-command-witness" "root-before-child" initial_stamp);
        Emit unowned_start;
        Emit (input_tick ~uuid:(Some "uncertain-root-fragment") []);
        Emit (input_begin "fresh-root-start" "root-after-child" []);
        Emit assistant;
        Emit (with_input_fields result input_own_stamp)] in
      check bool "unowned partial is not root input evidence" false
        (List.exists (fun (o : Input_evidence.observation) ->
          Option.bind o.frame input_frame_uuid=Some "unowned-start") observations);
      check bool "root fragment cannot inherit before a fresh root start" true
        ((input_observed "uncertain-root-fragment" observations).attribution=Input_evidence.Unattributed);
      List.iter (fun uuid ->
        let observation=input_observed uuid observations in
        check bool "fresh root retains only the original witnessed command" witnessed
          (match observation.attribution with
           | Input_evidence.Command_inherited witness ->
               witness.stamp_uuid="root-command-witness"
               && witness.group.primary=observation.ticket.client_uuid
               && witness.group.consumed=[observation.ticket.client_uuid]
           | Unattributed | Explicit _ | Inherited _ | Rejected _ -> false);
        if not witnessed then check bool "child stamp cannot create root command proof" true
          (observation.attribution=Input_evidence.Unattributed))
        ["fresh-root-start";"assistant-fixture-1"])
      [input_own_stamp,true; [],false;
       input_stamp "foreign-primary" ["__INPUT_UUID__";"foreign-primary"],false])
    [Some "parent-agent"; None]

let test_input_command_owns_native_agent_with_reused_model_id () =
  let first =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"reuse-first-native","message":{"id":"reused-native-model","role":"assistant","model":"claude-fixture","content":[{"type":"tool_use","id":"reuse-first-read","name":"Read","input":{"file_path":"/tmp/fixture"}}]}}|} in
  let first_result =
    {|{"type":"user","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"reuse-first-result","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"reuse-first-read","is_error":false,"content":"fixture Read returned"}]}}|} in
  let second =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"reuse-second-native","message":{"id":"reused-native-model","role":"assistant","model":"claude-fixture","content":[{"type":"tool_use","id":"reuse-second-agent","name":"Agent","input":{"description":"fixture","prompt":"fixture-only task","subagent_type":"general-purpose"}}]}}|} in
  let second_result =
    {|{"type":"user","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"reuse-second-result","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"reuse-second-agent","is_error":false,"content":"fixture Agent returned"}]}}|} in
  List.iter (fun (initial_stamp, has_command) ->
    let observations=ref [] in
    let at_native_start=ref [] in
    (* Both reused-model envelopes are native-only: no partial text index or
       complete-text reconciliation decides whether the runtime admits them. *)
    with_fixture [Bind_input_uuid;
      Emit (input_begin "reuse-first-start" "reused-native-model" initial_stamp);
      Emit (with_input_fields first initial_stamp);
      Emit first_result;
      Emit (input_partial ~uuid:(Some "reuse-first-stop") {|{"type":"message_stop"}|} []);
      Emit (input_begin "reuse-second-start" "reused-native-model" []);
      Emit second;
      Emit second_result;
      Emit (input_partial ~uuid:(Some "reuse-second-stop") {|{"type":"message_stop"}|} []);
      Emit assistant;Emit (with_input_fields result input_own_stamp)] (fun path ->
      let on_stream_event = function
        | Runtime_claude_stream_event.Native_tool_started {identity=Some (Runtime_native_tools.Call_id "reuse-second-agent");_} ->
            at_native_start := List.find_opt (fun (o : Input_evidence.observation) ->
              Option.bind o.frame input_frame_uuid=Some "reuse-second-native") !observations :: !at_native_start
        | _ -> () in
      match run_fixture ~native:Runtime_native_tools.Native_full ~on_stream_event
          ~on_input_observation:(fun o -> observations := o :: !observations) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn -> check string "native-only model ID reuse preserves result" "MASC_CLAUDE_OK" turn.text);
    let check_owner (observation : Input_evidence.observation) =
      if has_command then
        check bool "fresh Agent envelope uses typed command, not an arbitrary reused response" true
          (match observation.attribution with Input_evidence.Command_inherited witness ->
            witness.stamp_uuid="reuse-first-native"
            && witness.group.primary=observation.ticket.client_uuid
            && witness.group.consumed=[observation.ticket.client_uuid]
           | _ -> false)
      else check bool "reused ID without command proof stays rejected" true
        (observation.attribution=Input_evidence.Rejected Ambiguous_response) in
    check_owner (input_observed "reuse-second-native" !observations);
    match !at_native_start with
    | [Some observation] -> check_owner observation
    | _ -> fail "actual native start lacked its exact input observation")
    [input_own_stamp,true; [],false;
     input_stamp "foreign-primary" ["__INPUT_UUID__";"foreign-primary"],false]

let test_input_replayed_boundaries_preserve_exact_scope () =
  let old_start=input_begin "start-A" "response-A" input_own_stamp in
  let old_stop=input_partial ~uuid:(Some "stop-C") {|{"type":"message_stop"}|} [] in
  let observations=run_input_success [
    Emit old_start;
    Emit (input_begin "start-B" "response-B" (input_stamp "other" ["other"]));
    Emit old_start;
    (* Accepted by the real partial parser after it resets message_id to A.
       The callback must not retain B's different consumed input group. *)
    Emit (input_tick ~uuid:(Some "after-old-start") []);
    Emit (input_begin "start-C" "response-C" input_own_stamp);
    Emit old_stop;
    Emit (input_begin "start-D" "response-D" (input_stamp "other" ["other"]));
    Emit old_stop;
    Emit (input_tick ~uuid:(Some "after-old-stop") []);
    Emit (input_partial ~uuid:(Some "stop-D") {|{"type":"message_stop"}|} []);
    Emit (input_tick ~uuid:(Some "after-fresh-stop") []);
    Emit (input_begin "start-E" "response-E" input_own_stamp);
    Emit (input_partial ~uuid:None {|{"type":"message_stop"}|} []);
    Emit (input_tick ~uuid:(Some "after-missing-stop") []);
    Emit (input_begin "start-F" "response-F" input_own_stamp);
    Emit (input_partial ~uuid:(Some "start-F") {|{"type":"message_stop"}|} []);
    Emit (input_tick ~uuid:(Some "after-conflicting-stop") []);
    Emit (input_partial ~uuid:(Some "unowned-stop") {|{"type":"message_stop"}|} []);
    Emit (input_tick ~uuid:(Some "after-unowned-stop") []);
    Emit (input_begin "start-G" "response-G" input_own_stamp);
    Emit (input_tick ~uuid:(Some "after-fresh-start") []);
    Emit assistant;Emit result] in
  List.iter (fun uuid ->
    let observation=input_observed uuid observations in
    check bool "unowned boundary cannot retain an input owner" true
      (observation.attribution=Input_evidence.Unattributed && observation.phase=Input_evidence.Consumed))
    ["after-old-start";"after-fresh-stop";"after-missing-stop";"after-conflicting-stop";"after-unowned-stop"];
  check bool "exact historical stop leaves the current D owner intact" true
    (match (input_observed "after-old-stop" observations).attribution with
     | Input_evidence.Inherited group -> group.primary="other" && group.consumed=["other"]
     | _ -> false);
  check bool "new start restores explicit witnessed scope" true
    (match (input_observed "after-fresh-start" observations).attribution with Input_evidence.Inherited _ -> true | _ -> false);
  List.iter (fun uuid -> check int "replayed boundary emits no duplicate observation" 1
      (List.length (List.filter (fun (o : Input_evidence.observation) -> Option.bind o.frame input_frame_uuid=Some uuid) observations)))
    ["start-A";"stop-C"]

let test_input_rejected_partial_identity_cannot_keep_old_inheritance () =
  let observations=run_input_success [
    Emit (input_begin "first" "message-one" input_own_stamp);
    Emit empty_assistant;
    (* Cross-kind reuse of an envelope without a response binding. *)
    Emit (input_begin "assistant-empty-1" "message-two" []);
    Emit (input_tick ~uuid:(Some "after-collision") []);
    Emit (input_begin "third" "message-three" input_own_stamp);
    Emit (input_tick ~uuid:None (input_stamp "other" ["other"]));
    Emit (input_tick ~uuid:(Some "after-missing") []);
    Emit (input_begin "fourth" "message-four" input_own_stamp);
    Emit {|{"type":"stream_event","uuid":"unscoped-start","session_id":"__SESSION__","event":{"type":"message_start","message":{"id":"unscoped-model","model":"claude-fixture"}}}|};
    Emit (input_tick ~uuid:(Some "after-unscoped") []);
    Emit assistant;Emit result] in
  check bool "rejected start retires prior occurrence" true
    ((input_observed "after-collision" observations).attribution=Input_evidence.Unattributed);
  check bool "unidentifiable changed stamp invalidates inherited group" true
    (match (input_observed "after-missing" observations).attribution with Input_evidence.Rejected _ -> true | _ -> false);
  check bool "earlier proven consumption stays true" true
    ((input_observed "after-missing" observations).phase=Input_evidence.Consumed);
  check bool "unscoped start retires former root inheritance" true
    ((input_observed "after-unscoped" observations).attribution=Input_evidence.Unattributed)

let test_input_metadata_duplicate_and_foreign_session_stay_protocol_errors () =
  let duplicate=with_input_fields assistant ["user_message_uuid",`String "__INPUT_UUID__";
    "user_message_uuid",`String "__INPUT_UUID__"] in
  let foreign = match Yojson.Safe.from_string assistant with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc
        (("session_id",`String "foreign-session") :: input_own_stamp @ List.remove_assoc "session_id" fields))
    | _ -> fail "assistant fixture must be an object" in
  List.iter (fun line ->
    with_fixture [Bind_input_uuid;Emit line;Emit result] (fun path ->
      match run_fixture ~on_input_observation:(fun _ -> ()) path with
      | Error (Runtime_claude_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "global JSON/session admission weakened")) [duplicate;foreign]

let suites =
  [ ( "hard-cut"
    , [ test_case
            "tool progress keeps stream open"
            `Quick
            test_tool_progress_keeps_stream_open
      ; test_case "heartbeat exception is stream-only" `Quick test_heartbeat_exception_cannot_relax_auth_json
      ; test_case "root heartbeat scope and UUID ownership" `Quick test_root_heartbeat_owns_only_current_call
      ; test_case "Agent retry clear and cross-kind UUID ownership" `Quick test_agent_retry_identity_clear_and_uuid_interleaving
      ; test_case "Agent retry exception stays producer scoped" `Quick test_agent_retry_observation_exception_is_narrow
      ; test_case "Agent retry requires root native_full" `Quick test_agent_retry_requires_root_native_full
      ; test_case "background tasks leave the root answer alone" `Quick test_tasks_survive_native_return_without_changing_root_response
      ; test_case "child and missing result scope heartbeat ignored" `Quick test_child_heartbeat_and_unknown_result_scope_are_unowned
      ; test_case
            "unknown stream type fails closed"
            `Quick
            test_unknown_stream_type_fails_closed
      ] )
  ; ( "input-attribution"
    , [ test_case "serialized UUID and fresh resume generation" `Quick test_input_uuid_is_serialized_and_fresh_on_resume
      ; test_case "partial group updates and absent result" `Quick test_input_attribution_partial_group_updates_and_absent_result
      ; test_case "malformed foreign and child metadata" `Quick test_input_optional_malformed_foreign_and_child_metadata
      ; test_case "error and batch membership" `Quick test_input_error_and_batch_membership
      ; test_case "rejected partial identity quarantines inheritance" `Quick test_input_rejected_partial_identity_cannot_keep_old_inheritance
      ; test_case "old start retires scope and historical stop preserves it" `Quick test_input_replayed_boundaries_preserve_exact_scope
      ; test_case "typed command owns unstamped Agent tool round" `Quick test_input_typed_command_owns_unstamped_agent_tool_round
      ; test_case "command recovers after child or unscoped partial start" `Quick test_input_command_recovers_after_unowned_partial_start
      ; test_case "command owns native Agent with reused model ID" `Quick test_input_command_owns_native_agent_with_reused_model_id
      ; test_case "strict duplicate and session boundary" `Quick test_input_metadata_duplicate_and_foreign_session_stay_protocol_errors
      ] )
  ]
