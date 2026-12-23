(** Server_refusal — the closed typed HTTP refusal & error-code registry.

    Every wire body has the shape [{"error": sentence}], with ["code": code]
    when a client branches on the refusal, followed by any extra route fields.
    [error] is always the sentence a person reads: the TUI shows it after the
    status ([Tui_decode.http_status_error]) and the dashboard prints it. A
    client that acts on a refusal reads [code], never the sentence.

    All wire [code] strings are defined in the closed {!Code} catalog with no
    free-form string escape hatch so dashboard/TUI contracts cannot silently
    drift. *)

module Code : sig
  type workspace =
    | Invalid_workspace_precondition
    | Workspace_precondition_failed
    | Workspace_mismatch
    | Server_booting
    | Invalid_workspace_file_save
    | Workspace_unavailable
    | Invalid_path
    | Workspace_file_changed
    | Workspace_file_too_large
    | Workspace_file_unavailable
    | Workspace_file_read_failed
    | Workspace_file_save_unavailable
    | Workspace_file_save_uncertain
    | Workspace_file_save_failed
    | Workspace_tree_in_sandbox
    | Workspace_keeper_git_not_run
    | Workspace_history_not_in_checkout

  type artifact =
    | Invalid_artifact_request
    | Artifact_not_found
    | Artifact_revision_conflict
    | Artifact_unavailable
    | Artifact_commit_uncertain
    | Invalid_artifact_share
    | Artifact_share_operation_reused
    | Artifact_share_unavailable
    | Artifact_share_commit_uncertain
    | Invalid_artifact_check
    | Artifact_check_conflict
    | Artifact_check_unavailable
    | Artifact_check_commit_uncertain
    | Shared_artifacts_unavailable
    | Share_config_invalid

  type draft =
    | Invalid_draft_open
    | Invalid_draft_read
    | Invalid_draft_save
    | Invalid_draft_discussion
    | Invalid_draft_publish
    | Invalid_draft_export
    | Invalid_draft_import
    | Html_publication
    | Publication_moved
    | Unsupported_markdown
    | Invalid_markdown_body
    | Draft_not_found
    | Draft_route_not_found
    | Draft_generation_changed
    | Draft_discussion_conflict
    | Draft_anchor_unavailable
    | Draft_unavailable
    | Draft_journal_undecodable
    | Draft_commit_uncertain
    | Base_uncertain
    | No_table
    | Unsupported_hwpx_export
    | Unsupported_import_format
    | Attachment_not_found
    | Empty_document
    | Document_refused
    | Image_missing
    | Renderer_unavailable

  type play =
    | Name_taken
    | Keepers_unreadable
    | Not_saved
    | Credentials_unreadable
    | No_such_invite
    | Release_failed
    | Not_deleted
    | Machine_unavailable
    | Not_a_seat
    | Participation_unavailable
    | No_machine
    | Encode_failed
    | Capture_failed
    | Screen_failed
    | Layout_invalid
    | No_layout
    | Program_changed
    | Unbound
    | Guide_unrendered
    | Skill_not_found
    | Skills_unpublished
    | Skills_not_configured
    | Skills_source_unavailable
    | Skills_unreadable
    | References_unreadable
    | Reference_too_large
    | Reference_unreadable
    | Invalid_play_observation
    | Play_bearer_required
    | Invalid_play_credential
    | Invalid_room_request
    | Room_message_conflict
    | Room_unavailable

  type repository =
    | Repository_catalog_unavailable
    | Repository_not_found
    | Repository_ambiguous
    | Repository_has_no_codebase
    | Repository_unknown
    | Repository_missing

  type lane_addon =
    | Invalid_machine_stream
    | Machine_observation_unavailable
    | Machine_mark_superseded
    | Machine_sound_absent

  type ide =
    | Invalid_codebase
    | Missing_ide_scope
    | Invalid_file_path
    | Tool_activity_unavailable
    | Invalid_ask
    | Ask_store_unavailable
    | Lsp_process_manager_unavailable
    | Keeper_unknown
    | Playground_missing

  type attachment =
    | Attachment_unreadable
    | Document_renderer_unavailable
    | Empty_upload
    | Encrypted_document
    | Forbidden_ephemeral_scope
    | Forbidden_mime
    | Invalid_id
    | Invalid_keeper
    | Invalid_max_px
    | Invalid_multipart
    | Invalid_page_number
    | Invalid_query
    | Mime_mismatch
    | Missing_id
    | Not_a_document
    | Not_an_image
    | Page_out_of_range
    | Payload_too_large
    | Pdf_text_not_served
    | Shared_attachment_unavailable
    | Store_io_failed
    | Transform_failed
    | Truncated_upload
    | Unsupported_format
    | Upload_read_failed

  type hitl =
    | Approval_not_found
    | Tool_approval_reviewer_unauthorized
    | Tool_approval_review_pending
    | Journal_corrupt
    | Journal_unavailable
    | Queue_unavailable
    | Rearmed_start_blocked
    | Status_conflict

  type memory_cleanup =
    | Duplicate_source_reference
    | Empty_source_references
    | Invalid_expected_snapshot_sha256
    | Invalid_keeper_name
    | Invalid_source_reference
    | Memory_unwritable
    | Snapshot_conflict
    | Source_reference_not_current
    | Working_context_not_found
    | Working_context_store_unavailable

  type memory_act =
    | Nothing_to_resume
    | Not_stopped
    | Snapshot_mismatch
    | Snapshot_unreadable
    | Not_replaced
    | Turn_log_unread
    | Not_the_head
    | Not_the_faulted_line
    | Turn_log_stopped_on_line
    | Content_unread
    | Store_stopped
    | Keeper_not_registered
    | No_writer_in_process

  type key_account =
    | Account_call_running
    | Account_not_removed
    | Configuration_unavailable
    | Files_not_reached
    | Home_not_removed
    | Integration_takes_no_key
    | Key_missing
    | Key_not_removed
    | Key_not_stored
    | Key_unreadable
    | Not_a_key_account
    | Not_a_key
    | Registration_not_recorded
    | Registration_refused
    | Removal_left
    | Removal_not_recorded
    | Removal_refused
    | Replacement_not_recorded
    | Replacement_refused
    | Unknown_account
    | Unknown_integration

  type preview_keeper =
    | Message_too_long
    | Message_blank
    | Runtime_not_supported
    | Account_runtime_invalid
    | Turn_refused
    | Native_tools_refused
    | Deletion_refused
    | Unknown_keeper
    | Unknown_conversation
    | Keeper_has_no_runtime
    | Conversation_changed
    | Conversation_on_other_subscription
    | Runtime_reassigned
    | Not_signed_in
    | Key_refused
    | No_quota
    | Silent
    | Not_started
    | Configuration_refused
    | No_answer
    | Answer_unrecorded
    | Conversation_row_not_understood
    | Conversation_row_half_written
    | Conversation_record_unavailable
    | Conversation_not_deleted
    | Server_unavailable

  type shared_board =
    | Shared_board_unavailable
    | Invalid_board_comment_page
    | Unsupported_board_post_response_format

  type keeper_read =
    | Keeper_efficiency_invalid_month
    | Keeper_efficiency_invalid_active_only
    | Keeper_efficiency_unavailable
    | Tool_call_store_unavailable
    | Tool_call_not_found
    | Tool_call_ambiguous
    | Invalid_execution_id
    | Invalid_execution_query
    | Invalid_execution_ids
    | Turn_record_unavailable
    | Turn_record_not_found
    | Invalid_turn_ref
    | Keeper_event_queue_audit_unavailable
    | Invalid_metrics_limit
    | Metrics_store_unavailable
    | Metrics_projection_invalid
    | Invalid_activity_window
    | Activity_summary_rows_invalid
    | Tool_call_row_unreadable
    | Turn_log_unavailable
    | Turn_log_line_undecodable

  type observer =
    | Observer_instance_required
    | Observer_instance_ambiguous
    | Observer_instance_changed

  type runtime_config =
    | Runtime_assignment_revision_conflict
    | Runtime_config_not_written
        (** The route refused before it replaced runtime.toml, whatever the
            status: a client that reads a 5xx as an unknown outcome knows
            nothing was written. *)
    | Model_settings_refused
        (** A change of the model settings cannot stand. [refusals] lists each
            place at fault, and nothing was written. *)
    | Runtime_account_changed
        (** The file has another login for the account than the one somebody meant
            to sign in to. Nothing was started. *)

  type diagnostics =
    | Invalid_memprof_query
    | Memprof_instance_changed
    | Memprof_profile_changed
    | Memprof_unknown_site

  type skill_editor =
    | Invalid_workspace
    | Snapshot_not_registered
    | Snapshot_uninitialized
    | Reference_not_current
    | Source_not_ready
    | Source_file_missing
    | Source_read_failed
    | Source_path_rejected
    | Source_read_only
    | Confirmation_required
    | Package_already_exists
    | Invalid_package_id
    | Source_too_large
    | Validation_failed
    | Write_failed
    | Quarantine_failed
    | Recovery_required

  type t =
    | Invalid_request
    | Invalid_json
    | Not_found
    | Conflict
    | Revision_conflict
    | Not_ready
    | Validation_error
    | Service_unavailable
    | Internal_error
    | Keeper_boot_phase_conflict
    | Auth of Masc_domain.Auth_error_code.t
    | Workspace of workspace
    | Artifact of artifact
    | Draft of draft
    | Play of play
    | Repository of repository
    | Lane_addon of lane_addon
    | Ide of ide
    | Attachment of attachment
    | Hitl of hitl
    | Memory_cleanup of memory_cleanup
    | Memory_act of memory_act
    | Key_account of key_account
    | Preview_keeper of preview_keeper
    | Shared_board of shared_board
    | Keeper_read of keeper_read
    | Observer of observer
    | Runtime_config of runtime_config
    | Diagnostics of diagnostics
    | Skill_editor of skill_editor

  val to_string : t -> string
  (** Stable lowercase snake_case wire string consumed by Dashboard and TUI. *)

  val default_status : t -> Httpun.Status.t
  (** Default HTTP error status for this refusal code. Callers may override
      with [~status] on {!make} when a specific route uses a different status. *)

  val all : t list
  (** Every registered refusal code, guaranteed unique on {!to_string}. *)
end

type t =
  { status : Httpun.Status.t
  ; code : Code.t option
  ; message : string
  ; fields : (string * Yojson.Safe.t) list
  }

val make :
  ?status:Httpun.Status.t ->
  ?fields:(string * Yojson.Safe.t) list ->
  Code.t ->
  string ->
  t
(** Build a coded HTTP refusal. Uses {!Code.default_status} when [status] is
    omitted. *)

val message_only :
  status:Httpun.Status.t ->
  ?fields:(string * Yojson.Safe.t) list ->
  string ->
  t
(** Build a refusal without a ["code"] wire field, preserving routes whose JSON
    contract is [{"error": ...}] (plus any optional [fields]). *)

val of_masc_error : Masc_domain.masc_error -> t
(** Project a typed {!Masc_domain.masc_error} onto an HTTP refusal whose status
    matches {!Masc_domain.code} and whose [fields] surface structured
    diagnostics (such as [field], [store], or [key]/[attempts]) when present. *)

val of_decode_error : ?code:Code.t -> Json_decode_fields.decode_error -> t
(** Project a structured {!Json_decode_fields.decode_error} onto a 400 refusal.
    Defaults to {!Code.Invalid_json} for syntax errors and
    {!Code.Invalid_request} for structural/field errors unless [code] is
    supplied. *)

val expected_workspace : Workspace.expected_workspace_error -> t
(** Structured refusal for a failed [expected_workspace] precondition. *)

val to_json : t -> Yojson.Safe.t
(** Render [t] as [{"error": message, "code": ..., ...fields}], omitting
    ["code"] when [t.code] is [None]. *)

val to_status_and_json : t -> Httpun.Status.t * Yojson.Safe.t
(** [(t.status, to_json t)]. *)

val code_field : Code.t -> string * Yojson.Safe.t
(** Render the [("code", `String (Code.to_string code))] JSON member for
    refusal envelopes whose wire shape orders keys differently (for example
    [{"ok": false, "code": ..., "error": ...}]) or omits ["error"]. *)

val json :
  ?code:Code.t -> ?fields:(string * Yojson.Safe.t) list -> string -> Yojson.Safe.t
(** Render a refusal JSON body directly from an optional typed {!Code.t} and
    human-readable sentence. *)

val expected_workspace_error :
  Workspace.expected_workspace_error -> [> `Bad_request | `Conflict ] * Yojson.Safe.t
(** The status and body that refuse a request whose [expected_workspace]
    precondition did not hold. A precondition that is not well formed is a
    [`Bad_request]; one that names another workspace is a [`Conflict]. The
    sentence is {!Workspace.expected_workspace_error_message}. *)
