module By_id = Set_util.StringMap
module Recall = Keeper_memory_recall

type occurrence = { turn_ref : Ids.Turn_ref.t; recorded_at : float; count : int }
type records =
  { by_fact : occurrence By_id.t By_id.t
  ; unreadable : int
  ; unlinked : int
  }

type t =
  | Absent
  | Unavailable
  | Read of { records : records; from_start : bool; partial_tail : bool }

let empty = { by_fact = By_id.empty; unreadable = 0; unlinked = 0 }

let add_occurrence ~turn_ref ~recorded_at by_fact memory_id =
  let add turns =
    By_id.update (Ids.Turn_ref.to_string turn_ref)
      (function
        | None -> Some { turn_ref; recorded_at; count = 1 }
        | Some prior ->
          Some { turn_ref; recorded_at = Float.max recorded_at prior.recorded_at; count = prior.count + 1 })
      turns
  in
  By_id.update memory_id (fun previous ->
    Some (add (Option.value previous ~default:By_id.empty))) by_fact

let ordinary_ids values =
  let rec loop acc = function
    | [] -> Some (List.sort_uniq String.compare acc)
    | `String id :: rest when Keeper_memory_os_types.is_ordinary_memory_id id ->
      loop (id :: acc) rest
    | _ :: _ -> None
  in
  loop [] values

let search ~keeper records fields =
  let bad = { records with unreadable = records.unreadable + 1 } in
  let keys = List.map fst fields in
  let timestamp = match List.assoc_opt "ts_unix" fields with
    | Some (`Float at) when Float.is_finite at && at >= 0. -> Some at
    | Some (`Int at) when at >= 0 -> Some (float_of_int at)
    | _ -> None
  in
  let owner_matches = match List.assoc_opt "keeper_name" fields with
    | None -> true
    | Some (`String owner) -> String.equal keeper owner
    | Some _ -> false
  in
  if not owner_matches || List.length (List.sort_uniq String.compare keys) <> List.length keys then bad
  else match List.assoc_opt "matched_memory_ids" fields, timestamp with
    | Some (`List raw_ids), Some recorded_at ->
      (match ordinary_ids raw_ids, List.assoc_opt "turn_ref" fields with
       | None, _ -> bad
       | Some [], _ -> records
       | Some (_ :: _), (Some `Null | None) -> { records with unlinked = records.unlinked + 1 }
       | Some ids, Some (`String raw) ->
         (match Ids.Turn_ref.of_string raw with
          | Some turn_ref when Ids.Turn_ref.absolute_turn turn_ref >= 0
            && String.equal (Ids.Turn_ref.to_string turn_ref) raw ->
            { records with by_fact = List.fold_left (add_occurrence ~turn_ref ~recorded_at) records.by_fact ids }
          | Some _ | None -> bad)
       | Some (_ :: _), Some _ -> bad)
    | _ -> bad

let add_line ~keeper records line =
  match Yojson.Safe.from_string line with
  | `Assoc fields ->
    (match List.assoc_opt "event" fields with
     | Some (`String "memory_search") -> search ~keeper records fields
     | _ -> records)
  | _ | exception Yojson.Json_error _ -> { records with unreadable = records.unreadable + 1 }

let read ~config ~keeper =
  let path = Keeper_types_support.keeper_decision_log_path config keeper in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Recall.read_tail_of_file path
            ~max_bytes:Dashboard_http_keeper_types.decision_tail_max_bytes ~max_lines:max_int with
    | Error cause ->
      Recall.record_memory_recall_read_error ~site:"memory_search_turns" path cause;
      Unavailable
    | Ok Recall.No_file -> Absent
    | Ok (Recall.Tail tail) ->
      let lines, partial_tail = match tail.completion, List.rev tail.lines with
        | Recall.Partial_last_line, _unfinished :: complete -> List.rev complete, true
        | Recall.Partial_last_line, [] -> [], not tail.from_file_start
        | Recall.Complete, _ -> tail.lines, false
      in
      Read { records = List.fold_left (add_line ~keeper) empty lines; from_start = tail.from_file_start; partial_tail })

let turns_json history ~memory_id =
  let turns = match history with
    | Absent | Unavailable -> []
    | Read { records; _ } ->
      (match By_id.find_opt memory_id records.by_fact with
       | None -> []
       | Some rows -> List.map snd (By_id.bindings rows))
  in
  let latest_first a b = Float.compare b.recorded_at a.recorded_at in
  `List (List.stable_sort latest_first turns |> List.map (fun row ->
    `Assoc ["turn_ref", Ids.Turn_ref.to_yojson row.turn_ref; "recorded_at", `Float row.recorded_at; "count", `Int row.count]))

let coverage_json history =
  let status, unreadable, unlinked = match history with
    | Absent -> "absent", 0, 0
    | Unavailable -> "unavailable", 0, 0
    | Read { records; from_start; partial_tail } ->
      let partial = not from_start || partial_tail || records.unreadable > 0 || records.unlinked > 0 in
      (if partial then "partial" else "available"), records.unreadable, records.unlinked
  in
  `Assoc [ "source", `String "keeper_memory_search"; "scope", `String "current_decision_log"
         ; "status", `String status; "unreadable_rows", `Int unreadable; "unlinked_searches", `Int unlinked ]
