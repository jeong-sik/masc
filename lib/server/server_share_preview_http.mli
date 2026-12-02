(** The preview of the [share] table (RFC accounts-read-a-running-installation
    3.7).

    [GET /api/v1/share/preview] tells the operator what the table of
    runtime.toml would show, before the server is restarted to use it. It asks
    for [CanAdmin], so a Reader is refused.

    The table is read from the file as it is now, not from what the shared
    routes hold. The answer is {!Share_preview.t}, which holds names and counts
    and no title, body or author. The Board is counted in this process, on a
    worker. With nothing chosen of a kind, that kind is not read. A table that
    does not read is an answer too, with [table] saying why. When the sub-boards
    of the Board cannot be listed the answer is 503. The answer is
    [private, no-store] and carries no CORS header, as the shared routes' are. *)

type response = Server_shared_http.response

val path : string

val board_hearths : Share_config.t -> (Share_preview.hearth list, response) result
(** One row for each chosen hearth, from the Board read as the route reads it:
    as the operator, so a [Direct] post is counted, and on a worker. [Ok []]
    when no hearth is chosen, without reading the Board. [Error] is the 503
    answer, for a Board whose sub-boards cannot be listed. *)

val preview : base_path:string -> response
(** What the route answers for the workspace at [base_path]. It reads files
    and the Board, and blocks. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
