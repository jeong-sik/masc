(** The writes of the model settings, for an administrator (RFC
    models-are-accounts-and-orders, D8 and D10). Each takes the
    [expected_revision] it was made on. The answer holds the new [revision]
    and the [undo] that takes it back, or the refusals with nothing written.

    - [POST /api/v1/runtime/models] makes the [changes].
    - [POST /api/v1/runtime/models/accounts] connects an account
      ({!Server_model_connection}) and answers with its name in [account] and
      with the [orders] that call it. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
