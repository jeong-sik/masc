open Json_decode_fields
open Result.Syntax

type turn_slot = {
  starts_at : int;
  ok : int;
  rested : int;
  failed : int;
  scheduled : int;
  reacted : int;
  chat : int;
  own : int;
  unknown : int;
}

type turn_pulse = { known_since : float; slots : turn_slot list }

let turn_slot_seconds = 1800

let pulse_window_slots_24h = 48

let slot_start_of_unix now_unix =
  Int.of_float (Float.floor (now_unix /. Float.of_int turn_slot_seconds))
  * turn_slot_seconds

let pulse_window_bounds ~now_unix =
  let current_slot = slot_start_of_unix now_unix in
  let window_start =
    current_slot - ((pulse_window_slots_24h - 1) * turn_slot_seconds)
  in
  (window_start, current_slot)

let covers_window ~now_unix (pulse : turn_pulse) =
  let start, _ = pulse_window_bounds ~now_unix in
  Float.is_finite pulse.known_since && pulse.known_since <= Float.of_int start

let aligned_24h_slot_counts ~now_unix { slots; known_since = _ } =
  let window_start, current_slot = pulse_window_bounds ~now_unix in
  let counts = Array.make pulse_window_slots_24h 0 in
  List.iter
    (fun (s : turn_slot) ->
      if s.starts_at >= window_start && s.starts_at <= current_slot then
        let delta = s.starts_at - window_start in
        if delta mod turn_slot_seconds = 0 then
          let idx = delta / turn_slot_seconds in
          if idx >= 0 && idx < pulse_window_slots_24h then
            Array.unsafe_set counts idx (s.ok + s.failed))
    slots;
  counts

let sparkline_24h_of_pulse ~now_unix pulse =
  Array.to_list
    (Array.map Float.of_int (aligned_24h_slot_counts ~now_unix pulse))

let turns_24h_of_pulse ~now_unix ({ slots; known_since = _ } as pulse) =
  let window_start, current_slot = pulse_window_bounds ~now_unix in
  let rec loop prev_start total = function
    | [] -> Some total
    | (s : turn_slot) :: rest ->
        if s.starts_at >= window_start && s.starts_at <= current_slot then
          let delta = s.starts_at - window_start in
          if delta mod turn_slot_seconds = 0 then
            if s.starts_at > prev_start then
              loop s.starts_at (total + s.ok + s.failed) rest
            else None
          else loop prev_start total rest
        else loop prev_start total rest
  in
  match loop min_int 0 slots with
  | Some total -> total
  | None -> Array.fold_left ( + ) 0 (aligned_24h_slot_counts ~now_unix pulse)

let turn_outcome_breakdown_24h ~now_unix { slots; known_since = _ } =
  let window_start, current_slot = pulse_window_bounds ~now_unix in
  List.fold_left
    (fun (ok_n, rest_n, fail_n) (s : turn_slot) ->
      if s.starts_at >= window_start && s.starts_at <= current_slot then
        (ok_n + s.ok, rest_n + s.rested, fail_n + s.failed)
      else (ok_n, rest_n, fail_n))
    (0, 0, 0) slots


let rec turn_slots_strictly_ascending prev = function
  | [] -> true
  | (s : turn_slot) :: rest ->
      s.starts_at > prev && turn_slots_strictly_ascending s.starts_at rest

let decode_gql_turn_slot (slot : Keepers_roster_graphql_t.keeper_recent_turn_slot)
    =
  let starts_at = slot.starts_at in
  let ok = slot.ok in
  let rested = slot.rested in
  let failed = slot.failed in
  let scheduled = slot.scheduled in
  let reacted = slot.reacted in
  let chat = slot.chat in
  let own = slot.own in
  let unknown = slot.unknown in
  if
    ok < 0 || rested < 0 || failed < 0 || scheduled < 0 || reacted < 0
    || chat < 0 || own < 0 || unknown < 0
  then
    Error
      (Printf.sprintf "recent_turns slot %d contains negative count" starts_at)
  else if starts_at mod turn_slot_seconds <> 0 then
    Error
      (Printf.sprintf "recent_turns slot %d is not on a half-hour boundary"
         starts_at)
  else if scheduled + reacted + chat + own + unknown <> ok + rested + failed then
    Error
      (Printf.sprintf
         "recent_turns slot %d: causes do not add up to its outcomes" starts_at)
  else
    Ok
      {
        starts_at;
        ok;
        rested;
        failed;
        scheduled;
        reacted;
        chat;
        own;
        unknown;
      }

let decode_gql_turn_pulse
    (rt : Keepers_roster_graphql_t.keeper_recent_turns option) =
  match rt with
  | None -> Ok None
  | Some { known_since; slots = raw_slots } ->
      let* known_since =
        if Float.is_finite known_since && known_since >= 0.0 then
          Ok known_since
        else Error "recentTurns.knownSince must be a non-negative finite number"
      in
      let* slots = decode_list "recentTurns.slots" decode_gql_turn_slot raw_slots in
      if turn_slots_strictly_ascending min_int slots then
        Ok (Some { known_since; slots })
      else
        let oldest_first =
          List.sort
            (fun (a : turn_slot) (b : turn_slot) ->
              Int.compare a.starts_at b.starts_at)
            slots
        in
        let rec repeated = function
          | (a : turn_slot) :: (b :: _ as rest) ->
              if a.starts_at = b.starts_at then Some a.starts_at
              else repeated rest
          | [ _ ] | [] -> None
        in
        (match repeated oldest_first with
        | Some starts_at ->
            Error (Printf.sprintf "recent_turns holds slot %d twice" starts_at)
        | None -> Ok (Some { known_since; slots = oldest_first }))
