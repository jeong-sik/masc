(** Docker output / status classifiers for keeper sandbox runtime. *)

type docker_failure_class =
  | Docker_daemon_timeout
  | Docker_runtime_error
  | Image_inspect_timeout
  | Image_inspect_error
  | Docker_info_format_error
  | Image_config_missing
  | Docker_hardening_error

val docker_failure_class_to_string : docker_failure_class -> string

type container_kind =
  | Managed_container
  | Persistent_container
  | Keeper_vm_container
  | Owned_job_container
  | Turn_container

val container_kind_to_string : container_kind -> string
val container_kind_of_string : string -> container_kind option
(** Strict parse of a [masc.mcp.kind] label value. [None] for a word this
    build did not mint. *)

val managed_container_kind : container_kind
val persistent_container_kind : container_kind
val keeper_vm_container_kind : container_kind
val owned_job_container_kind : container_kind
val turn_container_kind : container_kind
val process_status_is_timeout : Unix.process_status -> bool

val classify_docker_info_failure :
  status:Unix.process_status -> docker_failure_class

val classify_image_inspect_failure :
  status:Unix.process_status -> docker_failure_class
