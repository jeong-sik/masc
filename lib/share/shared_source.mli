(** The installation whose shared records an account server shows its members
    (RFC accounts-read-a-running-installation 3.5).

    The [shared_source] member of [config.json] names the installation by its
    [url] and by the file that holds the bearer of its [shared-reader]
    credential. {!of_config} judges the member once, when the account server
    boots. {!fetch} asks the installation for one JSON answer and
    {!fetch_attachment} for the bytes of one attachment.

    The account server sends the installation four things and no more: a path
    that this module builds from a parsed id or page name, the query names this
    module lists with their parsed or copied values, the parsed byte range of
    an attachment request, and the bearer. A cookie, a token or a path of the
    member never goes with it. The token file is read for each request, so a
    token issued after the boot is used by the next request and the server is
    not restarted. *)

type t

(** Why a [shared_source] member is not served. *)
type refusal =
  | Url_not_readable  (** The [url] names no host. *)
  | Url_not_http  (** The scheme of the [url] is not [http]. *)
  | Url_names_more_than_an_origin
      (** The [url] has a user, a path, a query or a fragment. The paths of the
          installation are built here. *)
  | Url_not_loopback of { host : string }
      (** The account server reads an installation on its own machine. *)
  | Url_without_a_port_in_range
      (** The [url] does not name a port from 1 to 65535. *)
  | Token_file_not_absolute of { token_file : string }
      (** A relative path would name another file for each working directory. *)

(** One line for the boot log, which names the member to correct. *)
val refusal_to_string : refusal -> string

(** The installation that [config] names, or why the account server must not
    serve it. Nothing is read or connected: the token file is read by
    {!fetch}. *)
val of_config : Masc_domain.shared_source -> (t, refusal) result

(** The origin of the installation, for the boot log. *)
val origin_to_string : t -> string

(** One question for the installation. It is made only by the functions below,
    from parsed ids and the query names of its route, so a request of a member
    reaches the installation as nothing else. *)
type request

(** [GET /api/v1/shared/board/posts]. [query name] is the value of a query
    parameter of the member's request. The names [hearth], [sort_by], [limit],
    [offset], [q], [exclude_system] and [exclude_automation] are asked and the
    others are dropped. *)
val board_posts : query:(string -> string option) -> request

(** [GET /api/v1/shared/board/posts/<id>], with [comment_offset],
    [comment_limit], and a valid [comment_focus] id from [query]. [None]
    when [post_id] is not a post id: no such post exists. *)
val board_post : query:(string -> string option) -> post_id:string -> request option

(** [GET /api/v1/shared/board/hearths]. *)
val board_hearths : request

(** [GET /api/v1/shared/board/sub-boards]. *)
val board_sub_boards : request

(** [GET /api/v1/shared/board/sub-boards/<id>]. [None] when [sub_board_id] is
    not a sub-board id. *)
val board_sub_board : sub_board_id:string -> request option

(** [GET /api/v1/shared/wiki], with the name [tag] of [query]. *)
val wiki_pages : query:(string -> string option) -> request

(** [GET /api/v1/shared/wiki/search]. The words are [q] of [query], or
    [query] when there is no [q], as the account server's own wiki search
    reads them. They are asked as [q], with [limit]. [None] when there are no
    words: the installation answers such a search with an error. *)
val wiki_search : query:(string -> string option) -> request option

(** [GET /api/v1/shared/wiki/<slug>]. [None] when [slug] is not a page name
    that can be shared: lowercase letters, digits and inner dashes, not one of
    the wiki's own names, and not [search]. *)
val wiki_page : slug:string -> request option

(** [GET /api/v1/shared/artifacts]. *)
val artifacts : request

(** [GET /api/v1/shared/artifacts/<id>], with [revision] when one is asked
    for. [None] when [id] is not an artifact id: no such artifact exists. *)
val artifact : revision:int option -> id:string -> request option

(** The path and query that {!fetch} sends for [request], percent-encoded. *)
val target_of_request : request -> string

(** Why no answer came. The text is for the log of the account server and holds
    no token. The member sees only the case. *)
type failure =
  | No_such_record
      (** The installation has no such record, or did not choose it. *)
  | Unauthorized of string
      (** There is no token to send, or the installation refused it (401 or
          403). The operator issues the credential again. *)
  | Unavailable of string
      (** Anything else: the installation does not answer, answers with a
          status that is not a success, answers what is not JSON, or has no
          such route. The body of an error is never kept. *)

(** The answer of the installation as JSON, which is parsed and not passed
    through as written. A 404 for a list is {!Unavailable}: the installation
    always answers its lists, so a 404 there means it has no such route, as an
    installation that was not upgraded. An answer longer than 32 MiB is
    {!Unavailable} too, except that of an artifact document, which may hold a
    body of {!Tool_blob_store.max_served_bytes} written as a JSON string. *)
val fetch
  :  t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> request
  -> (Yojson.Safe.t, failure) result

(** One request for the bytes of an attachment. It is not a {!request}: its
    answer is not JSON. *)
type attachment_request

(** [GET /api/v1/shared/attachments/att_<sha256>], with [range] as the [Range]
    header when one is asked for. [None] when [sha256] is not 64 lowercase hex
    digits: no such attachment exists. *)
val attachment :
  sha256:string -> range:Attachment_range.t option -> attachment_request option

(** The digest of the attachment that is asked for. *)
val attachment_sha256 : attachment_request -> string

(** Which part of the attachment the bytes are. *)
type attachment_part =
  | Whole
  | Part of { content_range : string }  (** A 206. *)
  | Range_not_satisfiable of { content_range : string }  (** A 416. *)

(** The bytes of an answer, with the headers of the installation that describe
    them. Its other headers, the security headers among them, are not kept. *)
type attachment_answer =
  { part : attachment_part
  ; content_type : string
  ; content_disposition : string
  ; bytes : string  (** Empty with {!Range_not_satisfiable}. *)
  }

(** The bytes the installation answers with 200, 206 or 416. An answer of one
    of these without the headers that describe it is {!Unavailable}. Every
    other status is judged as for a record: 404 is {!No_such_record} and 401
    or 403 {!Unauthorized}. An answer longer than the larger of the two upload
    limits of {!Attachment_store} is {!Unavailable}. *)
val fetch_attachment
  :  t
  -> clock:float Eio.Time.clock_ty Eio.Resource.t
  -> attachment_request
  -> (attachment_answer, failure) result
