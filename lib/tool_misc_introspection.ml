open Tool_args

type tool_result = Tool_result.result

type entry =
  { name : string
  ; backend : string
  ; description : string
  ; domain : Tool_domain.t
  ; family : string option
  ; surfaces : Capability_registry.surface list
  ; dispatch_registered : bool
  ; metadata : Tool_catalog.metadata option
  ; doc_refs : string list
  ; prompt_hints : string list
  }

let family_of name =
  let open Tool_name in
  if Option.is_some (Board_name.of_string name) then Some "board"
  else if Option.is_some (Task_name.of_string name) then Some "tasks"
  else if Option.is_some (Goal_name.of_string name) then Some "goals"
  else None
;;

(* The embedded schemas, backend assignments and projection membership are
   fixed when the program is built. Metadata, dispatch and rendered help can
   change after boot, so [inventory] reads those each time. *)
let rows = Capability_registry.inventory_from Config.raw_all_tool_schemas

let inventory registry =
  List.map
    (fun (row : Capability_registry.inventory_row) ->
      let doc_refs, prompt_hints = Tool_help_registry.references row.name in
      { name = row.name
      ; backend = row.backend
      ; description = row.description
      ; domain = row.domain
      ; family = family_of row.name
      ; surfaces = row.surfaces
      ; dispatch_registered =
          Option.is_some (Tool_dispatch.Snapshot.lookup_tag registry row.name)
      ; metadata = Tool_dispatch.Snapshot.metadata registry row.name
      ; doc_refs
      ; prompt_hints
      })
    rows
;;

(* TEL-OK: read-only config introspection; tool-call telemetry is emitted by
   the shared dispatch wrapper, and this handler only formats Env_config JSON. *)
let handle_config ~tool_name ~start_time args : tool_result =
  let cat = get_string_opt args "category" in
  let json = Env_config_introspect.to_json_filtered ?cat () in
  Tool_result.make_ok ~tool_name ~start_time ~data:json ()
;;
