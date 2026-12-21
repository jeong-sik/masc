(* See the interface. *)

module R = Login_routes
module T = Patchbay_toml
module Store = Patchbay_patch_store

let error status message = R.json status [ "error", `String message ]

(* The Patchbay screen reads the patches again, as after a save or a
   deletion over GraphQL. *)
let announce_stored () = Workspace_dataset_event.announce Workspace_dataset_event.Patchbay
let config_root base_path = Store.config_root_of (Workspace.default_config base_path)

(* The caller as a save sees them, or [None] for one who may not save.
   GraphQL reads [editable] and [mine] for the same writer. *)
let writer_of (who : Auth_gate.authenticated) =
  if Result.is_ok (Auth_gate.holds who Masc_domain.CanBroadcast)
  then Some (Patchbay_caller.writer who)
  else None
;;

let patch_json ~writer (doc : T.patch_doc) =
  let editable =
    match writer with
    | None -> false
    | Some caller -> Result.is_ok (T.authorize_write ~caller ~existing:(Some doc) ~candidate:doc)
  in
  let authority =
    match doc.T.authority with
    | T.Operator_authority -> [ "authority", `String "operator" ]
    | T.Shared -> [ "authority", `String "shared" ]
    | T.Owned owner ->
      let mine =
        match writer with
        | Some (T.Operator me | T.Person me) -> T.Owner.equal me owner
        | Some T.Service | None -> false
      in
      [ "authority", `String "owned"; "owner", `String (T.Owner.to_string owner); "mine", `Bool mine ]
  in
  `Assoc
    ([ "patch_id", `String doc.T.id; "name", `String doc.T.name; "enabled", `Bool doc.T.enabled ]
     @ authority
     @ [ "editable", `Bool editable; "toml", `String (T.to_toml_string doc) ])
;;

(* A refused file by its id or file name. A refused directory is named by
   the folder, never by its host path; no detail is given, since a detail
   can name host paths. *)
let refused_json (refused : T.refused_patch) =
  let patch =
    match refused.T.reason with
    | T.Refused_dir_error -> "patches"
    | T.Refused_invalid_filename
    | T.Refused_io_error
    | T.Refused_not_regular_file
    | T.Refused_invalid_toml
    | T.Refused_invalid_schema
    | T.Refused_invalid_graph
    | T.Refused_walk_law
    | T.Refused_duplicate_id -> refused.T.id_or_file
  in
  `Assoc [ "patch", `String patch; "reason", `String (T.refused_reason_to_string refused.T.reason) ]
;;

let list ~base_path who =
  let scan =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        T.scan_dir ~config_root:(config_root base_path))
  in
  let writer = writer_of who in
  R.json
    R.Ok_200
    [ "patches", `List (List.map (patch_json ~writer) scan.T.active_patches)
    ; "refused_patches", `List (List.map refused_json scan.T.refused_patches)
    ]
;;

let save ~base_path who ~patch_id ~toml ~create_only =
  let caller = Patchbay_caller.writer who in
  let config = Workspace.default_config base_path in
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Store.save ~config ~caller ~create_only ~id:patch_id ~toml)
  with
  | Store.Saved doc ->
    announce_stored ();
    R.json R.Ok_200 [ "patch", patch_json ~writer:(Some caller) doc ]
  | Store.Save_validation_failure reason -> error R.Bad_request_400 reason
  | Store.Save_walk_law_failure refusals ->
    error
      R.Bad_request_400
      (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
  | Store.Save_authority_denied reason -> error R.Forbidden_403 reason
  | Store.Save_already_exists taken_id ->
    error R.Conflict_409 (Printf.sprintf "patch '%s' is already stored" taken_id)
  | Store.Save_storage_failure failure ->
    error
      R.Internal_error_500
      (Store.storage_failure_reason ~via:"masc_my_patch_save" ~caller ~outcome:`Saved failure)
;;

let delete ~base_path who ~patch_id =
  let caller = Patchbay_caller.writer who in
  let config = Workspace.default_config base_path in
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Store.delete ~config ~caller ~id:patch_id)
  with
  | Store.Deleted deleted_id ->
    announce_stored ();
    R.json R.Ok_200 [ "patch_id", `String deleted_id ]
  | Store.Delete_not_found missing_id ->
    error R.Not_found_404 (Printf.sprintf "patch '%s' is not stored" missing_id)
  | Store.Delete_authority_denied reason -> error R.Forbidden_403 reason
  | Store.Delete_validation_failure reason -> error R.Bad_request_400 reason
  | Store.Delete_storage_failure failure ->
    error
      R.Internal_error_500
      (Store.storage_failure_reason ~via:"masc_my_patch_delete" ~caller ~outcome:`Deleted failure)
;;
