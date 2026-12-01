(** The routes of an account server that show the records of another
    installation (RFC accounts-read-a-running-installation 3.5).

    When [config.json] has a [shared_source], a member who reads the Board
    reads the hearths that the operator of that installation chose, through
    {!Shared_source}, and never the Board of this server's own base path. A
    route that would read a wiki page, a published artifact or an attachment of
    that base path has no relay yet and answers {!closed}.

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

(** 404 [{"error":"not_shared"}] for a member. The route would read or write a
    wiki page, a published artifact or an attachment of this server's own base
    path, which an account server with a [shared_source] does not show. *)
val closed : with_member:with_member -> Http_server_eio.request_handler
