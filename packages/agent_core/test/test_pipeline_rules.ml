open Agent_core_test_deps
open Agent_core_base
open Agent_core_protocol
open Agent_core__
open Types
open Agent_types
open Agent_trace
open Result.Syntax
open Pipeline

let rules =
  [ holds "last_tool_results_from empty messages" (fun () ->
      Agent_turn.last_tool_results_from [] = [])
  ; holds "last_tool_results_from no tool results" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = User
          ; content = [ Text "hello" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      Agent_turn.last_tool_results_from msgs = [])
  ; holds "last_tool_results_from finds tool results in last tool message" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = Assistant
          ; content = [ Text "thinking..." ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ; { origin = Llm_provider.Types.Conversation;  role = Tool
          ; content =
              [ ToolResult
                  { tool_use_id = "t1"
                  ; content = "result1"
                  ; outcome = Tool_succeeded
                  ; json = None
                  ; content_blocks = None
                  }
              ; ToolResult
                  { tool_use_id = "t2"
                  ; content = "error msg"
                  ; outcome =
                      Tool_failed { failure_kind = Reported_tool_error; error_class = None }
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
      List.map
        (fun (result : Hooks.history_tool_result) -> result.tool_use_id, result.content)
        (Agent_turn.last_tool_results_from msgs)
      = [ "t1", "result1"; "t2", "error msg" ])
  ; holds "last_tool_results_from ignores tool results outside tool role" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = User
          ; content =
              [ ToolResult
                  { tool_use_id = "t1"
                  ; content = "first"
                  ; outcome = Tool_succeeded
                  ; json = None
                  ; content_blocks = None
                  }
              ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ; { origin = Llm_provider.Types.Conversation;  role = Assistant
          ; content = [ Text "response" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ; { origin = Llm_provider.Types.Conversation;  role = User
          ; content = [ Text "follow up" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      Agent_turn.last_tool_results_from msgs = [])
  (* --- Additional coverage tests --- *)
  ; holds "last_tool_results_from assistant-only messages" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = Assistant
          ; content = [ Text "hello" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ; { origin = Llm_provider.Types.Conversation;  role = Assistant
          ; content = [ Text "world" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      Agent_turn.last_tool_results_from msgs = [])
  ; holds "last_tool_results_from picks last tool-result message" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = Tool
          ; content =
              [ ToolResult
                  { tool_use_id = "t1"
                  ; content = "first"
                  ; outcome = Tool_succeeded
                  ; json = None
                  ; content_blocks = None
                  }
              ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ; { origin = Llm_provider.Types.Conversation;  role = Assistant
          ; content = [ Text "mid" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ; { origin = Llm_provider.Types.Conversation;  role = Tool
          ; content =
              [ ToolResult
                  { tool_use_id = "t2"
                  ; content = "second"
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
      List.map
        (fun (result : Hooks.history_tool_result) -> result.content)
        (Agent_turn.last_tool_results_from msgs)
      = [ "second" ])
  ; holds "last_tool_results_from ignores mixed content outside tool role" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = User
          ; content =
              [ Text "some text"
              ; ToolResult
                  { tool_use_id = "t1"
                  ; content = "ok"
                  ; outcome = Tool_succeeded
                  ; json = None
                  ; content_blocks = None
                  }
              ; Text "more text"
              ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      Agent_turn.last_tool_results_from msgs = [])
  ; holds "last_tool_results_from error tool result" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = Tool
          ; content =
              [ ToolResult
                  { tool_use_id = "t1"
                  ; content = "fail msg"
                  ; outcome =
                      Tool_failed { failure_kind = Reported_tool_error; error_class = None }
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
      Agent_turn.last_tool_results_from msgs
      = [ { Hooks.tool_use_id = "t1"
          ; content = "fail msg"
          ; outcome = Tool_failed { failure_kind = Reported_tool_error; error_class = None }
          ; content_blocks = None
          }
        ])
  (* --- Additional pipeline tests --- *)
  ; holds "last_tool_results_from only non-result roles" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = System
          ; content = [ Text "system" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ; { origin = Llm_provider.Types.Conversation;  role = Assistant
          ; content = [ Text "reply" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      Agent_turn.last_tool_results_from msgs = [])
  ; holds "last_tool_results_from multiple tool results in one message" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = Tool
          ; content =
              [ ToolResult
                  { tool_use_id = "t1"
                  ; content = "r1"
                  ; outcome = Tool_succeeded
                  ; json = None
                  ; content_blocks = None
                  }
              ; ToolResult
                  { tool_use_id = "t2"
                  ; content = "r2"
                  ; outcome = Tool_succeeded
                  ; json = None
                  ; content_blocks = None
                  }
              ; ToolResult
                  { tool_use_id = "t3"
                  ; content = "r3"
                  ; outcome =
                      Tool_failed { failure_kind = Reported_tool_error; error_class = None }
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
      List.length (Agent_turn.last_tool_results_from msgs) = 3)
  ; holds "last_tool_results_from user msg with only non-tool content" (fun () ->
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = User
          ; content =
              [ Text "just text"; Types.ToolUse { id = "tu1"; name = "fn"; input = `Null } ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      in
      Agent_turn.last_tool_results_from msgs = [])
  ]
;;

let suites = [ "pipeline", rules ]
