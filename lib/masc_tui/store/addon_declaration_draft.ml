open Masc_tui_core
open Masc_tui_protocol

let suggested_id (rt : Runtime_state.t) stem =
  let taken =
    match Observed.to_option rt.lane_addons with
    | None -> Runtime_state.String_set.empty
    | Some snap ->
        List.fold_left
          (fun taken (d : Wire_lane_addons.addon_declaration) ->
            Runtime_state.String_set.add d.id taken)
          Runtime_state.String_set.empty snap.declarations
  in
  let rec next index =
    let candidate = if index = 1 then stem else stem ^ "-" ^ string_of_int index in
    if Runtime_state.String_set.mem candidate taken then next (index + 1)
    else candidate
  in
  next 1

let filename id =
  if List.mem id [""; "."; ".."; ".toml"]
     || String.exists (function '/' | '\\' | '\000' .. '\031' | '\127' -> true | _ -> false) id
  then ""
  else if Filename.check_suffix id ".toml" then id
  else id ^ ".toml"

let create (m : Model.t) (preview : Wire_lane_addon_packages.addon_package_preview)
    ~(carried : Wire_lane_addon_packages.carried_package option) =
  let id = suggested_id m.runtime (String.trim preview.id) in
  let file_name = filename id in
  let source = match carried with
    | None -> "manifest_path", Otoml.TomlString preview.manifest_path
    | Some {name; _} -> "package", Otoml.TomlString name
  in
  let run_id, args = match carried with
    | None | Some {registration = None; _} -> "default", []
    | Some {name; registration = Some {run_id; arguments}} ->
        (* A new address must not inherit another installation's project folder. *)
        run_id, (if String.equal id name then arguments else [])
  in
  let arguments = match args with
    | [] -> []
    | values -> ["arguments", Otoml.TomlArray (List.map (fun arg -> Otoml.TomlString arg) values)]
  in
  let authority = match preview.execution with
    | Host_process -> ["operator_authority", Otoml.TomlBoolean true]
    | Container _ -> []
  in
  let study = Study_registration.offered ~carried preview in
  let binding =
    if study then []
    else ["binding", Otoml.TomlTable ["sources", Otoml.TomlArray []]]
  in
  let value = Otoml.Printer.to_string (Otoml.TomlTable
    (["id", Otoml.TomlString id; "run_id", Otoml.TomlString run_id; source]
     @ arguments
     @ authority
     @ binding))
  in
  let kind = Nav.Addon_decl_form { file_name; mode = `Create; expected_source_revision = None } in
  let next, commands = Nav_forms.open_inline_modal m kind in
  match next.inline_modal with
  | Some modal when Nav.equal_inline_action_kind kind modal.kind ->
      let fields = List.concat_map
        (fun (field : Model.modal_form_field) ->
          if not (String.equal field.key "source_text") then [field]
          else if study then
            let label = Say.make ~ko:"설치 정보 (TOML)" ~en:"Installation header (TOML)" in
            Study_registration.fields ~lang:m.lang @ [{field with value; label}]
          else [{field with value}])
        modal.fields
      in
      { next with inline_modal = Some {modal with fields; addon_preview_at_open = Some preview} }, commands
  | Some _ | None -> next, commands
