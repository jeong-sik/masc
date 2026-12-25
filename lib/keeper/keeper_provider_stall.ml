(** A reading of the keeper's live in-turn progress signal (#28417).

    Mirrors the two fields of [Keeper_registry_types.turn_observation] the
    stall decision needs. Kept as its own record so this module does not
    depend on [Keeper_registry]: the caller supplies the reading, this module
    decides. *)
type provider_progress_sample =
  { last_progress_at : float
        (** Unix timestamp of the most recent in-turn progress signal
            (registry transitions, Agent Core streaming events, completed
            tool calls). *)
  ; active_tool_count : int
        (** Tools issued but not yet completed. A tool that runs for minutes
            refreshes no progress signal while it runs, so a non-zero count
            means "working", not "stalled" -- the exclusion
            [Keeper_registry_types]' [active_tool_count] doc comment has
            described since RFC-0197 without any code ever reading it. *)
  ; awaiting_approval : bool
        (** Whether a tool call from this keeper is parked waiting for an
            operator to answer.

            A held call refreshes no progress signal and is not counted in
            [active_tool_count]: the approval gate runs at [pre_tool_use],
            and [ToolCalled] -- what raises that count -- is published inside
            [execute_admitted], which the gate runs before. So a keeper
            waiting on a person looked exactly like a provider that had
            stopped answering, and with a deadline configured under the
            180s approval bound the watchdog cancelled the attempt and
            reported "provider call made no progress". The provider had
            answered; nobody had. *)
  }

(* #28417: how often the stall watchdog samples the progress signal while a
   provider attempt runs. Small enough that the reported stall time stays
   close to the configured threshold, large enough that a fleet of keepers
   does not poll the registry continuously. Detection therefore lands in
   [threshold_sec, threshold_sec + progress_poll_interval_sec). *)
let progress_poll_interval_sec = 15.0

let attempt_stalled ~now ~threshold_sec ~attempt_started_at ~permit_wait ~sample =
  let judge ~attempt_started_at ~sample =
    match sample with
    | Some { last_progress_at; active_tool_count; awaiting_approval } ->
    (* A tool call that runs for minutes refreshes no progress signal while
       it runs, so tools in flight are work, not a stall. The 2026-08-12
       live attempt spent 120s inside one [Execute] and was healthy.

       A call held at the approval gate is the same shape and not the same
       fact: it is not the provider that has gone quiet, it is a person who
       has not answered yet. Cancelling the attempt there loses a turn the
       provider completed and files the loss against the provider. The wait
       has its own bound -- [Keeper_tool_approval_registry.await] races the
       answer against [timeout_sec] and settles either way -- so exempting it
       here does not leave anything unbounded. *)
    (not awaiting_approval)
    && active_tool_count = 0
    && now -. last_progress_at > threshold_sec
    | None ->
      (* Probe absent, or the keeper has no live turn observation to read.
         Falling back to elapsed time reproduces the pre-#28417 ceiling: losing
         the progress signal must not silently disable enforcement and leave a
         wedged attempt running unbounded. *)
      now -. attempt_started_at > threshold_sec
  in
  (* A wait for the binding's admission permit is queueing, not the provider
     gone quiet, and the only waits that write the cell are the bounded ones
     (Agent Core writes it for no other), so the admission bound ends it and
     nothing here needs to. Standing down for it leaves nothing unbounded,
     and the record then says [Queue] instead of racing the admission bound
     with a coarser clock. The wait's end is the instant the attempt's own
     budgets start from -- a stream granted late runs under its first-event
     budget from the grant -- so the watchdog counts from that instant too,
     as it counts from a lease's resumption, not from before the wait. *)
  match permit_wait with
  | Llm_provider.Provider_admission.Waiting_for_permit -> false
  | Llm_provider.Provider_admission.Before_any_wait -> judge ~attempt_started_at ~sample
  | Llm_provider.Provider_admission.Wait_settled_at settled_at ->
    judge
      ~attempt_started_at:(max settled_at attempt_started_at)
      ~sample:
        (Option.map
           (fun sample -> { sample with last_progress_at = max settled_at sample.last_progress_at })
           sample)
;;

type provider_lease_phase =
  | Provider_active_since of float
  | Provider_yielded

let observe_provider_lease ~now ~on_yield ~on_resume =
  let phase = Atomic.make (Provider_active_since (now ())) in
  let yield () =
    Atomic.set phase Provider_yielded;
    Option.iter (fun notify -> notify ()) on_yield
  in
  let resume () =
    Option.iter (fun notify -> notify ()) on_resume;
    Atomic.set phase (Provider_active_since (now ()))
  in
  phase, yield, resume
;;

let provider_lease_stalled ~lease_phase ~now ~threshold_sec ~attempt_started_at
    ~permit_wait ~sample =
  match lease_phase with
  | Provider_yielded -> false
  | Provider_active_since resumed_at ->
    let sample = Option.map (fun sample ->
      { sample with last_progress_at = max resumed_at sample.last_progress_at }) sample in
    attempt_stalled ~now ~threshold_sec
      ~attempt_started_at:(max resumed_at attempt_started_at) ~permit_wait ~sample
;;

(* Blocks until the attempt has gone [threshold_sec] without a progress signal
   (#28417). [probe] does not raise: its owner turns a failed registry read into
   [None], and the verdict then falls back to elapsed time instead of cancelling
   the attempt it watches. *)
let rec await_attempt_stall ~clock ~threshold_sec ~attempt_started_at ~probe ~lease_phase
    ~permit_wait =
  Eio.Time.sleep clock progress_poll_interval_sec;
  let sample = probe () in
  (* [Time_compat.now], not [Eio.Time.now clock]: the value this is subtracted
     from ([turn_observation.last_progress_at]) is stamped by
     [Keeper_registry_setup.stamp_turn_progress] with [Time_compat.now], and a
     difference between two clocks is only meaningful when both readings come
     from the same one. [clock] is used for sleeping, not for dating. *)
  if
    not
      (provider_lease_stalled
         ~lease_phase:(Atomic.get lease_phase)
         ~now:(Time_compat.now ())
         ~threshold_sec
         ~attempt_started_at
         ~permit_wait:(Atomic.get permit_wait)
         ~sample)
  then
    await_attempt_stall ~clock ~threshold_sec ~attempt_started_at ~probe ~lease_phase
      ~permit_wait
;;

type 'a watched =
  | Finished of 'a
  | Stalled of { at : float }

let run_unless_stalled ~clock ~threshold_sec ~probe ~lease_phase ~permit_wait run =
  let attempt_started_at = Time_compat.now () in
  let attempt () = Finished (run ()) in
  let watchdog () =
    await_attempt_stall ~clock ~threshold_sec ~attempt_started_at ~probe ~lease_phase
      ~permit_wait;
    Stalled { at = Unix.gettimeofday () }
  in
  (* An answer that arrives in the scheduler pass that also finds the stall is
     still the answer. *)
  let combine a b =
    match a, b with
    | Finished _, (Finished _ | Stalled _) -> a
    | Stalled _, Finished _ -> b
    | Stalled _, Stalled _ -> a
  in
  Eio.Fiber.first ~combine attempt watchdog
;;
