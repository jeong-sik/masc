open Alcotest
open Masc
open Test_runtime_codex_app_server_fixture

let test_developer_context_preserves_authority_and_history () =
  List.iter (fun (thread, expected_roles) ->
    let capture_path = Filename.temp_file "masc-codex-context-" ".jsonl" in
    Fun.protect ~finally:(fun () -> Sys.remove capture_path) (fun () ->
      with_fixture ~capture_path ~inject_items:true
        [ init_result; account_chatgpt; thread_result
        ; {|{"id":4,"result":{}}|}
        ; {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}
        ; item_completed; turn_completed ]
        (fun path ->
          match run_fixture ~thread
            ~developer_instructions:"stable policy"
            ~developer_context:["current fact"]
            ~history:[{ Runtime_codex_turn.role = User; text = "prior history" }]
            ~prompt:"current question" path with
          | Error error -> fail (Runtime_codex_error.error_to_string error)
          | Ok _ ->
              let requests = Masc_test_deps.read_file capture_path
                |> String.split_on_char '\n'
                |> List.filter (fun line -> String.trim line <> "")
                |> List.map Yojson.Safe.from_string in
              let open Yojson.Safe.Util in
              let request method_ = List.find (fun j -> member "method" j = `String method_) requests
                |> member "params" in
              let thread_method = match thread with
                | Runtime_codex_config.Ephemeral | Persistent Start -> "thread/start"
                | Persistent (Resume _) -> "thread/resume" in
              check string "stable policy remains separate" "stable policy"
                (request thread_method |> member "developerInstructions" |> to_string);
              check string "only a resume asks Codex to leave the past turns out"
                (match thread with
                 | Runtime_codex_config.Ephemeral | Persistent Start -> "null"
                 | Persistent (Resume _) -> "true")
                (Yojson.Safe.to_string (request thread_method |> member "excludeTurns"));
              check string "only an ephemeral start asks Codex to keep nothing on disk"
                (match thread with
                 | Runtime_codex_config.Ephemeral -> "true"
                 | Persistent Start -> "false"
                 | Persistent (Resume _) -> "null")
                (Yojson.Safe.to_string (request thread_method |> member "ephemeral"));
              let items = request "thread/inject_items" |> member "items" |> to_list in
              check (list string) "context retains developer authority; resume omits history"
                expected_roles (List.map (fun j -> member "role" j |> to_string) items);
              let last = List.hd (List.rev items) in
              check string "context bytes unchanged" "current fact"
                (last |> member "content" |> to_list |> List.hd |> member "text" |> to_string);
              check string "user prompt unchanged" "current question"
                (request "turn/start" |> member "input" |> to_list |> List.hd |> member "text" |> to_string))))
    [ Runtime_codex_config.Ephemeral, ["user"; "developer"]
    ; Persistent Start, ["user"; "developer"]
    ; Persistent (Resume { thread_id = "thread-1" }), ["developer"] ]
;;

let test_history_is_injected_before_turn () =
  let injected = {|{"id":4,"result":{}}|} in
  let turn_after_injection = {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|} in
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; injected
    ; turn_after_injection
    ; item_completed
    ; turn_completed
    ]
    (fun path ->
       let history =
         [ { Runtime_codex_turn.role = User; text = "previous user" }
         ; { Runtime_codex_turn.role = Assistant; text = "previous assistant" }
         ]
       in
       match run_fixture ~history path with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok result -> check string "text" "MASC_SUBSCRIPTION_OK" result.text)
;;

let test_thread_resume_skips_history_injection () =
  let history =
    [ { Runtime_codex_turn.role = User; text = "already in official thread" } ]
  in
  with_fixture
    [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
    (fun path ->
       match
         run_fixture
           ~thread:(Runtime_codex_config.Persistent (Resume { thread_id = "thread-1" }))
           ~history
           path
       with
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok result ->
         check bool "resumed" true result.resumed;
         check string "thread" "thread-1" result.thread_id)
;;

let test_thread_resume_sends_dynamic_tools () =
  let capture_path = Filename.temp_file "masc-codex-resume-requests-" ".jsonl" in
  Fun.protect
    ~finally:(fun () -> Sys.remove capture_path)
    (fun () ->
       let tool : Runtime_codex_turn.dynamic_tool =
         { name = "masc_probe"
         ; description = "Return a deterministic fixture marker"
         ; input_schema = `Assoc [ "type", `String "object" ]
         ; loading = Runtime_official_client_tool.On_demand
         ; result_bound = Runtime_official_client_tool.Unbounded
         ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
         ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
             (fun ~call_id:_ _ ->
               { success = true; content = "unused"; content_blocks = None; abort_turn = None; on_response_sent = None })
         }
       in
       with_fixture
         ~capture_path
         [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
         (fun path ->
            match
              run_fixture
                ~dynamic_tools:[ tool ]
                ~thread:(Runtime_codex_config.Persistent (Resume { thread_id = "thread-1" }))
                path
            with
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok _ -> ());
       let requests =
         In_channel.with_open_bin capture_path (fun input ->
           In_channel.input_lines input |> List.map Yojson.Safe.from_string)
       in
       let resume_request =
         List.find
           (fun json -> Yojson.Safe.Util.member "id" json = `Int 3)
           requests
       in
       let dynamic_tools =
         resume_request
         |> Yojson.Safe.Util.member "params"
         |> Yojson.Safe.Util.member "dynamicTools"
         |> Yojson.Safe.Util.to_list
       in
       check int "resume tool count" 1 (List.length dynamic_tools);
       check string "resume tool name" "masc_probe"
         (dynamic_tools
          |> List.hd
          |> Yojson.Safe.Util.member "name"
          |> Yojson.Safe.Util.to_string))
;;

(* The server refuses a deferred dynamic tool three ways, and this spec has
   to clear all three at once or thread/start is rejected whole: the legacy
   ["type": "function"] tag cannot defer, a missing [namespace] answers
   "deferred dynamic tool must include a namespace", and an empty one answers
   "dynamic tool namespace must not be empty". The word itself carries no
   meaning here -- nothing reads it back -- so what is pinned is that one is
   sent and that every tool sends the same one, never which word it is. *)
let test_dynamic_tools_clear_what_the_server_needs_to_defer () =
  let capture_path = Filename.temp_file "masc-codex-defer-requests-" ".jsonl" in
  Fun.protect
    ~finally:(fun () -> Sys.remove capture_path)
    (fun () ->
       let declare ?(loading = Runtime_official_client_tool.On_demand) name
         : Runtime_codex_turn.dynamic_tool =
         { name
         ; description = "Return a deterministic fixture marker"
         ; input_schema = `Assoc [ "type", `String "object" ]
         ; loading
         ; result_bound = Runtime_official_client_tool.Unbounded
         ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
         ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
             (fun ~call_id:_ _ ->
               { success = true; content = "unused"; content_blocks = None; abort_turn = None; on_response_sent = None })
         }
       in
       let tool = declare "masc_probe" in
       (* Declared upfront (#39445): still namespaced like its sibling, but
          the server is told not to hold its schema back. *)
       let sibling = declare ~loading:Runtime_official_client_tool.Upfront "masc_probe_sibling" in
       with_fixture
         ~capture_path
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun path ->
            match run_fixture ~dynamic_tools:[ tool; sibling ] path with
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok _ -> ());
       let requests =
         In_channel.with_open_bin capture_path (fun input ->
           In_channel.input_lines input |> List.map Yojson.Safe.from_string)
       in
       let tool_jsons =
         List.find (fun json -> Yojson.Safe.Util.member "id" json = `Int 3) requests
         |> Yojson.Safe.Util.member "params"
         |> Yojson.Safe.Util.member "dynamicTools"
         |> Yojson.Safe.Util.to_list
       in
       let tool_json = List.hd tool_jsons in
       (* Two tools, read both. One word per tool was measured on the live
          protocol and the declared tools went missing: asked to name three
          tools it could call, the model named only Codex's own built-ins.
          Whatever word is sent, every tool has to send the same one. *)
       check
         int
         "the tools name one word between them"
         1
         (List.map
            (fun json -> Yojson.Safe.Util.member "namespace" json |> Yojson.Safe.Util.to_string)
            tool_jsons
          |> List.sort_uniq String.compare
          |> List.length);
       check
         bool
         "the legacy type tag is absent, so this is the canonical encoding"
         true
         (Yojson.Safe.Util.member "type" tool_json = `Null);
       check
         bool
         "a namespace is sent and is not empty"
         true
         (Yojson.Safe.Util.member "namespace" tool_json
          |> Yojson.Safe.Util.to_string
          |> fun sent -> String.length sent > 0);
       check
         bool
         "and the tool is deferred, which is the only reason the server wants one"
         true
         (Yojson.Safe.Util.member "deferLoading" tool_json |> Yojson.Safe.Util.to_bool);
       check
         bool
         "a tool declared upfront is sent with deferLoading false"
         false
         (List.find
            (fun json -> Yojson.Safe.Util.member "name" json = `String "masc_probe_sibling")
            tool_jsons
          |> Yojson.Safe.Util.member "deferLoading"
          |> Yojson.Safe.Util.to_bool))
;;

let test_thread_resume_rejects_identity_mismatch () =
  let wrong_thread =
    {|{"id":3,"result":{"thread":{"id":"thread-other"},"model":"gpt-fixture"}}|}
  in
  with_fixture
    [ init_result; account_chatgpt; wrong_thread; turn_result; item_completed; turn_completed ]
    (fun path ->
       match
         run_fixture
           ~thread:(Runtime_codex_config.Persistent (Resume { thread_id = "thread-1" }))
           path
       with
       | Error (Runtime_codex_error.Protocol_error _) -> ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "thread/resume admitted a different returned thread id")
;;

let test_keeper_preserves_typed_history_on_codex_wire () =
  let capture_path = Filename.temp_file "masc-codex-typed-history-" ".jsonl" in
  Fun.protect
    ~finally:(fun () -> Sys.remove capture_path)
    (fun () ->
       let assistant_message : Agent_core.Types.message =
         { origin = Llm_provider.Types.Conversation;  role = Assistant
         ; content =
             [ ToolUse
                 { id = "prior-call"
                 ; name = "prior_tool"
                 ; input = `Assoc [ "path", `String "README.md" ]
                 }
             ]
         ; name = None
         ; tool_call_id = None
         ; metadata = []
         }
       in
       let tool_message =
         Agent_core.Types.tool_result_msg
           ~tool_use_id:"prior-call"
           ~content:"prior tool output"
           ()
       in
       let injected = {|{"id":4,"result":{}}|} in
       let turn_after_injection =
         {|{"id":5,"result":{"turn":{"id":"turn-1"}}}|}
       in
       with_fixture
         ~capture_path
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; injected
         ; turn_after_injection
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~initial_messages:[ assistant_message; tool_message ]
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> ());
       let requests =
         In_channel.with_open_bin capture_path (fun input ->
           In_channel.input_lines input |> List.map Yojson.Safe.from_string)
       in
       let items =
         requests
         |> List.find (fun json -> Yojson.Safe.Util.member "id" json = `Int 4)
         |> Yojson.Safe.Util.member "params"
         |> Yojson.Safe.Util.member "items"
         |> Yojson.Safe.Util.to_list
       in
       check int "typed history item count" 2 (List.length items);
       check
         (list string)
         "wire roles"
         [ "assistant"; "user" ]
         (List.map
            (fun item ->
               item
               |> Yojson.Safe.Util.member "role"
               |> Yojson.Safe.Util.to_string)
            items);
       List.iter2
         (fun expected item ->
            let encoded =
              item
              |> Yojson.Safe.Util.member "content"
              |> Yojson.Safe.Util.to_list
              |> List.hd
              |> Yojson.Safe.Util.member "text"
              |> Yojson.Safe.Util.to_string
              |> Yojson.Safe.from_string
              |> Yojson.Safe.Util.member "message"
            in
            check string
              "canonical history message"
              (Keeper_official_client_context_codec.(message_to_json Canonical_source) expected
               |> Yojson.Safe.to_string)
              (Yojson.Safe.to_string encoded))
         [ assistant_message; tool_message ]
         items)
;;

let test_keeper_context_lifecycle_three_settled_turns () =
  let module Assembly = Masc.Keeper_context_assembly in
  let module Store = Masc.Keeper_official_client_session_store in
  let open Yojson.Safe.Util in
  let base_path = temp_workspace "keeper-context-lifecycle-" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) @@ fun () ->
  let keeper_name = "codex-lifecycle-fixture" in
  let goal = "Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools." in
  let same = "한글 \"repeated\"\n\\source" in
  let encoded_carrier text =
    let message : Agent_core.Types.message =
      { origin = Llm_provider.Types.System_context;  role = System; content = [Text text]; name = None; tool_call_id = None;
        metadata = [] } in
    Keeper_official_client_context_codec.(encode Canonical_source) message in
  let assembly changed = Assembly.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None
    ~blocks:[Prompt_block_id.Dynamic_context,same;
      Prompt_block_id.Memory_os_recall,(if changed then same ^ " revised" else same)] in
  let initial = assembly false and changed = assembly true in
  let rec third_turn = function
    | `String "turn-2" -> `String "turn-3"
    | `Assoc fields -> `Assoc (List.map (fun (key,value) -> key,third_turn value) fields)
    | `List values -> `List (List.map third_turn values)
    | value -> value in
  let frames ordinal =
    if ordinal=1 then [init_result;account_chatgpt;thread_result;turn_result;item_completed;turn_completed]
    else let rows=[init_result;account_chatgpt;thread_result;resumed_turn_result;resumed_item_completed;resumed_turn_completed] in
      if ordinal=2 then rows else List.map (fun row -> Yojson.Safe.from_string row |> third_turn |> Yojson.Safe.to_string) rows in
  let attempts = ref [] and settled_thread = ref None in
  List.iter (fun (ordinal,issued) ->
    let capture = Filename.concat base_path (Printf.sprintf "wire-%d.jsonl" ordinal) in
    let trace = Filename.concat base_path (Printf.sprintf "trace-%d.jsonl" ordinal) in
    let hooks : Agent_core.Hooks.hooks = {Agent_core.Hooks.empty with
      before_turn_params=Some (function
        | BeforeTurnParams {current_params;_} ->
          AdjustParams {current_params with extra_system_context=issued.Assembly.extra_system_context}
        | _ -> Continue)} in
    with_fixture ~capture_path:capture (frames ordinal) (fun cli_path ->
      match run_keeper_turn ~base_path ~keeper_name ~raw_trace_path:trace ~goal
        ~session_id:fixture_trace_with_no_completed_turn ~hooks
        ~official_client_composed_context:(fun () -> Some issued)
        ~cli_path ~model:"gpt-fixture" () with
      | Error error -> fail (Agent_core.Error.to_string error)
      | Ok result ->
        check int "actual session advances through settled turns" ordinal result.turns;
        (match ordinal, (Option.get result.runtime_observation).client_session with
         | 1, Some (Codex_start _) -> ()
         | (2 | 3), Some (Codex_resume receipt) ->
           check bool "only the changed memory goes out on the third wire" true
             (List.assoc_opt Prompt_block_id.Memory_os_recall receipt.blocks =
              Some (if ordinal = 3 then Runtime_prompt_delivery.Whole else Held));
           check bool "the identical World State stays off both resume wires" true
             (List.assoc_opt Prompt_block_id.Dynamic_context receipt.blocks = Some Runtime_prompt_delivery.Held)
         | _ -> fail "missing or mismatched Codex session decision"));
    let stored = match Store.load ~base_path ~keeper_name |> Result.map_error Store.read_error_to_string with
      | Ok (Some stored) -> stored | Ok None -> fail "settled session missing"
      | Error detail -> fail detail in
    let expected_turn = Printf.sprintf "turn-%d" ordinal in
    let settlement = match stored.phase with
      | Store.Settled settlement -> settlement
      | _ -> fail "actual run did not settle vendor session" in
    check string "all turns settle the same vendor thread" "thread-1" settlement.session_id;
    check string "exact completed turn is durable" expected_turn settlement.turn_id;
    check int "persisted turn count advances" ordinal stored.turn_count;
    let frontier = match stored.context_frontier with
      | Some frontier -> frontier | None -> fail "settled context frontier missing" in
    check bool "held context requires real completion acknowledgement" true
      (frontier.acknowledged_turn=Some settlement);
    let acknowledged_blocks = List.filter_map (fun (held : Store.held_context) ->
      match held.context with
      | Store.Context_block block -> Some (Prompt_block_id.to_string block, held.sha256)
      | Store.Codex_system_prompt -> None
      | Store.Context_section _ | Store.Context_section_row _ | Store.Context_memory_row _
      | Store.Context_carrier
      | Store.Librarian_working_state | Store.Historical_task_reference | Store.Tool_result_receipts ->
        fail "unexpected non-issuer context in the fixture") frontier.held_context in
    check int "both issuer identities remain acknowledged" 2 (List.length acknowledged_blocks);
    let expected_blocks = List.map (fun (block,text) ->
      Prompt_block_id.to_string block, Agent_core_sha256.hex text) issued.blocks in
    check (list (pair string string)) "settlement replaces changed block digest and preserves unchanged digest"
      (List.sort compare expected_blocks) (List.sort compare acknowledged_blocks);
    let records = match Agent_core.Raw_trace.read_all ~path:trace () with
      | Ok rows -> rows | Error error -> fail (Agent_core.Error.to_string error) in
    let started = List.find (fun (row:Agent_core.Raw_trace.record) -> row.record_type=Run_started) records in
    check bool "each turn owns a distinct raw-trace attempt" false (List.mem started.worker_run_id !attempts);
    attempts := started.worker_run_id :: !attempts;
    let written = In_channel.with_open_bin capture In_channel.input_lines in
    let calls = List.map Yojson.Safe.from_string written in
    let turn_request = List.find (fun call -> member "method" call = `String "turn/start") calls in
    let actual_prompt = match turn_request |> member "params" |> member "input" |> to_list with
      | [item] when member "type" item = `String "text" -> member "text" item |> to_string
      | _ -> fail "this text-only lifecycle fixture must submit exactly one turn input" in
    let expected_prompt =
      if ordinal < 3 then goal
      else "SYSTEM:\n" ^ encoded_carrier (same ^ " revised") ^ "\n\n" ^ goal in
    check string "actual full turn text excludes every locally omitted block" expected_prompt actual_prompt;
    let session_method = if ordinal=1 then "thread/start" else "thread/resume" in
    let session_requests = List.filter (fun row -> member "method" row=`String session_method) calls in
    check int "one actual Start or Resume per settled turn" 1 (List.length session_requests);
    let session_params = List.hd session_requests |> member "params" in
    (* The fixture answers thread-1 to any requested id, so only the captured
       request shows which vendor thread this turn continued. *)
    check (option string) "Resume names the previously settled vendor thread; Start names none"
      !settled_thread (member "threadId" session_params |> to_string_option);
    settled_thread := Some settlement.session_id;
    (* thread/resume is a context-bearing RPC too. The vendor thread already
       holds every issued block and the turn text carries only the changed one,
       so no issued block, raw or codec-framed, may reach its developer
       instructions. Read from the captured bytes. *)
    if ordinal > 1 then (
      let codec_framed text =
        let quoted = Yojson.Safe.to_string (`String text) in
        String.sub quoted 1 (String.length quoted - 2) in
      match member "developerInstructions" session_params |> to_string_option with
      | None -> ()
      | Some developer ->
        List.iter (fun (block, text) ->
          List.iter (fun form ->
            check bool
              (Printf.sprintf "Resume developer instructions omit issued %s"
                 (Prompt_block_id.to_string block))
              false (String_util.contains_substring developer form))
            [text; codec_framed text])
          issued.blocks);
    check int "settled Resume never resends history" 0
      (List.length (List.filter (fun row -> member "method" row=`String "thread/inject_items") calls));
    if ordinal = 1 then (
      let developer = member "developerInstructions" session_params |> to_string in
      check bool "actual Start developer instructions carry the independently planned A+B codec" true
        (String_util.contains_substring developer (encoded_carrier (same ^ "\n\n" ^ same)))))
    [1,initial; 2,initial; 3,changed]
;;

let test_keeper_resume_sends_changed_working_state_once () =
  let base_path = temp_workspace "masc-codex-held-working-state-" in
  let captures =
    List.init 5 (fun _ -> Filename.temp_file "masc-codex-held-state-wire-" ".jsonl")
  in
  let working_state = ref "WORKING_STATE_VERSION_ONE" in
  let replace_turn_id turn line =
    String_util.replace_substring
      ~needle:"turn-2" ~by:("turn-" ^ string_of_int turn) line
  in
  let run turn capture_path =
    let responses =
      if turn = 1
      then [ turn_result; item_completed; turn_completed ]
      else
        List.map (replace_turn_id turn)
          [ resumed_turn_result; resumed_item_completed; resumed_turn_completed ]
    in
    with_fixture ~capture_path
      ([ init_result; account_chatgpt; thread_result ] @ responses)
      (fun cli_path ->
         let model_input_projection messages =
           let state =
             { (Agent_core.Types.system_msg !working_state) with
               origin = Llm_provider.Types.Agent_instruction; metadata = Runtime_model_input_tail_window.working_state_metadata
             }
           in
           Ok (messages @ [ state ])
         in
         match
           run_keeper_turn ~base_path ~model_input_projection ~cli_path
             ~model:"gpt-fixture" ()
         with
         | Ok result -> check int "settled ordinal" turn result.turns
         | Error error -> fail (Agent_core.Error.to_string error))
  in
  let prompt capture_path =
    In_channel.with_open_bin capture_path (fun input ->
      In_channel.input_lines input
      |> List.map Yojson.Safe.from_string
      |> List.find (fun row ->
        Yojson.Safe.Util.member "method" row = `String "turn/start")
      |> Yojson.Safe.Util.member "params"
      |> Yojson.Safe.Util.member "input"
      |> Yojson.Safe.Util.to_list
      |> List.find (fun item ->
        Yojson.Safe.Util.member "type" item = `String "text")
      |> Yojson.Safe.Util.member "text"
      |> Yojson.Safe.Util.to_string)
  in
  Fun.protect
    ~finally:(fun () ->
      cleanup_tree base_path;
      List.iter Sys.remove captures)
    (fun () ->
       List.iteri (fun index capture ->
         if index = 3 then working_state := "WORKING_STATE_VERSION_TWO";
         run (index + 1) capture)
         captures;
       let first, second, third, fourth, fifth =
         match List.map prompt captures with
         | [ first; second; third; fourth; fifth ] ->
           first, second, third, fourth, fifth
         | _ -> fail "five Codex wire captures expected"
       in
       check bool "Start keeps working state out of goal" false
         (String_util.contains_substring first "WORKING_STATE_VERSION_ONE");
       let start_instructions =
         In_channel.with_open_bin (List.hd captures) (fun input ->
           In_channel.input_lines input
           |> List.map Yojson.Safe.from_string
           |> List.find (fun row ->
             Yojson.Safe.Util.member "method" row = `String "thread/start")
           |> Yojson.Safe.Util.member "params"
           |> Yojson.Safe.Util.member "developerInstructions"
           |> Yojson.Safe.Util.to_string)
       in
       check bool "Start sends initial working state" true
         (String_util.contains_substring start_instructions "WORKING_STATE_VERSION_ONE");
       check bool "first Resume does not repeat held working state" false
         (String_util.contains_substring second "WORKING_STATE_VERSION_ONE");
       check bool "second Resume does not repeat held working state" false
         (String_util.contains_substring third "WORKING_STATE_VERSION_ONE");
       check bool "changed working state reaches Resume once" true
         (String_util.contains_substring fourth "WORKING_STATE_VERSION_TWO");
       check bool "next Resume does not repeat changed working state" false
         (String_util.contains_substring fifth "WORKING_STATE_VERSION_TWO"))
;;

(* A changed tool surface must not RESUME the settled thread. It used to be
   pinned as "the turn fails", which also left the session with no way forward:
   Settled never becomes Recovery_required, so no operator action cleared it
   and every later turn returned the same config error (#27992). The turn now
   proceeds as a fresh session -- new thread, ordinal back to 1 -- which keeps
   the property and drops the dead end. *)
let test_keeper_starts_fresh_on_changed_tool_surface ~description_only () =
  let base_path = temp_workspace "masc-codex-tool-change-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         (* Two turns' worth: the second is a fresh session, so it starts a
            thread of its own rather than resuming thread-1. *)
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            let initial_tools =
              if description_only then [fixture_tool ~name:"probe" ~description:"old description" ()]
              else []
            in
            (match
               run_keeper_turn
                 ~base_path
                 ~tools:initial_tools
                 ~cli_path
                 ~model:"gpt-fixture"
                 ()
             with
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok result ->
               check bool "a first turn has no saved session" true
                 ((Option.get result.runtime_observation).client_session
                  = Some (Runtime_observation.Codex_start No_saved_thread)));
            (* Equal tool counts, names and byte lengths cannot decide
               whether the stored session still has the right definitions. *)
            let tool = fixture_tool ~name:"probe" ~description:"new description" () in
            (match
               run_keeper_turn
                 ~base_path
                 ~tools:[ tool ]
                 ~cli_path
                 ~model:"gpt-fixture"
                 ()
             with
             | Error error ->
               fail
                 ("changed tool surface must start a fresh session, not fail: "
                  ^ Agent_core.Error.to_string error)
             | Ok result ->
               check bool "the original plan would have resumed before the binding check" true
                 ((Option.get result.runtime_observation).client_session
                  = Some (Runtime_observation.Codex_start Binding_changed)));
            (* The store is where resume-versus-fresh is visible: a resumed
               session would carry ordinal 2 and the previous settlement. *)
            match
              Keeper_official_client_session_store.load
                ~base_path
                ~keeper_name:"codex-fixture"
            |> Result.map_error Keeper_official_client_session_store.read_error_to_string
            with
            | Error detail -> fail detail
            | Ok None -> fail "binding disappeared after a changed tool surface"
            | Ok (Some binding) ->
              check int "changed surface restarts the ordinal" 1 binding.turn_count))
;;

(* The per-turn context envelope. *)
let carries_extra_system_context envelope =
  Yojson.Safe.Util.(envelope |> member "message" |> member "origin") = `String "system_context"
;;

(* The capture also records the separate canonical System carrier. Its base
   instructions and issued observations are not extra-system-context blocks. *)
let captured_extra_context_blocks (blocks : Keeper_prompt_capture.block list) =
  List.filter_map (fun (block : Keeper_prompt_capture.block) ->
    match block.destination with
    | System_prompt -> None
    | Extra_context -> Some (block.id, block.text)
    | Unverified -> fail "a fresh production capture lost its block location") blocks
;;

let test_capture_separates_system_and_extra_context_blocks () =
  let block destination id text : Keeper_prompt_capture.block = {id; text; destination} in
  let blocks =
    [ block System_prompt Keeper_instructions "system base"
    ; block System_prompt Active_goals "goal observation"
    ; block Extra_context Goals_awaiting_proof "proof"
    ; block Extra_context Completion_authority "authority"
    ; block Extra_context Memory_os_recall "memory"
    ; block Extra_context Dynamic_context "current context"
    ; block Extra_context Temporal_summary "time"
    ]
  in
  check (list (pair string string)) "only extra-context blocks in their issued order"
    [ "goals_awaiting_proof", "proof"; "completion_authority", "authority"
    ; "memory_os_recall", "memory"; "dynamic_context", "current context"; "temporal_summary", "time" ]
    (captured_extra_context_blocks blocks
     |> List.map (fun (id, text) -> Prompt_block_id.to_string id, text))
;;

let test_production_dynamic_context_reaches_codex_instruction_wire ~project () =
  let base_path = temp_workspace "masc-codex-production-context-" in
  let capture = Filename.temp_file "masc-codex-production-context-" ".jsonl" in
  (* #28169: enter through [build_turn_prompt] — the production assembly that
     [Keeper_agent_run.run_turn] owns — not through a test-injected
     before_turn_params hook. A failure here means the loss sits between the
     prompt assembly and the official-client instruction wire, which is the
     layer the hook-injected sibling test above cannot see. *)
  let turn_instructions = "PRODUCTION_TURN_INSTRUCTIONS\nsecond line" in
  let projection_calls = ref 0 in
  let projected = "PROJECTED_DYNAMIC_CONTEXT" in
  let receipted = ref None in
  let after_turn (settlement : Keeper_agent_run.turn_settlement) =
    receipted := Keeper_turn_spend.final_prompt_capture settlement.spend
  in
  let dynamic_context_for_tools =
    if project then Some (fun _tools -> incr projection_calls;
      Masc.Keeper_context_layers.unattributed Unprojected_input projected)
    else None
  in
  let expected_dynamic_context =
    if project then projected
    else "--- Turn-specific instructions ---\n" ^ turn_instructions
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path; Sys.remove capture)
    (fun () ->
       with_fixture
         ~capture_path:capture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn_with_projection ~after_turn
                ~dynamic_context_for_tools ~http_requests:None
                ~turn_instructions:(Some turn_instructions)
                ~base_path
                ~trace_id:"codex-production-context-1"
                ~user_message:
                  "Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools."
                ~cli_path
                ~model:"gpt-fixture"
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result -> assert_production_keeper_result result);
       check int "late projection runs once at the request boundary"
         (if project then 1 else 0) !projection_calls;
       let context_envelope =
         In_channel.with_open_bin capture (fun input ->
           let open Yojson.Safe.Util in
           In_channel.input_lines input
           |> List.map Yojson.Safe.from_string
           |> List.find (fun row -> member "method" row = `String "thread/start")
           |> member "params" |> member "developerInstructions" |> to_string
           |> String.split_on_char '\n'
           |> List.find_map (fun text ->
             match Yojson.Safe.from_string text with
             | envelope when member "schema" envelope = `String Keeper_official_client_context_codec.schema
                             && carries_extra_system_context envelope ->
               Some envelope
             | _ -> None
             | exception Yojson.Json_error _ -> None)
           |> function Some envelope -> envelope | None -> fail "current developer context missing from configuration")
       in
       let open Yojson.Safe.Util in
       check string
         "production dynamic context envelope schema"
         Keeper_official_client_context_codec.schema
         (context_envelope |> member "schema" |> to_string);
       let context_message = context_envelope |> member "message" in
       check string
         "production dynamic context keeps System role"
         "system"
         (context_message |> member "role" |> to_string);
       let wire_text =
         context_message
         |> member "content_blocks"
         |> index 0
         |> member "text"
         |> to_string
       in
       let config = Workspace.default_config base_path in
       let capture = match Keeper_prompt_capture.read ~config ~keeper:"codex-production-fixture" with
         | Ok capture -> capture
         | Error error -> fail (Keeper_prompt_capture.read_error_to_string error) in
       check (option string) "the running attempt carries the stored first-round identity"
         (Some capture.capture_id) (Option.map Agent_core_sha256.to_hex !receipted);
       check (option string) "production capture and actual carrier agree" (Some wire_text) capture.assembled;
       (* Both the fixture callback and the no-callback hook path issue an
          unattributed renderer value. Derive it from the original fixture
          input, not from the captured receipt being checked. *)
       let expected_dynamic_partition = Masc.Keeper_context_layers.unattributed
           Unprojected_input expected_dynamic_context in
       let issued = Keeper_run_prompt.assemble_extra_system_context
         ~dynamic_context_partition:(Some expected_dynamic_partition)
         ~existing_extra_system_context:None
         ~blocks:(captured_extra_context_blocks capture.blocks) in
       check (option string) "issuer reproduces the production hook assembly" (Some wire_text)
         issued.extra_system_context;
       let expected_partition = match issued.receipt with
         | Some receipt -> Keeper_context_assembly.receipt_to_json receipt
         | None -> fail "production context receipt absent" in
       let manifest_path = Keeper_runtime_manifest.path_for_trace config
         ~keeper_name:"codex-production-fixture" ~trace_id:"codex-production-context-1" in
       let partitions = In_channel.with_open_bin manifest_path In_channel.input_lines
         |> List.map Yojson.Safe.from_string
         |> List.filter_map (fun row ->
           match row |> member "decision" |> member "extra_system_context_partition" with
           | `Null -> None | partition -> Some partition) in
       check int "real production hook durably emits one assembly receipt" 1 (List.length partitions);
       check bool "private manifest contains the exact issuer partition" true
         (List.hd partitions = expected_partition);
       Printf.printf "MEMORY_CONTEXT_ASSEMBLY_JSON %s\n%!"
         (Yojson.Safe.to_string (`Assoc ["evidence",`String "production_hook_manifest_and_fake_cli_carrier";
           "partition",List.hd partitions;
           "captured_carrier_raw_bytes",`Int (String.length wire_text);
           "captured_carrier_raw_sha256",`String (Agent_core_sha256.hex wire_text)]));
       (* Stable memory availability precedes dynamic instructions. Assert the
          complete instruction section survives exactly once, without assuming
          it is the first section of the assembled carrier. *)
       let sections = Astring.String.cuts ~sep:"\n\n" wire_text in
       check int "production turn instructions stay exact and occur once"
         1 (List.length (List.filter (String.equal expected_dynamic_context) sections));
       (check string "production dynamic context lost its typed provenance" "system_context" (context_message |> member "origin" |> to_string)))
;;

let test_keeper_projects_typed_tools_and_hooks () =
  let tool_calls = ref 0 in
  let before_turn_calls = ref 0 in
  let before_params_calls = ref 0 in
  let pre_tool_calls = ref 0 in
  let post_tool_calls = ref 0 in
  let after_turn_calls = ref 0 in
  let on_stop_calls = ref 0 in
  let projection_saw_context = ref false in
  let injector_calls = ref 0 in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Return a deterministic Keeper fixture marker"
      ~parameters:
        [ { Agent_core.Types.name = "marker"
          ; description = "Fixture marker"
          ; param_type = String
          ; required = true
          }
        ]
      (fun input ->
        incr tool_calls;
        check string
          "typed tool input"
          "from-codex"
          Yojson.Safe.Util.(input |> member "marker" |> to_string);
        Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  let hooks : Agent_core.Hooks.hooks =
    { Agent_core.Hooks.empty with
      before_turn =
        Some
          (fun _ ->
            incr before_turn_calls;
            Continue)
    ; before_turn_params =
        Some
          (function
            | BeforeTurnParams { current_params; _ } ->
              incr before_params_calls;
              AdjustParams
                { current_params with extra_system_context = Some "fixture-context" }
            | _ -> Continue)
    ; pre_tool_use =
        Some
          (fun _ ->
            incr pre_tool_calls;
            Continue)
    ; post_tool_use =
        Some
          (fun _ ->
            incr post_tool_calls;
            Continue)
    ; after_turn =
        Some
          (fun _ ->
            incr after_turn_calls;
            Continue)
    ; on_stop =
        Some
          (fun _ ->
            incr on_stop_calls;
            Continue)
    }
  in
  let model_input_projection messages =
    projection_saw_context :=
      List.exists
        (fun (message : Agent_core.Types.message) ->
          message.role = System
          && String.equal
               "fixture-context"
               (Agent_core.Types.text_of_content message.content)
          && message.origin = Agent_core.Types.System_context)
        messages;
    Ok messages
  in
  let context_injector ~tool_name:_ ~input:_ ~output:_ =
    incr injector_calls;
    Some
      { Agent_core.Hooks.context_updates = [ "fixture_tool_seen", `Bool true ]
      ; extra_messages = []
      }
  in
  with_fixture
    [ init_result
    ; account_chatgpt
    ; thread_result
    ; turn_result
    ; tool_call_request
    ; item_completed
    ; turn_completed
    ]
    (fun cli_path ->
       match
         run_keeper_turn
           ~tools:[ tool ]
           ~hooks
           ~context_injector
           ~model_input_projection
           ~cli_path
           ~model:"gpt-fixture"
           ()
       with
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok result ->
         check string "Keeper response" "MASC_SUBSCRIPTION_OK" (keeper_response_text result);
         List.iter
           (fun (label, expected, actual) -> check int label expected !actual)
           [ "tool handler", 1, tool_calls
           ; "before turn hook", 1, before_turn_calls
           ; "before params hook", 1, before_params_calls
           ; "pre tool hook", 1, pre_tool_calls
           ; "post tool hook", 1, post_tool_calls
           ; "after turn hook", 1, after_turn_calls
           ; "on stop hook", 1, on_stop_calls
           ; "context injector", 1, injector_calls
           ];
         check bool "projection saw hook context" true !projection_saw_context)
;;

let suites =
  [ ( "threads and history"
    , [ test_case "Keeper context survives three actual settled turns" `Quick test_keeper_context_lifecycle_three_settled_turns
      ; test_case "developer context preserves authority and history" `Quick
            test_developer_context_preserves_authority_and_history
      ; test_case "history injects before turn" `Quick test_history_is_injected_before_turn
      ; test_case
            "thread resume skips history injection"
            `Quick
            test_thread_resume_skips_history_injection
      ; test_case
            "thread resume sends dynamic tools"
            `Quick
            test_thread_resume_sends_dynamic_tools
      ; test_case
            "dynamic tools are declared deferred under one namespace"
            `Quick
            test_dynamic_tools_clear_what_the_server_needs_to_defer
      ; test_case
            "thread resume rejects identity mismatch"
            `Quick
            test_thread_resume_rejects_identity_mismatch
      ; test_case
            "Keeper preserves typed history on Codex wire"
            `Quick
            test_keeper_preserves_typed_history_on_codex_wire
      ; test_case
            "Keeper Resume sends changed Librarian working state once"
            `Quick
            test_keeper_resume_sends_changed_working_state_once
      ; test_case
            "Keeper starts fresh on a changed Codex tool surface"
            `Quick
            (test_keeper_starts_fresh_on_changed_tool_surface ~description_only:false)
      ; test_case
            "a same-length Codex tool description edit changes the session binding"
            `Quick
            (test_keeper_starts_fresh_on_changed_tool_surface ~description_only:true)
      ; test_case
            "production dynamic context reaches Codex instruction wire"
            `Quick
            (test_production_dynamic_context_reaches_codex_instruction_wire ~project:false)
      ; test_case "capture separates system and extra context blocks" `Quick
            test_capture_separates_system_and_extra_context_blocks
      ; test_case "production late context projection reaches Codex wire" `Quick
            (test_production_dynamic_context_reaches_codex_instruction_wire ~project:true)
      ; test_case
            "Keeper projects typed tools and hooks"
            `Quick
            test_keeper_projects_typed_tools_and_hooks
      ] )
  ]
