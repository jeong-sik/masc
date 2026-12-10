let find_char_from = Keeper_sandbox_stderr_classifier.find_char_from

let max_docker_mount_path_log_len =
  Keeper_sandbox_stderr_classifier.max_mount_path_log_len
;;

let docker_mount_failure_looks_daemon_originated =
  Keeper_sandbox_stderr_classifier.looks_daemon_originated_mount_failure
;;

let extract_quoted_value_after =
  Keeper_sandbox_stderr_classifier.extract_quoted_value_after
;;

let docker_mount_failure_path output =
  match Keeper_sandbox_stderr_classifier.classify_mount_failure output with
  | Some { Keeper_sandbox_stderr_classifier.mount_path } -> Some mount_path
  | None -> None
;;

let docker_output_mentions_mount_failure output =
  Option.is_some (docker_mount_failure_path output)
;;

let docker_failure_output_for_log output =
  if docker_output_mentions_mount_failure output
  then Exec_policy.truncate_for_log ~max_len:max_docker_mount_path_log_len output
  else Exec_policy.truncate_for_log output
;;

let optional_context_field key = function
  | None -> []
  | Some value when String.trim value = "" -> []
  | Some value -> [ Printf.sprintf "%s=%S" key value ]
;;

let docker_mount_failure_context_suffix
      ?base_path_hash
      ?keeper_name
      ?image
      ?status_label
      ?container_kind
      ?network_label
      output
  =
  match docker_mount_failure_path output with
  | None -> ""
  | Some mount_path ->
    let fields =
      [ "docker_mount_failure=true"; Printf.sprintf "mount_path=%S" mount_path ]
      @ optional_context_field "base_path_hash" base_path_hash
      @ optional_context_field "keeper" keeper_name
      @ optional_context_field "image" image
      @ optional_context_field "status" status_label
      @ optional_context_field "container_kind"
        (Option.map Keeper_sandbox_runtime_classify.container_kind_to_string container_kind)
      @ optional_context_field "network" network_label
    in
    " " ^ String.concat " " fields
;;

let optional_json_string_field key = function
  | None -> []
  | Some value when String.trim value = "" -> []
  | Some value -> [ key, `String value ]
;;

let docker_mount_failure_details
      ?image
      ?status_label
      ?container_kind
      ?network_label
      ~base_path_hash
      ~keeper_name
      ~output
      ()
  =
  match docker_mount_failure_path output with
  | None -> None
  | Some mount_path ->
    Some
      (`Assoc
        ([ "event", `String "keeper_docker_mount_failure"
         ; "mount_path", `String mount_path
         ; "base_path_hash", `String base_path_hash
         ; "keeper", `String keeper_name
         ; "output_excerpt", `String (docker_failure_output_for_log output)
         ]
         @ optional_json_string_field "image" image
         @ optional_json_string_field "status" status_label
         @ optional_json_string_field "container_kind"
           (Option.map Keeper_sandbox_runtime_classify.container_kind_to_string container_kind)
         @ optional_json_string_field "network" network_label))
;;
