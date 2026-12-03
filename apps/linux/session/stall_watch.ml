let beat_interval_ms = 250
let default_limit_s = 2.0

type t = {
  last_beat : float Atomic.t;
  limit_s : float;
  mutable stalled_since : float option;  (** Written only by [check], in the watching domain. *)
}

let create ~now ~limit_s = { last_beat = Atomic.make now; limit_s; stalled_since = None }
let beat t ~now = Atomic.set t.last_beat now

type reading =
  | Running
  | Stalled of float
  | Recovered of float

let check t ~now =
  let last = Atomic.get t.last_beat in
  let quiet = now -. last in
  match t.stalled_since with
  | None when quiet > t.limit_s ->
    t.stalled_since <- Some last;
    Stalled quiet
  | None -> Running
  | Some since when last > since ->
    t.stalled_since <- None;
    Recovered (last -. since)
  | Some _ -> Running

let watch t clock ~on_reading =
  let rec loop () =
    Eio.Time.sleep clock (t.limit_s /. 2.);
    (match check t ~now:(Eio.Time.now clock) with
     | Running -> ()
     | (Stalled _ | Recovered _) as reading -> on_reading reading);
    loop ()
  in
  loop ()
