type rate_limit =
  | Unknown_scope_rate_limit of { noted_at : float; retry_after : float option }

type attempt_failure =
  | Server_error
  | Provider_capacity
  | Network_transient
  | Provider_timeout
[@@deriving enumerate]

let attempt_failure_to_wire_name = function
  | Server_error -> "server_error"
  | Provider_capacity -> "provider_capacity"
  | Network_transient -> "network_transient"
  | Provider_timeout -> "provider_timeout"

let attempt_failure_of_wire_name s = List.find_opt (fun v -> String.equal (attempt_failure_to_wire_name v) s) all_of_attempt_failure

type recorder = Keeper_recorder of { keeper_name : string }

let recorder_keeper_name (Keeper_recorder { keeper_name }) = keeper_name

let keeper_recorder ~keeper_name = Keeper_recorder { keeper_name }

let same_recorder (Keeper_recorder left) (Keeper_recorder right) =
  String.equal left.keeper_name right.keeper_name

type failed_attempt =
  | Failed_attempt of { noted_at : float; failure : attempt_failure; recorded_by : recorder }

type candidate_backpressure =
  { rate_limit : rate_limit option
  ; failed_attempt : failed_attempt option
  }

let empty = { rate_limit = None; failed_attempt = None }

let is_empty = function
  | { rate_limit = None; failed_attempt = None } -> true
  | { rate_limit = Some _; failed_attempt = _ } | { rate_limit = None; failed_attempt = Some _ } -> false

module L = Runtime_standing_laws

(* [Float.compare], not [<]: the laws assume a strict weak order, and [<] is
   not one on NaN. *)
let lt a b = Float.compare a b < 0

let to_law_failure : attempt_failure -> L.attempt_failure = function
  | Server_error -> L.Server_error
  | Provider_capacity -> L.Provider_capacity
  | Network_transient -> L.Network_transient
  | Provider_timeout -> L.Provider_timeout

let to_law_cell (current : candidate_backpressure) : (float, recorder) L.cell =
  { L.c_rate =
      Option.map
        (fun (Unknown_scope_rate_limit { noted_at; retry_after }) ->
           { L.rl_noted_at = noted_at
           ; rl_retry_ends = Option.map (fun wait -> noted_at +. wait) retry_after
           })
        current.rate_limit
  ; c_failed =
      Option.map
        (fun (Failed_attempt { noted_at; failure; recorded_by }) ->
           { L.fa_noted_at = noted_at
           ; fa_failure = to_law_failure failure
           ; fa_recorded_by = recorded_by
           })
        current.failed_attempt
  ; c_success = None
  }

let note_rate_limit ~noted_at ~retry_after current =
  let retry_after = Keeper_runtime_failure_route.usable_retry_after retry_after in
  let retry_ends = Option.map (fun wait -> noted_at +. wait) retry_after in
  let cell = to_law_cell current in
  let next = L.note_rate_limit lt noted_at retry_ends cell in
  if next == cell then current
  else { current with rate_limit = Some (Unknown_scope_rate_limit { noted_at; retry_after }) }

let note_failed_attempt ~noted_at ~failure ~recorded_by current =
  let cell = to_law_cell current in
  let next = L.note_failed_attempt lt noted_at (to_law_failure failure) recorded_by cell in
  if next == cell then current
  else { current with failed_attempt = Some (Failed_attempt { noted_at; failure; recorded_by }) }

let clear_before_answered_attempt ~started_at current =
  let cell = to_law_cell current in
  let next = L.clear_before_answered_attempt lt started_at cell in
  let rate_limit =
    match next.L.c_rate with
    | Some _ -> current.rate_limit
    | None -> None
  in
  let failed_attempt =
    match next.L.c_failed with
    | Some _ -> current.failed_attempt
    | None -> None
  in
  if rate_limit == current.rate_limit && failed_attempt == current.failed_attempt then current
  else { rate_limit; failed_attempt }

let observe ~now current =
  let cell = to_law_cell current in
  let next = L.observe lt now cell in
  let rate_limit =
    match next.L.c_rate with
    | Some _ -> current.rate_limit
    | None -> None
  in
  if rate_limit == current.rate_limit then current
  else { current with rate_limit }
