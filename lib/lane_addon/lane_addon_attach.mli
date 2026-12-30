(** Attaches a package as a new instance, checks its connections first, and detaches it. *)

val validate_connection :
  Lane_addon_instance.manager -> run_id:string -> configuration_id:string ->
  binding:Yojson.Safe.t -> (string list, string) result

type restart_step = Restart_requested | Restart_stopping

val log_restart : Lane_addon_instance.entry -> restart_step -> unit

val package_ready :
  Lane_addon_instance.manager -> package:Lane_addon_types.package -> (unit, string) result

val attach_live_entry :
  sw:Eio.Switch.t -> Lane_addon_instance.manager -> run_id:string ->
  package:Lane_addon_types.package -> binding:Yojson.Safe.t ->
  configuration:Lane_addon_retained_binding.configuration_owner option ->
  webhook_actions:string list -> webhook_outputs:string list ->
  source_access:Lane_addon_sources.access -> visibility:Lane_addon_visibility.visibility ->
  max_exact_in_flight:Lane_addon_config.exact_in_flight -> caller_opened:bool ->
  (Lane_addon_instance.entry, string) result

val attach_entry :
  sw:Eio.Switch.t -> Lane_addon_instance.manager -> run_id:string ->
  package:Lane_addon_types.package -> binding:Yojson.Safe.t ->
  configuration:Lane_addon_retained_binding.configuration_owner option ->
  webhook_actions:string list -> webhook_outputs:string list ->
  source_access:Lane_addon_sources.access -> visibility:Lane_addon_visibility.visibility ->
  max_exact_in_flight:Lane_addon_config.exact_in_flight -> (Yojson.Safe.t, string) result

val detach_entry :
  ?mode:Lane_addon_instance.retirement -> sw:Eio.Switch.t -> Lane_addon_instance.manager -> Lane_addon_instance.entry ->
  (Yojson.Safe.t, string) result
