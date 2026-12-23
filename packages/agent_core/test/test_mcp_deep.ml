(** Deep coverage tests for lib/protocol/mcp.ml.

    Targets the 116 uncovered lines (54.33% coverage).
    Focuses on text_of_tool_result, which needs no Eio context: exact content
    block extraction. *)

open Agent_core
module Sdk_types = Mcp_protocol.Mcp_types

let make_tool_result ?is_error ?structured_content content =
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

(* ── text_of_tool_result tests ───────────────────────────────── *)

let test_text_single_text () =
  let result : Sdk_types.tool_result =
    make_tool_result
      [ Sdk_types.TextContent { type_ = "text"; text = "hello world"; annotations = None }
      ]
  in
  Alcotest.(check string) "single text" "hello world" (Mcp.text_of_tool_result result)
;;

let test_text_multiple_text_blocks () =
  let result : Sdk_types.tool_result =
    make_tool_result
      [ Sdk_types.TextContent { type_ = "text"; text = "line1"; annotations = None }
      ; Sdk_types.TextContent { type_ = "text"; text = "line2"; annotations = None }
      ; Sdk_types.TextContent { type_ = "text"; text = "line3"; annotations = None }
      ]
  in
  Alcotest.(check string)
    "multi text"
    "line1\nline2\nline3"
    (Mcp.text_of_tool_result result)
;;

let test_text_empty_content () =
  let result : Sdk_types.tool_result = make_tool_result [] in
  Alcotest.(check string) "empty" "" (Mcp.text_of_tool_result result)
;;

let test_text_image_only () =
  let result : Sdk_types.tool_result =
    make_tool_result
      [ Sdk_types.ImageContent
          { type_ = "image"
          ; data = "base64"
          ; mime_type = "image/png"
          ; annotations = None
          }
      ]
  in
  Alcotest.(check string) "image only" "" (Mcp.text_of_tool_result result)
;;

let test_text_large_exact () =
  let text = String.make 100_000 'x' in
  let result : Sdk_types.tool_result =
    make_tool_result
      [ Sdk_types.TextContent { type_ = "text"; text; annotations = None } ]
  in
  Alcotest.(check string) "large text exact" text (Mcp.text_of_tool_result result)
;;

(* ── Runner ───────────────────────────────────────────────────── *)

let () =
  Alcotest.run
    "MCP Deep"
    [ ( "text_of_tool_result"
      , [ Alcotest.test_case "single text" `Quick test_text_single_text
        ; Alcotest.test_case "multiple texts" `Quick test_text_multiple_text_blocks
        ; Alcotest.test_case "empty content" `Quick test_text_empty_content
        ; Alcotest.test_case "image only" `Quick test_text_image_only
        ; Alcotest.test_case "large exact" `Quick test_text_large_exact
        ] )
    ]
;;
