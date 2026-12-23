(** Multi-operator RemoteSSH tenancy, workspace-scoped MicroVM volume naming,
    and strict sandbox tier priority (`Tier_remote_ssh ->
    Tier_microvm_firecracker -> Tier_docker_legacy`) with explicit isolation floors and degradation receipts. *)

type scope =
  | Host_global
  | Tenant_user_space of {
      tenant_id : string;
      remote_home : string;
    }

type install_layout = {
  scope : scope;
  endpoint : string;
  commit : string;
  versioned_dir : string;
  versioned_shim_path : string;
  active_shim_link : string;
  shim_conf_dir : string;
  shim_conf_path : string;
  staging_root : string;
  shim_conf_mode : int;
  requires_root_or_sudo : bool;
}

type microvm_volume_plan = {
  volume_name : string;
  vsock_cid : int;
  socket_path : string;
  workspace_digest_12 : string;
}

type tier =
  | Tier_remote_ssh
  | Tier_microvm_firecracker
  | Tier_docker_legacy

type isolation_floor =
  | Floor_remote_ssh_only
  | Floor_vm_or_remote
  | Floor_allow_legacy_container

type tier_availability = {
  ssh_endpoints_ready : int;
  kvm_or_hvf_available : bool;
  docker_daemon_ready : bool;
  allow_docker_fallback : bool;
}

type tier_selection =
  | Selected_tier of {
      tier : tier;
      degraded_from : tier list;
      isolation_floor : isolation_floor;
      rationale : string;
    }
  | Isolation_floor_unsatisfied of {
      floor : isolation_floor;
      rejected_reasons : string list;
    }
  | No_sandbox_available of {
      rejected_reasons : string list;
    }

val validate_slug : label:string -> string -> (string, string) result

val validate_remote_abs_dir : label:string -> string -> (string, string) result

val plan_ssh_layout :
  scope:scope ->
  endpoint:string ->
  commit:string ->
  (install_layout, string) result

(** Append a previously validated Keeper name to the host-global base,
    rejecting ASCII case variants of the tenant and corporation tree names. *)
val host_global_keeper_root :
  remote_base_root:string -> keeper_id:string -> (string, string) result

val keeper_tenant_root :
  remote_base_root:string ->
  tenant_id:string option ->
  corporation_id:string option ->
  keeper_id:string ->
  (string, string) result

val plan_microvm_volume :
  workspace_path:string ->
  corporation_id:string option ->
  keeper_id:string ->
  socket_dir:string ->
  base_cid_offset:int ->
  (microvm_volume_plan, string) result

val default_priority_order : tier list

val select_sandbox_tier :
  ?preferred_order:tier list ->
  ?isolation_floor:isolation_floor ->
  availability:tier_availability ->
  unit ->
  tier_selection

val tier_to_string : tier -> string
val isolation_floor_to_string : isolation_floor -> string
val scope_to_yojson : scope -> Yojson.Safe.t
val install_layout_to_yojson : install_layout -> Yojson.Safe.t
val microvm_volume_plan_to_yojson : microvm_volume_plan -> Yojson.Safe.t
val tier_availability_to_yojson : tier_availability -> Yojson.Safe.t
val tier_selection_to_yojson : tier_selection -> Yojson.Safe.t
