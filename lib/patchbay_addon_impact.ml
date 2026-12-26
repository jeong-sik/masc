module F = Patchbay_first_class
module Offered = Patchbay_offered_jacks

type reference = { name : string; detail : string }

type t = {
  inputs : string list;
  outputs : string list;
  references : reference list;
  complete : bool;
}

let preview package =
  let inputs, outputs = Offered.package_ports package in
  List.map Patchbay_offered_in_jacks.in_port_to_string inputs,
  List.map Patchbay_offered_in_jacks.out_port_to_string outputs

(* A card may be mounted or pinned to a bay without any cable. Cables still
   name their modules when an installation stops offering a port. *)
let reference owner (doc : Patchbay_toml.patch_doc) =
  let here = F.equal_module_addr owner in
  let cable (c : Patchbay_signal.cable) =
    if here c.from_jack.owner || here c.to_jack.target then
      Some (Printf.sprintf "%s (%s → %s)" c.id
              (F.out_jack_to_string c.from_jack) (F.in_jack_to_string c.to_jack))
    else None
  in
  let pin (bay : Patchbay_bay_layout.bay_pin) =
    if List.exists here bay.modules then Some ("베이 " ^ bay.title) else None
  in
  let mounted = if List.exists here doc.mounted then ["카드 고정"] else [] in
  match List.filter_map cable doc.cables @ mounted @ List.filter_map pin doc.bays with
  | [] -> None
  | _ :: _ as links ->
      let state = if doc.enabled then "켜짐" else "꺼짐" in
      Some { name = doc.id; detail = String.concat " · " (doc.name :: state :: links) }

(* A visible installation does not grant access to the other end of a
   cable. A non-operator sees only the offered jacks, after visibility of
   this revision has been resolved through all its upstream declarations. *)
let offer ~base_path ~config_root ~access (d : Lane_addon_config.declaration) =
  let candidates =
    match access with
    | Lane_addon_sources.Operator_configuration -> [d]
    | Keeper _ | Unauthenticated ->
        let snapshot = Offered.load_addon_config ~base_path ~config_root in
        let current (row : Lane_addon_config.declaration) =
          String.equal d.id row.id && String.equal d.run_id row.run_id
          && String.equal d.source_revision row.source_revision
          && String.equal d.revision row.revision
        in
        if snapshot.complete && List.exists current snapshot.declarations
        then snapshot.declarations else []
  in
  let visible = Offered.visible_declarations ~access candidates in
  let rings = Offered.rings_outside_patch ~installed:(Offered.installed_addons visible) in
  Offered.addon_port_views ~rings visible
  |> List.find_opt (fun (view : Offered.addon_port_view) ->
         String.equal d.run_id view.run_id && String.equal d.id view.installation_id)

let read ~(config : Workspace.config) ~access ~declaration =
  let config_root = Patchbay_patch_store.config_root_of config in
  match offer ~base_path:config.base_path ~config_root ~access declaration with
  | None -> { inputs = []; outputs = []; references = []; complete = false }
  | Some view ->
      let references, complete =
        match access with
        | Lane_addon_sources.Keeper _ | Unauthenticated -> [], false
        | Operator_configuration ->
            let owner = F.Mod_addon { run_id = view.run_id; installation_id = view.installation_id } in
            let scan = Patchbay_toml.scan_dir ~config_root in
            List.filter_map (reference owner) scan.active_patches, scan.refused_patches = []
      in
      { inputs = view.addon_in_ports; outputs = view.addon_out_ports; references; complete }
