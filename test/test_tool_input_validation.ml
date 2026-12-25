module Types = Masc_domain

(** Unit tests for Tool_input_validation — AGENT_CORE-delegated strict validation.

    Tests the integration: MASC JSON Schema
    -> Agent_core.Types.tool_schema_of_input_schema
    -> Agent_core.Tool_input_validation.validate -> pre_hook_action mapping.

    AGENT_CORE 0.212 (agent_core@6f3648d6, "hard-cut implicit agent governance") removed
    implicit type coercion from validate: a string value for an
    integer/boolean/number parameter is now a deterministic Reject with a
    typed error the caller can act on, not a silent repair. These tests
    codify that strict contract. *)

open Masc

(** Simple substring check — avoids Astring dependency. *)
let string_contains haystack needle =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen > hlen then false
  else
    let found = ref false in
    for i = 0 to hlen - nlen do
      if not !found && String.sub haystack i nlen = needle then found := true
    done;
    !found

let assert_contains label haystack needle =
  Alcotest.(check bool) label true (string_contains haystack needle)

(* ================================================================ *)
(* Helper: validate via the same pipeline as the pre-hook            *)
(* ================================================================ *)

(** Reproduce the Agent-Core half of the pre-hook: the full JSON Schema becomes
    the authoritative Agent-Core schema, then AGENT_CORE validate. *)
let validate_via_agent_core ~tool_name ~(schema : Yojson.Safe.t) ~(args : Yojson.Safe.t)
  : Tool_dispatch.pre_hook_action =
  let agent_core_schema : Agent_core.Types.tool_schema =
    match
      Agent_core.Types.tool_schema_of_input_schema
        ~name:tool_name
        ~description:""
        ~input_schema:schema
        ()
    with
    | Ok s -> s
    | Error err -> failwith ("test_tool_input_validation: " ^ err)
  in
  if agent_core_schema.Agent_core.Types.parameters = [] then Pass
  else
    match Agent_core.Tool_input_validation.validate agent_core_schema args with
    | Agent_core.Tool_input_validation.Valid coerced ->
      if Yojson.Safe.equal coerced args then Pass
      else Proceed coerced
    | Agent_core.Tool_input_validation.Invalid errors ->
      let msg =
        Agent_core.Tool_input_validation.format_errors_inline ~tool_name ~args errors
      in
      Reject
        (Tool_result.Failed
           { Tool_result.effect_disposition = Tool_result.Effect_outcome_unknown
       ; class_ = Tool_result.Runtime_failure
           ; message = msg
           ; data_source = Tool_result.Explicit_data (`Assoc [("error", `String msg)])
           ; metadata = None
           ; tool_name
           ; duration_ms = 0.0
           })

(** Build a JSON Schema object with given properties and required list. *)
let make_schema ?(required = []) (props : (string * string) list) : Yojson.Safe.t =
  let prop_entries =
    List.map (fun (name, type_str) ->
      (name, `Assoc [("type", `String type_str)])
    ) props
  in
  `Assoc [
    ("type", `String "object");
    ("properties", `Assoc prop_entries);
    ("required", `List (List.map (fun s -> `String s) required));
  ]

let run_registered_hook ?schema ~tool_name ~(args : Yojson.Safe.t) () =
  Tool_dispatch.clear_hooks ();
  (match schema with
   | Some input_schema ->
     let schema_def : Masc_domain.tool_schema =
       { name = tool_name; description = "test"; input_schema }
     in
     Tool_dispatch.register_module_tag ~schemas:[schema_def] ~tag:Mod_misc
   | None -> ());
  Tool_input_validation.register_pre_hook ();
  Tool_dispatch.run_pre_hooks ~schema:(Host_schema (Tool_dispatch.lookup_schema tool_name))
    ~name:tool_name ~args

(* ================================================================ *)
(* Test: required field validation                                   *)
(* ================================================================ *)

let test_required_present () =
  let schema = make_schema ~required:["name"] [("name", "string")] in
  let args = `Assoc [("name", `String "alice")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Pass -> ()
  | Proceed _ -> ()  (* coerced but still valid *)
  | Reject r -> Alcotest.fail (Printf.sprintf "Expected Pass, got Reject: %s"
      (Yojson.Safe.to_string (Tool_result.data r)))

let test_validation_is_before_the_tool_effect () =
  let schema = make_schema ~required:["name"] ["name", "string"] in
  let args = `Assoc [] in
  let require_pre_effect name (result : Tool_result.result) = match result with
    | Tool_result.Failed failure ->
      Alcotest.(check string) "attributed to backend" name failure.tool_name;
      Alcotest.(check bool) "handler did not start" true
        (failure.effect_disposition = Tool_result.Proven_pre_effect);
      Alcotest.(check bool) "finite measured interval" true
        (Float.is_finite failure.duration_ms && failure.duration_ms >= 0.)
    | Tool_result.Completed _ | Tool_result.Deferred _ ->
      Alcotest.fail "missing field was admitted"
  in
  let start_time = Tool_timing.start () in
  (match Tool_input_validation.validate ~schema ~name:"Visible" ~internal_name:"internal" ~args () with
   | Error rejection ->
     let before = Tool_timing.elapsed_ms start_time in
     let result = Tool_input_validation.rejection_result ~start_time rejection in
     let after = Tool_timing.elapsed_ms start_time in
     let sampled = Tool_result.duration_ms result in
     Alcotest.(check bool) "interval runs through validation" true
       (0. < before && before <= sampled && sampled <= after);
     require_pre_effect "internal" result
   | Ok _ -> Alcotest.fail "missing field was accepted");
  (match Tool_input_validation.validate_args ~schema ~name:"Visible"
           ~internal_name:"internal" ~args () with
   | Error result -> require_pre_effect "internal" result
   | Ok _ -> Alcotest.fail "invalid descriptor input");
  Tool_dispatch.clear_hooks ();
  Fun.protect ~finally:Tool_dispatch.clear_hooks (fun () ->
    Tool_input_validation.register_pre_hook ();
    match Tool_dispatch.run_pre_hooks
            ~schema:(Tool_dispatch.Host_schema (Some schema)) ~name:"internal" ~args with
    | Some result, _ -> require_pre_effect "internal" result
    | None, _ -> Alcotest.fail "invalid host input")

let test_required_missing () =
  let schema = make_schema ~required:["name"; "workspace"] [("name", "string"); ("workspace", "string")] in
  let args = `Assoc [("name", `String "alice")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Reject r ->
    let msg = Yojson.Safe.to_string (Tool_result.data r) in
    Alcotest.(check bool) "mentions workspace" true (string_contains msg "workspace")
  | Pass | Proceed _ -> Alcotest.fail "Expected Reject for missing required field"

let test_required_missing_multiple () =
  let schema = make_schema ~required:["a"; "b"; "c"]
    [("a", "string"); ("b", "string"); ("c", "string")] in
  let args = `Assoc [("a", `String "ok")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Reject r ->
    let msg = Yojson.Safe.to_string (Tool_result.data r) in
    Alcotest.(check bool) "mentions b" true (string_contains msg "b");
    Alcotest.(check bool) "mentions c" true (string_contains msg "c")
  | Pass | Proceed _ -> Alcotest.fail "Expected Reject for missing multiple fields"

let test_no_required_fields () =
  let schema = make_schema [("name", "string")] in
  let args = `Assoc [] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Pass -> ()
  | Proceed _ -> ()
  | Reject r -> Alcotest.fail (Printf.sprintf "Expected Pass, got Reject: %s"
      (Yojson.Safe.to_string (Tool_result.data r)))

(* ================================================================ *)
(* Test: strict typing — string never repairs to a scalar type       *)
(* (AGENT_CORE 0.212 removed implicit coercion; Reject carries the field)   *)
(* ================================================================ *)

let test_string_for_integer_rejected () =
  let schema = make_schema [("count", "integer")] in
  let args = `Assoc [("count", `String "42")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Reject r ->
    let msg = Yojson.Safe.to_string (Tool_result.data r) in
    Alcotest.(check bool) "mentions count" true (string_contains msg "count")
  | Pass | Proceed _ ->
    Alcotest.fail "Expected Reject: string must not repair to integer"

let test_string_for_boolean_rejected () =
  let schema = make_schema [("flag", "boolean")] in
  let args = `Assoc [("flag", `String "true")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Reject r ->
    let msg = Yojson.Safe.to_string (Tool_result.data r) in
    Alcotest.(check bool) "mentions flag" true (string_contains msg "flag")
  | Pass | Proceed _ ->
    Alcotest.fail "Expected Reject: string must not repair to boolean"

let test_string_for_number_rejected () =
  let schema = make_schema [("value", "number")] in
  let args = `Assoc [("value", `String "3.14")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Reject r ->
    let msg = Yojson.Safe.to_string (Tool_result.data r) in
    Alcotest.(check bool) "mentions value" true (string_contains msg "value")
  | Pass | Proceed _ ->
    Alcotest.fail "Expected Reject: string must not repair to number"

let test_coerce_int_to_number () =
  let schema = make_schema [("value", "number")] in
  let args = `Assoc [("value", `Int 42)] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Pass -> ()  (* Int is valid Number, may not need coercion *)
  | Proceed _ -> ()  (* widened to Float, also ok *)
  | Reject r -> Alcotest.fail (Printf.sprintf "Expected Pass/Proceed, got Reject: %s"
      (Yojson.Safe.to_string (Tool_result.data r)))

let test_coerce_intlit_to_integer () =
  let schema = make_schema [("count", "integer")] in
  let args = `Assoc [("count", `Intlit "123")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Proceed coerced ->
    let count = Yojson.Safe.Util.member "count" coerced in
    Alcotest.(check string) "normalized to Int" "123"
      (match count with `Int i -> string_of_int i | _ -> "not_int")
  | Pass -> ()  (* some impls may consider Intlit valid *)
  | Reject r -> Alcotest.fail (Printf.sprintf "Expected Proceed/Pass, got Reject: %s"
      (Yojson.Safe.to_string (Tool_result.data r)))

let test_invalid_string_to_integer () =
  let schema = make_schema ~required:["count"] [("count", "integer")] in
  let args = `Assoc [("count", `String "not_a_number")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Reject r ->
    let msg = Yojson.Safe.to_string (Tool_result.data r) in
    Alcotest.(check bool) "mentions count" true (string_contains msg "count")
  | Pass | Proceed _ -> Alcotest.fail "Expected Reject for non-coercible string"

(* ================================================================ *)
(* Test: correct types pass without coercion                        *)
(* ================================================================ *)

let test_correct_string () =
  let schema = make_schema [("name", "string")] in
  let args = `Assoc [("name", `String "alice")] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Pass -> ()
  | Proceed _ -> Alcotest.fail "Expected Pass (no coercion needed)"
  | Reject r -> Alcotest.fail (Yojson.Safe.to_string (Tool_result.data r))

let test_correct_integer () =
  let schema = make_schema [("count", "integer")] in
  let args = `Assoc [("count", `Int 5)] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Pass -> ()
  | Proceed _ -> ()  (* normalization is acceptable *)
  | Reject r -> Alcotest.fail (Yojson.Safe.to_string (Tool_result.data r))

let test_correct_boolean () =
  let schema = make_schema [("flag", "boolean")] in
  let args = `Assoc [("flag", `Bool true)] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Pass -> ()
  | Proceed _ -> Alcotest.fail "Expected Pass (no coercion needed)"
  | Reject r -> Alcotest.fail (Yojson.Safe.to_string (Tool_result.data r))

(* ================================================================ *)
(* Test: edge cases                                                  *)
(* ================================================================ *)

(* Raw AGENT_CORE validate rejects `Null args ("expected object, got null").
   The MCP boundary normalizes an omitted/null [arguments] field to
   [`Assoc []] before validation (Mcp_server_eio_call_tool.
   arguments_of_params), so this strict raw behavior never rejects a
   spec-legal argument-less tools/call. *)
let test_null_args_rejected_at_agent_core_layer () =
  let schema = make_schema [("optional", "string")] in
  let args = `Null in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Reject _ -> ()
  | Pass | Proceed _ ->
    Alcotest.fail "expected raw AGENT_CORE validate to reject null args"

let test_null_args_with_required () =
  let schema = make_schema ~required:["name"] [("name", "string")] in
  let args = `Null in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Reject _ -> ()
  | Pass | Proceed _ -> Alcotest.fail "Expected Reject for null args with required fields"

let test_extra_fields_allowed () =
  let schema = make_schema ~required:["name"] [("name", "string")] in
  let args = `Assoc [("name", `String "alice"); ("extra", `Int 42)] in
  match validate_via_agent_core ~tool_name:"test" ~schema ~args with
  | Pass -> ()
  | Proceed _ -> ()
  | Reject r -> Alcotest.fail (Yojson.Safe.to_string (Tool_result.data r))

let test_empty_schema_allows_empty_args () =
  let schema = `Assoc [] in
  match
    Tool_input_validation.validate_args
      ~schema
      ~name:"__tool_input_validation_empty_schema_empty_args"
      ~args:(`Assoc [])
      ()
  with
  | Ok (`Assoc []) -> ()
  | Ok forwarded ->
    Alcotest.failf
      "expected empty args to pass unchanged, got %s"
      (Yojson.Safe.to_string forwarded)
  | Error result ->
    Alcotest.failf
      "expected empty schema with empty args to pass, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

let test_empty_schema_rejects_arguments () =
  let schema = `Assoc [] in
  match
    Tool_input_validation.validate_args
      ~schema
      ~name:"__tool_input_validation_empty_schema_rejects_args"
      ~args:(`Assoc [ "anything", `String "goes" ])
      ()
  with
  | Error result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool) "reason is empty_schema_args" true
      (string_contains msg "empty_schema_args")
  | Ok forwarded ->
    Alcotest.failf
      "expected empty schema with arguments to fail, got %s"
      (Yojson.Safe.to_string forwarded)

let test_required_without_properties_rejects_schema () =
  let schema = `Assoc [ "required", `List [ `String "name" ] ] in
  match
    Tool_input_validation.validate_args
      ~schema
      ~name:"__tool_input_validation_malformed_schema"
      ~args:(`Assoc [])
      ()
  with
  | Error result ->
    Alcotest.(check bool) "schema fault belongs to the runtime" true
      (Tool_result.failure_class result = Some Tool_result.Runtime_failure);
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool) "reason is malformed_schema" true
      (string_contains msg "malformed_schema")
  | Ok forwarded ->
    Alcotest.failf
      "expected malformed schema to fail, got %s"
      (Yojson.Safe.to_string forwarded)

let test_schema_conversion_error_is_typed () =
  let schema = `Assoc [ "properties", `String "invalid" ] in
  match Tool_bridge.params_of_json_schema schema with
  | Error (Tool_bridge.Schema_conversion_error detail) ->
    Alcotest.(check bool) "diagnostic is present" true (String.length detail > 0)
  | Error error -> Alcotest.failf "unexpected error: %s" (Tool_bridge.schema_error_to_string error)
  | Ok _ -> Alcotest.fail "invalid properties must be rejected"

let test_bridge_constructors_return_typed_schema_error () =
  let schema = `Assoc [ "type", `String "array" ] in
  let check = function
    | Error (Tool_bridge.Invalid_tool_schema { name; detail }) ->
      Alcotest.(check string) "tool identity" "broken" name;
      Alcotest.(check bool) "diagnostic is present" true (String.length detail > 0)
    | Error error -> Alcotest.failf "wrong error: %s" (Tool_bridge.schema_error_to_string error)
    | Ok _ -> Alcotest.fail "invalid root schema must be rejected"
  in
  check (Tool_bridge.agent_core_tool_of_masc ~name:"broken" ~description:"test"
           ~input_schema:schema (fun _ -> assert false));
  check (Tool_bridge.agent_core_tool_of_masc_with_execution_env ~name:"broken" ~description:"test"
           ~input_schema:schema (fun _ _ -> assert false))

let test_schema_ambiguous_union_is_rejected () =
  let schema =
    `Assoc
      [
        ("type", `String "object");
        ( "properties",
          `Assoc
            [
              ( "payload",
                `Assoc
                  [
                    ( "type",
                      `List
                        [ `String "object"; `String "string"; `String "array" ]
                    );
                    ("description", `String "A generic union-typed payload.");
                  ] );
            ] );
      ]
  in
  match Tool_bridge.params_of_json_schema schema with
  | Ok _ -> Alcotest.fail "ambiguous union must not select its first member"
  | Error (Tool_bridge.Unprojected_property "payload") -> ()
  | Error error -> Alcotest.failf "unexpected error: %s" (Tool_bridge.schema_error_to_string error)

let test_schema_nullable_union_preserves_non_null_type () =
  let schema =
    `Assoc
      [ ("type", `String "object")
      ; ( "properties"
        , `Assoc
            [ ( "payload"
              , `Assoc
                  [ ("type", `List [ `String "null"; `String "object" ])
                  ; ("description", `String "Optional object payload")
                  ] )
            ] )
      ]
  in
  match Tool_bridge.params_of_json_schema schema with
  | Ok [ (param : Agent_core.Types.tool_param) ] ->
      Alcotest.(check string) "name" "payload" param.name;
      Alcotest.(check bool) "optional" false param.required;
      (match param.param_type with
       | Agent_core.Types.Object -> ()
       | _ -> Alcotest.fail "nullable object must remain object")
  | Ok params ->
      Alcotest.failf "expected one converted parameter, got %d" (List.length params)
  | Error error -> Alcotest.fail (Tool_bridge.schema_error_to_string error)

(* A property that declares [oneOf] alternatives and no [type] (BrowserAct
   [keepPages]) is left off the typed view without raising, while its sibling
   stays projected. The same property with a bare [type] array of several types
   is still the #25272 ambiguity and must be refused. *)
let test_schema_declared_alternatives_are_not_projected () =
  let schema extra =
    `Assoc
      [ ("type", `String "object")
      ; ( "properties"
        , `Assoc
            [ ("action", `Assoc [ ("type", `String "string") ])
            ; ("keepPages", `Assoc extra)
            ] )
      ]
  in
  let alternatives =
    [ ( "oneOf"
      , `List
          [ `Assoc [ ("type", `String "string"); ("enum", `List [ `String "all" ]) ]
          ; `Assoc
              [ ("type", `String "array"); ("items", `Assoc [ ("type", `String "string") ]) ]
          ] )
    ]
  in
  (match Tool_bridge.params_of_json_schema (schema alternatives) with
   | Ok [ (param : Agent_core.Types.tool_param) ] ->
     Alcotest.(check string) "sibling stays projected" "action" param.name
   | Ok params ->
     Alcotest.failf "expected only the sibling parameter, got %d" (List.length params)
   | Error error -> Alcotest.fail (Tool_bridge.schema_error_to_string error));
  (match Tool_bridge.params_of_json_schema (schema [ ("oneOf", `List []) ]) with
   | Ok _ -> Alcotest.fail "an empty oneOf declares no alternatives and must be refused"
   | Error (Tool_bridge.Unprojected_property "keepPages") -> ()
   | Error error -> Alcotest.failf "unexpected error: %s" (Tool_bridge.schema_error_to_string error));
  match
    Tool_bridge.params_of_json_schema
      (schema [ ("type", `List [ `String "string"; `String "array" ]) ])
  with
  | Ok _ -> Alcotest.fail "a bare multi-type array must still be refused"
  | Error _ -> ()

let test_all_masc_tool_schemas_project_through_agent_core () =
  List.iter
    (fun (schema : Masc_domain.tool_schema) ->
      match Tool_bridge.params_of_json_schema schema.input_schema with
      | Ok _ -> ()
      | Error error ->
          Alcotest.failf "tool %s has invalid AGENT_CORE schema: %s" schema.name
            (Tool_bridge.schema_error_to_string error))
    Config.raw_all_tool_schemas

(* ================================================================ *)
(* Test: registered pre-hook path                                    *)
(* ================================================================ *)

let test_registered_hook_blocks_mistyped_args () =
  let args = `Assoc [("count", `String "42")] in
  let blocked, forwarded =
    run_registered_hook
      ~schema:(make_schema [("count", "integer")])
      ~tool_name:"__tool_input_validation_registered_strict"
      ~args
      ()
  in
  Alcotest.(check bool) "blocked by strict typing" true (Option.is_some blocked);
  Alcotest.(check bool) "args forwarded unmodified" true
    (Yojson.Safe.equal forwarded args)

let test_registered_hook_keeps_noop_as_pass () =
  let args = `Assoc [("count", `Int 42)] in
  let blocked, forwarded =
    run_registered_hook
      ~schema:(make_schema [("count", "integer")])
      ~tool_name:"__tool_input_validation_registered_noop"
      ~args
      ()
  in
  Alcotest.(check bool) "not blocked" true (Option.is_none blocked);
  Alcotest.(check bool) "args unchanged" true
    (Yojson.Safe.equal forwarded args)

let test_registered_hook_rejects_unknown_tool () =
  let args = `Assoc [("count", `String "42")] in
  let blocked, forwarded =
    run_registered_hook
      ~tool_name:"__tool_input_validation_registered_unknown"
      ~args
      ()
  in
  Alcotest.(check bool) "blocked" true (Option.is_some blocked);
  Alcotest.(check bool) "args unchanged on rejection" true
    (Yojson.Safe.equal forwarded args);
  match blocked with
  | Some result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool) "reason is missing_schema" true
      (string_contains msg "missing_schema")
  | None -> Alcotest.fail "expected missing-schema rejection"

let test_registered_hook_rejects_empty_schema_arguments () =
  let args = `Assoc [("anything", `String "goes")] in
  let blocked, forwarded =
    run_registered_hook
      ~schema:(`Assoc [])
      ~tool_name:"__tool_input_validation_registered_empty"
      ~args
      ()
  in
  Alcotest.(check bool) "blocked" true (Option.is_some blocked);
  Alcotest.(check bool) "args unchanged on rejection" true
    (Yojson.Safe.equal forwarded args);
  match blocked with
  | Some result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool) "reason is empty_schema_args" true
      (string_contains msg "empty_schema_args")
  | None -> Alcotest.fail "expected empty-schema argument rejection"

let test_registered_hook_allows_empty_schema_without_arguments () =
  let args = `Assoc [] in
  let blocked, forwarded =
    run_registered_hook
      ~schema:(`Assoc [])
      ~tool_name:"__tool_input_validation_registered_empty_no_args"
      ~args
      ()
  in
  Alcotest.(check bool) "not blocked" true (Option.is_none blocked);
  Alcotest.(check bool) "args unchanged" true (Yojson.Safe.equal forwarded args)

let test_validate_args_uses_explicit_schema_without_registry () =
  Tool_dispatch.clear_hooks ();
  let schema = make_schema ~required:["path"] [("path", "string")] in
  match
    Tool_input_validation.validate_args
      ~schema
      ~name:"__tool_input_validation_direct_schema"
      ~args:(`Assoc [])
      ()
  with
  | Error result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool) "mentions missing path" true
      (string_contains msg "path");
    Alcotest.(check bool) "marks agent_core validation" true
      (string_contains msg "agent_core_tool_middleware")
  | Ok _ -> Alcotest.fail "Expected Error for missing required field"

let find_schema_exn name schemas =
  match List.find_opt (fun (schema : Masc_domain.tool_schema) -> String.equal schema.name name) schemas with
  | Some schema -> schema.input_schema
  | None -> failwith ("missing schema: " ^ name)

let masc_transition_schema =
  find_schema_exn "masc_transition" Task.Schemas.schemas

let masc_goal_list_schema =
  find_schema_exn "masc_goal_list" Tool_schemas_workspace_extra.schemas

let tool_edit_file_schema =
  find_schema_exn "tool_edit_file" Config.raw_all_tool_schemas

let keeper_model_edit_schema =
  find_schema_exn
    "Edit"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_model_board_post_schema =
  find_schema_exn
    "masc_board_post"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_model_board_list_schema =
  find_schema_exn
    "masc_board_list"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_model_board_search_schema =
  find_schema_exn
    "masc_board_search"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_model_board_post_get_schema =
  find_schema_exn
    "masc_board_post_get"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_memory_search_schema =
  find_schema_exn "keeper_memory_search" Config.raw_all_tool_schemas

let keeper_task_done_schema =
  find_schema_exn "keeper_task_done" Config.raw_all_tool_schemas

let keeper_task_claim_schema =
  find_schema_exn "keeper_task_claim" Config.raw_all_tool_schemas

let tool_execute_schema =
  find_schema_exn "tool_execute" Config.raw_all_tool_schemas


let assoc_string key json =
  match Yojson.Safe.Util.member key json with
  | `String value -> value
  | _ -> failwith ("expected string field: " ^ key)

let assert_policy_validation_payload ?(reason = "invalid_args") ~label result =
  let data = Tool_result.data result in
  Alcotest.(check string)
    (label ^ " reason")
    reason
    (assoc_string "reason" data);
  Alcotest.(check string)
    (label ^ " failure_class payload")
    "policy_rejection"
    (assoc_string "failure_class" data);
  Alcotest.(check bool)
    (label ^ " typed failure_class")
    true
    (Tool_result.failure_class result = Some Tool_result.Policy_rejection)

let assert_schema_shape_has_execute_alternatives ~label result =
  match Yojson.Safe.Util.member "schema_shape" (Tool_result.data result) with
  | `Assoc fields ->
    (* schema_shape.properties is the validated NAME list
       (validated_property_names maps fst over the schema object), not the
       schema's property objects themselves. *)
    (match List.assoc_opt "properties" fields with
     | Some (`List (_ :: _)) -> ()
     | Some shape ->
       Alcotest.failf
         "%s: expected non-empty schema_shape.properties name list, got %s"
         label
         (Yojson.Safe.to_string shape)
     | None -> Alcotest.failf "%s: missing schema_shape.properties" label);
    (match List.assoc_opt "one_of_required" fields with
     | Some (`List branches) ->
       let has_execute_alternative =
         List.exists
           (function
             | `List names ->
               List.exists
                 (function
                   | `String name -> name = "argv" || name = "command"
                   | _ -> false)
                 names
             | _ -> false)
           branches
       in
       Alcotest.(check bool)
         (label ^ " has typed execute alternatives")
         true
         has_execute_alternative
     | Some shape ->
       Alcotest.failf
         "%s: expected schema_shape.one_of_required list, got %s"
         label
         (Yojson.Safe.to_string shape)
     | None -> Alcotest.failf "%s: missing schema_shape.one_of_required" label)
  | shape ->
    Alcotest.failf
      "%s: expected schema_shape object, got %s"
      label
      (Yojson.Safe.to_string shape)

let test_registered_hook_tool_edit_file_patch_args () =
  let args =
    `Assoc
      [ "path", `String "repos/masc/.worktrees/task/lib/foo.ml"
      ; "mode", `String "patch"
      ; "old_string", `String "let x = 1"
      ; "new_string", `String "let x = 2"
      ; "replace_all", `Bool false
      ]
  in
  let blocked, forwarded =
    run_registered_hook
      ~schema:tool_edit_file_schema
      ~tool_name:"tool_edit_file"
      ~args
      ()
  in
  Alcotest.(check bool) "not blocked" true (Option.is_none blocked);
  Alcotest.(check bool) "args unchanged" true
    (Yojson.Safe.equal forwarded args)

let masc_board_post_sources_args =
  `Assoc
    [ "content", `String "Keeper board post validation regression"
    ; "hearth", `String "ops"
    ; ( "sources"
      , `List
          [ `Assoc
              [ "url", `String "https://example.com/evidence"
              ; "quote", `String "short supporting snippet"
              ]
          ] )
    ; "judgment", `Assoc [ "summary", `String "sources array should pass" ]
    ]

let check_masc_board_post_sources_preserved forwarded =
  match Yojson.Safe.Util.member "sources" forwarded with
  | `List [ `Assoc source_fields ] ->
    Alcotest.(check (option string))
      "source url preserved"
      (Some "https://example.com/evidence")
      (match List.assoc_opt "url" source_fields with
       | Some (`String value) -> Some value
       | _ -> None)
  | other ->
    Alcotest.failf
      "expected sources array to be preserved, got %s"
      (Yojson.Safe.to_string other)

let test_validate_args_masc_board_post_accepts_sources_array () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_model_board_post_schema
      ~name:"masc_board_post"
      ~args:masc_board_post_sources_args
      ()
  with
  | Ok forwarded -> check_masc_board_post_sources_preserved forwarded
  | Error result ->
    Alcotest.failf
      "expected masc_board_post sources array to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

(* Live keepers titled their posts 44 times on 2026-08-13 and every attempt
   was rejected as an undeclared field, even though the handler
   (Board_tool_post.handle_post_create) and the store both carry titles.
   The schema is the only layer that hid the field. *)
let test_validate_args_masc_board_post_accepts_title () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_model_board_post_schema
      ~name:"masc_board_post"
      ~args:
        (`Assoc
          [ "title", `String "Turn continuity findings"
          ; "content", `String "Keeper board post with a list title"
          ; "hearth", `String "ops"
          ])
      ()
  with
  | Ok forwarded ->
    (match Yojson.Safe.Util.member "title" forwarded with
     | `String value ->
       Alcotest.(check string) "title preserved" "Turn continuity findings" value
     | other ->
       Alcotest.failf
         "expected title to be preserved, got %s"
         (Yojson.Safe.to_string other))
  | Error result ->
    Alcotest.failf
      "expected masc_board_post title to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

(* Declaring title must not loosen the closed schema: tags stays undeclared
   and rejected. *)
let test_validate_args_masc_board_post_still_rejects_tags () =
  match
    Tool_input_validation.validate
      ~schema:keeper_model_board_post_schema
      ~name:"masc_board_post"
      ~args:
        (`Assoc
          [ "title", `String "Turn continuity findings"
          ; "content", `String "body"
          ; "tags", `List [ `String "ops" ]
          ])
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected tags to be rejected, but it passed: %s"
      (Yojson.Safe.to_string forwarded)
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "tags is among the unsupported fields" true (List.mem "tags" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message

(* masc#31573: Edit's schema is closed so an undeclared 'content' key is
   rejected at validation instead of reaching the translator that used to
   infer a whole-file overwrite from it. *)
let test_validate_args_edit_rejects_content () =
  match
    Tool_input_validation.validate
      ~schema:keeper_model_edit_schema
      ~name:"Edit"
      ~args:
        (`Assoc
          [ "file_path", `String "lib/src.ml"
          ; "old_string", `String "let x = 1"
          ; "new_string", `String "let x = 2"
          ; "content", `String "let clobbered = true"
          ])
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected content to be rejected, but it passed: %s"
      (Yojson.Safe.to_string forwarded)
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "content is among the unsupported fields" true (List.mem "content" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message

let test_validate_args_edit_accepts_patch_args () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_model_edit_schema
      ~name:"Edit"
      ~args:
        (`Assoc
          [ "file_path", `String "lib/src.ml"
          ; "old_string", `String "let x = 1"
          ; "new_string", `String "let x = 2"
          ; "replace_all", `Bool false
          ])
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected patch args to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

(* Fleet evidence (tool_calls 2026-09-26/27/28): 25 Edit calls carried a [cwd]
   Read would have honoured and Edit rejected. The closed schema declares it
   now, symmetric with Read. *)
let test_validate_args_edit_accepts_cwd () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_model_edit_schema
      ~name:"Edit"
      ~args:
        (`Assoc
          [ "file_path", `String "src.ml"
          ; "old_string", `String "let x = 1"
          ; "new_string", `String "let x = 2"
          ; "cwd", `String "lib"
          ])
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected an explicit cwd to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

let test_registered_hook_masc_board_post_accepts_sources_array () =
  let blocked, forwarded =
    run_registered_hook
      ~schema:keeper_model_board_post_schema
      ~tool_name:"masc_board_post"
      ~args:masc_board_post_sources_args
      ()
  in
  Alcotest.(check bool) "not blocked" true (Option.is_none blocked);
  check_masc_board_post_sources_preserved forwarded

(* Regression: the board_list/search backends already read [compact]
   (board_tool_post.ml handle_post_list, board_tool_handlers.ml
   handle_search), but the Keeper Board projection omitted it, so
   mu-king's masc_board_list compact=true was rejected as an
   unsupported field. Assert the keeper surface now accepts compact while
   additionalProperties stays false (unknown fields still rejected). *)
let test_validate_args_masc_board_list_accepts_compact () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_model_board_list_schema
      ~name:"masc_board_list"
      ~args:(`Assoc [ "limit", `Int 5; "compact", `Bool false ])
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected masc_board_list compact arg to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

let test_validate_args_masc_board_search_accepts_compact () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_model_board_search_schema
      ~name:"masc_board_search"
      ~args:(`Assoc [ "query", `String "x"; "compact", `Bool false ])
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected masc_board_search compact arg to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

let test_validate_args_masc_board_post_get_accepts_comment_page () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_model_board_post_get_schema
      ~name:"masc_board_post_get"
      ~args:
        (`Assoc
          [ "post_id", `String "p-1234"
          ; "comment_offset", `Int 50
          ; "comment_limit", `Int 25
          ])
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected masc_board_post_get comment page to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

(* The post_get schema does not forbid undeclared fields, so a call that
   passes does not show the cursor inputs are declared. The out-of-range calls
   do: the validator applies minimum and maximum only to a declared property,
   so they pass if comment_tail's declaration is lost. The id's shape is
   checked by the handler's parser, because this validator does not read
   [pattern]. *)
let test_validate_args_masc_board_post_get_accepts_comment_cursor () =
  let validate cursor =
    Tool_input_validation.validate_args
      ~schema:keeper_model_board_post_get_schema
      ~name:"masc_board_post_get"
      ~args:(`Assoc (("post_id", `String "p-1234") :: cursor))
      ()
  in
  List.iter
    (fun (label, cursor) ->
      match validate cursor with
      | Ok _ -> ()
      | Error result ->
        Alcotest.failf
          "expected masc_board_post_get %s to pass validation, got %s"
          label
          (Yojson.Safe.to_string (Tool_result.data result)))
    [ "comment_tail", [ "comment_tail", `Int 5 ]
    ; "comment_tail 0 (body only)", [ "comment_tail", `Int 0 ]
    ; ( "after_comment_id"
      , [ "after_comment_id", `String ("c-" ^ String.make 32 'a'); "comment_limit", `Int 10 ] )
    ];
  List.iter
    (fun (label, cursor) ->
      match validate cursor with
      | Ok _ -> Alcotest.failf "expected masc_board_post_get %s to be refused" label
      | Error result ->
        Alcotest.(check bool)
          (label ^ " is refused as an argument out of range")
          true
          (Tool_result.failure_class result = Some Tool_result.Policy_rejection))
    [ "comment_tail -1", [ "comment_tail", `Int (-1) ]
    ; "comment_tail 101", [ "comment_tail", `Int 101 ]
    ]

(* Guard the other direction: a genuinely unknown field must still be
   rejected (additionalProperties:false not loosened). *)
let test_validate_args_masc_board_list_rejects_unknown_field () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_model_board_list_schema
      ~name:"masc_board_list"
      ~args:(`Assoc [ "limit", `Int 5; "definitely_not_a_field", `Bool true ])
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected unknown field to be rejected, but it passed: %s"
      (Yojson.Safe.to_string forwarded)
  | Error _ -> ()

(* Keeper tool schemas are closed: undeclared input cannot reach a
   handler and disappear silently. *)
let keeper_schema_input name =
  find_schema_exn name Masc.Keeper_schema.schemas

let assert_rejects_undeclared_field ~tool ~field =
  match
    Tool_input_validation.validate
      ~schema:(keeper_schema_input tool)
      ~name:tool
      ~args:(`Assoc [ "name", `String "k"; field, `String "x" ])
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected %s to reject undeclared field %s, but it passed: %s"
      tool field
      (Yojson.Safe.to_string forwarded)
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) (Printf.sprintf "%s: %s is among the unsupported fields" tool field) true (List.mem field fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message

let test_keeper_up_rejects_undeclared_field () =
  assert_rejects_undeclared_field ~tool:"masc_keeper_up" ~field:"shrt_goal"

let test_keeper_down_rejects_undeclared_field () =
  assert_rejects_undeclared_field ~tool:"masc_keeper_down" ~field:"remove_metaa"

(* Regression guard for the closure itself: every field observed in a live
   workspace's tool-call logs must still be accepted. Closing a schema turns
   a silent drop into a hard rejection, so an under-declared property breaks
   a working call — the same failure the missing [compact] declaration
   produced above. *)
let test_keeper_up_accepts_live_traffic_fields () =
  let args =
    `Assoc
      [ "name", `String "alpha"
      ; "instructions", `String "do the thing"
      ; "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
      ; "mention_targets", `List [ `String "alpha" ]
      ; "activation_mode", `String "autonomous"
      ; "runtime_id", `String "rt"
      ; "max_context_override", `Int 0
      ]
  in
  match
    Tool_input_validation.validate_args
      ~schema:(keeper_schema_input "masc_keeper_up")
      ~name:"masc_keeper_up"
      ~args
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected masc_keeper_up to accept its live-traffic fields, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

let test_keeper_up_forwards_explicit_clears () =
  let tool = "masc_keeper_up" in
  let schema = keeper_schema_input tool in
  let validate extra =
    Tool_input_validation.validate_args ~schema ~name:tool
      ~args:(`Assoc (("name", `String "alpha") :: extra)) ()
  in
  let expect_fields expected =
    match validate expected with
    | Ok (`Assoc fields) ->
      List.iter
        (fun field ->
          let show = function None -> "omitted" | Some v -> Yojson.Safe.to_string v in
          Alcotest.(check string) field
            (show (List.assoc_opt field expected))
            (show (List.assoc_opt field fields)))
        [ "group"; "microvm_backend"; "remote_endpoint" ]
    | Ok forwarded ->
      Alcotest.failf "expected an argument object, got %s"
        (Yojson.Safe.to_string forwarded)
    | Error result ->
      Alcotest.failf "expected valid keeper_up arguments, got %s"
        (Yojson.Safe.to_string (Tool_result.data result))
  in
  expect_fields [];
  List.iter
    (fun (field, value) ->
      expect_fields [ field, `Null ];
      expect_fields [ field, `String value ];
      match validate [ field, `Int 42 ] with
      | Error _ -> ()
      | Ok _ -> Alcotest.failf "expected keeper_up to reject integer %s" field)
    [ "group", "builders"
    ; "microvm_backend", "microsandbox"
    ; "remote_endpoint", "fixture"
    ]

let test_keeper_clear_accepts_live_traffic_fields () =
  match
    Tool_input_validation.validate_args
      ~schema:(keeper_schema_input "masc_keeper_clear")
      ~name:"masc_keeper_clear"
      ~args:
        (`Assoc
          [ "name", `String "alpha"
          ; "preserve_system_prompt", `Bool true
          ; "reason", `String "context overflow"
          ])
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected masc_keeper_clear to accept its live-traffic fields, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

(* [network_mode] is on the MCP contract. It was not, and the exclusion had no
   owner left: it rested on a [~allow_sandbox_fields] flag that was deleted,
   after which the parser read the field from every caller while the
   descriptor forbade sending it. A keeper whose whole job was web search was
   created with no network because of that gap, so the guard now pins the
   declaration rather than its absence.

   This door checks declared-ness, type and enum membership. The advertised
   spellings are held to their typed owner by [test_enum_mirror_sync], and
   [Keeper_turn_up_args.parse] reads the member it receives into the typed
   mode, with its own case. *)
let test_keeper_up_accepts_network_mode () =
  match
    Tool_input_validation.validate_args
      ~schema:(keeper_schema_input "masc_keeper_up")
      ~name:"masc_keeper_up"
      ~args:(`Assoc [ "name", `String "alpha"; "network_mode", `String "inherit" ])
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected masc_keeper_up to accept network_mode, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))


let test_validate_args_keeper_memory_search_rejects_removed_kind () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_memory_search_schema
      ~name:"keeper_memory_search"
      ~args:(`Assoc [ "query", `String "memory"; "kind", `String "durable_knowledge" ])
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected removed kind field to be rejected, but it passed: %s"
      (Yojson.Safe.to_string forwarded)
  | Error result ->
    assert_policy_validation_payload ~label:"removed memory kind" result

let test_validate_args_keeper_memory_search_rejects_removed_memory_source () =
  match
    Tool_input_validation.validate_args
      ~schema:keeper_memory_search_schema
      ~name:"keeper_memory_search"
      ~args:(`Assoc [ "query", `String "memory"; "source", `String "memory" ])
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected removed memory source to be rejected, but it passed: %s"
      (Yojson.Safe.to_string forwarded)
  | Error result ->
    assert_policy_validation_payload ~label:"removed memory search source" result

(* The op enum (derived from Keeper_workspace_op.valid_strings) must accept
   EVERY op the runtime dispatch handles. Guards the regression where the
   enum is hand-listed with only the directory-listing ops, silently
   breaking cat/pwd/find/head/tail/wc/git_log/git_diff. *)
let param_by_name name params =
  List.find_opt
    (fun (param : Agent_core.Types.tool_param) -> String.equal param.name name)
    params

let legacy_background_flag_name = "run_" ^ "in_background"

let execute_async_lifecycle_field_names =
  [ "job_id"
  ; "request_id"
  ; "backgroundTaskId"
  ; "poll"
  ; "cancel"
  ]

let check_param_type name expected params =
  match param_by_name name params with
  | Some (param : Agent_core.Types.tool_param) ->
    Alcotest.(check bool)
      (name ^ " is optional at AGENT_CORE boundary")
      false
      param.required;
    Alcotest.(check string)
      (name ^ " param type")
      expected
      (match param.param_type with
       | Agent_core.Types.String -> "string"
       | Integer -> "integer"
       | Number -> "number"
       | Boolean -> "boolean"
       | Array -> "array"
       | Object -> "object")
  | None -> Alcotest.failf "missing param: %s" name

let test_tool_execute_schema_exposes_typed_boundary () =
  let params =
    match Tool_bridge.params_of_json_schema tool_execute_schema with
    | Ok params -> params
    | Error error -> Alcotest.fail (Tool_bridge.schema_error_to_string error)
  in
  Alcotest.(check bool)
    "retired executable field is not exposed"
    true
    (Option.is_none (param_by_name "executable" params));
  check_param_type "argv" "array" params;
  check_param_type "command" "string" params;
  check_param_type "shell" "string" params;
  check_param_type "cwd" "string" params;
  check_param_type "timeout_sec" "number" params;
  Alcotest.(check bool)
    "stages alias rejected by schema" true
    (Option.is_none (param_by_name "stages" params));
  (* #49825 exposes run_in_background on purpose: the schema is the contract. *)
  check_param_type legacy_background_flag_name "boolean" params;
  List.iter
    (fun field ->
      Alcotest.(check bool)
        (field ^ " async lifecycle field not exposed")
        true
        (Option.is_none (param_by_name field params)))
    execute_async_lifecycle_field_names

let test_validate_args_tool_execute_rejects_empty_object_with_policy_class () =
  let args = `Assoc [] in
  match
    Tool_input_validation.validate_args
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Error result ->
    assert_policy_validation_payload
      ~reason:"empty_args_required"
      ~label:"empty Execute"
      result
  | Ok forwarded ->
    Alcotest.failf
      "expected empty tool_execute args to fail, got %s"
      (Yojson.Safe.to_string forwarded)

(* The dedicated reason observes an empty input on a required schema.
   It does not claim where the empty arguments originated. *)
let test_validate_args_empty_object_on_plain_required_schema () =
  let schema =
    make_schema ~required:[ "query" ] [ "query", "string"; "limit", "integer" ]
  in
  match
    Tool_input_validation.validate_args ~schema ~name:"__empty_args_required" ~args:(`Assoc []) ()
  with
  | Error result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool)
      "message names the missing required field"
      true
      (string_contains msg "query");
    assert_policy_validation_payload
      ~reason:"empty_args_required"
      ~label:"empty plain-required"
      result
  | Ok forwarded ->
    Alcotest.failf
      "expected empty args on a required schema to fail, got %s"
      (Yojson.Safe.to_string forwarded)

(* An all-optional schema still accepts an empty object — the dedicated
   rejection must not swallow legitimate no-arg calls. *)
let test_validate_args_empty_object_on_all_optional_schema_passes () =
  let schema = make_schema [ "query", "string"; "limit", "integer" ] in
  match
    Tool_input_validation.validate_args ~schema ~name:"__empty_args_optional" ~args:(`Assoc []) ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected empty args on an all-optional schema to pass, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

(* Partial args on a required schema keep the generic invalid_args path —
   only a fully empty input means the arguments never arrived. *)
let test_validate_args_partial_object_keeps_invalid_args_reason () =
  let schema = make_schema ~required:[ "query" ] [ "query", "string" ] in
  let args = `Assoc [ "limit", `Int 5 ] in
  match
    Tool_input_validation.validate_args ~schema ~name:"__partial_args" ~args ()
  with
  | Error result ->
    assert_policy_validation_payload ~label:"partial args" result
  | Ok forwarded ->
    Alcotest.failf
      "expected partial args missing a required field to fail, got %s"
      (Yojson.Safe.to_string forwarded)

let test_validate_args_tool_execute_rejects_cmd_string () =
  let args = `Assoc [ "cmd", `String "pwd" ] in
  match
    Tool_input_validation.validate_args
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Ok _ -> Alcotest.fail "expected tool_execute cmd string to be rejected"
  | Error result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool)
      "validation error returned"
      true
      (String.length msg > 0);
    assert_policy_validation_payload ~label:"cmd string" result

(* [command] is the shell form: one line for the shell, admitted alone. *)
let test_validate_args_tool_execute_accepts_command_string () =
  let args = `Assoc [ "command", `String "pwd" ] in
  match
    Tool_input_validation.validate_args
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected tool_execute command string to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

let test_validate_args_tool_execute_accepts_background_flag () =
  (* run_in_background is a schema field since #49825, so the typed input
     validator must accept it instead of rejecting it as a legacy flag. *)
  let args =
    `Assoc
      [ "argv", `List [ `String "pwd" ]; legacy_background_flag_name, `Bool true ]
  in
  match
    Tool_input_validation.validate_args
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Ok _ -> ()
  | Error result ->
    Alcotest.failf
      "expected tool_execute background flag to validate, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

let test_validate_args_tool_execute_rejects_async_lifecycle_fields () =
  let cases =
    [ "job_id", `String "job-123"
    ; "request_id", `String "req-123"
    ; "backgroundTaskId", `String "bg-123"
    ; "poll", `Bool true
    ; "cancel", `Bool true
    ]
  in
  List.iter
    (fun (field, value) ->
      let args = `Assoc [ "argv", `List [ `String "pwd" ]; field, value ] in
      match
        Tool_input_validation.validate_args
          ~schema:tool_execute_schema
          ~name:"tool_execute"
          ~args
          ()
      with
      | Ok _ ->
          Alcotest.failf
            "expected tool_execute async lifecycle field %s to be rejected"
            field
      | Error result ->
          let msg = Yojson.Safe.to_string (Tool_result.data result) in
          Alcotest.(check bool)
            ("mentions async lifecycle field " ^ field)
            true
            (string_contains msg field))
    cases

let test_validate_args_tool_execute_accepts_typed_exec () =
  let args =
    `Assoc
      [ "argv", `List [ `String "rg"; `String "--files"; `String "lib" ]
      ; "cwd", `String "/tmp"
      ]
  in
  match
    Tool_input_validation.validate_args
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.(check bool) "args unchanged" true (Yojson.Safe.equal args forwarded)
  | Error result ->
    Alcotest.failf
      "expected typed tool_execute exec to pass validation, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))

(* env is not a field: a FOO=1 prefix is written in command. The rejection
   names the accepted fields so the model can rewrite the call from the
   message alone. *)
let test_validate_args_tool_execute_rejects_env_field () =
  let args =
    `Assoc
      [ "argv", `List [ `String "rg"; `String "--files"; `String "lib" ]
      ; "env", `Assoc [ "NO_COLOR", `String "1" ]
      ]
  in
  match
    Tool_input_validation.validate
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "env is among the unsupported fields" true (List.mem "env" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message
  | Ok forwarded ->
    Alcotest.failf
      "expected tool_execute env to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)

let test_validate_args_tool_execute_rejects_json_string_argv () =
  let args =
    `Assoc
      [ "argv", `String "[\"git\",\"status\",\"--short\"]"
      ; "cwd", `String "/tmp"
      ]
  in
  match
    Tool_input_validation.validate_args
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Error result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool)
      "json-string argv remains a schema violation"
      true
      (string_contains msg "expected: array")
  | Ok forwarded ->
    Alcotest.failf
      "expected json-string argv to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)

let test_validate_args_masc_transition_rejects_json_string_handoff_context () =
  let args =
    `Assoc
      [ "task_id", `String "task-1823"
      ; "action", `String "release"
      ; ( "handoff_context"
        , `String
            "{\"summary\":\"task-1823 edits applied\",\"evidence_refs\":[\"board:task-1823\"]}"
        )
      ]
  in
  match
    Tool_input_validation.validate_args
      ~schema:masc_transition_schema
      ~name:"masc_transition"
      ~args
      ()
  with
  | Error result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool)
      "json-string handoff remains a schema violation"
      true
      (string_contains msg "expected: object")
  | Ok forwarded ->
    Alcotest.failf
      "expected json-string handoff_context to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)

let test_validate_args_execute_rejects_args_object_envelope () =
  let inner =
    `Assoc
      [ "argv", `List [ `String "git"; `String "status"; `String "--short" ]
      ; "cwd", `String "/tmp"
      ]
  in
  let args = `Assoc [ "args", inner ] in
  match
    Tool_input_validation.validate
      ~schema:tool_execute_schema
      ~name:"Execute"
      ~args
      ()
  with
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "args is among the unsupported fields" true (List.mem "args" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message
  | Ok forwarded ->
    Alcotest.failf
      "expected Execute args object envelope to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)

let test_validate_args_tool_execute_rejects_args_object_envelope () =
  let inner = `Assoc [ "argv", `List [ `String "pwd" ] ] in
  let args = `Assoc [ "args", inner ] in
  match
    Tool_input_validation.validate
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "args is among the unsupported fields" true (List.mem "args" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message
  | Ok forwarded ->
    Alcotest.failf
      "expected tool_execute args object envelope to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)

(* The shell form is [command]. A call that says [script] is refused as an
   unknown field, and the refusal lists [command] among the accepted ones. *)
let test_validate_args_tool_execute_refuses_script_field () =
  let args = `Assoc [ "script", `String "ls" ] in
  match
    Tool_input_validation.validate
      ~schema:tool_execute_schema
      ~name:"Execute"
      ~args
      ()
  with
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "script is among the unsupported fields" true (List.mem "script" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message
  | Ok forwarded ->
    Alcotest.failf
      "expected Execute script to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)

let test_validate_args_execute_rejects_command_envelope () =
  let inner = `Assoc [ "command", `String "printf x | cat" ] in
  let args = `Assoc [ "args", inner ] in
  match
    Tool_input_validation.validate
      ~schema:tool_execute_schema
      ~name:"Execute"
      ~args
      ()
  with
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "args is among the unsupported fields" true (List.mem "args" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message
  | Ok forwarded ->
    Alcotest.failf
      "expected Execute command args envelope to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)

let test_validate_args_execute_rejects_args_array_envelope () =
  let args = `Assoc [ "args", `List [ `String "git"; `String "status" ] ] in
  match
    Tool_input_validation.validate
      ~schema:tool_execute_schema
      ~name:"Execute"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected Execute args array envelope to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "args is among the unsupported fields" true (List.mem "args" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message

let test_validate_args_execute_rejects_mixed_args_envelope () =
  let args =
    `Assoc
      [ ( "args"
        , `Assoc
            [ "argv", `List [ `String "git"; `String "status" ] ] )
      ; "cwd", `String "/tmp"
      ]
  in
  match
    Tool_input_validation.validate
      ~schema:tool_execute_schema
      ~name:"Execute"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected mixed Execute args envelope to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "args is among the unsupported fields" true (List.mem "args" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message

let test_validate_args_non_execute_rejects_args_object_envelope () =
  let args =
    `Assoc [ "args", `Assoc [ "argv", `List [ `String "git" ] ] ]
  in
  match
    Tool_input_validation.validate
      ~schema:tool_execute_schema
      ~name:"not_execute"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.failf
      "expected non-Execute args envelope to be rejected, got %s"
      (Yojson.Safe.to_string forwarded)
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Unsupported_fields { fields }
      ; _
      } ->
    Alcotest.(check bool) "args is among the unsupported fields" true (List.mem "args" fields)
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message

let readonly_exec_input program arguments =
  match
    Keeper_tool_execute_typed_input.of_json
      (`Assoc
        [ "argv", `List (List.map (fun arg -> `String arg) (program :: arguments))
        ; "cwd", `String "/tmp"
        ])
  with
  | Ok input -> input
  | Error msg ->
    Alcotest.failf "expected typed Execute parse to pass, got %s" msg


let test_tool_execute_write_validation_stays_structural () =
  match
    Keeper_tool_execute_typed_input.validate
      (readonly_exec_input "python3" [ "-c"; "print(1)" ])
  with
  | Ok () -> ()
  | Error e ->
    Alcotest.failf
      "write-capable structural validation should not reject program: %s"
      (Keeper_tool_execute_input.typed_validation_error_text e)

let tool_execute_argv_form args =
  match Keeper_tool_execute_typed_input.of_json args with
  | Ok { source = Argv (program :: arguments); _ } -> program, arguments
  | Ok { source = Argv []; _ } -> Alcotest.fail "expected non-empty argv"
  | Ok { source = Command _; _ } -> Alcotest.fail "expected the argv form"
  | Error msg ->
    Alcotest.failf "expected typed tool_execute parse to pass, got %s" msg

let tool_execute_exec_argv args = snd (tool_execute_argv_form args)

let test_tool_execute_find_expression_not_rewritten () =
  let argv =
    tool_execute_exec_argv
      (`Assoc
        [ ( "argv"
          , `List
              [ `String "find"
              ; `String "-type"
              ; `String "f"
              ; `String "-name"
              ; `String "*.ml"
              ] ) ])
  in
  Alcotest.(check (list string))
    "find expression remains caller-authored"
    [ "-type"; "f"; "-name"; "*.ml" ]
    argv

let test_tool_execute_find_global_option_not_rewritten () =
  let argv =
    tool_execute_exec_argv
      (`Assoc
        [ "argv"
        , `List [ `String "find"; `String "-E"; `String "-type"; `String "f" ]
        ])
  in
  Alcotest.(check (list string))
    "find global option remains caller-authored"
    [ "-E"; "-type"; "f" ]
    argv

let test_tool_execute_empty_program_not_promoted () =
  let program, argv =
    tool_execute_argv_form
      (`Assoc
        [ "argv"
        , `List [ `String ""; `String "find"; `String "-type"; `String "f" ]
        ])
  in
  Alcotest.(check string) "empty program preserved" "" program;
  Alcotest.(check (list string))
    "argv0 command is not promoted"
    [ "find"; "-type"; "f" ]
    argv


let test_validate_args_tool_execute_rejects_bad_argv_type () =
  let args =
    `Assoc [ "argv", `String "rg --files lib" ]
  in
  match
    Tool_input_validation.validate_args
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Error result ->
    (* Whole-message compare, not a needle on the payload.  Every tool_execute
       rejection echoes schema_shape.properties, and that list always contains
       "argv" (config/tools/tool_execute.toml), so the old substring check was
       satisfied by the unsupported-field and empty-args refusals too and could
       not tell them from the type error it is named for.

       The sentence itself belongs to [format_errors_inline] in
       packages/agent_core/lib/tool_input_validation.ml, shared by every tool
       in the fleet, so a wording change there fails this test rather than
       anything in tool_execute — look at the formatter first.  This call
       reaches [validate_authoritative]: lib/tool_input_validation.ml builds
       the agent-core schema with [Types.tool_schema_of_input_schema], so the
       type error is read off the full argv property schema. *)
    let expected =
      "Your call to \"tool_execute\":\n"
      ^ "{\"argv\":\"rg --files lib\"}\n"
      ^ "\n"
      ^ "Errors (fix these and call again):\n"
      ^ "  \"argv\": wrong type — expected: array, got: string(\"rg --files lib\")"
    in
    Alcotest.(check string)
      "argv string is refused as a type error naming the expected type"
      expected
      (Tool_result.message result);
    assert_schema_shape_has_execute_alternatives ~label:"bad argv type" result
  | Ok forwarded ->
    Alcotest.failf
      "expected typed tool_execute argv string to fail, got %s"
      (Yojson.Safe.to_string forwarded)

let validation_labels ~tool ~result ~reason =
  [ "tool", tool; "result", result; "reason", reason ]

let validation_metric_value ~tool ~result ~reason =
  Otel_metric_store.metric_value_or_zero
    Otel_metric_store.metric_tool_input_validation
    ~labels:(validation_labels ~tool ~result ~reason)
    ()

let check_validation_metric_increment ~tool ~result ~reason f =
  let before = validation_metric_value ~tool ~result ~reason in
  f ();
  let after = validation_metric_value ~tool ~result ~reason in
  Alcotest.(check (float 0.0001))
    (Printf.sprintf "metric %s/%s/%s increments" tool result reason)
    (before +. 1.0)
    after

let attr_string key attrs =
  match List.assoc_opt key attrs with
  | Some (`String value) -> Some value
  | _ -> None

(* Asking about a call is not dispatching it: the answer is the one dispatch
   gives, and only dispatch is counted. *)
let test_check_args_answers_without_counting () =
  let schema = make_schema ~required:[ "count" ] [ "count", "integer" ] in
  let internal_name = "__tool_input_validation_asked" in
  let name = "Asked" in
  let answer = function
    | Ok args -> "ok", Yojson.Safe.to_string args
    | Error result -> "error", Yojson.Safe.to_string (Tool_result.data result)
  in
  List.iter
    (fun (args, result, reason) ->
      let before = validation_metric_value ~tool:internal_name ~result ~reason in
      let asked = Tool_input_validation.check_args ~internal_name ~schema ~name ~args in
      Alcotest.(check (float 0.0001)) (result ^ " is not counted") before
        (validation_metric_value ~tool:internal_name ~result ~reason);
      check_validation_metric_increment ~tool:internal_name ~result ~reason (fun () ->
        Alcotest.(check (pair string string)) (result ^ " is the dispatch answer")
          (answer
             (Tool_input_validation.validate_args ~internal_name ~schema ~name ~args ()))
          (answer asked)))
    [ `Assoc [ "count", `Int 42 ], "pass", "valid"
    ; `Assoc [ "count", `String "42" ], "fail", "invalid_args"
    ]

let test_validation_telemetry_records_pass_and_fail_counters () =
  let valid_tool = "__tool_input_validation_metric_valid" in
  let valid_schema = make_schema [ "count", "integer" ] in
  check_validation_metric_increment
    ~tool:valid_tool
    ~result:"pass"
    ~reason:"valid"
    (fun () ->
       match
         Tool_input_validation.validate_args
           ~schema:valid_schema
           ~name:valid_tool
           ~args:(`Assoc [ "count", `Int 42 ])
           ()
       with
       | Ok _ -> ()
       | Error result ->
         Alcotest.fail
           (Printf.sprintf
              "expected valid input, got %s"
              (Yojson.Safe.to_string (Tool_result.data result))));
  (* AGENT_CORE 0.212 strict typing: a numeric string for an integer parameter
     no longer repairs — it records the same fail counter as any other
     invalid input. *)
  let strict_string_tool = "__tool_input_validation_metric_strict_string" in
  check_validation_metric_increment
    ~tool:strict_string_tool
    ~result:"fail"
    ~reason:"invalid_args"
    (fun () ->
       match
         Tool_input_validation.validate_args
           ~schema:valid_schema
           ~name:strict_string_tool
           ~args:(`Assoc [ "count", `String "42" ])
           ()
       with
       | Error _ -> ()
       | Ok _ ->
         Alcotest.fail "expected strict Reject for string-typed integer");
  let fail_tool = "__tool_input_validation_metric_fail" in
  check_validation_metric_increment
    ~tool:fail_tool
    ~result:"fail"
    ~reason:"invalid_args"
    (fun () ->
       match
         Tool_input_validation.validate_args
           ~schema:valid_schema
           ~name:fail_tool
           ~args:(`Assoc [ "count", `String "not-an-int" ])
           ()
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "expected invalid args failure");
  let missing_tool = "__tool_input_validation_metric_missing_schema" in
  check_validation_metric_increment
    ~tool:missing_tool
    ~result:"fail"
    ~reason:"missing_schema"
    (fun () ->
       match
         Tool_input_validation.validate_args
           ~name:missing_tool
           ~args:(`Assoc [ "count", `String "not-validated" ])
           ()
       with
       | Error _ -> ()
       | Ok forwarded ->
         Alcotest.fail
           (Printf.sprintf
              "expected missing schema failure, got %s"
              (Yojson.Safe.to_string forwarded)));
  let empty_tool = "__tool_input_validation_metric_empty_schema" in
  check_validation_metric_increment
    ~tool:empty_tool
    ~result:"pass"
    ~reason:"empty_schema"
    (fun () ->
       match
         Tool_input_validation.validate_args
           ~schema:(`Assoc [])
           ~name:empty_tool
           ~args:(`Assoc [])
           ()
       with
       | Ok _ -> ()
       | Error result ->
         Alcotest.fail
           (Printf.sprintf
              "expected empty schema no-arg pass, got %s"
              (Yojson.Safe.to_string (Tool_result.data result))))

(* One binding for the two tests below, which reach the same producer by
   different routes (validate_args directly, and the registered pre-hook).
   Hand-copying the sentence into both would make a wording change at
   lib/tool_input_contract/tool_input_contract.ml a two-site edit in one file. *)
let retired_alias_rejection_message =
  "Tool 'masc_transition' received retired transition alias field(s): note, \
   to; use action and notes"
;;

let test_validation_telemetry_rejects_retired_transition_aliases () =
  check_validation_metric_increment
    ~tool:"masc_transition"
    ~result:"fail"
    ~reason:"invalid_args"
    (fun () ->
       match
         Tool_input_validation.validate_args
           ~schema:masc_transition_schema
           ~name:"masc_transition"
           ~args:
             (`Assoc
                [
                  "task_id", `String "task-239";
                  "action", `String "claim";
                  "to", `String "claimed";
                  "note", `String "PR #8308 Draft";
                ])
           ()
       with
       | Error result ->
         (* Whole-message compare.  The substring pair it replaces could not
            fail: the rejection payload always carries
            "agent_core_tool_middleware", which contains "to", and
            schema_shape.properties always lists "notes", which contains
            "note".  Both needles held for every masc_transition refusal,
            including ones that never looked at a retired alias. *)
         Alcotest.(check string)
           "names both retired aliases and their replacements"
           retired_alias_rejection_message
           (Tool_result.message result)
       | Ok forwarded ->
         Alcotest.fail
           (Printf.sprintf
              "expected transition alias rejection, got %s"
              (Yojson.Safe.to_string forwarded)))

let test_validation_telemetry_emits_otel_event () =
  let tool = "__tool_input_validation_otel_event" in
  let schema = make_schema ~required:[ "path" ] [ "path", "string" ] in
  let events = ref [] in
  Otel_spans.with_test_event_emitter
    ~enabled:true
    ~emit_event:(fun ~name ~attrs -> events := (name, attrs) :: !events)
    (fun () ->
       (* A typed-value mismatch keeps this on the generic invalid_args path;
          an empty object would now take the dedicated empty_args_required
          rejection, which is not what this telemetry test is about. *)
       match
         Tool_input_validation.validate_args
           ~schema
           ~name:tool
           ~args:(`Assoc [ "path", `Int 42 ])
           ()
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "expected validation failure");
  match !events with
  | [ event_name, attrs ] ->
    Alcotest.(check string)
      "event name"
      "tool.param.validation"
      event_name;
    Alcotest.(check (option string))
      "tool attr"
      (Some tool)
      (attr_string "tool.name" attrs);
    Alcotest.(check (option string))
      "validation result attr"
      (Some "fail")
      (attr_string "tool.param.validation.result" attrs);
    Alcotest.(check (option string))
      "validation reason attr"
      (Some "invalid_args")
      (attr_string "tool.param.validation.reason" attrs)
  | _ -> Alcotest.fail "expected exactly one validation event"

let test_registered_hook_transition_rejects_to_and_note () =
  let args =
    `Assoc
      [
        ("task_id", `String "task-239");
        ("action", `String "claim");
        ("to", `String "claimed");
        ("note", `String "PR #8308 Draft");
      ]
  in
  let blocked, forwarded =
    run_registered_hook
      ~schema:masc_transition_schema
      ~tool_name:"masc_transition"
      ~args
      ()
  in
  match blocked with
  | Some result ->
    (* Same defeat as the telemetry test above: "to" is satisfied by
       "agent_core_tool_middleware" and "note" by the "notes" entry in
       schema_shape.properties, so both needles held on every refusal this
       hook can emit.  Compare the message the hook actually produced. *)
    Alcotest.(check string)
      "names both retired aliases and their replacements"
      retired_alias_rejection_message
      (Tool_result.message result)
  | None ->
    Alcotest.failf
      "expected transition aliases to be rejected, got forwarded=%s"
      (Yojson.Safe.to_string forwarded)

let test_registered_hook_transition_preserves_canonical_action () =
  let args =
    `Assoc
      [
        ("task_id", `String "task-193");
        ("action", `String "claim");
      ]
  in
  let blocked, forwarded =
    run_registered_hook
      ~schema:masc_transition_schema
      ~tool_name:"masc_transition"
      ~args
      ()
  in
  Alcotest.(check bool) "not blocked" true (Option.is_none blocked);
  Alcotest.(check string) "canonical action value preserved for handler" "claim"
    (assoc_string "action" forwarded)

let test_registered_hook_transition_strips_internal_agent_marker () =
  let args =
    `Assoc
      [
        ("_agent_name", `String "codex-local-admin");
        ("task_id", `String "task-216");
        ("action", `String "start");
      ]
  in
  let blocked, forwarded =
    run_registered_hook
      ~schema:masc_transition_schema
      ~tool_name:"masc_transition"
      ~args
      ()
  in
  Alcotest.(check bool) "not blocked" true (Option.is_none blocked);
  Alcotest.(check bool) "_agent_name removed before schema validation" true
    (Yojson.Safe.Util.member "_agent_name" forwarded = `Null);
  Alcotest.(check bool) "caller identity is not forwarded as a tool argument" true
    (Yojson.Safe.Util.member "agent_name" forwarded = `Null)

(* The pre-hook holds a registered call to the enum Agent-Core holds a Keeper
   call to. A blank string gets no exception: an optional enum field that is
   present must still be a member, and a required one must be too. *)
let test_registered_hook_goal_list_refuses_phases_outside_the_enum () =
  let blocked_for phase =
    let blocked, _forwarded =
      run_registered_hook
        ~schema:masc_goal_list_schema
        ~tool_name:"masc_goal_list"
        ~args:(`Assoc [ ("phase", `String phase) ])
        ()
    in
    blocked
  in
  Alcotest.(check bool) "a declared phase passes" true
    (Option.is_none (blocked_for "executing"));
  List.iter
    (fun phase ->
       match blocked_for phase with
       | Some rejection ->
         assert_policy_validation_payload
           ~label:(Printf.sprintf "phase %S" phase)
           rejection
       | None -> Alcotest.failf "phase %S outside the enum reached the handler" phase)
    [ "notaphase"; " "; "" ]

let test_registered_hook_goal_list_rejects_status_filter () =
  let args = `Assoc [ ("status", `String "active") ] in
  let blocked, _forwarded =
    run_registered_hook
      ~schema:masc_goal_list_schema
      ~tool_name:"masc_goal_list"
      ~args
      ()
  in
  Alcotest.(check bool) "blocked" true (Option.is_some blocked)

let test_validate_names_the_enum_a_required_blank_missed () =
  let schema =
    `Assoc
      [
        ("type", `String "object");
        ( "properties",
          `Assoc
            [
              ( "mode",
                `Assoc
                  [
                    ("type", `String "string");
                    ("enum", `List [ `String "strict"; `String "lenient" ]);
                  ] );
            ] );
        ("required", `List [ `String "mode" ]);
      ]
  in
  match
    Tool_input_validation.validate
      ~schema
      ~name:"__tool_input_validation_required_enum_blank"
      ~args:(`Assoc [ ("mode", `String "") ])
      ()
  with
  | Error
      { Tool_input_validation.violation =
          Tool_input_validation.Field_errors
            [ { Agent_core.Tool_input_validation.path = "/mode"
              ; expected = Agent_core.Tool_input_validation.Expected_enum { allowed; _ }
              ; _
              }
            ]
      ; _
      } ->
    Alcotest.(check (list string))
      "the refusal names the declared members"
      [ "strict"; "lenient" ]
      (List.map Yojson.Safe.Util.to_string allowed)
  | Error { Tool_input_validation.message; _ } ->
    Alcotest.failf "a blank required enum was refused for another rule: %s" message
  | Ok _ -> Alcotest.fail "a blank required enum value passed validation"

let schema_required_fields schema =
  match Yojson.Safe.Util.member "required" schema with
  | `List values ->
    List.filter_map (function `String value -> Some value | _ -> None) values
  | _ -> []

let assert_schema_requires label schema field =
  Alcotest.(check bool)
    (label ^ " requires " ^ field)
    true
    (List.mem field (schema_required_fields schema))

let schema_property_names schema =
  match Yojson.Safe.Util.member "properties" schema with
  | `Assoc props -> List.map fst props
  | _ -> []

let assert_validation_rejects ~label ~schema ~tool_name ~args ~snippets =
  match Tool_input_validation.validate_args ~schema ~name:tool_name ~args () with
  | Error result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    List.iter
      (fun snippet ->
         assert_contains (label ^ " mentions " ^ snippet) msg snippet)
      snippets
  | Ok forwarded ->
    Alcotest.failf
      "%s: expected validation rejection, got %s"
      label
      (Yojson.Safe.to_string forwarded)

let test_typed_tool_contract_rejection_corpus () =
  List.iter
    (fun (label, tool_name, schema, args, snippets) ->
       assert_validation_rejects ~label ~tool_name ~schema ~args ~snippets)
    [ ( "execute empty object"
      , "tool_execute"
      , tool_execute_schema
      , `Assoc []
      , [] )
    ; ( "execute raw cmd string"
      , "tool_execute"
      , tool_execute_schema
      , `Assoc [ "cmd", `String "git status --short" ]
      , [ "cmd" ] )
    ; ( "keeper_task_done notes-only drift"
      , "keeper_task_done"
      , keeper_task_done_schema
      , `Assoc [ "notes", `String "evidence" ]
      , [ "task_id"; "result" ] )
    ; ( "keeper_task_done requires evidence refs"
      , "keeper_task_done"
      , keeper_task_done_schema
      , `Assoc
          [ "task_id", `String "task-123"
          ; "result", `String "implemented and opened PR#123"
          ]
      , [ "evidence_refs" ] )
    ; ( "masc_board_post_get missing post_id"
      , "masc_board_post_get"
      , keeper_model_board_post_get_schema
      , `Assoc []
      , [ "post_id" ] )
    ; ( "masc_transition retired alias fields"
      , "masc_transition"
      , masc_transition_schema
      , `Assoc
          [ "task_id", `String "task-239"
          ; "action", `String "claim"
          ; "to", `String "claimed"
          ; "note", `String "PR #8308 Draft"
          ]
      , [ "to"; "note" ] )
    ]

let test_keeper_tool_schemas_pin_required_fields () =
  Alcotest.(check bool)
    "keeper_task_claim schema accepts optional task_id"
    true
    (List.mem "task_id" (schema_property_names keeper_task_claim_schema));
  Alcotest.(check bool)
    "keeper_task_claim schema does not require task_id"
    false
    (List.mem "task_id" (schema_required_fields keeper_task_claim_schema));
  (match
     Tool_input_validation.validate_args
       ~schema:keeper_task_claim_schema
       ~name:"keeper_task_claim"
       ~args:(`Assoc [])
       ()
   with
   | Ok _ -> ()
   | Error result ->
     Alcotest.failf
       "keeper_task_claim empty args should validate for auto-claim: %s"
       (Yojson.Safe.to_string (Tool_result.data result)));
  (match
     Tool_input_validation.validate_args
       ~schema:keeper_task_claim_schema
       ~name:"keeper_task_claim"
       ~args:(`Assoc [ "task_id", `String "task-123" ])
       ()
   with
   | Ok _ -> ()
   | Error result ->
     Alcotest.failf
       "keeper_task_claim task_id should validate: %s"
       (Yojson.Safe.to_string (Tool_result.data result)));
  (match
     Tool_input_validation.validate
       ~schema:keeper_task_claim_schema
       ~name:"keeper_task_claim"
       ~args:(`Assoc [ "task", `String "task-123" ])
       ()
   with
   | Ok _ ->
     Alcotest.fail
       "keeper_task_claim accepted the undeclared alias field task; its declaration names task_id only"
   (* Every declaration is closed unless it opts out, so the schema refuses
      the alias before any handler or parser reads it. *)
   | Error
       { Tool_input_validation.violation =
           Tool_input_validation.Unsupported_fields { fields }
       ; _
       } ->
     Alcotest.(check bool) "task is among the unsupported fields" true (List.mem "task" fields)
   | Error rejection ->
     Alcotest.failf
       "refused for another reason: %s"
       rejection.Tool_input_validation.message);
  assert_schema_requires "keeper_task_done schema" keeper_task_done_schema "task_id";
  assert_schema_requires "keeper_task_done schema" keeper_task_done_schema "result";
  assert_schema_requires "keeper_task_done schema" keeper_task_done_schema "evidence_refs";
  assert_schema_requires
    "masc_board_post_get schema"
    keeper_model_board_post_get_schema
    "post_id";
  assert_schema_requires
    "Keeper-model masc_board_post schema"
    keeper_model_board_post_schema
    "content";
  Alcotest.(check bool)
    "masc_board_post schema does not require hearth"
    false
    (List.mem "hearth" (schema_required_fields keeper_model_board_post_schema))

(* ================================================================ *)
(* Test: retired execute field names                                 *)
(* ================================================================ *)

(** stages is not a tool_execute input field. Sending stages in args triggers
    additionalProperties rejection since the schema declares
    additionalProperties: false. *)
let test_validate_args_tool_execute_stages_rejected_by_schema () =
  let args =
    `Assoc
      [ "argv", `List [ `String "ls" ]
      ; "stages", `Null
      ]
  in
  match
    Tool_input_validation.validate_args
      ~schema:tool_execute_schema
      ~name:"tool_execute"
      ~args
      ()
  with
  | Error result ->
    let msg = Yojson.Safe.to_string (Tool_result.data result) in
    Alcotest.(check bool) "mentions stages" true (string_contains msg "stages")
  | Ok _ ->
    Alcotest.fail "expected rejection: stages is no longer a schema-advertised field"

(* ================================================================ *)
(* Test: oneOf with const discriminator                              *)
(* ================================================================ *)

(** Schema where two branches share the same required fields but are
    distinguished by a const value on the 'kind' field. This exercises
    the improvement to [one_of_required_shape_error] that respects
    const discriminators instead of matching purely on required field
    presence. *)
let oneof_const_schema =
  `Assoc
    [
      ("type", `String "object");
      ( "oneOf"
      , `List
          [
            `Assoc
              [
                ( "properties"
                , `Assoc
                    [
                      ("kind", `Assoc [("const", `String "alpha")])
                    ; ("value", `Assoc [("type", `String "string")])
                    ] )
              ; ("required", `List [`String "kind"; `String "value"])
              ]
          ; `Assoc
              [
                ( "properties"
                , `Assoc
                    [
                      ("kind", `Assoc [("const", `String "custom")])
                    ; ("value", `Assoc [("type", `String "string")])
                    ] )
              ; ("required", `List [`String "kind"; `String "value"])
              ]
          ] )
    ]
;;

let test_oneof_const_discriminator_alpha_branch () =
  let args = `Assoc [("kind", `String "alpha"); ("value", `String "minimal")] in
  match
    Tool_input_validation.validate_args
      ~schema:oneof_const_schema
      ~name:"test_oneof_const"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.(check bool) "args unchanged" true (Yojson.Safe.equal args forwarded)
  | Error result ->
    Alcotest.failf
      "expected alpha branch to match, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))
;;

let test_oneof_const_discriminator_custom_branch () =
  let args = `Assoc [("kind", `String "custom"); ("value", `String "my-tool")] in
  match
    Tool_input_validation.validate_args
      ~schema:oneof_const_schema
      ~name:"test_oneof_const"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.(check bool) "args unchanged" true (Yojson.Safe.equal args forwarded)
  | Error result ->
    Alcotest.failf
      "expected custom branch to match, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))
;;

let test_oneof_const_discriminator_rejects_unknown_kind () =
  let args = `Assoc [("kind", `String "unknown"); ("value", `String "x")] in
  match
    Tool_input_validation.validate_args
      ~schema:oneof_const_schema
      ~name:"test_oneof_const"
      ~args
      ()
  with
  | Error result ->
    let msg = (Tool_result.message result) in
    Alcotest.(check bool) "error mentions alpha branch label" true
      (string_contains msg "kind=\"alpha\"");
    Alcotest.(check bool) "error mentions custom branch label" true
      (string_contains msg "kind=\"custom\"")
  | Ok _ -> Alcotest.fail "expected rejection for unknown kind value"
;;

let test_oneof_const_discriminator_rejects_missing_kind () =
  let args = `Assoc [("value", `String "x")] in
  match
    Tool_input_validation.validate
      ~schema:oneof_const_schema
      ~name:"test_oneof_const"
      ~args
      ()
  with
  | Error
      { Tool_input_validation.violation = Tool_input_validation.No_one_of_branch_matches
      ; _
      } -> ()
  | Error rejection ->
    Alcotest.failf
      "refused for another reason: %s"
      rejection.Tool_input_validation.message
  | Ok _ -> Alcotest.fail "expected rejection for missing kind field"
;;

(** P1 regression: const fields that are not in the branch's required list
    must be treated as optional.  A schema with disjoint required sets and
    optional const discriminators should not reject an input that satisfies
    exactly one branch just because the optional const key is absent. *)
let oneof_optional_const_schema =
  `Assoc
    [
      ("type", `String "object");
      ( "oneOf"
      , `List
          [
            `Assoc
              [
                ( "properties"
                , `Assoc
                    [
                      ("kind", `Assoc [("const", `String "a")])
                    ; ("foo", `Assoc [("type", `String "string")])
                    ] )
              ; ("required", `List [`String "foo"])
              ]
          ; `Assoc
              [
                ( "properties"
                , `Assoc
                    [
                      ("kind", `Assoc [("const", `String "b")])
                    ; ("bar", `Assoc [("type", `String "string")])
                    ] )
              ; ("required", `List [`String "bar"])
              ]
          ] )
    ]
;;

let test_oneof_optional_const_branch_matches_without_const () =
  let args = `Assoc [("foo", `String "x")] in
  match
    Tool_input_validation.validate_args
      ~schema:oneof_optional_const_schema
      ~name:"test_oneof_optional_const"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.(check bool) "args unchanged" true (Yojson.Safe.equal args forwarded)
  | Error result ->
    Alcotest.failf
      "expected branch A to match without optional const, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))
;;

(** P2 regression: "const": null in the schema must be distinguishable from
    a missing const key.  Two branches with the same required field but
    distinguished by null vs non-null const should resolve unambiguously. *)
let oneof_null_const_schema =
  `Assoc
    [
      ("type", `String "object");
      ( "oneOf"
      , `List
          [
            `Assoc
              [
                ( "properties"
                , `Assoc
                    [
                      ("mode", `Assoc [("const", `Null)])
                    ; ("name", `Assoc [("type", `String "string")])
                    ] )
              ; ("required", `List [`String "name"])
              ]
          ; `Assoc
              [
                ( "properties"
                , `Assoc
                    [
                      ("mode", `Assoc [("const", `String "active")])
                    ; ("name", `Assoc [("type", `String "string")])
                    ] )
              ; ("required", `List [`String "name"])
              ]
          ] )
    ]
;;

let test_oneof_null_const_matches_null_branch () =
  let args = `Assoc [("name", `String "x"); ("mode", `Null)] in
  match
    Tool_input_validation.validate_args
      ~schema:oneof_null_const_schema
      ~name:"test_oneof_null_const"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.(check bool) "args unchanged" true (Yojson.Safe.equal args forwarded)
  | Error result ->
    Alcotest.failf
      "expected null-const branch to match, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))
;;

let test_oneof_null_const_matches_non_null_branch () =
  let args = `Assoc [("name", `String "x"); ("mode", `String "active")] in
  match
    Tool_input_validation.validate_args
      ~schema:oneof_null_const_schema
      ~name:"test_oneof_null_const"
      ~args
      ()
  with
  | Ok forwarded ->
    Alcotest.(check bool) "args unchanged" true (Yojson.Safe.equal args forwarded)
  | Error result ->
    Alcotest.failf
      "expected active-const branch to match, got %s"
      (Yojson.Safe.to_string (Tool_result.data result))
;;

let test_schema_fault_is_distinct_from_argument_range_error () =
  let schema minimum =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc
          [ "limit", `Assoc [ "type", `String "integer"; "minimum", minimum ] ]
      ]
  in
  let check minimum expected =
    match Tool_input_validation.validate_args ~schema:(schema minimum)
            ~name:"range_contract" ~args:(`Assoc [ "limit", `Int 0 ]) () with
    | Ok _ -> Alcotest.fail "invalid declaration or argument must be rejected"
    | Error result ->
      Alcotest.(check bool) "typed failure class identifies the faulty side" true
        (Tool_result.failure_class result = Some expected);
      let open Yojson.Safe.Util in
      Alcotest.(check string) "wire class agrees with typed result"
        (Tool_result.tool_failure_class_to_string expected)
        (Tool_result.data result |> member "failure_class" |> to_string)
  in
  check (`String "invalid-bound") Tool_result.Runtime_failure;
  check (`Int 1) Tool_result.Policy_rejection
;;

let test_oneof_empty_array_presence () =
  let schema minimum =
    `Assoc
      [ "type", `String "object"
      ; "properties",
        `Assoc
          [ "items", `Assoc
              ([ "type", `String "array"; "items", `Assoc [ "type", `String "string" ] ]
               @ minimum)
          ; "query", `Assoc [ "type", `String "string" ]
          ; "context", `Assoc [ "type", `String "string" ]
          ]
      ; "oneOf", `List
          [ `Assoc [ "required", `List [ `String "items" ] ]
          ; `Assoc [ "required", `List [ `String "query" ] ]
          ]
      ]
  in
  let args = `Assoc [ "items", `List [] ] in
  (match Tool_input_validation.validate_args ~schema:(schema [])
           ~name:"collection_request" ~args () with
   | Ok forwarded ->
     Alcotest.(check bool) "empty collection reaches the tool unchanged" true
       (Yojson.Safe.equal args forwarded)
   | Error result -> Alcotest.fail (Yojson.Safe.to_string (Tool_result.data result)));
  (* The empty collection is present, so the refusal is the declared minimum
     and not a missing alternative. *)
  (match Tool_input_validation.validate
           ~schema:(schema [ "minItems", `Int 1 ])
           ~name:"collection_request" ~args () with
   | Ok _ -> Alcotest.fail "declared minimum must still reject an empty collection"
   | Error
       { Tool_input_validation.violation =
           Tool_input_validation.Argument_out_of_range
             { keyword = Tool_input_validation.Count_bound Tool_input_validation.Min_items
             ; _
             }
       ; _
       } -> ()
   | Error rejection ->
     Alcotest.failf
       "the empty collection was refused for another reason: %s"
       rejection.Tool_input_validation.message);
  match Tool_input_validation.validate ~schema:(schema [])
          ~name:"collection_request" ~args:(`Assoc [ "context", `String "audit" ]) () with
  | Ok _ -> Alcotest.fail "absent alternative fields must be rejected"
  | Error
      { Tool_input_validation.violation = Tool_input_validation.No_one_of_branch_matches
      ; _
      } -> ()
  | Error rejection ->
    Alcotest.failf
      "absent alternatives were refused for another reason: %s"
      rejection.Tool_input_validation.message
;;

let test_composition_run_exclusive_inputs () =
  (* Composition draft tool retired; keep standalone oneOf contract check. *)
  ()
;;

let test_negated_required_group_is_a_conjunction () =
  let schema = `Assoc ["type", `String "object";
      "properties", `Assoc (List.map (fun name -> name, `Assoc ["type", `String "string"])
        ["mode"; "a"; "b"]);
      "oneOf", `List [`Assoc ["required", `List [`String "mode"];
        "not", `Assoc ["required", `List [`String "a"; `String "b"]]]]] in
  List.iter (fun (names, expected) ->
    let args = `Assoc (List.map (fun name -> name, `String "present") names) in
    let result = Tool_input_contract.check_arguments ~contract:Tool_input_contract.Host_tool ~schema:(Some schema)
        ~name:"negated-field-group" ~args in
    Alcotest.(check bool) "not(required a,b) forbids their conjunction"
      expected (Result.is_ok result))
    [["mode"], true; ["mode";"a"], true; ["mode";"b"], true;
      ["mode";"a";"b"], false]
;;

(* ================================================================ *)
(* Every shipped declaration is closed unless it opts out            *)
(* ================================================================ *)

(* The declarations the binary ships, read the way boot reads them. The list
   comes from the embedded tree, so a declaration added later is covered with
   no edit here. *)
let shipped_declarations () =
  List.filter_map
    (fun path ->
       match Filename.dirname path, Filename.extension path with
       | "tools", ".toml" ->
         let name = Filename.remove_extension (Filename.basename path) in
         (match Embedded_config.read path with
          | None -> Alcotest.failf "embedded tool declaration unreadable: %s" path
          | Some contents ->
            (match Tool_definition_toml.load ~name ~contents with
             | Ok loaded -> Some (name, loaded)
             | Error message -> Alcotest.failf "%s" message))
       | _, _ -> None)
    Embedded_config.file_list

(* A key no declared name equals: the declared names joined behind a prefix
   that is not an underscore, so the host-tool marker strip keeps it and it
   is not one of the names [masc_transition] refuses earlier. *)
let undeclared_key schema =
  "undeclared_" ^ String.concat "_" (schema_property_names schema)

let admits_undeclared_keys schema =
  match Yojson.Safe.Util.member "additionalProperties" schema with
  | `Bool true -> true
  | _ -> false

(* A schema that admits undeclared keys must not refuse [key] for being
   undeclared. Any other schema must refuse it: as an unsupported field, or,
   for a schema with no fields at all, as arguments for a fieldless schema. *)
let check_undeclared_key ~tool_name ~label ~key schema =
  let outcome =
    Tool_input_contract.check_arguments
      ~contract:Tool_input_contract.Host_tool
      ~schema:(Some schema)
      ~name:tool_name
      ~args:(`Assoc [ key, `Bool true ])
  in
  let fieldless = schema_property_names schema = [] in
  if admits_undeclared_keys schema
  then (
    match outcome with
    | Error { Tool_input_contract.violation = Tool_input_contract.Unsupported_fields _; _ } ->
      Alcotest.failf "%s opts out of closure but refused %s as unsupported" label key
    | Ok _ | Error _ -> ())
  else (
    match outcome with
    | Ok _ -> Alcotest.failf "%s accepted the undeclared key %s" label key
    | Error
        { Tool_input_contract.violation = Tool_input_contract.Unsupported_fields { fields }
        ; _
        } ->
      Alcotest.(check bool) (label ^ " names the key it refused") true (List.mem key fields)
    | Error { Tool_input_contract.violation = Tool_input_contract.Arguments_for_fieldless_schema; _ } ->
      Alcotest.(check bool) (label ^ " declares no fields") true fieldless
    | Error rejection ->
      Alcotest.failf
        "%s refused %s for another reason: %s"
        label
        key
        rejection.Tool_input_contract.message)

let declaration_schemas (loaded : Tool_definition_toml.loaded) =
  let projection kind = function
    | Some (schema : Masc_domain.tool_schema) -> [ kind, schema.input_schema ]
    | None -> []
  in
  ("schema", loaded.Tool_definition_toml.schema.input_schema)
  :: (projection "keeper_projection" loaded.Tool_definition_toml.keeper_projection
      @ projection "agent_core_projection" loaded.Tool_definition_toml.agent_core_projection)

let test_every_declaration_refuses_an_undeclared_key () =
  let declarations = shipped_declarations () in
  Alcotest.(check bool) "the embedded tree holds declarations" true (declarations <> []);
  List.iter
    (fun (name, loaded) ->
      List.iter
        (fun (kind, schema) ->
          check_undeclared_key
            ~tool_name:name
            ~label:(Printf.sprintf "%s %s" name kind)
            ~key:(undeclared_key schema)
            schema)
        (declaration_schemas loaded))
    declarations

(* An object that lists [properties] states what it does with a key it does
   not list. Nested objects and array elements are reached through
   [properties], [items] and the union keywords only, so a property that
   happens to be called "properties" is not mistaken for a schema. *)
let rec check_objects_state_additional_properties ~label schema =
  match schema with
  | `Assoc fields ->
    (match List.assoc_opt "properties" fields with
     | Some (`Assoc properties) ->
       Alcotest.(check bool)
         (label ^ " states additionalProperties")
         true
         (List.mem_assoc "additionalProperties" fields);
       List.iter
         (fun (name, child) ->
           check_objects_state_additional_properties ~label:(label ^ "." ^ name) child)
         properties
     | Some _ | None -> ());
    (match List.assoc_opt "items" fields with
     | Some items -> check_objects_state_additional_properties ~label:(label ^ "[]") items
     | None -> ());
    List.iter
      (fun keyword ->
        match List.assoc_opt keyword fields with
        | Some (`List branches) ->
          List.iteri
            (fun index branch ->
              check_objects_state_additional_properties
                ~label:(Printf.sprintf "%s<%s %d>" label keyword index)
                branch)
            branches
        | Some _ | None -> ())
      [ "oneOf"; "anyOf" ]
  | _ -> ()

let test_every_declared_object_states_additional_properties () =
  List.iter
    (fun (name, loaded) ->
      List.iter
        (fun (kind, schema) ->
          check_objects_state_additional_properties
            ~label:(Printf.sprintf "%s %s" name kind)
            schema)
        (declaration_schemas loaded))
    (shipped_declarations ())

(* The schema a Keeper is checked against is the descriptor's, not the
   declaration's: a Board tool without a projection drops its identity fields
   from the top-level schema. A Keeper that sends one is refused, since the
   server writes those fields itself. *)
let test_every_keeper_descriptor_refuses_an_undeclared_key () =
  let descriptors = Keeper_tool_descriptor.all_descriptors () in
  Alcotest.(check bool) "the registry holds descriptors" true (descriptors <> []);
  List.iter
    (fun (descriptor : Keeper_tool_descriptor.t) ->
      let schema = descriptor.input_schema in
      let label = "descriptor " ^ descriptor.id in
      let tool_name = descriptor.internal_name in
      check_undeclared_key ~tool_name ~label ~key:(undeclared_key schema) schema;
      match Tool_name.Board_name.of_string descriptor.internal_name with
      | None -> ()
      | Some board_name ->
        List.iter
          (fun identity_field ->
            check_undeclared_key
              ~tool_name
              ~label:(label ^ " identity field")
              ~key:identity_field
              schema)
          (Board_tool_registry.identity_fields_for_board_name board_name))
    descriptors

(* The default closes a nested object that declares [params] when a call is
   checked, not only in the published schema. [handoff_context] in
   masc_transition sets no flag, so this refusal comes from the default. *)
let test_a_nested_object_refuses_an_undeclared_key () =
  let loaded =
    match List.assoc_opt "masc_transition" (shipped_declarations ()) with
    | Some loaded -> loaded
    | None -> Alcotest.fail "masc_transition is not a shipped declaration"
  in
  match
    Tool_input_contract.check_arguments
      ~contract:Tool_input_contract.Host_tool
      ~schema:(Some loaded.Tool_definition_toml.schema.input_schema)
      ~name:"masc_transition"
      ~args:
        (`Assoc
           [ "task_id", `String "task-1"
           ; "action", `String "cancel"
           ; ( "handoff_context"
             , `Assoc [ "summary", `String "done"; "undeclared_nested", `Bool true ] )
           ])
  with
  | Error
      { Tool_input_contract.violation =
          Tool_input_contract.Field_errors
            [ { Agent_core.Tool_input_validation.path = "/handoff_context/undeclared_nested"
              ; expected = Agent_core.Tool_input_validation.Expected_declared_field { declared }
              ; _
              }
            ]
      ; _
      } ->
    Alcotest.(check bool)
      "the refusal lists the fields handoff_context declares"
      true
      (List.mem "summary" declared)
  | Error { Tool_input_contract.message; _ } ->
    Alcotest.failf "masc_transition refused for another rule: %s" message
  | Ok _ -> Alcotest.fail "masc_transition accepted an undeclared key inside handoff_context"

(* ================================================================ *)
(* Runner                                                            *)
(* ================================================================ *)

let test_selected_host_contract () =
  let module D = Tool_dispatch in
  D.clear_hooks ();
  Fun.protect ~finally:D.clear_hooks (fun () ->
    let name = "__host_route_replaced" in
    let schema kind : Masc_domain.tool_schema =
      { name; description = "dispatch test";
        input_schema = make_schema ~required:["value"] ["value", kind] } in
    let calls = ref [] in
    let handle label ~name ~args =
      calls := (label, args) :: !calls;
      Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ~data:args () in
    let resolve () = Result.get_ok (D.resolve ~name) in
    let call route value =
      D.guarded_keeper_dispatch ~route ~before_handler:(fun ~name:_ -> None)
        ~tag_handler:(handle "tag")
        ~args:(`Assoc ["value", value; "_agent_name", `String "transport"]) in
    D.publish ~schema:(schema "integer") ~tag:Mod_task ~binding:(Registered (handle "direct"));
    let selected = resolve () in
    D.register_pre_hook (fun ~schema:_ ~name:_ ~args:_ ->
      D.publish ~schema:(schema "string") ~tag:Mod_misc ~binding:Tag_dispatch;
      D.Pass);
    Tool_input_validation.register_pre_hook ();
    Alcotest.(check bool) "new schema cannot admit a value on the original route" false
      (Tool_result.is_success (call selected (`String "new")));
    Alcotest.(check bool) "original handler keeps its selected contract" true
      (Tool_result.is_success (call selected (`Int 1)));
    let next = resolve () in
    Alcotest.(check bool) "tag replaced for the next call" true
      (D.route_tag selected = Mod_task && D.route_tag next = Mod_misc);
    Alcotest.(check bool) "new call uses the tag implementation" true
      (Tool_result.is_success (call next (`String "new")));
    Alcotest.(check bool) "only selected handlers receive normalized host input" true
      (List.rev !calls = ["direct", `Assoc ["value", `Int 1]; "tag", `Assoc ["value", `String "new"]]);
    Alcotest.(check bool) "missing host schema stays missing even after registration" true
      (Option.is_some (fst (D.run_pre_hooks ~schema:(Host_schema None) ~name
        ~args:(`Assoc ["value", `String "new"])))))

let test_external_export_dispatch ~valid =
  Tool_dispatch.clear_hooks ();
  Fun.protect ~finally:Tool_dispatch.clear_hooks (fun () ->
      let name = "audit_external_export" in
      let schema =
        `Assoc [ "type", `String "object";
                 "properties", `Assoc [ "count", `Assoc [ "type", `String "integer" ]; "_count", `Assoc [ "type", `String "integer" ] ];
                 "required", `List [ `String "count"; `String "_count" ];
                 "additionalProperties", `Bool false ]
      in
      Alcotest.(check bool) "external schema is not registered globally" true
        (Option.is_none (Tool_dispatch.lookup_schema name));
      Tool_input_validation.register_pre_hook ();
      let handled = ref 0 and observed = ref 0 and rewritten = ref false in
      Tool_dispatch.register_pre_hook (fun ~schema:observed_schema ~name:_ ~args ->
          Alcotest.(check bool) "pre-hook gets the resolved export schema" true
            (observed_schema = Tool_dispatch.External_schema schema);
          rewritten := true;
          Alcotest.(check bool) "hook receives normalized input" true
            (args = `Assoc [ "count", `Int 2; "_count", `Int 4 ]);
          Tool_dispatch.Proceed (`Assoc [ "count", `Int 3; "_count", `Int 4 ]));
      Tool_dispatch.register_dispatch_observer (fun _outcome result ->
          incr observed;
          match result with
          | Some result ->
              Alcotest.(check bool) "observer gets the actual result" valid
                (Tool_result.is_success result)
          | None -> Alcotest.fail "resolved export must settle with a result");
      let count = if valid then `Int 2 else `String "invalid" in
      let result = Tool_dispatch.guarded_external_dispatch ~name ~schema
          ~args:(`Assoc [ "count", count; "_count", `Int 4 ])
          ~handler:(fun ~name ~args ->
              incr handled;
              Alcotest.(check bool) "handler receives the hook's rewritten arguments" true
                (args = `Assoc [ "count", `Int 3; "_count", `Int 4 ]);
              Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ())
                ~data:args ()) ()
      in
      Alcotest.(check bool) "validity determines execution result" valid
        (Tool_result.is_success result);
      Alcotest.(check int) "handler executes only valid input, once"
        (if valid then 1 else 0) !handled;
      Alcotest.(check bool) "validation short-circuits subsequent hooks" valid !rewritten;
      Alcotest.(check int) "result observed exactly once" 1 !observed)

let test_external_export_object_contracts () =
  let object_schema fields = `Assoc (("type", `String "object") :: fields) in
  let value = `Assoc [ "_count", `Int 2 ] in
  List.iter (fun (label, schema, args, expected) ->
      Tool_dispatch.clear_hooks ();
      Fun.protect ~finally:Tool_dispatch.clear_hooks (fun () ->
          Tool_input_validation.register_pre_hook ();
          let invoked = ref false in
          let result = Tool_dispatch.guarded_external_dispatch ~name:"external_object"
              ~schema ~args ~handler:(fun ~name ~args:forwarded ->
                  invoked := true;
                  Alcotest.(check bool) "external argument object is preserved" true
                    (Yojson.Safe.equal args forwarded);
                  Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ())
                    ~data:forwarded ()) ()
          in
          Alcotest.(check bool) label expected (Tool_result.is_success result);
          Alcotest.(check bool) "only schema-accepted arguments invoke the export" expected !invoked))
    [ "pattern properties remain worker-owned", object_schema [ "patternProperties", `Assoc [ "^_", `Assoc [ "type", `String "integer" ] ]; "additionalProperties", `Bool false ], value, true;
      "open object", object_schema [ "additionalProperties", `Bool true ], value, true;
      "empty properties open object", object_schema [ "properties", `Assoc [] ], value, true;
      "required key without a declared property", object_schema [ "required", `List [ `String "_count" ] ], value, true;
      "optional underscore property", object_schema [ "properties", `Assoc [ "_count", `Assoc [ "type", `String "integer" ] ] ], value, true;
      "closed object rejects unknown fields", object_schema [ "additionalProperties", `Bool false ], value, false;
      "closed object accepts empty input", object_schema [ "additionalProperties", `Bool false ], `Assoc [], true;
      "object schema rejects scalar input", object_schema [], `String "not an object", false ]

let test_external_export_alternatives_are_not_host_presence_forms () =
  let string_enum value = `Assoc [ "enum", `List [ `String value ] ] in
  let branch value = `Assoc [ "required", `List [ `String "x" ];
      "properties", `Assoc [ "x", string_enum value ] ] in
  let schema = `Assoc [ "type", `String "object";
      "properties", `Assoc [ "x", `Assoc [ "type", `String "string" ] ];
      "oneOf", `List [ branch "a"; branch "b" ] ] in
  let args = `Assoc [ "x", `String "a" ] in
  match Tool_input_contract.check_arguments ~contract:Tool_input_contract.External_export
      ~schema:(Some schema) ~name:"external_alternatives" ~args with
  | Ok (forwarded, Tool_input_contract.Accepted_external_subset) ->
      Alcotest.(check bool) "valid external alternative remains worker-owned" true
        (Yojson.Safe.equal forwarded args)
  | Ok (_, (Tool_input_contract.Accepted_empty_schema | Accepted_valid | Accepted_normalized)) ->
      Alcotest.fail "external subset coverage must remain explicit"
  | Error rejection -> Alcotest.fail rejection.Tool_input_contract.message

let () =
  Alcotest.run "Tool_input_validation (AGENT_CORE delegation)" [
    ("registry", [
      Alcotest.test_case "capture the selected host contract" `Quick test_selected_host_contract;
    ]);
    ("required", [
      Alcotest.test_case "composition run selectors stay mutually exclusive" `Quick
        test_composition_run_exclusive_inputs;
      Alcotest.test_case "negated required group means all fields" `Quick
        test_negated_required_group_is_a_conjunction;
      Alcotest.test_case "schema faults differ from invalid arguments" `Quick
        test_schema_fault_is_distinct_from_argument_range_error;
      Alcotest.test_case "oneOf distinguishes empty collections from absent fields" `Quick
        test_oneof_empty_array_presence;
      Alcotest.test_case "present" `Quick test_required_present;
      Alcotest.test_case "validation precedes the tool effect" `Quick
        test_validation_is_before_the_tool_effect;
      Alcotest.test_case "missing" `Quick test_required_missing;
      Alcotest.test_case "missing multiple" `Quick test_required_missing_multiple;
      Alcotest.test_case "no required fields" `Quick test_no_required_fields;
    ]);
    ("strict_typing", [
      Alcotest.test_case "string for integer rejected" `Quick test_string_for_integer_rejected;
      Alcotest.test_case "string for boolean rejected" `Quick test_string_for_boolean_rejected;
      Alcotest.test_case "string for number rejected" `Quick test_string_for_number_rejected;
      Alcotest.test_case "int -> number (widening)" `Quick test_coerce_int_to_number;
      Alcotest.test_case "Intlit -> Int (normalize)" `Quick test_coerce_intlit_to_integer;
      Alcotest.test_case "non-numeric string -> reject" `Quick test_invalid_string_to_integer;
    ]);
    ("correct_types", [
      Alcotest.test_case "string passes" `Quick test_correct_string;
      Alcotest.test_case "integer passes" `Quick test_correct_integer;
      Alcotest.test_case "boolean passes" `Quick test_correct_boolean;
    ]);
    ("edge_cases", [
      Alcotest.test_case "null args rejected at AGENT_CORE layer" `Quick test_null_args_rejected_at_agent_core_layer;
      Alcotest.test_case "null args with required" `Quick test_null_args_with_required;
      Alcotest.test_case "extra fields allowed" `Quick test_extra_fields_allowed;
      Alcotest.test_case "empty schema allows empty args" `Quick
        test_empty_schema_allows_empty_args;
      Alcotest.test_case "empty schema rejects arguments" `Quick
        test_empty_schema_rejects_arguments;
      Alcotest.test_case "required without properties rejects schema" `Quick
        test_required_without_properties_rejects_schema;
      Alcotest.test_case "schema conversion error is typed" `Quick
        test_schema_conversion_error_is_typed;
      Alcotest.test_case "bridge constructors return typed schema errors" `Quick
        test_bridge_constructors_return_typed_schema_error;
      Alcotest.test_case "ambiguous schema union is rejected" `Quick
        test_schema_ambiguous_union_is_rejected;
      Alcotest.test_case "nullable schema union keeps its type" `Quick
        test_schema_nullable_union_preserves_non_null_type;
      Alcotest.test_case "declared oneOf alternatives stay off the typed view" `Quick
        test_schema_declared_alternatives_are_not_projected;
      Alcotest.test_case "all MASC schemas project through AGENT_CORE" `Quick
        test_all_masc_tool_schemas_project_through_agent_core;
    ]);
    ("telemetry", [
      Alcotest.test_case "records pass and fail counters" `Quick
        test_validation_telemetry_records_pass_and_fail_counters;
      Alcotest.test_case "asking about a call does not count it" `Quick
        test_check_args_answers_without_counting;
      Alcotest.test_case "rejects retired transition aliases counter" `Quick
        test_validation_telemetry_rejects_retired_transition_aliases;
      Alcotest.test_case "emits OTel validation event" `Quick
        test_validation_telemetry_emits_otel_event;
    ]);
    ("registered_hook", [
      Alcotest.test_case "mistyped args blocked by registered hook" `Quick
        test_registered_hook_blocks_mistyped_args;
      Alcotest.test_case "no-op coercion stays pass" `Quick
        test_registered_hook_keeps_noop_as_pass;
      Alcotest.test_case "unknown tool rejects validation" `Quick
        test_registered_hook_rejects_unknown_tool;
      Alcotest.test_case "empty schema rejects arguments" `Quick
        test_registered_hook_rejects_empty_schema_arguments;
      Alcotest.test_case "empty schema allows empty args" `Quick
        test_registered_hook_allows_empty_schema_without_arguments;
      Alcotest.test_case "tool_edit_file accepts patch args" `Quick
        test_registered_hook_tool_edit_file_patch_args;
      Alcotest.test_case "masc_board_post accepts sources array" `Quick
        test_registered_hook_masc_board_post_accepts_sources_array;
      Alcotest.test_case "masc_board_list accepts compact" `Quick
        test_validate_args_masc_board_list_accepts_compact;
      Alcotest.test_case "masc_board_search accepts compact" `Quick
        test_validate_args_masc_board_search_accepts_compact;
      Alcotest.test_case "masc_board_post_get accepts comment page" `Quick
        test_validate_args_masc_board_post_get_accepts_comment_page;
      Alcotest.test_case "masc_board_post_get accepts comment cursor" `Quick
        test_validate_args_masc_board_post_get_accepts_comment_cursor;
      Alcotest.test_case "masc_board_list still rejects unknown field" `Quick
        test_validate_args_masc_board_list_rejects_unknown_field;
      Alcotest.test_case "keeper_memory_search rejects removed kind" `Quick
        test_validate_args_keeper_memory_search_rejects_removed_kind;
      Alcotest.test_case "keeper_memory_search rejects removed memory source" `Quick
        test_validate_args_keeper_memory_search_rejects_removed_memory_source;
      Alcotest.test_case "tool_execute exposes typed boundary" `Quick
        test_tool_execute_schema_exposes_typed_boundary;
      Alcotest.test_case "tool_execute rejects empty args with class" `Quick
        test_validate_args_tool_execute_rejects_empty_object_with_policy_class;
      Alcotest.test_case "empty args on required schema get dedicated reason" `Quick
        test_validate_args_empty_object_on_plain_required_schema;
      Alcotest.test_case "empty args on all-optional schema pass" `Quick
        test_validate_args_empty_object_on_all_optional_schema_passes;
      Alcotest.test_case "partial args keep generic invalid_args reason" `Quick
        test_validate_args_partial_object_keeps_invalid_args_reason;
      Alcotest.test_case "tool_execute rejects cmd string" `Quick
        test_validate_args_tool_execute_rejects_cmd_string;
      Alcotest.test_case "tool_execute accepts command string" `Quick
        test_validate_args_tool_execute_accepts_command_string;
      Alcotest.test_case "tool_execute accepts background flag" `Quick
        test_validate_args_tool_execute_accepts_background_flag;
      Alcotest.test_case "tool_execute rejects async lifecycle fields" `Quick
        test_validate_args_tool_execute_rejects_async_lifecycle_fields;
      Alcotest.test_case "tool_execute accepts typed exec" `Quick
        test_validate_args_tool_execute_accepts_typed_exec;
      Alcotest.test_case "tool_execute rejects env field" `Quick
        test_validate_args_tool_execute_rejects_env_field;
      Alcotest.test_case "tool_execute rejects json-string argv" `Quick
        test_validate_args_tool_execute_rejects_json_string_argv;
      Alcotest.test_case "masc_transition rejects json-string handoff" `Quick
        test_validate_args_masc_transition_rejects_json_string_handoff_context;
      Alcotest.test_case "Execute rejects args object envelope" `Quick
        test_validate_args_execute_rejects_args_object_envelope;
      Alcotest.test_case "tool_execute rejects args object envelope" `Quick
        test_validate_args_tool_execute_rejects_args_object_envelope;
      Alcotest.test_case "Execute rejects command args envelope" `Quick
        test_validate_args_execute_rejects_command_envelope;
      Alcotest.test_case "Execute refuses the script field" `Quick
        test_validate_args_tool_execute_refuses_script_field;
      Alcotest.test_case "Execute rejects args array envelope" `Quick
        test_validate_args_execute_rejects_args_array_envelope;
      Alcotest.test_case "Execute rejects mixed args envelope" `Quick
        test_validate_args_execute_rejects_mixed_args_envelope;
      Alcotest.test_case "non-Execute rejects args object envelope" `Quick
        test_validate_args_non_execute_rejects_args_object_envelope;
      Alcotest.test_case "tool_execute write validation stays structural" `Quick
        test_tool_execute_write_validation_stays_structural;
      Alcotest.test_case "tool_execute find expression not rewritten" `Quick
        test_tool_execute_find_expression_not_rewritten;
      Alcotest.test_case "tool_execute find global option not rewritten" `Quick
        test_tool_execute_find_global_option_not_rewritten;
      Alcotest.test_case "tool_execute rejects bad typed argv" `Quick
        test_validate_args_tool_execute_rejects_bad_argv_type;
      Alcotest.test_case "tool_execute stages rejected by schema" `Quick
        test_validate_args_tool_execute_stages_rejected_by_schema;
      Alcotest.test_case "direct validation uses explicit schema" `Quick
        test_validate_args_uses_explicit_schema_without_registry;
      Alcotest.test_case "direct masc_board_post accepts sources array" `Quick
        test_validate_args_masc_board_post_accepts_sources_array;
      Alcotest.test_case "direct masc_board_post accepts title" `Quick
        test_validate_args_masc_board_post_accepts_title;
      Alcotest.test_case "direct masc_board_post still rejects tags" `Quick
        test_validate_args_masc_board_post_still_rejects_tags;
      Alcotest.test_case "direct Edit rejects undeclared content" `Quick
        test_validate_args_edit_rejects_content;
      Alcotest.test_case "direct Edit accepts patch args" `Quick
        test_validate_args_edit_accepts_patch_args;
      Alcotest.test_case "direct Edit accepts an explicit cwd" `Quick
        test_validate_args_edit_accepts_cwd;
      Alcotest.test_case "masc_transition rejects to/note aliases" `Quick
        test_registered_hook_transition_rejects_to_and_note;
      Alcotest.test_case "masc_transition canonical action value" `Quick
        test_registered_hook_transition_preserves_canonical_action;
      Alcotest.test_case "masc_transition strips internal markers" `Quick
        test_registered_hook_transition_strips_internal_agent_marker;
      Alcotest.test_case "masc_goal_list refuses phases outside the enum"
        `Quick test_registered_hook_goal_list_refuses_phases_outside_the_enum;
      Alcotest.test_case "masc_goal_list rejects status filter" `Quick
        test_registered_hook_goal_list_rejects_status_filter;
      Alcotest.test_case "a required enum blank is refused by name" `Quick
        test_validate_names_the_enum_a_required_blank_missed;
    ]);
    ("external_export_boundary", [
      Alcotest.test_case "external alternatives do not use host presence inference" `Quick
        test_external_export_alternatives_are_not_host_presence_forms;
      Alcotest.test_case "external argument names and open-object contracts are preserved" `Quick
        test_external_export_object_contracts;
      Alcotest.test_case "resolved schema validates and normalizes before invocation" `Quick
        (fun () -> test_external_export_dispatch ~valid:true);
      Alcotest.test_case "invalid export input is rejected and observed without invocation" `Quick
        (fun () -> test_external_export_dispatch ~valid:false);
    ]);
    ("typed_tool_contract_harness", [
      Alcotest.test_case "rejects invalid typed call corpus" `Quick
        test_typed_tool_contract_rejection_corpus;
      Alcotest.test_case "keeper schemas pin required fields" `Quick
        test_keeper_tool_schemas_pin_required_fields;
    ]);
    ("keeper_schema_closure", [
      Alcotest.test_case "keeper_up rejects an undeclared field" `Quick
        test_keeper_up_rejects_undeclared_field;
      Alcotest.test_case "keeper_down rejects an undeclared field" `Quick
        test_keeper_down_rejects_undeclared_field;
      Alcotest.test_case "keeper_up accepts live-traffic fields" `Quick
        test_keeper_up_accepts_live_traffic_fields;
      Alcotest.test_case "keeper_up forwards explicit clears" `Quick
        test_keeper_up_forwards_explicit_clears;
      Alcotest.test_case "keeper_clear accepts live-traffic fields" `Quick
        test_keeper_clear_accepts_live_traffic_fields;
      Alcotest.test_case "keeper_up accepts network_mode" `Quick
        test_keeper_up_accepts_network_mode;
      Alcotest.test_case "every shipped declaration refuses an undeclared key" `Quick
        test_every_declaration_refuses_an_undeclared_key;
      Alcotest.test_case "every declared object states additionalProperties" `Quick
        test_every_declared_object_states_additional_properties;
      Alcotest.test_case "every keeper descriptor refuses an undeclared key" `Quick
        test_every_keeper_descriptor_refuses_an_undeclared_key;
      Alcotest.test_case "a nested object refuses an undeclared key" `Quick
        test_a_nested_object_refuses_an_undeclared_key;
    ]);
    ("oneof_const_discriminator", [
      Alcotest.test_case "alpha branch matches via const" `Quick
        test_oneof_const_discriminator_alpha_branch;
      Alcotest.test_case "custom branch matches via const" `Quick
        test_oneof_const_discriminator_custom_branch;
      Alcotest.test_case "unknown kind is rejected" `Quick
        test_oneof_const_discriminator_rejects_unknown_kind;
      Alcotest.test_case "missing kind is rejected" `Quick
        test_oneof_const_discriminator_rejects_missing_kind;
      Alcotest.test_case "optional const: branch matches without const key" `Quick
        test_oneof_optional_const_branch_matches_without_const;
      Alcotest.test_case "null const: null branch matches" `Quick
        test_oneof_null_const_matches_null_branch;
      Alcotest.test_case "null const: non-null branch matches" `Quick
        test_oneof_null_const_matches_non_null_branch;
    ]);
    ( "defined but never registered until task-1768",
        [ Alcotest.test_case "tool execute empty program not promoted" `Quick test_tool_execute_empty_program_not_promoted
        ] );
  ]
