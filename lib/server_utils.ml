
(** Parse query param from request target *)

let plus_to_space s =
  if String.contains s '+' then
    String.map (function '+' -> ' ' | c -> c) s
  else s

let decode_query_component s =
  Uri.pct_decode (plus_to_space s)

let raw_query_string target =
  match String.index_opt target '?' with
  | None -> None
  | Some mark ->
    let start = mark + 1 in
    let stop =
      match String.index_from_opt target start '#' with
      | Some hash -> hash
      | None -> String.length target
    in
    Some (String.sub target start (stop - start))
;;

let query_segments target =
  match raw_query_string target with
  | None -> []
  | Some raw ->
    raw
    |> String.split_on_char '&'
    |> List.map (fun segment ->
      let raw_key =
        match String.index_opt segment '=' with
        | Some eq -> String.sub segment 0 eq
        | None -> segment
      in
      decode_query_component raw_key, segment)
;;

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

let query_params (request : Httpun.Request.t) =
  match raw_query_string request.Httpun.Request.target with
  | None | Some "" -> []
  | Some raw ->
    raw
    |> String.split_on_char '&'
    |> List.filter_map (fun segment ->
      if String.equal segment "" then None
      else
        match String.index_opt segment '=' with
        | Some eq ->
          Some
            ( decode_query_component (String.sub segment 0 eq)
            , decode_query_component
                (String.sub segment (eq + 1) (String.length segment - eq - 1)) )
        | None -> Some (decode_query_component segment, ""))
;;

let single_query_param request key =
  match
    List.filter_map
      (fun (k, v) -> if String.equal k key then Some v else None)
      (query_params request)
  with
  | [] -> Ok None
  | [ value ] -> Ok (Some value)
  | _ :: _ :: _ -> Error (`Duplicate key)
;;

let accepts_input_prompt_link request =
  match single_query_param request "keeperInputPreparation" with
  | Ok (Some "promptCaptureId") -> true
  | Ok (None | Some _) | Error (`Duplicate _) -> false
;;

let accepts_turn_evidence request =
  match single_query_param request "keeperTurnEvidence" with
  | Ok (Some "retained") -> true
  | Ok (None | Some _) | Error (`Duplicate _) -> false
;;

(* [int_of_string_opt] alone also reads [0x10], [1_000] and [+5]. *)
let decimal_int raw =
  let digits =
    if String.starts_with ~prefix:"-" raw then String.sub raw 1 (String.length raw - 1) else raw
  in
  if (not (String.equal digits "")) && String.for_all Char.Ascii.is_digit digits
  then int_of_string_opt raw
  else None

let int_param ~name = function
  | None -> Ok None
  | Some raw ->
    (match decimal_int raw with
     | Some value -> Ok (Some value)
     | None -> Error (name ^ " must be an integer"))

let int_query_param request key ~default =
  int_param ~name:key (query_param request key) |> Result.map (Option.value ~default)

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
  Option.bind (query_param request key) String_util.bool_of_word
  |> Option.value ~default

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

let board_reactions_batch ~reader ~targets ~voter =
  match targets with
  | [] -> Some []
  | _ ->
    (match Board_dispatch.list_reactions_batch ~reader ~targets ~user_id:voter () with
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
