(** Unit tests for the MCP module.
    Tests pure functions only — no subprocess spawning.

    These tests cover:
    - JSON Schema -> agent-core tool_param conversion
    - text extraction from MCP tool results *)

open Agent_core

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

(* ── JSON Schema -> agent-core tool_param ───────────────────────────────── *)

let check_param_type = Alcotest.testable Types.pp_param_type (fun a b -> a = b)

let json_schema_to_params schema =
  match Types.json_schema_to_params_result schema with
  | Ok params -> params
  | Error detail -> Alcotest.failf "schema rejected: %s" detail
;;

let test_type_mapping () =
  let cases =
    [ "string", Types.String
    ; "integer", Types.Integer
    ; "number", Types.Number
    ; "boolean", Types.Boolean
    ; "array", Types.Array
    ; "object", Types.Object
    ]
  in
  List.iter
    (fun (input, expected) ->
       Alcotest.(check (result check_param_type string))
         input
         (Ok expected)
         (Types.json_schema_type_to_param_type_result input))
    cases
;;

let test_type_mapping_unknown_fails () =
  match Types.json_schema_type_to_param_type_result "unknown_type" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected unknown JSON Schema type to fail"
;;

let test_json_schema_to_params () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "city": {"type": "string", "description": "City name"},
      "units": {"type": "string", "description": "Temperature units"},
      "count": {"type": "integer", "description": "Result count"}
    },
    "required": ["city"]
  }|}
  in
  let params = json_schema_to_params schema in
  Alcotest.(check int) "param count" 3 (List.length params);
  let city = List.hd params in
  Alcotest.(check string) "city name" "city" city.name;
  Alcotest.(check string) "city desc" "City name" city.description;
  Alcotest.check check_param_type "city type" Types.String city.param_type;
  Alcotest.(check bool) "city required" true city.required;
  let units = List.nth params 1 in
  Alcotest.(check bool) "units optional" false units.required;
  let count = List.nth params 2 in
  Alcotest.check check_param_type "count type" Types.Integer count.param_type
;;

let test_json_schema_empty () =
  let schema = Yojson.Safe.from_string {|{"type": "object"}|} in
  let params = json_schema_to_params schema in
  Alcotest.(check int) "empty params" 0 (List.length params)
;;

let test_json_schema_no_required () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "x": {"type": "number", "description": "X value"}
    }
  }|}
  in
  let params = json_schema_to_params schema in
  Alcotest.(check int) "one param" 1 (List.length params);
  Alcotest.(check bool) "not required" false (List.hd params).required
;;

let test_json_schema_no_description () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "flag": {"type": "boolean"}
    }
  }|}
  in
  let params = json_schema_to_params schema in
  Alcotest.(check string) "default desc" "" (List.hd params).description;
  Alcotest.check check_param_type "bool type" Types.Boolean (List.hd params).param_type
;;

let test_json_schema_missing_property_type_is_not_projected () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "payload": {"description": "Any payload"}
    }
  }|}
  in
  match Types.json_schema_to_params_result schema with
  | Error detail -> Alcotest.failf "valid untyped property rejected: %s" detail
  | Ok params ->
    Alcotest.(check int) "unprojectable property omitted" 0 (List.length params)
;;

let test_json_schema_nullable_union_uses_concrete_type () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "label": {"type": ["null", "string"], "description": "Nullable label"}
    }
  }|}
  in
  let params = json_schema_to_params schema in
  let label = List.hd params in
  Alcotest.(check string) "label name" "label" label.name;
  Alcotest.check check_param_type "nullable string" Types.String label.param_type
;;

let test_json_schema_union_unknown_type_fails () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "value": {"type": ["string", "mystery"]}
    }
  }|}
  in
  match Types.json_schema_to_params_result schema with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected unknown union type to fail"
;;

let test_json_schema_union_null_only_is_not_projected () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "nothing": {"type": ["null"]}
    }
  }|}
  in
  match Types.json_schema_to_params_result schema with
  | Error detail -> Alcotest.failf "valid null-only property rejected: %s" detail
  | Ok params -> Alcotest.(check int) "null-only property omitted" 0 (List.length params)
;;

let test_json_schema_union_multiple_concrete_types_is_not_projected () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "value": {"type": ["string", "number", "null"]}
    }
  }|}
  in
  match Types.json_schema_to_params_result schema with
  | Error detail -> Alcotest.failf "valid multi-type property rejected: %s" detail
  | Ok params -> Alcotest.(check int) "multi-type property omitted" 0 (List.length params)
;;

let test_json_schema_integer_number_union_uses_number () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {"value": {"type": ["integer", "number"]}},
    "required": ["value"]
  }|}
  in
  match Types.json_schema_to_params_result schema with
  | Error detail -> Alcotest.failf "representable numeric union rejected: %s" detail
  | Ok [ param ] ->
    Alcotest.check check_param_type "integer plus number" Types.Number param.param_type
  | Ok params ->
    Alcotest.failf "expected one projected parameter, got %d" (List.length params)
;;

(* The [enum] route reaches the same decision as the [type] array above. It once
   carried its own copy of the rule without the numeric pair, so a mixed numeric
   enum dropped the property and took its description and required flag with
   it — the parameter view lost a parameter the schema declares. *)
let test_json_schema_mixed_numeric_enum_uses_number () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {
      "ratio": {"enum": [1, 2.5], "description": "Sampling ratio"}
    },
    "required": ["ratio"]
  }|}
  in
  match Types.json_schema_to_params_result schema with
  | Error detail -> Alcotest.failf "representable numeric enum rejected: %s" detail
  | Ok [ param ] ->
    Alcotest.check check_param_type "integer plus number" Types.Number param.param_type;
    Alcotest.(check string) "name kept" "ratio" param.name;
    Alcotest.(check string) "description kept" "Sampling ratio" param.description;
    Alcotest.(check bool) "required kept" true param.required
  | Ok params ->
    Alcotest.failf "expected one projected parameter, got %d" (List.length params)
;;

(* Boundary for the rule above: narrowing applies to the numeric pair only, so
   an enum spanning unrelated JSON types stays unrepresentable. *)
let test_json_schema_heterogeneous_enum_omits_property () =
  let schema =
    Yojson.Safe.from_string
      {|{
    "type": "object",
    "properties": {"mixed": {"enum": [1, "a"]}}
  }|}
  in
  match Types.json_schema_to_params_result schema with
  | Error detail -> Alcotest.failf "heterogeneous enum rejected: %s" detail
  | Ok params -> Alcotest.(check int) "heterogeneous enum omitted" 0 (List.length params)
;;

(* ── text_of_tool_result tests ──────────────────────────────── *)

let test_text_of_tool_result () =
  let result : Mcp_protocol.Mcp_types.tool_result =
    make_tool_result
      [ Mcp_protocol.Mcp_types.TextContent
          { type_ = "text"; text = "line1"; annotations = None }
      ; Mcp_protocol.Mcp_types.TextContent
          { type_ = "text"; text = "line2"; annotations = None }
      ]
  in
  let text = Mcp.text_of_tool_result result in
  Alcotest.(check string) "concatenated" "line1\nline2" text
;;

let test_text_of_tool_result_empty () =
  let result : Mcp_protocol.Mcp_types.tool_result = make_tool_result [] in
  let text = Mcp.text_of_tool_result result in
  Alcotest.(check string) "empty content" "" text
;;

let test_text_of_tool_result_non_text_only () =
  let result : Mcp_protocol.Mcp_types.tool_result =
    make_tool_result
      [ Mcp_protocol.Mcp_types.ImageContent
          { type_ = "image"
          ; data = "base64..."
          ; mime_type = "image/png"
          ; annotations = None
          }
      ]
  in
  let text = Mcp.text_of_tool_result result in
  Alcotest.(check string) "non-text returns empty" "" text
;;

let test_text_of_tool_result_mixed () =
  let result : Mcp_protocol.Mcp_types.tool_result =
    make_tool_result
      [ Mcp_protocol.Mcp_types.TextContent
          { type_ = "text"; text = "hello"; annotations = None }
      ; Mcp_protocol.Mcp_types.ImageContent
          { type_ = "image"
          ; data = "base64..."
          ; mime_type = "image/png"
          ; annotations = None
          }
      ; Mcp_protocol.Mcp_types.TextContent
          { type_ = "text"; text = "world"; annotations = None }
      ]
  in
  let text = Mcp.text_of_tool_result result in
  Alcotest.(check string) "text only" "hello\nworld" text
;;

let test_text_of_tool_result_large_exact () =
  let text = String.make 100_000 'x' in
  let result : Mcp_protocol.Mcp_types.tool_result =
    make_tool_result
      [ Mcp_protocol.Mcp_types.TextContent { type_ = "text"; text; annotations = None } ]
  in
  Alcotest.(check string) "large exact" text (Mcp.text_of_tool_result result)
;;

(* ── Test runner ────────────────────────────────────────────────── *)

let () =
  let open Alcotest in
  run
    "MCP"
    [ ( "schema_conversion"
      , [ test_case "type mapping" `Quick test_type_mapping
        ; test_case "unknown type fails" `Quick test_type_mapping_unknown_fails
        ; test_case "full schema" `Quick test_json_schema_to_params
        ; test_case "empty schema" `Quick test_json_schema_empty
        ; test_case "no required" `Quick test_json_schema_no_required
        ; test_case "no description" `Quick test_json_schema_no_description
        ; test_case
            "missing property type is not projected"
            `Quick
            test_json_schema_missing_property_type_is_not_projected
        ; test_case
            "nullable union uses concrete type"
            `Quick
            test_json_schema_nullable_union_uses_concrete_type
        ; test_case
            "union unknown type fails"
            `Quick
            test_json_schema_union_unknown_type_fails
        ; test_case
            "union null-only is not projected"
            `Quick
            test_json_schema_union_null_only_is_not_projected
        ; test_case
            "union multiple concrete types is not projected"
            `Quick
            test_json_schema_union_multiple_concrete_types_is_not_projected
        ; test_case
            "integer-number union uses number"
            `Quick
            test_json_schema_integer_number_union_uses_number
        ; test_case
            "mixed numeric enum uses number"
            `Quick
            test_json_schema_mixed_numeric_enum_uses_number
        ; test_case
            "heterogeneous enum omits property"
            `Quick
            test_json_schema_heterogeneous_enum_omits_property
        ] )
    ; ( "text_of_tool_result"
      , [ test_case "text_of_tool_result" `Quick test_text_of_tool_result
        ; test_case "text_of_tool_result empty" `Quick test_text_of_tool_result_empty
        ; test_case
            "text_of_tool_result non-text only"
            `Quick
            test_text_of_tool_result_non_text_only
        ; test_case
            "text_of_tool_result mixed content"
            `Quick
            test_text_of_tool_result_mixed
        ; test_case
            "text_of_tool_result large exact"
            `Quick
            test_text_of_tool_result_large_exact
        ] )
    ]
;;
