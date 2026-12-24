module Operation_id = Keeper_chat_operation.Operation_id
module Actor = Keeper_owner_actor
module Store = Keeper_owner_store

(* How long the Owner waits before it retries an availability fence on its
   own, through its cooling-retry wake. A command retries the fence too, but
   a client that waits for the fence to lift sends none, so without this wake
   a healed store stays fenced until a restart (#36205). A store that is out of disk or permission heals on
   an operator's timescale, so a lift within two seconds of the heal is
   prompt; a persistent outage costs at most thirty close+reopen attempts a
   minute, and [Keeper_owner_store] logs only a changed detail. *)
let store_recovery_retry_sec = 2.0

(* A transient (non-throttle) failure defers with no cooling time: the
   continuation is immediately claimable again, but the Owner never polls
   on its own, so the retry waits for whatever ambient wake happens to
   arrive next. On 2026-09-12 the live msx-retro-mania chat showed what
   that costs: a glm-5.3 connection reset made each failed attempt wait
   out the ambient scheduled wakes (~9 minutes apart), and one chat
   operation burned 45-77 minutes in that loop before the provider
   recovered. This short-fused wake closes that gap for the defer that
   just happened.

   The fuse is deliberately nonzero: a zero-delay wake would turn a dead
   provider into a tight re-claim loop (the throttle classes carry real
   backoff; a network-class failure has none). 20 seconds bounds a
   persistent outage to three re-claims per minute while cutting the
   transient-failure recovery from one ambient-wake interval to seconds.
   One sleeper arms per defer, so concurrent deferring operations each
   carry their own fuse; every resulting drain is a cheap claim attempt. *)
let transient_retry_wake_sec = 20.0

(* Runs [wait] beside the loop, inside this Keeper's switch. [on_failure] runs
   before the failure is logged. *)
let fork_wake (a : Actor.t) ~kind ~on_failure wait =
  let keeper_name = Actor.keeper_name a in
  try
    Eio.Fiber.fork_daemon ~sw:a.keeper_sw (fun () ->
      (try wait () with
       | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
       | exn ->
         on_failure ();
         Log.Keeper.warn "keeper_owner: %s retry wake fiber failed keeper=%s error=%s"
           kind keeper_name (Printexc.to_string exn));
      `Stop_daemon)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    on_failure ();
    Log.Keeper.warn "keeper_owner: %s retry wake not scheduled keeper=%s error=%s"
      kind keeper_name (Printexc.to_string exn)
;;

let with_clock a ~kind f =
  match Eio_context.get_clock_opt () with
  | Some clock -> f clock
  | None ->
    Log.Keeper.warn "keeper_owner: no clock to re-arm %s retry wake keeper=%s"
      kind (Actor.keeper_name a)
;;

(* Keep the earliest armed wake per owner. Use the existing observation interval
   to recheck live dispatch/rest dependencies while a retry is cooling.
   This observes evidence only; the store still enforces not_before unless
   an exact witness authorizes a durable release. *)
let schedule_cooling_wake (a : Actor.t) ~delay =
  let kind = "cooling" in
  with_clock a ~kind (fun clock ->
    let at = Eio.Time.now clock +. delay in
    match a.cooling_wake with
    | Some pending when pending.at <= at -> ()
    | previous ->
      let superseded, supersede = Eio.Promise.create () in
      let wake = { Actor.at; superseded; supersede } in
      a.cooling_wake <- Some wake;
      (* Physical identity names this private reservation, not a timestamp:
         a superseded fiber must never clear its replacement's wake. *)
      let clear_current () =
        match a.cooling_wake with
        | Some current when current == wake -> a.cooling_wake <- None; true
        | Some _ | None -> false
      in
      Option.iter (fun previous -> Eio.Promise.resolve previous.Actor.supersede ()) previous;
      fork_wake a ~kind ~on_failure:(fun () -> ignore (clear_current () : bool)) (fun () ->
        match Eio.Fiber.first
          (fun () -> Eio.Time.sleep_until clock wake.at; `Due)
          (fun () -> Eio.Promise.await wake.superseded; `Superseded)
        with
        | `Due ->
          if clear_current ()
          then Keeper_owner_handle.notify a.owner Keeper_owner_command.Observe_runtime_retry_waits
        | `Superseded -> ()))
;;

let schedule_transient_wake (a : Actor.t) =
  let kind = "transient" in
  with_clock a ~kind (fun clock ->
    fork_wake a ~kind ~on_failure:ignore (fun () ->
      Eio.Time.sleep clock transient_retry_wake_sec;
      (* fire-and-forget: the sleeper exists only to deliver the wake; if the owner has closed by then there is nothing to wake. *)
      Keeper_owner_handle.notify a.owner Keeper_owner_command.Wake_operation_drain))
;;

let rearm_cooling_wake (a : Actor.t) =
  match (Actor.inventory a).Keeper_operation_inventory.next_runtime_retry_wake with
  | None -> ()
  | Some not_before ->
    schedule_cooling_wake a
      ~delay:(Float.min (Env_config_keeper.KeeperKeepalive.sleep_chunk_sec ())
        (Float.max 0.0 (not_before -. a.now ())))
;;

(* While an availability fence is up, the Owner itself owns its recovery:
   the cooling-retry wake runs [Observe_runtime_retry_waits], which retries
   the fence first and publishes the lift. An integrity fence is not
   retried in process, and no fence needs no recovery. *)
let arm_store_recovery (a : Actor.t) =
  match a.operation_error with
  | Some (Actor.Operation_availability_failure _) ->
    schedule_cooling_wake a ~delay:store_recovery_retry_sec
  | Some (Actor.Operation_integrity_failure _) | None -> ()
;;

let arm_before_next_command a =
  arm_store_recovery a;
  if (Actor.inventory a).Keeper_operation_inventory.channel_observation_due
  then schedule_cooling_wake a ~delay:store_recovery_retry_sec
;;

let retry_cooling_observation (a : Actor.t) =
  (* The cached deadline may already have passed, or a failed projection
     may have lost it. A failed observation retains a positive retry wake
     without interpreting either condition as dispatch permission. A
     failure that left an availability fence up retries at the recovery
     cadence instead, since the next observation starts by retrying it. *)
  match a.operation_error with
  | Some (Actor.Operation_availability_failure _) -> arm_store_recovery a
  | Some (Actor.Operation_integrity_failure _) | None ->
    schedule_cooling_wake a ~delay:(Env_config_keeper.KeeperKeepalive.sleep_chunk_sec ())
;;

let retry_of (a : Actor.t) ~label operation_id =
  Store.read a ~label (fun store -> Keeper_chat_retry_wait.direct_runtime_retry store ~operation_id)
;;

(* What one look at every held wait found: the waits to keep, and those whose
   retry the store must replace first. *)
let collect_waits (a : Actor.t) ~now ~future waits =
  let open Result.Syntax in
  let module Admission = Keeper_receipt_wait_state_laws.Admission in
  let rec collect retained updates = function
    | [] -> Ok (retained, updates)
    | ((_, prior, None) as entry) :: rest when future prior ->
      collect (entry :: retained) updates rest
    | (operation_id, prior, proposed) :: rest ->
      (* After a lost acknowledgement, read before skipping a future
         deadline. Compare the whole record including scheduling time. *)
      let* current = retry_of a ~label:"read direct retry wait witness" operation_id in
      let chosen =
        match Admission.witness ( = ) prior.Actor.retry
            (Option.map (fun w -> w.Actor.retry) proposed) current with
        | Discard -> None
        | Prior -> Some prior
        | Replacement ->
          (match proposed with
           | Some next when Option.is_some next.Actor.retry.not_before -> Some next
           | Some _ | None -> None) in
      (match chosen with
       | None -> collect retained updates rest
       | Some witness ->
         let keep () = collect ((operation_id, witness, None) :: retained) updates rest in
         if future witness then keep ()
         else
           match witness.Actor.revalidate ~now ~observed:witness.retry with
           | Error detail ->
             Log.Keeper.warn "keeper_owner: retry wait revalidation failed keeper=%s error=%s"
               (Actor.keeper_name a) detail;
             keep ()
           | Ok Keeper_owner_command.Keep_retry_wait -> keep ()
           | Ok (Keeper_owner_command.Update_retry_wait {replacement; next_wait}) ->
             let next = {Actor.retry=replacement; revalidate=next_wait} in
             collect retained ((operation_id, witness, next) :: updates) rest)
  in
  collect [] [] waits
;;

(* Whether a wait was released or moved. With [claim_at], a wait whose deadline
   is later than that instant is left alone. *)
let revalidate ?claim_at (a : Actor.t) =
  let open Result.Syntax in
  let now = match claim_at with Some at -> at | None -> a.now () in
  let future witness =
    match claim_at, witness.Actor.retry.not_before with
    | Some _, Some deadline -> deadline > now
    | Some _, None | None, (Some _ | None) -> false in
  let* retained, updates = collect_waits a ~now ~future a.retry_waits in
  match updates with
  | [] -> a.retry_waits <- List.rev retained; Ok false
  | _ :: _ ->
    (* The store orders all releases together with due input restarts.
       Only keep one old/new pair per operation on an uncertain commit. *)
    match Store.write a ~label:"update direct retry dependency waits"
      (fun store -> Keeper_chat_retry_wait.update_direct_runtime_retry_waits
        store ~now
        (List.map (fun (id, old, next) -> id, old.Actor.retry, next.Actor.retry) updates)) with
    | Error error ->
      a.retry_waits <- List.fold_left (fun acc (id, old, next) ->
        (id, old, Some next) :: acc) (List.rev retained) updates;
      Error error
    | Ok changed ->
      let moved id = List.exists (Operation_id.equal id) changed in
      a.retry_waits <- List.fold_left (fun acc (id, _, next) ->
        if moved id && Option.is_some next.Actor.retry.not_before
        then (id, next, None) :: acc else acc) (List.rev retained) updates;
      Ok (changed <> [])
;;

let queue_cutoff (a : Actor.t) =
  let open Result.Syntax in
  let* () = Store.recover a in
  let now = a.now () in
  let* changed = revalidate ~claim_at:now a in
  if changed then rearm_cooling_wake a;
  Ok now
;;

let defer (a : Actor.t) ~operation_id ~execution_digest ~continuation ~retry_wait =
  let response = Store.write a ~label:"defer direct runtime continuation" (fun store ->
    Keeper_chat_retry_wait.defer_direct_runtime_retry store ~now:(a.now ())
      ~operation_id ~execution_digest ~continuation) in
  (match response, retry_wait with
   | Ok _, Some revalidate ->
     (* An idempotent defer may retain an older timestamp. Only bind
        a witness when this exact durable continuation was installed. *)
     (match retry_of a ~label:"bind direct retry wait witness" operation_id with
      | Ok (Some current) when current = continuation ->
        a.retry_waits <- (operation_id, {Actor.retry=continuation; revalidate}, None) ::
          List.filter (fun (id, _, _) -> not (Operation_id.equal id operation_id)) a.retry_waits
      | Ok (Some _) | Ok None | Error _ -> ())
   | Ok _, None | Error _, (Some _ | None) -> ());
  (* A defer with no [not_before] is immediately claimable, and
     without this wake it waits for the next ambient event — the
     minutes-long stall this sleeper exists to remove. The cooling
     re-arm below only covers [not_before] in the future, so an
     immediate retry needs its own fuse. *)
  (match response with
   | Ok _ when continuation.Keeper_semantic_execution.not_before = None -> schedule_transient_wake a
   | Ok _ | Error _ -> ());
  rearm_cooling_wake a;
  response
;;

let defer_input_restart (a : Actor.t) ~operation_id ~execution_digest ~restart =
  let response = Store.write a ~label:"defer direct input restart" (fun store ->
    Keeper_chat_retry_wait.defer_direct_input_restart store ~now:(a.now ())
      ~operation_id ~execution_digest ~restart) in
  (* The restart is claimable only from its earliest start. The wake
     that offers it again rides the same projection a cooling retry
     does, so a restart before that time also finds it. *)
  rearm_cooling_wake a;
  response
;;

let observe (a : Actor.t) ~answer =
  let response =
    let open Result.Syntax in
    let* () = Store.recover a in
    revalidate a in
  answer (Result.map ignore response);
  match response with
  | Error _ -> retry_cooling_observation a
  | Ok changed ->
    let inventory = Actor.inventory a in
    let due = match inventory.Keeper_operation_inventory.next_runtime_retry_wake with
      | Some deadline -> deadline <= a.now ()
      | None -> false in
    (* Recovery can publish an already-claimable retry and remove its
       expired deadline from the next-wake projection. Drain inline
       instead of sending [Wake_operation_drain], which
       blocks inside this sole consumer loop under [Eio.Cancel.protect]
       if the bounded mailbox is full. *)
    if Keeper_fork_laws.retry_observation inventory.channel_observation_due due changed
        inventory.has_claimable_queued then (
      let refresh = Store.refresh_readiness a in
      Keeper_owner_slot.start_next_turn a;
      match refresh with
      | Ok () -> rearm_cooling_wake a
      | Error _ -> retry_cooling_observation a)
    else rearm_cooling_wake a
;;

(* Retry deadlines change readiness without a store mutation. Publish
   before attempting a claim, even while an autonomous turn owns the
   slot, so its next safe boundary can see the ready successor. *)
let wake_drain (a : Actor.t) ~answer =
  let response =
    let open Result.Syntax in
    let* () = Store.recover a in
    let* (_ : bool) = revalidate a in
    Store.refresh_readiness a
  in
  answer response;
  Keeper_owner_slot.start_next_turn a;
  (* The wake that just fired may have been the earliest of several
     cooling retries; arm the next one only after a fresh projection.
     A failed refresh must not re-arm an expired cached deadline. *)
  match response with
  | Ok () -> rearm_cooling_wake a
  | Error _ -> retry_cooling_observation a
;;
