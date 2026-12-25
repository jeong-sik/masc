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

let poll ~sleep attempt =
  let rec next attempts_left retry_delay =
    if attempt () then Ok ()
    else if attempts_left <= 1 then Error (Masc_domain.System_error.Attempts_spent { attempts })
    else begin
      sleep (backoff_with_jitter retry_delay);
      next (attempts_left - 1) (Float.min retry_delay_cap (retry_delay *. 2.0))
    end
  in
  next attempts first_retry_delay

type 'a progress =
  | Not_started
  | Started
  | Returned of 'a

(* Among the fibers of one process a turn stands for the lease, so it lasts
   no longer than the lifetime the lease was acquired with. A fiber still at
   work when that has passed no longer keeps the others out: the lease does
   not, and from then on neither does its turn.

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
   have no order. The line gives the fibers of one process an order and a
   wake-up, and only the fiber whose turn it is attempts the lease. A waiting
   fiber that attempted too could take a lease that the turn before it had
   just released, ahead of the fiber that the release woke. *)
let in_turn ~sleep ~lease_ended ~name ~holding turn attempt work =
  match
    Workspace_lease_line.with_turn ~name ~holding turn (fun ~give_back ->
      Result.map
        (fun () -> while_lease_lasts ~lease_ended ~give_back work)
        (poll ~sleep attempt))
  with
  | Some outcome -> outcome
  | None -> Error Masc_domain.System_error.Circular_wait
