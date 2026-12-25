open Agent_core_test_deps
open Agent_core_base
open Agent_core_protocol
open Agent_core__
open Types
open Agent_turn

let mock_result ?(is_error = false) ~id content : Agent_tools.tool_execution_result =
  let schedule : Tool_contract.schedule =
    { planned_index = 0
    ; batch_index = 0
    ; batch_size = 1
    ; execution_mode = Tool_contract.Serial
    }
  in
  { invocation =
      Tool_contract.Invocation.create
        ~tool_use_id:id
        ~turn:0
        ~schedule
        ~completion:Tool_contract.Continue_after_success
  ; tool_name = "test"
  ; input = `Null
  ; content
  ; content_blocks = None
  ; outcome =
      (if is_error
       then
         Tool_failed
           { failure_kind = Agent_tools.Non_retryable_tool_error
           ; error_class = Some Types.Unknown
           }
       else Tool_succeeded)
  }
;;

let single_tool_result = function
  | Error _ -> None
  | Ok [ ToolResult { tool_use_id; content; outcome; _ } ] ->
    Some (tool_use_id, content, Types.tool_result_outcome_is_error outcome)
  | Ok
      ( []
      | [ Text _ ]
      | [ Thinking _ ]
      | [ ReasoningDetails _ ]
      | [ RedactedThinking _ ]
      | [ ToolUse _ ]
      | [ ToolReference _ ]
      | [ Image _ ]
      | [ Document _ ]
      | [ Audio _ ]
      | _ :: _ :: _ ) -> None
;;

let rules =
  [ holds "make_tool_results: small result passes through unchanged" (fun () ->
      let results = [ mock_result ~id:"t1" "hello world" ] in
      match single_tool_result (make_tool_results ~media_store:(History.Memory_store.create ()) results) with
      | Some (_, content, _) -> content = "hello world"
      | None -> false)
  ; holds "make_tool_results: large result is preserved exactly" (fun () ->
      let big = String.make 100_000 'x' in
      let results = [ mock_result ~id:"t1" big ] in
      match single_tool_result (make_tool_results ~media_store:(History.Memory_store.create ()) results) with
      | Some (_, content, _) -> String.equal content big
      | None -> false)
  ; holds "make_tool_results: tool_use_id and is_error preserved" (fun () ->
      let results = [ mock_result ~id:"err1" ~is_error:true (String.make 60_000 'e') ] in
      match single_tool_result (make_tool_results ~media_store:(History.Memory_store.create ()) results) with
      | Some (tool_use_id, _, is_error) -> tool_use_id = "err1" && is_error = true
      | None -> false)
  ]
;;

let suites = [ "agent_turn", rules ]
