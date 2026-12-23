(* The page [GET /api/v1/board] answers, one projection for both transports:
   the HTTP/1 route and the HTTP/2 gateway both read it from here. *)

open Server_utils

let signal_scan_cap = 2000

let key_part = function
  | Some value -> Printf.sprintf "%d:%s" (String.length value) value
  | None -> "-"
;;

(* A blank filter is no filter. [?hearth=] used to filter to posts whose
   hearth is the empty string, an empty page, and cached it under the same key
   as the unfiltered page. *)
let filter_param request name =
  query_param request name
  |> Option.map String.trim
  |> Fun.flip Option.bind (fun s -> if s = "" then None else Some s)
;;

type signal_page =
  { paged : Board.post list
  ; filtered_out_count : int
  ; has_more : bool
  ; signal_scan_truncated : bool
  }

let scan_signal_page
      ?(scan_cap = signal_scan_cap)
      ~exclude_automation
      ~offset
      ~limit
      fetch
  : signal_page
  =
  let offset = max 0 offset in
  let limit = max 1 limit in
  let needed = offset + limit + 1 in
  let effective_cap = max (max 1 scan_cap) needed in
  let rec loop scan_limit =
    let raw = fetch scan_limit in
    let raw_len = List.length raw in
    let kept = List.filter (Board.is_signal_post ~exclude_automation) raw in
    let kept_len = List.length kept in
    let exhausted = raw_len < scan_limit in
    if kept_len >= needed || exhausted || scan_limit >= effective_cap
    then (
      let signal_scan_truncated =
        (not exhausted) && kept_len < needed && scan_limit >= effective_cap
      in
      { paged = kept |> List.drop offset |> List.take limit
      ; filtered_out_count = max 0 (raw_len - kept_len)
      ; has_more = kept_len > offset + limit
      ; signal_scan_truncated
      })
    else (
      let next_limit =
        if scan_limit > effective_cap / 2 then effective_cap else scan_limit * 2
      in
      loop next_limit)
  in
  (* Jump straight to [effective_cap] when [needed > effective_cap / 2] to skip
     a redundant half-cap doubling pass on deep offsets. *)
  let initial_limit =
    let doubled = if needed > effective_cap / 2 then effective_cap else needed * 2 in
    min effective_cap (max 1 doubled)
  in
  loop initial_limit
;;

(* It is kept in the dashboard cache together with its serialized body and
   entity tag, so a read of an unchanged page sends the kept bytes rather than
   serializing and hashing every post again. The key holds the query and the
   reaction actor, each value prefixed with its length, so two different pages
   never share a key. Every board write raises a board event, and the SSE hook
   drops every [board:list:] entry
   ([Server_dashboard_http_core_cache.invalidate_board_projections]) before it
   broadcasts that event. *)
let payload ?config ~reader ~reaction_actor request
  : Dashboard_cache.cached_payload
  =
  let hearth = filter_param request "hearth" in
  let sort_by = board_sort_order_of_request request in
  let exclude_system = bool_query_param request "exclude_system" ~default:false in
  let exclude_automation =
    bool_query_param request "exclude_automation" ~default:false
  in
  let signal_only = bool_query_param request "signal_only" ~default:false in
  let author_filter = filter_param request "author" in
  let limit = int_query_param request "limit" ~default:50 |> clamp ~min_v:1 ~max_v:200 in
  let offset = int_query_param request "offset" ~default:0 |> clamp ~min_v:0 ~max_v:5000 in
  let base_fetch =
    board_fetch_limit ~exclude_system ~exclude_automation ~limit ~offset
  in
  let voter = match reaction_actor with
    | Some _ -> reaction_actor
    | None -> board_voter_query request
  in
  let base_path =
    match config with
    | Some config -> Some config.Workspace.base_path
    | None -> None
  in
  let signal_suffix = if signal_only then ":signal" else "" in
  let cache_key =
    Printf.sprintf "board:list:%s:%s:%s:%s:%b:%b:%s:%d:%d:%s:%s%s"
      (Masc_board_handlers.Board_access.cache_key reader)
      (key_part base_path)
      (key_part hearth)
      (board_sort_label sort_by)
      exclude_system exclude_automation
      (key_part author_filter)
      limit offset (key_part voter) (key_part reaction_actor)
      signal_suffix
  in
  Dashboard_cache.get_or_compute_payload
    ~preparation:Dashboard_cache.Http_encodings
    cache_key
    ~ttl:Server_dashboard_http_core_cache.realtime_cache_ttl_s
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       let page =
         if signal_only
         then
           (* Fetch with exclude_system=false & exclude_automation=false so
              [Board_dispatch.list_posts] never truncates a [Hot] slice before
              post-kind filtering; [scan_signal_page] applies both filters and
              tracks exact [filtered_out_count] and store exhaustion. *)
           scan_signal_page
             ~scan_cap:(max signal_scan_cap (offset + limit + 1))
             ~exclude_automation
             ~offset
             ~limit
             (fun scan_limit ->
               Board_dispatch.list_posts ~reader ?hearth ~sort_by
                 ~exclude_system:false ~exclude_automation:false
                 ?author_filter ~limit:scan_limit ())
         else (
           let probe_fetch = base_fetch + 1 in
           let raw =
             Board_dispatch.list_posts ~reader ?hearth ~sort_by
               ~exclude_system ~exclude_automation
               ?author_filter ~limit:probe_fetch ()
           in
           { paged = raw |> List.drop offset |> List.take limit
           ; filtered_out_count = 0
           ; has_more = List.length raw > offset + limit
           ; signal_scan_truncated = false
           })
       in
       let karma_map = Board_dispatch.get_all_karma ~reader () in
       let get_karma author =
         match List.assoc_opt author karma_map with
         | Some karma -> karma
         | None -> 0
       in
       let paged = page.paged in
       let targets =
         List.map
           (fun (p : Board.post) ->
              (Board.Reaction_post, Board.Post_id.to_string p.id))
           paged
       in
       let reaction_rows =
         board_reactions_batch ~reader ~targets ~voter:reaction_actor
       in
       let current_vote_for = board_current_vote_lookup ~reader ~voter ~targets in
       let reactions_for = board_reactions_lookup reaction_rows in
       let posts_json =
         List.map
           (fun (p : Board.post) ->
              let author = Board.Agent_id.to_string p.author in
              let post_id = Board.Post_id.to_string p.id in
              let current_vote = current_vote_for (Board.Reaction_post, post_id) in
              let reactions = reactions_for (Board.Reaction_post, post_id) in
              board_post_dashboard_json
                ?base_path
                ?reactions
                ?current_vote
                ~author_karma:(get_karma author) p)
           paged
       in
       `Assoc
         [ ("posts", `List posts_json)
         ; ("count", `Int (List.length posts_json))
         ; ("limit", `Int limit)
         ; ("offset", `Int offset)
         ; ("sort_by", `String (board_sort_label sort_by))
         ; ("signal_only", `Bool signal_only)
         ; ("filtered_out_count", `Int page.filtered_out_count)
         ; ("has_more", `Bool page.has_more)
         ; ("signal_scan_truncated", `Bool page.signal_scan_truncated)
         ]))
;;
