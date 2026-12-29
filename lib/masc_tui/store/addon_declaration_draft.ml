open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax

let vst = "vst-phrase"
let snapshot_key = "addon_snapshot_path"

let snapshot_binding ~lang ~read =
  let path = String.trim (read snapshot_key) in
  if path = "" then
    Error (Say.resolve lang (Say.make ~ko:"VST 스냅샷 파일 경로를 입력하세요."
      ~en:"Enter the path to the VST snapshot file."))
  else
    let source = Otoml.TomlTable [
      "source_id", Otoml.TomlString vst; "kind", Otoml.TomlString "snapshot_file";
      "path", Otoml.TomlString path;
    ] in
    Ok (Otoml.TomlTable ["sources", Otoml.TomlTableArray [source]])

let source_text ~lang ~fields ~read header =
  let has matches = List.exists (fun (f : Model.modal_form_field) -> matches f.key) fields in
  let guided =
    if has Study_registration.is_source then Some (Study_registration.package, Study_registration.binding)
    else if has (String.equal snapshot_key) then Some (vst, snapshot_binding)
    else None
  in
  match guided with
  | None -> Ok header
  | Some (package, build) ->
      let* binding = build ~lang ~read in
      let* doc =
        (try Otoml.Parser.from_string_result header with Otoml.Duplicate_key msg -> Error msg)
        |> Result.map_error Chat_secrets.scrub_secrets_in_text
      in
      let get field = Otoml.find_opt doc Fun.id [field] in
      if get "package" <> Some (Otoml.TomlString package)
         || Option.is_some (get "manifest_path") || Option.is_some (get "binding")
      then Error (Say.resolve lang (Say.make
        ~ko:("내장 " ^ package ^ "의 설치 정보만 적으세요. 입력 자료는 위에서 지정합니다.")
        ~en:("Keep the built-in " ^ package ^ " header. Set its sources above.")))
      else Ok (header ^ "\n" ^ Otoml.Printer.to_string (Otoml.TomlTable ["binding", binding]))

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
  let builtin = match carried, preview.execution with
    | Some {name; _}, Host_process -> if String.equal preview.id name then Some name else None
    | None, Host_process | (Some _ | None), Container _ -> None
  in
  let inputs =
    if builtin = Some Study_registration.package then Study_registration.fields ~lang:m.lang
    else if builtin = Some vst then
      [{ Model.key = snapshot_key; value = ""; required = true; secret = false;
         label = Say.make ~ko:"VST 스냅샷 경로 (선언 폴더 기준, ~ 그대로)" ~en:"VST snapshot.json path (relative to declaration, literal ~)" }]
    else []
  in
  let binding =
    if inputs <> [] then []
    else
      let records = if builtin = Some "theme-studio" then ["records", Otoml.TomlArray []] else [] in
      ["binding", Otoml.TomlTable (("sources", Otoml.TomlArray []) :: records)]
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
          else if inputs <> [] then
            let label = Say.make ~ko:"설치 정보 (TOML)" ~en:"Installation header (TOML)" in
            inputs @ [{field with value; label}]
          else [{field with value}])
        modal.fields
      in
      { next with inline_modal = Some {modal with fields; addon_preview_at_open = Some preview} }, commands
  | Some _ | None -> next, commands
