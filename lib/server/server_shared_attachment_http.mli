(** The shared attachment route (RFC accounts-read-a-running-installation 3.2
    and 3.3).

    [GET /api/v1/shared/attachments/<id>], registered with
    {!Server_shared_http.permission}, serves the stored bytes of a [Durable]
    attachment that a chosen post, a comment on a chosen post or a chosen wiki
    page points at ({!Shared_attachment}). Anything else answers 404: an id no
    attachment has, an [Ephemeral] attachment, one nothing chosen points at,
    and the [/meta] path. The answer is [private, no-store] without a CORS
    header, takes byte [Range] requests, and no query parameter changes the
    bytes.

    The attachment's metadata is read first, so an id that names no [Durable]
    attachment answers without the Board or the wiki being searched. The Board
    is searched next and the chosen wiki pages last. *)

type response = Server_shared_http.response

val find :
  Share_config.t -> base_path:string -> id:string -> (Shared_attachment.t, response) result
(** The decision for [id] ([att_<sha256>]), without writing a response. [Error]
    is the answer: 404, or 503 when the attachment's metadata or, for an
    attachment the Board does not point at, the wiki cannot be read. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
