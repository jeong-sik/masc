(* See the interface. *)

module R = Login_routes
module T = Patchbay_toml
module Store = Patchbay_patch_store
module Offered = Patchbay_offered_jacks
module In_jacks = Patchbay_offered_in_jacks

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

let undelivered_json (cable : Patchbay_keeper_delivery.undelivered_cable) =
  `Assoc
    [ "cable_id", `String cable.Patchbay_keeper_delivery.cable_id
    ; "to", `String (Patchbay_first_class.in_jack_to_string cable.Patchbay_keeper_delivery.to_jack)
    ; "reason", `String (Patchbay_passage.not_delivered_to_string cable.Patchbay_keeper_delivery.reason)
    ]
;;

(* A stored patch as the tools give it. It looks for the definition of each
   Keeper a cable names, so it runs on the IO pool. Whose Keeper that is comes
   from [trusted], the records that judged this request. *)
let patch_json ~base_path ~trusted ~writer (doc : T.patch_doc) =
  let reading = Runtime_account_access.reading_of_trusted trusted in
  let undelivered =
    Patchbay_keeper_delivery.undelivered_cables ~config:(Workspace.default_config base_path) ~reading doc
  in
  let editable =
    match writer with
    | None -> false
    | Some caller ->
      Result.is_ok
        (T.authorize_write
           ~receiver:(Patchbay_keeper_delivery.keeper_receiver_in reading)
           ~caller
           ~existing:(Some doc)
           ~candidate:doc)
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
  let toml = T.to_toml_string doc in
  `Assoc
    ([ "patch_id", `String doc.T.id; "name", `String doc.T.name; "enabled", `Bool doc.T.enabled ]
     @ authority
     @ [ "editable", `Bool editable
       ; "undelivered_cables", `List (List.map undelivered_json undelivered)
       ; "revision", `String (Agent_core_sha256.to_hex (Store.revision_of_canonical_toml toml))
       ; "toml", `String toml
       ])
;;

(* A refused file by its id or file name. A refused directory is named by
   its folder [dir], never by its host path; no detail is given, since a
   detail can name host paths. *)
let refused_name ~dir (reason : T.refused_reason) id_or_file =
  match reason with
  | T.Refused_dir_error -> dir
  | T.Refused_invalid_filename
  | T.Refused_io_error
  | T.Refused_not_regular_file
  | T.Refused_invalid_toml
  | T.Refused_invalid_schema
  | T.Refused_invalid_graph
  | T.Refused_walk_law
  | T.Refused_duplicate_id -> id_or_file
;;

let refused_json (refused : T.refused_patch) =
  `Assoc
    [ "patch", `String (refused_name ~dir:"patches" refused.T.reason refused.T.id_or_file)
    ; "reason", `String (T.refused_reason_to_string refused.T.reason)
    ]
;;

let list ~base_path ~trusted who =
  let reader = Lane_addon_visibility.reader_of_request who in
  let patches, refused =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        let scan = T.scan_dir ~config_root:(config_root base_path) in
        let visible =
          List.filter (Patchbay_caller.can_read ~access:reader.access) scan.T.active_patches
        in
        ( List.map (patch_json ~base_path ~trusted ~writer:(writer_of who)) visible
        , List.map refused_json scan.T.refused_patches ))
  in
  R.json R.Ok_200 [ "patches", `List patches; "refused_patches", `List refused ]
;;

let save_over ~base_path ~trusted who ~patch_id ~toml ~replaces =
  let caller = Patchbay_caller.writer who in
  let config = Workspace.default_config base_path in
  match
    Patchbay_patch_audit.change
      ~config
      ~actor:(Auth_gate.actor_of_principal who.Auth_gate.principal)
      ~action:Audit_log.Save_patch
      ~patch_id
      ~refusal:Patchbay_patch_audit.save_refusal
      (fun () ->
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Store.save ~config ~caller ~replaces ~id:patch_id ~toml))
  with
  | Store.Saved doc ->
    announce_stored ();
    let patch =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          patch_json ~base_path ~trusted ~writer:(Some caller) doc)
    in
    R.json R.Ok_200 [ "patch", patch ]
  | Store.Save_validation_failure reason -> error R.Bad_request_400 reason
  | Store.Save_jack_refused reason ->
    error
      R.Bad_request_400
      (reason
       ^ ". masc_my_patch_jacks lists the jacks a cable may name, and says which of them \
          something sends on.")
  | Store.Save_walk_law_failure refusals ->
    error
      R.Bad_request_400
      (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
  | Store.Save_authority_denied reason -> error R.Forbidden_403 reason
  | Store.Save_already_exists taken_id ->
    error R.Conflict_409 (Printf.sprintf "patch '%s' is already stored" taken_id)
  | Store.Save_revision_conflict changed_id ->
    error
      R.Conflict_409
      (Printf.sprintf
         "patch '%s' is not at the revision you read: it was saved again or deleted since. \
          Nothing was written. Read it again with masc_my_patches, make your change in that \
          toml, and save it with that revision."
         changed_id)
  | Store.Save_storage_failure failure ->
    error
      R.Internal_error_500
      (Store.storage_failure_reason ~via:"masc_my_patch_save" ~caller ~outcome:`Saved failure)
;;

let save ~base_path ~trusted who ~patch_id ~toml ~create_only ~expected_revision =
  match Store.replacement ~create_only ~expected_revision with
  | None ->
    error
      R.Bad_request_400
      "create_only is for a patch that was never saved, and expected_revision for one you read: send one of them."
  | Some replaces -> save_over ~base_path ~trusted who ~patch_id ~toml ~replaces
;;

let delete ~base_path who ~patch_id ~expected_revision =
  let caller = Patchbay_caller.writer who in
  let config = Workspace.default_config base_path in
  match
    Patchbay_patch_audit.change
      ~config
      ~actor:(Auth_gate.actor_of_principal who.Auth_gate.principal)
      ~action:Audit_log.Delete_patch
      ~patch_id
      ~refusal:Patchbay_patch_audit.delete_refusal
      (fun () ->
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Store.delete ~config ~caller ~id:patch_id ~expected_revision))
  with
  | Store.Deleted deleted_id ->
    announce_stored ();
    R.json R.Ok_200 [ "patch_id", `String deleted_id ]
  | Store.Delete_not_found missing_id ->
    error R.Not_found_404 (Printf.sprintf "patch '%s' is not stored" missing_id)
  | Store.Delete_revision_conflict changed_id ->
    error
      R.Conflict_409
      (Printf.sprintf
         "Patch '%s' changed. Read it again with masc_my_patches before deleting."
         changed_id)
  | Store.Delete_authority_denied reason -> error R.Forbidden_403 reason
  | Store.Delete_validation_failure reason -> error R.Bad_request_400 reason
  | Store.Delete_storage_failure failure ->
    error
      R.Internal_error_500
      (Store.storage_failure_reason ~via:"masc_my_patch_delete" ~caller ~outcome:`Deleted failure)
;;

(* Whose patch saves a cable from an out jack or into an in jack. At a jack
   that takes a patch vouching for its Keeper, a person's patch names only
   that person's own Keepers. *)
let authority_fields (authority : Patchbay_first_class.port_authority) =
  let operator_only, own_keeper_only =
    match authority with
    | Patchbay_first_class.Any_patch -> false, false
    | Patchbay_first_class.Vouching_patch -> false, true
    | Patchbay_first_class.Operator_patch -> true, false
  in
  [ "operator_only", `Bool operator_only; "own_keeper_only", `Bool own_keeper_only ]
;;

(* A jack as a cable names it, or its port alone. [produced] says something
   sends on an out jack outside a patch. *)
let out_row (key, text) (view : Offered.out_jack_view) =
  `Assoc
    ([ key, `String text; "produced", `Bool view.Offered.produced ]
     @ authority_fields (Offered.out_jack_authority view.Offered.jack))
;;

let in_row (key, text) ~authority = `Assoc ((key, `String text) :: authority_fields authority)

let jacks_fields (jacks : In_jacks.jacks) =
  [ ( "out_jacks"
    , `List
        (List.map
           (fun (view : Offered.out_jack_view) ->
              out_row ("jack", Patchbay_first_class.out_jack_to_string view.Offered.jack) view)
           jacks.In_jacks.out_jacks) )
  ; ( "in_jacks"
    , `List
        (List.map
           (fun (view : In_jacks.in_jack_view) ->
              in_row
                ("jack", Patchbay_first_class.in_jack_to_string view.In_jacks.in_jack)
                ~authority:view.In_jacks.authority)
           jacks.In_jacks.in_jacks) )
  ; ( "in_jack_forms"
    , `List
        (List.map
           (fun form ->
              in_row
                ("form", In_jacks.in_jack_form_to_string form)
                ~authority:(In_jacks.in_jack_form_authority form))
           jacks.In_jacks.in_jack_forms) )
  ]
;;

let addresses_json modules =
  `List (List.map (fun target -> `String (Patchbay_first_class.module_addr_to_string target)) modules)
;;

(* The modules with the same ports, and the ports once for all of them. *)
let module_group_json (group : In_jacks.module_group) =
  let jacks = group.In_jacks.jacks_of_first in
  `Assoc
    [ "addresses", addresses_json group.In_jacks.modules
    ; ( "out_ports"
      , `List
          (List.map
             (fun (view : Offered.out_jack_view) ->
                out_row
                  ("port", In_jacks.out_port_to_string view.Offered.jack.Patchbay_first_class.port)
                  view)
             jacks.In_jacks.out_jacks) )
    ; ( "in_ports"
      , `List
          (List.map
             (fun (view : In_jacks.in_jack_view) ->
                in_row
                  ( "port"
                  , In_jacks.in_port_to_string view.In_jacks.in_jack.Patchbay_first_class.port )
                  ~authority:view.In_jacks.authority)
             jacks.In_jacks.in_jacks) )
    ; ( "in_port_forms"
      , `List
          (List.map
             (fun form ->
                in_row
                  ("form", In_jacks.in_port_form_to_string form)
                  ~authority:(In_jacks.in_jack_form_authority form))
             jacks.In_jacks.in_jack_forms) )
    ]
;;

(* A group file the reading refused, as [refused_json] shows a patch. *)
let refused_group_json (refused : Offered.refused_file) =
  `Assoc
    [ "group", `String (refused_name ~dir:"groups" refused.Offered.reason refused.Offered.id_or_file)
    ; "reason", `String (T.refused_reason_to_string refused.Offered.reason)
    ]
;;

(* An add-on issue by the add-on's id, or by the name of its file, never by
   the host path. No detail is given, since a detail can name host paths. *)
let refused_addon_json (refused : Offered.refused_addon) =
  let issue = refused.Offered.addon_issue in
  let addon =
    match issue.Lane_addon_config.id with
    | Some id -> id
    | None -> Filename.basename issue.Lane_addon_config.source_path
  in
  `Assoc
    [ "addon", `String addon
    ; "reason", `String (T.refused_reason_to_string refused.Offered.addon_reason)
    ]
;;

let catalog_fields ~config ~access offer =
  [ "modules", `List (List.map module_group_json (In_jacks.module_groups offer))
  ; "finished_goals", addresses_json (In_jacks.finished_goals offer)
  ; "addons", addresses_json (In_jacks.addon_modules offer)
  ; "tools", `List (List.map (fun name -> `String name) (In_jacks.tool_names offer))
  ; ( "unread_stores"
    , `List
        (List.map
           (fun store -> `String (Offered.unread_store_to_string store))
           offer.Offered.unread_stores) )
  ; ( "refused_groups"
    , `List
        (List.map
           refused_group_json
           (Offered.refused_groups ~config_root:(Store.config_root_of config) offer.Offered.group_scan)) )
  ; ( "refused_addons"
    , `List (List.map refused_addon_json (Offered.refused_addons ~access offer.Offered.addon_config)) )
  ]
;;

let offered ~config who =
  let reader = Lane_addon_visibility.reader_of_request who in
  reader.access, Offered.load ~config ~reader
;;

let jacks ~base_path who ~module_ =
  let config = Workspace.default_config base_path in
  (* The reading GraphQL [patchbay] makes for the same caller. *)
  let offer () =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        offered ~config who)
  in
  match module_ with
  | None ->
    let access, offer = offer () in
    R.json R.Ok_200 (catalog_fields ~config ~access offer)
  | Some raw ->
    (match Patchbay_first_class.parse_module_addr raw with
     | Error reason -> error R.Bad_request_400 reason
     | Ok target ->
       (match In_jacks.jacks_at (snd (offer ())) target with
        | Some jacks -> R.json R.Ok_200 (jacks_fields jacks)
        | None ->
          error
            R.Not_found_404
            (Printf.sprintf
               "the server offers you no module '%s'. masc_my_patch_jacks without module lists \
                the modules it offers you, and what it could not read."
               (Patchbay_first_class.module_addr_to_string target))))
;;
