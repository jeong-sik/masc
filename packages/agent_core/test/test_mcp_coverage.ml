(** Extended MCP coverage tests — targets uncovered paths in mcp.ml.

    Focuses on exact text_of_tool_result extraction with EmbeddedResource
    content. *)

open Agent_core

(* ── Helpers ──────────────────────────────────────────────── *)

let make_tool_result ?is_error ?structured_content content =
  let fields =
    [ "content", Mcp_protocol.Mcp_types.tool_content_list_to_yojson content ]
  in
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
  match Mcp_protocol.Mcp_types.tool_result_of_yojson (`Assoc fields) with
  | Ok result -> result
  | Error detail -> failwith ("tool_result_of_yojson failed: " ^ detail)
;;

(* ── text_of_tool_result extended ─────────────────────────── *)

let test_text_of_tool_result_resource_content () =
  let result : Mcp_protocol.Mcp_types.tool_result =
    make_tool_result
      [ Mcp_protocol.Mcp_types.ResourceContent
          { type_ = "resource"
          ; resource =
              { uri = "file:///test.txt"
              ; mime_type = Some "text/plain"
              ; text = Some "resource text"
              ; blob = None
              }
          ; annotations = None
          }
      ]
  in
  let text = Mcp.text_of_tool_result result in
  (* ResourceContent is filtered out by text_of_tool_result (only TextContent passes) *)
  Alcotest.(check string) "resource not included" "" text
;;

let test_text_of_tool_result_single_text () =
  let result : Mcp_protocol.Mcp_types.tool_result =
    make_tool_result
      [ Mcp_protocol.Mcp_types.TextContent
          { type_ = "text"; text = "single line"; annotations = None }
      ]
  in
  let text = Mcp.text_of_tool_result result in
  Alcotest.(check string) "single text" "single line" text
;;

(* ── Suite ────────────────────────────────────────────────── *)

let () =
  Alcotest.run
    "MCP_coverage"
    [ ( "text_of_tool_result"
      , [ Alcotest.test_case
            "resource content"
            `Quick
            test_text_of_tool_result_resource_content
        ; Alcotest.test_case "single text" `Quick test_text_of_tool_result_single_text
        ] )
    ]
;;
