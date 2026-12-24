(** The claim a host-process instance holds on its files and processes: preparing, settling, recovering and retaining it. *)

val native_claims_directory : string
(** The directory below the Lane Add-on store root that holds the native claim
    slots. *)

val is_installation_slot : string -> bool
(** Whether a directory name below {!native_claims_directory} is an
    installation's claim slot as this module creates it. The host recovering
    an installation reads its cleanup descriptor through
    {!Browser_addon_socket}. *)

val kept_files_dirname : string
(** The directory native kept files sit in below the Lane add-on store. *)

val native_result :
  ('a, Native_addon_lease.error) result -> ('a, Lane_addon_lifecycle.failure) result

type browser_cleanup = admission:Native_addon_lease.t -> directory:string -> kept_root:string ->
  (Browser_addon_socket.cleanup_result, string) result

val browser_cleanup_key : browser_cleanup Eio.Fiber.key

val native_settlement :
  store:Lane_addon_store.t -> Native_addon_lease.t ->
  (Browser_addon_socket.settlement, Lane_addon_lifecycle.failure) result

val native_release :
  installation_id:string -> instance_id:string -> Browser_addon_socket.settlement ->
  Lane_addon_lifecycle.release

val native_recover :
  store:Lane_addon_store.t -> installation_id:string -> instance_id:string ->
  (Lane_addon_lifecycle.release, Lane_addon_lifecycle.failure) result

val native_retain :
  store:Lane_addon_store.t -> installation_id:string -> instance_id:string ->
  (Lane_addon_lifecycle.release, Browser_addon_socket.retain_error) result

val prepare_native :
  store:Lane_addon_store.t -> installation_id:string -> instance_id:string ->
  cleanup_context:Yojson.Safe.t option -> is_live_instance:(string -> bool) ->
  (Native_addon_lease.t, Lane_addon_lifecycle.failure) result

val native_package_ready :
  command_lookup:Lane_addon_types.command_lookup -> Lane_addon_types.package ->
  (string, string) result
