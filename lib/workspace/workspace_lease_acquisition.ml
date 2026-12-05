type outcome =
  | Acquired
  | Contended

let attempts = 50
let first_retry_delay = 0.05
let retry_delay_cap = 0.5

(* Per-domain RNG for backoff jitter.  [Random.State.t] is NOT
   cross-domain safe, so each domain keeps its own seed.  Cf. the
   [nickname_rng] precedent in [lib/workspace/nickname.ml]; here we use
   [Domain.DLS] instead of an Eio mutex because a lease is also polled
   from non-Eio contexts. *)
let backoff_rng_key : Random.State.t Domain.DLS.key =
  Domain.DLS.new_key Random.State.make_self_init

(* "Full jitter" backoff (Marc Brooker, AWS Architecture Blog,
   "Exponential Backoff And Jitter", 2015): sleep ∈ [0, delay]
   while [delay] still doubles up to the cap on every miss.

   Pollers that collide on a lease with one deterministic sequence
   (0.05, 0.1, 0.2, 0.4, 0.5, 0.5, …) collide again one tick later, so
   50 retries decay into 50 contention spikes (#9645). Full jitter
   staggers them: two pollers that collide at attempt N pick different
   sleeps in [0, current_delay]. *)
let backoff_with_jitter delay =
  if delay <= 0.0 then delay
  else
    let st = Domain.DLS.get backoff_rng_key in
    Random.State.float st delay

type retries =
  { attempts_left : int
  ; retry_delay : float (* the delay the next sleep is drawn below *)
  }

let all_retries = { attempts_left = attempts; retry_delay = first_retry_delay }

let after_failed_attempt retries =
  { attempts_left = retries.attempts_left - 1
  ; retry_delay = Float.min retry_delay_cap (retries.retry_delay *. 2.0)
  }

let rec poll_with ~sleep attempt retries =
  if retries.attempts_left <= 0 then Contended
  else if attempt () then Acquired
  else begin
    let next = after_failed_attempt retries in
    if next.attempts_left > 0 then sleep (backoff_with_jitter retries.retry_delay);
    poll_with ~sleep attempt next
  end

let poll ~sleep attempt = poll_with ~sleep attempt all_retries

type 'a progress =
  | Not_started
  | Started
  | Returned of 'a

(* Among the fibers of one process the mutex stands for the lease, so it is
   held no longer than the lifetime the lease was acquired with. A fiber
   still at work when that has passed no longer keeps the others out: the
   lease does not, and from then on neither does the mutex.

   [Eio.Fiber.first] looks at the caller's cancellation when it starts and
   when it ends, and raises it. A caller of a lock must meet neither: the
   lease is taken by now and [work] is what releases it, so [work] runs
   whether or not [first] ran it; and a value [work] has returned is the
   caller's, as it would be without the wait beside it. *)
let while_lease_lasts ~lease_ended ~give_back work =
  let progress = ref Not_started in
  match
    Eio.Fiber.first
      (fun () ->
        lease_ended ();
        give_back ();
        Eio.Fiber.await_cancel ())
      (fun () ->
        progress := Started;
        let value = work () in
        progress := Returned value;
        value)
  with
  | value -> value
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (match !progress with
     | Not_started -> work ()
     | Returned value -> value
     | Started -> Printexc.raise_with_backtrace exn backtrace)

(* The lease decides who may write, and nothing here replaces it. Polled
   alone, a waiter learns of a release at its next attempt and the waiters
   have no order: under a steady queue one of them can lose every attempt and
   end [Contended] while later arrivals get through. The mutex gives the
   fibers of one process an order and a wake-up.

   Only the fiber that holds the mutex attempts the lease. A waiting fiber
   that attempted too could take a lease the holder had just released, ahead
   of the fiber the release woke, and its own release would wake nobody. So
   a waiting fiber sleeps the sleeps [poll] would sleep and makes none of its
   attempts: it gives up when a poller would, and until then it costs the
   lease's store nothing. *)
let in_turn ~sleep ~lease_ended ~wait_for_mutex attempt run =
  let retries = ref all_retries in
  let rec wait_out () =
    let waited = !retries in
    retries := after_failed_attempt waited;
    if !retries.attempts_left > 0
    then begin
      sleep (backoff_with_jitter waited.retry_delay);
      wait_out ()
    end
  in
  let at_the_head ~give_back =
    match poll_with ~sleep attempt !retries with
    | Contended -> run Contended
    | Acquired -> while_lease_lasts ~lease_ended ~give_back (fun () -> run Acquired)
  in
  match wait_for_mutex ~stop_waiting:wait_out at_the_head with
  | Some result -> result
  | None -> run Contended
