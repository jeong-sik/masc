open Masc_tui_protocol

let snapshot ~observed_at tools : Wire_runtime.tools_dashboard_snapshot =
  let entry (name, description, calls, failures) : Wire_runtime.tool_catalog_entry =
    let observation : Wire_runtime.tool_observation =
      { observed_at; calls; failures; deferred = 0; duration_observed_count = 0; p95_ms = None }
    in
    { name; backend_name = name; description = Some description; public_names = []
    ; observation = Some observation; direct_call_allowed = None
    ; surfaces = []; domain = None; family = None; doc_refs = []
    ; visibility = Field_not_reported; required_permission = Field_not_reported }
  in
  { is_warming = false; entries = List.map entry tools
  ; total_calls = List.fold_left (fun total (_, _, calls, _) -> total + calls) 0 tools
  ; distinct_tools_called = List.length (List.filter (fun (_, _, n, _) -> n > 0) tools)
  ; registered_count = List.length tools
  ; effective_keeper_surface = None; volume_gc_summary = None; keeper_cleanup_summary = None }
