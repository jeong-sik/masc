(** What Keepers wrote in a registered repository.

    Routes:
    - GET  /api/v1/status
    - GET  /api/v1/ide/repository-activity
    - GET  /api/v1/ide/file-activity

    [file-activity] resolves a supplied registered repository id, or an exact
    project-base checkout match, then filters the durable Keeper tool-call log
    by that repository address. *)

module Http = Http_server_eio

val add_routes : Http.Router.t -> Http.Router.t
