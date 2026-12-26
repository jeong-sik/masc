(** What a capability publication is given and what it answers: the target, the
    payload, the stages of the write, and the typed failures of the write, of
    its recovery record and of its cleanup.

    This module is private to [fs_compat_internal] and has no interface file.
    [Atomic_write] includes it. *)

module Recovery = Capability_recovery_obligation

type capability_publication_target_error =
  | Recovery_target_validation_failed of Recovery.validation_error

type capability_publication_target =
  { allowed_root_path : string
  ; allowed_root : Recovery.identity
  ; parent_components : Capability_leaf.t list
  ; target_leaf : Capability_leaf.t
  ; permissions : Recovery.permissions
  }

type directory_file =
  { leaf : string
  ; content : string
  ; permissions : int
  }

type captured_directory_file =
  { captured_leaf : Capability_leaf.t
  ; captured_content : string
  ; captured_permissions : Recovery.permissions
  }

type directory_payload = captured_directory_file list

type directory_payload_error =
  | Invalid_directory_leaf of string
  | Duplicate_directory_leaf of string
  | Invalid_directory_file_permissions of { leaf : string; permissions : int }

module Directory_leaf_set = Set.Make (String)

let directory_payload files =
  let rec capture seen captured = function
    | [] -> Ok (List.rev captured)
    | (file : directory_file) :: rest ->
      if String.contains file.leaf '\000' || not (Capability_leaf.is_valid file.leaf)
      then Error (Invalid_directory_leaf file.leaf)
      else if Directory_leaf_set.mem file.leaf seen
      then Error (Duplicate_directory_leaf file.leaf)
      else
        match Recovery.permissions_of_int file.permissions with
        | Error _ ->
          Error (Invalid_directory_file_permissions
                   { leaf = file.leaf; permissions = file.permissions })
        | Ok permissions ->
          (match Capability_leaf.of_string file.leaf with
           | None -> Error (Invalid_directory_leaf file.leaf)
           | Some leaf ->
             capture (Directory_leaf_set.add file.leaf seen)
               ({ captured_leaf = leaf; captured_content = file.content
                ; captured_permissions = permissions } :: captured) rest)
  in
  capture Directory_leaf_set.empty [] files
;;

let directory_payload_error_to_string = function
  | Invalid_directory_leaf leaf -> Printf.sprintf "invalid directory leaf %S" leaf
  | Duplicate_directory_leaf leaf -> Printf.sprintf "duplicate directory leaf %S" leaf
  | Invalid_directory_file_permissions { leaf; permissions } ->
    Printf.sprintf "invalid directory file permissions %d for %S" permissions leaf
;;

type publication_payload =
  | File_payload of string
  | Directory_payload of directory_payload

let capability_publication_target_error_to_string = function
  | Recovery_target_validation_failed error ->
    Recovery.validation_error_to_string error
;;

let capability_publication_target
      ~allowed_root_path
      ~allowed_root_device
      ~allowed_root_inode
      ~parent_components
      ~target_leaf
      ~permissions
  =
  match
    Recovery.identity ~dev:allowed_root_device ~ino:allowed_root_inode
  with
  | Error error -> Error (Recovery_target_validation_failed error)
  | Ok allowed_root ->
    (match Recovery.permissions_of_int permissions with
     | Error error -> Error (Recovery_target_validation_failed error)
     | Ok permissions ->
       (match
          Recovery.locator
            ~allowed_root_path
            ~allowed_root
            ~parent_components
            ~parent:allowed_root
            ~target_leaf
            ~initial_target:Recovery.Absent
        with
        | Error error -> Error (Recovery_target_validation_failed error)
        | Ok validated ->
          Ok
            { allowed_root_path =
                Recovery.locator_allowed_root_path validated
            ; allowed_root
            ; parent_components =
                Recovery.locator_parent_components validated
            ; target_leaf = Recovery.locator_target_leaf validated
            ; permissions
            }))
;;

type capability_write_operation =
  | Atomic_replace_operation
  | Create_exclusive_operation

type capability_write_stage =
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

type capability_write_target_effect =
  | Target_unchanged
  | Target_created
  | Target_replaced
  | Target_state_unknown

type capability_write_operation_failure =
  { exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  }

type capability_write_payload_failure =
  { exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  ; bytes_written : int
  }

type capability_write_cause =
  | Invalid_recovery_target of capability_publication_target_error
  | Mutation_contended
  | Target_already_exists
  | Posix_descriptor_unavailable
  | Unexpected_resource_kind of Eio.File.Stat.kind
  | Resource_identity_unavailable
  | Resource_identity_changed
  | Payload_write_failed of capability_write_payload_failure
  | Operation_failed of capability_write_operation_failure

type capability_write_failure =
  { stage : capability_write_stage
  ; cause : capability_write_cause
  }

type capability_recovery_phase =
  | Recovery_prepare
  | Recovery_preserve_unbound
  | Recovery_bind
  | Recovery_discharge_prepared
  | Recovery_discharge_bound

type capability_recovery_removal_transition =
  | Recovery_discharge_active
  | Recovery_discharge_owned
  | Recovery_active_to_owned
  | Recovery_active_to_forensic
  | Recovery_owned_to_forensic

type capability_recovery_effect =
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

type recovery_failure_detail =
  | Recovery_transition_failed of Recovery.transition_error
  | Recovery_transition_interrupted of
      { reason : exn
      ; cleanup_failures : Recovery.failure list
      }

type capability_recovery_failure =
  { recovery_phase : capability_recovery_phase
  ; recovery_effect : capability_recovery_effect
  ; recovery_detail : recovery_failure_detail
  }

type capability_recovery_access_failure = Recovery_access_not_available

type capability_write_primary_failure =
  | Write_primary_failure of capability_write_failure
  | Recovery_primary_failure of capability_recovery_failure
  | Recovery_access_primary_failure of capability_recovery_access_failure

type capability_write_cleanup_failure =
  | Write_cleanup_failure of capability_write_failure
  | Recovery_cleanup_failure of capability_recovery_failure

type capability_write_error =
  { operation : capability_write_operation
  ; target_effect : capability_write_target_effect
  ; primary_failure : capability_write_primary_failure
  ; cleanup_failures : capability_write_cleanup_failure list
  }

type capability_directory_sync_error =
  { failure : capability_write_failure
  ; cleanup_failures : capability_write_failure list
  }

type capability_write_cancellation =
  { operation : capability_write_operation
  ; target_effect : capability_write_target_effect
  ; interrupted_primary_failure : capability_write_primary_failure option
  ; interrupted_recovery : capability_recovery_failure option
  ; cleanup_failures : capability_write_cleanup_failure list
  }

exception Capability_write_failed of
  capability_write_failure * capability_write_failure list

exception Capability_write_cancelled of exn * capability_write_cancellation

exception Write_cleanup_failed_on_cancellation of
  exn * capability_write_failure list

let capability_recovery_failure_phase failure = failure.recovery_phase
let capability_recovery_failure_effect failure = failure.recovery_effect
