(* See the interface. *)

module Routes = Slack_guest_routes
module Store = Patchbay_patch_store
module T = Patchbay_toml

open Result.Syntax
let template_id = "connector-path"

(* The seat the template gives the Keeper that takes the guests. *)
let host_seat = Patchbay_first_class.Mod_keeper "host"

(* What the caller answers, and what the log says. *)
let refuse refusal detail = Error (refusal, detail)

(* Who saves the patch: the owner of a person's Keeper, whose own patch opens
   it, or an operator. The zone judges the grant that follows by the same
   people ({!Authz_slack_guest.granters}). *)
let saver ~zone ~author engine_name =
  match Authz_zone.read zone with
  | Error uncertain -> refuse Routes.Patch_not_saved (Authz_zone.uncertain_detail uncertain)
  | Ok trusted ->
    let may_grant =
      List.exists
        (Authz_types.User_id.equal author)
        (Authz_slack_guest.granters trusted ~engine_name)
    in
    let me = T.Owner.of_string (Authz_types.User_id.to_string author) in
    let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    (match
       ( may_grant
       , Authz_keeper_state.engine_owner
           state.Authz_state.keepers
           (Authz_types.Engine_name.to_string engine_name) )
     with
     | true, Some Authz_keeper_state.Operator -> Ok (T.Operator me)
     | ( true
       , Some
           (Authz_keeper_state.Person
              ((_ : Authz_types.User_id.t), (_ : Authz_types.Keeper_id.t))) ) -> Ok (T.Person me)
     | true, None | false, (_ : Authz_keeper_state.engine_owner option) ->
       refuse
         Routes.Not_the_granter
         (Authz_types.User_id.to_string author ^ " may not let guests in to it"))
;;

let wires ~keeper_name (scan : T.scan_result) =
  match Patchbay_connector_path.message_path ~keeper_name ~writer:Guest scan.T.active_patches with
  | Patchbay_connector_path.Carried { patch = (_ : T.patch_doc); cable = (_ : Patchbay_signal.cable) }
  | Filtered _ | Turned_off (_ : T.patch_doc) -> true
  | Not_wired -> false
;;

let drawn_id_bytes = 8

(* The id is the Keeper's name behind the template's, which reads best on the
   rack. A name may take dots and underscores or be longer than a patch id, and
   whoever saves patches may have saved one under that id: the path then takes
   a drawn id, so nobody keeps a Keeper from its guests by holding its id. *)
let free_id ~keeper_name (scan : T.scan_result) =
  let prefix = template_id ^ "-" in
  let held id =
    List.exists (fun (patch : T.patch_doc) -> String.equal patch.T.id id) scan.T.active_patches
  in
  match T.validate_patch_id (prefix ^ keeper_name) with
  | Ok named when not (held named) -> named
  | Ok (_ : string) | Error (_ : string) -> Random_id.prefixed ~prefix ~bytes:drawn_id_bytes
;;

let patch_of_template ~id ~keeper_name ~caller =
  let is_template ({ patch; groups = _; card = _ } : Patchbay_templates.template) =
    String.equal patch.T.id template_id
  in
  match List.find_opt is_template (Patchbay_templates.shipped ()).templates with
  | None ->
    refuse Routes.Patch_not_saved (Printf.sprintf "this build offers no template %s" template_id)
  | Some { patch; groups = _; card = _ } ->
    (match
       Patchbay_reseat.reseat
         ~seat:host_seat
         ~occupant:(Patchbay_first_class.Mod_keeper keeper_name)
         patch
     with
     | Error refusal -> refuse Routes.Patch_not_saved (Patchbay_reseat.refusal_to_string refusal)
     | Ok seated ->
       Ok
         { seated with
           T.id
         ; name = Printf.sprintf "%s · %s" seated.T.name keeper_name
         ; enabled = true
         ; description =
             Printf.sprintf
               "%s에 초대받은 Slack 사용자의 요청과 답장을 연결합니다. 패치를 끄면 새 요청과 대기 중인 답장이 멈춥니다."
               keeper_name
         ; outside_text =
             (match caller with
              | T.Operator _ -> seated.T.outside_text
              | T.Person _ | T.Service -> [])
         ; authority =
             (match caller with
              | T.Operator (_ : T.Owner.t) -> T.Operator_authority
              (* The save writes whose patch it is. *)
              | T.Person (_ : T.Owner.t) | T.Service -> T.Shared)
         })
;;

let save ~config ~caller ~author (patch : T.patch_doc) =
  match
    Patchbay_patch_audit.change
      ~config
      ~actor:(Authz_types.User_id.to_string author)
      ~action:Audit_log.Save_patch
      ~patch_id:patch.T.id
      ~refusal:Patchbay_patch_audit.save_refusal
      (fun () ->
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Store.save
             ~config
             ~caller
             ~replaces:Store.Nothing
             ~id:patch.T.id
             ~toml:(T.to_toml_string patch)))
  with
  | Store.Saved (saved : T.patch_doc) ->
    Workspace_dataset_event.announce Workspace_dataset_event.Patchbay;
    Ok saved.T.id
  | Store.Save_already_exists patch_id | Store.Save_revision_conflict patch_id ->
    refuse Routes.Patch_not_saved (Printf.sprintf "patch '%s' was saved meanwhile" patch_id)
  | Store.Save_validation_failure reason
  | Store.Save_jack_refused reason
  | Store.Save_authority_denied reason -> refuse Routes.Patch_not_saved reason
  | Store.Save_walk_law_failure refusals ->
    refuse
      Routes.Patch_not_saved
      (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
  | Store.Save_storage_failure failure ->
    refuse
      Routes.Patch_not_saved
      (Store.storage_failure_reason ~via:"slack guest path" ~caller ~outcome:`Saved failure)
;;

let refused_files (scan : T.scan_result) =
  List.map
    (fun ({ id_or_file; reason; detail = _ } : T.refused_patch) ->
      { Routes.patch = Filename.basename id_or_file
      ; reason = T.refused_reason_to_string reason
      })
    scan.T.refused_patches
;;

(* By the rules and the law that a turn reads before each call
   ({!Keeper_outside_text}). *)
let guest_asks ~config_root ~keeper_name =
  match T.outside_text_rules_for ~config_root ~keeper_name with
  | Outside_text_laws.Rules_unread -> Routes.Asks_unread
  | Rules_read rules ->
    Asks
      (List.filter
         (fun kind -> List.exists (Outside_text_laws.rule_matches [ Guest ] kind) rules)
         Outside_text_vocabulary.askable_effects)
;;

(* Read as a guest's message and its answer are: a refused file that may hold
   either cable stops both. *)
let path_state ~base_path engine_name =
  let keeper_name = Authz_types.Engine_name.to_string engine_name in
  let config_root = Store.config_root_of (Workspace.default_config base_path) in
  let scan, read, asks =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let reads side =
        Result.is_ok
          (Patchbay_connector_path.read
             ~config_root
             ~keeper_name
             ~writer:Outside_text_laws.Guest
             side)
      in
      ( T.scan_dir ~config_root
      , reads `Message && reads `Answer
      , guest_asks ~config_root ~keeper_name ))
  in
  if not read
  then Routes.Path_unreadable (refused_files scan)
  else (
    match Patchbay_connector_gate.connector_path_shut ~keeper_name scan.T.active_patches with
    | None ->
      (match
         Patchbay_connector_path.message_path ~keeper_name ~writer:Guest scan.T.active_patches,
         Patchbay_connector_path.answer_path ~keeper_name ~writer:Guest scan.T.active_patches
       with
       | Patchbay_connector_path.Carried { patch; cable = request }, Carried { cable; _ } ->
         Routes.Path_open
           { patch_id = patch.T.id
           ; mention_list = Option.is_some (Patchbay_signal.slack_mentions request.filter)
           ; asks
           ; reviewed =
               Option.is_some (Patchbay_first_class.connector_review cable.Patchbay_signal.from_jack)
           }
       | Filtered patch, _ | _, Filtered patch -> Path_writer_filtered { patch_id = patch.T.id }
       | Turned_off patch, _ | _, Turned_off patch -> Path_off { patch_id = patch.T.id }
       | Not_wired, _ | _, Not_wired -> Path_not_wired)
    | Some Patchbay_connector_gate.Connector_path_unread -> Path_unreadable (refused_files scan)
    | Some Connector_path_not_wired ->
      (* {!opened} saves no path while a file is refused. *)
      (match refused_files scan with
       | [] -> Path_not_wired
       | files -> Path_unreadable files)
    | Some (Connector_path_off { patch_id }) -> Path_off { patch_id }
    | Some (Connector_path_not_vouched { patch_id; reason }) ->
      if reason = Patchbay_passage.Writer_filtered
      then Path_writer_filtered { patch_id }
      else Path_not_vouched { patch_id })
;;

let opened ~base_path ~zone ~author engine_name =
  let keeper_name = Authz_types.Engine_name.to_string engine_name in
  let* caller = saver ~zone ~author engine_name in
  let config = Workspace.default_config base_path in
  let scan () =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      T.scan_dir ~config_root:(Store.config_root_of config))
  in
  let found = scan () in
  if wires ~keeper_name found
  then Ok ()
  else (
    match found.T.refused_patches with
    | (_ : T.refused_patch) :: (_ : T.refused_patch list) as refused ->
      refuse
        Routes.Patches_refused
        ("no patch wires it, and one of these refused patches may: "
         ^ String.concat ", " (List.map (fun (r : T.refused_patch) -> r.T.id_or_file) refused))
    | [] ->
      let* patch = patch_of_template ~id:(free_id ~keeper_name found) ~keeper_name ~caller in
      (match save ~config ~caller ~author patch with
       | Ok patch_id ->
         Log.Server.info "Slack guest path opened keeper=%s patch=%s" keeper_name patch_id;
         Ok ()
       | Error _ as refused ->
         (* A path saved after the scan refuses this one, and it stands. *)
         if wires ~keeper_name (scan ()) then Ok () else refused))
;;

let open_path ~base_path ~zone ~author engine_name =
  Result.map_error
    (fun (refusal, detail) ->
      Log.Server.warn
        "Slack guest path not opened keeper=%s: %s"
        (Authz_types.Engine_name.to_string engine_name)
        detail;
      refusal)
    (opened ~base_path ~zone ~author engine_name)
;;
