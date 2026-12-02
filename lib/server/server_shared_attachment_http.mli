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

    With no hearth and no wiki page chosen nothing is read. Otherwise the
    chosen records are searched for the id first, the Board and then the chosen
    wiki pages, and the attachment's metadata is read only for a record that
    points at it. So an id that nothing chosen points at answers the same and
    costs the same whether or not the store holds it: the store cannot be used
    to learn which files exist. Any id starts a Board search that looks at every
    post and at the comments of the chosen ones, so it runs on a worker, off
    the domain that serves requests. When nothing that read points at the
    attachment but something
    that did not read could (a Board source that is not complete, a chosen page
    or the wiki's page list), the answer is 503 and not 404. *)

type response = Server_shared_http.response

val find :
  Share_config.t -> base_path:string -> id:string -> (Shared_attachment.t, response) result
(** The decision for [id] ([att_<sha256>]), without writing a response. [Error]
    is the answer: 404, or 503 when no record that reads points at the
    attachment and something that did not read could, or when a record points
    at it and the attachment's metadata cannot be read. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
