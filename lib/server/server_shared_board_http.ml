(* The shared Board routes. See server_shared_board_http.mli. *)

open Server_utils
module Http = Http_server_eio

type response = Httpun.Status.t * Yojson.Safe.t

(* The Board is read as an anonymous reader whoever calls, so a Direct post
   stays unread here. [Shared_post.selected] refuses it a second time. *)
let reader = Masc_board_handlers.Board_access.Anonymous

let error_response status code message : response =
  status, Server_refusal.json ~code message
;;

let not_found = error_response `Not_found Server_refusal.Code.Not_found "Not found."

let unavailable =
  error_response
    `Service_unavailable
    Server_refusal.Code.(Shared_board Shared_board_unavailable)
    "The Board cannot be read."
;;

let share_config_invalid =
  error_response
    `Service_unavailable
    Server_refusal.Code.(Artifact Share_config_invalid)
    "The share settings of this installation cannot be read."
;;

let invalid_comment_page message =
  error_response
    `Bad_request
    Server_refusal.Code.(Shared_board Invalid_board_comment_page)
    message
;;

let of_read_error : Board.board_read_error -> response = function
  | Board.Read_invalid_id _ | Board.Read_post_not_found _ | Board.Read_comment_not_found _
    -> not_found
  | Board.Read_source_unavailable _ -> unavailable
;;

let of_board_error : Board.board_error -> response = function
  | Board.Io_error _ -> unavailable
  | Board.Invalid_id _
  | Board.Post_not_found _
  | Board.Comment_not_found _
  | Board.Validation_error _
  | Board.Already_voted _
  | Board.Already_exists _
  | Board.Unauthorized _
  | Board.Recipient_lookup_failed _ -> not_found
;;

(* A step that can end the request with its answer. *)
let ( let* ) result continue =
  match result with
  | Ok value -> continue value
  | Error (answer : response) -> answer
;;

let default_limit = 50
let max_limit = 200

(* A blank value is no value. *)
let trimmed_param request name =
  match query_param request name with
  | None -> None
  | Some raw ->
    (match String.trim raw with
     | "" -> None
     | value -> Some value)
;;

(* How many chosen posts each chosen hearth holds, most posts first and then
   by name. The Board asks {!Shared_post.selected} for every post it counts, so
   lists and counts share one decision and only chosen posts are read out. The
   count runs on a worker, off the domain that serves requests. *)
let hearth_counts config =
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       Board_dispatch.list_hearths ~reader ~choose:(Shared_post.selected config) ()))
;;

(* [offset] has no upper bound, so a sum with it can pass [max_int]. *)
let saturating_add a b = if a > max_int - b then max_int else a + b
;;

(* The emoji and count of each reaction on [posts]. *)
let reactions_of (posts : Board.post list) =
  match posts with
  | [] -> Ok (fun (_ : Board.post) -> [])
  | _ :: _ ->
    let target (post : Board.post) =
      Board.Reaction_post, Board.Post_id.to_string post.id
    in
    (match Board_dispatch.list_reactions_batch ~reader ~targets:(List.map target posts) () with
     | Ok rows ->
       Ok (fun post -> Option.value (List.assoc_opt (target post) rows) ~default:[])
     | Error error ->
       Log.Server.warn "shared board: reactions failed: %s" (Board.show_board_error error);
       Error unavailable)
;;

(* The metadata of the attachments in [ids], read together in one system
   thread. An id that the store does not hold or cannot read has no metadata,
   so it gets no [attachments] entry, and it goes to the log. *)
let read_attachment_meta ~base_path ids =
  let found =
    match List.sort_uniq String.compare ids with
    | [] -> []
    | _ :: _ as ids ->
      let store = Attachment_store.create ~base_path in
      Eio_unix.run_in_systhread (fun () ->
        List.map (fun id -> id, Attachment_store.get_meta store ~id) ids)
      |> List.filter_map (fun (id, read) ->
        match read with
        | Ok (Some meta) -> Some (id, meta)
        | Ok None ->
          Log.Server.warn "shared board: attachment %s is not in the store" id;
          None
        | Error error ->
          Log.Server.warn
            "shared board: attachment %s cannot be read: %s"
            id
            (Attachment_store.get_error_to_string error);
          None)
  in
  fun id -> List.assoc_opt id found
;;

let posts config ~base_path request : response =
  let hearth = trimmed_param request "hearth" in
  let text_query = trimmed_param request "q" in
  let sort_by = board_sort_order_of_request request in
  let limit =
    int_query_param request "limit" ~default:default_limit
    |> clamp ~min_v:1 ~max_v:max_limit
  in
  (* No upper bound: a smaller offset than the one asked would answer an
     earlier page again. *)
  let offset = max 0 (int_query_param request "offset" ~default:0) in
  let exclude_system = bool_query_param request "exclude_system" ~default:false in
  let exclude_automation =
    bool_query_param request "exclude_automation" ~default:false
  in
  let signal_only = bool_query_param request "signal_only" ~default:false in
  (* [signal_only] reports how many chosen posts it hides, so it reads every
     chosen post. Any other read asks the Board for one post past the page,
     which is the post [has_more] asks about. Hot, Recent and Updated stop at
     that post, or at the end of the Board when it is not there; Trending and
     Discussed score every chosen post before they cut. The Board skips a post
     that was not chosen before it matches the text or counts it against the
     limit. *)
  let read_limit =
    if signal_only then max_int else saturating_add (saturating_add offset limit) 1
  in
  let chosen =
    Pool_work.submit
      (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
         Board_dispatch.list_posts
           ~reader
           ?hearth
           ?text_query
           ~choose:(Shared_post.selected config)
           ~sort_by
           ~exclude_system:(exclude_system && not signal_only)
           ~exclude_automation:(exclude_automation && not signal_only)
           ~limit:read_limit
           ()))
  in
  let filtered, filtered_out_count =
    if signal_only
    then (
      let signals = List.filter (Board.is_signal_post ~exclude_automation) chosen in
      signals, List.length chosen - List.length signals)
    else chosen, 0
  in
  let page = filtered |> drop offset |> take limit in
  let* reactions_for = reactions_of page in
  let shown =
    List.filter_map
      (fun (post : Board.post) ->
         Shared_post.of_post config ~reactions:(reactions_for post) post)
      page
  in
  let attachment_meta =
    read_attachment_meta ~base_path (List.concat_map Shared_post.attachment_ids shown)
  in
  ( `OK
  , `Assoc
      [ "posts", `List (List.map (Shared_post.to_yojson ~attachment_meta) shown)
      ; "count", `Int (List.length shown)
      ; "limit", `Int limit
      ; "offset", `Int offset
      ; "sort_by", `String (board_sort_label sort_by)
      (* [offset + limit] can pass [max_int]; the difference cannot. *)
      ; "has_more", `Bool (List.length filtered - offset > limit)
      ; "signal_only", `Bool signal_only
      ; "filtered_out_count", `Int filtered_out_count
      ] )
;;

(* [comment_offset] starts at the oldest comment unless it says otherwise. *)
let comment_page_request request =
  let integer name =
    match query_param request name with
    | None -> Ok None
    | Some raw ->
      (match int_of_string_opt (String.trim raw) with
       | Some value -> Ok (Some value)
       | None -> Error (invalid_comment_page (name ^ " must be an integer")))
  in
  Result.bind (integer "comment_offset") (fun offset ->
    Result.bind (integer "comment_limit") (fun limit ->
      let fields =
        ("comment_offset", `Int (Option.value offset ~default:0))
        :: (match limit with
            | Some value -> [ "comment_limit", `Int value ]
            | None -> [])
      in
      Board.Comment_page.request_of_args (`Assoc fields)
      |> Result.map_error (fun error ->
        invalid_comment_page (Board.Comment_page.request_error_to_string error))))
;;

(* The post and its comments are observed together, so the comments are those
   of the post that was read and not of a later one. A post that was not chosen
   answers 404 whether or not its comments read whole; the observation collects
   them first, and the answer does not depend on them. *)
let chosen_thread config ~post_id =
  match Board_dispatch.observe_post_and_comments ~reader ~post_id with
  | Error error -> Error (of_read_error error)
  | Ok (post, observation) ->
    if Shared_post.selected config post then Ok (post, observation) else Error not_found
;;

(* The comments of an observation whose comments source loaded whole. *)
let whole_comments (observation : Board.comments_observation) =
  match observation.Board.completeness with
  | Board.Source_complete -> Ok observation.Board.comments
  | Board.Source_incomplete _ -> Error unavailable
;;

let comments_answer ~base_path ~shared ~page_request ~focused_comment comments : response =
  match
    Board.Comment_page.select
      ~comment_id_of:(fun (comment : Board.comment) ->
        Some (Board.Comment_id.to_string comment.id))
      page_request
      comments
  with
  | Board.Comment_page.Page page ->
    let shown = List.filter_map (Shared_comment.of_comment ~post:shared) page.items in
    let context =
      Option.bind focused_comment (fun id ->
        let wanted = Board.Comment_id.to_string id in
        let comment =
          List.find_opt
            (fun (comment : Board.comment) ->
               String.equal (Board.Comment_id.to_string comment.id) wanted)
            comments
        in
        Option.bind comment (Shared_comment.of_comment ~post:shared))
      |> Option.to_list
    in
    let attachment_meta =
      read_attachment_meta
        ~base_path
        (Shared_post.attachment_ids shared
         @ List.concat_map Shared_comment.attachment_ids shown
         @ List.concat_map Shared_comment.attachment_ids context)
    in
    let context_fields =
      match focused_comment with
      | None -> []
      | Some _ ->
        [ "comment_context", `List (List.map (Shared_comment.to_yojson ~attachment_meta) context) ]
    in
    ( `OK
    , `Assoc
        ([ "post", Shared_post.to_yojson ~attachment_meta shared
         ; "comments", `List (List.map (Shared_comment.to_yojson ~attachment_meta) shown)
         ; ( "comment_page"
           , Board.Comment_page.Position.to_yojson (Board.Comment_page.Position.of_page page) )
         ]
         @ context_fields) )
  | Board.Comment_page.Offset_out_of_range { requested; total } ->
    invalid_comment_page
      (Printf.sprintf
         "comment_offset %d is past the end of a thread with %d comments"
         requested
         total)
  | Board.Comment_page.Comment_not_found { comment_id = _; total = _ } ->
    invalid_comment_page "The comment is not in this thread."
;;

let post config ~base_path request ~post_id : response =
  let* post, observation = chosen_thread config ~post_id in
  let* page_request = comment_page_request request in
  let focused_comment =
    Option.bind (query_param request "comment_focus") (fun raw ->
      Result.to_option (Board.Comment_id.of_string raw))
  in
  let* reactions_for = reactions_of [ post ] in
  let* shared =
    Option.to_result
      ~none:not_found
      (Shared_post.of_post config ~reactions:(reactions_for post) post)
  in
  let* comments = whole_comments observation in
  comments_answer ~base_path ~shared ~page_request ~focused_comment comments
;;

let hearths config : response =
  let counts = hearth_counts config in
  ( `OK
  , `Assoc
      [ ( "hearths"
        , `List
            (List.map
               (fun (name, count) -> `Assoc [ "name", `String name; "count", `Int count ])
               counts) )
      ] )
;;

let post_count_of counts slug =
  Option.value
    (List.assoc_opt (String.lowercase_ascii (String.trim slug)) counts)
    ~default:0
;;

(* The sub-boards come without a count and are chosen by their slug alone, so
   the posts are counted once and only when a chosen sub-board is there to
   show it. *)
let sub_boards config : response =
  let* boards =
    Result.map_error of_board_error (Board_dispatch.list_sub_boards_uncounted ())
  in
  let shown =
    match List.filter (Shared_sub_board.selected config) boards with
    | [] -> []
    | _ :: _ as chosen_boards ->
      let counts = hearth_counts config in
      List.filter_map
        (fun (board : Board.sub_board) ->
           Shared_sub_board.of_sub_board
             config
             ~post_count:(post_count_of counts board.slug)
             board)
        chosen_boards
  in
  `OK, `Assoc [ "sub_boards", `List (List.map Shared_sub_board.to_yojson shown) ]
;;

(* A sub-board that was not chosen is refused before any post is counted. *)
let sub_board config ~sub_board_id : response =
  let* board =
    Result.map_error of_board_error (Board_dispatch.get_sub_board_uncounted ~sub_board_id)
  in
  let counts = if Shared_sub_board.selected config board then hearth_counts config else [] in
  let* shared =
    Option.to_result
      ~none:not_found
      (Shared_sub_board.of_sub_board
         config
         ~post_count:(post_count_of counts board.slug)
         board)
  in
  `OK, Shared_sub_board.to_yojson shared
;;

(* Routes. *)

let permission = Server_shared_http.permission
let posts_prefix = "/api/v1/shared/board/posts/"
let sub_boards_prefix = "/api/v1/shared/board/sub-boards/"

let answer state request reqd handle =
  Server_shared_http.answer
    state
    request
    reqd
    ~unreadable_settings:share_config_invalid
    handle
;;

let id_after ~prefix request = extract_path_param ~prefix (Http.Request.path request)
let base_path_of state = (Mcp_server.workspace_config state).base_path

let add_routes routes =
  routes
  |> Server_route.get
       permission
       "/api/v1/shared/board/posts"
       (fun state _token_id request reqd ->
          answer state request reqd (fun config ->
            posts config ~base_path:(base_path_of state) request))
  |> Server_route.prefix_get permission posts_prefix (fun state _token_id request reqd ->
    answer state request reqd (fun config ->
      match id_after ~prefix:posts_prefix request with
      | Some post_id -> post config ~base_path:(base_path_of state) request ~post_id
      | None -> not_found))
  |> Server_route.get
       permission
       "/api/v1/shared/board/hearths"
       (fun state _token_id request reqd ->
          answer state request reqd hearths)
  |> Server_route.get
       permission
       "/api/v1/shared/board/sub-boards"
       (fun state _token_id request reqd ->
          answer state request reqd sub_boards)
  |> Server_route.prefix_get
       permission
       sub_boards_prefix
       (fun state _token_id request reqd ->
          answer state request reqd (fun config ->
            match id_after ~prefix:sub_boards_prefix request with
            | Some sub_board_id -> sub_board config ~sub_board_id
            | None -> not_found))
;;
