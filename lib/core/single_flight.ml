(* See single_flight.mli. *)

type 'a outcome =
  | Observed of 'a
  | Failed of exn * Printexc.raw_backtrace
  | Released

type claim_state =
  | Unclaimed
  | Claimed_by_owner
  | Claimed_by_stealer
  | Abandoned

type 'a flight =
  { claim : claim_state Atomic.t
  ; outcome : 'a outcome Eio.Promise.t
  ; resolver : 'a outcome Eio.Promise.u
  }

type 'a slot =
  | Queued of 'a flight
  | Reading of 'a flight * 'a flight option

type ('k, 'a) t =
  { lock : Stdlib.Mutex.t
  ; slots : ('k, 'a slot) Hashtbl.t
  }

let create ?(initial_size = 8) () =
  { lock = Stdlib.Mutex.create ()
  ; slots = Hashtbl.create (max 1 initial_size)
  }
;;

let new_flight claim_state =
  let outcome, resolver = Eio.Promise.create () in
  { claim = Atomic.make claim_state; outcome; resolver }
;;

let is_unclaimed flight =
  match Atomic.get flight.claim with
  | Unclaimed -> true
  | Claimed_by_owner | Claimed_by_stealer | Abandoned -> false
;;

let finish t key flight outcome =
  Stdlib.Mutex.protect t.lock (fun () ->
    match Hashtbl.find_opt t.slots key with
    | Some (Reading (current, next)) when current == flight ->
      (match next with
       | Some next -> Hashtbl.replace t.slots key (Queued next)
       | None -> Hashtbl.remove t.slots key)
    | Some (Reading (current, Some next)) when next == flight ->
      Hashtbl.replace t.slots key (Reading (current, None))
    | Some (Queued queued) when queued == flight ->
      Hashtbl.remove t.slots key
    | Some (Queued _ | Reading _) | None -> ());
  Eio.Promise.resolve flight.resolver outcome
;;

let run_inline_claimed t key flight compute =
  match compute () with
  | value ->
    finish t key flight (Observed value);
    value
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    if Eio.Fiber.is_cancelled ()
    then finish t key flight Released
    else finish t key flight (Failed (exn, bt));
    Printexc.raise_with_backtrace exn bt
;;

let rec run_eio t ~key ~submit compute =
  let in_worker = Executor_pool_ref.in_worker_context () in
  let settle_outcome = function
    | Observed value -> value
    | Failed (exn, bt) -> Printexc.raise_with_backtrace exn bt
    | Released -> run_eio t ~key ~submit compute
  in
  let action =
    Stdlib.Mutex.protect t.lock (fun () ->
      match Hashtbl.find_opt t.slots key with
      | None ->
        if in_worker
        then (
          let flight = new_flight Claimed_by_stealer in
          Hashtbl.replace t.slots key (Reading (flight, None));
          `Run_inline flight)
        else (
          let flight = new_flight Unclaimed in
          Hashtbl.replace t.slots key (Queued flight);
          `Own (flight, None))
      | Some (Queued queued) ->
        if in_worker
           && Atomic.compare_and_set queued.claim Unclaimed Claimed_by_stealer
        then (
          Hashtbl.replace t.slots key (Reading (queued, None));
          `Run_inline queued)
        else `Join queued
      | Some (Reading (current, Some next)) ->
        if in_worker then `Join_trailing (current, next) else `Join next
      | Some (Reading (current, None)) ->
        let next = new_flight Unclaimed in
        Hashtbl.replace t.slots key (Reading (current, Some next));
        `Own (next, Some current.outcome))
  in
  match action with
  | `Run_inline flight -> run_inline_claimed t key flight compute
  | `Join flight -> settle_outcome (Eio.Promise.await flight.outcome)
  | `Join_trailing (current, next) ->
    (* Wait until either [next] already settles (e.g. abandoned by its owner)
       or [current] finishes and promotes [next] to [Queued next]. If [current]
       settles first, attempt to steal [Queued next] inline so a pool worker
       never deadlocks waiting on a trailing job submitted back to its pool. *)
    (match
       Eio.Fiber.first
         (fun () -> `Next (Eio.Promise.await next.outcome))
         (fun () ->
            ignore (Eio.Promise.await current.outcome);
            `Current_done)
     with
     | `Next outcome -> settle_outcome outcome
     | `Current_done ->
       Eio.Fiber.check ();
       let stolen =
         Stdlib.Mutex.protect t.lock (fun () ->
           match Hashtbl.find_opt t.slots key with
           | Some (Queued queued)
             when queued == next
                  && Atomic.compare_and_set next.claim Unclaimed Claimed_by_stealer ->
             Hashtbl.replace t.slots key (Reading (next, None));
             true
           | Some (Queued _ | Reading _) | None -> false)
       in
       if stolen
       then run_inline_claimed t key next compute
       else settle_outcome (Eio.Promise.await next.outcome))
  | `Own (flight, previous) ->
    let abandon () =
      if Atomic.compare_and_set flight.claim Unclaimed Abandoned
      then finish t key flight Released
    in
    let run_owner_job () =
      let claimed =
        Stdlib.Mutex.protect t.lock (fun () ->
          match Hashtbl.find_opt t.slots key with
          | Some (Queued queued)
            when queued == flight
                 && Atomic.compare_and_set flight.claim Unclaimed Claimed_by_owner ->
            Hashtbl.replace t.slots key (Reading (flight, None));
            true
          | Some (Queued _ | Reading _) | None -> false)
      in
      if claimed
      then (
        match compute () with
        | value -> finish t key flight (Observed value)
        | exception exn ->
          let bt = Printexc.get_raw_backtrace () in
          if Eio.Fiber.is_cancelled ()
          then (
            finish t key flight Released;
            Printexc.raise_with_backtrace exn bt)
          else finish t key flight (Failed (exn, bt)))
    in
    (match
       Option.iter (fun prev -> ignore (Eio.Promise.await prev)) previous;
       Eio.Fiber.check ();
       if Executor_pool_ref.in_worker_context ()
       then (
         run_owner_job ();
         abandon ();
         Eio.Promise.await flight.outcome)
       else
         Eio.Fiber.first
           (fun () ->
              if is_unclaimed flight then submit run_owner_job;
              abandon ();
              Eio.Promise.await flight.outcome)
           (fun () ->
              let outcome = Eio.Promise.await flight.outcome in
              match Atomic.get flight.claim with
              | Claimed_by_owner -> Eio.Fiber.await_cancel ()
              | Unclaimed | Claimed_by_stealer | Abandoned -> outcome)
     with
     | outcome -> settle_outcome outcome
     | exception exn ->
       let bt = Printexc.get_raw_backtrace () in
       abandon ();
       Printexc.raise_with_backtrace exn bt)
;;

let run t ~key ~submit compute =
  match Eio_guard.execution_context () with
  | Eio_guard.Non_eio -> compute ()
  | Eio_guard.Eio_fiber -> run_eio t ~key ~submit compute
;;
