open Result.Syntax

type purpose = Listing | Editing | Rechecking

let shared_addon ~purpose ~config ~installation_id =
  let owner_of = match purpose with
    | Listing | Rechecking -> Lane_addon_installation_keeper.installation_keeper_owner_now
    | Editing -> Lane_addon_installation_keeper.installation_keeper_owner in
  let* owner = owner_of ~config ~installation_id in
  match owner with
  | None -> Ok true
  | Some keeper ->
    (match Keeper_access.operator_edits_definition ~keeper with
     | Ok () -> Ok true
     | Error Persons_keeper -> Ok false
     | Error (Authorization_unread as err) ->
       Error (Keeper_access.definition_refusal_to_string ~keeper err))
;;

(* An unreadable patch may contain a competing or necessary cable. *)
let active_patches ~config =
  let config_root = Patchbay_patch_store.config_root_of config in
  let scan = Patchbay_toml.scan_dir ~config_root in
  match scan.refused_patches with
  | _ :: _ -> Error "일부 패치를 읽지 못해 전달 경로를 확인할 수 없습니다."
  | [] -> Ok scan.active_patches
;;

let projected ~config bundle =
  let* current = active_patches ~config in
  match Settings_bundle.find_section bundle Settings_item.Patches with
  | None -> Ok current
  | Some section ->
    let* incoming = Masc_result_list.map Server_workflow_toml.read_patch section.documents in
    let replaced (stored : Patchbay_toml.patch_doc) =
      List.exists (fun (patch : Patchbay_toml.patch_doc) -> String.equal stored.id patch.id) incoming
    in
    Ok (incoming @ List.filter (fun p -> not (replaced p)) current)
;;

let recorded ~config ~agent (selection : Server_settings_apply.chosen) requested =
  let module Apply = Server_settings_apply in
  Eio.Cancel.protect (fun () ->
    let outcome =
      match requested () with
      | Ok outcome -> outcome
      | Error reason -> Apply.Refused reason
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception exn -> Apply.Unconfirmed (Printexc.to_string exn)
    in
    Apply.record ~config ~agent ~item:(Settings_item.to_string selection.item)
      ~name:selection.name outcome;
    { Apply.chosen = selection; outcome })
;;
