open Masc
open Test_tool_input_validation_fixture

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

let masc_goal_list_schema =
  find_schema_exn "masc_goal_list" Tool_schemas_workspace_extra.schemas

let tool_edit_file_schema =
  find_schema_exn "tool_edit_file" Config.raw_all_tool_schemas

let keeper_model_edit_schema =
  find_schema_exn
    "Edit"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_model_board_list_schema =
  find_schema_exn
    "masc_board_list"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_model_board_search_schema =
  find_schema_exn
    "masc_board_search"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_memory_search_schema =
  find_schema_exn "keeper_memory_search" Config.raw_all_tool_schemas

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

let suites =
  [ ( "registered_hook"
    , [ Alcotest.test_case "mistyped args blocked by registered hook" `Quick
        test_registered_hook_blocks_mistyped_args
      ; Alcotest.test_case "no-op coercion stays pass" `Quick
        test_registered_hook_keeps_noop_as_pass
      ; Alcotest.test_case "unknown tool rejects validation" `Quick
        test_registered_hook_rejects_unknown_tool
      ; Alcotest.test_case "empty schema rejects arguments" `Quick
        test_registered_hook_rejects_empty_schema_arguments
      ; Alcotest.test_case "empty schema allows empty args" `Quick
        test_registered_hook_allows_empty_schema_without_arguments
      ; Alcotest.test_case "tool_edit_file accepts patch args" `Quick
        test_registered_hook_tool_edit_file_patch_args
      ; Alcotest.test_case "masc_board_post accepts sources array" `Quick
        test_registered_hook_masc_board_post_accepts_sources_array
      ; Alcotest.test_case "masc_board_list accepts compact" `Quick
        test_validate_args_masc_board_list_accepts_compact
      ; Alcotest.test_case "masc_board_search accepts compact" `Quick
        test_validate_args_masc_board_search_accepts_compact
      ; Alcotest.test_case "masc_board_post_get accepts comment page" `Quick
        test_validate_args_masc_board_post_get_accepts_comment_page
      ; Alcotest.test_case "masc_board_post_get accepts comment cursor" `Quick
        test_validate_args_masc_board_post_get_accepts_comment_cursor
      ; Alcotest.test_case "masc_board_list still rejects unknown field" `Quick
        test_validate_args_masc_board_list_rejects_unknown_field
      ; Alcotest.test_case "keeper_memory_search rejects removed kind" `Quick
        test_validate_args_keeper_memory_search_rejects_removed_kind
      ; Alcotest.test_case "keeper_memory_search rejects removed memory source" `Quick
        test_validate_args_keeper_memory_search_rejects_removed_memory_source
      ; Alcotest.test_case "tool_execute exposes typed boundary" `Quick
        test_tool_execute_schema_exposes_typed_boundary
      ; Alcotest.test_case "tool_execute rejects empty args with class" `Quick
        test_validate_args_tool_execute_rejects_empty_object_with_policy_class
      ; Alcotest.test_case "empty args on required schema get dedicated reason" `Quick
        test_validate_args_empty_object_on_plain_required_schema
      ; Alcotest.test_case "empty args on all-optional schema pass" `Quick
        test_validate_args_empty_object_on_all_optional_schema_passes
      ; Alcotest.test_case "partial args keep generic invalid_args reason" `Quick
        test_validate_args_partial_object_keeps_invalid_args_reason
      ; Alcotest.test_case "tool_execute rejects cmd string" `Quick
        test_validate_args_tool_execute_rejects_cmd_string
      ; Alcotest.test_case "tool_execute accepts command string" `Quick
        test_validate_args_tool_execute_accepts_command_string
      ; Alcotest.test_case "tool_execute accepts background flag" `Quick
        test_validate_args_tool_execute_accepts_background_flag
      ; Alcotest.test_case "tool_execute rejects async lifecycle fields" `Quick
        test_validate_args_tool_execute_rejects_async_lifecycle_fields
      ; Alcotest.test_case "tool_execute accepts typed exec" `Quick
        test_validate_args_tool_execute_accepts_typed_exec
      ; Alcotest.test_case "tool_execute rejects env field" `Quick
        test_validate_args_tool_execute_rejects_env_field
      ; Alcotest.test_case "tool_execute rejects json-string argv" `Quick
        test_validate_args_tool_execute_rejects_json_string_argv
      ; Alcotest.test_case "masc_transition rejects json-string handoff" `Quick
        test_validate_args_masc_transition_rejects_json_string_handoff_context
      ; Alcotest.test_case "Execute rejects args object envelope" `Quick
        test_validate_args_execute_rejects_args_object_envelope
      ; Alcotest.test_case "tool_execute rejects args object envelope" `Quick
        test_validate_args_tool_execute_rejects_args_object_envelope
      ; Alcotest.test_case "Execute rejects command args envelope" `Quick
        test_validate_args_execute_rejects_command_envelope
      ; Alcotest.test_case "Execute refuses the script field" `Quick
        test_validate_args_tool_execute_refuses_script_field
      ; Alcotest.test_case "Execute rejects args array envelope" `Quick
        test_validate_args_execute_rejects_args_array_envelope
      ; Alcotest.test_case "Execute rejects mixed args envelope" `Quick
        test_validate_args_execute_rejects_mixed_args_envelope
      ; Alcotest.test_case "non-Execute rejects args object envelope" `Quick
        test_validate_args_non_execute_rejects_args_object_envelope
      ; Alcotest.test_case "tool_execute write validation stays structural" `Quick
        test_tool_execute_write_validation_stays_structural
      ; Alcotest.test_case "tool_execute find expression not rewritten" `Quick
        test_tool_execute_find_expression_not_rewritten
      ; Alcotest.test_case "tool_execute find global option not rewritten" `Quick
        test_tool_execute_find_global_option_not_rewritten
      ; Alcotest.test_case "tool_execute rejects bad typed argv" `Quick
        test_validate_args_tool_execute_rejects_bad_argv_type
      ; Alcotest.test_case "tool_execute stages rejected by schema" `Quick
        test_validate_args_tool_execute_stages_rejected_by_schema
      ; Alcotest.test_case "direct validation uses explicit schema" `Quick
        test_validate_args_uses_explicit_schema_without_registry
      ; Alcotest.test_case "direct masc_board_post accepts sources array" `Quick
        test_validate_args_masc_board_post_accepts_sources_array
      ; Alcotest.test_case "direct masc_board_post accepts title" `Quick
        test_validate_args_masc_board_post_accepts_title
      ; Alcotest.test_case "direct masc_board_post still rejects tags" `Quick
        test_validate_args_masc_board_post_still_rejects_tags
      ; Alcotest.test_case "direct Edit rejects undeclared content" `Quick
        test_validate_args_edit_rejects_content
      ; Alcotest.test_case "direct Edit accepts patch args" `Quick
        test_validate_args_edit_accepts_patch_args
      ; Alcotest.test_case "direct Edit accepts an explicit cwd" `Quick
        test_validate_args_edit_accepts_cwd
      ; Alcotest.test_case "masc_transition rejects to/note aliases" `Quick
        test_registered_hook_transition_rejects_to_and_note
      ; Alcotest.test_case "masc_transition canonical action value" `Quick
        test_registered_hook_transition_preserves_canonical_action
      ; Alcotest.test_case "masc_transition strips internal markers" `Quick
        test_registered_hook_transition_strips_internal_agent_marker
      ; Alcotest.test_case "masc_goal_list refuses phases outside the enum"
        `Quick test_registered_hook_goal_list_refuses_phases_outside_the_enum
      ; Alcotest.test_case "masc_goal_list rejects status filter" `Quick
        test_registered_hook_goal_list_rejects_status_filter
      ; Alcotest.test_case "a required enum blank is refused by name" `Quick
        test_validate_names_the_enum_a_required_blank_missed
      ] )
  ]
