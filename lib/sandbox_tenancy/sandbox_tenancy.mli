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

val tenants_dirname : string
(** The tree of tenants under an endpoint's remote root. Value is
    ["tenants"]. *)

val corporations_dirname : string
(** The tree of corporations, under the remote root or under one tenant. Value
    is ["corps"]. *)

val host_global_dirnames : string list
(** What a remote root holds beside the folder of each Keeper that belongs to
    no tenant and no corporation. No Keeper can have one of these names
    ([Keeper_id.Keeper_name] of [masc.keeper_registry]). *)

(** The folder of a Keeper inside a tenant. A corporation is a folder of its
    tenant: the server looks for no Keeper in one that has none. *)
val keeper_tenant_root :
  remote_base_root:string ->
  tenant_id:string ->
  corporation_id:string option ->
  keeper_id:string ->
  (string, string) result
