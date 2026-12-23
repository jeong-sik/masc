module Code = struct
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
  [@@deriving enumerate]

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
  [@@deriving enumerate]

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
  [@@deriving enumerate]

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
  [@@deriving enumerate]

  type repository =
    | Repository_catalog_unavailable
    | Repository_not_found
    | Repository_ambiguous
    | Repository_has_no_codebase
    | Repository_unknown
    | Repository_missing
  [@@deriving enumerate]

  type lane_addon =
    | Invalid_machine_stream
    | Machine_observation_unavailable
    | Machine_mark_superseded
    | Machine_sound_absent
  [@@deriving enumerate]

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
  [@@deriving enumerate]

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
  [@@deriving enumerate]

  type hitl =
    | Approval_not_found
    | Tool_approval_reviewer_unauthorized
    | Tool_approval_review_pending
    | Journal_corrupt
    | Journal_unavailable
    | Queue_unavailable
    | Rearmed_start_blocked
    | Status_conflict
  [@@deriving enumerate]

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
  [@@deriving enumerate]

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
  [@@deriving enumerate]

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
  [@@deriving enumerate]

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
  [@@deriving enumerate]

  type shared_board =
    | Shared_board_unavailable
    | Invalid_board_comment_page
    | Unsupported_board_post_response_format
  [@@deriving enumerate]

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
  [@@deriving enumerate]

  type observer =
    | Observer_instance_required
    | Observer_instance_ambiguous
    | Observer_instance_changed
  [@@deriving enumerate]

  type runtime_config =
    | Runtime_assignment_revision_conflict
    | Runtime_config_not_written
    | Model_settings_refused
    | Runtime_account_changed
  [@@deriving enumerate]

  type diagnostics =
    | Invalid_memprof_query
    | Memprof_instance_changed
    | Memprof_profile_changed
    | Memprof_unknown_site
  [@@deriving enumerate]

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
  [@@deriving enumerate]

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

  let workspace_to_string = function
    | Invalid_workspace_precondition -> "invalid_workspace_precondition"
    | Workspace_precondition_failed -> "workspace_precondition_failed"
    | Workspace_mismatch -> "workspace_mismatch"
    | Server_booting -> "server_booting"
    | Invalid_workspace_file_save -> "invalid_workspace_file_save"
    | Workspace_unavailable -> "workspace_unavailable"
    | Invalid_path -> "invalid_path"
    | Workspace_file_changed -> "workspace_file_changed"
    | Workspace_file_too_large -> "workspace_file_too_large"
    | Workspace_file_unavailable -> "workspace_file_unavailable"
    | Workspace_file_read_failed -> "workspace_file_read_failed"
    | Workspace_file_save_unavailable -> "workspace_file_save_unavailable"
    | Workspace_file_save_uncertain -> "workspace_file_save_uncertain"
    | Workspace_file_save_failed -> "workspace_file_save_failed"
    | Workspace_tree_in_sandbox -> "workspace_tree_in_sandbox"
    | Workspace_keeper_git_not_run -> "workspace_keeper_git_not_run"
    | Workspace_history_not_in_checkout -> "workspace_history_not_in_checkout"

  let artifact_to_string = function
    | Invalid_artifact_request -> "invalid_artifact_request"
    | Artifact_not_found -> "artifact_not_found"
    | Artifact_revision_conflict -> "artifact_revision_conflict"
    | Artifact_unavailable -> "artifact_unavailable"
    | Artifact_commit_uncertain -> "artifact_commit_uncertain"
    | Invalid_artifact_share -> "invalid_artifact_share"
    | Artifact_share_operation_reused -> "artifact_share_operation_reused"
    | Artifact_share_unavailable -> "artifact_share_unavailable"
    | Artifact_share_commit_uncertain -> "artifact_share_commit_uncertain"
    | Invalid_artifact_check -> "invalid_artifact_check"
    | Artifact_check_conflict -> "artifact_check_conflict"
    | Artifact_check_unavailable -> "artifact_check_unavailable"
    | Artifact_check_commit_uncertain -> "artifact_check_commit_uncertain"
    | Shared_artifacts_unavailable -> "shared_artifacts_unavailable"
    | Share_config_invalid -> "share_config_invalid"

  let draft_to_string = function
    | Invalid_draft_open -> "invalid_draft_open"
    | Invalid_draft_read -> "invalid_draft_read"
    | Invalid_draft_save -> "invalid_draft_save"
    | Invalid_draft_discussion -> "invalid_draft_discussion"
    | Invalid_draft_publish -> "invalid_draft_publish"
    | Invalid_draft_export -> "invalid_draft_export"
    | Invalid_draft_import -> "invalid_draft_import"
    | Html_publication -> "html_publication"
    | Publication_moved -> "publication_moved"
    | Unsupported_markdown -> "unsupported_markdown"
    | Invalid_markdown_body -> "invalid_markdown_body"
    | Draft_not_found -> "draft_not_found"
    | Draft_route_not_found -> "draft_route_not_found"
    | Draft_generation_changed -> "draft_generation_changed"
    | Draft_discussion_conflict -> "draft_discussion_conflict"
    | Draft_anchor_unavailable -> "draft_anchor_unavailable"
    | Draft_unavailable -> "draft_unavailable"
    | Draft_journal_undecodable -> "draft_journal_undecodable"
    | Draft_commit_uncertain -> "draft_commit_uncertain"
    | Base_uncertain -> "base_uncertain"
    | No_table -> "no_table"
    | Unsupported_hwpx_export -> "unsupported_hwpx_export"
    | Unsupported_import_format -> "unsupported_import_format"
    | Attachment_not_found -> "attachment_not_found"
    | Empty_document -> "empty_document"
    | Document_refused -> "document_refused"
    | Image_missing -> "image_missing"
    | Renderer_unavailable -> "renderer_unavailable"

  let play_to_string = function
    | Name_taken -> "name_taken"
    | Keepers_unreadable -> "keepers_unreadable"
    | Not_saved -> "not_saved"
    | Credentials_unreadable -> "credentials_unreadable"
    | No_such_invite -> "no_such_invite"
    | Release_failed -> "release_failed"
    | Not_deleted -> "not_deleted"
    | Machine_unavailable -> "machine_unavailable"
    | Not_a_seat -> "not_a_seat"
    | Participation_unavailable -> "participation_unavailable"
    | No_machine -> "no_machine"
    | Encode_failed -> "encode_failed"
    | Capture_failed -> "capture_failed"
    | Screen_failed -> "screen_failed"
    | Layout_invalid -> "layout_invalid"
    | No_layout -> "no_layout"
    | Program_changed -> "program_changed"
    | Unbound -> "unbound"
    | Guide_unrendered -> "guide_unrendered"
    | Skill_not_found -> "skill_not_found"
    | Skills_unpublished -> "skills_unpublished"
    | Skills_not_configured -> "skills_not_configured"
    | Skills_source_unavailable -> "skills_source_unavailable"
    | Skills_unreadable -> "skills_unreadable"
    | References_unreadable -> "references_unreadable"
    | Reference_too_large -> "reference_too_large"
    | Reference_unreadable -> "reference_unreadable"
    | Invalid_play_observation -> "invalid_play_observation"
    | Play_bearer_required -> "play_bearer_required"
    | Invalid_play_credential -> "invalid_play_credential"
    | Invalid_room_request -> "invalid_room_request"
    | Room_message_conflict -> "room_message_conflict"
    | Room_unavailable -> "room_unavailable"

  let repository_to_string = function
    | Repository_catalog_unavailable -> "repository_catalog_unavailable"
    | Repository_not_found -> "repository_not_found"
    | Repository_ambiguous -> "repository_ambiguous"
    | Repository_has_no_codebase -> "repository_has_no_codebase"
    | Repository_unknown -> "repository_unknown"
    | Repository_missing -> "repository_missing"

  let lane_addon_to_string = function
    | Invalid_machine_stream -> "invalid_machine_stream"
    | Machine_observation_unavailable -> "machine_observation_unavailable"
    | Machine_mark_superseded -> "machine_mark_superseded"
    | Machine_sound_absent -> "machine_sound_absent"

  let ide_to_string = function
    | Invalid_codebase -> "invalid_codebase"
    | Missing_ide_scope -> "missing_ide_scope"
    | Invalid_file_path -> "invalid_file_path"
    | Tool_activity_unavailable -> "tool_activity_unavailable"
    | Invalid_ask -> "invalid_ask"
    | Ask_store_unavailable -> "ask_store_unavailable"
    | Lsp_process_manager_unavailable -> "lsp_process_manager_unavailable"
    | Keeper_unknown -> "keeper_unknown"
    | Playground_missing -> "playground_missing"

  let attachment_to_string = function
    | Attachment_unreadable -> "attachment_unreadable"
    | Document_renderer_unavailable -> "document_renderer_unavailable"
    | Empty_upload -> "empty_upload"
    | Encrypted_document -> "encrypted_document"
    | Forbidden_ephemeral_scope -> "forbidden_ephemeral_scope"
    | Forbidden_mime -> "forbidden_mime"
    | Invalid_id -> "invalid_id"
    | Invalid_keeper -> "invalid_keeper"
    | Invalid_max_px -> "invalid_max_px"
    | Invalid_multipart -> "invalid_multipart"
    | Invalid_page_number -> "invalid_page_number"
    | Invalid_query -> "invalid_query"
    | Mime_mismatch -> "mime_mismatch"
    | Missing_id -> "missing_id"
    | Not_a_document -> "not_a_document"
    | Not_an_image -> "not_an_image"
    | Page_out_of_range -> "page_out_of_range"
    | Payload_too_large -> "payload_too_large"
    | Pdf_text_not_served -> "pdf_text_not_served"
    | Shared_attachment_unavailable -> "shared_attachment_unavailable"
    | Store_io_failed -> "store_io_failed"
    | Transform_failed -> "transform_failed"
    | Truncated_upload -> "truncated_upload"
    | Unsupported_format -> "unsupported_format"
    | Upload_read_failed -> "upload_read_failed"

  let hitl_to_string = function
    | Approval_not_found -> "approval_not_found"
    | Tool_approval_reviewer_unauthorized -> "tool_approval_reviewer_unauthorized"
    | Tool_approval_review_pending -> "tool_approval_review_pending"
    | Journal_corrupt -> "journal_corrupt"
    | Journal_unavailable -> "journal_unavailable"
    | Queue_unavailable -> "queue_unavailable"
    | Rearmed_start_blocked -> "rearmed_start_blocked"
    | Status_conflict -> "status_conflict"

  let memory_cleanup_to_string = function
    | Duplicate_source_reference -> "duplicate_source_reference"
    | Empty_source_references -> "empty_source_references"
    | Invalid_expected_snapshot_sha256 -> "invalid_expected_snapshot_sha256"
    | Invalid_keeper_name -> "invalid_keeper_name"
    | Invalid_source_reference -> "invalid_source_reference"
    | Memory_unwritable -> "memory_unwritable"
    | Snapshot_conflict -> "snapshot_conflict"
    | Source_reference_not_current -> "source_reference_not_current"
    | Working_context_not_found -> "working_context_not_found"
    | Working_context_store_unavailable -> "working_context_store_unavailable"

  let memory_act_to_string = function
    | Nothing_to_resume -> "nothing_to_resume"
    | Not_stopped -> "not_stopped"
    | Snapshot_mismatch -> "snapshot_mismatch"
    | Snapshot_unreadable -> "snapshot_unreadable"
    | Not_replaced -> "not_replaced"
    | Turn_log_unread -> "turn_log_unread"
    | Not_the_head -> "not_the_head"
    | Not_the_faulted_line -> "not_the_faulted_line"
    | Turn_log_stopped_on_line -> "turn_log_stopped_on_line"
    | Content_unread -> "content_unread"
    | Store_stopped -> "store_stopped"
    | Keeper_not_registered -> "keeper_not_registered"
    | No_writer_in_process -> "no_writer_in_process"

  let key_account_to_string = function
    | Account_call_running -> "account_call_running"
    | Account_not_removed -> "account_not_removed"
    | Configuration_unavailable -> "configuration_unavailable"
    | Files_not_reached -> "files_not_reached"
    | Home_not_removed -> "home_not_removed"
    | Integration_takes_no_key -> "integration_takes_no_key"
    | Key_missing -> "key_missing"
    | Key_not_removed -> "key_not_removed"
    | Key_not_stored -> "key_not_stored"
    | Key_unreadable -> "key_unreadable"
    | Not_a_key_account -> "not_a_key_account"
    | Not_a_key -> "not_a_key"
    | Registration_not_recorded -> "registration_not_recorded"
    | Registration_refused -> "registration_refused"
    | Removal_left -> "removal_left"
    | Removal_not_recorded -> "removal_not_recorded"
    | Removal_refused -> "removal_refused"
    | Replacement_not_recorded -> "replacement_not_recorded"
    | Replacement_refused -> "replacement_refused"
    | Unknown_account -> "unknown_account"
    | Unknown_integration -> "unknown_integration"

  let preview_keeper_to_string = function
    | Message_too_long -> "message_too_long"
    | Message_blank -> "message_blank"
    | Runtime_not_supported -> "runtime_not_supported"
    | Account_runtime_invalid -> "account_runtime_invalid"
    | Turn_refused -> "turn_refused"
    | Native_tools_refused -> "native_tools_refused"
    | Deletion_refused -> "deletion_refused"
    | Unknown_keeper -> "unknown_keeper"
    | Unknown_conversation -> "unknown_conversation"
    | Keeper_has_no_runtime -> "keeper_has_no_runtime"
    | Conversation_changed -> "conversation_changed"
    | Conversation_on_other_subscription -> "conversation_on_other_subscription"
    | Runtime_reassigned -> "runtime_reassigned"
    | Not_signed_in -> "not_signed_in"
    | Key_refused -> "key_refused"
    | No_quota -> "no_quota"
    | Silent -> "silent"
    | Not_started -> "not_started"
    | Configuration_refused -> "configuration_refused"
    | No_answer -> "no_answer"
    | Answer_unrecorded -> "answer_unrecorded"
    | Conversation_row_not_understood -> "conversation_row_not_understood"
    | Conversation_row_half_written -> "conversation_row_half_written"
    | Conversation_record_unavailable -> "conversation_record_unavailable"
    | Conversation_not_deleted -> "conversation_not_deleted"
    | Server_unavailable -> "server_unavailable"

  let shared_board_to_string = function
    | Shared_board_unavailable -> "shared_board_unavailable"
    | Invalid_board_comment_page -> "invalid_board_comment_page"
    | Unsupported_board_post_response_format -> "unsupported_board_post_response_format"

  let keeper_read_to_string = function
    | Keeper_efficiency_invalid_month -> "keeper_efficiency_invalid_month"
    | Keeper_efficiency_invalid_active_only -> "keeper_efficiency_invalid_active_only"
    | Keeper_efficiency_unavailable -> "keeper_efficiency_unavailable"
    | Tool_call_store_unavailable -> "tool_call_store_unavailable"
    | Tool_call_not_found -> "tool_call_not_found"
    | Tool_call_ambiguous -> "tool_call_ambiguous"
    | Invalid_execution_id -> "invalid_execution_id"
    | Invalid_execution_query -> "invalid_execution_query"
    | Invalid_execution_ids -> "invalid_execution_ids"
    | Turn_record_unavailable -> "turn_record_unavailable"
    | Turn_record_not_found -> "turn_record_not_found"
    | Invalid_turn_ref -> "invalid_turn_ref"
    | Keeper_event_queue_audit_unavailable -> "keeper_event_queue_audit_unavailable"
    | Invalid_metrics_limit -> "invalid_metrics_limit"
    | Metrics_store_unavailable -> "metrics_store_unavailable"
    | Metrics_projection_invalid -> "metrics_projection_invalid"
    | Invalid_activity_window -> "invalid_activity_window"
    | Activity_summary_rows_invalid -> "activity_summary_rows_invalid"
    | Tool_call_row_unreadable -> "tool_call_row_unreadable"
    | Turn_log_unavailable -> "turn_log_unavailable"
    | Turn_log_line_undecodable -> "turn_log_line_undecodable"

  let observer_to_string = function
    | Observer_instance_required -> "observer_instance_required"
    | Observer_instance_ambiguous -> "observer_instance_ambiguous"
    | Observer_instance_changed -> "observer_instance_changed"

  let runtime_config_to_string = function
    | Runtime_assignment_revision_conflict -> "runtime_assignment_revision_conflict"
    | Runtime_config_not_written -> "runtime_config_not_written"
    | Model_settings_refused -> "model_settings_refused"
    | Runtime_account_changed -> "runtime_account_changed"

  let diagnostics_to_string = function
    | Invalid_memprof_query -> "invalid_memprof_query"
    | Memprof_instance_changed -> "memprof_instance_changed"
    | Memprof_profile_changed -> "memprof_profile_changed"
    | Memprof_unknown_site -> "memprof_unknown_site"

  let skill_editor_to_string = function
    | Invalid_workspace -> "invalid_workspace"
    | Snapshot_not_registered -> "snapshot_not_registered"
    | Snapshot_uninitialized -> "snapshot_uninitialized"
    | Reference_not_current -> "reference_not_current"
    | Source_not_ready -> "source_not_ready"
    | Source_file_missing -> "source_file_missing"
    | Source_read_failed -> "source_read_failed"
    | Source_path_rejected -> "source_path_rejected"
    | Source_read_only -> "source_read_only"
    | Confirmation_required -> "confirmation_required"
    | Package_already_exists -> "package_already_exists"
    | Invalid_package_id -> "invalid_package_id"
    | Source_too_large -> "source_too_large"
    | Validation_failed -> "validation_failed"
    | Write_failed -> "write_failed"
    | Quarantine_failed -> "quarantine_failed"
    | Recovery_required -> "recovery_required"

  let to_string = function
    | Invalid_request -> "invalid_request"
    | Invalid_json -> "invalid_json"
    | Not_found -> "not_found"
    | Conflict -> "conflict"
    | Revision_conflict -> "revision_conflict"
    | Not_ready -> "not_ready"
    | Validation_error -> "validation_error"
    | Service_unavailable -> "service_unavailable"
    | Internal_error -> "internal_error"
    | Keeper_boot_phase_conflict -> "keeper_boot_phase_conflict"
    | Auth c -> Masc_domain.Auth_error_code.to_string c
    | Workspace c -> workspace_to_string c
    | Artifact c -> artifact_to_string c
    | Draft c -> draft_to_string c
    | Play c -> play_to_string c
    | Repository c -> repository_to_string c
    | Lane_addon c -> lane_addon_to_string c
    | Ide c -> ide_to_string c
    | Attachment c -> attachment_to_string c
    | Hitl c -> hitl_to_string c
    | Memory_cleanup c -> memory_cleanup_to_string c
    | Memory_act c -> memory_act_to_string c
    | Key_account c -> key_account_to_string c
    | Preview_keeper c -> preview_keeper_to_string c
    | Shared_board c -> shared_board_to_string c
    | Keeper_read c -> keeper_read_to_string c
    | Observer c -> observer_to_string c
    | Runtime_config c -> runtime_config_to_string c
    | Diagnostics c -> diagnostics_to_string c
    | Skill_editor c -> skill_editor_to_string c

  let auth_default_status : Masc_domain.Auth_error_code.t -> Httpun.Status.t = function
    | Masc_domain.Auth_error_code.Invalid_token
    | Masc_domain.Auth_error_code.Token_expired
    | Masc_domain.Auth_error_code.Actor_mismatch
    | Masc_domain.Auth_error_code.Missing_token
    | Masc_domain.Auth_error_code.Unknown -> `Unauthorized
    | Masc_domain.Auth_error_code.Same_origin_blocked
    | Masc_domain.Auth_error_code.Insufficient_role -> `Forbidden

  let workspace_default_status : workspace -> Httpun.Status.t = function
    | Invalid_workspace_precondition | Invalid_workspace_file_save | Invalid_path ->
      `Bad_request
    | Workspace_unavailable | Workspace_file_unavailable -> `Not_found
    | Workspace_precondition_failed | Workspace_mismatch | Workspace_file_changed ->
      `Conflict
    | Workspace_file_too_large -> `Payload_too_large
    | Workspace_file_save_uncertain | Workspace_file_save_failed ->
      `Internal_server_error
    | Workspace_tree_in_sandbox -> `Not_implemented
    | Workspace_keeper_git_not_run -> `Not_implemented
    | Workspace_history_not_in_checkout -> `Conflict
    | Server_booting | Workspace_file_read_failed | Workspace_file_save_unavailable ->
      `Service_unavailable

  let artifact_default_status : artifact -> Httpun.Status.t = function
    | Invalid_artifact_request | Invalid_artifact_share | Invalid_artifact_check ->
      `Bad_request
    | Artifact_not_found -> `Not_found
    | Artifact_revision_conflict
    | Artifact_share_operation_reused
    | Artifact_check_conflict -> `Conflict
    | Artifact_unavailable
    | Artifact_commit_uncertain
    | Artifact_share_unavailable
    | Artifact_share_commit_uncertain
    | Artifact_check_unavailable
    | Artifact_check_commit_uncertain
    | Shared_artifacts_unavailable
    | Share_config_invalid -> `Service_unavailable

  let draft_default_status : draft -> Httpun.Status.t = function
    | Invalid_draft_open
    | Invalid_draft_read
    | Invalid_draft_save
    | Invalid_draft_discussion
    | Invalid_draft_publish
    | Invalid_draft_export
    | Invalid_draft_import -> `Bad_request
    | Draft_not_found | Draft_route_not_found | Attachment_not_found -> `Not_found
    | Publication_moved
    | Draft_generation_changed
    | Draft_discussion_conflict
    | Draft_anchor_unavailable -> `Conflict
    | Html_publication
    | Unsupported_markdown
    | Invalid_markdown_body
    | No_table
    | Unsupported_hwpx_export
    | Unsupported_import_format
    | Empty_document
    | Document_refused -> `Code 422
    | Draft_unavailable
    | Draft_journal_undecodable
    | Draft_commit_uncertain
    | Base_uncertain
    | Image_missing
    | Renderer_unavailable -> `Service_unavailable

  let play_default_status : play -> Httpun.Status.t = function
    | Unbound | Invalid_play_observation | Invalid_room_request -> `Bad_request
    | Play_bearer_required | Invalid_play_credential -> `Unauthorized
    | Not_a_seat -> `Forbidden
    | No_such_invite | No_layout | Skill_not_found -> `Not_found
    | Name_taken | No_machine | Program_changed | Room_message_conflict ->
      `Conflict
    | Not_saved
    | Release_failed
    | Encode_failed
    | Capture_failed
    | Screen_failed
    | Layout_invalid
    | Guide_unrendered
    | Skills_unreadable
    | Reference_too_large -> `Internal_server_error
    | Keepers_unreadable
    | Credentials_unreadable
    | Not_deleted
    | Machine_unavailable
    | Participation_unavailable
    | Skills_unpublished
    | Skills_not_configured
    | Skills_source_unavailable
    | References_unreadable
    | Reference_unreadable
    | Room_unavailable -> `Service_unavailable

  let repository_default_status : repository -> Httpun.Status.t = function
    | Repository_has_no_codebase | Repository_unknown | Repository_missing -> `Bad_request
    | Repository_not_found -> `Not_found
    | Repository_ambiguous -> `Conflict
    | Repository_catalog_unavailable -> `Internal_server_error

  let lane_addon_default_status : lane_addon -> Httpun.Status.t = function
    | Invalid_machine_stream -> `Bad_request
    | Machine_observation_unavailable -> `Service_unavailable
    | Machine_mark_superseded -> `Conflict
    | Machine_sound_absent -> `Not_found

  let ide_default_status : ide -> Httpun.Status.t = function
    | Invalid_codebase
    | Missing_ide_scope
    | Invalid_file_path
    | Invalid_ask
    | Keeper_unknown
    | Playground_missing -> `Bad_request
    | Ask_store_unavailable -> `Internal_server_error
    | Tool_activity_unavailable | Lsp_process_manager_unavailable -> `Service_unavailable

  let attachment_default_status : attachment -> Httpun.Status.t = function
    | Empty_upload
    | Invalid_id
    | Invalid_keeper
    | Invalid_max_px
    | Invalid_multipart
    | Invalid_page_number
    | Invalid_query
    | Missing_id
    | Truncated_upload -> `Bad_request
    | Forbidden_ephemeral_scope -> `Forbidden
    | Page_out_of_range | Pdf_text_not_served -> `Not_found
    | Payload_too_large -> `Payload_too_large
    | Encrypted_document
    | Forbidden_mime
    | Mime_mismatch
    | Not_a_document
    | Unsupported_format -> `Unsupported_media_type
    | Not_an_image -> `Code 422
    | Store_io_failed | Transform_failed | Upload_read_failed -> `Internal_server_error
    | Attachment_unreadable
    | Document_renderer_unavailable
    | Shared_attachment_unavailable -> `Service_unavailable

  let hitl_default_status : hitl -> Httpun.Status.t = function
    | Approval_not_found -> `Not_found
    | Tool_approval_reviewer_unauthorized -> `Forbidden
    | Tool_approval_review_pending -> `Service_unavailable
    | Rearmed_start_blocked | Status_conflict -> `Conflict
    | Journal_corrupt
    | Journal_unavailable
    | Queue_unavailable -> `Service_unavailable

  let memory_cleanup_default_status : memory_cleanup -> Httpun.Status.t = function
    | Duplicate_source_reference
    | Empty_source_references
    | Invalid_expected_snapshot_sha256
    | Invalid_keeper_name
    | Invalid_source_reference -> `Bad_request
    | Working_context_not_found -> `Not_found
    | Snapshot_conflict | Source_reference_not_current -> `Conflict
    | Memory_unwritable | Working_context_store_unavailable -> `Service_unavailable

  let memory_act_default_status : memory_act -> Httpun.Status.t = function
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
    | Keeper_not_registered -> `Conflict
    | No_writer_in_process -> `Service_unavailable

  let key_account_default_status : key_account -> Httpun.Status.t = function
    | Integration_takes_no_key
    | Not_a_key_account
    | Not_a_key
    | Unknown_integration -> `Bad_request
    | Registration_refused | Removal_refused | Replacement_refused -> `Forbidden
    | Unknown_account -> `Not_found
    | Account_call_running
    | Key_missing
    | Key_unreadable
    | Removal_left -> `Conflict
    | Account_not_removed
    | Configuration_unavailable
    | Files_not_reached
    | Home_not_removed
    | Key_not_removed
    | Key_not_stored
    | Registration_not_recorded
    | Removal_not_recorded
    | Replacement_not_recorded -> `Service_unavailable

  let preview_keeper_default_status : preview_keeper -> Httpun.Status.t = function
    | Message_too_long
    | Message_blank
    | Runtime_not_supported
    | Account_runtime_invalid -> `Bad_request
    | Turn_refused | Native_tools_refused | Deletion_refused -> `Forbidden
    | Unknown_keeper | Unknown_conversation -> `Not_found
    | Keeper_has_no_runtime
    | Conversation_changed
    | Conversation_on_other_subscription
    | Runtime_reassigned
    | Not_signed_in
    | Key_refused -> `Conflict
    | No_quota -> `Too_many_requests
    | Configuration_refused | Conversation_row_not_understood -> `Internal_server_error
    | No_answer -> `Bad_gateway
    | Not_started
    | Answer_unrecorded
    | Conversation_row_half_written
    | Conversation_record_unavailable
    | Conversation_not_deleted
    | Server_unavailable -> `Service_unavailable
    | Silent -> `Gateway_timeout

  let shared_board_default_status : shared_board -> Httpun.Status.t = function
    | Invalid_board_comment_page | Unsupported_board_post_response_format -> `Bad_request
    | Shared_board_unavailable -> `Service_unavailable

  let keeper_read_default_status : keeper_read -> Httpun.Status.t = function
    | Keeper_efficiency_invalid_month
    | Keeper_efficiency_invalid_active_only
    | Invalid_execution_id
    | Invalid_execution_query
    | Invalid_execution_ids
    | Invalid_turn_ref
    | Invalid_metrics_limit
    | Invalid_activity_window -> `Bad_request
    | Tool_call_not_found | Turn_record_not_found -> `Not_found
    | Tool_call_ambiguous -> `Conflict
    | Keeper_efficiency_unavailable
    | Tool_call_store_unavailable
    | Turn_record_unavailable
    | Keeper_event_queue_audit_unavailable
    | Metrics_store_unavailable
    | Metrics_projection_invalid
    | Turn_log_unavailable -> `Service_unavailable
    | Activity_summary_rows_invalid | Tool_call_row_unreadable | Turn_log_line_undecodable ->
      `Internal_server_error

  let observer_default_status : observer -> Httpun.Status.t = function
    | Observer_instance_required | Observer_instance_ambiguous -> `Bad_request
    | Observer_instance_changed -> `Conflict

  let runtime_config_default_status : runtime_config -> Httpun.Status.t = function
    | Runtime_assignment_revision_conflict | Runtime_account_changed -> `Conflict
    | Runtime_config_not_written -> `Service_unavailable
    | Model_settings_refused -> `Bad_request

  let diagnostics_default_status : diagnostics -> Httpun.Status.t = function
    | Invalid_memprof_query -> `Bad_request
    | Memprof_unknown_site -> `Not_found
    | Memprof_instance_changed | Memprof_profile_changed -> `Conflict

  let skill_editor_default_status : skill_editor -> Httpun.Status.t = function
    | Source_path_rejected
    | Confirmation_required
    | Invalid_package_id
    | Validation_failed -> `Bad_request
    | Source_read_only -> `Forbidden
    | Snapshot_not_registered
    | Snapshot_uninitialized
    | Reference_not_current
    | Source_not_ready
    | Source_file_missing -> `Not_found
    | Package_already_exists | Recovery_required -> `Conflict
    | Source_too_large -> `Payload_too_large
    | Invalid_workspace
    | Source_read_failed
    | Write_failed
    | Quarantine_failed -> `Internal_server_error

  let default_status : t -> Httpun.Status.t = function
    | Invalid_request | Invalid_json | Validation_error -> `Bad_request
    | Not_found -> `Not_found
    | Conflict | Revision_conflict | Keeper_boot_phase_conflict -> `Conflict
    | Internal_error -> `Internal_server_error
    | Not_ready | Service_unavailable -> `Service_unavailable
    | Auth c -> auth_default_status c
    | Workspace c -> workspace_default_status c
    | Artifact c -> artifact_default_status c
    | Draft c -> draft_default_status c
    | Play c -> play_default_status c
    | Repository c -> repository_default_status c
    | Lane_addon c -> lane_addon_default_status c
    | Ide c -> ide_default_status c
    | Attachment c -> attachment_default_status c
    | Hitl c -> hitl_default_status c
    | Memory_cleanup c -> memory_cleanup_default_status c
    | Memory_act c -> memory_act_default_status c
    | Key_account c -> key_account_default_status c
    | Preview_keeper c -> preview_keeper_default_status c
    | Shared_board c -> shared_board_default_status c
    | Keeper_read c -> keeper_read_default_status c
    | Observer c -> observer_default_status c
    | Runtime_config c -> runtime_config_default_status c
    | Diagnostics c -> diagnostics_default_status c
    | Skill_editor c -> skill_editor_default_status c

  let all_auth =
    Masc_domain.Auth_error_code.
      [ Invalid_token
      ; Token_expired
      ; Same_origin_blocked
      ; Insufficient_role
      ; Actor_mismatch
      ; Missing_token
      ; Unknown
      ]

  let all : t list =
    [ Invalid_request
    ; Invalid_json
    ; Not_found
    ; Conflict
    ; Revision_conflict
    ; Not_ready
    ; Validation_error
    ; Service_unavailable
    ; Internal_error
    ; Keeper_boot_phase_conflict
    ]
    @ List.map (fun c -> Auth c) all_auth
    @ List.map (fun c -> Workspace c) all_of_workspace
    @ List.map (fun c -> Artifact c) all_of_artifact
    @ List.map (fun c -> Draft c) all_of_draft
    @ List.map (fun c -> Play c) all_of_play
    @ List.map (fun c -> Repository c) all_of_repository
    @ List.map (fun c -> Lane_addon c) all_of_lane_addon
    @ List.map (fun c -> Ide c) all_of_ide
    @ List.map (fun c -> Attachment c) all_of_attachment
    @ List.map (fun c -> Hitl c) all_of_hitl
    @ List.map (fun c -> Memory_cleanup c) all_of_memory_cleanup
    @ List.map (fun c -> Memory_act c) all_of_memory_act
    @ List.map (fun c -> Key_account c) all_of_key_account
    @ List.map (fun c -> Preview_keeper c) all_of_preview_keeper
    @ List.map (fun c -> Shared_board c) all_of_shared_board
    @ List.map (fun c -> Keeper_read c) all_of_keeper_read
    @ List.map (fun c -> Observer c) all_of_observer
    @ List.map (fun c -> Runtime_config c) all_of_runtime_config
    @ List.map (fun c -> Diagnostics c) all_of_diagnostics
    @ List.map (fun c -> Skill_editor c) all_of_skill_editor
end

type t =
  { status : Httpun.Status.t
  ; code : Code.t option
  ; message : string
  ; fields : (string * Yojson.Safe.t) list
  }

let make ?status ?(fields = []) code message =
  let status =
    match status with
    | Some s -> s
    | None -> Code.default_status code
  in
  { status; code = Some code; message; fields }

let message_only ~status ?(fields = []) message =
  { status; code = None; message; fields }

let of_masc_error (err : Masc_domain.masc_error) =
  let message = Masc_domain.masc_error_to_string err in
  match err with
  | Masc_domain.Auth auth_err ->
    let auth_code = Masc_domain.auth_error_code_of_error (Masc_domain.Auth auth_err) in
    make (Code.Auth auth_code) message
  | Masc_domain.Task (Masc_domain.Task_error.NotFound _) ->
    make ~status:`Not_found Code.Not_found message
  | Masc_domain.Task (Masc_domain.Task_error.VerificationSuperseded _) ->
    make ~status:`Conflict Code.Conflict message
  | Masc_domain.Task
      ( Masc_domain.Task_error.AlreadyClaimed _
      | Masc_domain.Task_error.BacklogVersionConflict _ ) ->
    make ~status:`Bad_request Code.Conflict message
  | Masc_domain.Task
      ( Masc_domain.Task_error.InvalidState _
      | Masc_domain.Task_error.InvalidId _
      | Masc_domain.Task_error.TransitionRejected _ ) ->
    make ~status:`Bad_request Code.Validation_error message
  | Masc_domain.Agent (Masc_domain.Agent_error.NotFound _) ->
    make ~status:`Not_found Code.Not_found message
  | Masc_domain.Agent (Masc_domain.Agent_error.InvalidName _) ->
    make ~status:`Bad_request Code.Validation_error message
  | Masc_domain.System Masc_domain.System_error.NotInitialized ->
    make ~status:`Bad_request Code.Not_ready message
  | Masc_domain.System (Masc_domain.System_error.ValidationError _) ->
    make ~status:`Bad_request Code.Validation_error message
  | Masc_domain.System (Masc_domain.System_error.StructuredValidation { field; reason = _ }) ->
    let fields =
      match field with
      | Some name -> [ "field", `String name ]
      | None -> []
    in
    make ~status:`Bad_request ~fields Code.Validation_error message
  | Masc_domain.System (Masc_domain.System_error.IoError _) ->
    make ~status:`Service_unavailable Code.Service_unavailable message
  | Masc_domain.System (Masc_domain.System_error.LockContention { key; attempts }) ->
    make
      ~status:`Service_unavailable
      ~fields:[ "key", `String key; "attempts", `Int attempts ]
      Code.Service_unavailable
      message
  | Masc_domain.System (Masc_domain.System_error.StorageUnavailable { store; detail = _ }) ->
    make
      ~status:`Service_unavailable
      ~fields:[ "store", `String store ]
      Code.Service_unavailable
      message

let of_decode_error ?code (err : Json_decode_fields.decode_error) =
  let default_code, fields =
    match err with
    | Json_decode_fields.Invalid_json_syntax { detail = _ } -> Code.Invalid_json, []
    | Json_decode_fields.Expected_object { context = _; actual } ->
      Code.Invalid_request, [ "actual", `String actual ]
    | Json_decode_fields.Missing_field { field } ->
      Code.Invalid_request, [ "field", `String field ]
    | Json_decode_fields.Object_mismatch { context = _; unknown; repeated; missing } ->
      let names label = function
        | [] -> None
        | names -> Some (label, `List (List.map (fun name -> `String name) names))
      in
      ( Code.Invalid_request
      , List.filter_map
          Fun.id
          [ names "missing" missing; names "unknown" unknown; names "repeated" repeated ] )
    | Json_decode_fields.Field_type_mismatch { field; expected; actual } ->
      ( Code.Invalid_request
      , [ "field", `String field
        ; "expected", `String expected
        ; "actual", `String actual
        ] )
    | Json_decode_fields.Invalid_field_value { field; reason = _ } ->
      Code.Invalid_request, [ "field", `String field ]
    | Json_decode_fields.Element_error { context = _; index; cause = _ } ->
      Code.Invalid_request, [ "index", `Int index ]
  in
  let resolved_code =
    match code with
    | Some c -> c
    | None -> default_code
  in
  make
    ~status:`Bad_request
    ~fields
    resolved_code
    (Json_decode_fields.decode_error_to_string err)

let expected_workspace error =
  let code =
    match error with
    | Workspace.Invalid_workspace_precondition ->
      Code.Workspace Code.Invalid_workspace_precondition
    | Workspace.Workspace_precondition_failed ->
      Code.Workspace Code.Workspace_precondition_failed
  in
  make code (Workspace.expected_workspace_error_message error)

let code_field code = ("code", `String (Code.to_string code))

let json ?code ?(fields = []) sentence =
  let code_member =
    match code with
    | None -> []
    | Some code -> [ code_field code ]
  in
  `Assoc (((Refusal_sentence.field, `String sentence) :: code_member) @ fields)

let to_json t = json ?code:t.code ~fields:t.fields t.message

let to_status_and_json t = t.status, to_json t

let expected_workspace_error error =
  let status, code =
    match error with
    | Workspace.Invalid_workspace_precondition ->
      `Bad_request, Code.Workspace Code.Invalid_workspace_precondition
    | Workspace.Workspace_precondition_failed ->
      `Conflict, Code.Workspace Code.Workspace_precondition_failed
  in
  status, json ~code (Workspace.expected_workspace_error_message error)
