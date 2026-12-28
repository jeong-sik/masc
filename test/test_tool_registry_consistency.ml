open Masc

(** Compare dispatch declarations to the independent runtime inventories. *)

let init () = Masc_test_deps.init_unified_tool_registry ()

let registered_names () =
  Tool_dispatch.Snapshot.registered_names (Tool_dispatch.Snapshot.current ())
;;

let sorted_set names = List.sort_uniq String.compare names

let workspace_schema_names () =
  List.map (fun (s : Masc_domain.tool_schema) -> s.name) Tools.workspace_schemas
;;

let expected_workspace_read_only_names =
  [ "masc_check"; "masc_goal_list"; "masc_status" ]
;;

let expected_workspace_hidden_names = []

let expect_some ~label = function
  | Some value -> value
  | None -> Alcotest.fail (label ^ " missing")
;;

let rec canonical_json = function
  | `Assoc fields ->
    `Assoc
      (fields
       |> List.map (fun (name, value) -> name, canonical_json value)
       |> List.sort (fun (left, _) (right, _) -> String.compare left right))
  | `List values -> `List (List.map canonical_json values)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as value ->
    value
;;

let canonical_json_string value =
  value |> canonical_json |> Yojson.Safe.to_string
;;

let test_schema_inventory_matches_dispatch_validation_registry () =
  init ();
  List.iter
    (fun (schema : Masc_domain.tool_schema) ->
      match Tool_dispatch.lookup_schema schema.name with
      | None -> Alcotest.failf "%s missing from dispatch schema registry" schema.name
      | Some registered_schema ->
        Alcotest.(check string)
          (schema.name ^ " advertised and validation schemas match")
          (canonical_json_string schema.input_schema)
          (canonical_json_string registered_schema))
    Config.raw_all_tool_schemas
;;

let test_every_descriptor_has_exact_runtime_schema () =
  let missing =
    Keeper_tool_descriptor.all_descriptors ()
    |> List.filter_map (fun (descriptor : Keeper_tool_descriptor.t) ->
      match Unified_tool_registry.runtime_schema_for_descriptor descriptor with
      | Some _ -> None
      | None -> Some descriptor.internal_name)
    |> sorted_set
  in
  Alcotest.(check (list string))
    "every descriptor internal handler has an exact runtime schema"
    []
    missing
;;

let schema_property_names schema =
  match Json_util.assoc_member_opt "properties" schema with
  | Some (`Assoc properties) -> List.map fst properties
  | _ -> []
;;

let test_translated_descriptor_keeps_distinct_runtime_schema () =
  init ();
  let edit_descriptor =
    match Keeper_tool_descriptor.find_public "Edit" with
    | Some descriptor -> descriptor
    | None -> Alcotest.fail "Edit descriptor missing"
  in
  let runtime_schema =
    match Tool_dispatch.lookup_schema "tool_edit_file" with
    | Some schema -> schema
    | None -> Alcotest.fail "tool_edit_file runtime schema missing"
  in
  let public_properties = schema_property_names edit_descriptor.input_schema in
  let runtime_properties = schema_property_names runtime_schema in
  Alcotest.(check bool)
    "Edit public schema owns file_path"
    true
    (List.mem "file_path" public_properties);
  Alcotest.(check bool)
    "Edit public schema does not expose runtime path"
    false
    (List.mem "path" public_properties);
  Alcotest.(check bool)
    "tool_edit_file runtime schema owns translated path"
    true
    (List.mem "path" runtime_properties);
  Alcotest.(check bool)
    "tool_edit_file runtime schema does not reuse public file_path"
    false
    (List.mem "file_path" runtime_properties)
;;

let test_workspace_schemas_route_to_state () =
  init ();
  Tools.workspace_schemas
  |> List.iter (fun (schema : Masc_domain.tool_schema) ->
       Alcotest.(check bool)
         (Printf.sprintf "%s routes to Mod_state" schema.name)
       true
       (Unified_tool_registry.tag_of_name schema.name = Some Tool_dispatch.Mod_state))
;;

let test_registered_mcp_calls () =
  init ();
  let module D = Tool_dispatch in
  let call name expected_tag args =
    let route =
      match D.resolve ~name with
      | Ok route -> route
      | Error reason -> Alcotest.failf "%s: %s" name reason
    in
    let calls = ref [] in
    let handler tag ~start_time ~args =
      calls := tag :: !calls;
      Some (Tool_result.make_ok ~tool_name:name ~start_time ~data:args ())
    in
    let result =
      D.guarded_mcp_dispatch ~route ~args ~span_wrapper:Tool_telemetry.with_span
        ~before_arguments:(fun _ ~name:_ ~start_time:_ -> None) ~handler
      |> expect_some ~label:name
    in
    Alcotest.(check bool) (name ^ " reaches its handler once") true
      (!calls = [ expected_tag ]);
    Alcotest.(check bool) (name ^ " returns the handler's data") true
      (Yojson.Safe.equal args (Tool_result.data result))
  in
  call "masc_board_delete" D.Mod_inline (`Assoc [ "post_id", `String "post-42" ]);
  call "masc_board_cleanup" D.Mod_inline (`Assoc [ "dry_run", `Bool true ]);
  call "tool_execute" D.Mod_external (`Assoc [ "argv", `List [ `String "pwd" ] ])
;;

let test_tag_resolution_requires_exact_ownership () =
  Alcotest.(check (option bool))
    "known Keeper tool resolves from its descriptor"
    (Some true)
    (Option.map
       (fun tag -> tag = Tool_dispatch.Mod_external)
       (Unified_tool_registry.tag_of_name "masc_keeper_status"));
  Alcotest.(check (option bool))
    "public tool resolves from its descriptor"
    (Some true)
    (Option.map
       (fun tag -> tag = Tool_dispatch.Mod_external)
       (Unified_tool_registry.tag_of_name "Write"));
  Alcotest.(check (option bool))
    "inline runtime tool resolves from its schema owner"
    (Some true)
    (Option.map
       (fun tag -> tag = Tool_dispatch.Mod_inline)
       (Unified_tool_registry.tag_of_name "masc_start"));
  Alcotest.(check (option bool))
    "Keeper-like prefix has no owner"
    None
    (Option.map
       (fun tag -> tag = Tool_dispatch.Mod_external)
       (Unified_tool_registry.tag_of_name "masc_keeper_unknown"))
;;

let test_workspace_schemas_have_tool_spec_metadata () =
  init ();
  let workspace_names = workspace_schema_names () in
  let missing_tool_specs =
    List.filter
      (fun name -> not (List.mem name (registered_names ())))
      workspace_names
  in
  Alcotest.(check (list string))
    "workspace schemas registered via Tool_spec"
    []
    missing_tool_specs;
  let unexpected_read_only_contract =
    List.filter
      (fun name -> not (List.mem name workspace_names))
      expected_workspace_read_only_names
  in
  Alcotest.(check (list string))
    "expected read-only workspace tools exist"
    []
    unexpected_read_only_contract;
  let unexpected_hidden_contract =
    List.filter
      (fun name -> not (List.mem name workspace_names))
      expected_workspace_hidden_names
  in
  Alcotest.(check (list string))
    "expected hidden workspace tools exist"
    []
    unexpected_hidden_contract;
  List.iter
    (fun name ->
       let meta =
         Tool_catalog.registered_metadata name
         |> expect_some ~label:(Printf.sprintf "%s Tool_catalog metadata" name)
       in
       let expected_read_only = List.mem name expected_workspace_read_only_names in
       let expected_idempotent = false in
       let expected_hidden = List.mem name expected_workspace_hidden_names in
       Alcotest.(check (option bool))
         (Printf.sprintf "%s readonly metadata" name)
         (Some expected_read_only)
         meta.Tool_catalog.readonly;
       Alcotest.(check (option bool))
         (Printf.sprintf "%s idempotent metadata" name)
         (Some expected_idempotent)
         meta.Tool_catalog.idempotent;
       Alcotest.(check bool)
         (Printf.sprintf "%s hidden visibility" name)
         expected_hidden
         (meta.Tool_catalog.visibility = Tool_catalog.Hidden);
       Alcotest.(check bool)
         (Printf.sprintf "%s direct hidden call allowance" name)
         expected_hidden
         meta.Tool_catalog.allow_direct_call_when_hidden)
    workspace_names
;;

let test_default_metadata_has_no_implicit_execution_policy () =
  match
    Tool_catalog.execution_policy_of_metadata
      ~tool_name:"__unregistered_tool"
      (Tool_catalog.default_metadata ~required_permission:Masc_domain.CanAdmin)
  with
  | Ok _ -> Alcotest.fail "default metadata must not invent an execution policy"
  | Error (Tool_catalog.Missing_execution_policy { tool_name; missing_axes }) ->
    Alcotest.(check string) "diagnostic keeps tool name" "__unregistered_tool" tool_name;
    Alcotest.(check int) "all execution axes are absent" 3 (List.length missing_axes)
;;

let test_keeper_schemas_have_explicit_execution_policy () =
  let errors =
    Keeper_schema.schemas
    |> List.filter_map (fun (schema : Masc_domain.tool_schema) ->
      match List.assoc_opt schema.name Tool_catalog.explicit_metadata with
      | None -> Some (Printf.sprintf "%s: missing explicit metadata" schema.name)
      | Some metadata ->
        (match
           Tool_catalog.execution_policy_of_metadata
             ~tool_name:schema.name
             metadata
         with
         | Ok _ -> None
         | Error error ->
           Some (Tool_catalog.execution_policy_error_to_string error)))
  in
  Alcotest.(check (list string))
    "every Keeper schema has total catalog-owned execution policy"
    []
    errors
;;

let test_every_registered_schema_has_catalog_permission () =
  init ();
  let missing =
    registered_names ()
    |> List.filter (fun name ->
      Option.is_none (Tool_catalog.registered_metadata name))
  in
  Alcotest.(check (list string))
    "every registered schema has catalog-owned permission metadata"
    []
    missing
;;

(* A module publishes the flags of its tools when it starts, and it is linked
   here only when something names it. *)
let _ = Tool_control.dispatch
let _ = Mcp_tool_runtime.dispatch

let test_registration_keeps_the_catalog_policy () =
  init ();
  List.iter
    (fun name ->
       let row = List.assoc name Tool_catalog.explicit_metadata in
       let registered =
         Tool_catalog.registered_metadata name
         |> expect_some ~label:(name ^ " Tool_catalog metadata")
       in
       Alcotest.(check (option bool)) (name ^ " reads only") (Some true) row.readonly;
       Alcotest.(check (option bool)) (name ^ " read-only flag") row.readonly
         registered.readonly;
       Alcotest.(check (option bool)) (name ^ " MCP context flag")
         row.mcp_context_required registered.mcp_context_required)
    [ "masc_config"; "masc_get_metrics"; "masc_ask_status"; "masc_pause_status"
    ; "masc_agent_timeline" ]
;;

let test_browser_actions_have_mutating_dispatch_authority () =
  init ();
  List.iter (fun name ->
    Alcotest.(check bool) (name ^ " resolves to browser misc dispatch") true
      (Unified_tool_registry.tag_of_name name = Some Tool_dispatch.Mod_misc))
    [ "BrowserAct"; "masc_browser_act" ];
  let meta =
    Tool_catalog.registered_metadata "masc_browser_act"
    |> expect_some ~label:"BrowserAct catalog permission"
  in
  Alcotest.(check bool) "browser actions require mutation authority" true
    (meta.required_permission = Masc_domain.CanBroadcast);
  let descriptor =
    Keeper_tool_descriptor.find_public "BrowserAct"
    |> expect_some ~label:"BrowserAct execution descriptor"
  in
  Alcotest.(check (option bool)) "browser actions are not read-only"
    (Some false) (Keeper_tool_descriptor.readonly_static_hint descriptor);
  Alcotest.(check bool) "browser actions preserve serial execution" true
    (descriptor.execution = Keeper_tool_descriptor.Ordinary Keeper_tool_descriptor.Serial)
;;

(* HTTP routes that authorize through [with_tool_auth] need a catalog entry
   under the name they pass as ~tool_name. A route key that borrowed a
   dispatchable tool's name would make the permission that tool's business
   and leave the route invisible in the catalog; the entries below pin the
   dedicated Admin-tier keys so that cannot return silently. *)
let test_route_auth_keys_are_dedicated_hidden_entries () =
  let route_keys =
    [ "lane_addon_ask_answer_route"; "lane_addon_retain_route" ]
  in
  List.iter
    (fun name ->
      match Tool_catalog.registered_metadata name with
      | None ->
        Alcotest.failf "%s is missing from the catalog: with_tool_auth would \
                        reject every caller with 'use unregistered tool'"
          name
      | Some meta ->
        Alcotest.(check bool)
          (name ^ " is hidden from the public surface")
          true
          (meta.visibility = Tool_catalog.Hidden);
        Alcotest.(check bool)
          (name ^ " allows the direct call the HTTP route makes")
          true
          meta.allow_direct_call_when_hidden;
        Alcotest.(check bool)
          (name ^ " keeps route authority at admin tier")
          true
          (meta.required_permission = Masc_domain.CanAdmin);
        (* Route keys must stay route-only: no schema, no dispatch path. A
           schema here would put an uncallable name on the tool surface. *)
        Alcotest.(check bool)
          (name ^ " has no dispatchable schema")
          false
          (List.mem name (registered_names ())))
    route_keys
;;

(* A slot that names a Keeper says which input argument the executor reads the
   name from (RFC keeper-events-reach-their-readers D7). The type
   keeps a row from lacking a slot; this keeps a slot from naming an argument
   its tool does not take. *)
let test_a_named_keeper_argument_is_a_tool_input () =
  let inputs_of (schema : Masc_domain.tool_schema) =
    match Yojson.Safe.Util.member "properties" schema.input_schema with
    | `Assoc properties -> List.map fst properties
    | _ -> []
  in
  (* The operator tools are published by masc.operator, which sits above
     Config, so [Config.raw_all_tool_schemas] does not hold them. Their schema
     is the embedded [config/tools/<name>.toml] definition that
     [Operator_tool_toml] reads. *)
  let inputs name =
    match
      List.find_opt
        (fun (schema : Masc_domain.tool_schema) -> String.equal schema.name name)
        Config.raw_all_tool_schemas
    with
    | Some schema -> Some (inputs_of schema)
    | None ->
      (match Tool_definition_embedded.find name with
       | Ok loaded -> Some (inputs_of loaded.Tool_definition_toml.schema)
       | Error (_ : string) -> None)
  in
  let not_taken name arguments =
    match inputs name with
    | None -> Some (name ^ ": no input schema")
    | Some taken ->
      (match List.filter (fun argument -> not (List.mem argument taken)) arguments with
       | [] -> None
       | _ :: _ as absent ->
         Some (Printf.sprintf "%s: %s is not an input" name (String.concat ", " absent)))
  in
  let refused =
    List.filter_map
      (fun (name, (_ : Tool_catalog.metadata)) ->
        match Tool_catalog.keeper_column name with
        | Some
            ( Keeper_access_scope.Names_keeper
                { argument; scope = (_ : Keeper_access_scope.t) }
            | Keeper_access_scope.Names_keeper_or_agent
                { argument; scope = (_ : Keeper_access_scope.t) } ) ->
          not_taken name [ argument ]
        | Some
            (Keeper_access_scope.Names_keeper_maybe_unregistered
               { argument; allowed_by; scope = (_ : Keeper_access_scope.t) }) ->
          not_taken name [ argument; allowed_by ]
        | Some
            ( Keeper_access_scope.No_keeper
            | Keeper_access_scope.Resolves_keeper
            | Keeper_access_scope.Carries_keepers
            | Keeper_access_scope.Own_keepers )
        | None -> None)
      Tool_catalog.explicit_metadata
  in
  Alcotest.(check (list string)) "every named Keeper argument is a tool input" [] refused
;;

(* [Tool_catalog.keeper_column] and the metadata table keep the last row of a
   name, so a second row of one name would replace the first silently. *)
let test_a_catalog_name_has_one_row () =
  let rec repeated = function
    | first :: (second :: _ as rest) when String.equal first second ->
      first :: repeated rest
    | (_ : string) :: rest -> repeated rest
    | [] -> []
  in
  let names = List.map fst Tool_catalog.explicit_metadata in
  Alcotest.(check (list string))
    "every catalog name has one row"
    []
    (List.sort_uniq String.compare (repeated (List.sort String.compare names)))
;;

let () =
  let open Alcotest in
  run
    "Tool_registry_consistency"
    [ ( "registry_sets"
      , [ test_case
            "schema inventory matches dispatch validation registry"
            `Quick
            test_schema_inventory_matches_dispatch_validation_registry
        ; test_case
            "every descriptor has an exact runtime schema"
            `Quick
            test_every_descriptor_has_exact_runtime_schema
        ; test_case
            "translated descriptors keep distinct runtime schemas"
            `Quick
            test_translated_descriptor_keeps_distinct_runtime_schema
        ; test_case "registered MCP calls run once inside the telemetry span"
            `Quick test_registered_mcp_calls
        ] )
    ; ( "workspace_tools"
      , [ test_case "workspace schemas route to Mod_state" `Quick
            test_workspace_schemas_route_to_state
        ; test_case "workspace schemas have ToolSpec metadata" `Quick
            test_workspace_schemas_have_tool_spec_metadata
        ; test_case "tag resolution requires exact ownership" `Quick
            test_tag_resolution_requires_exact_ownership
        ] )
    ; ( "keeper_tool_policy"
      , [ test_case
            "default metadata does not invent execution policy"
            `Quick
            test_default_metadata_has_no_implicit_execution_policy
        ; test_case
            "Keeper schemas have explicit execution policy"
            `Quick
            test_keeper_schemas_have_explicit_execution_policy
        ; test_case
            "every registered schema has catalog permission"
            `Quick
            test_every_registered_schema_has_catalog_permission
        ; Alcotest.test_case "registration keeps the catalog policy" `Quick
            test_registration_keeps_the_catalog_policy
        ; test_case
            "BrowserAct has mutating dispatch authority"
            `Quick
            test_browser_actions_have_mutating_dispatch_authority
        ; test_case
            "operator routes own dedicated hidden auth keys"
            `Quick
            test_route_auth_keys_are_dedicated_hidden_entries
        ] )
    ; ( "keeper_slot"
      , [ test_case
            "a named Keeper argument is a tool input"
            `Quick
            test_a_named_keeper_argument_is_a_tool_input
        ; test_case "a catalog name has one row" `Quick test_a_catalog_name_has_one_row
        ] )
    ]
;;
