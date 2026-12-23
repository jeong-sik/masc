
(** Parse query param from request target *)

let plus_to_space s =
  if String.contains s '+' then
    String.map (function '+' -> ' ' | c -> c) s
  else s

let decode_query_component s =
  Uri.pct_decode (plus_to_space s)

let query_param_from_target target key =
  match String.index_opt target '?' with
  | None -> None
  | Some qpos ->
    let tlen = String.length target in
    let end_pos =
      match String.index_from_opt target (qpos + 1) '#' with
      | Some hpos -> hpos
      | None -> tlen
    in
    let klen = String.length key in
    let rec scan pos =
      if pos >= end_pos then None
      else
        let next_delim =
          let rec find_delim i =
            if i >= end_pos then end_pos
            else match String.unsafe_get target i with
            | '&' -> i
            | _ -> find_delim (i + 1)
          in
          find_delim pos
        in
        let eq_idx =
          let rec find_eq i =
            if i >= next_delim then None
            else if String.unsafe_get target i = '=' then Some i
            else find_eq (i + 1)
          in
          find_eq pos
        in
        let raw_klen = match eq_idx with Some i -> i - pos | None -> next_delim - pos in
        let key_match =
          if raw_klen = klen && String.sub target pos klen = key then true
          else
            let raw_key = String.sub target pos raw_klen in
            String.equal (decode_query_component raw_key) key
        in
        if key_match then
          match eq_idx with
          | None -> Some ""
          | Some eq ->
            let v_start = eq + 1 in
            let v_len = next_delim - v_start in
            let raw_val = String.sub target v_start v_len in
            Some (decode_query_component raw_val)
        else
          scan (next_delim + 1)
    in
    scan (qpos + 1)
;;

let query_param request key =
  query_param_from_target request.Httpun.Request.target key
;;

let int_query_param request key ~default =
  match query_param request key with
  | None -> default
  | Some s -> (Option.value ~default:default (int_of_string_opt s))

let unix_window request =
  let bound key =
    match query_param request key with
    | None -> Error (key ^ " is missing")
    | Some raw ->
      (match float_of_string_opt (String.trim raw) with
       | Some value when Float.is_finite value && value >= 0.0 -> Ok value
       | Some _ | None -> Error (key ^ " must be Unix seconds"))
  in
  match bound "from" with
  | Error _ as error -> error
  | Ok from_ ->
    (match bound "until" with
     | Error _ as error -> error
     | Ok until -> if until < from_ then Error "until is before from" else Ok (from_, until))

let bool_query_param request key ~default =
  match query_param request key with
  | None -> default
  | Some s ->
      let v = String.lowercase_ascii (String.trim s) in
      if v = "1" || v = "true" || v = "yes" || v = "y" then true
      else if v = "0" || v = "false" || v = "no" || v = "n" then false
      else default

let clamp ~min_v ~max_v v = max min_v (min max_v v)

(** Bound an in-memory cache keyed partly by client-supplied input. When
    [cache] holds at least [max_entries] entries, evict the single entry with
    the smallest [age_of] (the least-recently-refreshed), so a caller that
    inserts on every miss keeps the table bounded over process lifetime. Call
    immediately before adding a new key. No-op below the cap. *)
let evict_oldest_if_full ~max_entries ~age_of cache =
  if Hashtbl.length cache >= max_entries then
    match
      Hashtbl.fold
        (fun k v acc ->
          let age = age_of v in
          match acc with
          | Some (_, oldest) when oldest <= age -> acc
          | Some _ | None -> Some (k, age))
        cache None
    with
    | Some (k, _) -> Hashtbl.remove cache k
    | None -> ()

let take = List.take
let drop = List.drop

(** Issue #8449 PR C: HTTP query-param sort_by parser. Delegates to
    [Board_dispatch.sort_order_of_string_opt] instead of duplicating
    the inline match. HTTP semantics keep the "default to Hot" fallback
    for missing or invalid query params — graceful UI degradation, not
    silent data corruption. *)
let board_sort_order_of_request request =
  match query_param request "sort_by" with
  | None -> Board_dispatch.Hot
  | Some sort ->
    (match Board_dispatch.sort_order_of_string_opt sort with
     | Some s -> s
     | None -> Board_dispatch.Hot)

(** Issue #8449 PR C: thin alias over the Variant SSOT helper. *)
let board_sort_label = Board_dispatch.sort_order_to_string

(* A registry Keeper name is already lowercase ([Keeper_id.Keeper_name]), so
   its key holds the name as the registry does. Any other author is keyed by
   its trimmed spelling in lower case. *)
let board_keeper_actor_key keeper_name = "keeper:" ^ keeper_name
let board_agent_actor_key raw = "agent:" ^ String.lowercase_ascii (String.trim raw)

let board_actor_keeper_identity raw =
  let raw = String.trim raw in
  if raw = "" then None
  else
    match Keeper_registry_lookup.find_by_name raw with
    | Some entry -> Some (entry.name, "keeper_registry_name")
    | None -> None

let board_actor_identity_json raw : Yojson.Safe.t =
  let raw = String.trim raw in
  match board_actor_keeper_identity raw with
  | Some (keeper_name, source) ->
      `Assoc
        [
          ("kind", `String "keeper");
          ("id", `String keeper_name);
          ("key", `String (board_keeper_actor_key keeper_name));
          ("display_name", `String keeper_name);
          ("raw", `String raw);
          ("source", `String source);
        ]
  | None ->
      `Assoc
        [
          ("kind", `String "agent");
          ("id", `String raw);
          ("key", `String (board_agent_actor_key raw));
          ("display_name", `String raw);
          ("raw", `String raw);
          ("source", `String "raw_agent");
        ]

let board_actor_entity raw =
  match board_actor_keeper_identity raw with
  | Some (keeper_name, _) -> Activity_graph.entity ~kind:"keeper" keeper_name
  | None -> Activity_graph.entity ~kind:"agent" (String.trim raw)

let board_voter_query request =
  query_param request "voter"
  |> Option.map String.trim
  |> Fun.flip Option.bind (fun raw -> if raw = "" then None else Some raw)

let board_current_vote_for_post ~reader ~voter ~post_id =
  match voter with
  | None -> None
  | Some voter -> (
      match Board_dispatch.current_vote_for_post ~reader ~voter ~post_id with
      | Ok vote -> Some vote
      | Error _ -> None)

let board_current_vote_for_comment ~reader ~voter ~comment_id =
  match voter with
  | None -> None
  | Some voter -> (
      match Board_dispatch.current_vote_for_comment ~reader ~voter ~comment_id with
      | Ok vote -> Some vote
      | Error _ -> None)

let max_filtered_board_window = 5200

let board_fetch_limit ~exclude_system ~exclude_automation ~limit ~offset =
  let base = limit + offset in
  if exclude_system || exclude_automation then max base max_filtered_board_window
  else base

let board_vote_state_fields = function
  | None -> []
  | Some None -> [ ("current_vote", `Null); ("has_voted", `Bool false) ]
  | Some (Some direction) ->
      [
        ("current_vote", `String (Board.vote_direction_to_string direction));
        ("has_voted", `Bool true);
      ]

let board_reactions_for_post ~reader ~voter ~post_id =
  match
    Board_dispatch.list_reactions ~reader ~target_type:Board.Reaction_post
      ~target_id:post_id ?user_id:voter ()
  with
  | Ok summaries -> Some summaries
  | Error err ->
      Log.Server.warn "board reactions: post %s summary failed: %s" post_id
        (Board_types.show_board_error err);
      None

let board_reactions_for_comment ~reader ~voter ~comment_id =
  match
    Board_dispatch.list_reactions ~reader ~target_type:Board.Reaction_comment
      ~target_id:comment_id ?user_id:voter ()
  with
  | Ok summaries -> Some summaries
  | Error err ->
      Log.Server.warn "board reactions: comment %s summary failed: %s"
        comment_id (Board_types.show_board_error err);
      None

let board_reactions_batch ~reader ~targets ~voter =
  match targets with
  | [] -> Some []
  | _ ->
    (match Board_dispatch.list_reactions_batch ~reader ~targets ?user_id:voter () with
     | Ok rows -> Some rows
     | Error error ->
       Log.Server.warn "board reaction batch failed: %s" (Board_types.show_board_error error);
       None)

module Reaction_target_map = Map.Make (struct
  type t = Board.reaction_target_type * string

  let compare (t1, id1) (t2, id2) =
    let c = Board.compare_reaction_target_type t1 t2 in
    if c <> 0 then c else String.compare id1 id2
end)

let board_reactions_lookup = function
  | None -> (fun _ -> None)
  | Some rows ->
    let table = List.fold_left
      (fun acc (target, summaries) -> Reaction_target_map.add target summaries acc)
      Reaction_target_map.empty rows in
    fun target -> Some (Reaction_target_map.find_opt target table |> Option.value ~default:[])

let board_current_vote_lookup ~reader ~voter ~targets =
  match voter with
  | None -> fun _ -> None
  | Some voter ->
    let votes =
      List.fold_left2
        (fun acc target answer ->
           match answer with
           | Ok vote -> Reaction_target_map.add target vote acc
           | Error _ -> acc)
        Reaction_target_map.empty targets
        (Board_dispatch.current_votes ~reader ~voter ~targets)
    in
    fun target -> Reaction_target_map.find_opt target votes

let board_reaction_fields = function
  | None -> []
  | Some summaries ->
      [ ("reactions", `List (List.map Board.reaction_summary_to_yojson summaries))
      ; ( "supported_reaction_emojis"
        , `List
            (List.map
               (fun emoji -> `String emoji)
               Board.board_reaction_emojis) )
      ]

let board_attachments_fields ?base_path (attachment_ids : string list) =
  match attachment_ids with
  | [] -> []
  | ids ->
    let bp =
      match base_path with
      | Some bp -> bp
      | None -> Env_config_core.base_path ()
    in
    let store = Attachment_store.create ~base_path:bp in
    let resolved =
      List.filter_map
        (fun id ->
           match Attachment_store.get_meta store ~id with
           | Ok (Some meta) -> Some (Attachment_store.meta_to_wire_json meta)
           | Ok None | Error _ -> None)
        ids
    in
    if resolved = [] then [] else [ ("attachments", `List resolved) ]

let board_comment_dashboard_json ?base_path ?current_vote
    ?reactions (c : Board.comment) : Yojson.Safe.t =
  let author = Board.Agent_id.to_string c.author in
  match Board.comment_to_yojson c with
  | `Assoc fields ->
      `Assoc
        (fields
         @ [ ("author_identity", board_actor_identity_json author) ]
         @ board_attachments_fields ?base_path c.attachment_ids
         @ board_vote_state_fields current_vote
         @ board_reaction_fields reactions)
  | other -> other

let board_post_dashboard_json ?base_path ?current_vote
    ?reactions ~author_karma (p : Board.post) : Yojson.Safe.t =
  let author = Board.Agent_id.to_string p.author in
  let base_fields =
    match Board_dispatch.post_to_yojson_with_karma p ~author_karma with
    | `Assoc fields -> fields
    | _ -> []
  in
  let fields =
    base_fields
    |> List.remove_assoc "title"
    |> List.remove_assoc "body"
    |> List.remove_assoc "votes"
    |> List.remove_assoc "comment_count"
    |> List.remove_assoc "created_at_iso"
    |> List.remove_assoc "updated_at_iso"
    |> List.remove_assoc "hearth"
    |> List.remove_assoc "hearth_count"
  in
  let score = p.votes_up - p.votes_down in
  `Assoc
    ( fields
      @ [
          ("title", `String p.title);
          ("body", `String p.body);
          ("is_signal", `Bool (Board.is_signal_post p));
          ("votes", `Int score);
          ("comment_count", `Int p.reply_count);
          ("created_at_iso", `String (Masc_domain.iso8601_of_unix_seconds p.created_at));
          ("updated_at_iso", `String (Masc_domain.iso8601_of_unix_seconds p.updated_at));
          ("hearth", Json_util.string_opt_to_json p.hearth);
          ("hearth_count", `Int (match p.hearth with Some _ -> 1 | None -> 0));
          ("author_identity", board_actor_identity_json author);
        ]
      @ board_attachments_fields ?base_path p.attachment_ids
      @ board_vote_state_fields current_vote
      @ board_reaction_fields reactions )

(** Extract a path parameter after a known prefix.
    Returns None if the path doesn't start with prefix or the parameter is empty.
    Prevents String.sub crash from bounds violations. *)
let extract_path_param ~prefix path =
  let plen = String.length prefix in
  let plen_total = String.length path in
  if plen_total > plen && String.starts_with ~prefix path then
    let param = String.trim (String.sub path plen (plen_total - plen)) in
    if String.length param > 0 then Some param else None
  else None

(** Split a path remainder on '/' and drop segments that are blank after trim. *)
let path_parts rest =
  rest
  |> String.split_on_char '/'
  |> List.filter (fun part -> String.trim part <> "")
