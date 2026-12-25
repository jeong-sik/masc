open Agent_core_test_deps
open Agent_core_base
open Agent_core_protocol
open Agent_core__
open Types
open Agent_types
open Agent_trace

let rules =
  [ holds "raw trace final_text excludes thinking blocks" (fun () ->
      let response =
        { Types.id = "resp"
        ; model = "model"
        ; unreadable_tool_uses = []
        ; stop_reason = EndTurn
        ; content =
            [ Thinking { signature = None; content = "private reasoning" }
            ; Text "visible answer"
            ]
        ; usage = None
        ; telemetry = None
        }
      in
      final_text_of_response response = Some "visible answer")
  ; holds "raw trace final_text is absent for thinking-only responses" (fun () ->
      let response =
        { Types.id = "resp"
        ; model = "model"
        ; unreadable_tool_uses = []
        ; stop_reason = EndTurn
        ; content = [ Thinking { signature = None; content = "private reasoning" } ]
        ; usage = None
        ; telemetry = None
        }
      in
      final_text_of_response response = None)
  ]
;;

let suites = [ "agent_trace", rules ]
