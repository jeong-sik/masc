type lease =
  { attempt : unit -> bool
  ; release : unit -> unit
  }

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

let rec poll_with ~sleep lease retries =
  if retries.attempts_left <= 0 then Contended
  else if lease.attempt () then Acquired
  else begin
    let next = after_failed_attempt retries in
    if next.attempts_left > 0 then sleep (backoff_with_jitter retries.retry_delay);
    poll_with ~sleep lease next
  end

let poll ~sleep lease = poll_with ~sleep lease all_retries

(* The lease decides who may write, and nothing here replaces it. Polled
   alone, a waiter learns of a release at its next attempt and the waiters
   have no order: under a steady queue one of them can lose every attempt and
   end [Contended] while later arrivals get through. The mutex gives the
   fibers of one process an order and a wake-up, and takes nothing from the
   schedule: [watch] makes the attempts [poll] would make while the fiber
   waits, so the fiber gives up no later than a poller would, whoever holds
   the mutex — its own fiber, a holder that never returns, or the other of
   two fibers that took two leases in opposite orders.

   Being given the mutex cancels [watch], and so may the caller. [took_over]
   is set in the scheduler step in which the attempt answered, so it is the
   truth about the lease whatever the wait reports: a lease taken while
   waiting is handed to [run], or released when the wait ends in an
   exception. *)
let behind_holder ~sleep ~wait_for_mutex lease run =
  let retries = ref all_retries in
  let took_over = ref false in
  let rec watch () =
    if lease.attempt ()
    then took_over := true
    else begin
      let failed = !retries in
      retries := after_failed_attempt failed;
      if !retries.attempts_left > 0
      then begin
        sleep (backoff_with_jitter failed.retry_delay);
        watch ()
      end
    end
  in
  let outcome () =
    if !took_over
    then begin
      (* [run] releases the lease from here on. *)
      took_over := false;
      Acquired
    end
    else poll_with ~sleep lease !retries
  in
  match wait_for_mutex ~stop_waiting:watch (fun () -> run (outcome ())) with
  | Some result -> result
  | None -> run (outcome ())
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    if !took_over then lease.release ();
    Printexc.raise_with_backtrace exn backtrace
