type started =
  { epoch : float
  ; elapsed : Monotonic_deadline.stopwatch
  }

let start () =
  let epoch = Time_compat.now () in
  { epoch; elapsed = Monotonic_deadline.start () }
;;

let started_at started = started.epoch
let elapsed_ms started = Monotonic_deadline.elapsed_ms started.elapsed
