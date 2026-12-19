(** Tests for Agent.t mutable-field race condition fix.

    Verifies that concurrent access to Agent.t mutable state and lifecycle
    fields via the Eio.Mutex is safe under parallel Eio fibers. *)

open Agent_core

(* ── Helpers ──────────────────────────────────────────────── *)

let make_agent env =
  let tools =
    [ Tool.create ~name:"echo" ~description:"echo" ~parameters:[] (fun input ->
        Ok { Types.content = Yojson.Safe.to_string input; content_blocks = None; _meta = None })
    ]
  in
  Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
    ~config:(Types.default_config ~model:"test-model")
    ~net:(Eio.Stdenv.net env)
    ~tools
    ()
;;

let with_log_capture f =
  let sink, get_records = Log.collector_sink () in
  Log.clear_sinks ();
  Log.set_global_level Log.Info;
  Log.add_sink sink;
  Fun.protect
    ~finally:(fun () ->
      Log.clear_sinks ();
      Log.set_global_level Log.Info)
    (fun () -> f get_records)
;;

let has_log_message message records =
  List.exists (fun (record : Log.record) -> String.equal record.message message) records
;;

(* ── Test: concurrent set_lifecycle from parallel fibers ── *)

let test_concurrent_set_lifecycle () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let agent = make_agent env in
  let n = 50 in
  (* Fork N fibers that all call set_lifecycle concurrently.
     Without the mutex, the read-modify-write of agent.lifecycle
     could lose updates (earlier timestamps overwritten). *)
  let done_count = Atomic.make 0 in
  for i = 1 to n do
    Eio.Fiber.fork ~sw (fun () ->
      let ts = Float.of_int i in
      Agent.set_lifecycle agent ~last_progress_at:ts Running;
      Atomic.incr done_count)
  done;
  (* All fibers complete within the switch scope *)
  Alcotest.(check int) "all fibers completed" n (Atomic.get done_count);
  (* Lifecycle should exist *)
  let lc = Agent.lifecycle agent in
  Alcotest.(check bool) "lifecycle present" true (Option.is_some lc);
  let snap = Option.get lc in
  Alcotest.(check bool) "status Running" true (snap.status = Running);
  (* last_progress_at should be one of the written values (not None) *)
  Alcotest.(check bool) "last_progress_at set" true (Option.is_some snap.last_progress_at)
;;

(* ── Test: concurrent update_state from parallel fibers ── *)

let test_concurrent_update_state () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let agent = make_agent env in
  let n = 100 in
  (* Each fiber increments turn_count by 1 via update_state.
     Without the mutex, concurrent read-modify-write would lose
     increments. *)
  for _ = 1 to n do
    Eio.Fiber.fork ~sw (fun () ->
      Agent.update_state agent (fun s -> { s with turn_count = s.turn_count + 1 }))
  done;
  (* With Eio cooperative scheduling the fibers may not all interleave,
     but the mutex guarantees correctness regardless. *)
  let st = Agent.state agent in
  Alcotest.(check int) "turn_count after concurrent increments" n st.turn_count
;;

(* ── Test: set_state is mutex-protected ─────────────────── *)

let test_set_state_protected () =
  Eio_main.run
  @@ fun env ->
  let agent = make_agent env in
  let st = Agent.state agent in
  Agent.set_state agent { st with turn_count = 42 };
  Alcotest.(check int) "turn_count set" 42 (Agent.state agent).turn_count
;;

let test_update_state_cancellation_does_not_poison_mutex () =
  Eio_main.run
  @@ fun env ->
  let agent = make_agent env in
  let entered_lock, signal_entered = Eio.Promise.create () in
  (try
     Eio.Switch.run
     @@ fun sw ->
     Eio.Fiber.fork ~sw (fun () ->
       ignore
         (try
            Agent.update_state agent (fun s ->
              Eio.Promise.resolve signal_entered ();
              Eio.Fiber.yield ();
              { s with turn_count = s.turn_count + 1 });
            Ok ()
          with
          | _ -> Error ()));
     Eio.Promise.await entered_lock;
     Eio.Switch.fail sw Exit
   with
   | Exit -> ());
  let st = Agent.state agent in
  (try Agent.set_state agent { st with turn_count = 7 } with
   | Eio.Mutex.Poisoned exn ->
     Alcotest.failf
       "agent mutex was poisoned by cancellation: %s"
       (Printexc.to_string exn)
   | exn ->
     Alcotest.failf "unexpected exception after cancellation: %s" (Printexc.to_string exn));
  Alcotest.(check int) "mutex usable after cancellation" 7 (Agent.state agent).turn_count
;;

(* ── Test: lifecycle transitions are ordered ────────────── *)

let test_lifecycle_transition_order () =
  Eio_main.run
  @@ fun env ->
  let agent = make_agent env in
  Agent.set_lifecycle agent ~accepted_at:1.0 Accepted;
  Agent.set_lifecycle agent ~ready_at:2.0 Ready;
  Agent.set_lifecycle agent ~started_at:3.0 Running;
  Agent.set_lifecycle agent ~finished_at:4.0 Completed;
  let snap = Option.get (Agent.lifecycle agent) in
  Alcotest.(check (option (float 0.001)))
    "accepted_at preserved"
    (Some 1.0)
    snap.accepted_at;
  Alcotest.(check (option (float 0.001))) "ready_at preserved" (Some 2.0) snap.ready_at;
  Alcotest.(check (option (float 0.001)))
    "started_at preserved"
    (Some 3.0)
    snap.started_at;
  Alcotest.(check (option (float 0.001))) "finished_at set" (Some 4.0) snap.finished_at;
  Alcotest.(check bool) "status Completed" true (snap.status = Completed)
;;

(* ── Test: clone creates independent state ──────────────── *)

let test_clone_independent_state () =
  Eio_main.run
  @@ fun env ->
  let agent = make_agent env in
  Agent.set_lifecycle agent Running;
  let cloned = Agent.clone agent in
  (* Mutating the clone should not affect the original *)
  Agent.set_state cloned { (Agent.state cloned) with turn_count = 99 };
  Alcotest.(check int) "original unchanged" 0 (Agent.state agent).turn_count;
  Alcotest.(check int) "clone updated" 99 (Agent.state cloned).turn_count
;;

let test_invalid_lifecycle_transition_is_structured_log () =
  with_log_capture
  @@ fun get_records ->
  Eio_main.run
  @@ fun env ->
  let agent = make_agent env in
  Agent.set_lifecycle agent Completed;
  Agent.set_lifecycle agent Running;
  let snap = Option.get (Agent.lifecycle agent) in
  Alcotest.(check bool) "terminal lifecycle preserved" true (snap.status = Completed);
  Alcotest.(check bool)
    "invalid lifecycle transition logged"
    true
    (has_log_message "invalid lifecycle transition" (get_records ()))
;;

let pausing_agent env ?raw_trace ?on_run_complete ?(on_pause = ignore) () =
  let question : Hooks.elicitation_request = {question="input";schema=None;timeout_s=None} in
  let before_turn _ = on_pause (); Hooks.ElicitInput question in
  let options = {Agent.default_options with
    raw_trace; on_run_complete; hooks={Hooks.empty with before_turn=Some before_turn}} in
  Agent.create ~media_store:(History.Memory_store.create ()) ~net:env#net
    ~config:(Types.default_config ~model:"input-only") ~options ()
;;

let check_pause = function
  | Error (Error.Agent (Error.InputRequired _)) -> ()
  | Error e -> Alcotest.fail (Error.to_string e)
  | Ok _ -> Alcotest.fail "expected a pause"
;;

let test_owner_reentry ~nested () =
  let path = Filename.temp_file "agent-ownership" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove path) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let trace = Result.get_ok (Raw_trace.create ~path ()) in
  let reenter = ref (fun () -> ()) in
  let callbacks = ref 0 in
  let on_run_complete _ = incr callbacks; if !callbacks = 1 then !reenter () in
  let agent = pausing_agent env ~raw_trace:trace ~on_run_complete () in
  let rejected = ref false and preserved = ref false in
  let attempt () =
    let before = Agent.lifecycle agent in
    rejected :=
      (match Agent.run ~sw ~on_yield:ignore agent "invalid" with
       | Error (Error.Config (Error.InvalidConfig _)) -> true
       | _ -> false);
    preserved := Option.is_some before && before = Agent.lifecycle agent in
  reenter := (fun () ->
    if nested then (
      let other = pausing_agent env ~on_pause:attempt () in
      check_pause (Agent.run ~sw other "child"))
    else attempt ());
  check_pause (Agent.run ~sw agent "outer");
  Alcotest.(check bool) "invalid call was refused" true !rejected;
  Alcotest.(check bool) "outer snapshot survived" true !preserved;
  Alcotest.(check int) "only outer completion" 1 !callbacks;
  Alcotest.(check bool) "failure preserves original worker and acceptance" true
    (match Agent.lifecycle agent, Agent.last_raw_trace_run agent with
     | Some {status=Failed; current_run_id=Some id; accepted_at=Some _; _}, Some run ->
       String.equal id run.worker_run_id
     | _ -> false);
  let clone = Agent.clone agent in
  Alcotest.(check bool) "a clone does not own another invocation's trace" true
    (Agent.lifecycle clone = None && Agent.last_raw_trace_run clone = None);
  Alcotest.(check bool) "cloned conversation includes its input wait" true
    (Option.is_some (Agent.pending_input agent) && Agent.pending_input clone = Agent.pending_input agent)
;;

let test_clone_trace_history () =
  let path = Filename.temp_file "shared-trace" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove path) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let raw_trace = Raw_trace.create ~path () |> Result.get_ok in
  let agent = pausing_agent env ~raw_trace () in
  check_pause (Agent.run ~sw agent "original");
  let worker a = (Option.get (Agent.last_raw_trace_run a)).worker_run_id in
  let first = worker agent in
  let clone = Agent.clone agent in
  check_pause (Agent.run ~sw clone "clone");
  let second = worker clone in
  Alcotest.(check bool) "different workers" false (String.equal first second);
  Alcotest.(check string) "shared sink advanced" second
    (Option.get (Raw_trace.last_run raw_trace)).worker_run_id;
  Alcotest.(check string) "original retains its own completed evidence" first (worker agent);
  check_pause (Agent.run ~sw agent "again");
  Alcotest.(check string) "clone retains its own evidence" second (worker clone)
;;

let test_clone_in_input_sink ~other_fiber () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let copy = ref (fun () -> ()) in
  let request : Hooks.elicitation_request = {question="pending";schema=None;timeout_s=None} in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> Hooks.ElicitInput request)}} in
  let agent = Agent.create ~media_store:(History.Memory_store.create ()) ~net:env#net
      ~config:(Types.default_config ~model:"input-only") ~options
      ~checkpoint_sink:(fun _ -> !copy (); Ok ()) () in
  check_pause (Agent.run ~sw agent "first");
  let pending = Option.get (Agent.pending_input agent) in
  let messages = (Agent.state agent).messages in
  let answer () =
    Alcotest.(check bool) "the response commits" true
      (Agent.provide_input agent pending Hooks.Declined = Ok ()) in
  let clone =
    if other_fiber then (
      let saving, start = Eio.Promise.create () in
      let copied, release = Eio.Promise.create () in
      copy := (fun () -> Eio.Promise.resolve start (); Eio.Promise.await copied);
      let (), clone = Eio.Fiber.pair answer (fun () ->
        (* The sink waits under cancellation protection. Always release it,
           even if cloning regresses to taking the lock held by the sink. *)
        Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) (fun () ->
          Eio.Time.with_timeout_exn env#clock 5. (fun () ->
            Eio.Promise.await saving;
            Agent.clone agent))) in
      clone)
    else (
      let captured = ref None in
      copy := (fun () -> captured := Some (Agent.clone agent));
      answer ();
      Option.get !captured) in
  Alcotest.(check bool) "clone observed the complete pre-save state" true
    (Agent.pending_input clone = Some pending && (Agent.state clone).messages = messages);
  let later = Agent.clone agent in
  Alcotest.(check bool) "a later clone sees the committed state" true
    (Agent.pending_input later = None && (Agent.state later).messages = (Agent.state agent).messages)
;;

let target name : Handoff.handoff_target =
  { name; description="delegate"; config=Types.default_config ~model:"input-only"; tools=[] }
;;

let test_handoff_rejection () =
  let path = Filename.temp_file "handoff-rejected" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove path) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let trace = Raw_trace.create ~path () |> Result.get_ok in
  let agent = pausing_agent env ~raw_trace:trace () in
  check_pause (Agent.run ~sw agent "first");
  let prior = Option.get (Agent.last_raw_trace_run agent) in
  let pending = Agent.pending_input agent and state = Agent.state agent in
  let duplicate = target "duplicate" in
  (match Agent.run_with_handoffs ~sw agent ~targets:[duplicate;duplicate] "invalid" with
   | Error (Error.Config (Error.InvalidConfig _)) -> ()
   | _ -> Alcotest.fail "duplicate handoff name accepted");
  Alcotest.(check bool) "invalid handoff owns no old trace" true
    (Agent.last_raw_trace_run agent = None && Agent.lifecycle agent = None);
  Alcotest.(check bool) "preserves the paused conversation" true
    (Agent.pending_input agent = pending && Agent.state agent = state);
  Alcotest.(check bool) "history retained and no extra worker" true
    (match Raw_trace.last_run trace with
     | Some last -> String.equal prior.worker_run_id last.worker_run_id
     | None -> false)
;;

let test_handoff_reserved_names () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let tool name = Tool.create ~name ~description:"existing" ~parameters:[]
      (fun _ -> Ok {Types.content="ok";content_blocks=None;_meta=None}) in
  let options = {Agent.default_options with deferred_tools=[tool "lazy"]} in
  let agent = Agent.create ~net:env#net ~media_store:(History.Memory_store.create ())
      ~config:(Types.default_config ~model:"input-only") ~options ~tools:[tool "eager"] () in
  List.iter (fun name ->
    match Agent.run_with_handoffs ~sw agent ~targets:[target "new"; target name] "invalid" with
    | Error (Error.Config (Error.InvalidConfig {field="handoff targets";_})) -> ()
    | _ -> Alcotest.fail "expected target validation") [""; "eager"; "lazy"];
  Alcotest.(check (list string)) "no partial registration" ["eager"]
    (Tool_set.names (Agent.tools agent));
  Alcotest.(check int) "no user input accepted" 0 (List.length (Agent.state agent).messages)
;;

let test_handoff_pause () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let on_pause = ref ignore in
  let agent = pausing_agent env ~on_pause:(fun () -> !on_pause ()) () in
  let seen = ref false and leaked = ref false and saved = ref None in
  let tool = Tool.create ~name:"added" ~description:"permanent" ~parameters:[]
      (fun _ -> Ok {Types.content="ok";content_blocks=None;_meta=None}) in
  on_pause := (fun () ->
    saved := Tool_set.find "delegate" (Agent.tools agent);
    seen := Option.is_some !saved
            && Tool_set.mem "delegate" (Agent.eager_tools agent);
    Agent.extend_tools agent [tool];
    let clone = Agent.clone agent in
    leaked := Tool_set.mem "delegate" (Agent.tools clone)
              || Tool_set.mem "delegate" (Agent.eager_tools clone));
  check_pause (Agent.run_with_handoffs_blocks ~sw agent ~targets:[target "delegate"]
                 [Types.Text "input"]);
  Alcotest.(check bool) "the caller owns the handoff wait" true
    (Option.is_some (Agent.pending_input agent));
  Alcotest.(check bool) "handoff active in request" true !seen;
  Alcotest.(check bool) "clone never owns the delegate" false !leaked;
  Alcotest.(check bool) "a retained delegate is closed" true
    (match Tool.execute (Option.get !saved) (`Assoc ["prompt", `String "expired"]) with
     | Error {recoverable=false;error_class=Some Deterministic;_} -> true
     | _ -> false);
  Alcotest.(check (list string)) "extension survives, delegate leaves"
    ["added"] (Tool_set.names (Agent.tools agent));
  let current = Option.get (Agent.pending_input agent) in
  Alcotest.(check bool) "settle through the original agent" true
    (Agent.provide_input agent current Hooks.Declined = Ok ());
  Alcotest.(check int) "user message and reply belong to the caller"
    2 (List.length (Agent.state agent).messages);
  let visible = ref [] in
  on_pause := (fun () -> visible := Tool_set.names (Agent.tools agent));
  check_pause (Agent.run_turn_stream ~sw ~on_event:ignore agent);
  Alcotest.(check (list string)) "continuation has only persistent tools" ["added"] !visible;
  let pending = Option.get (Agent.pending_input agent) in
  let messages = (Agent.state agent).messages in
  Alcotest.(check bool) "the handoff answer cannot satisfy the next wait" true
    (Agent.provide_input agent current Hooks.Declined =
     Error (Agent.Input_not_current Agent_input_request.Request_not_current));
  Alcotest.(check bool) "stale answer preserves the continuation" true
    (Agent.pending_input agent = Some pending && (Agent.state agent).messages = messages);
  Alcotest.(check bool) "the continuation owns its new wait" true
    (Agent.provide_input agent pending Hooks.Declined = Ok ());
  check_pause (Agent.run_with_handoffs ~sw agent ~targets:[target "next"] "follow-up");
  Alcotest.(check (list string)) "next input gets only the requested delegate"
    ["added";"next"] (List.sort String.compare !visible)
;;

let test_release_after_callback_cancellation () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let calls = ref 0 in
  let on_run_complete _ =
    incr calls;
    if !calls = 1 then raise (Eio.Cancel.Cancelled Exit) in
  let agent = pausing_agent env ~on_run_complete () in
  (match Agent.run ~sw agent "first" with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | Ok _ | Error _ -> Alcotest.fail "cancellation must propagate");
  check_pause (Agent.run ~sw agent "after cancellation");
  Alcotest.(check int) "the next call can finish" 2 !calls
;;

(* A run cut by an exception is closed before the exception leaves it, and
   the sink names it. A Keeper's cut turn reads that name, so the tool results
   the run received stay on disk and readable. *)
let test_a_cut_run_is_closed_and_named () =
  let path = Filename.temp_file "agent-cut-run" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove path) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let trace = Result.get_ok (Raw_trace.create ~path ()) in
  let cut () = raise (Eio.Cancel.Cancelled Exit) in
  let agent = pausing_agent env ~raw_trace:trace ~on_pause:cut () in
  (match Agent.run ~sw agent "cut" with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | Ok _ | Error _ -> Alcotest.fail "the cut must leave the run");
  match Raw_trace.last_run trace with
  | None -> Alcotest.fail "the sink names no run after a cut"
  | Some run ->
    let records =
      match Raw_trace.read_all ~path:run.path () with
      | Ok records -> records
      | Error error -> Alcotest.fail (Error.to_string error)
    in
    (match List.rev records with
     | [] -> Alcotest.fail "the cut run wrote nothing"
     | (last : Raw_trace.record) :: (_ : Raw_trace.record list) ->
       Alcotest.(check string) "the named run is the one cut" run.worker_run_id
         last.worker_run_id;
       Alcotest.(check int) "the name ends at the run's last line" run.end_seq last.seq;
       Alcotest.(check bool) "the last line closes the run" true
         (last.record_type = Raw_trace.Run_finished);
       Alcotest.(check bool) "the close carries the cut" true (Option.is_some last.error))
;;

let test_concurrent_calls () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let entered, start = Eio.Promise.create () in
  let blocked, release = Eio.Promise.create () in
  let pauses = ref 0 in
  let on_pause () =
    incr pauses;
    if !pauses = 1 then (Eio.Promise.resolve start (); Eio.Promise.await blocked) in
  let agent = pausing_agent env ~on_pause () in
  let first, competing = Eio.Fiber.pair
      (fun () -> Agent.run ~sw agent "first")
      (fun () ->
        Eio.Promise.await entered;
        Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) (fun () ->
          Agent.run_turn_stream ~sw ~on_event:ignore agent)) in
  check_pause first;
  Alcotest.(check bool) "second run cannot enter while the first holds the agent" true
    (match competing with Error (Error.Config (Error.InvalidConfig _)) -> true | _ -> false);
  Alcotest.(check int) "only one turn could start" 1 !pauses;
  check_pause (Agent.run_turn_stream ~sw ~on_event:ignore agent);
  Alcotest.(check int) "next turn can enter after release" 2 !pauses
;;

(* ── Runner ───────────────────────────────────────────────── *)

let () =
  Alcotest.run
    "Agent race condition"
    [ ( "fork"
      , [ Alcotest.test_case "shared trace sink" `Quick test_clone_trace_history
        ; Alcotest.test_case "copy in the input sink" `Quick
            (test_clone_in_input_sink ~other_fiber:false)
        ; Alcotest.test_case "copy from a sibling during input save" `Quick
            (test_clone_in_input_sink ~other_fiber:true)
        ] )
    ; ( "handoff"
      , [ Alcotest.test_case "validation retires the old trace" `Quick test_handoff_rejection
        ; Alcotest.test_case "reserved target names" `Quick test_handoff_reserved_names
        ; Alcotest.test_case "the caller owns the new wait" `Quick test_handoff_pause
        ] )
    ; ( "invocation"
      , [ Alcotest.test_case "same-agent reentry" `Quick (test_owner_reentry ~nested:false)
        ; Alcotest.test_case "reentry via a second agent" `Quick (test_owner_reentry ~nested:true)
        ; Alcotest.test_case "release after a callback cancellation" `Quick
            test_release_after_callback_cancellation
        ; Alcotest.test_case "a cut run is closed and named" `Quick
            test_a_cut_run_is_closed_and_named
        ; Alcotest.test_case "two fibers on the same agent" `Quick test_concurrent_calls
        ] )
    ; ( "mutex protection"
      , [ Alcotest.test_case
            "concurrent set_lifecycle"
            `Quick
            test_concurrent_set_lifecycle
        ; Alcotest.test_case "concurrent update_state" `Quick test_concurrent_update_state
        ; Alcotest.test_case "set_state protected" `Quick test_set_state_protected
        ; Alcotest.test_case
            "update_state cancellation does not poison mutex"
            `Quick
            test_update_state_cancellation_does_not_poison_mutex
        ; Alcotest.test_case
            "lifecycle transition order"
            `Quick
            test_lifecycle_transition_order
        ; Alcotest.test_case "clone independent state" `Quick test_clone_independent_state
        ; Alcotest.test_case
            "invalid lifecycle transition uses structured log"
            `Quick
            test_invalid_lifecycle_transition_is_structured_log
        ] )
    ]
;;
