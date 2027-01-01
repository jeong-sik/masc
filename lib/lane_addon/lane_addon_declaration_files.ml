open Lane_addon_types
open Result.Syntax

let configuration_directory config =
  let resolution = Config_dir_resolver.resolve_for_base_path ~base_path:config.Workspace.base_path in
  Lane_addon_config.directory ~config_root:resolution.config_root.path

let authorize_document m ~workspace ~access (document : Lane_addon_declaration.document) =
  match access with
  | Lane_addon_sources.Operator_configuration -> Ok ()
  | (Keeper _ | Unauthenticated) when document.storage_private ->
      Error {Lane_addon_declaration.code=Invalid_request;
        message="Lane declaration is unavailable to this caller";current=None}
  | Keeper _ | Unauthenticated ->
      let* ownership = Lane_addon_instance.offload (fun () -> Lane_addon_document_owner.read
        ~root:(Lane_addon_store.root m.Lane_addon_instance.store) ~source_path:document.source_path)
        |> Result.map_error (fun message -> {Lane_addon_declaration.code=Io_error;message;current=None}) in
      match ownership with
      | Some owner ->
          (match access with
           | Keeper keeper when Lane_addon_document_owner.permits owner ~keeper
               ~source_revision:document.source_revision -> Ok ()
           | Keeper _ | Unauthenticated | Operator_configuration ->
               Error {Lane_addon_declaration.code=Invalid_request;
                 message="Lane declaration is unavailable to this caller";current=None})
      | None ->
      let* binding = document.binding |> Option.to_result
        ~none:{Lane_addon_declaration.code=Invalid_request;
          message="Lane declaration is unavailable to this caller";current=None} in
      let* () = Lane_addon_sources.authorize ~workspace ~access binding
        |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
      let* visibility = Lane_addon_binding_visibility.binding_visibility m ~access binding
        |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
      Lane_addon_visibility.require_read access visibility
        |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None})

let read_declaration ?(access = Lane_addon_sources.Unauthenticated) ~config json = Eio_context.run_on_owner_domain (fun () ->
  let directory = configuration_directory config in
  let operator_directory = match access with
    | Lane_addon_sources.Operator_configuration -> Some directory
    | Keeper _ | Unauthenticated -> None in
  let* source_path = Lane_addon_declaration.read_request ?operator_directory json in
  let m = Lane_addon_instance.manager config in
  Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
    let denied = {Lane_addon_declaration.code=Invalid_request;
      message="Lane declaration is unavailable to this caller";current=None} in
    let* document = Lane_addon_instance.offload (fun () -> Lane_addon_declaration.read ~packages:(Lane_addon_instance.carried_packages m) ~workspace:m.Lane_addon_instance.base_path ~directory ~source_path)
      |> Result.map_error (fun error -> match access, error.Lane_addon_declaration.code with
        | (Keeper _ | Unauthenticated), Not_found -> denied
        | ((Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated), (Lane_addon_declaration.Invalid_request | (Lane_addon_declaration.Revision_conflict | (Lane_addon_declaration.Invalid_declaration | Lane_addon_declaration.Io_error))))
        | (Lane_addon_sources.Operator_configuration, _) -> error) in
    let* () = authorize_document m ~workspace:config.Workspace.base_path ~access document
      |> Result.map_error (fun error -> match access with
        | Lane_addon_sources.Operator_configuration -> error
        | Keeper _ | Unauthenticated -> denied) in
    Ok (Lane_addon_declaration.document_to_json document)))

type publication =
  | Verified of Lane_addon_declaration.receipt
  | Owner_unconfirmed of Lane_addon_declaration.receipt
let declaration_writer_key = Eio.Fiber.create_key ()
let save_declaration_receipt ?(access = Lane_addon_sources.Unauthenticated) ~config json = Eio_context.run_on_owner_domain (fun () ->
  let write = Option.value ~default:Lane_addon_declaration.write
    (Eio.Fiber.get declaration_writer_key) in
  let* request = Lane_addon_declaration.write_request json in
  let directory = configuration_directory config in
  let m = Lane_addon_instance.manager config in
  Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
    let* () = match Lane_addon_instance.offload (fun () -> Lane_addon_declaration.read ~packages:(Lane_addon_instance.carried_packages m) ~workspace:m.Lane_addon_instance.base_path ~directory
      ~source_path:(Filename.concat directory request.file_name)) with
      | Ok current ->
          let* () = authorize_document m ~workspace:config.Workspace.base_path ~access current in
          (* Text that is not a TOML table carries no line, and the document
             check above already left it to the operator. *)
          (match Lane_addon_config.source_authority current.source_text with
           | Ok authority -> Lane_addon_operator_authority.change_declaration_file ~access authority
               |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None})
           | Error _ -> Ok ())
      | Error {Lane_addon_declaration.code=Not_found;_} -> Ok ()
      | Error ({Lane_addon_declaration.code=Invalid_request | Revision_conflict | Invalid_declaration | Io_error;_} as error) -> Error error in
    let* () = match access, request.change with
      | Lane_addon_sources.Operator_configuration,
          (Lane_addon_declaration.Create _ | Save _ | Remove _) -> Ok ()
      (* A removal carries no text to check. The file it deletes is one this
         caller may change, as the check above found. *)
      | (Keeper _ | Unauthenticated), Remove _ -> Ok ()
      | (Keeper _ | Unauthenticated),
          (Create {source_text} | Save {source_text; expected_source_revision = _}) ->
          let* declaration = Lane_addon_instance.offload (fun () -> Lane_addon_config.load_source ~packages:(Lane_addon_instance.carried_packages m)
            ~manifest_scope:(Lane_addon_config.Within_workspace config.Workspace.base_path)
            ~source_path:(Filename.concat directory request.file_name) ~source_text)
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_declaration;message;current=None}) in
          let* () = match declaration.authority with
            | Lane_addon_config.Unmarked -> Ok ()
            | Operator_marked -> Error {Lane_addon_declaration.code=Invalid_request;
                message=Lane_addon_operator_authority.operator_authority_is_operator_only;current=None} in
          let* () = if declaration.package.shared_storage then
              Error {Lane_addon_declaration.code=Invalid_request;
                message="shared storage requires operator_authority = true";current=None}
            else Ok () in
          let* () = Lane_addon_operator_authority.authorize_execution ~access declaration.package
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          let* () = Lane_addon_sources.authorize ~workspace:config.Workspace.base_path ~access declaration.binding
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          (* Reconcile gives this unmarked declaration
             the least authority that could have saved it, and that authority
             holds no record grant (RFC lane-declaration-operator-authority
             3.2). Refusing here says so before the file is written. *)
          let* (_ : Lane_addon_records.grant list) =
            Lane_addon_records.grants ~operator_owned:false declaration.binding
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          let* visibility = Lane_addon_binding_visibility.binding_visibility m ~access declaration.binding
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          (* Reconcile reads these unmarked bytes with the table's authority;
             a binding it refuses is refused before it is written. *)
          let* (_ : Lane_addon_operator_authority.declared_authority) =
            Lane_addon_operator_authority.declared_authority Lane_addon_config.Unmarked visibility
            |> Result.map_error (fun message -> {Lane_addon_declaration.code=Invalid_request;message;current=None}) in
          Ok () in
    let source_path = Filename.concat directory request.file_name in
    let ownership_error message = {Lane_addon_declaration.code=Io_error;message;current=None} in
    let* receipt = Lane_addon_instance.offload (fun () -> write ~packages:(Lane_addon_instance.carried_packages m) ~workspace:m.Lane_addon_instance.base_path ~directory request)
      |> Result.map_error (fun error -> match access with
          | Lane_addon_sources.Operator_configuration -> error
          | Keeper _ | Unauthenticated -> {error with Lane_addon_declaration.current=None}) in
    (* The owner on record was for the bytes this request replaced or removed.
       Reconcile names one again when only one Keeper may read the new ones. *)
    let revoke_owner () = Lane_addon_document_owner.revoke ~root:(Lane_addon_store.root m.Lane_addon_instance.store) ~source_path
      |> Result.map_error ownership_error in
    let finish () = match receipt.state with
      | Lane_addon_declaration.Removed -> Lane_addon_instance.offload revoke_owner
      | Created | Saved | Unchanged ->
          let* () = Lane_addon_instance.offload (fun () ->
            let* observed = Lane_addon_declaration.read ~packages:(Lane_addon_instance.carried_packages m) ~workspace:m.Lane_addon_instance.base_path ~directory ~source_path in
            if not (Agent_core_sha256.equal observed.source_revision receipt.document.source_revision)
            then Error (ownership_error "declaration changed before shared ownership withdrawal")
            else revoke_owner ()) in
          authorize_document m ~workspace:config.Workspace.base_path ~access receipt.document in
    (* File publication precedes the owner ledger. Even an interrupted
       follow-up must leave the configuration service a reason to reread. *)
    match Fun.protect ~finally:m.Lane_addon_instance.configuration_nudge finish with
    | Ok () -> Ok (Verified receipt)
    | Error _ ->
        Log.Misc.warn "Lane declaration published but ownership could not be confirmed";
        Ok (Owner_unconfirmed receipt)))

let save_declaration ?(access = Lane_addon_sources.Unauthenticated) ~config json =
  let* publication = save_declaration_receipt ~access ~config json in
  match publication with
  | Verified receipt -> Ok (Lane_addon_declaration.receipt_to_json receipt)
  | Owner_unconfirmed receipt ->
      let include_document = match access with
        | Lane_addon_sources.Operator_configuration -> true
        | Keeper _ | Unauthenticated -> false in
      Ok (Lane_addon_declaration.receipt_to_json ~owner_recheck_required:true ~include_document receipt)

(* Explicit removal edits the desired configuration. Otherwise the next
   reconciliation would legitimately create the just-detached observer again. *)
(* Reads the directory and says which file removes this installation's
   declaration, if any. Detach asks this before it stops anything, so a
   declaration that changed or became invalid since it was applied is refused
   while the worker still runs. *)
type candidate = Missing | New_revision | Checked of Lane_addon_config.declaration

let removable_declaration ~packages ~access ~workspace ~directory (owner : Lane_addon_retained_binding.configuration_owner) =
  let snapshot = Lane_addon_config.load ~packages ~workspace ~directory in
  if not snapshot.complete then Error "Lane configuration directory could not be read; removal was not applied"
  else
    let matches = List.filter (fun (d : Lane_addon_config.declaration) -> d.id = owner.Lane_addon_retained_binding.id) snapshot.declarations in
    let issues = List.filter (fun (i : Lane_addon_config.issue) -> i.id = Some owner.Lane_addon_retained_binding.id) snapshot.issues in
    match matches, issues with
    | [d], [] when d.revision = owner.Lane_addon_retained_binding.revision ->
        let* () = Lane_addon_operator_authority.change_declaration_file ~access d.authority in Ok (Checked d)
    | [_], [] -> Ok New_revision
    | [], [] when not (List.mem owner.Lane_addon_retained_binding.source_path snapshot.paths) -> Ok Missing
    | ([] | [_]), issues when not (List.exists (fun (i : Lane_addon_config.issue) ->
        i.kind = Lane_addon_config.Duplicate_id) issues) ->
        Error "Lane declaration is invalid; correct or remove the declaration before detaching"
    | _ -> Error "Lane configuration identity is ambiguous; remove its duplicate declarations"

type removal = {
  owner : Lane_addon_retained_binding.configuration_owner;
  file : (string * Agent_core_sha256.t) option;
}

let check_configuration_removable ~packages ~access ~workspace ~directory ~observed owner =
  let* current = removable_declaration ~packages ~access ~workspace ~directory owner in
  match current with
  | Missing -> Ok {owner; file=None}
  | New_revision -> Error "Lane configuration changed; refresh before removing its current installation"
  | Checked d when Option.exists (fun revision ->
      not (Agent_core_sha256.equal revision d.source_revision)) observed ->
      Error "Lane declaration changed since the last reading; refresh before detaching"
  | Checked d -> Ok {owner; file=Some (d.source_path, d.source_revision)}

(* What one Detach did to the declaration that wanted its worker. Deleting the
   file edits the operator's configuration, so the answer names the file. *)
type declaration_kept = Instance_already_detached | Applied_by_another_instance
  | Changed_during_cleanup | Recheck_failed
type declaration_outcome =
  | Not_declared  (* attached by request; no declaration wanted it *)
  | Declaration_removed of string  (* this Detach deleted the file at this path *)
  | Declaration_absent  (* declared, but no file declares it any more *)
  | Declaration_kept of declaration_kept
(* Decided before anything stops: the declaration to delete once the cleanup
   is confirmed, or why this Detach leaves the directory as it is. *)
type declaration_plan = Remove_declaration of Lane_addon_retained_binding.configuration_owner | Leave_declaration of declaration_outcome

let declaration_outcome_json outcome =
  `Assoc (match outcome with
    | Not_declared -> ["outcome", `String "not_declared"]
    | Declaration_removed path -> ["outcome", `String "removed"; "path", `String path]
    | Declaration_absent -> ["outcome", `String "absent"]
    | Declaration_kept why ->
        let reason = match why with
          | Instance_already_detached -> "instance_already_detached"
          | Applied_by_another_instance -> "applied_by_another_instance"
          | Changed_during_cleanup -> "changed_during_cleanup"
          | Recheck_failed -> "recheck_failed" in
        ["outcome", `String "kept"; "reason", `String reason;
         "next_action", `String "inspect_declaration";
         "detail", `String "Inspect the current declaration and workers. An enabled declaration may start a new worker. To prevent future starts, disable or remove the declaration at its current source revision."])

let remove_configuration_file ~packages ~access ~workspace ~directory {owner; file} =
    let kept = Ok (Declaration_kept Changed_during_cleanup) in
    match file, removable_declaration ~packages ~access ~workspace ~directory owner with
    | _, Ok Missing -> Ok Declaration_absent
    | _, Ok New_revision -> kept
    | _, Error detail ->
        Log.Misc.warn "Lane declaration not removed after cleanup: %s" detail;
        Ok (Declaration_kept Recheck_failed)
    | None, Ok (Checked _) -> kept
    | Some (path, revision), Ok (Checked d)
      when path <> d.source_path || not (Agent_core_sha256.equal revision d.source_revision) -> kept
    | Some (path, revision), Ok (Checked _) ->
        (* Take ownership of the directory entry before validating the bytes
           to remove. An editor can replace it while the inventory is read.
           The staged name is outside the *.toml inventory and stays in the
           same directory so relative manifest/source paths retain meaning. *)
        let staged = Filename.concat (Filename.dirname path)
          (".lane-removal-" ^ Random_id.uuid_v7 ()) in
        let restore reason message =
          try
            (* A hard link restores only an absent destination. A newer save
               at [path] is never overwritten; retain both files on conflict. *)
            Unix.link staged path; Unix.unlink staged; Ok (Declaration_kept reason)
          with Unix.Unix_error (error, call, _) ->
            Error (message ^ "; declaration retained at " ^ staged ^ "; "
              ^ call ^ ": " ^ Unix.error_message error) in
        (try
           Unix.rename path staged;
           match Lane_addon_config.load_file ~packages ~workspace ~path:staged with
           | Ok current when current.id = owner.Lane_addon_retained_binding.id
               && current.revision = owner.Lane_addon_retained_binding.revision
               && Agent_core_sha256.equal current.source_revision revision ->
               (* The line is outside the revision, so it is read again here. *)
               (match Lane_addon_operator_authority.change_declaration_file ~access current.authority with
                | Ok () -> Unix.unlink staged; Ok (Declaration_removed path)
                | Error message -> restore Recheck_failed message)
           | Ok _ -> restore Changed_during_cleanup "Lane declaration changed during removal after worker cleanup"
           | Error message -> restore Recheck_failed ("Lane declaration could not be verified during removal: " ^ message)
         with
         | Unix.Unix_error (Unix.ENOENT, _, _) when not (Sys.file_exists staged) -> Ok Declaration_absent
         | Unix.Unix_error (error, call, _) -> Error (call ^ ": " ^ Unix.error_message error))
