(** The writes of the model settings and what a person asks the services
    themselves, for an administrator (RFC models-are-accounts-and-orders, D8
    and D10).

    A write takes the [expected_revision] it was made on. The answer holds the
    new [revision] and the [undo] that takes it back, or the refusals with
    nothing written.

    - [POST /api/v1/runtime/models] makes the [changes]. With none it loads
      the file as it is, so an edit made by hand takes effect.
    - [POST /api/v1/runtime/models/accounts] connects an account
      ({!Server_model_connection}) and answers with its name in [account] and
      with the [orders] that call it. With [accounts] and [changes] it connects
      them all and makes the changes in one save, and answers the same of each
      in [accounts].

    [POST /api/v1/runtime/models/logins/remove] takes a [kept_login] of a
    [service] off this computer unless an account uses it
    ({!Server_setup_unused_accounts.remove_login}). The settings stay as they
    are, so it takes no revision and has no [undo]. Success names the
    [service] and [kept_login] whose [account_home] was removed. It makes
    no claim about a keychain or sessions on the service.

    The others write nothing.

    - [POST /api/v1/runtime/models/check] asks each of the [steps] one
      question and answers as server-sent events, one [step] for each as its
      answer comes ({!Server_model_check}). When given [check_id] (canonical
      UUIDv7) and [expected_revision] together, a changed file yields HTTP 409
      before asking. Each step carries [check_id] and [source_revision].
      Sending only one of these request fields yields HTTP 400.
    - [POST /api/v1/runtime/models/listed] asks the server of an [account]
      which [models] it has. The server says the [window] of each and whether it
      takes tools and images. The [efforts] and the [thinking_switch] are what a
      save takes in a step that names the account ({!Runtime_model_thinking}).
      [null] is what nobody says. *)

val models_path : string
val accounts_path : string
val listed_path : string
val check_path : string

val add_routes :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
