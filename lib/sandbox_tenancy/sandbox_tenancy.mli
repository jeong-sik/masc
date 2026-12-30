(** Where a remote SSH host keeps the shim and the Keeper folders of each
    tenant. Pure: no network, filesystem or clock. *)

type install_layout = {
  tenant_id : string;
  remote_home : string;
  versioned_dir : string;
  versioned_shim_path : string;
  active_shim_link : string;
  shim_conf_dir : string;
  shim_conf_path : string;
  staging_root : string;
}

val validate_slug : label:string -> string -> (string, string) result

val validate_remote_abs_dir : label:string -> string -> (string, string) result

val plan_ssh_layout :
  tenant_id:string ->
  remote_home:string ->
  endpoint:string ->
  (install_layout, string) result
(** The files of one tenant, all under its own home. *)

val tenants_dirname : string
(** The tree of tenants under an endpoint's remote root. Value is
    ["tenants"]. A remote root holds it beside the folder of each Keeper that
    belongs to no tenant, so no Keeper can have this name
    ([Keeper_id.Keeper_name] of [masc.keeper_registry]). *)

val keeper_tenant_root :
  remote_base_root:string ->
  tenant_id:string ->
  keeper_id:string ->
  (string, string) result
(** The folder of a Keeper inside a tenant. *)
