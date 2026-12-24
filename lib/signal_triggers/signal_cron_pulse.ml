module Laws = Signal_pulse_laws

type interval = { seconds : float; ns : int }

let ns_per_second = 1e9
let min_interval = 0.01
(* Some 30 years: a time and an interval added up fit in an int. *)
let max_interval = 1e9

let interval seconds =
  if seconds >= min_interval && seconds <= max_interval then
    Some { seconds; ns = Float.to_int (seconds *. ns_per_second) }
  else None

type schedule = Cron of Signal_cron.t | Every of interval | Cron_and_every of Signal_cron.t * interval

type 'e effects = {
  stopped : unit -> bool;
  monotonic : unit -> int;
  local_time : unit -> Signal_cron.Local_time.t;
  emit : (string * Yojson.Safe.t) list -> (unit, 'e) result;
  delivery_failed : 'e -> unit;
  wait : int -> unit;
}

let shortest_wait = 10_000_000
let longest_wait = 250_000_000

let run schedule effects =
  let cron, every =
    match schedule with
    | Cron cron -> (Some cron, None)
    | Every every -> (None, Some every)
    | Cron_and_every (cron, every) -> (Some cron, Some every) in
  let ring ~tick fields =
    let tick = tick + 1 in
    Result.iter_error effects.delivery_failed (effects.emit (fields @ [ ("tick", `Int tick) ]));
    tick in
  let rec round ~tick ~last ~due =
    if effects.stopped () then ()
    else begin
      let tick, due =
        match (every, due) with
        | Some every, Some place when Laws.interval_due place (effects.monotonic ()) ->
          let tick = ring ~tick [ ("mode", `String "interval"); ("interval_sec", `Float every.seconds) ] in
          (tick, Some (Laws.next_due every.ns place (effects.monotonic ())))
        | (Some _ | None), (Some _ | None) -> (tick, due) in
      let tick, last =
        match cron with
        | None -> (tick, last)
        | Some cron ->
          let time = effects.local_time () in
          let rings, last =
            Laws.cron_step last (Signal_cron.Local_time.minute time) (Signal_cron.matches cron time) in
          if rings then
            (ring ~tick [ ("mode", `String "cron"); ("expression", `String (Signal_cron.expression cron)) ], last)
          else (tick, last) in
      effects.wait (Laws.wait_for shortest_wait longest_wait due (effects.monotonic ()));
      round ~tick ~last ~due
    end in
  round ~tick:0 ~last:None ~due:(Option.map (fun every -> effects.monotonic () + every.ns) every)
