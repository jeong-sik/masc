open Alcotest

(** [Tool_capability] typed sum + Set tests.

    Verifies:
    - registration tracks omissions separately from explicit denials
    - the shipped catalog declares the capabilities its tools need *)

let test_absent_denied_and_granted () =
  let module C = Tool_catalog in
  let base = C.default_metadata ~required_permission:Masc_domain.CanAdmin in
  let each f = List.iter f [None; Some false; Some true] in
  each (fun readonly -> each (fun mcp_context_required -> each (fun idempotent ->
    let metadata = {base with readonly; mcp_context_required; idempotent} in
    let expected = [C.Read_only, readonly; C.Mcp_context_required, mcp_context_required;
                    C.Idempotent, idempotent] in
    let missing = List.filter_map (fun (kind, value) ->
      if Option.is_none value then Some kind else None) expected in
    List.iter (fun (kind, value) ->
      check bool "only true grants the declared capability" (value = Some true)
        (Tool_capability.allows metadata kind)) expected;
    match C.execution_policy_of_metadata ~tool_name:"test" metadata with
    | Ok policy ->
      check bool "all policy fields were present" true
        (Some policy.is_read_only = readonly
         && Some policy.mcp_context_required = mcp_context_required
         && Some policy.is_idempotent = idempotent)
    | Error (C.Missing_execution_policy {missing_axes; _}) ->
      check bool "only absent fields are incomplete" true
        (missing <> [] && List.sort compare missing = List.sort compare missing_axes))))

let test_catalog_capabilities () =
  let allows tool_name = Tool_capability.allows (Tool_catalog.metadata tool_name) in
  (check bool)
    "explicit read-only metadata grants Read_only"
    true
    (allows "tool_read_file" Read_only);
  (check bool)
    "tool_search_files grants Read_only"
    true
    (allows "tool_search_files" Read_only);
  (check bool)
    "explicit inline metadata grants Mcp_context_required"
    true
    (allows "masc_messages" Mcp_context_required)
;;

let () =
  Alcotest.run
    "RFC-0084 PR-4 Tool_capability typed"
    [ ( "tool-capability"
      , [ test_case "registration and dispatch agree on every policy" `Quick test_absent_denied_and_granted
        ; test_case "catalog-capabilities" `Quick test_catalog_capabilities
        ] )
    ]
;;
