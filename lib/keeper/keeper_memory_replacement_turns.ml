module Log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Scan = Private_jsonl_scan
module Seen = Set_util.StringSet

type turn =
  { turn_ref : Ids.Turn_ref.t
  ; distance : int
  ; runtime : string
  ; outcome : Keeper_turn_log.outcome option
  }

type coverage =
  | Complete
  | More of string
  | Reset
  | Overlap
  | Gap
  | Ambiguous
  | Missing

type page =
  { generation : Keeper_turn_log.Log_id.t option
  ; origin : Keeper_turn_log.outcome option
  ; turns : turn list
  ; coverage : coverage
  }

type error = Invalid_cursor

type range =
  { first : int option
  ; fence : int
  }

let range (reader : Store.reader) = function
  | None -> Ok { first = None; fence = reader.rows_end }
  | Some cursor ->
    match String.split_on_char ':' cursor with
    | [at; last; _] ->
      (match int_of_string_opt at, int_of_string_opt last with
       | Some first, Some fence when first >= String.length reader.prefix
                                    && first < fence && fence <= reader.rows_end ->
         Ok { first = Some first; fence }
       | _ -> Error Invalid_cursor)
    | _ -> Error Invalid_cursor
;;

(* The cursor checks continuity. The HTTP route repeats authorization on
   every read. No cursor supplies the identity of a write or a turn. *)
let position ~keeper ~turn_ref ~execution_id ~generation ~fence at first =
  let fields =
    [ keeper; Ids.Turn_ref.to_string turn_ref; execution_id; Log.Log_id.to_string generation
    ; string_of_int fence; string_of_int at; Ids.Turn_ref.to_string first ]
  in
  let encoded = Yojson.Safe.to_string (`List (List.map (fun s -> `String s) fields)) in
  Printf.sprintf "%d:%d:%s" at fence (Agent_core_sha256.hex encoded)
;;

type window =
  { position : Log.position
  ; seen : Seen.t
  ; origin_at : int option
  ; origin_end : Log.outcome option
  ; admitted : int
  ; accepting : bool
  ; remaining : int
  ; rows : (int * turn) list
  ; boundary : coverage
  }

let empty coverage = { generation = None; origin = None; turns = []; coverage }

let initial cursor =
  { position = Between_turns; seen = Seen.empty; origin_at = None; origin_end = None; admitted = 0
  ; accepting = Option.is_none cursor; remaining = Keeper_prompt_capture.default_index_limit
  ; rows = []; boundary = Complete }
;;

let start_turn ~turn_ref ~cursor ~key s at opened runtime =
  let name = Ids.Turn_ref.to_string opened in
  let is_origin = Ids.Turn_ref.equal turn_ref opened in
  if Seen.mem name s.seen && (is_origin || Option.is_some s.origin_at) then
    { s with boundary = Ambiguous }
  else
    let s = { s with seen = Seen.add name s.seen } in
    if is_origin then { s with origin_at = Some at }
    else if Option.is_none s.origin_at || s.boundary <> Complete then s
    else
      let s = {s with admitted = s.admitted + 1} in
      let accepting = s.accepting || cursor = Some (key at opened) in
      if not accepting then s
      else if s.remaining = 0 then { s with boundary = More (key at opened) }
      else
        let entry = { turn_ref = opened; distance = s.admitted; runtime; outcome = None } in
        { s with accepting; remaining = s.remaining - 1; rows = (at, entry) :: s.rows }
;;

let observe ~turn_ref ~cursor ~key s at (line : Log.line) =
  match line with
  | Log_started _ -> { s with boundary = Gap }
  | Opened {turn_ref = opened; runtime; _} ->
    start_turn ~turn_ref ~cursor ~key s at opened runtime
  | Reset _ ->
    if Option.is_some s.origin_at && s.boundary = Complete then { s with boundary = Reset }
    else s
  | Closed { turn; outcome; _ } ->
    if s.origin_at = Some turn then { s with origin_end = Some outcome }
    else
      match s.rows with
      | (offset, opening) :: rest when Int.equal turn offset ->
        { s with rows = (offset, { opening with outcome = Some outcome }) :: rest }
      | _ :: _ | [] -> s
;;

let collect ~reader ~turn_ref ~cursor ~key ~fence =
  let visit s (row : Store.scanned) =
    if row.past > fence then Scan.Stop (Error Invalid_cursor)
    else
      let next =
        match row.line with
        | Error _ -> { s with boundary = Gap }
        | Ok line ->
          match Log.step s.position ~offset:row.at line with
          | Error (Opened_while_open _) -> { s with boundary = Overlap }
          | Error (Not_started | Started_twice | Closed_without_open | Closed_another_turn _
                  | Own_after_reset _) -> { s with boundary = Gap }
          | Ok position -> observe ~turn_ref ~cursor ~key {s with position} row.at line
      in
      match s.boundary, next.boundary with
      (* A later gap must not hide the readable admissions on pages in
         between. Only the page reaching the gap reports it. *)
      | (More _ | Reset), (Gap | Overlap) -> Scan.Stop (Ok s)
      | _, (Gap | Overlap | Ambiguous) -> Scan.Stop (Ok next)
      | _, (Complete | Missing | Reset | More _) ->
        if Int.equal row.past fence then Scan.Stop (Ok next) else Scan.Continue next
  in
  let from = String.length reader.Store.prefix in
  if Int.equal from fence then Ok (initial cursor)
  else
    match Store.scan_from reader ~from ~require_row:true ~init:(initial cursor) ~f:visit with
    | Ok (Stopped result) -> result
    | Ok (Reached_end _) | Error _ ->
      if Option.is_some cursor then Error Invalid_cursor
      else Ok { (initial cursor) with boundary = Gap }
;;

let read ~config ~keeper ~turn_ref ~execution_id ~cursor =
  let open Result.Syntax in
  let path = Keeper_turn_log_finished.path ~config ~keeper_name:keeper in
  let failed reason = if Option.is_none cursor then Ok (empty reason) else Error Invalid_cursor in
  match Store.read_for_scan path with
  | Error _ -> failed Gap
  | Ok None -> failed Missing
  | Ok (Some reader) ->
    let* {first; fence} = range reader cursor in
    let generation = reader.start.id in
    let key at opened =
      if Option.exists (fun offset -> at < offset) first then ""
      else position ~keeper ~turn_ref ~execution_id ~generation ~fence at opened
    in
    let* state = collect ~reader ~turn_ref ~cursor ~key ~fence in
    match Store.read_start path with
    | Ok (Some last) when Log.Log_id.equal generation last.id ->
      (match state.boundary, state.origin_at with
       | Ambiguous, _ -> failed Ambiguous
       | (Gap | Overlap), None -> failed state.boundary
       | (Complete | Missing | Reset | More _), None -> failed Missing
       | (Complete | Missing | Reset | More _ | Gap | Overlap), Some _ ->
         if Option.is_some first && not state.accepting then Error Invalid_cursor
         else Ok { generation = Some generation; origin = state.origin_end
                 ; turns = List.rev_map snd state.rows; coverage = state.boundary })
    | Ok (Some _ | None) | Error _ -> failed Gap
;;
