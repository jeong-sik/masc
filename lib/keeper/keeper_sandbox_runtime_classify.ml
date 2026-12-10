(** Docker output / status classifiers for the keeper sandbox runtime.

    Pure functions — no parent-local state. All callers are internal to
    the keeper sandbox (verified via grep across lib/keeper/ + test/).

    Classification results are returned as a typed variant rather than
    string tokens. String serialization is owned by
    {!docker_failure_class_to_string} so retry policy, telemetry, and
    the dashboard surface cannot drift when a class is added or renamed. *)

type docker_failure_class =
  | Docker_daemon_timeout
  | Docker_runtime_error
  | Image_inspect_timeout
  | Image_inspect_error
  | Docker_info_format_error
  | Image_config_missing
  | Docker_hardening_error

let docker_failure_class_to_string = function
  | Docker_daemon_timeout -> "docker_daemon_timeout"
  | Docker_runtime_error -> "docker_runtime_error"
  | Image_inspect_timeout -> "image_inspect_timeout"
  | Image_inspect_error -> "image_inspect_error"
  | Docker_info_format_error -> "docker_info_format_error"
  | Image_config_missing -> "image_config_missing"
  | Docker_hardening_error -> "docker_hardening_error"
;;

type container_kind =
  | Managed_container
  | Persistent_container
  | Keeper_vm_container
  | Owned_job_container
  | Turn_container

let container_kind_to_string = function
  | Managed_container -> "managed"
  | Persistent_container -> "persistent"
  | Keeper_vm_container -> "keeper-vm"
  | Owned_job_container -> "owned-job"
  | Turn_container -> "turn"

let container_kind_of_string word =
  match word with
  | "managed" -> Some Managed_container
  | "persistent" -> Some Persistent_container
  | "keeper-vm" -> Some Keeper_vm_container
  | "owned-job" -> Some Owned_job_container
  | "turn" -> Some Turn_container
  | _ -> None

let managed_container_kind = Managed_container
let persistent_container_kind = Persistent_container
let keeper_vm_container_kind = Keeper_vm_container
let owned_job_container_kind = Owned_job_container
let turn_container_kind = Turn_container

let process_status_is_timeout = function
  | Unix.WEXITED 124 -> true
  | Unix.WEXITED _
  | Unix.WSIGNALED _
  | Unix.WSTOPPED _ ->
    false
;;

(** Classify failures from daemon-probing commands such as [docker info].
    Only the typed process status is authoritative; free-form Docker stderr is
    retained as evidence and never parsed into a control-flow class. *)
let classify_docker_info_failure ~status =
  if process_status_is_timeout status then Docker_daemon_timeout
  else Docker_runtime_error
;;

let classify_image_inspect_failure ~status =
  if process_status_is_timeout status then Image_inspect_timeout
  else Image_inspect_error
;;
