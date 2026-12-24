(** The life of one worker: its run loop, how it is stopped, and what confirms its release. *)

val check_release :
  instance_id:string -> authority:Lane_addon_lifecycle.authority option ->
  resource:Lane_addon_lifecycle.resource option -> Lane_addon_lifecycle.release ->
  (Lane_addon_lifecycle.release, Lane_addon_lifecycle.failure) result

val log_detached :
  configuration:Lane_addon_retained_binding.configuration_owner option -> package_id:string ->
  run_id:string -> instance_id:string -> unit

val log_cleanup_failure :
  string -> string -> Lane_addon_lifecycle.resource option -> Lane_addon_lifecycle.failure ->
  unit

val stop_entry :
  sw:Eio.Switch.t -> backend:Lane_addon_instance.backend -> Lane_addon_instance.manager ->
  Lane_addon_instance.entry -> unit

val is_live_instance : Lane_addon_instance.manager -> string -> bool

val run :
  sw:Eio.Switch.t ->
  read_browser_document:(access:Lane_addon_sources.access -> visibility:Lane_addon_visibility.visibility -> shared_storage:bool -> installation_id:string -> route:Browser_lane.route -> tab_id:int -> (Browser_lane.answer, string) result) ->
  Lane_addon_instance.backend -> Lane_addon_instance.manager -> Lane_addon_instance.entry ->
  unit
