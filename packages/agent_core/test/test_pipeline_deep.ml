(** The two functions one pipeline turn calls on its way:
    [Agent_turn.resolve_turn_params] and [Agent_turn.apply_context_injection]. *)

open Agent_core

let invocation tool_use_id =
  let schedule : Tool_contract.schedule =
    { planned_index = 0
    ; batch_index = 0
    ; batch_size = 1
    ; execution_mode = Tool_contract.Serial
    }
  in
  Tool_contract.Invocation.create
    ~tool_use_id
    ~turn:0
    ~schedule
    ~completion:Tool_contract.Continue_after_success
;;

let context_messages ~original = function
  | Ok Agent_turn.No_injection -> original
  | Ok (Agent_turn.Injected messages) -> messages
  | Error error -> Alcotest.fail error.Agent_turn.detail
;;

(* ── Agent_turn.resolve_turn_params ───────────────────────── *)

let expect_turn_params = function
  | Ok params -> params
  | Error _ -> Alcotest.fail "expected resolved turn params"
;;

(** resolve_turn_params with system_prompt_override preserves the override. *)
let test_resolve_params_system_prompt_override () =
  let adjusted =
    { Hooks.default_turn_params with
      system_prompt_override = Some "You are a code reviewer."
    }
  in
  let hooks =
    { Hooks.empty with before_turn_params = Some (fun _ -> Hooks.AdjustParams adjusted) }
  in
  let messages : Types.message list =
    [ { origin = Llm_provider.Types.Conversation;  role = User
      ; content = [ Text "review this" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let invoke_hook ~hook_name:_ hook event =
    match hook with
    | Some h -> h event
    | None -> Hooks.Continue
  in
  let params =
    Agent_turn.resolve_turn_params ~hooks ~messages ~turn:0 ~invoke_hook
    |> expect_turn_params
  in
  Alcotest.(check (option string))
    "system_prompt_override applied"
    (Some "You are a code reviewer.")
    params.system_prompt_override;
  (* Original config fields remain default *)
  Alcotest.(check bool) "temperature unchanged" true (Option.is_none params.temperature)
;;

(** resolve_turn_params extracts last_tool_results from messages. *)
let test_resolve_params_with_tool_results () =
  let captured_results = ref [] in
  let hooks =
    { Hooks.empty with
      before_turn_params =
        Some
          (fun event ->
            (match event with
             | Hooks.BeforeTurnParams { last_tool_results; _ } ->
               captured_results := last_tool_results
             | _ -> ());
            Hooks.Continue)
    }
  in
  let messages : Types.message list =
    [ { origin = Llm_provider.Types.Conversation;  role = User
      ; content = [ Text "do something" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; { origin = Llm_provider.Types.Conversation;  role = Assistant
      ; content = [ ToolUse { id = "tu_1"; name = "search"; input = `Assoc [] } ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; { origin = Llm_provider.Types.Conversation;  role = Tool
      ; content =
          [ ToolResult
              { tool_use_id = "tu_1"
              ; content = "found it"
              ; outcome = Tool_succeeded
              ; json = None
              ; content_blocks = None
              }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let invoke_hook ~hook_name:_ hook event =
    match hook with
    | Some h -> h event
    | None -> Hooks.Continue
  in
  let _params =
    Agent_turn.resolve_turn_params ~hooks ~messages ~turn:0 ~invoke_hook
    |> expect_turn_params
  in
  Alcotest.(check int) "1 tool result captured" 1 (List.length !captured_results);
  match List.hd !captured_results with
  | { Hooks.content; outcome = Tool_succeeded; _ } ->
    Alcotest.(check string) "content" "found it" content
  | { outcome = Tool_failed _; _ } -> Alcotest.fail "expected a successful result"
;;

(** resolve_turn_params with error tool results. *)
let test_resolve_params_error_tool_results () =
  let captured_results = ref [] in
  let hooks =
    { Hooks.empty with
      before_turn_params =
        Some
          (fun event ->
            (match event with
             | Hooks.BeforeTurnParams { last_tool_results; _ } ->
               captured_results := last_tool_results
             | _ -> ());
            Hooks.Continue)
    }
  in
  let messages : Types.message list =
    [ { origin = Llm_provider.Types.Conversation;  role = User
      ; content = [ Text "try this" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; { origin = Llm_provider.Types.Conversation;  role = Assistant
      ; content = [ ToolUse { id = "tu_e"; name = "risky"; input = `Assoc [] } ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; { origin = Llm_provider.Types.Conversation;  role = Tool
      ; content =
          [ ToolResult
              { tool_use_id = "tu_e"
              ; content = "permission denied"
              ; outcome =
                  Tool_failed
                    { failure_kind = Recoverable_tool_error
                    ; error_class = Some Deterministic
                    }
              ; json = None
              ; content_blocks = None
              }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let invoke_hook ~hook_name:_ hook event =
    match hook with
    | Some h -> h event
    | None -> Hooks.Continue
  in
  let _params =
    Agent_turn.resolve_turn_params ~hooks ~messages ~turn:0 ~invoke_hook
    |> expect_turn_params
  in
  Alcotest.(check int) "1 error result" 1 (List.length !captured_results);
  match List.hd !captured_results with
  | { Hooks.content; outcome = Tool_failed { failure_kind; error_class }; _ } ->
    Alcotest.(check string) "error message" "permission denied" content;
    Alcotest.(check bool) "recoverable" true (failure_kind = Types.Recoverable_tool_error);
    Alcotest.(check bool) "error class" true (error_class = Some Types.Deterministic)
  | { outcome = Tool_succeeded; _ } -> Alcotest.fail "expected a failed result"
;;

(* ── Agent_turn.apply_context_injection ───────────────────── *)

(** Context injection with error tool result. *)
let test_context_injection_error_result () =
  let context = Context.create_sync () in
  let received_output = ref None in
  let messages : Types.message list =
    [ { origin = Llm_provider.Types.Conversation;  role = User
      ; content = [ Text "query" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let injector ~tool_name:_ ~input:_ ~output =
    received_output := Some output;
    None
  in
  let tool_uses = [ Llm_provider.Types.ToolUse { id = "tu_err"; name = "tool"; input = `Assoc [] } ] in
  let results =
    [ { Agent_tools.invocation = invocation "tu_err"
      ; tool_name = "tool"
      ; input = `Assoc []
      ; content = "something went wrong"
      ; content_blocks = None
      ; outcome =
          Tool_failed
            { failure_kind = Agent_tools.Recoverable_tool_error; error_class = None }
      }
    ]
  in
  let _new_messages =
    Agent_turn.apply_context_injection ~context ~messages ~injector ~tool_uses ~results
    |> context_messages ~original:messages
  in
  match !received_output with
  | Some (Error { message; recoverable; _ }) ->
    Alcotest.(check string) "error message" "something went wrong" message;
    Alcotest.(check bool) "recoverable" true recoverable
  | Some (Ok _) -> Alcotest.fail "expected Error output"
  | None -> Alcotest.fail "injector not called"
;;

(* ── Suite ──────────────────────────────────────────────────── *)

let () =
  Alcotest.run
    "pipeline_deep"
    [ ( "resolve_turn_params"
      , [ Alcotest.test_case
            "system_prompt_override applied"
            `Quick
            test_resolve_params_system_prompt_override
        ; Alcotest.test_case
            "tool results captured"
            `Quick
            test_resolve_params_with_tool_results
        ; Alcotest.test_case
            "error tool results"
            `Quick
            test_resolve_params_error_tool_results
        ] )
    ; ( "context_injection"
      , [ Alcotest.test_case "error result" `Quick test_context_injection_error_result
        ] )
    ]
;;
