(* See the interface. *)

module Http = Http_server_eio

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

(* [question] makes the request for the installation, or [None] when the path
   names no record that can exist. *)
let relay source ~clock ~with_member question request reqd =
  with_member request reqd (fun () ->
    match question request with
    | None -> respond_error ~status:`Not_found ~request reqd not_found_code
    | Some asked -> answer ~request reqd (Shared_source.fetch source ~clock asked))
;;

let id_after ~prefix request =
  Server_utils.extract_path_param ~prefix (Http.Request.path request)
;;

let board_posts source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    Some (Shared_source.board_posts ~query:(Server_utils.query_param request)))
;;

let board_post ~prefix source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    Option.bind (id_after ~prefix request) (fun post_id ->
      Shared_source.board_post ~query:(Server_utils.query_param request) ~post_id))
;;

let wiki_pages source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    Some (Shared_source.wiki_pages ~query:(Server_utils.query_param request)))
;;

(* A search with no words answers as the account server's own wiki search
   does, and the installation is not asked. *)
let wiki_search source ~clock ~with_member request reqd =
  with_member request reqd (fun () ->
    match Shared_source.wiki_search ~query:(Server_utils.query_param request) with
    | Some asked -> answer ~request reqd (Shared_source.fetch source ~clock asked)
    | None ->
      let status, body = Server_dashboard_http_wiki.search_without_words in
      Http.Response.json_value ~status ~request ~extra_headers:no_store body reqd)
;;

let wiki_page ~prefix source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    Option.bind (id_after ~prefix request) (fun slug -> Shared_source.wiki_page ~slug))
;;

let board_hearths source ~clock ~with_member =
  relay source ~clock ~with_member (fun (_ : Httpun.Request.t) ->
    Some Shared_source.board_hearths)
;;

let board_sub_boards source ~clock ~with_member =
  relay source ~clock ~with_member (fun (_ : Httpun.Request.t) ->
    Some Shared_source.board_sub_boards)
;;

let board_sub_board ~prefix source ~clock ~with_member =
  relay source ~clock ~with_member (fun request ->
    Option.bind (id_after ~prefix request) (fun sub_board_id ->
      Shared_source.board_sub_board ~sub_board_id))
;;

let closed ~with_member request reqd =
  with_member request reqd (fun () ->
    respond_error ~status:`Not_found ~request reqd not_shared_code)
;;
