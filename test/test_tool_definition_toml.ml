(** Tests for [Tool_definition_toml] — the config/tools/<name>.toml loader.

    The round-trip cases hold the expected [Masc_domain.tool_schema] as an
    OCaml literal in exactly the shape the hand-written schema modules use
    today, and compare serialized JSON byte-for-byte: this is the property
    the migration PRs rely on when they replace a literal with a TOML file.
    The rejection cases pin fail-closed decoding: unknown keys, unknown
    enumerated values, and missing required keys are errors, never
    defaults. *)

open Alcotest

let json_string (schema : Masc_domain.tool_schema) =
  Yojson.Safe.to_string
    (`Assoc
       [ "name", `String schema.name
       ; "description", `String schema.description
       ; "input_schema", schema.input_schema
       ])
;;

let check_loads ~name ~contents (expected : Masc_domain.tool_schema) =
  match Tool_definition_toml.load ~name ~contents with
  | Ok { Tool_definition_toml.schema; keeper_projection; help = _ } ->
    check string "schema JSON" (json_string expected) (json_string schema);
    check bool "no keeper projection" true (Option.is_none keeper_projection)
  | Error message -> failf "expected a schema, got error: %s" message
;;

let check_loads_keeper_projection ~name ~contents (expected : Masc_domain.tool_schema) =
  match Tool_definition_toml.load ~name ~contents with
  | Ok { Tool_definition_toml.keeper_projection = Some projection; _ } ->
    check string "keeper projection JSON" (json_string expected)
      (json_string projection)
  | Ok { Tool_definition_toml.keeper_projection = None; _ } ->
    fail "expected a keeper projection, got none"
  | Error message -> failf "expected a keeper projection, got error: %s" message
;;

let contains ~needle haystack =
  let n = String.length needle
  and h = String.length haystack in
  let rec probe i = i + n <= h && (String.equal (String.sub haystack i n) needle || probe (i + 1)) in
  probe 0
;;

let check_rejects ~name ~contents needle =
  match Tool_definition_toml.load ~name ~contents with
  | Ok { Tool_definition_toml.schema; _ } ->
    failf "expected an error mentioning %S, got schema %s" needle
      schema.Masc_domain.name
  | Error message ->
    check bool
      (Printf.sprintf "error %S mentions %S" message needle)
      true
      (contains ~needle message)
;;

(* ---- role = "path": declared path params (#49742) ---- *)

let role_fixture ~role_line =
  Printf.sprintf
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"

[[params]]
name = "file_path"
type = "string"
%s
required = true
description = "a file"

[[params]]
name = "limit"
type = "integer"
description = "a count"
|}
    role_line
;;

let test_role_path_collects_and_stays_out_of_schema () =
  let contents = role_fixture ~role_line:{|role = "path"|} in
  match Tool_definition_toml.load ~name:"fixture_tool" ~contents with
  | Error message -> failf "expected role = \"path\" to load, got error: %s" message
  | Ok { Tool_definition_toml.path_params; schema; _ } ->
    check (list string) "declared path params" [ "file_path" ] path_params;
    check bool "role is not emitted into the schema" false
      (contains ~needle:"role" (Yojson.Safe.to_string schema.Masc_domain.input_schema))
;;

let test_role_absent_declares_no_paths () =
  let contents = role_fixture ~role_line:"" in
  match Tool_definition_toml.load ~name:"fixture_tool" ~contents with
  | Error message -> failf "expected the fixture to load, got error: %s" message
  | Ok { Tool_definition_toml.path_params; _ } ->
    check (list string) "no role, no path params" [] path_params
;;

let test_role_rejects_unknown_value () =
  check_rejects
    ~name:"fixture_tool"
    ~contents:(role_fixture ~role_line:{|role = "url"|})
    "role must be \"path\""
;;

let test_role_rejects_non_string_param () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"

[[params]]
name = "limit"
type = "integer"
role = "path"
|}
  in
  check_rejects ~name:"fixture_tool" ~contents "only valid for type string params"
;;

(* A role is read from the top-level params only; one on a nested field or a
   projection would never be consumed, so the loader refuses it rather than
   let a declaration sit there unread. *)
let test_role_rejects_nested_and_projection_params () =
  let nested =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"

[[params]]
name = "context"
type = "object"

[[params.params]]
name = "base_path"
type = "string"
role = "path"
|}
  in
  check_rejects ~name:"fixture_tool" ~contents:nested "only read on the tool's top-level params";
  let projection =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"

[keeper_projection]
description = "narrow"

[[keeper_projection.params]]
name = "file_path"
type = "string"
role = "path"
|}
  in
  check_rejects ~name:"fixture_tool" ~contents:projection
    "only read on the tool's top-level params"
;;

(* The shipped definitions carry the roles the runtime reads back: tool_execute
   declares [cwd], and a name with no embedded definition declares nothing. *)
let test_embedded_tool_execute_declares_cwd_path () =
  check (list string) "tool_execute path params" [ "cwd" ]
    (Tool_definition_embedded.path_params "tool_execute");
  check (list string) "an unknown tool declares nothing" []
    (Tool_definition_embedded.path_params "no_such_tool_for_this_test")
;;

let test_identity_fields_round_trip () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"
identity_fields = ["author", "tenant"]
|}
  in
  match Tool_definition_toml.load ~name:"fixture_tool" ~contents with
  | Error message -> failf "expected identity_fields to load, got error: %s" message
  | Ok { Tool_definition_toml.identity_fields; _ } ->
    check
      (option (list string))
      "identity fields"
      (Some [ "author"; "tenant" ])
      identity_fields
;;

let test_identity_fields_absent_is_none () =
  let contents =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"
|}
  in
  match Tool_definition_toml.load ~name:"fixture_tool" ~contents with
  | Error message ->
    failf "expected a file without identity_fields to load, got error: %s" message
  | Ok { Tool_definition_toml.identity_fields; _ } ->
    check (option (list string)) "absent identity_fields" None identity_fields
;;

let test_identity_fields_are_fail_closed () =
  let wrong_shape =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"
identity_fields = "author"
|}
  in
  check_rejects ~name:"fixture_tool" ~contents:wrong_shape "identity_fields";
  let wrong_element =
    {|name = "fixture_tool"
domain = "operation"
description = "fixture"
identity_fields = ["author", 1]
|}
  in
  check_rejects ~name:"fixture_tool" ~contents:wrong_element "identity_fields[1]"
;;

(* ── Round trips ──────────────────────────────────────────────────────── *)

(* Every JSON Schema element the board tool literals use today: enum,
   default (int and bool), minimum/maximum, maxLength, pattern, inline items
   placed before the description, a section items table with nested object
   params, required ordering, and additionalProperties. *)
let full_feature_toml =
  {|name = "masc_example_full"
domain = "operation"
description = """
Vote on one existing board post by exact post_id to signal agreement or \
quality. Use after the post_id is visible."""

[[params]]
name = "post_id"
type = "string"
required = true
pattern = "^p-[0-9a-f]+$"
description = "Required exact board post ID (format: p-xxxx)."

[[params]]
name = "direction"
type = "string"
enum = ["up", "down"]
required = true
description = "Required vote direction: up or down"

[[params]]
name = "limit"
type = "integer"
description = "Max posts to return"
default = 20
minimum = 1
maximum = 100

[[params]]
name = "compact"
type = "boolean"
default = true
description = "Compact one-line per post. Set false for full body"

[[params]]
name = "query"
type = "string"
max_length = 200
description = "Search keyword"

[[params]]
name = "ordering"
type = "array"
items = { type = "string" }
description = "Recommended post id reading order"

[[params]]
name = "since"
type = "number"
description = "Unix timestamp"

[[params]]
name = "meta"
type = "object"
description = "Optional structured operational metadata"

[[params]]
name = "sources"
type = "array"
description = "Optional external evidence sources"

[params.items]
type = "object"

[[params.items.params]]
name = "url"
type = "string"
description = "Source URL"

[[params.items.params]]
name = "quote"
type = "string"
description = "Short relevant quote or snippet"
|}
;;

let full_feature_expected : Masc_domain.tool_schema =
  { name = "masc_example_full"
  ; description =
      "Vote on one existing board post by exact post_id to signal agreement or \
       quality. Use after the post_id is visible."
  ; input_schema =
      `Assoc
        [ "type", `String "object"
        ; ( "properties"
          , `Assoc
              [ ( "post_id"
                , `Assoc
                    [ "type", `String "string"
                    ; "pattern", `String "^p-[0-9a-f]+$"
                    ; ( "description"
                      , `String "Required exact board post ID (format: p-xxxx)." )
                    ] )
              ; ( "direction"
                , `Assoc
                    [ "type", `String "string"
                    ; "enum", `List [ `String "up"; `String "down" ]
                    ; "description", `String "Required vote direction: up or down"
                    ] )
              ; ( "limit"
                , `Assoc
                    [ "type", `String "integer"
                    ; "description", `String "Max posts to return"
                    ; "default", `Int 20
                    ; "minimum", `Int 1
                    ; "maximum", `Int 100
                    ] )
              ; ( "compact"
                , `Assoc
                    [ "type", `String "boolean"
                    ; "default", `Bool true
                    ; ( "description"
                      , `String "Compact one-line per post. Set false for full body" )
                    ] )
              ; ( "query"
                , `Assoc
                    [ "type", `String "string"
                    ; "maxLength", `Int 200
                    ; "description", `String "Search keyword"
                    ] )
              ; ( "ordering"
                , `Assoc
                    [ "type", `String "array"
                    ; "items", `Assoc [ "type", `String "string" ]
                    ; "description", `String "Recommended post id reading order"
                    ] )
              ; ( "since"
                , `Assoc
                    [ "type", `String "number"
                    ; "description", `String "Unix timestamp"
                    ] )
              ; ( "meta"
                , `Assoc
                    [ "type", `String "object"
                    ; "description", `String "Optional structured operational metadata"
                    ] )
              ; ( "sources"
                , `Assoc
                    [ "type", `String "array"
                    ; "description", `String "Optional external evidence sources"
                    ; ( "items"
                      , `Assoc
                          [ "type", `String "object"
                          ; ( "properties"
                            , `Assoc
                                [ ( "url"
                                  , `Assoc
                                      [ "type", `String "string"
                                      ; "description", `String "Source URL"
                                      ] )
                                ; ( "quote"
                                  , `Assoc
                                      [ "type", `String "string"
                                      ; ( "description"
                                        , `String "Short relevant quote or snippet" )
                                      ] )
                                ] )
                          ; "additionalProperties", `Bool false
                          ] )
                    ] )
              ] )
        ; "required", `List [ `String "post_id"; `String "direction" ]
        ; "additionalProperties", `Bool false
        ]
  }
;;

let test_full_feature_round_trip () =
  check_loads ~name:"masc_example_full" ~contents:full_feature_toml
    full_feature_expected
;;

let test_no_params_yields_empty_properties () =
  check_loads ~name:"masc_example_stats"
    ~contents:
      {|name = "masc_example_stats"
domain = "operation"
description = "Get board activity statistics."
|}
    { name = "masc_example_stats"
    ; description = "Get board activity statistics."
    ; input_schema =
        `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc []
          ; "additionalProperties", `Bool false
          ]
    }
;;

(* The published JSON preserves the author's key order, so the same keys in
   a different order are a different byte sequence — the property the
   migration's byte-identity fixtures depend on. *)
let test_key_order_is_preserved () =
  let description_last =
    {|name = "masc_example_order"
domain = "operation"
description = "Order probe."

[[params]]
name = "limit"
type = "integer"
default = 20
description = "Max results"
|}
  in
  let description_first =
    {|name = "masc_example_order"
domain = "operation"
description = "Order probe."

[[params]]
name = "limit"
type = "integer"
description = "Max results"
default = 20
|}
  in
  let load contents =
    match Tool_definition_toml.load ~name:"masc_example_order" ~contents with
    | Ok { Tool_definition_toml.schema; _ } ->
      Yojson.Safe.to_string schema.Masc_domain.input_schema
    | Error message -> failf "expected a schema, got error: %s" message
  in
  check string "description last"
    {|{"type":"object","properties":{"limit":{"type":"integer","default":20,"description":"Max results"}},"additionalProperties":false}|}
    (load description_last);
  check string "description first"
    {|{"type":"object","properties":{"limit":{"type":"integer","description":"Max results","default":20}},"additionalProperties":false}|}
    (load description_first)
;;

let minimal name = Printf.sprintf "name = %S\ndomain = \"operation\"\ndescription = \"d.\"\n" name

(* A [keeper_projection] table yields a second schema under the same tool
   name: own description, own params, own additionalProperties. *)
let keeper_projection_toml =
  {|name = "masc_example_vote"
domain = "operation"
description = "Vote a board post up or down."

[[params]]
name = "post_id"
type = "string"
required = true
description = "Exact board post ID."

[keeper_projection]
description = "Vote on one existing board post by exact post_id."

[[keeper_projection.params]]
name = "post_id"
type = "string"
required = true
description = "Required exact board post ID (format: p-xxxx)."

[[keeper_projection.params]]
name = "direction"
type = "string"
enum = ["up", "down"]
required = true
description = "Required vote direction: up or down"
|}
;;

let test_keeper_projection_round_trip () =
  check_loads_keeper_projection ~name:"masc_example_vote"
    ~contents:keeper_projection_toml
    { name = "masc_example_vote"
    ; description = "Vote on one existing board post by exact post_id."
    ; input_schema =
        `Assoc
          [ "type", `String "object"
          ; ( "properties"
            , `Assoc
                [ ( "post_id"
                  , `Assoc
                      [ "type", `String "string"
                      ; ( "description"
                        , `String "Required exact board post ID (format: p-xxxx)." )
                      ] )
                ; ( "direction"
                  , `Assoc
                      [ "type", `String "string"
                      ; "enum", `List [ `String "up"; `String "down" ]
                      ; ( "description"
                        , `String "Required vote direction: up or down" )
                      ] )
                ] )
          ; "required", `List [ `String "post_id"; `String "direction" ]
          ; "additionalProperties", `Bool false
          ]
    };
  (* The canonical schema of the same file is unaffected by the table. *)
  match
    Tool_definition_toml.load ~name:"masc_example_vote"
      ~contents:keeper_projection_toml
  with
  | Ok { Tool_definition_toml.schema; _ } ->
    check string "canonical description" "Vote a board post up or down."
      schema.Masc_domain.description
  | Error message -> failf "expected a schema, got error: %s" message
;;

let test_keeper_projection_rejections () =
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[keeper_projection]\nadditional_properties = true\n")
    "keeper_projection is missing the required key \"description\"";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[keeper_projection]\ndescription = \"d.\"\nvisibility = \"model\"\n")
    "keeper_projection: unknown key \"visibility\"";
  check_rejects ~name:"t"
    ~contents:(minimal "t" ^ "keeper_projection = \"board\"\n")
    "must be a table"
;;

(* An [agent_core_projection] table is the same grammar under a second name:
   the deliberately narrower shape Agent_core_tool_contract hands to
   agent-core models. The batch case needs an array param whose object items
   declare their own params, so the round trip pins the nesting here. *)
let agent_core_projection_toml =
  {|name = "masc_example_batch"
domain = "operation"
description = "Batch canonical."

[agent_core_projection]
description = "Batch for agent core."

[[agent_core_projection.params]]
name = "tasks"
type = "array"
required = true
description = "Array of task objects"
min_items = 1

[agent_core_projection.params.items]
type = "object"

[[agent_core_projection.params.items.params]]
name = "title"
type = "string"
required = true
description = "Task title"
|}
;;

let check_loads_agent_core_projection ~name ~contents (expected : Masc_domain.tool_schema)
  =
  match Tool_definition_toml.load ~name ~contents with
  | Ok { Tool_definition_toml.agent_core_projection = Some projection; _ } ->
    check
      string
      "agent-core projection JSON"
      (json_string expected)
      (json_string projection)
  | Ok { Tool_definition_toml.agent_core_projection = None; _ } ->
    fail "expected an agent-core projection, got none"
  | Error message -> failf "expected an agent-core projection, got error: %s" message
;;

let test_agent_core_projection_round_trip () =
  check_loads_agent_core_projection
    ~name:"masc_example_batch"
    ~contents:agent_core_projection_toml
    { name = "masc_example_batch"
    ; description = "Batch for agent core."
    ; input_schema =
        `Assoc
          [ "type", `String "object"
          ; ( "properties"
            , `Assoc
                [ ( "tasks"
                  , `Assoc
                      [ "type", `String "array"
                      ; "description", `String "Array of task objects"
                      ; "minItems", `Int 1
                      ; ( "items"
                        , `Assoc
                            [ "type", `String "object"
                            ; ( "properties"
                              , `Assoc
                                  [ ( "title"
                                    , `Assoc
                                        [ "type", `String "string"
                                        ; "description", `String "Task title"
                                        ] )
                                  ] )
                            ; "additionalProperties", `Bool false
                            ; "required", `List [ `String "title" ]
                            ] )
                      ] )
                ] )
          ; "required", `List [ `String "tasks" ]
          ; "additionalProperties", `Bool false
          ]
    }
;;

let test_agent_core_projection_rejections () =
  check_rejects
    ~name:"t"
    ~contents:(minimal "t" ^ "[agent_core_projection]\nadditional_properties = true\n")
    "agent_core_projection is missing the required key \"description\"";
  check_rejects
    ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[agent_core_projection]\ndescription = \"d.\"\nvisibility = \"model\"\n")
    "agent_core_projection: unknown key \"visibility\"";
  check_rejects
    ~name:"t"
    ~contents:(minimal "t" ^ "agent_core_projection = \"core\"\n")
    "must be a table"
;;

(* ── Rejections ───────────────────────────────────────────────────────── *)

let test_rejections () =
  check_rejects ~name:"t" ~contents:"name = \"t\"\n" "description";
  check_rejects ~name:"t" ~contents:"description = \"d.\"\n" "name";
  check_rejects ~name:"t" ~contents:(minimal "other") "file name";
  check_rejects ~name:"t" ~contents:"name = \"t\"\ndescription = \"\"\n" "empty";
  check_rejects ~name:"t" ~contents:(minimal "t" ^ "surprise = 1\n") "unknown key \"surprise\"";
  check_rejects ~name:"t" ~contents:(minimal "t" ^ "[[params]]\ntype = \"string\"\n")
    "missing the required key \"name\"";
  check_rejects ~name:"t" ~contents:(minimal "t" ^ "[[params]]\nname = \"p\"\n")
    "missing the required key \"type\"";
  check_rejects ~name:"t"
    ~contents:(minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"frobnicate\"\n")
    "unknown type \"frobnicate\"";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"string\"\nflavor = \"x\"\n")
    "unknown key \"flavor\"";
  (* An integer param may enumerate integers, so the rejection is now the type
     mismatch rather than the key itself. *)
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"integer\"\nenum = [\"a\"]\n")
    "must be an integer";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"boolean\"\nenum = [true]\n")
    "only valid for type string or integer";
  check_rejects ~name:"t"
    ~contents:(minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"string\"\nenum = []\n")
    "must not be empty";
  check_rejects ~name:"t"
    ~contents:(minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"string\"\nenum = [1]\n")
    "must be a string";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"integer\"\ndefault = \"x\"\n")
    "must be an integer";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"number\"\ndefault = 1.5\n")
    "not supported for type number";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"string\"\nminimum = 1\n")
    "only valid for type integer";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"integer\"\npattern = \"^x$\"\n")
    "only valid for type string";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"p\"\ntype = \"string\"\nunique_items = true\n")
    "only valid for type array";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"p\"\ntype = \"string\"\nitems = { type = \"string\" }\n")
    "only valid for type array";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"p\"\ntype = \"array\"\n[params.items]\ntype = \"number\"\n")
    "not supported for items";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"p\"\ntype = \"string\"\n[[params]]\nname = \"p\"\ntype = \"string\"\n")
    "declares \"p\" twice";
  check_rejects ~name:"t" ~contents:(minimal "t" ^ "params = []\n")
    "omit the key instead";
  check_rejects ~name:"t" ~contents:(minimal "t" ^ "params = [1]\n")
    "array of tables";
  check_rejects ~name:"t" ~contents:"name = \"t\"\ndescription =\n" "parse error"
;;

let test_patterns_must_be_provider_portable () =
  check_rejects
    ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"path\"\ntype = \"string\"\npattern = \"^/\"\n")
    "must start with '^' and end with '$'";
  match
    Tool_definition_toml.load
      ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"path\"\ntype = \"string\"\npattern = \"^/.*$\"\n")
  with
  | Ok _ -> ()
  | Error message -> failf "expected an anchored pattern to load: %s" message
;;

(* Gemini refuses a request whose tool declares an array without [items], so
   the loader refuses the declaration first, at every depth the grammar reads:
   a top-level param, a field of an object, a field of an array's object
   items, and the keeper projection. *)
let test_array_without_items_is_refused () =
  let needle = "an array parameter must declare items" in
  check_rejects ~name:"t"
    ~contents:(minimal "t" ^ "[[params]]\nname = \"list\"\ntype = \"array\"\n")
    ("(list): " ^ needle);
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"outer\"\ntype = \"object\"\n\n\
          [[params.params]]\nname = \"inner\"\ntype = \"array\"\n")
    ("(inner): " ^ needle);
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"rows\"\ntype = \"array\"\n\n\
          [params.items]\ntype = \"object\"\n\n\
          [[params.items.params]]\nname = \"tags\"\ntype = \"array\"\n")
    ("(tags): " ^ needle);
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[keeper_projection]\ndescription = \"d.\"\n\n\
          [[keeper_projection.params]]\nname = \"picks\"\ntype = \"array\"\n")
    ("(picks): " ^ needle)
;;

let test_array_unique_items () =
  match
    Tool_definition_toml.load
      ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"items\"\ntype = \"array\"\nunique_items = true\nitems = { type = \"string\" }\n")
  with
  | Error message -> failf "expected unique_items to load: %s" message
  | Ok { Tool_definition_toml.schema; _ } ->
    let expected =
      `Assoc
        [ "type", `String "object"
        ; ( "properties"
          , `Assoc
              [ ( "items"
                , `Assoc
                    [ "type", `String "array"
                    ; "uniqueItems", `Bool true
                    ; "items", `Assoc [ "type", `String "string" ]
                    ] ) ] )
        ; "additionalProperties", `Bool false
        ]
    in
    check string "uniqueItems schema" (Yojson.Safe.to_string expected)
      (Yojson.Safe.to_string schema.input_schema)
;;

(* ── Embedded tree validation ─────────────────────────────────────────── *)

(* A help-only file once reached main and prevented startup (#30278).
   Exercise the shipped tree as well as the synthetic failure cases. *)
let test_shipped_embedded_tree_loads () =
  let tree = Tool_definition_embedded.tree in
  let files =
    Embedded_config.file_list |> List.filter (String.starts_with ~prefix:"tools/")
  in
  let declarations = Tool_definition_toml.declarations tree in
  check (list string) "all tool files, in source order" files
    (List.map (fun (d : Tool_definition_toml.loaded) ->
         Tool_definition_embedded.path d.schema.name) declarations);
  List.iter
    (fun (d : Tool_definition_toml.loaded) ->
      let name = d.schema.name in
      check bool name true
        (Tool_definition_embedded.load name = d
         && Tool_definition_embedded.path_params name = d.path_params))
    declarations
;;

(* Each consumer sees the same successful read even if the source later
   becomes unavailable. A failed tree must never publish a valid prefix. *)
let test_tool_domains () =
  let prefix = "name = \"t\"\ndescription = \"A test tool.\"\n" in
  let load key = Tool_definition_toml.load ~name:"t" ~contents:(prefix ^ key) in
  List.iter (fun key ->
    match load key with
    | Ok _ -> failf "unexpected domain acceptance %S" key
    | Error message ->
      check bool "domain named" true (contains ~needle:"domain" message))
    [ ""; "domain = true"; "domain = \"\""; "domain = \"unknown\""; "domain = \" web \"" ];
  List.iter (fun domain ->
    let wire = Tool_domain.to_wire domain in
    match load (Printf.sprintf "domain = %S" wire) with
    | Error message -> fail message
    | Ok parsed ->
        check bool wire true (parsed.domain = domain);
        check bool "domain stays out of model arguments" true
          (Yojson.Safe.Util.member "domain" parsed.schema.input_schema = `Null))
    Tool_domain.all
;;

let test_one_read_per_declaration () =
  let reads = ref [] in
  let read file =
    if List.mem file !reads then None
    else (
      reads := file :: !reads;
      Some (minimal (Filename.remove_extension (Filename.basename file))))
  in
  let files = [ "tools/b.toml"; "other.toml"; "tools/a.toml" ] in
  let build files = Tool_definition_toml.load_tree ~files ~read in
  let tree = match build files with Ok tree -> tree | Error e -> fail e in
  check (list string) "tool reads" ["tools/b.toml"; "tools/a.toml"] (List.rev !reads);
  check (list string) "declared order" ["b"; "a"]
    (List.map (fun (d : Tool_definition_toml.loaded) -> d.schema.name)
      (Tool_definition_toml.declarations tree));
  List.iter (fun name ->
    check bool "known" true (Option.is_some (Tool_definition_toml.lookup tree name)))
    ["a"; "b"; "a"];
  check bool "unknown" true (Option.is_none (Tool_definition_toml.lookup tree "c"));
  check bool "partial read refused" true (Result.is_error (build ["tools/c.toml"; "tools/a.toml"]));
  check bool "duplicate declaration refused" true
    (Result.is_error (Tool_definition_toml.load_tree
       ~read:(fun _ -> Some (minimal "a")) ~files:["tools/a.toml"; "tools/a.toml"]))
;;

(* ── Optional title key ─────────────────────────────────────────────────
   The human-readable tool name MCP clients show moved out of
   mcp_server_eio_tool_profile's custom_tool_titles table into each tool's
   own file. *)
let test_title_key () =
  (match
     Tool_definition_toml.load ~name:"masc_example_ok"
       ~contents:(minimal "masc_example_ok")
   with
   | Ok loaded ->
     check bool "absent title decodes to None" true
       (Option.is_none loaded.Tool_definition_toml.title)
   | Error message -> failf "expected the minimal file to load: %s" message);
  (match
     Tool_definition_toml.load ~name:"masc_example_ok"
       ~contents:
         "name = \"masc_example_ok\"\ndomain = \"operation\"\ndescription = \"d.\"\ntitle = \"Example Tool\"\n"
   with
   | Ok loaded ->
     check (option string) "title decodes" (Some "Example Tool")
       loaded.Tool_definition_toml.title
   | Error message -> failf "expected a titled file to load: %s" message);
  match
    Tool_definition_toml.load ~name:"masc_example_ok"
      ~contents:
        "name = \"masc_example_ok\"\ndomain = \"operation\"\ndescription = \"d.\"\ntitle = \"\"\n"
  with
  | Ok _ -> fail "expected an empty title to be an error"
  | Error message ->
    check bool "empty title named" true (contains ~needle:"title" message)
;;

(* Same shipped-tree gate as [test_shipped_embedded_tree_loads], for the
   config/mcp/ pair: boot calls exactly this validator
   (server_runtime_bootstrap.ml: validate_embedded_mcp_surface), so a
   resources.toml or prompts.toml that does not decode fails the build here
   instead of refusing every boot after the release. *)
let test_shipped_embedded_mcp_surface_loads () =
  match
    Masc.Mcp_surface_toml.validate_embedded
      ~read:Embedded_config.read
      ~files:Embedded_config.file_list
  with
  | Ok () -> ()
  | Error message ->
    failf "the shipped embedded mcp surface does not load: %s" message
;;

(* [Tool_definition_embedded] is the one place that reads the shipped tree by
   tool name; every schema module publishes through it. *)
let test_embedded_lookup_matches_a_direct_load () =
  let contents =
    match Embedded_config.read "tools/tool_execute.toml" with
    | Some contents -> contents
    | None -> fail "embedded tool_execute.toml is missing"
  in
  let direct =
    match Tool_definition_toml.load ~name:"tool_execute" ~contents with
    | Ok loaded -> loaded
    | Error message -> failf "tool_execute.toml does not load: %s" message
  in
  let expected = json_string direct.Tool_definition_toml.schema in
  check string "path" "tools/tool_execute.toml" (Tool_definition_embedded.path "tool_execute");
  (match Tool_definition_embedded.find "tool_execute" with
   | Ok loaded ->
     check string "find decodes the shipped file" expected
       (json_string loaded.Tool_definition_toml.schema)
   | Error message -> failf "expected the shipped definition, got: %s" message);
  check string "load decodes the shipped file" expected
    (json_string (Tool_definition_embedded.load "tool_execute").Tool_definition_toml.schema);
  check string "schema is the decoded schema" expected
    (json_string (Tool_definition_embedded.schema "tool_execute"))
;;

let test_a_missing_embedded_definition_is_refused () =
  let expected = "embedded tool definition missing: tools/masc_no_such_tool.toml" in
  (match Tool_definition_embedded.find "masc_no_such_tool" with
   | Ok _ -> fail "expected an error for a tool with no embedded definition"
   | Error message -> check string "find names the missing entry" expected message);
  check_raises "load refuses with Failure" (Failure expected) (fun () ->
    ignore (Tool_definition_embedded.load "masc_no_such_tool"));
  check_raises "schema refuses with Failure" (Failure expected) (fun () ->
    ignore (Tool_definition_embedded.schema "masc_no_such_tool"))
;;

let test_validate_embedded () =
  let good = minimal "masc_example_ok" in
  let embedded =
    [ "tools/masc_example_ok.toml", good
    ; "prompts/keeper.md", "not a tool"
    ; "runtime.toml", "[runtime]\n"
    ]
  in
  let read rel = List.assoc_opt rel embedded in
  List.iter
    (fun name ->
       check bool "a dotfile without an extension has no tool name" true
         (Result.is_error
            (Tool_definition_toml.load_tree ~files:["tools/" ^ name]
               ~read:(fun _ -> Some (minimal name)))))
    [".toml"; "..toml"];
  (match
     Tool_definition_toml.load_tree ~read ~files:(List.map fst embedded)
   with
   | Ok _ -> ()
   | Error message -> failf "expected a valid tree, got: %s" message);
  (match
     Tool_definition_toml.load_tree
       ~read:(fun (_ : string) -> None)
       ~files:[ "tools/masc_example_ok.toml" ]
   with
   | Ok _ -> fail "expected unreadable definition to be an error"
   | Error message ->
     check bool "unreadable named" true (contains ~needle:"unreadable" message));
  (match
     Tool_definition_toml.load_tree ~read
       ~files:[ "tools/nested/masc_example_ok.toml" ]
   with
   | Ok _ -> fail "expected nested path to be an error"
   | Error message ->
     check bool "nested named" true
       (contains ~needle:"directly under tools/" message));
  (match
     Tool_definition_toml.load_tree
       ~read:(fun rel ->
         if String.equal rel "tools/readme.txt" then Some "hello" else None)
       ~files:[ "tools/readme.txt" ]
   with
   | Ok _ -> fail "expected a non-TOML file to be an error"
   | Error message ->
     check bool "unexpected file named" true
       (contains ~needle:"unexpected file" message));
  (* The tree has no manifest since #31283: a managed-assets.json that comes
     back under tools/ is a stray file, not a declaration. *)
  (match
     Tool_definition_toml.load_tree
       ~read:(fun rel ->
         if String.equal rel "tools/managed-assets.json" then Some "{}" else None)
       ~files:[ "tools/managed-assets.json" ]
   with
   | Ok _ -> fail "expected a manifest under tools/ to be an error"
   | Error message ->
     check bool "manifest named as unexpected" true
       (contains ~needle:"unexpected file" message));
  match
    Tool_definition_toml.load_tree
      ~read:(fun rel ->
        if String.equal rel "tools/masc_example_bad.toml"
        then Some "name = \"masc_example_bad\"\n"
        else None)
      ~files:[ "tools/masc_example_bad.toml" ]
  with
  | Ok _ -> fail "expected an invalid definition to be an error"
  | Error message ->
    check bool "invalid definition named" true
      (contains ~needle:"masc_example_bad" message)
;;

(* ── The recursive parameter grammar ──────────────────────────────────────
   masc_add_task.contract, masc_transition.handoff_context and
   masc_batch_add_tasks.tasks could not move to TOML: an object parameter with
   its own params, and an array whose object items declare required children,
   were parsed by two separate key sets that did not admit each other. The
   grammar is one function now, so these pin the shapes that were rejected. *)

let load_ok ~name ~contents =
  match Tool_definition_toml.load ~name ~contents with
  | Ok { Tool_definition_toml.schema; _ } -> schema
  | Error message -> failf "expected a schema, got error: %s" message
;;

let member (json : Yojson.Safe.t) key =
  match json with
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None
;;

let property schema path =
  List.fold_left
    (fun acc key ->
       match member acc "properties" with
       | Some (`Assoc props) ->
         (match List.assoc_opt key props with
          | Some found -> found
          | None -> failf "no property %S" key)
       | _ -> failf "no properties while looking for %S" key)
    schema.Masc_domain.input_schema
    path
;;

let test_an_object_parameter_declares_its_own_params () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"contract\"\ntype = \"object\"\n\
            [[params.params]]\nname = \"strict\"\ntype = \"boolean\"\n\
            [[params.params]]\nname = \"items_list\"\ntype = \"array\"\n\
            [params.params.items]\ntype = \"string\"\n")
  in
  check bool "the nested object is closed" true
    (member (property schema [ "contract" ]) "additionalProperties" = Some (`Bool false));
  check bool "the nested boolean is reachable" true
    (member (property schema [ "contract"; "strict" ]) "type" = Some (`String "boolean"));
  check bool "an array nested inside the object keeps its items" true
    (member
       (match member (property schema [ "contract"; "items_list" ]) "items" with
        | Some items -> items
        | None -> failf "items_list lost its items")
       "type"
     = Some (`String "string"))
;;

(* [required] belongs to the enclosing object, not to the property. A child
   marked required has to appear in the parent's list, or a caller reading the
   schema cannot tell the field is mandatory. *)
let test_a_nested_required_child_lands_in_its_parents_list () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"handoff\"\ntype = \"object\"\n\
            [[params.params]]\nname = \"summary\"\ntype = \"string\"\n\
            required = true\nmin_length = 1\n\
            [[params.params]]\nname = \"note\"\ntype = \"string\"\n")
  in
  check bool "the parent lists the required child" true
    (member (property schema [ "handoff" ]) "required" = Some (`List [ `String "summary" ]));
  check bool "min_length reaches the child" true
    (member (property schema [ "handoff"; "summary" ]) "minLength" = Some (`Int 1));
  check bool "required is not emitted onto the child" true
    (member (property schema [ "handoff"; "summary" ]) "required" = None)
;;

(* An array can bound both ends. keeper_task_done requires at least one
   evidence ref, and the loader read no lower bound at all before this, so that
   declaration could not move out of OCaml. *)
(* An object can bound how many keys it carries. tool_execute uses
   min_properties = max_properties = 1 on each redirect so a caller picks
   exactly one way to route a stream; without the pair the schema would admit
   two at once and the executor would have to reject what the declaration
   advertised. *)
(* A [number] lower bound that excludes the bound itself. tool_execute's
   timeout_sec is seconds, and zero is not a timeout. It stays a float: TOML
   tells 0.0 from 0 and so does the emitted schema, so an integer here would
   move the bytes. *)
let test_a_number_carries_an_exclusive_minimum () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"timeout_sec\"\ntype = \"number\"\n\
            exclusive_minimum = 0.0\n")
  in
  let timeout = property schema [ "timeout_sec" ] in
  check bool "the float bound reaches the number" true
    (member timeout "exclusiveMinimum" = Some (`Float 0.0))
;;

(* An integer where a float is meant is a declaration error, not a value the
   loader widens: 0 and 0.0 serialize differently. *)
let test_an_exclusive_minimum_must_be_a_float () =
  check_rejects
    ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"n\"\ntype = \"number\"\nexclusive_minimum = 0\n")
    "must be a float"
;;

(* The upper end, excluded. masc_browser_interact's pointer coordinates are
   viewport fractions in [0,1), and the pointer refuses 1.0 itself, so
   [maximum = 1.0] would advertise a value the call is then refused for. The
   bound sits on an item's child here because that is where [via] needs it. *)
let test_a_number_carries_an_exclusive_maximum () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"via\"\ntype = \"array\"\n\
            [params.items]\ntype = \"object\"\n\
            [[params.items.params]]\nname = \"x\"\ntype = \"number\"\n\
            required = true\nminimum = 0.0\nexclusive_maximum = 1.0\n")
  in
  let x =
    match member (property schema [ "via" ]) "items" with
    | Some items ->
      (match member items "properties" with
       | Some properties -> member properties "x"
       | None -> None)
    | None -> None
  in
  match x with
  | None -> fail "via.items.properties.x is missing"
  | Some x ->
    check bool "the float bound reaches the item's number" true
      (member x "exclusiveMaximum" = Some (`Float 1.0));
    check bool "the lower bound stays beside it" true
      (member x "minimum" = Some (`Float 0.0))
;;

(* Only a number takes it, for the same reason as the lower end. The needle
   names the type rule: an unknown key would also mention exclusive_maximum. *)
let test_an_exclusive_maximum_needs_a_number () =
  check_rejects
    ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"n\"\ntype = \"integer\"\nexclusive_maximum = 1.0\n")
    "exclusive_maximum is only valid for type number"
;;

(* An integer where a float is meant is a declaration error, as for the lower
   end: 1 and 1.0 serialize differently. *)
let test_an_exclusive_maximum_must_be_a_float () =
  check_rejects
    ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"n\"\ntype = \"number\"\nexclusive_maximum = 1\n")
    "must be a float"
;;

(* An integer parameter enumerates integers. tool_execute's [fd] offers 1 and
   2; quoting them would declare a different schema than the executor reads. *)
let test_an_integer_param_enumerates_integers () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t" ^ "[[params]]\nname = \"fd\"\ntype = \"integer\"\nenum = [1, 2]\n")
  in
  check bool "the members stay integers" true
    (member (property schema [ "fd" ]) "enum" = Some (`List [ `Int 1; `Int 2 ]))
;;

(* additionalProperties is a boolean or a schema. tool_execute's [env] admits
   any key name and demands a string value, which false could not say. *)
let test_additional_properties_may_be_a_schema () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"env\"\ntype = \"object\"\n\
            additional_properties = { type = \"string\" }\n")
  in
  check bool "the value schema reaches the object" true
    (member (property schema [ "env" ]) "additionalProperties"
     = Some (`Assoc [ "type", `String "string" ]))
;;

(* An object that declares [params] refuses a key it does not name, unless its
   declaration says [additional_properties = true]. The flag is read on each
   object by itself: a projection does not take the tool's value, and a nested
   object does not take its parent's. [false] is refused wherever it appears,
   so a closed object is written one way: without the flag. *)
let additional_properties_of (json : Yojson.Safe.t) = member json "additionalProperties"

let projection_of ~name ~contents pick =
  match Tool_definition_toml.load ~name ~contents with
  | Ok loaded ->
    (match pick loaded with
     | Some (projection : Masc_domain.tool_schema) -> projection.Masc_domain.input_schema
     | None -> failf "expected a projection in %s" name)
  | Error message -> failf "expected a schema, got error: %s" message
;;

let test_a_top_level_without_the_flag_is_closed () =
  let declared flag =
    (match flag with
     | None -> ""
     | Some value -> Printf.sprintf "additional_properties = %b\n" value)
    ^ "[[params]]\nname = \"p\"\ntype = \"string\"\n"
  in
  let top flag =
    let schema = load_ok ~name:"t" ~contents:(minimal "t" ^ declared flag) in
    additional_properties_of schema.Masc_domain.input_schema
  in
  check bool "no flag closes the schema" true (top None = Some (`Bool false));
  check_rejects ~name:"t" ~contents:(minimal "t" ^ declared (Some false))
    "additional_properties = false is refused: the object is closed without it; remove the line";
  check bool "true opens the schema" true (top (Some true) = Some (`Bool true));
  (* A schema with no fields says so too: a tool that takes no arguments
     refuses any. *)
  let fieldless = load_ok ~name:"t" ~contents:(minimal "t") in
  check bool "no params and no flag closes the schema" true
    (additional_properties_of fieldless.Masc_domain.input_schema = Some (`Bool false));
  let fieldless_open =
    load_ok ~name:"t" ~contents:("additional_properties = true\n" ^ minimal "t")
  in
  check bool "no params and true opens the schema" true
    (additional_properties_of fieldless_open.Masc_domain.input_schema = Some (`Bool true));
  check_rejects ~name:"t"
    ~contents:(minimal "t" ^ "additional_properties = { type = \"string\" }\n")
    "additional_properties must be a boolean"
;;

let test_a_projection_without_the_flag_is_closed () =
  let contents ~top ~keeper ~agent_core =
    let flag = function
      | None -> ""
      | Some value -> Printf.sprintf "additional_properties = %b\n" value
    in
    flag top
    ^ minimal "t"
    ^ "[[params]]\nname = \"p\"\ntype = \"string\"\n"
    ^ "[keeper_projection]\ndescription = \"d.\"\n"
    ^ flag keeper
    ^ "[[keeper_projection.params]]\nname = \"p\"\ntype = \"string\"\n"
    ^ "[agent_core_projection]\ndescription = \"d.\"\n"
    ^ flag agent_core
    ^ "[[agent_core_projection.params]]\nname = \"p\"\ntype = \"string\"\n"
  in
  let keeper c = projection_of ~name:"t" ~contents:c (fun l -> l.Tool_definition_toml.keeper_projection) in
  let agent_core c =
    projection_of ~name:"t" ~contents:c (fun l -> l.Tool_definition_toml.agent_core_projection)
  in
  let bare = contents ~top:None ~keeper:None ~agent_core:None in
  check bool "a keeper projection with no flag is closed" true
    (additional_properties_of (keeper bare) = Some (`Bool false));
  check bool "an agent-core projection with no flag is closed" true
    (additional_properties_of (agent_core bare) = Some (`Bool false));
  let top_open = contents ~top:(Some true) ~keeper:None ~agent_core:None in
  check bool "the tool's true is not inherited by a keeper projection" true
    (additional_properties_of (keeper top_open) = Some (`Bool false));
  check bool "the tool's true is not inherited by an agent-core projection" true
    (additional_properties_of (agent_core top_open) = Some (`Bool false));
  let projections_open = contents ~top:None ~keeper:(Some true) ~agent_core:(Some true) in
  check bool "true opens a keeper projection" true
    (additional_properties_of (keeper projections_open) = Some (`Bool true));
  check bool "true opens an agent-core projection" true
    (additional_properties_of (agent_core projections_open) = Some (`Bool true));
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[keeper_projection]\ndescription = \"d.\"\n\
          additional_properties = { type = \"string\" }\n")
    "keeper_projection.additional_properties must be a boolean";
  check_rejects ~name:"t"
    ~contents:(contents ~top:None ~keeper:(Some false) ~agent_core:None)
    "keeper_projection.additional_properties = false is refused";
  check_rejects ~name:"t"
    ~contents:(contents ~top:None ~keeper:None ~agent_core:(Some false))
    "agent_core_projection.additional_properties = false is refused"
;;

let test_a_nested_object_with_params_is_closed () =
  let nested flag =
    let schema =
      load_ok ~name:"t"
        ~contents:
          (minimal "t"
           ^ "[[params]]\nname = \"contract\"\ntype = \"object\"\n"
           ^ (match flag with
              | None -> ""
              | Some value -> Printf.sprintf "additional_properties = %b\n" value)
           ^ "[[params.params]]\nname = \"strict\"\ntype = \"boolean\"\n")
    in
    additional_properties_of (property schema [ "contract" ])
  in
  check bool "no flag closes the nested object" true (nested None = Some (`Bool false));
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"contract\"\ntype = \"object\"\n\
          additional_properties = false\n\
          [[params.params]]\nname = \"strict\"\ntype = \"boolean\"\n")
    "(contract).additional_properties = false is refused: the object is closed without it; \
     remove the line";
  check bool "true opens the nested object" true (nested (Some true) = Some (`Bool true));
  (* The nested object's flag is its own: the tool's [true] does not reach it. *)
  let schema =
    load_ok ~name:"t"
      ~contents:
        ("additional_properties = true\n"
         ^ minimal "t"
         ^ "[[params]]\nname = \"contract\"\ntype = \"object\"\n\
            [[params.params]]\nname = \"strict\"\ntype = \"boolean\"\n")
  in
  check bool "the tool's true does not open the nested object" true
    (additional_properties_of (property schema [ "contract" ]) = Some (`Bool false))
;;

let test_a_nested_object_without_params_stays_unconstrained () =
  let nested flag =
    let schema =
      load_ok ~name:"t"
        ~contents:
          (minimal "t"
           ^ "[[params]]\nname = \"meta\"\ntype = \"object\"\n"
           ^ (match flag with
              | None -> ""
              | Some value -> Printf.sprintf "additional_properties = %b\n" value))
    in
    additional_properties_of (property schema [ "meta" ])
  in
  check bool "no flag emits nothing" true (nested None = None);
  check bool "true is emitted" true (nested (Some true) = Some (`Bool true));
  (* With no [params] there is no field list to close around: [false] would
     admit only an empty object, so it is refused like everywhere else. The
     refusal cannot say "remove the line" here, because removing it leaves the
     object open; it says to declare the keys instead. *)
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"meta\"\ntype = \"object\"\nadditional_properties = false\n")
    "(meta).additional_properties = false is refused: on an object with no params it would \
     admit only an empty object; to close the object, declare the keys it takes as params"
;;

let test_an_array_element_follows_the_same_rule () =
  let items ~with_params flag =
    let schema =
      load_ok ~name:"t"
        ~contents:
          (minimal "t"
           ^ "[[params]]\nname = \"rows\"\ntype = \"array\"\n\
              [params.items]\ntype = \"object\"\n"
           ^ (match flag with
              | None -> ""
              | Some value -> Printf.sprintf "additional_properties = %b\n" value)
           ^ (if with_params
              then "[[params.items.params]]\nname = \"title\"\ntype = \"string\"\n"
              else ""))
    in
    match member (property schema [ "rows" ]) "items" with
    | Some element -> additional_properties_of element
    | None -> failf "rows lost its items"
  in
  check bool "an element with params and no flag is closed" true
    (items ~with_params:true None = Some (`Bool false));
  check bool "an element with params and true is open" true
    (items ~with_params:true (Some true) = Some (`Bool true));
  check bool "an element without params and no flag emits nothing" true
    (items ~with_params:false None = None);
  check bool "an element without params and true is open" true
    (items ~with_params:false (Some true) = Some (`Bool true));
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"rows\"\ntype = \"array\"\n\
          [params.items]\ntype = \"object\"\nadditional_properties = false\n\
          [[params.items.params]]\nname = \"title\"\ntype = \"string\"\n")
    "(rows).items.additional_properties = false is refused: the object is closed without it; \
     remove the line";
  check_rejects ~name:"t"
    ~contents:
      (minimal "t"
       ^ "[[params]]\nname = \"rows\"\ntype = \"array\"\n\
          [params.items]\ntype = \"object\"\nadditional_properties = false\n")
    "(rows).items.additional_properties = false is refused: on an object with no params"
;;

(* [[one_of]] names the fields a call must carry and the ones it must not. One
   forbidden name writes not.required; several write not.anyOf, because
   not.required over a list would only forbid having all of them at once. *)
let test_one_of_writes_the_negation_two_ways () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"argv\"\ntype = \"string\"\n\
            [[one_of]]\nrequired = [\"argv\"]\nforbidden = [\"pipeline\"]\n\
            description = \"single\"\n\
            [[one_of]]\nrequired = [\"command\"]\n\
            forbidden = [\"argv\", \"pipeline\"]\ndescription = \"shell\"\n")
  in
  let alternatives =
    match member schema.Masc_domain.input_schema "oneOf" with
    | Some (`List items) -> items
    | _ -> failf "oneOf is absent"
  in
  check int "both alternatives survive" 2 (List.length alternatives);
  check bool "one forbidden name writes not.required" true
    (member (List.nth alternatives 0) "not"
     = Some (`Assoc [ "required", `List [ `String "pipeline" ] ]));
  check bool "several write not.anyOf" true
    (member (List.nth alternatives 1) "not"
     = Some
         (`Assoc
             [ ( "anyOf"
               , `List
                   [ `Assoc [ "required", `List [ `String "argv" ] ]
                   ; `Assoc [ "required", `List [ `String "pipeline" ] ]
                   ] )
             ]))
;;

let test_an_object_bounds_its_property_count () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"stdin\"\ntype = \"object\"\n\
            min_properties = 1\nmax_properties = 1\n\
            [[params.params]]\nname = \"file\"\ntype = \"string\"\n")
  in
  let stdin = property schema [ "stdin" ] in
  check bool "min_properties reaches the object" true
    (member stdin "minProperties" = Some (`Int 1));
  check bool "max_properties reaches it too" true
    (member stdin "maxProperties" = Some (`Int 1))
;;

(* A key-count bound on anything but an object is a declaration error, not a
   key the loader quietly drops. *)
let test_property_bounds_are_rejected_off_an_object () =
  check_rejects
    ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"n\"\ntype = \"string\"\nmin_properties = 1\n")
    "min_properties"
;;

let test_an_array_carries_min_items () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"evidence_refs\"\ntype = \"array\"\n\
            min_items = 1\nmax_items = 8\n\
            items = { type = \"string\" }\n")
  in
  let refs = property schema [ "evidence_refs" ] in
  check bool "min_items reaches the array" true (member refs "minItems" = Some (`Int 1));
  check bool "max_items still reaches it" true (member refs "maxItems" = Some (`Int 8))
;;

(* min_items on anything but an array is a declaration error, not a key the
   loader quietly drops. *)
let test_min_items_is_rejected_off_an_array () =
  check_rejects
    ~name:"t"
    ~contents:
      (minimal "t" ^ "[[params]]\nname = \"n\"\ntype = \"string\"\nmin_items = 1\n")
    "min_items"
;;

(* An object item with no declared fields is an open bag, not a mistake.
   keeper_surface_post takes Slack Block Kit blocks that way: the set of block
   types belongs to Slack, so the schema admits any object and the executor
   checks the shape. *)
(* A string element enumerates its own values. masc_check's assertions array
   admits exactly two, and before this the items grammar had no enum at all --
   the same gap the min_length note above describes. *)
let test_string_items_carry_an_enum () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"assertions\"\ntype = \"array\"\n\
            items = { type = \"string\", enum = [\"a\", \"b\"] }\n")
  in
  let items =
    match member (property schema [ "assertions" ]) "items" with
    | Some items -> items
    | None -> failf "assertions lost its items"
  in
  check bool "the element enumerates its values" true
    (member items "enum" = Some (`List [ `String "a"; `String "b" ]))
;;

let test_integer_items_preserve_byte_bounds () =
  let schema = load_ok ~name:"t" ~contents:(minimal "t" ^
    "[[params]]\nname = \"anchor\"\ntype = \"array\"\n[params.items]\ntype = \"integer\"\nminimum = 0\nmaximum = 255\n") in
  let items = match member (property schema ["anchor"]) "items" with Some value -> value | None -> fail "items absent" in
  check bool "integer bytes stay integers with bounds" true
    (member items "type" = Some (`String "integer") && member items "minimum" = Some (`Int 0) && member items "maximum" = Some (`Int 255));
  check_rejects ~name:"t" ~contents:(minimal "t" ^
    "[[params]]\nname = \"anchor\"\ntype = \"array\"\n[params.items]\ntype = \"integer\"\nminimum = 0.5\n") "must be an integer";
  check_rejects ~name:"t" ~contents:(minimal "t" ^
    "[[params]]\nname = \"anchor\"\ntype = \"array\"\n[params.items]\ntype = \"string\"\nminimum = 0\n") "only valid for type integer"
;;

let test_object_items_may_stay_open () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"blocks\"\ntype = \"array\"\n\
            items = { type = \"object\" }\n")
  in
  let blocks = property schema [ "blocks" ] in
  check bool "the item stays an open object" true
    (member blocks "items" = Some (`Assoc [ "type", `String "object" ]))
;;

let test_array_items_carry_max_items_and_required () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t"
         ^ "[[params]]\nname = \"tasks\"\ntype = \"array\"\nmax_items = 20\n\
            [params.items]\ntype = \"object\"\n\
            [[params.items.params]]\nname = \"title\"\ntype = \"string\"\n\
            required = true\n\
            [[params.items.params]]\nname = \"priority\"\ntype = \"integer\"\n\
            default = 3\n")
  in
  let tasks = property schema [ "tasks" ] in
  check bool "max_items reaches the array" true (member tasks "maxItems" = Some (`Int 20));
  let items =
    match member tasks "items" with
    | Some items -> items
    | None -> failf "tasks lost its items"
  in
  check bool "the item lists its required child" true
    (member items "required" = Some (`List [ `String "title" ]));
  check bool "a default inside items survives" true
    (match member items "properties" with
     | Some (`Assoc props) ->
       (match List.assoc_opt "priority" props with
        | Some p -> member p "default" = Some (`Int 3)
        | None -> false)
     | _ -> false)
;;

(* A string default names which value a caller gets by omitting the key, the
   same way an integer one does. It was refused, so masc_dashboard — whose
   [scope] defaults to a string — could not be declared in TOML at all. *)
let test_a_string_default_is_accepted () =
  let schema =
    load_ok ~name:"t"
      ~contents:
        (minimal "t" ^ "[[params]]\nname = \"scope\"\ntype = \"string\"\ndefault = \"hot\"\n")
  in
  check bool "the default reaches the property" true
    (member (property schema [ "scope" ]) "default" = Some (`String "hot"))
;;

let minimal_tool_with_help =
  {|name = "probe"
domain = "operation"
description = "Probe tool."

[help]
short_description = "Probe in one line."
when_to_use = "Use in tests."
key_constraints = ["One constraint."]
details_markdown = "Longer probe guidance."
doc_refs = ["docs/KEEPER-USER-MANUAL.md"]
examples = ["probe()"]
alternatives = ["masc_tool_help"]
|}
;;

let test_help_table_round_trips () =
  match Tool_definition_toml.load ~name:"probe" ~contents:minimal_tool_with_help with
  | Error message -> failf "expected help to load, got error: %s" message
  | Ok { Tool_definition_toml.help = None; _ } ->
    fail "expected an authored help table, got none"
  | Ok { Tool_definition_toml.help = Some help; _ } ->
    check (option string) "short" (Some "Probe in one line.")
      help.Tool_definition_toml.short_description;
    check (option string) "when" (Some "Use in tests.")
      help.Tool_definition_toml.when_to_use;
    check (list string) "constraints" [ "One constraint." ]
      help.Tool_definition_toml.key_constraints;
    check (option string) "details" (Some "Longer probe guidance.")
      help.Tool_definition_toml.details_markdown;
    check (list string) "doc refs" [ "docs/KEEPER-USER-MANUAL.md" ]
      help.Tool_definition_toml.doc_refs;
    check (list string) "prompt hints stay empty when absent" []
      help.Tool_definition_toml.prompt_hints;
    check (list string) "examples" [ "probe()" ]
      help.Tool_definition_toml.examples;
    check (list string) "alternatives" [ "masc_tool_help" ]
      help.Tool_definition_toml.alternatives
;;

let test_help_table_is_fail_closed () =
  let unknown_key =
    "name = \"probe\"\ndomain = \"operation\"\ndescription = \"Probe tool.\"\n\n[help]\nsummary = \"wrong key\"\n"
  in
  (match Tool_definition_toml.load ~name:"probe" ~contents:unknown_key with
   | Ok _ -> fail "unknown help key was accepted"
   | Error message ->
     check bool "error names the help key" true
       (contains ~needle:"help.summary" message));
  let empty_help = "name = \"probe\"\ndomain = \"operation\"\ndescription = \"Probe tool.\"\n\n[help]\n" in
  match Tool_definition_toml.load ~name:"probe" ~contents:empty_help with
  | Ok _ -> fail "an empty help table was accepted"
  | Error message ->
    check bool "error says the table declares nothing" true
      (contains ~needle:"declares nothing" message)
;;

let test_native_retention_union () =
  let contents = minimal "t" ^ {|[[params]]
name = "keepPages"
required = true
description = "Native retention."
one_of = [{ type = "string", enum = ["all"] }, { type = "array", unique_items = true, items = { type = "string", min_length = 1 } }]
|} in
  let schema = match Tool_definition_toml.load ~name:"t" ~contents with
    | Ok loaded -> loaded.schema.input_schema
    | Error detail -> fail detail in
  let open Yojson.Safe.Util in
  let keep = schema |> member "properties" |> member "keepPages" in
  check string "disjoint native policies use oneOf without a conflicting type"
    {|{"description":"Native retention.","oneOf":[{"type":"string","enum":["all"]},{"type":"array","uniqueItems":true,"items":{"type":"string","minLength":1}}]}|}
    (Yojson.Safe.to_string keep);
  check bool "named union participates in required fields" true
    (schema |> member "required" = `List [`String "keepPages"]);
  List.iter (fun (declaration, expected) ->
    check_rejects ~name:"t" ~contents:(minimal "t" ^ "[[params]]\nname = \"keep\"\n" ^ declaration) expected)
    [ "one_of = []\n", "must not be empty"
    ; "one_of = [1]\n", "must be a table"
    ; "type = \"array\"\none_of = [{ type = \"string\" }]\n", "not valid alongside one_of"
    ; "one_of = [{ type = \"array\" }]\n", "must declare items"
    ; "one_of = [{ type = \"string\", required = true }]\n", "unknown key"
    ; "one_of = [{ type = \"string\", enum = [1] }]\n", "must be a string"
    ; "one_of = [{ type = \"string\", typo = true }]\n", "unknown key"
    ; "one_of = [{ one_of = [] }]\n", "must not be empty"
    ]
;;

(* ── Toml_access ──────────────────────────────────────────────────────── *)

(* One value per [Otoml.t] constructor, with the phrase [Toml_access.shape]
   must give it. A constructor added to [Otoml.t] makes [shape] fail to build
   and belongs in this list as well. *)
let toml_kinds =
  [ "string", Otoml.TomlString "s", "a string"
  ; "integer", Otoml.TomlInteger 7, "an integer"
  ; "float", Otoml.TomlFloat 1.5, "a float"
  ; "boolean", Otoml.TomlBoolean true, "a boolean"
  ; ( "offset datetime"
    , Otoml.TomlOffsetDateTime "2026-01-02T03:04:05Z"
    , "an offset datetime" )
  ; ( "local datetime"
    , Otoml.TomlLocalDateTime "2026-01-02T03:04:05"
    , "a local datetime" )
  ; "local date", Otoml.TomlLocalDate "2026-01-02", "a local date"
  ; "local time", Otoml.TomlLocalTime "03:04:05", "a local time"
  ; "array", Otoml.TomlArray [ Otoml.TomlInteger 1 ], "an array"
  ; "table", Otoml.TomlTable [ "k", Otoml.TomlInteger 1 ], "a table"
  ; ( "inline table"
    , Otoml.TomlInlineTable [ "k", Otoml.TomlInteger 1 ]
    , "an inline table" )
  ; "array of tables", Otoml.TomlTableArray [ Otoml.TomlTable [] ], "an array of tables"
  ]
;;

(* Each reader takes exactly the kinds listed and refuses every other kind
   with the message a declaration author reads. *)
let test_toml_access_readers_take_only_their_kind () =
  let reader ~expects ~accepts read =
    expects, accepts, fun value -> Result.map ignore (read ~context:"ctx" value)
  in
  let readers =
    [ reader ~expects:"a string" ~accepts:[ "string" ] Toml_access.as_string
    ; reader ~expects:"a string" ~accepts:[ "string" ] Toml_access.as_non_empty_string
    ; reader ~expects:"a boolean" ~accepts:[ "boolean" ] Toml_access.as_bool
    ; reader ~expects:"an integer" ~accepts:[ "integer" ] Toml_access.as_int
    ; reader ~expects:"a float" ~accepts:[ "float" ] Toml_access.as_float
    ; reader
        ~expects:"a table"
        ~accepts:[ "table"; "inline table" ]
        Toml_access.as_table_pairs
    ; reader
        ~expects:"an array of tables"
        ~accepts:[ "array of tables" ]
        Toml_access.as_table_array
    ]
  in
  List.iter
    (fun (expects, accepts, read) ->
       List.iter
         (fun (kind, value, phrase) ->
            let expected =
              if List.mem kind accepts
              then Ok ()
              else Error (Printf.sprintf "ctx must be %s, got %s" expects phrase)
            in
            check
              (result unit string)
              (Printf.sprintf "%s read as %s" kind expects)
              expected
              (read value))
         toml_kinds)
    readers
;;

let test_toml_access_returns_the_value () =
  let context = "ctx" in
  check (result string string) "string" (Ok "s")
    (Toml_access.as_string ~context (Otoml.TomlString "s"));
  check (result bool string) "boolean" (Ok true)
    (Toml_access.as_bool ~context (Otoml.TomlBoolean true));
  check (result int string) "integer" (Ok 7)
    (Toml_access.as_int ~context (Otoml.TomlInteger 7));
  check (result (float 0.0) string) "float" (Ok 1.5)
    (Toml_access.as_float ~context (Otoml.TomlFloat 1.5));
  let members = [ "b", Otoml.TomlInteger 1; "a", Otoml.TomlInteger 2 ] in
  check (result (list string) string) "table members keep document order"
    (Ok [ "b"; "a" ])
    (Result.map (List.map fst) (Toml_access.as_table_pairs ~context (Otoml.TomlTable members)));
  check (result (list string) string) "inline table members keep document order"
    (Ok [ "b"; "a" ])
    (Result.map
       (List.map fst)
       (Toml_access.as_table_pairs ~context (Otoml.TomlInlineTable members)));
  check (result int string) "array of tables"
    (Ok 2)
    (Result.map List.length
       (Toml_access.as_table_array ~context
          (Otoml.TomlTableArray [ Otoml.TomlTable []; Otoml.TomlTable [] ])))
;;

let test_toml_access_refuses_blank_strings () =
  check (result string string) "blank text"
    (Error "ctx must not be empty")
    (Toml_access.as_non_empty_string ~context:"ctx" (Otoml.TomlString "  "));
  check (result string string) "padded text is returned as written"
    (Ok " a ")
    (Toml_access.as_non_empty_string ~context:"ctx" (Otoml.TomlString " a "))
;;

let test_toml_access_lists_name_the_failing_element () =
  let strings items = Otoml.TomlArray (List.map (fun s -> Otoml.TomlString s) items) in
  check (result (list string) string) "strings"
    (Ok [ "a"; "b" ])
    (Toml_access.as_string_list ~context:"ctx" (strings [ "a"; "b" ]));
  check (result (list string) string) "second element is not a string"
    (Error "ctx[1] must be a string, got an integer")
    (Toml_access.as_string_list
       ~context:"ctx"
       (Otoml.TomlArray [ Otoml.TomlString "a"; Otoml.TomlInteger 2 ]));
  check (result (list string) string) "not an array"
    (Error "ctx must be an array of strings, got a table")
    (Toml_access.as_string_list ~context:"ctx" (Otoml.TomlTable []));
  check (result (list int) string) "integers"
    (Ok [ 1; 2 ])
    (Toml_access.as_int_list
       ~context:"ctx"
       (Otoml.TomlArray [ Otoml.TomlInteger 1; Otoml.TomlInteger 2 ]));
  check (result (list int) string) "second element is not an integer"
    (Error "ctx[1] must be an integer, got a string")
    (Toml_access.as_int_list
       ~context:"ctx"
       (Otoml.TomlArray [ Otoml.TomlInteger 1; Otoml.TomlString "x" ]));
  check (result (list int) string) "not an array"
    (Error "ctx must be an array of integers, got a string")
    (Toml_access.as_int_list ~context:"ctx" (Otoml.TomlString "x"))
;;

let () =
  run "tool_definition_toml"
    [ ( "load"
      , [ test_case "full-feature TOML round-trips byte-identically" `Quick
            test_full_feature_round_trip
        ; test_case "native retention schema has disjoint literal and label policies" `Quick
            test_native_retention_union
        ; test_case "help table round-trips" `Quick test_help_table_round_trips
        ; test_case "help decode is fail-closed" `Quick
            test_help_table_is_fail_closed
        ; test_case "identity_fields round-trip" `Quick
            test_identity_fields_round_trip
        ; test_case "identity_fields decode is fail-closed" `Quick
            test_identity_fields_are_fail_closed
        ; test_case "absent identity_fields is None, not an empty list" `Quick
            test_identity_fields_absent_is_none
        ; test_case "no params yields empty properties" `Quick
            test_no_params_yields_empty_properties
        ; test_case "published JSON preserves the author's key order" `Quick
            test_key_order_is_preserved
        ; test_case "keeper_projection table yields the keeper schema" `Quick
            test_keeper_projection_round_trip
        ; test_case "keeper_projection decode is fail-closed" `Quick
            test_keeper_projection_rejections
        ; test_case
            "agent_core_projection table yields the agent-core schema"
            `Quick
            test_agent_core_projection_round_trip
        ; test_case
            "agent_core_projection decode is fail-closed"
            `Quick
            test_agent_core_projection_rejections
        ; test_case
            "an object parameter declares its own params"
            `Quick
            test_an_object_parameter_declares_its_own_params
        ; test_case
            "a nested required child lands in its parent's list"
            `Quick
            test_a_nested_required_child_lands_in_its_parents_list
        ; test_case
            "a number carries an exclusive minimum"
            `Quick
            test_a_number_carries_an_exclusive_minimum
        ; test_case
            "an exclusive minimum must be a float"
            `Quick
            test_an_exclusive_minimum_must_be_a_float
        ; test_case
            "a number carries an exclusive maximum"
            `Quick
            test_a_number_carries_an_exclusive_maximum
        ; test_case
            "an exclusive maximum needs a number"
            `Quick
            test_an_exclusive_maximum_needs_a_number
        ; test_case
            "an exclusive maximum must be a float"
            `Quick
            test_an_exclusive_maximum_must_be_a_float
        ; test_case
            "an integer param enumerates integers"
            `Quick
            test_an_integer_param_enumerates_integers
        ; test_case
            "additional properties may be a schema"
            `Quick
            test_additional_properties_may_be_a_schema
        ; test_case
            "a top level without the flag is closed"
            `Quick
            test_a_top_level_without_the_flag_is_closed
        ; test_case
            "a projection without the flag is closed"
            `Quick
            test_a_projection_without_the_flag_is_closed
        ; test_case
            "a nested object with params is closed unless it opts out"
            `Quick
            test_a_nested_object_with_params_is_closed
        ; test_case
            "a nested object without params stays unconstrained"
            `Quick
            test_a_nested_object_without_params_stays_unconstrained
        ; test_case
            "an array element follows the same rule"
            `Quick
            test_an_array_element_follows_the_same_rule
        ; test_case
            "one_of writes the negation two ways"
            `Quick
            test_one_of_writes_the_negation_two_ways
        ; test_case
            "an object bounds its property count"
            `Quick
            test_an_object_bounds_its_property_count
        ; test_case
            "property bounds are rejected off an object"
            `Quick
            test_property_bounds_are_rejected_off_an_object
        ; test_case "integer array items preserve byte bounds" `Quick test_integer_items_preserve_byte_bounds
        ; test_case "an array carries min_items" `Quick test_an_array_carries_min_items
        ; test_case
            "min_items is rejected off an array"
            `Quick
            test_min_items_is_rejected_off_an_array
        ; test_case
            "string items carry an enum"
            `Quick
            test_string_items_carry_an_enum
        ; test_case
            "object items may stay open"
            `Quick
            test_object_items_may_stay_open
        ; test_case
            "array items carry max_items and required"
            `Quick
            test_array_items_carry_max_items_and_required
        ; test_case "a string default is accepted" `Quick test_a_string_default_is_accepted
        ; test_case "unknown keys, values, and missing keys reject" `Quick
            test_rejections
        ; test_case "patterns are portable to native Ollama" `Quick
            test_patterns_must_be_provider_portable
        ; test_case "an array may require unique items" `Quick
            test_array_unique_items
        ; test_case "an array without items is refused at every depth" `Quick
            test_array_without_items_is_refused
        ] )
    ; ( "validate_embedded"
      , [ test_case "walks tools/, skips the manifest, fails closed" `Quick
            test_validate_embedded
        ; test_case "declared tool domains" `Quick test_tool_domains
        ; test_case "one read per declaration" `Quick test_one_read_per_declaration
        ; test_case "the shipped embedded tree loads" `Quick
            test_shipped_embedded_tree_loads
        ; test_case "the shipped embedded mcp surface loads" `Quick
            test_shipped_embedded_mcp_surface_loads
        ] )
    ; ( "embedded lookup"
      , [ test_case "find, load and schema agree with a direct load" `Quick
            test_embedded_lookup_matches_a_direct_load
        ; test_case "a missing definition is named and refused" `Quick
            test_a_missing_embedded_definition_is_refused
        ] )
    ; ( "title"
      , [ test_case "optional, non-empty when present" `Quick test_title_key ] )
    ; ( "toml access"
      , [ test_case "each reader takes only its kind" `Quick
            test_toml_access_readers_take_only_their_kind
        ; test_case "readers return the value" `Quick test_toml_access_returns_the_value
        ; test_case "blank strings are refused" `Quick test_toml_access_refuses_blank_strings
        ; test_case "list readers name the failing element" `Quick
            test_toml_access_lists_name_the_failing_element
        ] )
    ; ( "role"
      , [ test_case "path role is collected and kept out of the schema" `Quick
            test_role_path_collects_and_stays_out_of_schema
        ; test_case "no role declares no paths" `Quick test_role_absent_declares_no_paths
        ; test_case "unknown role value is refused" `Quick test_role_rejects_unknown_value
        ; test_case "role on a non-string param is refused" `Quick
            test_role_rejects_non_string_param
        ; test_case "role on nested or projection params is refused" `Quick
            test_role_rejects_nested_and_projection_params
        ; test_case "embedded tool_execute declares cwd" `Quick
            test_embedded_tool_execute_declares_cwd_path
        ] )
    ]
;;
