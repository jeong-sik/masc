open Agent_core_test_deps
open Agent_core_base
open Agent_core_protocol
open Agent_core__
open Types
open Agent_types
open Agent_trace
open Result.Syntax
open Pipeline_stage_prepare

let rules =
  [ (* [Agent_turn.last_tool_results_from] reads history blocks as they are: the
       outcome stays typed and the media, if any, stay by reference. *)
    holds "last_tool_results_from keeps each result's id, content and outcome" (fun () ->
      let failed = Tool_failed { failure_kind = Reported_tool_error; error_class = None } in
      let msgs =
        [ { origin = Llm_provider.Types.Conversation;  role = Tool
          ; content =
              [ ToolResult
                  { tool_use_id = "t1"
                  ; content = "ok payload"
                  ; outcome = Tool_succeeded
                  ; json = Some (`Assoc [ "rows", `Int 2 ])
                  ; content_blocks = None
                  }
              ; ToolResult
                  { tool_use_id = "t2"
                  ; content = "boom"
                  ; outcome = failed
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
          ; content = "ok payload"
          ; outcome = Tool_succeeded
          ; content_blocks = None
          }
        ; { tool_use_id = "t2"; content = "boom"; outcome = failed; content_blocks = None }
        ])
  ]
;;

let suites = [ "pipeline_stage_prepare", rules ]
