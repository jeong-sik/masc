(** Sends one instance's evidence to every Keeper: the saved intention, its commit as a workspace message, and the jobs that finish what a restart cut off. *)

type fleet_backend = {
  snapshot : config:Workspace.config -> caller:string -> access:Lane_addon_sources.access ->
    (Lane_addon_broadcast_delivery.sender_authority * string list,string) result;
  project : config:Workspace.config ->
    sender_authority:Lane_addon_broadcast_delivery.sender_authority ->
    delivery:Workspace_broadcast.broadcast_delivery -> recipient:string -> (unit,string) result;
}

val register_fleet_backend : fleet_backend -> unit

val recover_fleet : config:Workspace.config -> sw:Eio.Switch.t -> (unit,string) result

val start_fleet_service :
  config:Workspace.config -> sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit

val fleet_backend : fleet_backend option ref

val admit_fleet :
  Lane_addon_instance.manager -> config:Workspace.config -> caller:string ->
  access:Lane_addon_sources.access ->
  operation_id:Lane_addon_broadcast_delivery.Request_id.t -> Yojson.Safe.t ->
  (Lane_addon_broadcast_delivery.record, string) result

type fleet_commit_error = Fleet_pending_commit of string | Fleet_uncertain_commit of string

val commit_fleet :
  Lane_addon_instance.manager -> config:Workspace_utils_backend_setup.config ->
  Lane_addon_broadcast_delivery.record ->
  (Workspace_broadcast.broadcast_delivery, fleet_commit_error) result

val prepare_broadcast :
  Lane_addon_instance.manager -> base_path:string -> caller:string ->
  access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller ->
  instance_id:string -> operation_id:Lane_addon_broadcast_delivery.Request_id.t ->
  row_ids:string list ->
  freeze:(unit -> (Yojson.Safe.t * Lane_addon_visibility.visibility, string) result) ->
  (Yojson.Safe.t, string) result

val fleet_services : (string, unit -> unit) Hashtbl.t
