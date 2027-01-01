(** Reads and receipts shared by workflow settings in several stores. *)

type purpose = Listing | Editing | Rechecking

val shared_addon : purpose:purpose -> config:Workspace.config -> installation_id:string -> (bool, string) result
(** A listing takes the current reading without waiting for an Add-on restart.
    An edit waits for a configuration pass to finish before taking the
    patch lock. Rechecking under that lock reads the current owner again
    without waiting for a container. All three reject unreadable owners. *)

val active_patches : config:Workspace.config -> (Patchbay_toml.patch_doc list, string) result

val projected
  :  config:Workspace.config
  -> Settings_bundle.t
  -> (Patchbay_toml.patch_doc list, string) result
(** Replace named patches in the current rack, only for the comparison. *)

val recorded
  :  config:Workspace.config
  -> agent:string
  -> Server_settings_apply.chosen
  -> (unit -> (Server_settings_apply.outcome, string) result)
  -> Server_settings_apply.applied
(** The write and its audit record share a cancellation boundary. *)
