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
  ]
