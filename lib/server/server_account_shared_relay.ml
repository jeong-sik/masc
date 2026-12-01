(* See the interface. *)

module Http = Http_server_eio
module Published = Server_routes_http_routes_published_artifacts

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

let answer ~request reqd = function
  | Ok json ->
    Http.Response.json_value ~compress:true ~request ~extra_headers:no_store json reqd
  | Error Shared_source.No_such_record ->
    respond_error ~status:`Not_found ~request reqd not_found_code
  | Error (Shared_source.Unauthorized detail) ->
    Log.Server.warn "shared source: %s" detail;
    respond_error ~status:`Bad_gateway ~request reqd unauthorized_code
  | Error (Shared_source.Unavailable detail) ->
    Log.Server.warn "shared source: %s" detail;
    respond_error ~status:`Bad_gateway ~request reqd unavailable_code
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
      let body, status = Published.error_response error in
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

let closed ~with_member request reqd =
  with_member request reqd (fun () ->
    respond_error ~status:`Not_found ~request reqd not_shared_code)
;;
