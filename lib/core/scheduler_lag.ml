(* See scheduler_lag.mli for what the probe measures and why the ring is
   atomic per slot. *)

type probe_state =
  | Not_started
  | Running
  | Stopped of string
  | Cancelled

type t =
  { interval : Mtime.span
  ; slots : Measured_samples.measurement Atomic.t array
  ; (* Before the ring fills, the cursor is the number of recorded samples.
       Once full, it is the capacity plus the next slot to overwrite. The
       single writer publishes the slot before advancing the cursor. *)
    cursor : int Atomic.t
  ; state : probe_state Atomic.t
  }

let default_interval_s = 0.1
let default_window = 600
let over_50ms_threshold_s = 0.050
let over_200ms_threshold_s = 0.200
let stall_threshold_s = 1.0

let milliseconds_per_second = 1000.0
let nanoseconds_per_second = 1e9
let seconds span = Mtime.Span.to_float_ns span /. nanoseconds_per_second
let max_lag_s = seconds Mtime.Span.max_span

let create ?(interval_s = default_interval_s) ?(window = default_window) () =
  let interval =
    match Mtime.Span.of_float_ns (interval_s *. nanoseconds_per_second) with
    | Some span when not (Mtime.Span.equal span Mtime.Span.zero) -> span
    | Some _ | None ->
      invalid_arg "Scheduler_lag.create: interval_s must give a positive monotonic span"
  in
  if window <= 0 then invalid_arg "Scheduler_lag.create: window must be positive";
  { interval
  ; slots = Array.init window (fun _ -> Atomic.make Measured_samples.zero)
  ; cursor = Atomic.make 0
  ; state = Atomic.make Not_started
  }
;;

let global = create ()
let serving = create ()

let record t ~lag_s =
  match Measured_samples.of_float lag_s with
  | Some lag when lag_s <= max_lag_s ->
    let n = Atomic.get t.cursor in
    let capacity = Array.length t.slots in
    let slot = if n < capacity then n else n - capacity in
    Atomic.set t.slots.(slot) lag;
    Atomic.set t.cursor (if n + 1 = 2 * capacity then capacity else n + 1)
  | None | Some _ -> ()
;;

let record_lag_ms t lag_ms =
  if Float.is_finite lag_ms
  then record t ~lag_s:(Float.max 0.0 lag_ms /. milliseconds_per_second)
;;

module For_testing = struct
  let record = record
  let record_lag_ms = record_lag_ms
end

type summary =
  { samples : int
  ; p50_ms : float
  ; p95_ms : float
  ; p99_ms : float
  ; max_ms : float
  ; mean_ms : float
  ; stalls : int
  }

type lag_percentiles =
  { samples : int
  ; p50_ms : float
  ; p95_ms : float
  ; p99_ms : float
  ; max_ms : float
  ; mean_ms : float
  ; stalls : int
  ; over_50ms_count : int
  ; over_200ms_count : int
  }

let compute_lag_percentiles t =
  let samples = Int.min (Atomic.get t.cursor) (Array.length t.slots) in
  let lags = Measured_samples.create ~capacity:samples () in
  let sum = ref 0. and stalls = ref 0 in
  let over_50ms_count = ref 0 and over_200ms_count = ref 0 in
  (* Read each atomic exactly once. The same values feed the distribution,
     counts and sum, even if the writer wraps during this read. *)
  for i = 0 to samples - 1 do
    let lag = Atomic.get t.slots.(i) in
    Measured_samples.add_measured lags lag;
    let seconds = (lag :> float) in
    sum := !sum +. seconds;
    if seconds > over_50ms_threshold_s then incr over_50ms_count;
    if seconds > over_200ms_threshold_s then incr over_200ms_count;
    if seconds >= stall_threshold_s then incr stalls
  done;
  match Measured_samples.nearest_ranks_in_place lags with
  | None ->
    { samples = 0
    ; p50_ms = 0.0
    ; p95_ms = 0.0
    ; p99_ms = 0.0
    ; max_ms = 0.0
    ; mean_ms = 0.0
    ; stalls = 0
    ; over_50ms_count = 0
    ; over_200ms_count = 0
    }
  | Some ranks ->
    let ms seconds = seconds *. milliseconds_per_second in
    { samples
    ; p50_ms = ms ranks.p50
    ; p95_ms = ms ranks.p95
    ; p99_ms = ms ranks.p99
    ; max_ms = ms ranks.max_value
    ; mean_ms = ms (!sum /. Float.of_int samples)
    ; stalls = !stalls
    ; over_50ms_count = !over_50ms_count
    ; over_200ms_count = !over_200ms_count
    }
;;

let summarize t =
  let s = compute_lag_percentiles t in
  if s.samples = 0 then None
  else
    Some
      { samples = s.samples
      ; p50_ms = s.p50_ms
      ; p95_ms = s.p95_ms
      ; p99_ms = s.p99_ms
      ; max_ms = s.max_ms
      ; mean_ms = s.mean_ms
      ; stalls = s.stalls
      }
;;

let lag_percentiles_to_yojson (lag : lag_percentiles) : Yojson.Safe.t =
  if lag.samples = 0
  then `Assoc [ "samples", `Int 0 ]
  else
    `Assoc
      [ "samples", `Int lag.samples
      ; "p50_ms", `Float lag.p50_ms
      ; "p95_ms", `Float lag.p95_ms
      ; "p99_ms", `Float lag.p99_ms
      ; "max_ms", `Float lag.max_ms
      ; "mean_ms", `Float lag.mean_ms
      ; "stalls", `Int lag.stalls
      ; "over_50ms_count", `Int lag.over_50ms_count
      ; "over_200ms_count", `Int lag.over_200ms_count
      ]
;;

(* The [probe] word emitted by [to_fields] for each state. *)
let probe_word = function
  | Not_started -> "not_started"
  | Running -> "running"
  | Stopped _ -> "stopped"
  | Cancelled -> "cancelled"
;;

let to_fields t : (string * Yojson.Safe.t) list =
  let state = Atomic.get t.state in
  let probe =
    ("probe", `String (probe_word state))
    :: (match state with
        | Stopped reason -> [ "stopped_reason", `String reason ]
        | Not_started | Running | Cancelled -> [])
  in
  let interval_s = seconds t.interval in
  let shape =
    [ "interval_ms", `Float (interval_s *. milliseconds_per_second)
    ; "window_s", `Float (interval_s *. Float.of_int (Array.length t.slots))
    ; "stall_threshold_ms", `Float (stall_threshold_s *. milliseconds_per_second)
    ]
  in
  let lag = compute_lag_percentiles t in
  probe @ shape @ [ "lag", lag_percentiles_to_yojson lag ]
;;

let start ~sw ~(mono_clock : _ Eio.Time.Mono.t) t =
  if Atomic.compare_and_set t.state Not_started Running
  then
    Eio.Fiber.fork ~sw (fun () ->
      let rec loop () =
        let before = Eio.Time.Mono.now mono_clock in
        let deadline =
          match Mtime.add_span before t.interval with
          | Some deadline -> deadline
          | None -> invalid_arg "Scheduler_lag.start: monotonic deadline out of range"
        in
        Eio.Time.Mono.sleep_until mono_clock deadline;
        let after = Eio.Time.Mono.now mono_clock in
        let lag_s =
          if Mtime.is_earlier after ~than:deadline then 0.
          else seconds (Mtime.span deadline after)
        in
        record t ~lag_s;
        loop ()
      in
      try loop () with
      | Eio.Cancel.Cancelled _ as exn ->
        Atomic.set t.state Cancelled;
        raise exn
      | exn -> Atomic.set t.state (Stopped (Printexc.to_string exn)))
;;
