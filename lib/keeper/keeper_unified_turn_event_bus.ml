(** Turn-scoped agent-core event-bus state for [Keeper_unified_turn].

    Concurrency model: each keeper turn creates one [t]. The event-bus subscriber
    ([Runtime_event_bus]) pushes events from the in-process agent-core domain,
    which runs on its own Eio domain/fiber. The turn executes on a different
    domain/fiber. Therefore reads and writes of shared state ([state]) can
    interleave across domains, justifying [Atomic.t] rather than a simple
    [ref]. *)

type event_bus_state =
  { summary : Keeper_turn_runtime_budget.turn_event_bus_summary
  ; tracker : Keeper_unified_turn_types.turn_tool_event_tracker
  ; pending_tool_count : int
  ; dropped : int
  }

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
  ; drain_mutex : Cross_context_mutex.t
  ; reader : (unit, exn) result Eio.Promise.t option Atomic.t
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
  ; drain_mutex = Cross_context_mutex.create ()
  ; reader = Atomic.make None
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

let integrity_error t =
  (Atomic.get t.state).tracker
  |> Keeper_unified_turn_types.turn_tool_event_integrity_error
;;

let tool_completed_count t =
  (Atomic.get t.state).tracker
  |> Keeper_unified_turn_types.turn_tool_completed_count
;;

let pending_tool_count t = (Atomic.get t.state).pending_tool_count

(* The wait takes nothing from the queue. A batch taken before [drain_mutex]
   could be folded after a later one that another [drain] took meanwhile. *)
let rec read_until_closed t event_bus_sub =
  match Runtime_event_bus.await_available event_bus_sub with
  | Agent_core.Event_bus.Closed -> ()
  | Agent_core.Event_bus.Available ->
    (match drain ~site:Keeper_event_bus_drain_site.(to_label Background) t with
     | (_ : Keeper_turn_runtime_budget.turn_event_bus_summary) -> ()
     | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
     | exception exn ->
       Log.Keeper.warn
         "%s: keeper_turn event-bus drain failed: %s"
         t.keeper_name
         (Printexc.to_string exn);
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string EventBusDrain)
         ~labels:
           [ "site", Keeper_event_bus_drain_site.(to_label Background)
           ; "outcome", "exception"
           ]
         ());
    read_until_closed t event_bus_sub
;;

let start_background_drain t =
  match
    ( Atomic.get t.event_bus_subscription
    , Eio_context.get_fork_switch_opt ()
    , Atomic.get t.reader )
  with
  | Subscribed { event_bus_sub; _ }, Some sw, None ->
    (* [fork_promise] resolves even when [sw] turns off before the fiber
       runs, so [unsubscribe] can always wait for it. *)
    Atomic.set
      t.reader
      (Some (Eio.Fiber.fork_promise ~sw (fun () -> read_until_closed t event_bus_sub)))
  | Subscribed _, Some _, Some _ | Subscribed _, None, _ | No_event_bus, _, _ -> ()
;;

let unsubscribe ?stop t =
  (* The subscription closes under the producer's delivery lock. A producer
     finishing concurrently cannot publish into a discarded tail between a
     last read and the close. Closing also wakes the reader and ends it. *)
  ignore (drain_batch ~site:"unsubscribe_final" ~closing:true t);
  (match Atomic.exchange t.reader None with
   | None -> ()
   | Some reader ->
     (match Eio.Cancel.protect (fun () -> Eio.Promise.await reader) with
      | Ok () | Error (Eio.Cancel.Cancelled _) -> ()
      | Error exn ->
        Log.Keeper.warn
          "%s: keeper_turn event-bus reader stopped early: %s"
          t.keeper_name
          (Printexc.to_string exn)));
  (* No reader can now advance the tool state. In particular a completion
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

  let record_fsm_tool_transitions ~keeper_name events =
    let initial = Keeper_unified_turn_types.create_turn_tool_event_tracker () in
    let _, count, transitions = track ~keeper_name initial 0 events in
    count, transitions
  ;;

  (** Test-only read accessor. *)
  let get_state t = Atomic.get t.state
end
