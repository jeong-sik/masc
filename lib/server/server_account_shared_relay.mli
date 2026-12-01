(** The routes of an account server that show the records of another
    installation (RFC accounts-read-a-running-installation 3.5).

    When [config.json] has a [shared_source], a member who reads the Board,
    the wiki or published artifacts reads the hearths, wiki pages and artifacts
    that the operator of that installation chose, through {!Shared_source}, and
    never those of this server's own base path. The wiki log, lint and writes
    are not shown. A route that would read an attachment of that base path has
    no relay yet. Both answer {!closed}.

    A handler asks nothing of the installation before [with_member] has run
    it, and sends nothing of the request except what {!Shared_source} lists. It
    answers by what {!Shared_source.fetch} returned: the JSON of the
    installation with the security headers of this server; 404 when the record
    is not there; 502 [shared_source_unauthorized] when there is no token to
    send or the installation refused it; 502 [shared_source_unavailable] for
    anything else. The 502 answers do not pass on what the installation said,
    and the reason goes to the log. The status is not 401 or 403, which would
    tell the dashboard that the session of the member ended. *)

(** [with_member request reqd f] runs [f ()] for a member who may read what
    members share, and answers the request itself for anyone else. *)
type with_member = Httpun.Request.t -> Http_reqd.t -> (unit -> unit) -> unit

(** [GET /api/v1/dashboard/board] asks [/api/v1/shared/board/posts]. *)
val board_posts
  :  Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

(** The post whose id follows [prefix] in the path. *)
val board_post
  :  prefix:string
  -> Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

val board_hearths
  :  Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

val board_sub_boards
  :  Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

(** The sub-board whose id follows [prefix] in the path. *)
val board_sub_board
  :  prefix:string
  -> Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

(** [GET /api/v1/wiki] asks [/api/v1/shared/wiki]. *)
val wiki_pages
  :  Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

(** [GET /api/v1/wiki/search] asks [/api/v1/shared/wiki/search]. A search
    with no words answers 400 [invalid_param], as the account server's own
    wiki search does, and the installation is not asked. *)
val wiki_search
  :  Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

(** The wiki page whose name follows [prefix] in the path. *)
val wiki_page
  :  prefix:string
  -> Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

(** [GET /api/v1/published-artifacts] asks [/api/v1/shared/artifacts]. *)
val artifacts
  :  Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

(** The artifact whose id follows [prefix] in the path, with its [revision]
    query. A [revision] that is not a positive integer answers as the account
    server's own artifact read does, and the installation is not asked. *)
val artifact
  :  prefix:string
  -> Shared_source.t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> with_member:with_member
  -> Http_server_eio.request_handler

(** 404 [{"error":"not_shared"}] for a member. The route reads the wiki log or
    lint, writes a wiki page, or would read an attachment of this server's own
    base path, none of which an account server with a [shared_source] shows. *)
val closed : with_member:with_member -> Http_server_eio.request_handler
