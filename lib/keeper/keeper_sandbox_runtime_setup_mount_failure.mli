val max_docker_mount_path_log_len : int
val docker_mount_failure_path : string -> string option
val docker_output_mentions_mount_failure : string -> bool
val docker_failure_output_for_log : string -> string
val optional_context_field : string -> string option -> string list
val docker_mount_failure_context_suffix :
  ?base_path_hash:string ->
  ?keeper_name:string ->
  ?image:string ->
  ?status_label:string ->
  ?container_kind:Keeper_sandbox_runtime_classify.container_kind -> ?network_label:string -> string -> string
