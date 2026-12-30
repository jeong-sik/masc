type t =
  | Name
  | Group
  | Activation_mode
  | Instructions
  | Mention_targets
  | Board_interests
  | Max_context_override
  | Sandbox_profile
  | Network_mode
  | Sandbox_image
  | Docker_memory
  | Docker_pids_limit
  | Docker_nofile_limit
  | Docker_tmpfs_size
  | Microvm_backend
  | Microvm_memory
  | Microvm_cpus
  | Remote_endpoint
  | Observation_run
  | Always_allow
  | Tools_native
  | Tools_masc_enabled
  | Tools_allow
  | Tools_deny
  | Tools_attached_allow
  | Tools_attached_loading
  | Tools_mac_apps
  | Skills_names
  | Voice_always_allow
  | Telemetry_feedback_enabled
  | Telemetry_feedback_window_hours
  | Meter
  | Owned_by_person
[@@deriving enumerate]

type kind =
  | String
  | Bool
  | Int
  | String_array

let keeper = "keeper"
let tools = "keeper.tools"
let skills = "keeper.skills"

let table_and_key = function
  | Name -> keeper, "name"
  | Group -> keeper, "group"
  | Activation_mode -> keeper, "activation_mode"
  | Instructions -> keeper, "instructions"
  | Mention_targets -> keeper, "mention_targets"
  | Board_interests -> keeper, "board_interests"
  | Max_context_override -> keeper, "max_context_override"
  | Sandbox_profile -> keeper, "sandbox_profile"
  | Network_mode -> keeper, "network_mode"
  | Sandbox_image -> keeper, "sandbox_image"
  | Docker_memory -> keeper, "docker_memory"
  | Docker_pids_limit -> keeper, "docker_pids_limit"
  | Docker_nofile_limit -> keeper, "docker_nofile_limit"
  | Docker_tmpfs_size -> keeper, "docker_tmpfs_size"
  | Microvm_backend -> keeper, "microvm_backend"
  | Microvm_memory -> keeper, "microvm_memory"
  | Microvm_cpus -> keeper, "microvm_cpus"
  | Remote_endpoint -> keeper, "remote_endpoint"
  | Observation_run -> keeper, "observation_run"
  | Always_allow -> keeper, "always_allow"
  | Tools_native -> tools, "native"
  | Tools_masc_enabled -> tools, "masc_enabled"
  | Tools_allow -> tools, "allow"
  | Tools_deny -> tools, "deny"
  | Tools_attached_allow -> tools, "attached_allow"
  | Tools_attached_loading -> tools, "attached_loading"
  | Tools_mac_apps -> tools, "mac_apps"
  | Skills_names -> skills, "names"
  | Voice_always_allow -> keeper, "voice_always_allow"
  | Telemetry_feedback_enabled -> keeper, "telemetry_feedback_enabled"
  | Telemetry_feedback_window_hours -> keeper, "telemetry_feedback_window_hours"
  | Meter -> keeper, "meter"
  | Owned_by_person -> keeper, "owned_by_person"
;;

let full_name key =
  let table, name = table_and_key key in
  table ^ "." ^ name
;;

let of_full_name name = List.find_opt (fun key -> String.equal (full_name key) name) all

let kind = function
  | Name
  | Group
  | Activation_mode
  | Instructions
  | Sandbox_profile
  | Network_mode
  | Sandbox_image
  | Docker_memory
  | Docker_tmpfs_size
  | Microvm_backend
  | Microvm_memory
  | Remote_endpoint
  | Observation_run
  | Tools_native
  | Tools_attached_loading -> String
  | Always_allow
  | Tools_masc_enabled
  | Tools_mac_apps
  | Voice_always_allow
  | Telemetry_feedback_enabled
  | Meter
  | Owned_by_person -> Bool
  | Max_context_override | Docker_pids_limit | Docker_nofile_limit
  | Microvm_cpus | Telemetry_feedback_window_hours -> Int
  | Mention_targets | Board_interests | Tools_allow | Tools_deny | Tools_attached_allow | Skills_names ->
    String_array
;;

let reload_scope = function
  | Voice_always_allow -> Shared_types.Config_reload_scope.Hot_reload
  | Name -> Shared_types.Config_reload_scope.Restart_required
  | Group
  | Activation_mode
  | Instructions
  | Mention_targets
  | Board_interests
  | Max_context_override
  | Sandbox_profile
  | Network_mode
  | Sandbox_image
  | Docker_memory
  | Docker_pids_limit
  | Docker_nofile_limit
  | Docker_tmpfs_size
  | Microvm_backend
  | Microvm_memory
  | Microvm_cpus
  | Remote_endpoint
  | Observation_run
  | Always_allow
  | Tools_native
  | Tools_masc_enabled
  | Tools_allow
  | Tools_deny
  | Tools_attached_allow
  | Tools_attached_loading
  | Tools_mac_apps
  | Skills_names
  | Telemetry_feedback_enabled
  | Telemetry_feedback_window_hours
  | Meter
  | Owned_by_person -> Shared_types.Config_reload_scope.Next_turn
;;
