(** Regression tests for [Keeper_unified_turn_event_bus] concurrency fixes
    (S1–S3): pending-tool count and drain-cancel handle must stay consistent
    with the Atomic event-bus state. *)

open Alcotest

let () = Mirage_crypto_rng_unix.use_default ()

module EB = Masc.Keeper_unified_turn_event_bus
module Scope = Masc.Keeper_turn_scope

let dummy_event payload =
  { Agent_core.Event_bus.meta =
      Agent_core.Event_bus.mk_envelope
        ~event_id:"event"
        ~correlation_id:"c"
        ~run_id:"r"
        ()
  ; payload
  }
;;

module Contract = Agent_core.Tool_contract

let invocation ?(run_id = "run") ?(journal = true) id =
  let make = if journal then
    let occurrence = Contract.Occurrence.of_strings ~run_id ~node_id:id |> Result.get_ok in
    Contract.Invocation.of_occurrence occurrence
  else Contract.Invocation.create in
  make ~tool_use_id:"same-use" ~turn:0 ~completion:Contract.Continue_after_success
    ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1; execution_mode = Contract.Serial }
;;

let tool_called ?inv name =
  let invocation = match inv with None -> invocation name | Some i -> i in
  dummy_event (Agent_core.Event_bus.ToolCalled
    { invocation; agent_name = "a"; tool_name = name; input = `Null })
;;

let tool_completed ?inv ?(success = true) name =
  let invocation = match inv with None -> invocation name | Some i -> i in
  let output : Llm_provider.Types.tool_result =
    if success then Ok { content = "done"; content_blocks = None; _meta = None }
    else Error { message = "failed"; recoverable = false; error_class = None }
  in
  dummy_event (Agent_core.Event_bus.ToolCompleted
    { invocation; agent_name = "a"; tool_name = name; output })
;;

let test_correlate_call mode () =
  Eio_main.run @@ fun _ ->
  let path = Filename.temp_file "keeper-match-fsm-" ".jsonl" in
  let key = "MASC_KEEPER_TRANSITION_LOG" in
  let previous = Sys.getenv_opt key in
  Unix.putenv key path;
  Fun.protect ~finally:(fun () ->
    (match previous with Some value -> Unix.putenv key value | None -> Unix.unsetenv key);
    Sys.remove path) @@ fun () ->
  let bus = Agent_core.Event_bus.create () in
  let scope = Scope.create ~keeper_turn_id:111 ~keeper_name:"a" in
  let publish = Agent_core.Event_bus.publish (Scope.bus bus ~scope) in
  let counts = ref [] in
  let t = EB.create ~event_bus:bus ~keeper_name:"a" ~scope
      ~on_pending_count_change:(fun n ->
        counts := (n, Agent_core.Event_bus.subscriber_count bus) :: !counts) () in
  let journal = mode <> `Live in
  let first = invocation ~journal "A" in
  let other = match mode with
    | `Other_run -> invocation ~run_id:"other" "A"
    | `Live -> invocation ~journal:false "A"
    | `Same_name | `Overflow -> invocation "B" in
  publish (tool_called ~inv:first "lookup");
  ignore (EB.drain t);
  if mode = `Overflow then (
    publish (tool_completed ~inv:first "lookup");
    publish (tool_called ~inv:other "another"));
  publish (tool_completed ~inv:other (if mode = `Overflow then "another" else "lookup"));
  if mode = `Overflow then (
    for i = 1 to 127 do
      let name = Printf.sprintf "paired-%d" i in
      publish (tool_called name);
      publish (tool_completed name)
    done;
    publish (dummy_event (Agent_core.Event_bus.Custom ("tail", `Null))));
  ignore (EB.drain t);
  check int "only A is still in flight" 1 (EB.pending_tool_count t);
  check bool "orphan retained as evidence" true (Option.is_some (EB.integrity_error t));
  check int "all observed completions" (if mode = `Overflow then 128 else 1)
    (EB.tool_completed_count t);
  if mode = `Overflow then (
    EB.unsubscribe ~stop:Masc.Keeper_turn_fsm.Input_request t;
    check int "both crossed events were dropped" 2 (EB.coverage t).dropped_events;
    check int "stopped with A outstanding" 1 (EB.pending_tool_count t);
    let transition line =
      let json = Yojson.Safe.Util.member "turn_fsm_transition" (Yojson.Safe.from_string line) in
      match Masc.Keeper_transition_audit.turn_fsm_transition_of_json json with
      | Error e -> fail e
      | Ok row -> row.turn_fsm_prev_state,
          Masc.Keeper_transition_audit.fsm_action_to_string row.turn_fsm_action in
    check (list (pair string string)) "no synthetic return before input request"
      ["streaming", "StreamYieldsTool"; "awaiting_tool", "InputRequired"]
      (List.map transition (In_channel.with_open_text path In_channel.input_lines)))
  else (
    let matching = if journal then invocation "A" else first in
    publish (tool_completed ~success:false ~inv:matching "lookup");
    EB.unsubscribe t;
    check int "failed matching return releases the call" 0 (EB.pending_tool_count t);
    check (list (pair int int)) "final count published after closing delivery"
      [1,1; 0,0] (List.rev !counts))
;;

let test_record_fsm_tool_transitions_counts_and_transitions () =
  let open EB.For_testing in
  let count, transitions =
    record_fsm_tool_transitions ~keeper_name:"k" []
  in
  check int "empty events keep count" 0 count;
  check (list (of_pp (fun _ _ -> ()))) "empty events no transitions" [] transitions;
  let count, transitions =
    record_fsm_tool_transitions
      ~keeper_name:"k"
      [ tool_called "a"; tool_called "b"; tool_completed "a"; tool_completed "b" ]
  in
  check int "balanced calls keep count" 0 count;
  check
    int
    "balanced calls emit one enter and one leave"
    2
    (List.length transitions);
  let count, transitions =
    record_fsm_tool_transitions
      ~keeper_name:"k"
      [ tool_called "a"; tool_called "b"; tool_completed "a" ]
  in
  check int "one pending remains" 1 count;
  check
    int
    "enter awaiting emitted once"
    1
    (List.filter (function EB.For_testing.Enter_awaiting -> true | _ -> false) transitions
     |> List.length)
;;

let test_record_fsm_tool_transitions_is_pure () =
  let open EB.For_testing in
  let events = [ tool_called "a"; tool_completed "a" ] in
  let c1, _ = record_fsm_tool_transitions ~keeper_name:"k" events in
  let c2, _ = record_fsm_tool_transitions ~keeper_name:"k" events in
  check int "repeated call same count" c1 c2
;;

let test_drain_cancel_exchange () =
  let open EB.For_testing in
  let scope = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
  let t = EB.create ~keeper_name:"k" ~scope () in
  check
    bool
    "cancel starts Inactive"
    true
    (match get_drain_cancel t with Inactive -> true | _ -> false);
  set_drain_cancel t (Active (Obj.magic 42));
  check
    bool
    "cancel set"
    true
    (match get_drain_cancel t with Active _ -> true | _ -> false);
  let taken = exchange_drain_cancel t Inactive in
  check
    bool
    "exchange returned old Active"
    true
    (match taken with Active _ -> true | _ -> false);
  check
    bool
    "cancel cleared to Inactive"
    true
    (match get_drain_cancel t with Inactive -> true | _ -> false)
;;

let test_unsubscribe_closes_lifecycle_before_fiber_claims () =
  let open EB.For_testing in
  let scope = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
  let t = EB.create ~keeper_name:"k" ~scope () in
  (* Simulate [unsubscribe] running before a freshly-forked background fiber
     reaches [Atomic.compare_and_set]. The lifecycle must be [Closed] so the
     late fiber sees it and exits instead of leaking a polling loop. *)
  set_drain_cancel t Closed;
  check
    bool
    "lifecycle is Closed after unsubscribe"
    true
    (match get_drain_cancel t with Closed -> true | _ -> false);
  let attempt = exchange_drain_cancel t (Active (Obj.magic 42)) in
  check
    bool
    "late fiber exchange fails against Closed"
    true
    (match attempt with Closed -> true | _ -> false)
;;

let test_state_pending_count_integrity_under_concurrent_updates () =
  let open EB.For_testing in
  let scope = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
  let t = EB.create ~keeper_name:"k" ~scope () in
  let n = 100 in
  let domains =
    List.init 4 (fun _ ->
      Domain.spawn (fun () ->
        for _ = 1 to n do
          let _ =
            record_fsm_tool_transitions
              ~keeper_name:"k"
              [ tool_called "x"; tool_completed "x" ]
          in
          ()
        done))
  in
  List.iter Domain.join domains;
  let state = get_state t in
  check int "concurrent pure computation leaves count at zero" 0 state.pending_tool_count
;;

let test_keeper_event_bus_is_intentionally_process_wide () =
  let bus = Agent_core.Event_bus.create () in
  Event_bus_slots.set_keeper bus;
  let worker = Domain.spawn (fun () -> Event_bus_slots.get_keeper ()) in
  check
    (option pass)
    "event bus is intentionally process-wide and visible from another domain"
    (Some bus)
    (Domain.join worker)
;;

let test_turn_event_bus_uses_creation_bus_after_fallback_changes () =
  Eio_main.run @@ fun _env ->
  let captured_bus = Agent_core.Event_bus.create () in
  let later_bus = Agent_core.Event_bus.create () in
  Event_bus_slots.set_keeper captured_bus;
  let scope = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
  let t = EB.create ~keeper_name:"a" ~scope () in
  let unsubscribed = ref false in
  let unsubscribe_once () =
    if not !unsubscribed
    then (
      unsubscribed := true;
      EB.unsubscribe t)
  in
  Fun.protect
    ~finally:(fun () ->
      unsubscribe_once ();
      Event_bus_slots.set_keeper captured_bus)
    (fun () ->
       Event_bus_slots.set_keeper later_bus;
       let publisher = match EB.publishing_bus t with
         | Some publisher -> Scope.bus publisher ~scope
         | None -> fail "captured subscriber lost its publishing bus" in
       Agent_core.Event_bus.publish publisher (tool_called "captured");
       Agent_core.Event_bus.publish (Scope.bus later_bus ~scope) (tool_called "later");
       let summary = EB.drain ~site:"test_creation_bus" t in
       check int "captured bus only" 1 summary.event_count;
       check
         int
         "pending count from captured bus"
         1
         (EB.For_testing.get_state t).pending_tool_count;
       (* #29230: the terminal-path from-state reads this public accessor;
          it must mirror the authoritative value exactly. *)
       check
         int
         "public pending_tool_count mirrors the authoritative value"
         1
         (EB.pending_tool_count t);
       unsubscribe_once ();
       Agent_core.Event_bus.publish (Scope.bus captured_bus ~scope) (tool_called "after-unsubscribe");
       let summary_after_unsubscribe =
         EB.drain ~site:"test_after_unsubscribe" t
       in
       check
         int
         "captured subscription removed without new events"
         summary.event_count
         summary_after_unsubscribe.event_count)
;;

let test_turn_event_bus_prefers_injected_bus_over_fallback () =
  Eio_main.run @@ fun _env ->
  let injected_bus = Agent_core.Event_bus.create () in
  let fallback_bus = Agent_core.Event_bus.create () in
  Event_bus_slots.set_keeper fallback_bus;
  let scope = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
  let t = EB.create ~event_bus:injected_bus ~keeper_name:"a" ~scope () in
  Fun.protect
    ~finally:(fun () ->
      EB.unsubscribe t;
      Event_bus_slots.set_keeper fallback_bus)
    (fun () ->
       Agent_core.Event_bus.publish (Scope.bus fallback_bus ~scope) (tool_called "fallback");
       Agent_core.Event_bus.publish (Scope.bus injected_bus ~scope) (tool_called "injected");
       let summary = EB.drain ~site:"test_injected_bus" t in
       check int "injected bus only" 1 summary.event_count;
       check
         int
         "pending count from injected bus"
         1
         (EB.For_testing.get_state t).pending_tool_count)
;;

let test_take_drain_cancel_clears_active_without_spin () =
  let open EB.For_testing in
  let scope = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
  let t = EB.create ~keeper_name:"k" ~scope () in
  set_drain_cancel t (Active (Obj.magic 42));
  (* The previous [unsubscribe] reconstructed [Active cc] as the CAS [seen]
     value; physical inequality made the CAS fail forever and the close loop
     busy-spun at 100% CPU (server-wide hang, regression from #21447).
     [take_drain_cancel] uses [Atomic.exchange] — it takes the handle and
     closes the lifecycle in one step that cannot spin. *)
  check bool "take returns the displaced active handle" true
    (match take_drain_cancel t with Some _ -> true | None -> false);
  check bool "lifecycle is Closed after take" true
    (match get_drain_cancel t with Closed -> true | _ -> false);
  (* idempotent: a second take observes [Closed] and yields nothing. *)
  check bool "second take returns None" true
    (match take_drain_cancel t with None -> true | Some _ -> false);
  check bool "lifecycle stays Closed" true
    (match get_drain_cancel t with Closed -> true | _ -> false)
;;

let test_background_drain_continues_across_multiple_polls () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env
    ~net:env#net
    ~clock:env#clock
    ~mono_clock:env#mono_clock
    ~sw
  @@ fun () ->
  let bus = Agent_core.Event_bus.create () in
  Event_bus_slots.set_keeper bus;
  let scope = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
  let t = EB.create ~keeper_name:"a" ~scope () in
  let interval = Masc.Keeper_turn_helpers.turn_event_bus_drain_interval_sec () in
  let rec wait_for_event_count expected attempts =
    if (EB.For_testing.get_state t).summary.event_count >= expected
    then true
    else if attempts <= 0
    then false
    else (
      Eio.Time.sleep env#clock interval;
      wait_for_event_count expected (attempts - 1))
  in
  Fun.protect
    ~finally:(fun () ->
      match EB.For_testing.take_drain_cancel t with
      | None -> ()
      | Some cc -> Eio.Cancel.cancel cc (Failure "background_drain_test_done"))
    (fun () ->
       Agent_core.Event_bus.publish (Scope.bus bus ~scope) (tool_called "first");
       EB.start_background_drain ~clock:env#clock t;
       check bool "first event drained" true (wait_for_event_count 1 20);
       Agent_core.Event_bus.publish (Scope.bus bus ~scope) (tool_called "second");
       check bool "second event drained" true (wait_for_event_count 2 20);
       Agent_core.Event_bus.publish (Scope.bus bus ~scope) (tool_called "third");
       check bool "background drain keeps polling" true (wait_for_event_count 3 20))
;;

let test_execution_scope_isolates_queue_tracker_and_fsm () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-scope-fsm-" ".jsonl" in
  let previous = Sys.getenv_opt "MASC_KEEPER_TRANSITION_LOG" in
  Unix.putenv "MASC_KEEPER_TRANSITION_LOG" path;
  Fun.protect ~finally:(fun () ->
    (match previous with
     | Some value -> Unix.putenv "MASC_KEEPER_TRANSITION_LOG" value
     | None -> Unix.unsetenv "MASC_KEEPER_TRANSITION_LOG");
    Sys.remove path) (fun () ->
    let bus = Agent_core.Event_bus.create () in
    let scope_a = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
    let scope_b = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
    let published_a = Scope.bus bus ~scope:scope_a in
    let published_b = Scope.bus bus ~scope:scope_b in
    let a_counts = ref [] and b_counts = ref [] in
    let a = EB.create ~event_bus:bus ~keeper_name:"a" ~scope:scope_a
        ~on_pending_count_change:(fun count -> a_counts := count :: !a_counts) () in
    let b = EB.create ~event_bus:bus ~keeper_name:"a" ~scope:scope_b
        ~on_pending_count_change:(fun count -> b_counts := count :: !b_counts) () in
    let evidence () = In_channel.with_open_bin path In_channel.input_all in
    Fun.protect ~finally:(fun () -> EB.unsubscribe a; EB.unsubscribe b) (fun () ->
      Agent_core.Event_bus.publish published_b (tool_called "b-tool");
      ignore (EB.drain b);
      check int "B starts its own pending tool" 1 (EB.pending_tool_count b);
      let before = evidence () in
      check bool "actual B drain emitted FSM evidence" true (String.length before > 0);
      Agent_core.Event_bus.publish published_a (tool_called "a-tool");
      Agent_core.Event_bus.publish published_a (tool_completed "a-tool");
      Agent_core.Event_bus.publish bus (tool_completed "unscoped");
      (* A producer-owned foreign scope survives publishing via B's handle. *)
      let foreign = tool_completed "foreign" in
      let foreign_scope = match Agent_core.Caller_scope.of_string "foreign" with
        | Ok scope -> scope | Error message -> fail message in
      Agent_core.Event_bus.publish published_b
        { foreign with meta = { foreign.meta with caller_scope = Some foreign_scope } };
      Agent_core.Event_bus.publish published_b
        (dummy_event (Agent_core.Event_bus.ToolCalled
          { invocation = invocation "other-agent"; agent_name = "other"
          ; tool_name = "other-agent"; input = `Null }));
      let b_summary = EB.drain b in
      check int "A/foreign/unscoped input never enters B tracker" 1 b_summary.event_count;
      check int "late A completion cannot release B tool" 1 (EB.pending_tool_count b);
      check (list int) "B count callback is untouched" [1] !b_counts;
      check string "B drain emits no FSM evidence for A" before (evidence ());
      ignore (EB.drain a);
      check int "A drains its own pair" 1 (EB.tool_completed_count a);
      check int "A own pair settles" 0 (EB.pending_tool_count a);
      check bool "A pair has no integrity error" true (EB.integrity_error a = None);
      Agent_core.Event_bus.publish published_b (tool_completed "b-tool");
      (* Subscription capacity is 256; foreign traffic above that boundary
         must not evict the B completion already waiting in B's queue. *)
      for _ = 1 to 257 do
        Agent_core.Event_bus.publish published_a (tool_called "flood")
      done;
      ignore (EB.drain b);
      check int "foreign flood cannot evict B completion" 0 (EB.pending_tool_count b);
      check int "B records its own completion" 1 (EB.tool_completed_count b);
      check (list int) "B gets exactly own count changes" [0; 1] !b_counts;
      check bool "B tracker sees no foreign unmatched completion" true
        (EB.integrity_error b = None)))
;;

module F = Masc.Keeper_turn_fsm

let test_interruption_sources () =
  let operator = Masc.Keeper_registry_types.Operator_interrupt in
  let shutdown = Masc.Keeper_owner_signals.Stop_active_child in
  let multiple es =
    Eio.Exn.Multiple (List.map (fun e -> e, Printexc.get_callstack 1) es)
  in
  let typed expected e =
    match F.interruption e with
    | None -> fail "typed interrupt lost"
    | Some source ->
      let stopped () = fail "typed cause must not reread the registry" in
      check bool "typed reason" true (F.stop_of_interruption ~stopped source = expected)
  in
  List.iter (typed F.External)
    [ operator; Eio.Cancel.Cancelled operator; Fun.Finally_raised operator
    ; multiple [operator; Eio.Cancel.Cancelled operator] ];
  List.iter (typed F.Supervisor) [shutdown; Eio.Cancel.Cancelled shutdown];
  check bool "mixed error remains an error" true
    (F.interruption (multiple [operator; Failure "other"]) = None);
  match F.interruption (Eio.Cancel.Cancelled (Failure "cancel")) with
  | None -> fail "generic cancellation lost"
  | Some source ->
    let stop flag = F.stop_of_interruption ~stopped:(fun () -> flag) source in
    check bool "cooperative external" true (stop false = F.External);
    check bool "cooperative stop" true (stop true = F.Supervisor)
;;

let check_stop_trace ~turn_id expected run =
  let path = Filename.temp_file "keeper-stop-fsm-" ".jsonl" in
  let key = "MASC_KEEPER_TRANSITION_LOG" in
  let previous = Sys.getenv_opt key in
  Unix.putenv key path;
  Fun.protect ~finally:(fun () ->
    (match previous with Some value -> Unix.putenv key value | None -> Unix.unsetenv key);
    Sys.remove path) (fun () ->
    run ();
    let read row =
      let json = Yojson.Safe.Util.member "turn_fsm_transition" (Yojson.Safe.from_string row) in
      match Masc.Keeper_transition_audit.turn_fsm_transition_of_json json with
      | Error e -> fail e
      | Ok record ->
        check int "turn" turn_id record.turn_fsm_turn_id;
        record.turn_fsm_prev_state,
        Masc.Keeper_transition_audit.fsm_action_to_string record.turn_fsm_action
    in
    check (list (pair string string)) "stop is last, from actual tool state"
      (("streaming", "StreamYieldsTool") :: expected)
      (List.map read (In_channel.with_open_text path In_channel.input_lines)))
;;

let test_last_drain stop completed expected () =
  Eio_main.run @@ fun _env ->
  check_stop_trace ~turn_id:17 expected (fun () ->
    let bus = Agent_core.Event_bus.create () in
    let scope = Scope.create ~keeper_turn_id:17 ~keeper_name:"a" in
    let producer = Scope.bus bus ~scope in
    let t = EB.create ~event_bus:bus ~keeper_name:"a" ~scope () in
    (* Both messages can be waiting for the last poll at interruption. *)
    Agent_core.Event_bus.publish producer (tool_called "pending");
    if completed then Agent_core.Event_bus.publish producer (tool_completed "pending");
    EB.unsubscribe ~stop t;
    Agent_core.Event_bus.publish producer (tool_completed "pending");
    ignore (EB.drain t);
    check int "post-close delivery does not change the count"
      (if completed then 0 else 1) (EB.pending_tool_count t))
;;

let test_zero_pending_history mode () =
  Eio_main.run @@ fun _ ->
  let module T = Masc.Keeper_unified_turn_types in
  let bus = Agent_core.Event_bus.create () in
  let scope = Scope.create ~keeper_turn_id:112 ~keeper_name:"a" in
  let publish = Agent_core.Event_bus.publish (Scope.bus bus ~scope) in
  let t = EB.create ~event_bus:bus ~keeper_name:"a" ~scope () in
  (match mode with
   | `Lost_pair ->
     publish (tool_called "first");
     publish (tool_completed "first");
     for _ = 1 to 256 do publish (dummy_event (Agent_core.Event_bus.Custom ("noise", `Null))) done
   | `Orphan -> publish (tool_completed "first")
   | `Pair -> publish (tool_called "first"); publish (tool_completed "first"));
  EB.unsubscribe t;
  let summary = EB.drain t and coverage = EB.coverage t in
  let decision = T.turn_event_bus_manifest_decision ~coverage summary in
  check int "zero in all three histories" 0 coverage.pending_calls;
  check string "manifest state" (if mode = `Pair then "observed" else "incomplete")
    (T.turn_event_bus_manifest_status ~coverage summary);
  check (option int) "lost pair counted once" (Some (if mode = `Lost_pair then 2 else 0))
    (Json_util.get_int decision "dropped_event_count");
  check bool "orphan evidence" true
    (Yojson.Safe.Util.member "unmatched_tool_completion" decision = `Bool (mode = `Orphan));
  let module M = Masc.Keeper_runtime_manifest in
  let public = M.make ~keeper_name:"a" ~trace_id:"coverage" ~event:M.Event_bus_correlated
      ~decision () |> M.public_to_json |> Yojson.Safe.Util.member "decision" in
  List.iter (fun key ->
    check bool key true (Yojson.Safe.Util.member key public = Yojson.Safe.Util.member key decision))
    ["pending_tool_count"; "dropped_event_count"; "unmatched_tool_completion"]
;;

let test_lost_return_preserves_audit_prefix () =
  Eio_main.run @@ fun _env ->
  let key = "MASC_KEEPER_TRANSITION_LOG" in
  let previous = Sys.getenv_opt key in
  let path = Filename.temp_file "keeper-gap" ".jsonl" in
  Unix.putenv key path;
  Fun.protect ~finally:(fun () ->
    (match previous with Some value -> Unix.putenv key value | None -> Unix.unsetenv key);
    Sys.remove path) (fun () ->
    let bus = Agent_core.Event_bus.create () in
    let keeper_name = "a" and turn_id = 19 in
    let scope = Scope.create ~keeper_turn_id:turn_id ~keeper_name in
    let publish event = Agent_core.Event_bus.publish (Scope.bus bus ~scope) event in
    let t = EB.create ~event_bus:bus ~keeper_name ~scope () in
    publish (tool_called "first");
    ignore (EB.drain t);
    publish (tool_completed "first");
    (* The subscription holds 256 messages. Evict only the first return,
       leaving every later call paired with its own return. *)
    for i = 1 to 128 do
      let name = "later-" ^ string_of_int i in
      publish (tool_called name);
      publish (tool_completed name)
    done;
    EB.unsubscribe t;
    let pending = EB.pending_tool_count t in
    check int "return fell outside the retained tail" 1 pending;
    F.emit_success ~keeper_name ~turn_id ~pending;
    match In_channel.with_open_text path In_channel.input_lines with
    | [line] ->
      let row = Yojson.Safe.Util.member "turn_fsm_transition" (Yojson.Safe.from_string line) in
      (match Masc.Keeper_transition_audit.turn_fsm_transition_of_json row with
       | Error detail -> fail detail
       | Ok transition ->
         check string "last observed edge" "awaiting_tool" transition.turn_fsm_new_state)
    | rows -> failf "expected one observed edge, got %d" (List.length rows))
;;

let test_concurrent_drains_preserve_tool_order_and_count () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env
    ~net:env#net
    ~clock:env#clock
    ~mono_clock:env#mono_clock
    ~sw
  @@ fun () ->
  let bus = Agent_core.Event_bus.create () in
  let scope = Scope.create ~keeper_turn_id:1 ~keeper_name:"keeper-a" in
  let t = EB.create ~event_bus:bus ~keeper_name:"a" ~scope () in
  let scoped_bus = Scope.bus bus ~scope in
  Fun.protect
    ~finally:(fun () -> EB.unsubscribe t)
    (fun () ->
       EB.start_background_drain ~clock:env#clock t;
       Eio.Fiber.all
         [ (fun () ->
              for i = 1 to 60 do
                let name = Printf.sprintf "tool-%d" i in
                Agent_core.Event_bus.publish scoped_bus (tool_called name);
                Eio.Fiber.yield ();
                Agent_core.Event_bus.publish scoped_bus (tool_completed name)
              done)
         ; (fun () ->
              for _ = 1 to 60 do
                ignore (EB.drain ~site:"concurrent_test_a" t);
                Eio.Fiber.yield ()
              done)
         ; (fun () ->
              for _ = 1 to 60 do
                ignore (EB.drain ~site:"concurrent_test_b" t);
                Eio.Fiber.yield ()
              done)
         ];
       EB.unsubscribe t;
       check int "all 60 tool completions recorded" 60 (EB.tool_completed_count t);
       check int "pending tool count settles to 0" 0 (EB.pending_tool_count t);
       check bool "no unmatched completion integrity error" true (EB.integrity_error t = None))
;;

(* A worker can see the server's switch across domains. Only a local
   switch can start its poller. The same subscription still has to
   correlate the final return in either case. *)
let test_background_owner scope_kind () =
  check_stop_trace ~turn_id:101
    ["awaiting_tool", "ToolReturned"; "streaming", "ExternalCancel"]
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw
  @@ fun () ->
  let check_turn ~poll =
    let bus = Agent_core.Event_bus.create () in
    let scope = Scope.create ~keeper_turn_id:101 ~keeper_name:"a" in
    let publish event = Agent_core.Event_bus.publish (Scope.bus bus ~scope) event in
    let polled, signal = Eio.Promise.create () in
    let on_pending_count_change n =
      if n = 1 then ignore (Eio.Promise.try_resolve signal ()) in
    let t = EB.create ~event_bus:bus ~keeper_name:"a" ~scope ~on_pending_count_change () in
    Fun.protect ~finally:(fun () -> EB.unsubscribe ~stop:F.External t) (fun () ->
      publish (tool_called "late");
      EB.start_background_drain ~clock:env#clock t;
      if poll then
        Eio.Time.with_timeout_exn env#clock 2.0 (fun () -> Eio.Promise.await polled);
      let active = match EB.For_testing.get_drain_cancel t with
        | EB.For_testing.Active _ -> true
        | EB.For_testing.Inactive | EB.For_testing.Closed -> false in
      check bool "background owned by this domain" poll active;
      check int "call before the final drain" (if poll then 1 else 0) (EB.pending_tool_count t);
      publish (tool_completed "late"));
    publish (tool_completed "late");
    EB.start_background_drain ~clock:env#clock t;
    let summary = EB.drain t in
    check int "one retained pair" 2 summary.event_count;
    check int "final return once" 1 (EB.tool_completed_count t);
    check int "no pending tools" 0 (EB.pending_tool_count t);
    check bool "no unmatched return" true (Option.is_none (EB.integrity_error t))
  in
  match scope_kind with
  | `Root -> check_turn ~poll:true
  | `Worker ->
    Eio.Domain_manager.run env#domain_mgr (fun () -> check_turn ~poll:false)
  | `Worker_turn ->
    Eio.Domain_manager.run env#domain_mgr (fun () ->
      Eio.Switch.run (fun local ->
        Eio_context.with_turn_switch local (fun () -> check_turn ~poll:true)))
  | `Finished_turn ->
    let finished = Eio.Switch.run Fun.id in
    Eio_context.with_turn_switch finished (fun () -> check_turn ~poll:false)
;;

let test_background_drain_cancelled_switch_unsubscribe_does_not_deadlock () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let bus = Agent_core.Event_bus.create () in
  let scope = Scope.create ~keeper_turn_id:99 ~keeper_name:"keeper-a" in
  let t = EB.create ~event_bus:bus ~keeper_name:"cancelled-sw" ~scope () in
  let failed_sw = ref None in
  (try
     Eio.Switch.run (fun sw ->
       failed_sw := Some sw;
       raise Exit)
   with
   | Exit -> ());
  let sw = Option.get !failed_sw in
  Eio_context.with_turn_switch sw (fun () ->
    EB.start_background_drain ~clock t;
    EB.unsubscribe t);
  check int "unsubscribe completed cleanly on cancelled switch" 0 (EB.pending_tool_count t)
;;

let () =
  Alcotest.run
    "keeper-unified-turn-event-bus"
    [ ( "record-fsm-tool-transitions"
      , [ test_case "unrelated completion after bounded loss" `Quick (test_correlate_call `Overflow)
        ; test_case "different occurrence with same tool name" `Quick (test_correlate_call `Same_name)
        ; test_case "same node in another run" `Quick (test_correlate_call `Other_run)
        ; test_case "live invocation identity" `Quick (test_correlate_call `Live)
        ; test_case "counts and transitions" `Quick
            test_record_fsm_tool_transitions_counts_and_transitions
        ; test_case "pure/idempotent" `Quick test_record_fsm_tool_transitions_is_pure
        ] )
    ; ( "interruption"
      , [ test_case "operator, shutdown and ambiguous errors" `Quick test_interruption_sources
        ; test_case "completion before operator stop" `Quick
            (test_last_drain F.External true
               ["awaiting_tool", "ToolReturned"; "streaming", "ExternalCancel"])
        ; test_case "lost whole pair" `Quick (test_zero_pending_history `Lost_pair)
        ; test_case "orphan alone" `Quick (test_zero_pending_history `Orphan)
        ; test_case "observed pair" `Quick (test_zero_pending_history `Pair)
        ; test_case "dropped tool return leaves a prefix on success" `Quick
            test_lost_return_preserves_audit_prefix
        ; test_case "operator during a pending call" `Quick
            (test_last_drain F.External false ["awaiting_tool", "ExternalCancel"])
        ; test_case "input request during a pending call" `Quick
            (test_last_drain F.Input_request false ["awaiting_tool", "InputRequired"])
        ; test_case "supervisor during a pending call" `Quick
            (test_last_drain F.Supervisor false
               ["awaiting_tool", "SupervisorRequestsStop"; "awaiting_tool", "HonorStopSignal"])
        ] )
    ; ( "drain-cancel"
      , [ test_case "atomic exchange" `Quick test_drain_cancel_exchange
        ; test_case "unsubscribe closes lifecycle" `Quick
            test_unsubscribe_closes_lifecycle_before_fiber_claims
        ; test_case "take_drain_cancel clears active without spin" `Quick
            test_take_drain_cancel_clears_active_without_spin
        ] )
    ; ( "concurrency"
      , [ test_case "execution scope isolates queue, tracker and FSM" `Quick
            test_execution_scope_isolates_queue_tracker_and_fsm
        ; test_case "concurrent drains preserve tool order and count" `Quick
            test_concurrent_drains_preserve_tool_order_and_count
        ; test_case "pure transitions under concurrent domains" `Quick
            test_state_pending_count_integrity_under_concurrent_updates
        ; test_case "event bus is intentionally process-wide" `Quick
            test_keeper_event_bus_is_intentionally_process_wide
        ; test_case "turn event bus keeps creation bus" `Quick
            test_turn_event_bus_uses_creation_bus_after_fallback_changes
        ; test_case "turn event bus prefers injected bus" `Quick
            test_turn_event_bus_prefers_injected_bus_over_fallback
        ] )
    ; ( "background-drain"
      , [ test_case "continues across multiple polls" `Quick
            test_background_drain_continues_across_multiple_polls
        ; test_case "server root owns the poller" `Quick (test_background_owner `Root)
        ; test_case "foreign root leaves final read to the worker" `Quick
            (test_background_owner `Worker)
        ; test_case "local turn on a worker owns its poller" `Quick
            (test_background_owner `Worker_turn)
        ; test_case "finished turn never borrows a live root" `Quick
            (test_background_owner `Finished_turn)
        ; test_case "cancelled switch unsubscribe does not deadlock" `Quick
            test_background_drain_cancelled_switch_unsubscribe_does_not_deadlock
        ] )
    ]
;;
