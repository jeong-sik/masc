(** The shared wiki routes (RFC accounts-read-a-running-installation 3.2).

    Read-only GETs at [/api/v1/shared/wiki], [/api/v1/shared/wiki/search] and
    [/api/v1/shared/wiki/<slug>], registered with
    {!Server_shared_http.permission}. They show the pages the operator chose in
    the [share] table of runtime.toml, with only the columns {!Shared_page}
    holds. Only the files of chosen names are read, and the list, the search
    ranking and the tag counts are computed from those pages alone, so no
    answer measures a page that was not chosen. Answers use the envelope of
    [/api/v1/wiki] ({!Server_dashboard_http_v2_envelope}).

    A chosen page that cannot be read is left out of the list and the search,
    and asked by name it answers 503. A chosen name that is not a page the wiki
    lists (no file, a symbolic link, a file over {!Tool_wiki.max_page_bytes})
    answers 404, and the log names it. A name that was not chosen answers 404,
    the same as a page that does not exist. When no page is chosen the wiki is
    not read and every list is empty. *)

type response = Server_shared_http.response

val pages :
  ?now:float -> Share_config.t -> base_path:string -> tag:string option -> response
(** [GET /api/v1/shared/wiki]: [pages] in title order, only those carrying
    [tag] (ignoring ASCII case) when one is asked, and [tags], which counts the
    tags of every chosen page. *)

val search :
  ?now:float ->
  Share_config.t ->
  base_path:string ->
  query:string ->
  limit:int ->
  response
(** [GET /api/v1/shared/wiki/search]. Query: [q] (required) and [limit] (1 to
    100, default 30), as [/api/v1/wiki/search] ranks them. *)

val page : ?now:float -> Share_config.t -> base_path:string -> slug:string -> response
(** [GET /api/v1/shared/wiki/<slug>]. *)

val readable_chosen :
  Share_config.t -> base_path:string -> (Shared_page.t list, response) result
(** The chosen pages that read. A chosen page that does not read is left out
    and the log names it. [Error] when the wiki cannot be listed. With no page
    chosen the wiki is not read. It reads files and blocks. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
