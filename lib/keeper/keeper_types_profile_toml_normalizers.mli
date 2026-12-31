val validate_name : string -> bool
val utf8_repair_string : string -> string
val keeper_batch_limit : unit -> int
val keeper_unified_temperature : unit -> float
val keeper_enable_thinking : unit -> bool option
type sandbox_profile =
  Keeper_types_profile_sandbox.sandbox_profile =
    Docker
  | Micro_vm
  | Remote_ssh
type network_mode =
  Keeper_types_profile_sandbox.network_mode =
    Network_none
  | Network_inherit
  | Network_policy
val sandbox_profile_to_string : sandbox_profile -> string
val sandbox_profile_of_string : string -> sandbox_profile option
val all_sandbox_profiles : sandbox_profile list
val valid_sandbox_profile_strings : string list
val network_mode_to_string : network_mode -> string
val network_mode_of_string : string -> network_mode option
val all_network_modes : network_mode list
val valid_network_mode_strings : string list
val default_network_mode_for_profile : sandbox_profile -> network_mode
type attached_tool_loading =
  Keeper_types_profile_defaults.attached_tool_loading =
    Attached_deferred
  | Attached_eager
val attached_tool_loading_to_string : attached_tool_loading -> string
val attached_tool_loading_of_string : string -> attached_tool_loading option
val all_attached_tool_loadings : attached_tool_loading list
val valid_attached_tool_loading_strings : string list
type keeper_profile_defaults =
  Keeper_types_profile_defaults.keeper_profile_defaults = {
  id : Ids.Keeper_id.t option;
  manifest_path : string option;
  group : string option;
  instructions : string option;
  activation_mode : Keeper_activation_mode.t option;
  mention_targets : string list;
  board_interests : string list;
  sandbox_profile :
    Keeper_types_profile_sandbox.sandbox_profile option;
  sandbox_image : string option;
  network_mode : Keeper_types_profile_sandbox.network_mode option;
  remote_endpoint : string option;
  microvm_backend : Keeper_microvm_backend.t option;
  microvm_memory : Keeper_microvm_guest_size.memory option;
  microvm_cpus : Keeper_microvm_guest_size.cpus option;
  docker_limits : Keeper_docker_limits.t;
  observation_run : Keeper_types_profile_sandbox.observation_run option;
  max_context_override : int option;
  telemetry_feedback_enabled : bool option;
  telemetry_feedback_window_hours : int option;
  always_allow : bool option;
  voice_always_allow : bool option;
  masc_tools_enabled : bool option;
  native_tool_posture : Runtime_native_tools.posture option;
  skill_names : string list option;
  attached_tool_allow : string list option;
  attached_tool_loading :
    Keeper_types_profile_defaults.attached_tool_loading option;
  tool_allow : string list option;
  mac_apps : bool option;
  tool_deny : string list;
  mcp_servers : Runtime_external_mcp_server.t list;
  meter : bool option;
}
val empty_keeper_profile_defaults : keeper_profile_defaults
val dedupe_keep_order : 'a list -> 'a list
val normalize_name_list : string list -> string list
val normalize_board_interests : string list -> string list
