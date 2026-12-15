(** Lifetime of a viewer's explicit subscription. A silent peer cannot
    evade the opening deadline or keep the stream alive after access ends. *)
type ending =
  | Opening_timeout
  | Access_changed
  | Viewer_closed
  | Setup_failed of Keeper_identity_tools.catalog_watch_error
  | Remote of Mcp_client_listen.ending

val run :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  heartbeat_s:float -> opening_timeout_s:float ->
  authorized:(unit -> bool) ->
  heartbeat:(unit -> bool) ->
  prepare:(unit -> (Keeper_identity_tools.catalog_watch, Keeper_identity_tools.catalog_watch_error) result) ->
  transport:Mcp_client_listen.transport -> max_frame_bytes:int -> resources:string list ->
  on_event:(Mcp_client_listen.event -> bool) -> ending
(** Send only the acknowledged notifications. A false [heartbeat] or
    [on_event] stops the transport. Ending the caller's Eio scope cancels
    the whole operation. This module never resubscribes on its own. *)
