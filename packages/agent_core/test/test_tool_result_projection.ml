open Agent_core_test_deps
open Llm_provider
open Types

let message role content : message =
  { origin = Conversation; role; content; name = None; tool_call_id = None; metadata = [] }
;;

let tool_use id name = ToolUse { id; name; input = `Assoc [] }

let tool_result id =
  ToolResult
    { tool_use_id = id
    ; content = "ok"
    ; outcome = Tool_succeeded
    ; json = None
    ; content_blocks = None
    }
;;

let refusal messages =
  match Tool_result_projection.of_messages messages with
  | Ok _ -> None
  | Error error -> Some error
;;

let rules =
  [ holds "a blank tool identity may be used again by a later call" (fun () ->
      match
        Tool_result_projection.of_messages
          [ message User [ Text "first" ]
          ; message Assistant [ tool_use "" "lookup" ]
          ; message Tool [ tool_result "" ]
          ; message Assistant [ tool_use "" "write" ]
          ; message Tool [ tool_result "" ]
          ]
      with
      | Error _ -> false
      | Ok projection ->
        Tool_result_projection.messages projection
        |> List.concat_map Tool_result_projection.content
        |> List.filter_map snd
        = [ "lookup"; "write" ])
  ; holds "one identity twice in an assistant batch is refused" (fun () ->
      refusal [ message Assistant [ tool_use "call-1" "lookup"; tool_use "call-1" "lookup" ] ]
      = Some (Duplicate_tool_use_id { tool_use_id = "call-1"; tool_name = "lookup" }))
  ; holds "one identity for two tools is refused" (fun () ->
      refusal [ message Assistant [ tool_use "call-1" "lookup"; tool_use "call-1" "write" ] ]
      = Some
          (Conflicting_tool_use_id
             { tool_use_id = "call-1"; first_name = "lookup"; conflicting_name = "write" }))
  ; holds "a second result for one call is refused" (fun () ->
      refusal
        [ message Assistant [ tool_use "call-1" "lookup" ]
        ; message Tool [ tool_result "call-1"; tool_result "call-1" ]
        ]
      = Some (Duplicate_tool_result_id { tool_use_id = "call-1" }))
  ; holds "a result with no call is refused" (fun () ->
      refusal [ message Tool [ tool_result "absent" ] ]
      = Some (Missing_tool_use_id { tool_use_id = "absent" }))
  ]
;;

let suites = [ "tool result projection", rules ]
