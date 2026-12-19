type interval = float

let min_interval = 0.01
let interval seconds = if Float.is_finite seconds && seconds >= min_interval then Some seconds else None
let seconds interval = interval

type schedule = Cron of Signal_cron.t | Every of interval | Cron_and_every of Signal_cron.t * interval

type 'e effects = {
  stopped : unit -> bool;
  monotonic : unit -> float;
  local_time : unit -> Signal_cron.Local_time.t;
  emit : (string * Yojson.Safe.t) list -> (unit, 'e) result;
  delivery_failed : 'e -> unit;
  wait : float -> unit;
}

let shortest_wait = 0.01
let longest_wait = 0.25

(* Python's min(a, b) and max(a, b): [a] unless [b] is strictly beyond it. *)
let py_min a b = if b < a then b else a
let py_max a b = if b > a then b else a

(* The next interval pulse once one was emitted at [due]: an interval
   later, or, when that is past [now], the first one after [now] on the
   same cadence. *)
let advance ~due ~every ~now =
  let due = due +. every in
  if not (due <= now) then due
  else begin
    let due = due +. ((Float.floor ((now -. due) /. every) +. 1.) *. every) in
    if due <= now then now +. every else due
  end

let run schedule effects =
  let cron, every =
    match schedule with
    | Cron cron -> (Some cron, None)
    | Every every -> (None, Some every)
    | Cron_and_every (cron, every) -> (Some cron, Some every) in
  let deliver fields = match effects.emit fields with Ok () -> () | Error e -> effects.delivery_failed e in
  let rec round ~tick ~last_minute ~due =
    if effects.stopped () then ()
    else begin
      let now = effects.monotonic () in
      let tick, due =
        match (every, due) with
        | Some every, Some at when now >= at ->
          let tick = tick + 1 in
          deliver [ ("mode", `String "interval"); ("interval_sec", `Float every); ("tick", `Int tick) ];
          (tick, Some (advance ~due:at ~every ~now:(effects.monotonic ())))
        | (Some _ | None), (Some _ | None) -> (tick, due) in
      let tick, last_minute =
        match cron with
        | None -> (tick, last_minute)
        | Some cron ->
          let minute = effects.local_time () in
          let fresh = match last_minute with None -> true | Some last -> not (Signal_cron.Local_time.equal minute last) in
          if fresh && Signal_cron.matches cron minute then begin
            let tick = tick + 1 in
            deliver [ ("mode", `String "cron"); ("expression", `String (Signal_cron.expression cron)); ("tick", `Int tick) ];
            (tick, Some minute)
          end
          else (tick, last_minute) in
      effects.wait
        (match due with
         | Some at -> py_max shortest_wait (py_min longest_wait (at -. effects.monotonic ()))
         | None -> longest_wait);
      round ~tick ~last_minute ~due
    end in
  round ~tick:0 ~last_minute:None ~due:(Option.map (fun every -> effects.monotonic () +. every) every)
