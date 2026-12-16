(* Server side of [keeper_skill_update].

   [keeper_skill_publish] creates a package and refuses an existing one; that
   refusal stays. This module hands the Keeper's replacement text to
   [Server_skill_editor.save], which resolves the exact reference, re-reads the
   file under its path lock, refuses a stale [expected_content_revision] before
   writing a byte, and republishes the catalog.

   The two Keeper tools share one source: a Skill a Keeper published into
   [project-agents] is the one it can correct there. *)

module Update = Workspace_skill_update
module Publish = Workspace_skill_publish

let default_source_id = Update.default_source_id

(* The editor's own error variant, grouped by what a Keeper should do next.
   [Revision_conflict] means the text the Keeper read is gone. The refusal
   returns the file's current text when the catalog still describes the file,
   and the Keeper redoes the edit on that text, not on the same arguments.
   Without it the file is off the published catalog, where reading again does
   not help. [Reference_not_current] means the catalog does not hold the
   reference's identity at all: it was removed or renamed, or the name is
   wrong. Nothing is returned and the Keeper looks the Skill up again. *)
let cause_of_editor_error : Server_skill_editor.error -> Update.refusal_cause =
  function
  | Server_skill_editor.Revision_conflict _
  | Delete_revision_conflict _
  | Reference_not_current
  | Source_file_missing ->
    Update.Reference_stale
  | Invalid_workspace
  | Snapshot_not_registered
  | Snapshot_uninitialized
  | Source_not_ready _
  | Source_read_failed
  | Source_path_rejected _
  | Source_read_only ->
    Update.Source_unavailable
  | Package_already_exists
  | Invalid_package_id _
  | Source_too_large _
  | Validation_failed _
  | Confirmation_required ->
    Update.Request_refused
  | Write_failed _
  | Quarantine_failed _
  | Recovery_required _ ->
    Update.Write_outcome_unknown
;;

let refusal_of_editor_error ?audit ?current ?previous error =
  (* A moved revision is the one refusal a Keeper acts on by reading again, so
     it keeps the tool's own name. Every other code is the editor's. The
     editor's conflict text names the current revision, so it is replaced: a
     Keeper that got the revision alone could send its older body again under
     it and overwrite the change in between. *)
  let code, message =
    match error with
    | Server_skill_editor.Revision_conflict _ ->
      ( "stale_content_revision"
      , (match current with
         | Some (_ : Update.current_document) ->
           "SKILL.md changed after the revision you named was read. Nothing was \
            written. Redo your edit on current_source_text and send \
            current_content_revision."
         | None ->
           "SKILL.md changed after the revision you named was read, and the \
            current text could not be returned. Nothing was written. The usual \
            cause is that the file was changed outside the published catalog, \
            or an earlier write to it was not published, so keeper_skill \
            still shows the catalog's older text and revision; reading it \
            again will not give you a revision that matches the file. Do not \
            retry the same edit. Tell the operator that this Skill needs to be \
            republished first.") )
    | Server_skill_editor.Delete_revision_conflict _
    | Reference_not_current
    | Source_file_missing
    | Invalid_workspace
    | Snapshot_not_registered
    | Snapshot_uninitialized
    | Source_not_ready _
    | Source_read_failed
    | Source_path_rejected _
    | Source_read_only
    | Package_already_exists
    | Invalid_package_id _
    | Source_too_large _
    | Validation_failed _
    | Confirmation_required
    | Write_failed _
    | Quarantine_failed _
    | Recovery_required _ ->
      Server_skill_editor.error_code error, Server_skill_editor.error_to_string error
  in
  Update.Refused
    { code; message; cause = cause_of_editor_error error; audit; current; previous }
;;

let skill_kind preview =
  match preview.Server_skill_editor.profile.Keeper_skill_observability.surface with
  | Keeper_skill_observability.Instruction_skill -> Update.Instruction_skill_kind
;;

let evidence_to_list (evidence : Update.evidence) =
  Update.evidence_to_list evidence
;;

(* The file a stale request missed, read back through the editor so the text
   and the revision returned together are the same bytes. *)
let current_document ~base_path (reference : Skill_reference.t) = function
  | Server_skill_editor.Revision_conflict { actual } ->
    let reference =
      Skill_reference.make ~identity:reference.identity ~content_revision:actual
    in
    (match Server_skill_editor.load ~base_path reference with
     | Ok loaded ->
       Some
         { Update.content_revision = Skill_reference.content_revision_to_string actual
         ; source_text = loaded.Server_skill_editor.source_text
         }
     | Error _ -> None)
  | Server_skill_editor.Delete_revision_conflict _
  | Reference_not_current
  | Source_file_missing
  | Invalid_workspace
  | Snapshot_not_registered
  | Snapshot_uninitialized
  | Source_not_ready _
  | Source_read_failed
  | Source_path_rejected _
  | Source_read_only
  | Package_already_exists
  | Invalid_package_id _
  | Source_too_large _
  | Validation_failed _
  | Confirmation_required
  | Write_failed _
  | Quarantine_failed _
  | Recovery_required _ -> None
;;

let history_directory = "skill-history"

(* Content addressed: the revision is the digest of these bytes, so saving the
   same text twice is the same file. *)
let keep_previous_body (config : Workspace.config) ~revision source_text =
  let masc_dir = Workspace.masc_dir config in
  let directory = Filename.concat masc_dir history_directory in
  let file = revision ^ ".md" in
  match
    Fs_compat.mkdir_p directory;
    Keeper_fs.save_bytes_durable_atomic
      ~ownership_root:masc_dir
      (Filename.concat directory file)
      source_text
  with
  | Ok () ->
    Ok
      { Update.content_revision = revision
      ; path =
          Filename.concat
            (Filename.basename masc_dir)
            (Filename.concat history_directory file)
      }
  | Error error -> Error (Keeper_fs.durable_write_error_to_string error)
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Printexc.to_string exn)
;;

(* The Board line an operator finds the overwritten text from. Keepers read the
   Board, so it does not name the new revision: a Keeper gets that one with its
   text. A receipt failure never fails the update it reports on. *)
let post_board_receipt ~actor (reference : Skill_reference.t) ~status
    (previous : Update.previous_body) =
  let identity = reference.identity in
  let package = Skill_reference.identity_package_id_to_string identity in
  let source = Skill_reference.identity_source_id_to_string identity in
  let content =
    Printf.sprintf
      "[skill update receipt] %s — source=%s editor=%s status=%s \
       previous_revision=%s previous_body=%s"
      package source actor status previous.content_revision previous.path
  in
  match
    Board_dispatch.create_post
      ~author:actor
      ~content
      ~post_kind:Board.Automation_post
      ~meta_json:
        (`Assoc
           [ "kind", `String "skill_update_receipt"
           ; "package_id", `String package
           ; "source_id", `String source
           ; "editor", `String actor
           ; "status", `String status
           ; "previous_revision", `String previous.content_revision
           ; "previous_body", `String previous.path
           ])
      ~visibility:Board.Internal
      ()
  with
  | Ok _post -> ()
  | Error failure ->
    Log.Server.warn "skill update receipt not recorded: %s"
      (Board.Post_publication_failure.to_string failure)
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Log.Server.warn "skill update receipt raised: %s" (Printexc.to_string exn)
;;

let refuse config (request : Update.request) error =
  Error
    (refusal_of_editor_error
       ?current:
         (current_document
            ~base_path:config.Workspace.base_path
            request.reference
            error)
       error)
;;

let save ~refresh (config : Workspace.config) (request : Update.request) previous =
  let previous_revision =
    Option.map (fun (body : Update.previous_body) -> body.content_revision) previous
  in
  match
    Server_skill_editor.save
      ~descriptors:(Server_skill_editor.authoring_descriptors
        ~config ~access:(Lane_addon_sources.Keeper request.actor))
      ~base_path:config.base_path
      ~reference:request.reference
      ~source_text:request.source_text
      ~refresh
  with
  | Error error ->
    (match cause_of_editor_error error with
     | Update.Write_outcome_unknown ->
       (* The write began and may have committed. Record who tried and what
          was claimed, without asserting the append landed. *)
       let audit =
         Server_skill_write_audit.record
           config
           ~agent_id:request.actor
           ~subject:
             (Server_skill_write_audit.Attempted
                { source_id =
                    Skill_reference.identity_source_id_to_string
                      request.reference.Skill_reference.identity
                ; package_id =
                    Skill_reference.identity_package_id_to_string
                      request.reference.Skill_reference.identity
                })
           ~source_text:request.source_text
           ~status:"write_outcome_unknown"
           ~evidence:(evidence_to_list request.evidence)
           ?previous_revision
           ~outcome:(Audit_log.Failure (Server_skill_editor.error_to_string error))
           ()
       in
       (* The write may have committed, and the copy kept before it is then
          the only record of the old text. Name it to the Keeper and leave
          the same Board line an applied update leaves. *)
       Option.iter
         (post_board_receipt
            ~actor:request.actor
            request.reference
            ~status:"write_outcome_unknown")
         previous;
       Error (refusal_of_editor_error ~audit ?previous error)
     | Update.Reference_stale
     | Update.Request_refused
     | Update.Source_unavailable -> refuse config request error)
  | Ok outcome ->
    let preview, status, audit_outcome, result, previous =
      match outcome with
      | Server_skill_editor.Saved_and_published { preview; snapshot_revision } ->
        ( preview
        , "updated_and_published"
        , Audit_log.Success
        , Update.Updated_and_published
            { reference = preview.profile.reference
            ; snapshot_revision =
                Skill_catalog_snapshot.snapshot_revision_to_string snapshot_revision
            ; kind = skill_kind preview
            ; diagnostics = preview.diagnostics
            }
        , previous )
      | Unchanged { preview; snapshot_revision } ->
        ( preview
        , "unchanged"
        , Audit_log.Success
        , Update.Unchanged
            { reference = preview.profile.reference
            ; snapshot_revision =
                Skill_catalog_snapshot.snapshot_revision_to_string snapshot_revision
            ; kind = skill_kind preview
            ; diagnostics = preview.diagnostics
            }
        , None )
      | Saved_but_unpublished { preview; reason } ->
        ( preview
        , "updated_but_unpublished"
        , Audit_log.Failure reason
        , Update.Updated_but_unpublished
            { reference = preview.profile.reference
            ; reason
            ; kind = skill_kind preview
            ; diagnostics = preview.diagnostics
            }
        , previous )
    in
    let audit =
      Server_skill_write_audit.record
        config
        ~agent_id:request.actor
        ~subject:(Server_skill_write_audit.Published preview.profile.reference)
        ~source_text:request.source_text
        ~status
        ~evidence:(evidence_to_list request.evidence)
        ?previous_revision:
          (Option.map
             (fun (body : Update.previous_body) -> body.content_revision)
             previous)
        ~outcome:audit_outcome
        ()
    in
    Option.iter
      (post_board_receipt ~actor:request.actor preview.profile.reference ~status)
      previous;
    Ok { Update.update = result; audit; previous }
;;

let update ~refresh (config : Workspace.config) (request : Update.request) =
  (* The tool refuses another source while it parses its arguments. The hook
     is the authority, so it holds the same line for a caller that reaches it
     without the tool: [config/runtime.toml] declares every source read-write,
     and the editor alone would let this hook write into the operator's. *)
  let source_id =
    Skill_reference.identity_source_id_to_string
      request.reference.Skill_reference.identity
  in
  if not (String.equal source_id default_source_id)
  then
    Error
      (Update.Refused
         { code = "source_not_permitted"
         ; message =
             Printf.sprintf
               "A Keeper edits Skills in %s only; %s is the operator's"
               default_source_id
               source_id
         ; cause = Update.Request_refused
         ; audit = None
         ; current = None
         ; previous = None
         })
  else
  (* [load] succeeds only when the file is at the revision the request names,
     and [save] writes only then too, so the bytes kept here are the bytes a
     write replaces. *)
  match Server_skill_editor.load ~base_path:config.base_path request.reference with
  | Error error -> refuse config request error
  | Ok ({ Server_skill_editor.access = Server_skill_editor.Read_only; _ } : Server_skill_editor.loaded) ->
    refuse config request Server_skill_editor.Source_read_only
  | Ok ({ Server_skill_editor.access = Server_skill_editor.Read_write; _ } as loaded) ->
    if String.equal loaded.source_text request.source_text
    then save ~refresh config request None
    else (
      let revision =
        Skill_reference.content_revision_to_string
          request.reference.Skill_reference.content_revision
      in
      match keep_previous_body config ~revision loaded.source_text with
      | Ok previous -> save ~refresh config request (Some previous)
      | Error reason ->
        Error
          (Update.Refused
             { code = "previous_body_not_saved"
             ; message =
                 "Nothing was written: the current text could not be kept first: "
                 ^ reason
             ; cause = Update.Source_unavailable
             ; audit = None
             ; current = None
             ; previous = None
             }))
;;

let install () =
  Atomic.set Workspace_hooks.keeper_skill_update_fn (fun config request ->
    let refresh () =
      match Runtime.load_config_observation () with
      | Error message -> Error message
      | Ok observation ->
        Server_skill_snapshot_runtime.refresh_from_observation
          ~base_path:config.Workspace.base_path
          observation
        |> Result.map_error Server_skill_snapshot_runtime.error_to_string
    in
    update ~refresh config request)
;;
