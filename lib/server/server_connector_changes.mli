(** Explicit operator-only observation of a connected MCP account.
    Nothing is subscribed at startup or on a catalog read. *)
val add_routes :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t
