open Agent_core_test_deps
open Agent_core_base
open Agent_core_protocol
open Mcp

let test_tool_result ?is_error ?structured_content content =
  let fields = [ "content", Sdk_types.tool_content_list_to_yojson content ] in
  let fields =
    match is_error with
    | Some b -> ("isError", `Bool b) :: fields
    | None -> fields
  in
  let fields =
    match structured_content with
    | Some json -> ("structuredContent", json) :: fields
    | None -> fields
  in
  match Sdk_types.tool_result_of_yojson (`Assoc fields) with
  | Ok result -> result
  | Error detail -> failwith ("tool_result_of_yojson failed: " ^ detail)
;;

let rules =
  [ holds "text_of_tool_result extracts text content" (fun () ->
      let r : Sdk_types.tool_result =
        test_tool_result
          [ Sdk_types.TextContent { type_ = "text"; text = "hello"; annotations = None }
          ; Sdk_types.TextContent { type_ = "text"; text = "world"; annotations = None }
          ]
      in
      text_of_tool_result r = "hello\nworld")
  ; holds "text_of_tool_result empty content" (fun () ->
      let r : Sdk_types.tool_result = test_tool_result [] in
      text_of_tool_result r = "")
  ; holds "text_of_tool_result preserves large text exactly" (fun () ->
      let text = String.make 100_000 'x' in
      let r : Sdk_types.tool_result =
        test_tool_result
          [ Sdk_types.TextContent { type_ = "text"; text; annotations = None } ]
      in
      String.equal (text_of_tool_result r) text)
  ; holds "text_of_tool_result skips non-text content" (fun () ->
      let r : Sdk_types.tool_result =
        test_tool_result
          [ Sdk_types.ImageContent
              { type_ = "image"; data = "abc"; mime_type = "image/png"; annotations = None }
          ; Sdk_types.TextContent { type_ = "text"; text = "only_text"; annotations = None }
          ]
      in
      text_of_tool_result r = "only_text")
  ]
;;

let suites = [ "mcp", rules ]
