(** Turn-scoped agent-core event-bus state for [Keeper_unified_turn].

    Concurrency model: each keeper turn creates one [t]. The event-bus subscriber
    ([Runtime_event_bus]) pushes events from the in-process agent-core domain,
    which runs on its own Eio domain/fiber. The turn executes on a different
    domain/fiber. Therefore reads and writes of shared state ([state],
    [drain_cancel]) can interleave across domains, justifying [Atomic.t] + CAS
    rather than a simple [ref]. *)

type event_bus_state =
  { summary : Keeper_turn_runtime_budget.turn_event_bus_summary
  ; tracker : Keeper_unified_turn_types.turn_tool_event_tracker
  ; pending_tool_count : int
  ; dropped : int
  }

(** Lifecycle state of the background drain fiber's cancellation handle.
    - [Inactive]: no background fiber has claimed the handle yet.
    - [Active cc]: a background fiber is running and can be cancelled via [cc].
    - [Closed]: [unsubscribe] has been called; no new background fiber may
      start and any active one must stop.

    The variant is stored under an [Atomic.t] and updated with CAS so that
    [unsubscribe] cannot miss a handle that is about to be installed by a
    freshly-forked fiber (the set-after-exchange race). *)
type drain_cancel_state =
  | Inactive
  | Active of Eio.Cancel.t
  | Closed

type event_bus_subscription =
  | No_event_bus
  | Subscribed of
      { event_bus : Agent_core.Event_bus.t
      ; event_bus_sub : Runtime_event_bus.handle
      }

type t =
  { keeper_name : string
  ; turn_id : int
  ; event_bus_subscription : event_bus_subscription Atomic.t
  ; drain_cancel : drain_cancel_state Atomic.t
  ; drain_mutex : Cross_context_mutex.t
  ; background_done : unit Eio.Promise.t option Atomic.t
  ; state : event_bus_state Atomic.t
  ; on_pending_count_change : int -> unit
  }

let create ?event_bus ?(on_pending_count_change = fun _ -> ()) ~keeper_name ~scope () =
  let event_bus =
    match event_bus with
    | Some _ as bus -> bus
    | None -> Event_bus_slots.get_keeper ()
  in
  let event_bus_subscription =
    match event_bus with
    | Some event_bus ->
      Subscribed
        { event_bus
        ; event_bus_sub =
            Runtime_event_bus.subscribe
              ~capacity:256
              ~overflow:Agent_core.Event_bus.Drop_oldest
              ~purpose:"keeper_turn"
              ~filter:(Agent_core.Event_bus.filter_all
                [Agent_core.Event_bus.filter_agent keeper_name; Keeper_turn_scope.filter scope])
              event_bus
        }
    | None -> No_event_bus
  in
  { keeper_name
  ; turn_id = Keeper_turn_scope.turn_id scope
  ; event_bus_subscription = Atomic.make event_bus_subscription
  ; drain_cancel = Atomic.make Inactive
  ; drain_mutex = Cross_context_mutex.create ()
  ; background_done = Atomic.make None
  ; state =
      Atomic.make
        { summary = Keeper_turn_runtime_budget.empty_turn_event_bus_summary
        ; tracker = Keeper_unified_turn_types.create_turn_tool_event_tracker ()
        ; pending_tool_count = 0
        ; dropped = 0
        }
  ; on_pending_count_change
  }
;;

let publishing_bus t =
  match Atomic.get t.event_bus_subscription with
  | No_event_bus -> None
  | Subscribed { event_bus; _ } -> Some event_bus
;;

module Tool_bus = Turn_fsm_laws.ToolBus

type fsm_transition = Tool_bus.edge =
  | Enter_awaiting
  | Leave_awaiting

(* The tracker and aggregate must consume the same ordered stream. A
   completion without a matching invocation cannot release a different
   tool's wait, including when overflow leaves only a suffix. *)
let track ~keeper_name tracker count events =
  let tracker, count, edges =
    List.fold_left (fun (tracker, count, edges) event ->
      let tracker, forwarded =
        Keeper_unified_turn_types.record_turn_tool_event ~keeper_name tracker event in
      match forwarded with
      | None -> tracker, count, edges
      | Some message ->
        let count, edge = Tool_bus.advance count message in
        tracker, count, (match edge with None -> edges | Some next -> next :: edges))
      (tracker, count, []) events
  in
  tracker, count, List.rev edges
;;

let emit_fsm_transition ~keeper_name ~turn_id ~pending_count transition =
  let attempt ~from_state ~to_state =
    match
      Keeper_turn_fsm.assert_transition_allowed ~from_state ~to_state ()
    with
    | Ok _ ->
      Keeper_turn_fsm.emit_transition
        ~keeper_name
        ~turn_id
        ~prev:from_state
        to_state
    | Error violation ->
      (* The FSM is a separate channel from the event-bus counter, so a
         transition that the counter thinks should happen can be rejected by
         the FSM when another drainer has already moved the FSM. We do not
         silently ignore the drop: log the reason and bump a telemetry counter
         so operators can detect count/FSM skew. *)
      Log.Keeper.debug
        "%s: event-bus FSM transition dropped: %s -> %s (reason=%s; pending_count=%d)"
        keeper_name
        (Keeper_turn_fsm.any_state_symbol violation.from_state)
        (Keeper_turn_fsm.any_state_symbol violation.to_state)
        Keeper_turn_fsm.transition_violation_reason
        pending_count;
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string EventBusDrain)
        ~labels:[ "site", "emit"; "outcome", "fsm_drop" ]
        ()
  in
  match transition with
  | Enter_awaiting ->
    attempt
      ~from_state:Keeper_turn_fsm.Streaming
      ~to_state:Keeper_turn_fsm.Awaiting_tool_result
  | Leave_awaiting ->
    attempt
      ~from_state:Keeper_turn_fsm.Awaiting_tool_result
      ~to_state:Keeper_turn_fsm.Streaming
;;

let drain_batch ~site ~closing t =
  (* Serialize dequeue and state-fold under [Cross_context_mutex.with_durable_lock].
     This is Eio-safe across [Runtime_event_bus.drain]'s internal mutex yield,
     works from non-Eio domains/tests, and defers Eio cancellation until the
     popped events are folded into [t.state] so concurrent drainers cannot
     reorder [ToolCompleted] ahead of [ToolCalled] or drop dequeued events. *)
  let new_summary, count_changed =
    Cross_context_mutex.with_durable_lock t.drain_mutex (fun () ->
      let { Runtime_event_bus.events; overflow_loss } =
        match Atomic.get t.event_bus_subscription with
        | No_event_bus -> { events = []; overflow_loss = Runtime_event_bus.Nothing_dropped }
        | Subscribed { event_bus; event_bus_sub } ->
          if closing then (
            let batch =
              Runtime_event_bus.unsubscribe_and_drain_reporting_drops event_bus event_bus_sub in
            Atomic.set t.event_bus_subscription No_event_bus;
            batch)
          else Runtime_event_bus.drain_reporting_drops event_bus_sub
      in
      let outcome = if events = [] then "empty" else "drained" in
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string EventBusDrain)
        ~labels:[ "site", site; "outcome", outcome ]
        ();
      let old = Atomic.get t.state in
      let new_tracker, new_pending_tool_count, transitions =
        track ~keeper_name:t.keeper_name old.tracker old.pending_tool_count events in
      let dropped = match overflow_loss with
        | Runtime_event_bus.Nothing_dropped -> old.dropped
        | Runtime_event_bus.Dropped count -> old.dropped + count in
      let new_summary =
        Keeper_turn_runtime_budget.merge_turn_event_bus_summary
          old.summary
          (Keeper_turn_runtime_budget.summarize_turn_event_bus events)
      in
      let new_state =
        { summary = new_summary
        ; tracker = new_tracker
        ; pending_tool_count = new_pending_tool_count
        ; dropped
        }
      in
      Atomic.set t.state new_state;
      List.iter
        (emit_fsm_transition
           ~keeper_name:t.keeper_name
           ~turn_id:t.turn_id
           ~pending_count:new_state.pending_tool_count)
        transitions;
      new_summary, old.pending_tool_count <> new_state.pending_tool_count)
  in
  (* Mirror the in-flight count to the registry outside [t.drain_mutex] so lock
     order stays strictly separate from [Keeper_registry]'s own mutex, reading
     the latest authoritative count. *)
  if count_changed then t.on_pending_count_change (Atomic.get t.state).pending_tool_count;
  new_summary
;;

let drain ?(site = "unspecified") t = drain_batch ~site ~closing:false t
let coverage t =
  let state = Atomic.get t.state in
  Tool_bus.{ pending_calls = state.pending_tool_count
           ; dropped_events = state.dropped
           ; orphan_return = Option.is_some
               (Keeper_unified_turn_types.turn_tool_event_integrity_error state.tracker) }
;;

(* Keep the recursion outside the cycle's exception handler. Calling [loop]
   from inside [try ... with] retains one handler frame per poll and is not a
   tail call, so a long-lived turn grows without bound until GC dominates the
   server. The compiler-enforced [@tailcall] annotation prevents this call
   from moving back under a handler frame. *)
let rec run_background_drain_loop run_cycle =
  if run_cycle () then
    (run_background_drain_loop [@tailcall]) run_cycle
;;

let integrity_error t =
  (Atomic.get t.state).tracker
  |> Keeper_unified_turn_types.turn_tool_event_integrity_error
;;

let tool_completed_count t =
  (Atomic.get t.state).tracker
  |> Keeper_unified_turn_types.turn_tool_completed_count
;;

let pending_tool_count t = (Atomic.get t.state).pending_tool_count

let start_background_drain ~clock t =
  match Atomic.get t.event_bus_subscription, Eio_context.get_switch_opt () with
  | Subscribed _, Some sw when Option.is_none (Eio.Switch.get_error sw) ->
    (match Atomic.get t.drain_cancel with
     | Closed | Active _ -> ()
     | Inactive ->
       let done_p, done_r = Eio.Promise.create () in
       (* Cleanup must compare the same option object installed by this start. *)
       let completion = Some done_p in
       if Atomic.compare_and_set t.background_done None completion
       then (
         let started = Atomic.make false in
         try
           Eio.Fiber.fork ~sw (fun () ->
             Atomic.set started true;
             Fun.protect
               ~finally:(fun () -> ignore (Eio.Promise.try_resolve done_r ()))
               (fun () ->
                 Eio.Cancel.sub (fun cc ->
                   match Atomic.compare_and_set t.drain_cancel Inactive (Active cc) with
                   | true ->
                     let run_cycle () =
                       try
                         let _summary = drain ~site:"background_poll" t in
                         Eio.Time.sleep
                           clock
                           (Keeper_turn_helpers.turn_event_bus_drain_interval_sec ());
                         true
                       with
                       | Eio.Cancel.Cancelled _ ->
                         (* [unsubscribe] cancels this background worker as normal teardown. *)
                         false
                       | exn ->
                         Log.Keeper.warn
                           "%s: keeper_turn event-bus drain failed: %s"
                           t.keeper_name
                           (Printexc.to_string exn);
                         Otel_metric_store.inc_counter
                           Keeper_metrics.(to_string EventBusDrain)
                           ~labels:
                             [ ( "site"
                               , Keeper_event_bus_drain_site.(to_label Background_poll) )
                             ; "outcome", "exception"
                             ]
                           ();
                         (try
                            Eio.Time.sleep
                              clock
                              (Keeper_turn_helpers.turn_event_bus_drain_interval_sec ());
                            true
                          with
                          | Eio.Cancel.Cancelled _ -> false)
                     in
                     run_background_drain_loop run_cycle
                   | false ->
                     (* [unsubscribe] has already closed the bus, or another fiber has
                        already claimed the active drainer role. Either way this fiber
                        must not install [cc] or start polling. *)
                     ())));
           (* In Eio, [Fiber.fork ~sw] silently drops the closure when [sw]
              turned off concurrently. Resolve [done_r] so [unsubscribe]'s
              [Cancel.protect (Promise.await done_p)] never deadlocks. *)
           if (not (Atomic.get started)) && Option.is_some (Eio.Switch.get_error sw)
           then (
             ignore (Atomic.compare_and_set t.background_done completion None);
             ignore (Eio.Promise.try_resolve done_r ()))
         with
         | exn ->
           ignore (Atomic.compare_and_set t.background_done completion None);
           ignore (Eio.Promise.try_resolve done_r ());
           raise exn))
  | (Subscribed _, (Some _ | None)) | (No_event_bus, _) -> ()
;;

(* Atomically claim the [Closed] state and hand back any background drain
   handle the caller must cancel. [Atomic.exchange] takes no [seen] argument,
   so unlike a [compare_and_set] retry loop it cannot spin: the previous value
   is taken in a single step. The earlier loop compared against a freshly
   reconstructed [Active cc], which is never PHYSICALLY equal to the stored box
   (OCaml [Atomic.compare_and_set] uses [==]), so on [Active] the CAS failed
   forever and the loop busy-spun at 100% CPU, starving the Eio scheduler
   (server-wide hang — regression from #21447). Cancellation is left to the
   caller, keeping this a pure state transition (testable without a live
   cancel context). *)
let take_drain_cancel t : Eio.Cancel.t option =
  match Atomic.exchange t.drain_cancel Closed with
  | Closed | Inactive -> None
  | Active cc -> Some cc
;;

let unsubscribe ?stop t =
  (match take_drain_cancel t with
   | None -> ()
   | Some cc -> (
     try Eio.Cancel.cancel cc (Failure "event_bus_unsubscribed") with
     | Eio.Cancel.Cancelled _ -> ()
     | Invalid_argument msg ->
       Log.Keeper.debug
         "%s: event bus drain cancel ignored after context finish: %s"
         t.keeper_name
         msg));
  (match Atomic.exchange t.background_done None with
   | None -> ()
   | Some done_p ->
     Eio.Cancel.protect (fun () -> Eio.Promise.await done_p));
  (* The subscription closes under the producer's delivery lock. A
     producer finishing concurrently cannot publish into a discarded
     tail between a last poll and the close. *)
  ignore (drain_batch ~site:"unsubscribe_final" ~closing:true t);
  (* No worker can now advance the tool state. In particular a completion
     still queued at cancellation precedes the terminal audit row. *)
  Option.iter
    (Keeper_turn_fsm.emit_stop ~keeper_name:t.keeper_name ~turn_id:t.turn_id
       ~pending:(pending_tool_count t))
    stop
;;

module For_testing = struct
  type nonrec fsm_transition = fsm_transition = Enter_awaiting | Leave_awaiting

  type nonrec event_bus_state = event_bus_state =
    { summary : Keeper_turn_runtime_budget.turn_event_bus_summary
    ; tracker : Keeper_unified_turn_types.turn_tool_event_tracker
    ; pending_tool_count : int
    ; dropped : int
    }

  type nonrec drain_cancel_state = drain_cancel_state =
    | Inactive
    | Active of Eio.Cancel.t
    | Closed

  let record_fsm_tool_transitions ~keeper_name events =
    let initial = Keeper_unified_turn_types.create_turn_tool_event_tracker () in
    let _, count, transitions = track ~keeper_name initial 0 events in
    count, transitions
  ;;

  (** Test-only read accessor. *)
  let get_state t = Atomic.get t.state

  (** Test-only read accessor. *)
  let get_drain_cancel t = Atomic.get t.drain_cancel

  (** Test-only write accessor. No production caller; exposed only so unit
      tests can inject or reset the cancel lifecycle state. *)
  let set_drain_cancel t v = Atomic.set t.drain_cancel v

  (** Test-only write accessor. No production caller; exposed only so unit
      tests can exercise the take-and-close race path used by [unsubscribe]. *)
  let exchange_drain_cancel t v = Atomic.exchange t.drain_cancel v

  (** The exact take-and-close step [unsubscribe] runs: claims [Closed] and
      returns the displaced background drain handle (if any). Exposed so a
      unit test can assert it terminates and is idempotent on [Active]. *)
  let take_drain_cancel = take_drain_cancel
end
