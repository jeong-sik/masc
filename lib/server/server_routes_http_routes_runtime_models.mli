(** The one write of the model settings (RFC models-are-accounts-and-orders,
    D8): [POST /api/v1/runtime/models], for an administrator.

    The body holds [expected_revision] and [changes]. The answer holds the new
    [revision] and the [undo] that takes the changes back, or the refusals with
    nothing written. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
