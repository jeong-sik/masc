(** A mounted series query receives its full snapshot on initial read,
    committed metric invalidation, and the exact next row/bucket deadline
    ({!Server_change_stream}). *)

val stream_path : string

val topics : Sse_event.Types.dashboard_observation_topic list
(** The changes an open stream reads its answer again after. *)

val add_routes :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t
