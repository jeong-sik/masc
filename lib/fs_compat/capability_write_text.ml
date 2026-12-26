(** The text of a capability publication's stages, effects and failures.

    This module is private to [fs_compat_internal] and has no interface file.
    [Atomic_write] includes it. *)

open Capability_write_model

let capability_write_operation_to_string = function
  | Atomic_replace_operation -> "atomic_replace"
  | Create_exclusive_operation -> "create_exclusive"
;;

let capability_write_stage_to_string = function
  | Acquire_mutation_lease -> "acquire_mutation_lease"
  | Acquire_publication_lease -> "acquire_publication_lease"
  | Inspect_target_entry -> "inspect_target_entry"
  | Verify_target_binding -> "verify_target_binding"
  | Prepare_recovery_obligation -> "prepare_recovery_obligation"
  | Create_staging_directory -> "create_staging_directory"
  | Inspect_staging_directory -> "inspect_staging_directory"
  | Acquire_staging_directory -> "acquire_staging_directory"
  | Apply_staging_directory_permissions ->
    "apply_staging_directory_permissions"
  | Verify_staging_directory_identity ->
    "verify_staging_directory_identity"
  | Preserve_unbound_recovery_obligation ->
    "preserve_unbound_recovery_obligation"
  | Bind_recovery_obligation -> "bind_recovery_obligation"
  | Create_staging_entry -> "create_staging_entry"
  | Inspect_open_resource -> "inspect_open_resource"
  | Write_payload -> "write_payload"
  | Apply_permissions -> "apply_permissions"
  | Sync_payload -> "sync_payload"
  | Close_payload -> "close_payload"
  | Verify_entry_identity -> "verify_entry_identity"
  | Publish_replace -> "publish_replace"
  | Publish_exclusive -> "publish_exclusive"
  | Sync_staging_directory -> "sync_staging_directory"
  | Sync_parent -> "sync_parent"
  | Remove_staging_directory -> "remove_staging_directory"
  | Close_staging_directory -> "close_staging_directory"
  | Discharge_bound_recovery_obligation ->
    "discharge_bound_recovery_obligation"
  | Cleanup_close -> "cleanup_close"
  | Cleanup_verify_identity -> "cleanup_verify_identity"
  | Cleanup_unlink -> "cleanup_unlink"
  | Cleanup_sync_staging_directory -> "cleanup_sync_staging_directory"
  | Cleanup_verify_staging_directory_identity ->
    "cleanup_verify_staging_directory_identity"
  | Cleanup_remove_staging_directory -> "cleanup_remove_staging_directory"
  | Cleanup_close_staging_directory -> "cleanup_close_staging_directory"
  | Cleanup_sync_parent -> "cleanup_sync_parent"
;;

let capability_write_target_effect_to_string = function
  | Target_unchanged -> "target_unchanged"
  | Target_created -> "target_created"
  | Target_replaced -> "target_replaced"
  | Target_state_unknown -> "target_state_unknown"
;;

let capability_write_cause_to_string = function
  | Invalid_recovery_target error ->
    Printf.sprintf
      "invalid recovery target: %s"
      (capability_publication_target_error_to_string error)
  | Mutation_contended ->
    "another cooperative writer owns this target or parent publication boundary"
  | Target_already_exists -> "target already exists"
  | Posix_descriptor_unavailable -> "POSIX descriptor unavailable"
  | Unexpected_resource_kind kind ->
    Format.asprintf "unexpected resource kind: %a" Eio.File.Stat.pp_kind kind
  | Resource_identity_unavailable -> "resource identity unavailable"
  | Resource_identity_changed -> "resource identity changed"
  | Payload_write_failed { exception_; bytes_written; _ } ->
    Printf.sprintf
      "payload write failed after %d bytes: %s"
      bytes_written
      (Printexc.to_string exception_)
  | Operation_failed { exception_; _ } -> Printexc.to_string exception_
;;

let capability_write_failure_to_string failure =
  Printf.sprintf
    "stage=%s reason=%s"
    (capability_write_stage_to_string failure.stage)
    (capability_write_cause_to_string failure.cause)
;;

let capability_recovery_phase_to_string = function
  | Recovery_prepare -> "prepare"
  | Recovery_preserve_unbound -> "preserve_unbound"
  | Recovery_bind -> "bind"
  | Recovery_discharge_prepared -> "discharge_prepared"
  | Recovery_discharge_bound -> "discharge_bound"
;;

let capability_recovery_removal_transition_to_string = function
  | Recovery_discharge_active -> "discharge_active"
  | Recovery_discharge_owned -> "discharge_owned"
  | Recovery_active_to_owned -> "active_to_owned"
  | Recovery_active_to_forensic -> "active_to_forensic"
  | Recovery_owned_to_forensic -> "owned_to_forensic"
;;

let capability_recovery_effect_to_string = function
  | Recovery_no_record_change -> "no_record_change"
  | Recovery_layout_may_be_incomplete -> "layout_may_be_incomplete"
  | Recovery_layout_ready -> "layout_ready"
  | Recovery_active_record_state_unknown -> "active_record_state_unknown"
  | Recovery_active_record_durable -> "active_record_durable"
  | Recovery_active_record_discharged -> "active_record_discharged"
  | Recovery_owned_record_state_unknown_with_active ->
    "owned_record_state_unknown_with_active"
  | Recovery_owned_record_durable_with_active ->
    "owned_record_durable_with_active"
  | Recovery_owned_record_durable -> "owned_record_durable"
  | Recovery_owned_record_discharged -> "owned_record_discharged"
  | Recovery_forensic_record_state_unknown_with_source ->
    "forensic_record_state_unknown_with_source"
  | Recovery_forensic_record_durable_with_source ->
    "forensic_record_durable_with_source"
  | Recovery_forensic_record_durable -> "forensic_record_durable"
  | Recovery_source_removal_durability_unknown transition ->
    Printf.sprintf
      "source_removal_durability_unknown(%s)"
      (capability_recovery_removal_transition_to_string transition)
;;

let capability_recovery_failure_to_string failure =
  let detail =
    match failure.recovery_detail with
    | Recovery_transition_failed error ->
      Recovery.transition_error_to_string error
    | Recovery_transition_interrupted { reason; cleanup_failures } ->
      let cleanup =
        match cleanup_failures with
        | [] -> ""
        | failures ->
          failures
          |> List.map Recovery.failure_to_string
          |> String.concat "; "
          |> Printf.sprintf " cleanup_failures=[%s]"
      in
      Printf.sprintf
        "transition interrupted reason=%s%s"
        (Printexc.to_string reason)
        cleanup
  in
  Printf.sprintf
    "phase=%s effect=%s reason=%s"
    (capability_recovery_phase_to_string failure.recovery_phase)
    (capability_recovery_effect_to_string failure.recovery_effect)
    detail
;;

let capability_write_primary_failure_to_string = function
  | Write_primary_failure failure -> capability_write_failure_to_string failure
  | Recovery_primary_failure failure ->
    capability_recovery_failure_to_string failure
  | Recovery_access_primary_failure Recovery_access_not_available ->
    "publication recovery access is not available for this Keeper lane"
;;

let capability_write_cleanup_failure_to_string = function
  | Write_cleanup_failure failure -> capability_write_failure_to_string failure
  | Recovery_cleanup_failure failure ->
    capability_recovery_failure_to_string failure
;;

let capability_write_error_to_string (error : capability_write_error) =
  let cleanup =
    match error.cleanup_failures with
    | [] -> ""
    | failures ->
      failures
      |> List.map capability_write_cleanup_failure_to_string
      |> String.concat "; "
      |> Printf.sprintf " cleanup_failures=[%s]"
  in
  Printf.sprintf
    "operation=%s target_effect=%s failure=(%s)%s"
    (capability_write_operation_to_string error.operation)
    (capability_write_target_effect_to_string error.target_effect)
    (capability_write_primary_failure_to_string error.primary_failure)
    cleanup
;;
