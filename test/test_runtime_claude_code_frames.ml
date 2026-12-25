open Alcotest
open Masc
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

let test_child_parent_witness_uses_original_native_occurrence () =
  let original_parent = match Yojson.Safe.from_string parent_tool_assistant with
    | `Assoc fields ->
        let message = match List.assoc "message" fields with
          | `Assoc message -> message | _ -> fail "parent message" in
        let content = match List.assoc "content" message with
          | `List content -> content | _ -> fail "parent content" in
        replace_wire_field "message" (`Assoc (("content", `List
          (`Assoc ["type", `String "redacted_thinking"; "data", `String "NOT_BODY"] :: content))
          :: List.remove_assoc "content" message)) parent_tool_assistant
    | _ -> fail "parent object" in
  let child uuid =
    {|{"type":"assistant","parent_tool_use_id":"parent-agent","session_id":"__SESSION__","uuid":"|}
    ^ uuid ^ {|","message":{"id":"child-witness-message","role":"assistant","model":"child-model","content":[{"type":"redacted_thinking","data":"NOT_CHILD_BODY"},{"type":"text","text":"CHILD_ONLY"},{"type":"thinking","thinking":"CHILD_REASONING"}]}}|} in
  let reused_parent = replace_wire_field "uuid" (`String "reused-parent-envelope") original_parent in
  let bodies = ref [] in
  let events = ref [] in
  let on_stream_event event =
    events := event :: !events;
    match event with
    | Runtime_claude_stream_event.Child_content_observed
        {invocation=_;observation_id=_;parent_tool_use_id;parent_occurrence;message_id;model;block;channel;text} ->
        bodies := (parent_tool_use_id,message_id,model,block,channel,text,parent_occurrence,
          List.length (task_observations !events)) :: !bodies
    | _ -> () in
  let terminal = replace_wire_field "result" (`String "") result in
  with_fixture
    [Emit empty_assistant; Emit (child "unknown-parent");
     Emit original_parent; Emit (child "before-task");
     Emit (agent_launch_result "parent-agent"); Emit (child "closed-parent");
     Emit (task_wire ~uuid:"registered-after-child" "task_started" task_start_payload);
     Emit reused_parent; Emit (child "ambiguous-parent"); Emit terminal]
    (fun path ->
      match run_fixture ~native:Runtime_native_tools.Native_full ~on_stream_event path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
          check string "child body still cannot supply root reply" "" turn.text;
          (* Assert outside the callback: runtime observers deliberately log
             callback exceptions instead of failing the provider turn. *)
          let bodies=List.map (fun (literal_parent,message,model,block,channel,text,parent,task_count) ->
            check string "supplied child parent remains literal" "parent-agent" literal_parent;
            check (option string) "supplied message remains literal" (Some "child-witness-message") message;
            check string "reported child model" "child-model" model;
            match block with
            | Runtime_claude_stream_event.Assistant_block {uuid;ordinal} ->
                if uuid="before-task" then
                  check int "parent witness does not mint a task observation" 0 task_count;
                (uuid,ordinal,channel,text,parent)
            | Partial_block _ -> fail "complete child used partial identity") (List.rev !bodies) in
          check (list string) "every body snapshot preserves its envelope"
            ["unknown-parent";"unknown-parent";"before-task";"before-task";
             "closed-parent";"closed-parent";"ambiguous-parent";"ambiguous-parent"]
            (List.map (fun (uuid,_,_,_,_) -> uuid) bodies);
          List.iter (fun (uuid,ordinal,channel,text,parent) ->
            (match channel with
             | Runtime_claude_stream_event.Text_content ->
                 check int "original child wire ordinal" 1 ordinal;
                 check string "child text preserved" "CHILD_ONLY" text
             | Thinking_content ->
                 check int "original child thinking ordinal" 2 ordinal;
                 check string "child thinking preserved" "CHILD_REASONING" text);
            if uuid="unknown-parent" || uuid="ambiguous-parent" then
              check bool "unknown or conflicted parent stays unknown" true (Option.is_none parent)
            else match parent with
              | None -> fail "known open/returned root Agent lost original occurrence"
              | Some (parent : Runtime_claude_native_work.native_agent_parent_witness) ->
                  check string "witness uses admitted session" turn.session_id parent.invocation.session_id;
                  check string "witness uses original literal call" "parent-agent" parent.call_id;
                  check string "old witness survives later ID conflict without mutation"
                    "parent-assistant" parent.call_envelope_uuid;
                  check int "original parent wire ordinal, not API index" 1 parent.call_ordinal)
            bodies;
          (match task_observations !events with
           | [observation] ->
               check string "existing task admission retains exact parent"
                 "parent-assistant" observation.owner.call_envelope_uuid;
               check int "existing task shares original ordinal" 1 observation.owner.call_ordinal
           | _ -> fail "child witness altered independent task registration"))
;;

let test_child_parent_witness_refuses_unowned_native_parents () =
  let parent_with_name name = match Yojson.Safe.from_string parent_tool_assistant with
    | `Assoc fields ->
        let message = match List.assoc "message" fields with
          | `Assoc message -> message | _ -> fail "parent message" in
        let content = `List [`Assoc ["type", `String "tool_use"; "id", `String "parent-agent";
          "name", `String name; "input", `Assoc []]] in
        replace_wire_field "message" (`Assoc (("content",content)::List.remove_assoc "content" message))
          parent_tool_assistant
    | _ -> fail "parent object" in
  let nested = replace_wire_field "parent_tool_use_id" (`String "outer-agent") parent_tool_assistant in
  let mcp_agent = {(probe_tool (ref 0)) with name="Agent"} in
  List.iter (fun (native,dynamic_tools,parent) ->
    let bodies=ref [] in
    with_fixture [Emit empty_assistant; Emit parent; Emit child_body_assistant; Emit result]
      (fun path ->
        match run_fixture ~native ~dynamic_tools ~on_stream_event:(function
          | Runtime_claude_stream_event.Child_content_observed {parent_occurrence;_} ->
              bodies := parent_occurrence :: !bodies
          | _ -> ()) path with
        | Error error -> fail (Runtime_claude_error.error_to_string error)
        | Ok _ ->
            check int "unowned body provenance is retained" 3 (List.length !bodies);
            check bool "unowned parent cannot mint a private witness" true
              (List.for_all Option.is_none !bodies)))
    [Runtime_native_tools.Native_read,[],parent_tool_assistant;
     Native_none,[],parent_tool_assistant;
     Native_full,[],nested;
     Native_full,[],parent_with_name "Read";
     Native_full,[mcp_agent],parent_with_name "mcp__masc__Agent"]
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
          let observations = task_observations (List.rev !events) in
          check (list bool) "terminal boundary belongs to each task, not its parent call"
            [false;false;false;false;false;true;true;true;true]
            (List.map (fun (o:Runtime_claude_native_work.native_task_observation) ->
              o.boundary=Task_terminal_observed) observations);
          check (list string) "exact edge order despite native return and task interleaving"
            ["start-one";"start-two";"progress-one";"background-two";"progress-decrease";
             "state-one";"terminal-one";"terminal-metadata";"terminal-two"]
            (List.map (fun (o:Runtime_claude_native_work.native_task_observation) -> o.uuid) observations);
          List.iter (fun (o:Runtime_claude_native_work.native_task_observation) ->
            check string "owner is original root envelope" "parent-assistant" o.owner.call_envelope_uuid;
            check int "parallel Agent calls retain their own ordinal"
              (if o.owner.call_id="parent-agent" then 1 else 2) o.owner.call_ordinal;
            check string "observed session is actual runtime session" turn.session_id o.owner.invocation.session_id) observations;
          let counts = List.filter_map (fun (o:Runtime_claude_native_work.native_task_observation) ->
            match o.event with Task_progress_reported {usage;_} -> Some usage.total_tokens | _ -> None) observations in
          check (list int) "safe numeric floats and decreasing task counts remain observations" [30;3] counts;
          check int "only the two native results finish native calls" 2
            (List.length (List.filter (function Runtime_claude_stream_event.Native_tool_finished _ -> true | _ -> false) !events));
          check int "only the root result ends the turn" 1
            (List.length (List.filter (function Runtime_claude_stream_event.Turn_finished _ -> true | _ -> false) !events)))
;;

let test_task_run_order_replays_and_cross_kind_uuid () =
  let start uuid run = task_wire ~uuid ~run_id:run "task_started" task_start_payload in
  let progress uuid run = task_wire ~uuid ~run_id:run "task_progress" (task_progress_payload (`Int 1)) in
  let events = ref [] in
  with_fixture (List.map (fun x -> Emit x)
    [parent_tool_assistant;agent_retry_frame ~uuid:"retry-owned" ();
     heartbeat_frame ~uuid:"heartbeat-owned" ~parent:"parent-agent" ~tool_name:"Agent" ();
     start "heartbeat-owned" (Some "alpha");
     start "retry-owned" (Some "alpha");start "start" (Some "alpha");start "start" (Some "alpha");
     start "duplicate-start-new-uuid" (Some "alpha");
     agent_retry_frame ~uuid:"start" ();heartbeat_frame ~uuid:"start" ~parent:"parent-agent" ~tool_name:"Agent" ();
     task_wire ~uuid:"terminal-alpha" "task_notification" (task_terminal_payload "completed");
     task_wire ~uuid:"cannot-reopen" "task_updated" ["patch",`Assoc ["status",`String "running"]];
     progress "closed-alpha" (Some "alpha");start "runless" None;start "runless" (Some "omega");
     start "new-run" (Some "omega");start "late-start" (Some "beta");
     progress "late-progress" (Some "alpha");progress "live-progress" (Some "omega");
     task_wire ~uuid:"wrong-call" ~run_id:(Some "omega") ~call_id:(Some "unrelated")
       "task_notification" (task_terminal_payload "failed");
     task_wire ~uuid:"terminal-omega" ~run_id:(Some "omega") "task_notification" (task_terminal_payload "failed");
     task_wire ~uuid:"terminal-again" ~run_id:(Some "omega") "task_notification" (task_terminal_payload "failed");
     assistant;result]) (fun path ->
      match run_fixture ~native:Runtime_native_tools.Native_full
        ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ ->
          check (list (pair string string)) "only registered exact runs and fresh cross-kind UUIDs publish"
            ["start","alpha";"terminal-alpha","alpha";"new-run","omega";
             "live-progress","omega";"terminal-omega","omega";"terminal-again","omega"]
            (task_observations (List.rev !events) |> List.map (fun (o:Runtime_claude_native_work.native_task_observation) -> o.uuid,o.owner.run_id));
          check int "task UUID cannot be reused as retry or heartbeat" 2
            (List.length (List.filter (function Runtime_claude_stream_event.Native_tool_progress _ -> true | _ -> false) !events)))
;;

let test_task_registration_rejects_unowned_and_malformed_frames () =
  let start = task_wire ~uuid:"valid" "task_started" task_start_payload in
  let child = replace_wire_field "parent_tool_use_id" (`String "outer") parent_tool_assistant in
  let reused = replace_wire_field "uuid" (`String "another-root-occurrence") parent_tool_assistant in
  let bad_depth = replace_wire_field "spawn_depth" (`Int 2) start in
  List.iter (fun (native,frames) ->
    let seen = ref [] in
    with_fixture (List.map (fun x -> Emit x) (frames @ [assistant;result])) (fun path ->
      match run_fixture ~native ~on_stream_event:(fun event -> seen := event :: !seen) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> check int "unowned task never acquires a later root call" 0
          (List.length (task_observations !seen))))
    [Runtime_native_tools.Native_read,[parent_tool_assistant;start];
     Native_none,[parent_tool_assistant;start];Native_full,[child;start];
     Native_full,[parent_tool_assistant;reused;start];
     Native_full,[parent_tool_assistant;bad_depth];
     Native_full,[native_tool_assistant;task_wire ~call_id:(Some "native-call-1")
       ~uuid:"read-is-not-agent" "task_started" task_start_payload];
     Native_full,[parent_tool_assistant;replace_wire_field "parent_task_id" (`String "child-parent") start];
     Native_full,[start;parent_tool_assistant;replace_wire_field "uuid" (`String "fresh-unowned-replay") start];
     Native_full,[task_wire ~uuid:"progress-before-owner" "task_progress" (task_progress_payload (`Int 1));
       parent_tool_assistant;start]];
  let malformed = match Yojson.Safe.from_string start with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc (("task_id",`String "collision")::fields))
    | _ -> fail "object" in
  let bad_usage = task_wire ~uuid:"bad-number" "task_progress" (task_progress_payload (`Intlit "9007199254740992")) in
  let bad_patch = task_wire ~uuid:"bad-patch" "task_updated" ["patch",`Assoc
    ["status",`String "running";"status",`String "completed"]] in
  let events = ref [] in
  with_fixture (List.map (fun x -> Emit x)
    [parent_tool_assistant;malformed;replace_wire_field "session_id" (`String "foreign") start;start;
     bad_usage;bad_patch;task_wire ~uuid:"good-number" "task_progress" (task_progress_payload (`Float 1.));
     assistant;result]) (fun path ->
      match run_fixture ~native:Runtime_native_tools.Native_full
        ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
          check string "malformed task telemetry cannot terminate a healthy turn" "MASC_CLAUDE_OK" turn.text;
          check (list string) "malformed/foreign UUIDs do not poison the corrected task"
            ["valid";"good-number"] (task_observations (List.rev !events)
              |> List.map (fun (o:Runtime_claude_native_work.native_task_observation) -> o.uuid)))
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

let capture_native_invocation_proof ?(conflicting_parent=false) ~session_id ~task_first () =
  let inputs=ref [] and parents=ref [] and tasks=ref [] in
  let child=Emit child_body_assistant in
  let start=Emit (task_wire ~uuid:"replayed-task-start" "task_started" task_start_payload) in
  let ordering=if task_first then [start;child] else [child;start] in
  with_fixture
    ([Bind_input_uuid; Emit (with_input_fields parent_tool_assistant input_own_stamp);
      Emit (agent_launch_result "parent-agent")] @ ordering @
     [Emit (with_input_fields assistant (input_stamp "later-input" ["later-input"]))] @
     (if conflicting_parent then
        [Emit (with_input_fields parent_tool_assistant
          (input_stamp "contradictory-input" ["contradictory-input"]))] else []) @
     [Emit (task_wire ~uuid:"replayed-task-progress" "task_progress"
        (task_progress_payload (`Int 7))); Emit result])
    (fun path ->
      match run_fixture ~native:Runtime_native_tools.Native_full
        ~session_mode:(Runtime_claude_turn.Resume {session_id})
        ~on_input_observation:(fun observation -> inputs:=observation :: !inputs)
        ~on_stream_event:(function
          | Runtime_claude_stream_event.Child_content_observed {parent_occurrence=Some parent;_} ->
              parents:=parent :: !parents
          | Native_task_observed observation -> tasks:=observation :: !tasks
          | _ -> ()) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn -> check string "root body remains authored root result" "MASC_CLAUDE_OK" turn.text);
  let inputs=List.rev !inputs in
  let prepared=List.find (fun (o:Input_evidence.observation) ->
    o.frame=None && o.phase=Input_evidence.Prepared) inputs in
  let parents=List.rev !parents and tasks=List.rev !tasks in
  check int "actual child callbacks supply every body witness" 3 (List.length parents);
  check int "actual task callbacks supply registration and progress" 2 (List.length tasks);
  List.iter (fun (parent:Runtime_claude_native_work.native_agent_parent_witness) ->
    check bool "parent refers to actual Prepared ticket object" true (parent.invocation==prepared.ticket)) parents;
  List.iter (fun (task:Runtime_claude_native_work.native_task_observation) ->
    check bool "task refers to same actual invocation ticket object" true
      (task.owner.invocation==prepared.ticket)) tasks;
  prepared,inputs,List.hd parents,List.hd tasks,List.nth tasks 1
;;

let test_native_invocation_proof_rejects_replayed_foreign_owners () =
  let module Binding = Keeper_claude_task_binding in
  let capture ~session_id ~task_first = capture_native_invocation_proof ~session_id ~task_first () in
  let session_id="11111111-1111-4111-8111-111111111111" in
  let first,inputs1,parent1,task1,_=capture ~session_id ~task_first:false in
  let second,inputs2,parent2,task2,progress2=capture ~session_id ~task_first:true in
  let _,_,_,foreign_session_task,_=capture
    ~session_id:"22222222-2222-4222-8222-222222222222" ~task_first:false in
  check string "same resumed provider session" first.ticket.session_id second.ticket.session_id;
  check bool "fresh actual receiver generation despite replayed SDK IDs" false
    (first.ticket.receiver_generation=second.ticket.receiver_generation);
  check bool "fresh actual input UUID despite replayed SDK IDs" false
    (first.ticket.client_uuid=second.ticket.client_uuid);
  check bool "provider parent tuple is exactly replayed" true
    ((parent1.call_id,parent1.call_envelope_uuid,parent1.call_ordinal)=
     (parent2.call_id,parent2.call_envelope_uuid,parent2.call_ordinal));
  check bool "private parent proof cannot stand for the later Prepared ticket" false
    (parent1.invocation.receiver_generation=second.ticket.receiver_generation
     && parent1.invocation.session_id=second.ticket.session_id
     && parent1.invocation.client_uuid=second.ticket.client_uuid);
  check bool "private task tuple is exactly replayed" true
    ((task1.owner.call_id,task1.owner.call_envelope_uuid,task1.owner.call_ordinal)=
     (task2.owner.call_id,task2.owner.call_envelope_uuid,task2.owner.call_ordinal));
  let expect reason = function
    | Error actual -> check bool "exact refusal reason" true (actual=reason)
    | Ok _ -> fail "foreign or failed-first owner unexpectedly bound" in
  let observe binding inputs=List.iter (Binding.observe_input binding) inputs in
  let expect_own label = function
    | Error reason -> fail (label ^ ": " ^ Binding.rejection_to_string reason)
    | Ok (bound:Binding.bound) ->
        check bool "bound uses actual second Prepared ticket" true (bound.ticket==second.ticket);
        (match bound.evidence with
         | Binding.Explicit_group group ->
             check string "original parent input survives the later input interleave"
               second.ticket.client_uuid group.primary
         | Response_inherited _ | Command_inherited _ -> fail "original explicit parent group required") in
  let current=Binding.create () in
  observe current inputs2;
  expect Binding.Foreign_invocation (Binding.bind_task current task1);
  expect_own "foreign same-session owner does not poison canonical binding" (Binding.bind_task current task2);
  expect Binding.Foreign_session (Binding.bind_task current foreign_session_task);
  expect_own "foreign session does not poison canonical progress" (Binding.bind_task current progress2);
  let early_foreign=Binding.create () in
  expect Binding.Missing_ticket (Binding.bind_task early_foreign task1);
  observe early_foreign inputs2;
  expect Binding.Foreign_invocation (Binding.bind_task early_foreign task1);
  expect_own "failed first foreign occurrence has an independent invocation cache key"
    (Binding.bind_task early_foreign task2);
  let early_same=Binding.create () in
  expect Binding.Missing_ticket (Binding.bind_task early_same task2);
  observe early_same inputs2;
  expect Binding.Missing_ticket (Binding.bind_task early_same task2);
  let missing_evidence=Binding.create () in
  Binding.observe_input missing_evidence second;
  expect Binding.Missing_assistant_evidence (Binding.bind_task missing_evidence task2);
  observe missing_evidence inputs2;
  expect Binding.Missing_assistant_evidence (Binding.bind_task missing_evidence task2);
  let conflicted=Binding.create () in
  observe conflicted inputs1;
  let old_bound=match Binding.bind_task conflicted task1 with
    | Ok bound -> bound | Error reason -> fail (Binding.rejection_to_string reason) in
  Binding.observe_input conflicted second;
  expect Binding.Conflicting_invocation (Binding.bind_task conflicted task1);
  check bool "later invocation conflict cannot mutate delivered original binding" true
    (old_bound.ticket==first.ticket && old_bound.observation.owner.invocation==first.ticket)
;;

let test_parent_binding_shares_original_task_evidence () =
  let module Binding = Keeper_claude_task_binding in
  let expect reason = function
    | Error actual -> check bool "shared exact refusal" true (actual=reason)
    | Ok _ -> fail "failed-first owner unexpectedly bound" in
  List.iter (fun task_first ->
    let prepared,inputs,parent,task,progress=capture_native_invocation_proof
      ~session_id:"33333333-3333-4333-8333-333333333333" ~task_first () in
    let observe binding inputs=List.iter (Binding.observe_input binding) inputs in
    let initial=List.filter (fun (o:Input_evidence.observation) ->
      match o.frame with
      | None -> true
      | Some (Input_evidence.Assistant {uuid=Some uuid;_}) -> uuid=parent.call_envelope_uuid
      | Some _ -> false) inputs in
    let binding=Binding.create () in
    observe binding initial;
    let require_parent () = match Binding.bind_parent binding parent with
      | Ok bound -> bound | Error reason -> fail (Binding.rejection_to_string reason) in
    let require_task observation = match Binding.bind_task binding observation with
      | Ok bound -> bound | Error reason -> fail (Binding.rejection_to_string reason) in
    let parent_bound,task_bound=if task_first then
      let task_bound=require_task task in require_parent (),task_bound
      else let parent_bound=require_parent () in parent_bound,require_task task in
    check bool "parent keeps exact captured runtime witness" true (parent_bound.parent==parent);
    check bool "both APIs bind actual original Prepared ticket" true
      (parent_bound.ticket==prepared.ticket && task_bound.ticket==prepared.ticket);
    check bool "both orderings use one original evidence decision" true
      (parent_bound.evidence=task_bound.evidence);
    observe binding inputs;
    let after_parent=require_parent () and after_task=require_task progress in
    check bool "later input preserves original shared evidence" true
      (after_parent.evidence=parent_bound.evidence && after_task.evidence=task_bound.evidence);
    (match after_parent.evidence with
     | Binding.Explicit_group group ->
         check string "original Agent input, not later response group" prepared.ticket.client_uuid group.primary
     | Response_inherited _ | Command_inherited _ -> fail "explicit original Agent input required");
    let parent_first_failure=Binding.create () in
    expect Binding.Missing_ticket (Binding.bind_parent parent_first_failure parent);
    observe parent_first_failure inputs;
    expect Binding.Missing_ticket (Binding.bind_task parent_first_failure task);
    let task_first_failure=Binding.create () in
    Binding.observe_input task_first_failure prepared;
    expect Binding.Missing_assistant_evidence (Binding.bind_task task_first_failure task);
    observe task_first_failure inputs;
    expect Binding.Missing_assistant_evidence (Binding.bind_parent task_first_failure parent))
    [false;true]
;;

let test_parent_binding_refuses_foreign_and_conflicting_evidence () =
  let module Binding = Keeper_claude_task_binding in
  let session_id="44444444-4444-4444-8444-444444444444" in
  let _,_,old_parent,old_task,_=capture_native_invocation_proof ~session_id ~task_first:false () in
  let prepared,inputs,parent,task,progress=capture_native_invocation_proof ~session_id ~task_first:true () in
  let _,_,foreign_parent,_,_=capture_native_invocation_proof
    ~session_id:"55555555-5555-4555-8555-555555555555" ~task_first:false () in
  let expect reason = function
    | Error actual -> check bool "exact shared refusal" true (actual=reason)
    | Ok _ -> fail "foreign or contradicted owner unexpectedly bound" in
  let binding=Binding.create () in
  List.iter (Binding.observe_input binding) inputs;
  expect Binding.Foreign_invocation (Binding.bind_parent binding old_parent);
  let held_task=match Binding.bind_task binding task with
    | Ok bound -> bound | Error reason -> fail (Binding.rejection_to_string reason) in
  expect Binding.Foreign_invocation (Binding.bind_task binding old_task);
  let held_parent=match Binding.bind_parent binding parent with
    | Ok bound -> bound | Error reason -> fail (Binding.rejection_to_string reason) in
  expect Binding.Foreign_session (Binding.bind_parent binding foreign_parent);
  (match Binding.bind_task binding progress with
   | Ok bound -> check bool "foreign parent does not poison current shared owner" true
       (bound.ticket==prepared.ticket && bound.evidence=held_parent.evidence)
   | Error reason -> fail (Binding.rejection_to_string reason));
  check bool "new bound parent certifies original invocation only" true
    (held_parent.ticket==prepared.ticket && held_parent.parent==parent
     && held_parent.evidence=held_task.evidence);
  let contradictory_prepared,contradictory_inputs,contradictory_parent,contradictory_task,contradictory_progress=
    capture_native_invocation_proof ~conflicting_parent:true ~session_id ~task_first:true () in
  let contradiction=List.find (fun (o:Input_evidence.observation) ->
    match o.attribution with
    | Input_evidence.Rejected Input_evidence.Conflicting_frame_replay -> true
    | Unattributed | Explicit _ | Inherited _ | Command_inherited _ | Rejected _ -> false)
    contradictory_inputs in
  let rec before_contradiction acc = function
    | o::_ when o==contradiction -> List.rev acc
    | o::rest -> before_contradiction (o::acc) rest
    | [] -> fail "actual private contradiction is absent" in
  let conflicted=Binding.create () in
  List.iter (Binding.observe_input conflicted) (before_contradiction [] contradictory_inputs);
  let original_parent=match Binding.bind_parent conflicted contradictory_parent with
    | Ok bound -> bound | Error reason -> fail (Binding.rejection_to_string reason) in
  let original_task=match Binding.bind_task conflicted contradictory_task with
    | Ok bound -> bound | Error reason -> fail (Binding.rejection_to_string reason) in
  Binding.observe_input conflicted contradiction;
  expect Binding.Conflicting_assistant_evidence (Binding.bind_parent conflicted contradictory_parent);
  expect Binding.Conflicting_assistant_evidence (Binding.bind_task conflicted contradictory_progress);
  check bool "contradiction leaves already delivered values unchanged" true
    (original_parent.ticket==contradictory_prepared.ticket
     && original_task.ticket==contradictory_prepared.ticket
     && original_parent.evidence=original_task.evidence);
  Binding.observe_input binding contradictory_prepared;
  expect Binding.Conflicting_invocation (Binding.bind_parent binding parent);
  expect Binding.Conflicting_invocation (Binding.bind_task binding progress)
;;

let test_complete_child_binding_preserves_actual_invocation_provenance () =
  let module Binding = Keeper_claude_task_binding in
  let capture ?(session_id="66666666-6666-4666-8666-666666666666") ?(unknown_before_parent=false) ?(message_id=Some "child-body-message") known =
    let inputs=ref [] and contents=ref [] in
    let child=match Yojson.Safe.from_string child_body_assistant with
      | `Assoc fields ->
          let message=match List.assoc "message" fields with `Assoc fields -> fields
            | _ -> fail "actual child fixture message object" in
          let message=List.remove_assoc "id" message @
            Option.to_list (Option.map (fun value -> "id",`String value) message_id) in
          replace_wire_field "message" (`Assoc message) child_body_assistant
      | _ -> fail "actual child fixture object" in
    let parent=if known then [Emit (with_input_fields parent_tool_assistant input_own_stamp)] else [] in
    with_fixture ([Bind_input_uuid] @
      (if unknown_before_parent then [Emit child] else []) @ parent @
      [Emit child;Emit assistant;Emit result]) (fun path ->
        match run_fixture ~native:Runtime_native_tools.Native_full
          ~session_mode:(Runtime_claude_turn.Resume
            {session_id})
          ~on_input_observation:(fun value -> inputs:=value :: !inputs)
          ~on_stream_event:(function
            | Runtime_claude_stream_event.Child_content_observed content -> contents:=content :: !contents
            | _ -> ()) path with
        | Error error -> fail (Runtime_claude_error.error_to_string error)
        | Ok turn -> check string "actual child capture leaves root reply intact" "MASC_CLAUDE_OK" turn.text);
    let inputs=List.rev !inputs and contents=List.rev !contents in
    let prepared=List.find (fun (o:Input_evidence.observation) ->
      o.frame=None && o.phase=Input_evidence.Prepared) inputs in
    check int "complete text/thinking/empty body observations"
      (if unknown_before_parent then 6 else 3) (List.length contents);
    List.iter (fun (content:Runtime_claude_stream_event.complete_child_content) ->
      check bool "all bodies retain actual Prepared ticket" true (content.invocation==prepared.ticket)) contents;
    let first_id=(List.hd contents).observation_id in
    check bool "accepted complete frame has actual observation identity" true (String.length first_id>0);
    List.iter (fun (content:Runtime_claude_stream_event.complete_child_content) ->
      check string "all original frame blocks share one observation ID" first_id content.observation_id)
      (List.take 3 contents);
    if unknown_before_parent then begin
      let later_id=(List.nth contents 3).observation_id in
      check bool "same provider replay before/after parent remains distinct observations" false (first_id=later_id);
      List.iter (fun (content:Runtime_claude_stream_event.complete_child_content) ->
        check string "later complete frame blocks share its new observation ID" later_id content.observation_id)
        (List.drop 3 contents)
    end;
    inputs,contents in
  let _,old_contents=capture true in
  let old_content=List.hd old_contents in
  let inputs,contents=capture ~unknown_before_parent:true true in
  let before_parent=List.hd contents in
  let content=List.nth contents 3 in
  let unknown_inputs,unknown_contents=capture false in
  let unknown=List.hd unknown_contents in
  let _,foreign_contents=capture ~session_id:"77777777-7777-4777-8777-777777777777" true in
  let binding=Binding.create () in
  List.iter (Binding.observe_input binding) inputs;
  (match Binding.bind_child binding old_content with
   | Error Binding.Foreign_invocation -> ()
   | Error reason -> fail (Binding.rejection_to_string reason)
   | Ok _ -> fail "old genuine child bound to another actual invocation");
  (match Binding.bind_child binding (List.hd foreign_contents) with
   | Error Binding.Foreign_session -> ()
   | Error reason -> fail (Binding.rejection_to_string reason)
   | Ok _ -> fail "genuine child from another session was bound");
  (match Binding.bind_child binding before_parent with
   | Error Binding.Unknown_parent -> ()
   | Error reason -> fail (Binding.rejection_to_string reason)
   | Ok _ -> fail "body unknown at observation time was retroactively upgraded");
  (match Binding.bind_child binding content with
   | Error reason -> fail (Binding.rejection_to_string reason)
   | Ok bound ->
       check bool "bound preserves exact private child observation" true (bound.content==content);
       check bool "original parent input is same actual runtime invocation" true
         (bound.parent_input.ticket==content.invocation);
       check string "private producer preserves actual child body" "CHILD_ONLY" bound.content.text);
  let module Child = Keeper_child_content in
  let source=Keeper_native_task_journal.Autonomous_turn
    (Ids.Turn_ref.make ~trace_id:"child+&/view" ~absolute_turn:1) in
  let attempt : Runtime_native_tasks.attempt =
    {routing_run_id="route+&/scope";runtime_id="claude";lane_attempt_index=2} in
  let prepare ?(redact_text=fun _ -> "MASK") observation=match Child.prepare ~keeper_name:"fixture-child" ~source ~attempt
      ~redact_text observation with
    | Ok publication -> Child.view publication
    | Error error -> fail (Child.error_to_string error) in
  let known_decision=Binding.observe_child binding content in
  let unknown_decision=Binding.observe_child binding before_parent in
  let known=prepare known_decision and prior_unknown=prepare unknown_decision in
  check string "publication body is redacted" "MASK" known.text;
  check string "publication model is redacted" "MASK" known.model;
  check string "identity is actual accepted observation, not provider spelling" content.observation_id known.observation_id;
  check string "opaque attempt identity is preserved" attempt.routing_run_id known.origin.attempt.routing_run_id;
  (match known.attribution,prior_unknown.attribution with
   | Child.Original_parent_input Child.Explicit_parent_input,
     Parent_input_refused Binding.Unknown_parent -> ()
   | _ -> fail "sealed actual decision was changed during publication");
  check bool "prior unknown observation retains its distinct ID" false (known.observation_id=prior_unknown.observation_id);
  let reread=Child.redact (fun _ -> "PUBLIC_MASK") prior_unknown in
  check string "read boundary re-redacts body" "PUBLIC_MASK" reread.text;
  check string "read boundary re-redacts reported model" "PUBLIC_MASK" reread.model;
  check bool "read redaction preserves all provenance and refusal" true
    (reread.origin=prior_unknown.origin && reread.observation_id=prior_unknown.observation_id
     && reread.envelope_uuid=prior_unknown.envelope_uuid && reread.ordinal=prior_unknown.ordinal
     && reread.channel=prior_unknown.channel && reread.parent_tool_use_id=prior_unknown.parent_tool_use_id
     && reread.parent_occurrence=prior_unknown.parent_occurrence && reread.message_id=prior_unknown.message_id
     && reread.attribution=prior_unknown.attribution);
  let wire value=Child.to_json value |> Yojson.Safe.to_string |> Yojson.Safe.from_string in
  List.iter (fun value -> match Child.of_json (wire value) with
    | Ok decoded -> check bool "actual sealed publication roundtrips as unprivileged public view" true (decoded=value)
    | Error error -> fail (Child.error_to_string error)) [known;prior_unknown;reread];
  List.iter (fun message_id ->
    let captured_inputs,captured_contents=capture ~message_id true in
    let captured_binding=Binding.create () in
    List.iter (Binding.observe_input captured_binding) captured_inputs;
    let captured=List.hd captured_contents in
    let actual=prepare (Binding.observe_child captured_binding captured) in
    check (option string) "accepted empty/absent provider correlation is preserved" message_id actual.message_id;
    match Child.of_json (wire actual) with
    | Ok decoded -> check (option string) "empty and absent message IDs stay distinct through actual public roundtrip"
        message_id decoded.message_id
    | Error error -> fail (Child.error_to_string error)) [Some "";None];
  List.iter (fun (captured:Runtime_claude_stream_event.complete_child_content) ->
    let actual=prepare ~redact_text:Fun.id (Binding.observe_child binding captured) in
    check bool "actual captured Text/Thinking channel is preserved" true (actual.channel=captured.channel);
    check string "actual complete empty/nonempty snapshot is preserved with identity redactor" captured.text actual.text;
    match Child.of_json (wire actual) with
    | Ok decoded -> check bool "actual Thinking/empty body public roundtrip" true (decoded=actual)
    | Error error -> fail (Child.error_to_string error)) (List.drop 3 contents);
  let early=Binding.create () in
  let early_decision=Binding.observe_child early content in
  List.iter (Binding.observe_input early) inputs;
  List.iter (fun decision -> match decision with
    | Binding.Child_rejected {content=retained;reason=Binding.Missing_ticket} ->
        check bool "sealed failure retains exact actual content" true (retained==content)
    | Child_rejected _ | Child_bound _ -> fail "shared failed-first decision was changed")
    [early_decision;Binding.observe_child early content];
  let early_view=prepare early_decision in
  (match early_view.attribution with Child.Parent_input_refused Binding.Missing_ticket -> ()
   | _ -> fail "publication fabricated original input evidence");
  let replace key value = function
    | `Assoc fields -> `Assoc ((key,value)::List.remove_assoc key fields)
    | _ -> fail "wire object required" in
  let remove key = function `Assoc fields -> `Assoc (List.remove_assoc key fields)
    | _ -> fail "wire object required" in
  let known_wire=wire known and unknown_wire=wire prior_unknown in
  let malformed=[
    replace "schema" (`String "unknown-schema") known_wire;
    replace "unknown" (`Bool true) known_wire;
    (match known_wire with `Assoc fields -> `Assoc (("text",`String "duplicate")::fields) | _ -> fail "object");
    replace "ordinal" (`Int (-1)) known_wire;
    replace "ordinal" (`Intlit "9007199254740992") known_wire;
    replace "ordinal" (`Float 1.5) known_wire;
    replace "observation_id" `Null known_wire;
    replace "message_id" `Null known_wire;
    replace "parent_occurrence" `Null unknown_wire;
    replace "parent_tool_use_id" (`String "foreign-parent") known_wire;
    replace "attribution" (`Assoc ["kind",`String "parent_input_refused";
      "reason",`Assoc ["kind",`String "unknown_parent";
        "input_rejection",`String "invalid_group"]]) unknown_wire;
    replace "attribution" (`Assoc ["kind",`String "original_parent_input";
      "evidence",`Assoc ["kind",`String "command_inherited";"stamp_uuid",`Null]]) known_wire;
    remove "observation_id" known_wire] in
  List.iter (fun json -> match Child.of_json json with
    | Error _ -> () | Ok _ -> fail "malformed child transport was accepted") malformed;
  (match Child.of_json (remove "message_id" known_wire) with
   | Ok decoded -> check (option string) "absent optional message remains absent" None decoded.message_id
   | Error error -> fail (Child.error_to_string error));
  let unknown_binding=Binding.create () in
  List.iter (Binding.observe_input unknown_binding) unknown_inputs;
  (match Binding.bind_child unknown_binding unknown with
   | Error Binding.Unknown_parent -> ()
   | Error reason -> fail (Binding.rejection_to_string reason)
   | Ok _ -> fail "unknown child fabricated a parent input");
  (match Binding.bind_child binding unknown with
   | Error Binding.Foreign_invocation -> ()
   | Error reason -> fail (Binding.rejection_to_string reason)
   | Ok _ -> fail "unknown parent's old private content lost invocation provenance")
;;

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
      ; test_case "parent/task bindings share original input and failed-first decisions" `Quick
            test_parent_binding_shares_original_task_evidence
      ; test_case "parent binding rejects foreign or contradictory actual private evidence" `Quick
            test_parent_binding_refuses_foreign_and_conflicting_evidence
      ; test_case "private complete child binding keeps actual invocation provenance" `Quick
            test_complete_child_binding_preserves_actual_invocation_provenance
      ; test_case "native invocation proof refuses exact foreign SDK replays" `Quick
            test_native_invocation_proof_rejects_replayed_foreign_owners
      ; test_case "child witness retains original open/returned native parent" `Quick
            test_child_parent_witness_uses_original_native_occurrence
      ; test_case "child witness refuses unowned native parents" `Quick
            test_child_parent_witness_refuses_unowned_native_parents
      ; test_case "tasks survive native return with exact root ownership" `Quick test_tasks_survive_native_return_without_changing_root_response
      ; test_case "task run ordering and cross-kind UUID replay" `Quick test_task_run_order_replays_and_cross_kind_uuid
      ; test_case "unowned and malformed tasks preserve the healthy turn" `Quick test_task_registration_rejects_unowned_and_malformed_frames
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
