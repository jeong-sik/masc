(* See the interface. *)

module Http = Http_server_eio
module Attachments = Server_routes_http_routes_attachments
module Published = Server_routes_http_routes_published_artifacts

let ( let* ) = Result.bind

type with_member = Httpun.Request.t -> Http_reqd.t -> (unit -> unit) -> unit

let not_found_code = "not_found"
let not_shared_code = "not_shared"
let unauthorized_code = "shared_source_unauthorized"
let unavailable_code = "shared_source_unavailable"

(* What a member reads depends on who asks and on the installation, so no cache
   keeps it for another reader. *)
let no_store = [ "cache-control", "private, no-store" ]

let respond_error ~status ~request reqd code =
  Http.Response.json_value
    ~status
    ~request
    ~extra_headers:no_store
    (`Assoc [ "error", `String code ])
    reqd
;;

let respond_failure ~request reqd = function
  | Shared_source.No_such_record ->
    respond_error ~status:`Not_found ~request reqd not_found_code
  | Shared_source.Unauthorized detail ->
    Log.Server.warn "shared source: %s" detail;
    respond_error ~status:`Bad_gateway ~request reqd unauthorized_code
  | Shared_source.Unavailable detail ->
    Log.Server.warn "shared source: %s" detail;
    respond_error ~status:`Bad_gateway ~request reqd unavailable_code
;;

let answer ~request reqd = function
  | Ok json ->
    Http.Response.json_value ~compress:true ~request ~extra_headers:no_store json reqd
  | Error failure -> respond_failure ~request reqd failure
;;

(* What a member's request asks of the installation. *)
type question =
  | Ask of Shared_source.request
  | No_record  (** The path names no record that can exist. *)
  | Refused of Httpun.Status.t * Yojson.Safe.t
      (** The account server's own route refuses the request; the member is
          answered as it answers, and the installation is not asked. *)

(* A path that names no record yields no request. *)
let record = function
  | Some request -> Ask request
  | None -> No_record
;;

let relay source ~clock ~with_member question request reqd =
  with_member request reqd (fun () ->
    match question request with
    | Ask asked -> answer ~request reqd (Shared_source.fetch source ~clock asked)
    | No_record -> respond_error ~status:`Not_found ~request reqd not_found_code
    | Refused (status, body) ->
      Http.Response.json_value ~status ~request ~extra_headers:no_store body reqd)
;;

let id_after ~prefix request =
  Server_utils.extract_path_param ~prefix (Http.Request.path request)
;;

let board_posts source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    Ask (Shared_source.board_posts ~query:(Server_utils.query_param request)))
;;

let board_post ~prefix source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    record
      (Option.bind (id_after ~prefix request) (fun post_id ->
         Shared_source.board_post ~query:(Server_utils.query_param request) ~post_id)))
;;

let wiki_pages source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    Ask (Shared_source.wiki_pages ~query:(Server_utils.query_param request)))
;;

let wiki_search source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    match Shared_source.wiki_search ~query:(Server_utils.query_param request) with
    | Some asked -> Ask asked
    | None ->
      let status, body = Server_dashboard_http_wiki.search_without_words in
      Refused (status, body))
;;

let wiki_page ~prefix source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    record
      (Option.bind (id_after ~prefix request) (fun slug -> Shared_source.wiki_page ~slug)))
;;

let artifacts source ~clock ~with_member =
  relay source ~clock ~with_member (fun (_ : Httpun.Request.t) ->
    Ask Shared_source.artifacts)
;;

let artifact ~prefix source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    match Published.parse_revision (Server_utils.query_param request "revision") with
    | Error error ->
      let body, status = Published.public_error_response error in
      Refused (status, body)
    | Ok revision ->
      record
        (Option.bind (id_after ~prefix request) (fun id ->
           Shared_source.artifact ~revision ~id)))
;;

let board_hearths source ~clock ~with_member =
  relay source ~clock ~with_member (fun (_ : Httpun.Request.t) ->
    Ask Shared_source.board_hearths)
;;

let board_sub_boards source ~clock ~with_member =
  relay source ~clock ~with_member (fun (_ : Httpun.Request.t) ->
    Ask Shared_source.board_sub_boards)
;;

let board_sub_board ~prefix source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    record
      (Option.bind (id_after ~prefix request) (fun sub_board_id ->
         Shared_source.board_sub_board ~sub_board_id)))
;;

(* ---- attachment bytes ---- *)

(* Why a member's request for bytes is not asked of the installation. *)
type unasked =
  | No_attachment  (** The path names no attachment that can exist. *)
  | Not_shown
      (** The metadata of an attachment, or an image made from it. The
          installation sends only the stored bytes. *)
  | Invalid_query of string
  | Unreadable_range  (** A [Range] that names no single byte range. *)

(* The path after [Attachment_store.url_prefix], as the attachment route of
   this server reads it. *)
let attachment_in_attachments_path suffix =
  match String.split_on_char '/' suffix with
  | [ id ] ->
    (match Attachment_store.parse_id id with
     | Ok sha256 -> Ok sha256
     | Error (_ : string) -> Error No_attachment)
  | [ (_ : string); "meta" ] -> Error Not_shown
  | [] | _ :: _ :: _ -> Error No_attachment
;;

(* The path after the media prefix: an attachment id or a bare digest. A token
   of the older media store names no attachment. *)
let attachment_in_media_path token =
  match Attachment_store.parse_id_or_sha256 token with
  | Ok sha256 -> Ok sha256
  | Error (_ : string) -> Error No_attachment
;;

(* [max_px] and [download] do not change what is sent: the installation sends
   the stored bytes, and the dashboard saves what it fetched under a name of
   its own. *)
let attachment_asked ~in_path ~prefix request =
  let* sha256 =
    match id_after ~prefix request with
    | Some suffix -> in_path suffix
    | None -> Error No_attachment
  in
  let* query =
    Result.map_error
      (fun reason -> Invalid_query reason)
      (Attachments.parse_fetch_query request)
  in
  let* () =
    match query with
    | { Attachments.poster = false
      ; target_format = Attachment_store.Native_format
      ; download = _
      ; max_px = _
      } -> Ok ()
    | { Attachments.poster = true; _ }
    | { Attachments.target_format = Attachment_store.Force_png; _ } -> Error Not_shown
  in
  let* range =
    match Http.Request.header request "range" with
    | None -> Ok None
    | Some value ->
      (match Attachment_range.of_header value with
       | Some range -> Ok (Some range)
       | None -> Error Unreadable_range)
  in
  Option.to_result ~none:No_attachment (Shared_source.attachment ~sha256 ~range)
;;

let respond_unasked ~request reqd = function
  | No_attachment -> respond_error ~status:`Not_found ~request reqd not_found_code
  | Not_shown -> respond_error ~status:`Not_found ~request reqd not_shared_code
  | Invalid_query reason ->
    let status, body = Attachments.invalid_query reason in
    Http.Response.json_value ~status ~request ~extra_headers:no_store body reqd
  | Unreadable_range ->
    Http.Response.bytes
      ~status:(`Code 416)
      ~content_type:"text/plain; charset=utf-8"
      ~headers:(("accept-ranges", "bytes") :: no_store)
      ""
      reqd
;;

(* The bytes of the installation, with the security headers of this server:
   [private, no-store] and no CORS header, as the shared route answers them. *)
let respond_bytes ~sha256 ~request reqd (found : Shared_source.attachment_answer) =
  let headers =
    ("accept-ranges", "bytes")
    :: Attachments.attachment_security_headers
         Attachments.Shared_read
         ~etag:sha256
         ~disposition:found.content_disposition
         request
  in
  let send ?status headers =
    Http.Response.bytes
      ?status
      ~content_type:found.content_type
      ~headers
      found.bytes
      reqd
  in
  match found.part with
  | Shared_source.Whole -> send headers
  | Shared_source.Part { content_range } ->
    send ~status:`Partial_content (("content-range", content_range) :: headers)
  | Shared_source.Range_not_satisfiable { content_range } ->
    send ~status:(`Code 416) (("content-range", content_range) :: headers)
;;

let relay_bytes ~in_path ~prefix source ~clock ~with_member request reqd =
  with_member request reqd (fun () ->
    match attachment_asked ~in_path ~prefix request with
    | Error unasked -> respond_unasked ~request reqd unasked
    | Ok asked ->
      (match Shared_source.fetch_attachment source ~clock asked with
       | Ok found ->
         respond_bytes
           ~sha256:(Shared_source.attachment_sha256 asked)
           ~request
           reqd
           found
       | Error failure -> respond_failure ~request reqd failure))
;;

let attachment ~prefix source ~clock ~with_member request reqd =
  relay_bytes
    ~in_path:attachment_in_attachments_path
    ~prefix
    source
    ~clock
    ~with_member
    request
    reqd
;;

let media ~prefix source ~clock ~with_member request reqd =
  relay_bytes
    ~in_path:attachment_in_media_path
    ~prefix
    source
    ~clock
    ~with_member
    request
    reqd
;;

let closed ~with_member request reqd =
  with_member request reqd (fun () ->
    respond_error ~status:`Not_found ~request reqd not_shared_code)
;;
