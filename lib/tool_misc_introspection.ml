open Tool_args

type tool_result = Tool_result.result

let family_fields name =
  let open Tool_name in
  let family value = [ "family", `String value ] in
  if Option.is_some (Board_name.of_string name) then family "board"
  else if Option.is_some (Task_name.of_string name) then family "tasks"
  else if Option.is_some (Goal_name.of_string name) then family "goals"
  else []
;;

let strings values = `List (List.map (fun s -> `String s) values)

(* The embedded schemas, backend assignments and projection membership are
   immutable. Visibility, dispatch and rendered hints can change after boot. *)
let entries, surface_summary =
  let rows, summary = Capability_registry.inventory_from Config.raw_all_tool_schemas in
  let prepare (row : Capability_registry.inventory_row) =
    let fixed =
      [ "name", `String row.name
      ; "description", `String row.description
      ; "registered_schema", `Bool true
      ; "backend_tool_name", `String row.backend
      ; "domain", `String (Tool_domain.to_wire row.domain)
      ; "surfaces", strings (List.map Capability_registry.surface_to_string row.surfaces)
      ] @ family_fields row.name
    in
    row.name, fixed
  in
  List.map prepare rows, summary
;;

let tool_inventory_json inventory =
  let row (name, fields) =
    let doc_refs, prompt_hints = Tool_help_registry.references name in
    let registered = Option.is_some (Tool_dispatch.Snapshot.lookup_tag inventory name) in
    `Assoc
      (("dispatch_registered", `Bool registered)
       :: ("doc_refs", strings doc_refs)
       :: ("prompt_hints", strings prompt_hints)
       :: (Tool_catalog.inventory_metadata_to_fields inventory name @ fields))
  in
  `Assoc
    [ "count", `Int (List.length entries)
    ; "tools", `List (List.map row entries)
    ; "surface_summary", surface_summary ]
;;

let dashboard_tools ~public_names =
  let inventory = Tool_dispatch.Snapshot.current () in
  let tools = tool_inventory_json inventory in
  let usage = Tool_unified.summary_report ~inventory ~public_names () in
  tools, usage
;;

(* TEL-OK: read-only config introspection; tool-call telemetry is emitted by
   the shared dispatch wrapper, and this handler only formats Env_config JSON. *)
let handle_config ~tool_name ~start_time args : tool_result =
  let cat = get_string_opt args "category" in
  let json = Env_config_introspect.to_json_filtered ?cat () in
  Tool_result.make_ok ~tool_name ~start_time ~data:json ()
;;
