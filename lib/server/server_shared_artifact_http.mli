(** The shared published-artifact routes (RFC
    accounts-read-a-running-installation 3.2).

    Read-only GETs at [/api/v1/shared/artifacts] and
    [/api/v1/shared/artifacts/<id>], registered with
    {!Server_shared_http.permission}. They show the artifacts the operator chose
    in the [share] table of runtime.toml, with only the columns
    {!Shared_artifact} holds. Only the metadata of chosen ids is read. The
    answers have the shape of [/api/v1/published-artifacts], with the lists
    that route fills from the whole store left empty. The external share setting
    of an artifact does not matter here.

    A chosen artifact whose metadata cannot be read is left out of the list,
    and asked by id it answers 503. The list reads no body, so one whose latest
    body cannot be read stays in it, and asked by id it answers 503. A chosen
    id that no artifact has is left out of the list and answers 404, and the
    log names it. An id that was not chosen answers 404, the same as an
    artifact that does not exist. When no artifact is chosen the store is not
    read and the list is empty. *)

type response = Server_shared_http.response

val artifacts : Share_config.t -> base_path:string -> response
(** [GET /api/v1/shared/artifacts]: [artifacts], newest first as
    [/api/v1/published-artifacts] orders them, and [diagnostics], always empty.
    503 when the artifact directory cannot be read. *)

val artifact :
  Share_config.t -> base_path:string -> id:string -> revision:string option -> response
(** [GET /api/v1/shared/artifacts/<id>]: [artifact], [content] of its latest
    revision and [revisions], always empty. Query: [revision], which may name
    the latest revision only; an earlier one answers 404 and a value that is not
    a positive integer 400. *)

val chosen_states :
  Share_config.t -> base_path:string -> (string * Share_preview.state) list
(** What {!artifacts} does with each chosen id, in the order of the table:
    [Found] when the metadata of its latest revision reads, [Missing] when no
    artifact has the id, and [Unreadable] when the metadata does not read or
    the artifact directory cannot be read. No body is read, so [Found] does
    not say that {!artifact} can answer for the id. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
