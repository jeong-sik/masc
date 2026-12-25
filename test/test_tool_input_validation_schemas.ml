open Masc
open Test_tool_input_validation_fixture

let assert_contains label haystack needle =
  Alcotest.(check bool) label true (string_contains haystack needle)

let keeper_task_done_schema =
  find_schema_exn "keeper_task_done" Config.raw_all_tool_schemas

let keeper_task_claim_schema =
  find_schema_exn "keeper_task_claim" Config.raw_all_tool_schemas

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

let suites =
  [ ( "external_export_boundary"
    , [ Alcotest.test_case "external alternatives do not use host presence inference" `Quick
        test_external_export_alternatives_are_not_host_presence_forms
      ; Alcotest.test_case "external argument names and open-object contracts are preserved" `Quick
        test_external_export_object_contracts
      ; Alcotest.test_case "resolved schema validates and normalizes before invocation" `Quick
        (fun () -> test_external_export_dispatch ~valid:true)
      ; Alcotest.test_case "invalid export input is rejected and observed without invocation" `Quick
        (fun () -> test_external_export_dispatch ~valid:false)
      ] )
  ; ( "typed_tool_contract_harness"
    , [ Alcotest.test_case "rejects invalid typed call corpus" `Quick
        test_typed_tool_contract_rejection_corpus
      ; Alcotest.test_case "keeper schemas pin required fields" `Quick
        test_keeper_tool_schemas_pin_required_fields
      ] )
  ; ( "keeper_schema_closure"
    , [ Alcotest.test_case "keeper_up rejects an undeclared field" `Quick
        test_keeper_up_rejects_undeclared_field
      ; Alcotest.test_case "keeper_down rejects an undeclared field" `Quick
        test_keeper_down_rejects_undeclared_field
      ; Alcotest.test_case "keeper_up accepts live-traffic fields" `Quick
        test_keeper_up_accepts_live_traffic_fields
      ; Alcotest.test_case "keeper_up forwards explicit clears" `Quick
        test_keeper_up_forwards_explicit_clears
      ; Alcotest.test_case "keeper_clear accepts live-traffic fields" `Quick
        test_keeper_clear_accepts_live_traffic_fields
      ; Alcotest.test_case "keeper_up accepts network_mode" `Quick
        test_keeper_up_accepts_network_mode
      ; Alcotest.test_case "every shipped declaration refuses an undeclared key" `Quick
        test_every_declaration_refuses_an_undeclared_key
      ; Alcotest.test_case "every declared object states additionalProperties" `Quick
        test_every_declared_object_states_additional_properties
      ; Alcotest.test_case "every keeper descriptor refuses an undeclared key" `Quick
        test_every_keeper_descriptor_refuses_an_undeclared_key
      ; Alcotest.test_case "a nested object refuses an undeclared key" `Quick
        test_a_nested_object_refuses_an_undeclared_key
      ] )
  ; ( "oneof_const_discriminator"
    , [ Alcotest.test_case "alpha branch matches via const" `Quick
        test_oneof_const_discriminator_alpha_branch
      ; Alcotest.test_case "custom branch matches via const" `Quick
        test_oneof_const_discriminator_custom_branch
      ; Alcotest.test_case "unknown kind is rejected" `Quick
        test_oneof_const_discriminator_rejects_unknown_kind
      ; Alcotest.test_case "missing kind is rejected" `Quick
        test_oneof_const_discriminator_rejects_missing_kind
      ; Alcotest.test_case "optional const: branch matches without const key" `Quick
        test_oneof_optional_const_branch_matches_without_const
      ; Alcotest.test_case "null const: null branch matches" `Quick
        test_oneof_null_const_matches_null_branch
      ; Alcotest.test_case "null const: non-null branch matches" `Quick
        test_oneof_null_const_matches_non_null_branch
      ] )
  ; ( "defined but never registered until task-1768"
    , [ Alcotest.test_case "tool execute empty program not promoted" `Quick test_tool_execute_empty_program_not_promoted
      ] )
  ]
