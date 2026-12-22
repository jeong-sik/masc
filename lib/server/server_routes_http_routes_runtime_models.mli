(** The writes of the model settings and what a person asks the services
    themselves, for an administrator (RFC models-are-accounts-and-orders, D8
    and D10).

    A write takes the [expected_revision] it was made on. The answer holds the
    new [revision] and the [undo] that takes it back, or the refusals with
    nothing written.

    - [POST /api/v1/runtime/models] makes the [changes].
    - [POST /api/v1/runtime/models/accounts] connects an account
      ({!Server_model_connection}) and answers with its name in [account] and
      with the [orders] that call it.

    The others write nothing.

    - [POST /api/v1/runtime/models/check] asks each of the [steps] one
      question and answers as server-sent events, one [step] for each as its
      answer comes ({!Server_model_check}).
    - [POST /api/v1/runtime/models/listed] asks the server of an [account]
      which [models] it has. *)

val add_routes :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
