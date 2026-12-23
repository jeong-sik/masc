(** Where a remote SSH host keeps the shim and the Keeper folders of each
    tenant and corporation. Pure: no network, filesystem or clock. *)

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
