(** The one write of the model settings (RFC models-are-accounts-and-orders,
    D8): [POST /api/v1/runtime/models]. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

module For_testing : sig
  val handle_post :
    Mcp_server.server_state ->
    string ->
    Httpun.Request.t ->
    Http_reqd.t ->
    string ->
    unit
  (** The POST after authentication. The body holds [expected_revision] and
      [changes]. The answer holds the new [revision] and the [undo] that takes
      the changes back, or the refusals with nothing written. *)
end
