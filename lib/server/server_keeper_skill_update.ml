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
   [Revision_conflict] and [Reference_not_current] mean the text the Keeper
   read is gone: re-read, redo the edit, do not retry the same arguments. *)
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

let refusal_of_editor_error ?audit error =
  (* A moved revision is the one refusal a Keeper acts on by reading again, so
     it keeps the tool's own name. Every other code is the editor's. *)
  let code =
    match error with
    | Server_skill_editor.Revision_conflict _ -> "stale_content_revision"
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
    | Recovery_required _ -> Server_skill_editor.error_code error
  in
  Update.Refused
    { code
    ; message = Server_skill_editor.error_to_string error
    ; cause = cause_of_editor_error error
    ; audit
    }
;;

let skill_kind preview =
  match preview.Server_skill_editor.profile.Keeper_skill_observability.surface with
  | Keeper_skill_observability.Instruction_skill -> Update.Instruction_skill_kind
;;

let evidence_to_list (evidence : Update.evidence) =
  Update.evidence_to_list evidence
;;

let update ~refresh (config : Workspace.config) (request : Update.request) =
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
    let audit =
      match cause_of_editor_error error with
      | Update.Write_outcome_unknown ->
        (* The write began and may have committed. Record who tried and what
           was claimed, without asserting the append landed. *)
        Some
          (Server_skill_write_audit.record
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
             ~outcome:(Audit_log.Failure (Server_skill_editor.error_to_string error))
             ())
      | Update.Reference_stale
      | Update.Request_refused
      | Update.Source_unavailable ->
        None
    in
    Error (refusal_of_editor_error ?audit error)
  | Ok outcome ->
    let preview, status, audit_outcome, result =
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
            } )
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
            } )
      | Saved_but_unpublished { preview; reason } ->
        ( preview
        , "updated_but_unpublished"
        , Audit_log.Failure reason
        , Update.Updated_but_unpublished
            { reference = preview.profile.reference
            ; reason
            ; kind = skill_kind preview
            ; diagnostics = preview.diagnostics
            } )
    in
    let audit =
      Server_skill_write_audit.record
        config
        ~agent_id:request.actor
        ~subject:(Server_skill_write_audit.Published preview.profile.reference)
        ~source_text:request.source_text
        ~status
        ~evidence:(evidence_to_list request.evidence)
        ~outcome:audit_outcome
        ()
    in
    Ok { Update.update = result; audit }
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
