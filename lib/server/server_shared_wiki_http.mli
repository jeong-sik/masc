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

type chosen_pages =
  { readable : Shared_page.t list  (** The chosen pages that read. *)
  ; unread : bool
    (** A chosen page that is there did not read, so it is not in [readable];
        the log names it. *)
  }

val chosen_pages :
  Share_config.t -> base_path:string -> (chosen_pages, response) result
(** The chosen pages. [Error] when the wiki cannot be listed. With no page
    chosen the wiki is not read. It reads files and blocks. *)

val chosen_states :
  Share_config.t -> base_path:string -> (string * Share_preview.state) list
(** What the routes above find behind each chosen name, in the order of the
    table: [Found] when the page reads, [Missing] when the wiki lists no such
    page or the file is gone, and [Unreadable] when it is there and does not
    read or when the wiki cannot be listed. It reads the chosen files and
    blocks. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
