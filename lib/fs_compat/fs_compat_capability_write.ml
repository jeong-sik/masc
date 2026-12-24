open Fs_compat_internal

let open_atomic_temp_file ~temp_dir () =
  Atomic_replace.open_atomic_temp_file ~temp_dir ()
;;

let is_capability_leaf = Capability_leaf.is_valid

type capability_publication_target = Atomic_write.capability_publication_target

type capability_publication_target_error =
  Atomic_write.capability_publication_target_error

type directory_file = Atomic_write.directory_file =
  { leaf : string
  ; content : string
  ; permissions : int
  }

type directory_payload = Atomic_write.directory_payload

type directory_payload_error = Atomic_write.directory_payload_error =
  | Invalid_directory_leaf of string
  | Duplicate_directory_leaf of string
  | Invalid_directory_file_permissions of { leaf : string; permissions : int }

let directory_payload = Atomic_write.directory_payload
let directory_payload_error_to_string = Atomic_write.directory_payload_error_to_string

module Publication_recovery = struct
  include Publication_recovery_access

  let directory_leaf = Capability_recovery_store_model.recovery_directory_leaf

  type lane_open_error_category =
    | Invalid_owner_category
    | Reconciliation_blocked_category
    | Store_failed_category

  let lane_open_error_category = function
    | Invalid_owner _ -> Invalid_owner_category
    | Reconciliation_blocked _ -> Reconciliation_blocked_category
    | Store_failed _ -> Store_failed_category
  ;;

  module Core = Capability_recovery_obligation

  let safe_exception = function
    | Unix.Unix_error (error, _, _) -> "os=" ^ Unix.error_message error
    | Eio.Io (Eio.Fs.E error, _) ->
      (match error with
       | Eio.Fs.Permission_denied _ -> "permission_denied"
       | Eio.Fs.Not_found _ -> "not_found"
       | Eio.Fs.Already_exists _ -> "already_exists"
       | Eio.Fs.File_too_large -> "file_too_large"
       | Eio.Fs.Not_native _ -> "not_native")
    | Eio.Io _ -> "io_error"
    | Sys_error _ -> "system_io_error"
    | _ -> "other_error"
  ;;

  let safe_failure (failure : Core.failure) =
    let cause = match failure.cause with
      | Validation_failed _ -> "invalid_record_or_input"
      | Io_failed {exception_; _} | Write_failed {exception_; _} -> safe_exception exception_
      | Unexpected_resource_kind _ -> "unexpected_resource_kind"
      | Resource_identity_changed _ -> "identity_changed"
      | Posix_descriptor_unavailable -> "descriptor_unavailable"
      | Existing_record_does_not_match -> "record_mismatch"
      | Created_record_identity_unavailable -> "identity_unavailable"
      | Missing_record -> "record_missing" in
    Printf.sprintf "stage=%s cause=%s" (Core.operation_to_string failure.operation) cause
  ;;

  let safe_registry_error (error : registry_error) =
    Printf.sprintf "%s cleanup_failures=%d" (safe_failure error.failure)
      (List.length error.cleanup_failures)
  ;;

  let safe_lane_open_error = function
    | Invalid_owner _ -> "invalid_owner"
    | Reconciliation_blocked _ -> "reconciliation_blocked"
    | Store_failed error -> "store_failed " ^ safe_registry_error error
  ;;

  let safe_lane_release_failure (error : lane_release_failure) =
    safe_failure error.failure
  ;;
end

let capability_publication_target = Atomic_write.capability_publication_target

let capability_publication_target_error_to_string =
  Atomic_write.capability_publication_target_error_to_string
;;

type capability_write_operation = Atomic_write.capability_write_operation =
  | Atomic_replace_operation
  | Create_exclusive_operation

type capability_write_stage = Atomic_write.capability_write_stage =
  | Acquire_mutation_lease
  | Acquire_publication_lease
  | Inspect_target_entry
  | Verify_target_binding
  | Prepare_recovery_obligation
  | Create_staging_directory
  | Inspect_staging_directory
  | Acquire_staging_directory
  | Apply_staging_directory_permissions
  | Verify_staging_directory_identity
  | Preserve_unbound_recovery_obligation
  | Bind_recovery_obligation
  | Create_staging_entry
  | Inspect_open_resource
  | Write_payload
  | Apply_permissions
  | Sync_payload
  | Close_payload
  | Verify_entry_identity
  | Publish_replace
  | Publish_exclusive
  | Sync_staging_directory
  | Sync_parent
  | Remove_staging_directory
  | Close_staging_directory
  | Discharge_bound_recovery_obligation
  | Cleanup_close
  | Cleanup_verify_identity
  | Cleanup_unlink
  | Cleanup_sync_staging_directory
  | Cleanup_verify_staging_directory_identity
  | Cleanup_remove_staging_directory
  | Cleanup_close_staging_directory
  | Cleanup_sync_parent

type capability_write_target_effect = Atomic_write.capability_write_target_effect =
  | Target_unchanged
  | Target_created
  | Target_replaced
  | Target_state_unknown

type capability_write_operation_failure =
  Atomic_write.capability_write_operation_failure =
  { exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  }

type capability_write_payload_failure = Atomic_write.capability_write_payload_failure =
  { exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  ; bytes_written : int
  }

type capability_write_cause = Atomic_write.capability_write_cause =
  | Invalid_recovery_target of capability_publication_target_error
  | Mutation_contended
  | Target_already_exists
  | Posix_descriptor_unavailable
  | Unexpected_resource_kind of Eio.File.Stat.kind
  | Resource_identity_unavailable
  | Resource_identity_changed
  | Payload_write_failed of capability_write_payload_failure
  | Operation_failed of capability_write_operation_failure

type capability_write_failure = Atomic_write.capability_write_failure =
  { stage : capability_write_stage
  ; cause : capability_write_cause
  }

type capability_recovery_phase = Atomic_write.capability_recovery_phase =
  | Recovery_prepare
  | Recovery_preserve_unbound
  | Recovery_bind
  | Recovery_discharge_prepared
  | Recovery_discharge_bound

type capability_recovery_removal_transition =
  Atomic_write.capability_recovery_removal_transition =
  | Recovery_discharge_active
  | Recovery_discharge_owned
  | Recovery_active_to_owned
  | Recovery_active_to_forensic
  | Recovery_owned_to_forensic

type capability_recovery_effect = Atomic_write.capability_recovery_effect =
  | Recovery_no_record_change
  | Recovery_layout_may_be_incomplete
  | Recovery_layout_ready
  | Recovery_active_record_state_unknown
  | Recovery_active_record_durable
  | Recovery_active_record_discharged
  | Recovery_owned_record_state_unknown_with_active
  | Recovery_owned_record_durable_with_active
  | Recovery_owned_record_durable
  | Recovery_owned_record_discharged
  | Recovery_forensic_record_state_unknown_with_source
  | Recovery_forensic_record_durable_with_source
  | Recovery_forensic_record_durable
  | Recovery_source_removal_durability_unknown of
      capability_recovery_removal_transition

type capability_recovery_failure = Atomic_write.capability_recovery_failure

let capability_recovery_phase_to_string =
  Atomic_write.capability_recovery_phase_to_string
;;

let capability_recovery_effect_to_string =
  Atomic_write.capability_recovery_effect_to_string
;;

let capability_recovery_failure_phase =
  Atomic_write.capability_recovery_failure_phase
;;

let capability_recovery_failure_effect =
  Atomic_write.capability_recovery_failure_effect
;;

let capability_recovery_failure_to_string =
  Atomic_write.capability_recovery_failure_to_string
;;

type capability_recovery_access_failure =
  Atomic_write.capability_recovery_access_failure =
  | Recovery_access_not_available

type capability_write_primary_failure =
  Atomic_write.capability_write_primary_failure =
  | Write_primary_failure of capability_write_failure
  | Recovery_primary_failure of capability_recovery_failure
  | Recovery_access_primary_failure of capability_recovery_access_failure

type capability_write_cleanup_failure =
  Atomic_write.capability_write_cleanup_failure =
  | Write_cleanup_failure of capability_write_failure
  | Recovery_cleanup_failure of capability_recovery_failure

type capability_write_error = Atomic_write.capability_write_error =
  { operation : capability_write_operation
  ; target_effect : capability_write_target_effect
  ; primary_failure : capability_write_primary_failure
  ; cleanup_failures : capability_write_cleanup_failure list
  }

type capability_directory_sync_error = Atomic_write.capability_directory_sync_error =
  { failure : capability_write_failure
  ; cleanup_failures : capability_write_failure list
  }

type capability_write_cancellation = Atomic_write.capability_write_cancellation =
  { operation : capability_write_operation
  ; target_effect : capability_write_target_effect
  ; interrupted_primary_failure : capability_write_primary_failure option
  ; interrupted_recovery : capability_recovery_failure option
  ; cleanup_failures : capability_write_cleanup_failure list
  }

exception Capability_write_cancelled = Atomic_write.Capability_write_cancelled

let replace_capability_file = Atomic_write.replace_capability_file

let create_capability_file_exclusive =
  Atomic_write.create_capability_file_exclusive
;;

let create_capability_directory_exclusive =
  Atomic_write.create_capability_directory_exclusive
;;

let capability_write_error_to_string = Atomic_write.capability_write_error_to_string

let capability_write_operation_to_string =
  Atomic_write.capability_write_operation_to_string
;;

let capability_write_stage_to_string = Atomic_write.capability_write_stage_to_string

let capability_write_target_effect_to_string =
  Atomic_write.capability_write_target_effect_to_string
;;

let capability_write_cause_to_string = Atomic_write.capability_write_cause_to_string
let capability_write_failure_to_string = Atomic_write.capability_write_failure_to_string
let sync_directory_capability = Atomic_write.sync_directory_capability

let is_atomic_orphan_name = Atomic_temp_name.is_name
let is_unpublished_write_name = Atomic_temp_name.is_unpublished_write_name
let try_lock_stage_fd_for_testing = Stage_flock.try_lock_exclusive_fd
type atomic_orphan_cleanup_operation = Atomic_orphan_cleanup.atomic_orphan_cleanup_operation =
  | Inspect_cleanup_root
  | Read_cleanup_directory
  | Inspect_orphan
  | Create_recovery_directory
  | Sync_recovery_parent
  | Link_preserved_orphan
  | Verify_preserved_orphan
  | Sync_preserved_orphan
  | Sync_recovery_directory
  | Delete_empty_orphan
  | Delete_preserved_source
  | Sync_source_directory
  | Close_cleanup_descriptor

type atomic_orphan_cleanup_cause = Atomic_orphan_cleanup.atomic_orphan_cleanup_cause =
  | Unix_failure of Unix.error * string * string
  | Sys_failure of string
  | Unexpected_file_kind of Unix.file_kind
  | Outside_ownership_root of { ownership_root : string }
  | Identity_changed
  | Other_failure of exn

type atomic_orphan_cleanup_failure = Atomic_orphan_cleanup.atomic_orphan_cleanup_failure =
  { operation : atomic_orphan_cleanup_operation
  ; path : string
  ; cause : atomic_orphan_cleanup_cause
  }

type atomic_orphan_cleanup_report = Atomic_orphan_cleanup.atomic_orphan_cleanup_report =
  { inspected : int
  ; deleted : int
  ; preserved : int
  ; failures : atomic_orphan_cleanup_failure list
  }

let atomic_orphan_cleanup_failure_to_string =
  Atomic_orphan_cleanup.atomic_orphan_cleanup_failure_to_string
;;

let cleanup_atomic_orphans
      ?unlink_private_jsonl_stages
      ?recovery_parent
      ?recovery_ownership_root
      ~ownership_root
      ~base_path
      ()
  =
  Atomic_orphan_cleanup.cleanup_atomic_orphans
    ?unlink_private_jsonl_stages
    ?recovery_parent
    ?recovery_ownership_root
    ~ownership_root
    ~base_path
    ()
;;
