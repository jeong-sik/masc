(* See the interface. *)

let ( let* ) = Result.bind

(* [origin] holds the scheme, host and port of the installation and nothing
   else: every path of it is made from a [request]. *)
type t =
  { origin : Uri.t
  ; token_file : string
  }

type refusal =
  | Url_not_readable
  | Url_not_http
  | Url_names_more_than_an_origin
  | Url_not_loopback of { host : string }
  | Url_without_a_port_in_range
  | Token_file_not_absolute of { token_file : string }

let refusal_to_string = function
  | Url_not_readable -> "shared_source.url names no host"
  | Url_not_http ->
    "shared_source.url must be an http URL, for example http://127.0.0.1:8935"
  | Url_names_more_than_an_origin ->
    "shared_source.url must name an origin only: a host and a port, with no user, path, \
     query or fragment"
  | Url_not_loopback { host } ->
    Printf.sprintf
      "shared_source.url host %S is not loopback: the account server reads an installation \
       on its own machine"
      host
  | Url_without_a_port_in_range ->
    "shared_source.url must name its port, from 1 to 65535, for example \
     http://127.0.0.1:8935"
  | Token_file_not_absolute { token_file } ->
    Printf.sprintf "shared_source.token_file %S is not an absolute path" token_file
;;

let max_tcp_port = 65535

(* [Uri.port] is [None] for an empty port or one too large for an int, so a URL
   without a readable port is refused instead of being dialled on port 80. A
   number past the last TCP port is refused too: glibc's getaddrinfo keeps its
   low 16 bits, so 74471 would reach port 8935. *)
let named_port uri =
  match Uri.port uri with
  | Some port when port >= 1 && port <= max_tcp_port -> Ok port
  | Some (_ : int) | None -> Error Url_without_a_port_in_range
;;

let names_only_an_origin uri =
  Option.is_none (Uri.userinfo uri)
  && Option.is_none (Uri.fragment uri)
  && (match Uri.path uri with
      | "" | "/" -> true
      | (_ : string) -> false)
  &&
  match Uri.query uri with
  | [] -> true
  | (_ : (string * string list)) :: (_ : (string * string list) list) -> false
;;

let of_config ({ url; token_file } : Masc_domain.shared_source) =
  let uri = Uri.of_string url in
  let* () =
    match Option.map String.lowercase_ascii (Uri.scheme uri) with
    | Some "http" -> Ok ()
    | Some (_ : string) | None -> Error Url_not_http
  in
  let* host =
    match Uri.host uri with
    | Some host when not (String.equal host "") -> Ok host
    | Some (_ : string) | None -> Error Url_not_readable
  in
  let* () = if names_only_an_origin uri then Ok () else Error Url_names_more_than_an_origin in
  let* () =
    if Masc_network_defaults.is_loopback_host host
    then Ok ()
    else Error (Url_not_loopback { host })
  in
  let* port = named_port uri in
  let* () =
    if Filename.is_relative token_file
    then Error (Token_file_not_absolute { token_file })
    else Ok ()
  in
  Ok { origin = Uri.make ~scheme:"http" ~host ~port (); token_file }
;;

let origin_to_string t = Uri.to_string t.origin

(* ---- the questions ---- *)

(* What an answer of 404 means: a record that is not there, or, for a list the
   installation always answers, a route that is not there. A [Document] is a
   record whose answer holds the whole body of an artifact, so its answer may
   be longer than the others. *)
type shape =
  | Listing
  | Record
  | Document

type request =
  { shape : shape
  ; path : string
  ; query : (string * string list) list
  }

let board_path = "/api/v1/shared/board"

(* The query names that the routes of the installation read
   ([Server_shared_board_http]). A name that is not listed is not asked. The
   value of one that is goes out as the member wrote it: the installation
   decides what it means, and the encoding of the URL keeps it one value. *)
let posts_query_names =
  [ "hearth"; "sort_by"; "limit"; "offset"; "q"; "exclude_system"; "exclude_automation"; "signal_only" ]
let post_query_names = [ "comment_offset"; "comment_limit" ]

let asked ~query names =
  List.filter_map
    (fun name -> Option.map (fun value -> name, [ value ]) (query name))
    names
;;

let board_posts ~query =
  { shape = Listing; path = board_path ^ "/posts"; query = asked ~query posts_query_names }
;;

let board_post ~query ~post_id =
  match Board.Post_id.of_string post_id with
  | Error (_ : Board.board_error) -> None
  | Ok id ->
    let focus =
      Option.bind (query "comment_focus") (fun raw ->
        Result.to_option (Board.Comment_id.of_string raw))
    in
    let query = asked ~query post_query_names in
    let query =
      match focus with
      | None -> query
      | Some id -> ("comment_focus", [ Board.Comment_id.to_string id ]) :: query
    in
    Some
      { shape = Record
      ; path = Printf.sprintf "%s/posts/%s" board_path (Board.Post_id.to_string id)
      ; query
      }
;;

let board_hearths = { shape = Listing; path = board_path ^ "/hearths"; query = [] }
let board_sub_boards = { shape = Listing; path = board_path ^ "/sub-boards"; query = [] }

let board_sub_board ~sub_board_id =
  match Board.Sub_board_id.of_string sub_board_id with
  | Error (_ : Board.board_error) -> None
  | Ok id ->
    Some
      { shape = Record
      ; path = Printf.sprintf "%s/sub-boards/%s" board_path (Board.Sub_board_id.to_string id)
      ; query = []
      }
;;

let wiki_path = "/api/v1/shared/wiki"

(* The names that the wiki routes of the installation read
   ([Server_shared_wiki_http]). The search words are asked as [q] and are
   not in this list: they are chosen by [wiki_search]. *)
let wiki_list_query_names = [ "tag" ]
let wiki_search_query_names = [ "limit" ]

let wiki_pages ~query =
  { shape = Listing; path = wiki_path; query = asked ~query wiki_list_query_names }
;;

let wiki_search ~query =
  let words =
    match query "q" with
    | Some (_ : string) as words -> words
    | None -> query "query"
  in
  match words with
  | Some words when not (String.equal (String.trim words) "") ->
    Some
      { shape = Listing
      ; path = Printf.sprintf "%s/%s" wiki_path Share_config.reserved_wiki_page
      ; query = ("q", [ words ]) :: asked ~query wiki_search_query_names
      }
  | Some (_ : string) | None -> None
;;

(* [search] is a page name of the wiki, and the path of the shared search. *)
let wiki_page ~slug =
  match Wiki_page_name.validate_page_name slug with
  | Ok name when not (String.equal name Share_config.reserved_wiki_page) ->
    Some { shape = Record; path = Printf.sprintf "%s/%s" wiki_path name; query = [] }
  | Ok (_ : string) | Error (_ : Wiki_page_name.page_name_error) -> None
;;

let artifacts_path = "/api/v1/shared/artifacts"

let artifacts = { shape = Listing; path = artifacts_path; query = [] }

let artifact ~revision ~id =
  if Published_artifact.valid_id id
  then (
    let query =
      Option.fold
        ~none:[]
        ~some:(fun number -> [ "revision", [ string_of_int number ] ])
        revision
    in
    Some { shape = Document; path = Printf.sprintf "%s/%s" artifacts_path id; query })
  else None
;;

let uri_of_request t request =
  Uri.with_query (Uri.with_path t.origin request.path) request.query
;;

let target_of_request request =
  Uri.to_string
    (Uri.with_query (Uri.with_path (Uri.make ()) request.path) request.query)
;;

(* ---- the answers ---- *)

type failure =
  | No_such_record
  | Unauthorized of string
  | Unavailable of string

(* A page of 200 posts is the most a list or a record answers. This is 160 KiB
   a post, far above a post of a Keeper, and an answer over it is a server that
   is not the installation. *)
let max_answer_bytes = 32 * 1024 * 1024

(* A document carries the whole body of a revision as one JSON string. The
   installation publishes a body of at most [Tool_blob_store.max_served_bytes],
   and the JSON writer makes at most six bytes of one byte, as it writes a
   control character as [\u001f]. The other columns fit in
   [max_answer_bytes]. *)
let max_json_bytes_per_byte = 6

let max_document_answer_bytes =
  (max_json_bytes_per_byte * Tool_blob_store.max_served_bytes) + max_answer_bytes
;;

let answer_limit = function
  | Listing | Record -> max_answer_bytes
  | Document -> max_document_answer_bytes
;;

(* The token is read for each request: a credential issued after the boot is
   the one the next request sends. Surrounding whitespace is not part of a
   token: [echo] ends a file with a newline. *)
let read_token token_file =
  match Auth.read_regular_auth_file token_file with
  | Error error ->
    Error
      (Printf.sprintf
         "the token file %s cannot be read: %s"
         token_file
         (Masc_domain.masc_error_to_string error))
  | Ok content ->
    (match String.trim content with
     | "" -> Error (Printf.sprintf "the token file %s is blank" token_file)
     | token -> Ok token)
;;

let is_success status = status >= 200 && status < 300

let failure_of_status shape ~status =
  match status, shape with
  | 404, (Record | Document) -> No_such_record
  | 404, Listing -> Unavailable "the installation has no such route (404)"
  | (401 | 403), (Listing | Record | Document) ->
    Unauthorized (Printf.sprintf "the installation refused the token (%d)" status)
  | _, (Listing | Record | Document) ->
    Unavailable (Printf.sprintf "the installation answered %d" status)
;;

(* One GET of the installation, with the token of the source read for it. *)
let get t ~clock ~max_body_bytes ~headers uri =
  let* token = Result.map_error (fun detail -> Unauthorized detail) (read_token t.token_file) in
  Masc_http_client.request
    ~clock
    ~timeout_sec:Masc_http_client.default_request_timeout_sec
    ~max_body_bytes
    ~method_:`GET
    ~url:(Uri.to_string uri)
    ~headers:(("authorization", "Bearer " ^ token) :: headers)
    ()
  |> Result.map_error (fun failure ->
    Unavailable (Masc_http_client.failure_to_string failure))
;;

let fetch t ~clock request =
  let* { Masc_http_client.status; body; headers = _ } =
    get
      t
      ~clock
      ~max_body_bytes:(answer_limit request.shape)
      ~headers:[ "accept", "application/json" ]
      (uri_of_request t request)
  in
  if is_success status
  then (
    match Yojson.Safe.from_string body with
    | json -> Ok json
    (* The parser's message quotes the body, so it is not kept. *)
    | exception Yojson.Json_error (_ : string) ->
      Error (Unavailable "the installation answered what is not JSON"))
  else Error (failure_of_status request.shape ~status)
;;

(* ---- attachment bytes ---- *)

let attachments_path = "/api/v1/shared/attachments/"

type attachment_request =
  { sha256 : string
  ; range : Attachment_range.t option
  }

let attachment ~sha256 ~range =
  match Attachment_store.id_of_sha256 sha256 with
  | Ok (_ : string) -> Some { sha256; range }
  | Error (_ : string) -> None
;;

let attachment_sha256 { sha256; _ } = sha256

type attachment_part =
  | Whole
  | Part of { content_range : string }
  | Range_not_satisfiable of { content_range : string }

type attachment_answer =
  { part : attachment_part
  ; content_type : string
  ; content_disposition : string
  ; bytes : string
  }

(* An attachment is at most the larger of the two upload limits of the store.
   The account server reads its own settings of them, so an installation with a
   larger limit needs the same settings here. *)
let max_attachment_bytes () =
  Int.max (Attachment_store.max_bytes ()) (Attachment_store.max_video_bytes ())
;;

(* The client keeps a header name as the installation wrote it. *)
let response_header name headers =
  List.find_map
    (fun (key, value) ->
       if String.equal (String.lowercase_ascii key) name then Some value else None)
    headers
;;

(* The attachment route of the installation sends the content type and
   disposition with a whole answer, a part and a 416, and the content range
   with the last two. *)
let attachment_answer ~status ~headers bytes =
  let required name =
    Option.to_result
      ~none:
        (Unavailable (Printf.sprintf "the installation answered bytes without %s" name))
      (response_header name headers)
  in
  let described part =
    let* content_type = required "content-type" in
    let* content_disposition = required "content-disposition" in
    Ok { part; content_type; content_disposition; bytes }
  in
  let ranged part =
    let* content_range = required "content-range" in
    described (part content_range)
  in
  match status with
  | 200 -> described Whole
  | 206 -> ranged (fun content_range -> Part { content_range })
  | 416 -> ranged (fun content_range -> Range_not_satisfiable { content_range })
  | status -> Error (failure_of_status Record ~status)
;;

let fetch_attachment t ~clock { sha256; range } =
  let range_header =
    match range with
    | None -> []
    | Some range -> [ "range", Attachment_range.to_header range ]
  in
  let path = attachments_path ^ Attachment_store.id_prefix ^ sha256 in
  let* { Masc_http_client.status; body; headers } =
    get
      t
      ~clock
      ~max_body_bytes:(max_attachment_bytes ())
      ~headers:range_header
      (Uri.with_path t.origin path)
  in
  attachment_answer ~status ~headers body
;;
