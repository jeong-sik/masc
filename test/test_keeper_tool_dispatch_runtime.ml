(* The masc_* tools route through the workspace dispatch ref, which
   Mcp_server_eio_execute fills from its own module initializer. Nothing
   else in this executable names that module, so the linker drops it and those
   tools fail before emitting anything. Naming one value links it. *)
let _links_workspace_dispatch_registration =
  Masc.Mcp_server_eio_execute.lane_access_for_caller

let () =
  Masc_test_deps.init_unified_tool_registry ();
  Alcotest.run "Keeper_tool_dispatch_runtime"
    (List.concat
       [ Test_keeper_tool_dispatch_runtime_gate.suites
       ; Test_keeper_tool_dispatch_runtime_calls.suites
       ; Test_keeper_tool_dispatch_runtime_surfaces.suites
       ; Test_keeper_tool_dispatch_runtime_publication.suites
       ; Test_keeper_tool_dispatch_runtime_storage.suites
       ; Test_keeper_tool_dispatch_runtime_approvals.suites
       ; Test_keeper_tool_dispatch_runtime_turns.suites
       ; Test_keeper_tool_dispatch_runtime_frozen.suites
       ])
