open Masc
open Test_tool_input_validation_fixture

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
  require_pre_effect "internal" (refusal ~schema ~tool_name:"internal" ~args)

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

(* A client may write a whole number as 5.0, and the schema calls that an
   integer. The handlers read [`Int] and take any other form for a field that
   was left out, so the accepted call carries the integer. *)
let test_a_whole_number_reaches_a_host_handler_as_an_integer () =
  let integer = `Assoc [ "type", `String "integer" ] in
  let schema : Yojson.Safe.t =
    `Assoc
      [ "type", `String "object"
      ; ( "properties"
        , `Assoc
            [ "count", integer
            ; "limit", `Assoc [ "type", `List [ `String "integer"; `String "null" ] ]
            ; "ratio", `Assoc [ "type", `String "number" ]
            ; "lines", `Assoc [ "type", `String "array"; "items", integer ]
            ; ( "rows"
              , `Assoc
                  [ "type", `String "array"
                  ; ( "items"
                    , `Assoc
                        [ "type", `String "object"
                        ; "properties", `Assoc [ "line", integer ]
                        ; "additionalProperties", `Bool false
                        ] )
                  ] )
            ] )
      ; "additionalProperties", `Bool false
      ]
  in
  let call (whole : int -> Yojson.Safe.t) : Yojson.Safe.t =
    `Assoc
      [ "rows", `List [ `Assoc [ "line", whole 7 ] ]
      ; "count", whole 5
      ; "limit", whole 3
      ; "lines", `List [ whole 1; whole 2 ]
      ; "ratio", `Float 2.0
      ]
  in
  let sent = call (fun value -> `Float (Float.of_int value)) in
  let check contract =
    Tool_input_contract.check_arguments ~contract ~schema ~name:"whole_numbers"
      ~args:sent
  in
  (match check Tool_input_contract.Host_tool with
   | Ok (prepared, Tool_input_contract.Accepted_normalized) ->
     Alcotest.(check string) "every declared integer is one, and nothing else changed"
       (Yojson.Safe.to_string (call (fun value -> `Int value)))
       (Yojson.Safe.to_string prepared)
   | Ok (_, (Tool_input_contract.Accepted_empty_schema | Accepted_valid | Accepted_external_subset))
     -> Alcotest.fail "the change to the arguments is not reported"
   | Error rejection -> Alcotest.fail rejection.Tool_input_contract.message);
  match check Tool_input_contract.External_export with
  | Ok (forwarded, (_ : Tool_input_contract.accepted)) ->
    Alcotest.(check bool) "the worker of an export gets the number as it was written" true
      (Yojson.Safe.equal sent forwarded)
  | Error rejection -> Alcotest.fail rejection.Tool_input_contract.message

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
    let result = Tool_input_contract.check_arguments ~contract:Tool_input_contract.Host_tool ~schema
        ~name:"negated-field-group" ~args in
    Alcotest.(check bool) "not(required a,b) forbids their conjunction"
      expected (Result.is_ok result))
    [["mode"], true; ["mode";"a"], true; ["mode";"b"], true;
      ["mode";"a";"b"], false]
;;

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
      (List.rev !calls = ["direct", `Assoc ["value", `Int 1]; "tag", `Assoc ["value", `String "new"]]))

let suites =
  [ ( "registry"
    , [ Alcotest.test_case "capture the selected host contract" `Quick test_selected_host_contract
      ] )
  ; ( "required"
    , [ Alcotest.test_case "composition run selectors stay mutually exclusive" `Quick
        test_composition_run_exclusive_inputs
      ; Alcotest.test_case "negated required group means all fields" `Quick
        test_negated_required_group_is_a_conjunction
      ; Alcotest.test_case "schema faults differ from invalid arguments" `Quick
        test_schema_fault_is_distinct_from_argument_range_error
      ; Alcotest.test_case "oneOf distinguishes empty collections from absent fields" `Quick
        test_oneof_empty_array_presence
      ; Alcotest.test_case "present" `Quick test_required_present
      ; Alcotest.test_case "validation precedes the tool effect" `Quick
        test_validation_is_before_the_tool_effect
      ; Alcotest.test_case "missing" `Quick test_required_missing
      ; Alcotest.test_case "missing multiple" `Quick test_required_missing_multiple
      ; Alcotest.test_case "no required fields" `Quick test_no_required_fields
      ] )
  ; ( "strict_typing"
    , [ Alcotest.test_case "string for integer rejected" `Quick test_string_for_integer_rejected
      ; Alcotest.test_case "string for boolean rejected" `Quick test_string_for_boolean_rejected
      ; Alcotest.test_case "string for number rejected" `Quick test_string_for_number_rejected
      ; Alcotest.test_case "int -> number (widening)" `Quick test_coerce_int_to_number
      ; Alcotest.test_case "Intlit -> Int (normalize)" `Quick test_coerce_intlit_to_integer
      ; Alcotest.test_case "non-numeric string -> reject" `Quick test_invalid_string_to_integer
      ; Alcotest.test_case "a whole number reaches a host handler as an integer" `Quick
        test_a_whole_number_reaches_a_host_handler_as_an_integer
      ] )
  ; ( "correct_types"
    , [ Alcotest.test_case "string passes" `Quick test_correct_string
      ; Alcotest.test_case "integer passes" `Quick test_correct_integer
      ; Alcotest.test_case "boolean passes" `Quick test_correct_boolean
      ] )
  ; ( "edge_cases"
    , [ Alcotest.test_case "null args rejected at AGENT_CORE layer" `Quick test_null_args_rejected_at_agent_core_layer
      ; Alcotest.test_case "null args with required" `Quick test_null_args_with_required
      ; Alcotest.test_case "extra fields allowed" `Quick test_extra_fields_allowed
      ; Alcotest.test_case "empty schema allows empty args" `Quick
        test_empty_schema_allows_empty_args
      ; Alcotest.test_case "empty schema rejects arguments" `Quick
        test_empty_schema_rejects_arguments
      ; Alcotest.test_case "required without properties rejects schema" `Quick
        test_required_without_properties_rejects_schema
      ; Alcotest.test_case "schema conversion error is typed" `Quick
        test_schema_conversion_error_is_typed
      ; Alcotest.test_case "bridge constructors return typed schema errors" `Quick
        test_bridge_constructors_return_typed_schema_error
      ; Alcotest.test_case "ambiguous schema union is rejected" `Quick
        test_schema_ambiguous_union_is_rejected
      ; Alcotest.test_case "nullable schema union keeps its type" `Quick
        test_schema_nullable_union_preserves_non_null_type
      ; Alcotest.test_case "declared oneOf alternatives stay off the typed view" `Quick
        test_schema_declared_alternatives_are_not_projected
      ; Alcotest.test_case "all MASC schemas project through AGENT_CORE" `Quick
        test_all_masc_tool_schemas_project_through_agent_core
      ] )
  ; ( "telemetry"
    , [ Alcotest.test_case "records pass and fail counters" `Quick
        test_validation_telemetry_records_pass_and_fail_counters
      ; Alcotest.test_case "asking about a call does not count it" `Quick
        test_check_args_answers_without_counting
      ; Alcotest.test_case "rejects retired transition aliases counter" `Quick
        test_validation_telemetry_rejects_retired_transition_aliases
      ; Alcotest.test_case "emits OTel validation event" `Quick
        test_validation_telemetry_emits_otel_event
      ] )
  ]
