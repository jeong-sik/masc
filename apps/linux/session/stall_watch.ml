let beat_interval_ms = 250
let default_limit_ms = 2000

type t = {
  last_beat : Mtime.t Atomic.t;
  stopped : bool Atomic.t;
  limit : Mtime.span;
  mutable stalled_since : Mtime.t option;  (** Written only by [check], in the watching domain. *)
}

let s_of_span span = Mtime.Span.to_float_ns span /. 1e9

let create ~now ~limit_ms =
  { last_beat = Atomic.make now; stopped = Atomic.make false; limit = Mtime.Span.(limit_ms * ms); stalled_since = None }

let beat t ~now = Atomic.set t.last_beat now
let stop t = Atomic.set t.stopped true

type reading =
  | Running
  | Stalled of float
  | Recovered of float

let check t ~now =
  let last = Atomic.get t.last_beat in
  (* A beat between reading [now] and [last] makes [last] the later one;
     that is no quiet time. *)
  let quiet = if Mtime.is_later last ~than:now then Mtime.Span.zero else Mtime.span now last in
  match (Atomic.get t.stopped, t.stalled_since) with
  | true, _ -> Running
  | false, None when Mtime.Span.compare quiet t.limit > 0 ->
    t.stalled_since <- Some last;
    Stalled (s_of_span quiet)
  | false, None -> Running
  | false, Some since when Mtime.is_later last ~than:since ->
    t.stalled_since <- None;
    Recovered (s_of_span (Mtime.span last since))
  | false, Some _ -> Running

let watch t clock ~on_reading =
  let rec loop () =
    Eio.Time.sleep clock (s_of_span t.limit /. 2.);
    (match check t ~now:(Mtime_clock.now ()) with
     | Running -> ()
     | (Stalled _ | Recovered _) as reading -> on_reading reading);
    loop ()
  in
  loop ()
