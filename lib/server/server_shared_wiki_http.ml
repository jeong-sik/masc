(* The shared wiki routes. See server_shared_wiki_http.mli. *)

open Server_utils
module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope
module Wiki = Server_dashboard_http_wiki

type response = Server_shared_http.response

let failure code message : response =
  Env.error_status code, Env.error_json ~code message
;;

let not_found = failure Env.Not_found "Not found."
let unavailable = failure Env.Store_unavailable "The wiki cannot be read."

let share_config_invalid =
  failure Env.Store_unavailable "The share settings of this installation cannot be read."
;;

(* A step that can end the request with its answer. *)
let ( let* ) result continue =
  match result with
  | Ok value -> continue value
  | Error (answer : response) -> answer
;;

(* The files of the chosen pages, by name. A chosen name is only matched
   against what {!Tool_wiki.list_pages} lists, which leaves symbolic links
   and oversized files out; it is never joined into a path. With no page
   chosen the wiki is not read. *)
let chosen_files config ~base_path =
  match Share_config.wiki_pages config with
  | [] -> Ok []
  | _ :: _ ->
    (match Tool_wiki.list_pages ~base_path with
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception Sys_error message ->
       Log.Server.warn "shared wiki: the pages cannot be listed: %s" message;
       Error unavailable
     | paths ->
       Ok
         (List.filter_map
            (fun path ->
               let slug = Filename.chop_suffix (Filename.basename path) ".md" in
               if Shared_page.selected config ~slug then Some (slug, path) else None)
            paths))
;;

type read =
  | Page of Shared_page.t
  | Gone
  | Broken

(* A file that turned into a symbolic link after it was listed is not
   followed. *)
let read_chosen config (slug, path) =
  match Tool_wiki.load_regular_page path with
  | Error message ->
    if Sys.file_exists path
    then (
      Log.Server.warn "shared wiki: page %s cannot be opened: %s" slug message;
      Broken)
    else Gone
  | Ok raw ->
    (match Shared_page.of_file config ~slug ~raw with
     | Ok page -> Page page
     | Error Shared_page.Not_chosen -> Gone
     | Error (Shared_page.Unreadable error) ->
       Log.Server.warn
         "shared wiki: page %s does not read: %s"
         slug
         (Wiki_page.frontmatter_error_to_string error);
       Broken)
;;

type chosen_pages =
  { readable : Shared_page.t list
  ; unread : bool
  }

let chosen_pages config ~base_path =
  Result.map
    (fun files ->
       let reads = List.map (read_chosen config) files in
       { readable =
           List.filter_map
             (function
               | Page page -> Some page
               | Gone | Broken -> None)
             reads
       ; unread =
           List.exists
             (function
               | Broken -> true
               | Page _ | Gone -> false)
             reads
       })
    (chosen_files config ~base_path)
;;

(* What the routes above find behind each chosen name, for the preview of the
   [share] table. A name the wiki does not list has no page; a page that is
   there and does not read, or a wiki that cannot be listed, is unreadable. *)
let chosen_states config ~base_path =
  let names = Share_config.wiki_pages config in
  match chosen_files config ~base_path with
  | Error _ -> List.map (fun slug -> slug, Share_preview.Unreadable) names
  | Ok files ->
    List.map
      (fun slug ->
         let state =
           match List.assoc_opt slug files with
           | None -> Share_preview.Missing
           | Some path ->
             (match read_chosen config (slug, path) with
              | Page _ -> Share_preview.Found
              | Gone -> Share_preview.Missing
              | Broken -> Share_preview.Unreadable)
         in
         slug, state)
      names
;;

let by_title left right =
  let title page = String.lowercase_ascii (Shared_page.title page) in
  match String.compare (title left) (title right) with
  | 0 -> String.compare (Shared_page.slug left) (Shared_page.slug right)
  | order -> order
;;

let carries wanted page =
  let wanted = String.lowercase_ascii wanted in
  List.exists
    (fun tag -> String.equal (String.lowercase_ascii tag) wanted)
    (Shared_page.tags page)
;;

let pages ?now config ~base_path ~tag : response =
  let* { readable; unread = _ } = chosen_pages config ~base_path in
  let shown =
    (match tag with
     | None -> readable
     | Some wanted -> List.filter (carries wanted) readable)
    |> List.sort by_title
  in
  let row page : Yojson.Safe.t = `Assoc (Shared_page.row_fields page) in
  let tag_row (tag, count) : Yojson.Safe.t =
    `Assoc [ "tag", `String tag; "count", `Int count ]
  in
  ( `OK
  , Env.ok
      ?now
      (`Assoc
        [ "pages", `List (List.map row shown)
        ; "tags", `List (List.map tag_row (Shared_page.tag_counts readable))
        ]) )
;;

let search ?now config ~base_path ~query ~limit : response =
  let query = String.trim query in
  if String.equal query ""
  then Wiki.search_without_words
  else (
    let limit = clamp ~min_v:1 ~max_v:Wiki.max_search_limit limit in
    let* { readable; unread = _ } = chosen_pages config ~base_path in
    let searchable =
      List.map
        (fun page ->
           ( page
           , Wiki.search_text
               ~title:(Shared_page.title page)
               ~summary:(Shared_page.summary page)
               ~tags:(Shared_page.tags page)
               ~body:(Shared_page.body page) ))
        readable
    in
    let result (page, tier, score) : Yojson.Safe.t =
      `Assoc
        (Shared_page.row_fields page
         @ [ "score", `Float score
           ; "match_tier", `String (Wiki.match_tier_label tier)
           ; ( "snippets"
             , `List (Wiki.extract_snippets ~query (Shared_page.body page)) )
           ])
    in
    let results = Wiki.rank_matches ~query searchable |> take limit |> List.map result in
    ( `OK
    , Env.ok
        ?now
        (`Assoc
          [ "query", `String query
          ; "count", `Int (List.length results)
          ; "limit", `Int limit
          ; "results", `List results
          ]) ))
;;

let page ?now config ~base_path ~slug : response =
  if not (Shared_page.selected config ~slug)
  then not_found
  else (
    let* files = chosen_files config ~base_path in
    match List.assoc_opt slug files with
    | None ->
      Log.Server.warn "shared wiki: chosen page %s is not a page the wiki lists" slug;
      not_found
    | Some path ->
      (match read_chosen config (slug, path) with
       | Page page -> `OK, Env.ok ?now (Shared_page.to_yojson page)
       | Gone -> not_found
       | Broken -> unavailable))
;;

(* Routes. *)

let list_path = "/api/v1/shared/wiki"
let page_prefix = "/api/v1/shared/wiki/"
let search_path = page_prefix ^ Share_config.reserved_wiki_page

(* A blank value is no value. *)
let trimmed_param request name =
  match query_param request name with
  | None -> None
  | Some raw ->
    (match String.trim raw with
     | "" -> None
     | value -> Some value)
;;

(* Reading the files happens off the connection's fiber, as [/api/v1/wiki]
   does it. *)
let answer state request reqd handle =
  let base_path = (Mcp_server.workspace_config state).base_path in
  Server_shared_http.answer
    state
    request
    reqd
    ~unreadable_settings:share_config_invalid
    (fun config ->
       Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
         handle config ~base_path))
;;

let add_routes routes =
  routes
  |> Server_route.get
       Server_shared_http.permission
       list_path
       (fun state _token_id request reqd ->
          answer state request reqd (fun config ~base_path ->
            pages config ~base_path ~tag:(trimmed_param request "tag")))
  |> Server_route.get
       Server_shared_http.permission
       search_path
       (fun state _token_id request reqd ->
          answer state request reqd (fun config ~base_path ->
            search
              config
              ~base_path
              ~query:(Option.value (query_param request "q") ~default:"")
              ~limit:
                (int_query_param request "limit" ~default:Wiki.default_search_limit)))
  |> Server_route.prefix_get
       Server_shared_http.permission
       page_prefix
       (fun state _token_id request reqd ->
          answer state request reqd (fun config ~base_path ->
            match extract_path_param ~prefix:page_prefix (Http.Request.path request) with
            | Some slug -> page config ~base_path ~slug
            | None -> not_found))
;;
