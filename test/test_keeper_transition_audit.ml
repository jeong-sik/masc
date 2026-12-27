(** Negative / edge-case tests for Keeper_transition_audit.
    These cover the paths that PR #9686 added but didn't test. *)

open Alcotest

module Audit = Masc.Keeper_transition_audit
module KTF = Masc.Keeper_turn_fsm
module KSM = Keeper_state_machine
module P = Masc.Otel_metric_store

let fail = Alcotest.fail

let temp_dir () =
  let dir = Filename.temp_file "test_keeper_transition_audit_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let with_env key value f =
  let old_value = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match old_value with
      | Some old -> Unix.putenv key old
      | None -> Unix.putenv key "")
    f

let test_runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}

let ensure_test_runtime =
  let initialized = ref false in
  fun () ->
    if not !initialized then (
      let path = Filename.temp_file "keeper_transition_audit_runtime_" ".toml" in
      let oc = open_out path in
      Fun.protect
        ~finally:(fun () -> close_out_noerr oc)
        (fun () -> output_string oc test_runtime_toml);
      Fun.protect
        ~finally:(fun () ->
          try Sys.remove path with
          | Sys_error _ -> ())
        (fun () ->
          match Runtime.init_default ~config_path:path with
          | Ok () -> initialized := true
          | Error msg -> fail msg))

let keeper_meta name =
  ensure_test_runtime ();
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          (* [runtime_id] left JSON meta before 28ef484a39 closed the schema
             against unknown fields; [agent_name] is derived canonically by
             Masc_test_deps. Spelling either here failed the decoder. *)
          ("name", `String name);
          ("trace_id", `String ("trace-" ^ name));
        ])
  with
  | Ok meta -> meta
  | Error err -> fail ("meta_of_json failed: " ^ err)

let transition ?(prev_phase = KSM.Running) ?(new_phase = KSM.Paused)
    ?(selected_event = KSM.Operator_pause) () : Audit.transition_record =
  {
    Audit.events_fired = [ selected_event ];
    selected_event;
    prev_phase;
    new_phase;
    transition_outcome = Transition_applied;
    wall_clock_at_decision = 1_712_000_000.5;
  }

let transition_audit_failure_count site =
  P.metric_value_or_zero Keeper_metrics.(to_string TransitionAuditFailures)
    ~labels:[("site", site)]
    ()

let read_jsonl path =
  let ic = open_in path in
  let rec loop acc =
    match input_line ic with
    | line -> loop (Yojson.Safe.from_string line :: acc)
    | exception End_of_file -> List.rev acc
  in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () -> loop [])

let test_completed_turn_rows_name_their_keeper () =
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let sink = Filename.concat base_dir "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
        let record keeper_name turn_id =
          Audit.record_completed_turn ~keeper_name
            {
              Audit.turn_id;
              started_at = 1.0;
              ended_at = 2.0;
              outcome = Audit.Turn_failed;
              wake = Some (Audit.Woken [ "tool_result_ready" ]);
            }
        in
        record "keeper-a" 1;
        record "keeper-b" 2;
        record "keeper-a" 3;
        let open Yojson.Safe.Util in
        check (list (pair string int)) "every row, oldest first"
          [ "keeper-a", 1; "keeper-b", 2; "keeper-a", 3 ]
          (List.map
             (fun row ->
                ( row |> member "keeper" |> to_string
                , row |> member "completed_turn" |> member "turn_id" |> to_int ))
             (read_jsonl sink))))

let test_transition_json_preserves_observation_only () =
  let json = Audit.to_json (transition ()) in
  let open Yojson.Safe.Util in
  check string "event type" "operator_pause"
    (json |> member "event_type" |> to_string);
  check string "previous phase" "running" (json |> member "prev_phase" |> to_string);
  check string "new phase" "paused" (json |> member "new_phase" |> to_string);
  check string "outcome" "applied"
    (json |> member "transition_outcome" |> to_string);
  check int "transition JSON has only observed fields" 7
    (match json with `Assoc fields -> List.length fields | _ -> 0)

let test_runtime_trust_timeline_carries_transition_observation () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let sink = Filename.concat base_dir "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          let keeper_name = "runtime-trust-transition-observation" in
          let config = Masc.Workspace.default_config base_dir in
          let meta = keeper_meta keeper_name in
          Audit.record_transition ~keeper_name (transition ());
          let snapshot =
            (Masc.Keeper_runtime_trust_snapshot.observe_status ~config ~meta).trust
          in
          let open Yojson.Safe.Util in
          let event = snapshot |> member "latest_causal_event" in
          check string "latest event kind" "transition"
            (event |> member "kind" |> to_string);
          check bool "transition next action absent" true
            (event |> member "next_human_action" = `Null);
          check string "transition severity is informational" "info"
            (event |> member "severity" |> to_string);
          check bool "transition summary preserves outcome" true
            (String_util.contains_substring_ci
               (event |> member "summary" |> to_string)
               "outcome=applied")))

let test_turn_fsm_emit_transition_appends_wal_row () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let sink = Filename.concat base_dir "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          KTF.emit_transition
            ~ctx:
              { KTF.stop_signaled_before = false
              ; stop_signaled_after = false
              }
            ~keeper_name:"turn-fsm-wal-keeper"
            ~turn_id:42
            ~prev:KTF.Streaming
            KTF.Completing;
          match read_jsonl sink with
          | [ json ] ->
            let open Yojson.Safe.Util in
            check string "keeper" "turn-fsm-wal-keeper"
              (json |> member "keeper" |> to_string);
            let row = json |> member "turn_fsm_transition" in
            (match Audit.turn_fsm_transition_of_json row with
             | Error error -> fail error
             | Ok transition ->
               check int "turn_id" 42 transition.turn_fsm_turn_id;
               check string "prev_state" "streaming"
                 transition.turn_fsm_prev_state;
               check string "new_state" "completing"
                 transition.turn_fsm_new_state;
               check string "action" "StreamComplete"
                 (Audit.fsm_action_to_string transition.turn_fsm_action);
               check (option bool) "stop before" (Some false)
                 transition.turn_fsm_stop_signaled_before;
               check (option bool) "stop after" (Some false)
                 transition.turn_fsm_stop_signaled_after)
          | rows ->
            failf "expected one turn_fsm_transition row, got %d" (List.length rows)))

let test_turn_fsm_transition_decoder_is_exact () =
  let record : Audit.turn_fsm_transition_record =
    { turn_fsm_turn_id = 7
    ; turn_fsm_prev_state = "streaming"
    ; turn_fsm_new_state = "completing"
    ; turn_fsm_action = Fsm_action Turn_fsm.StreamComplete
    ; turn_fsm_stop_signaled_before = None
    ; turn_fsm_stop_signaled_after = Some false
    ; turn_fsm_wall_clock_at = 123.5
    }
  in
  let json = Audit.turn_fsm_transition_to_json record in
  (match Audit.turn_fsm_transition_of_json json with
   | Error error -> fail error
   | Ok decoded -> check bool "serializer round-trip" true (decoded = record));
  let fields =
    match json with
    | `Assoc fields -> fields
    | _ -> fail "turn_fsm_transition serializer must return an object"
  in
  let expect_error label candidate =
    match Audit.turn_fsm_transition_of_json candidate with
    | Error _ -> ()
    | Ok _ -> failf "%s unexpectedly decoded" label
  in
  expect_error "unknown field" (`Assoc (("unexpected", `Null) :: fields));
  expect_error "missing field" (`Assoc (List.remove_assoc "action" fields));
  expect_error
    "wrong optional bool type"
    (`Assoc
      (("stop_signaled_before", `String "false")
       :: List.remove_assoc "stop_signaled_before" fields));
  expect_error
    "duplicate field"
    (`Assoc (("action", `String "shadow") :: fields))

(* The interface promises "recent transitions for a keeper, newest first", and
   [Keeper_runtime_trust_snapshot] shows them in that order. *)
let stamped ts = { (transition ()) with Audit.wall_clock_at_decision = ts }

let test_ring_returns_newest_first () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      with_env "MASC_KEEPER_TRANSITION_LOG" "" (fun () ->
          Masc_test_deps.with_workspace base_dir (fun () ->
                  let keeper_name = "ordering-ring-keeper" in
                  List.iter
                    (fun ts -> Audit.record_transition ~keeper_name (stamped ts))
                    [ 100.0; 200.0; 300.0 ];
                  (* limit < recorded, so this pins selection as well as order:
                     the oldest record must not appear at all. *)
                  match Audit.recent_transitions ~keeper_name ~limit:2 with
                  | [ first; second ] ->
                      check (float 0.001) "newest first" 300.0
                        first.Audit.wall_clock_at_decision;
                      check (float 0.001) "then the next newest" 200.0
                        second.Audit.wall_clock_at_decision
                  | other ->
                      fail
                        (Printf.sprintf "expected 2 transitions, got %d"
                           (List.length other)))))

let test_sink_append_failure_is_observed_and_ring_retained () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let missing_parent = Filename.concat base_dir "missing-parent" in
      let sink = Filename.concat missing_parent "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          let keeper_name = "sink-failure-keeper" in
          let before = transition_audit_failure_count "sink_append" in
          Audit.record_transition ~keeper_name (transition ());
          let after = transition_audit_failure_count "sink_append" in
          check (float 0.0001) "sink append failure counted"
            (before +. 1.0) after;
          check int "ring still records transition" 1
            (List.length
               (Audit.recent_transitions ~keeper_name ~limit:5))))

let test_completed_turn_sink_failure_is_observed () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let missing_parent = Filename.concat base_dir "missing-parent" in
      let sink = Filename.concat missing_parent "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          let keeper_name = "completed-sink-failure-keeper" in
          let before =
            transition_audit_failure_count "sink_completed_append"
          in
          Audit.record_completed_turn ~keeper_name
            {
              Audit.turn_id = 1;
              started_at = 1.0;
              ended_at = 2.0;
              outcome = Audit.Turn_failed;
              wake = None;
            };
          let after =
            transition_audit_failure_count "sink_completed_append"
          in
          check (float 0.0001) "completed sink append failure counted"
            (before +. 1.0) after))

let test_turn_fsm_sink_failure_is_observed () =
  Audit.For_testing.reset_state ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Audit.For_testing.reset_state ();
      cleanup_dir base_dir)
    (fun () ->
      let missing_parent = Filename.concat base_dir "missing-parent" in
      let sink = Filename.concat missing_parent "transition-audit.jsonl" in
      with_env "MASC_KEEPER_TRANSITION_LOG" sink (fun () ->
          let before = transition_audit_failure_count "sink_turn_fsm_append" in
          Audit.record_turn_fsm_transition
            ~keeper_name:"turn-fsm-sink-failure"
            { turn_fsm_turn_id = 1
            ; turn_fsm_prev_state = "Streaming"
            ; turn_fsm_new_state = "Completing"
            ; turn_fsm_action = Fsm_action Turn_fsm.StreamComplete
            ; turn_fsm_stop_signaled_before = None
            ; turn_fsm_stop_signaled_after = None
            ; turn_fsm_wall_clock_at = 1.0
            };
          let after = transition_audit_failure_count "sink_turn_fsm_append" in
          check (float 0.0001) "turn fsm sink append failure counted"
            (before +. 1.0) after))

let test_append_failure_observer_reraises_cancelled () =
  let raised = ref false in
  (try
     Audit.For_testing.observe_append_failure
       ~site:"unit_cancel"
       (Eio.Cancel.Cancelled (Failure "synthetic cancel"))
   with Eio.Cancel.Cancelled _ -> raised := true);
  check bool "cancel is re-raised" true !raised

(* A shutdown or operator stop is a cancelled turn; a cancellation whose cause
   is anything else stays a failure. *)
let test_raised_outcome_names_deliberate_stops () =
  let stop = Masc.Keeper_owner_signals.Stop_active_child in
  let interrupt = Masc.Keeper_registry_types.Operator_interrupt in
  let fault = Failure "owner drain fault" in
  let outcome_is name expected exn =
    check bool name true (Audit.completed_turn_outcome_of_raised exn = expected)
  in
  outcome_is "shutdown stop" Audit.Turn_cancelled (Eio.Cancel.Cancelled stop);
  outcome_is "operator interrupt" Audit.Turn_cancelled interrupt;
  outcome_is "interrupt inside a finaliser" Audit.Turn_cancelled
    (Fun.Finally_raised (Eio.Cancel.Cancelled interrupt));
  outcome_is "cancellation by a fault" Audit.Turn_failed (Eio.Cancel.Cancelled fault);
  outcome_is "plain error" Audit.Turn_failed fault;
  outcome_is "stop mixed with a fault" Audit.Turn_failed
    (Eio.Exn.Multiple [ stop, Printexc.get_callstack 0; fault, Printexc.get_callstack 0 ])

(* ── Run ───────────────────────────────────────────────────────── *)

let () =
  run "Keeper_transition_audit"
    [
      ( "completed_turns",
        [
          test_case "every row names its Keeper" `Quick
            test_completed_turn_rows_name_their_keeper;
        ] );
      ( "transition_observation",
        [
          test_case "operator pause remains an exact observation" `Quick
            test_transition_json_preserves_observation_only;
          test_case "runtime trust timeline carries observation" `Quick
            test_runtime_trust_timeline_carries_transition_observation;
          test_case "turn FSM emit appends WAL row" `Quick
            test_turn_fsm_emit_transition_appends_wal_row;
          test_case "turn FSM decoder requires the exact current shape" `Quick
            test_turn_fsm_transition_decoder_is_exact;
        ] );
      ( "ordering",
        [
          test_case "ring returns the newest transitions, newest first" `Quick
            test_ring_returns_newest_first;
        ] );
      ( "append_failures",
        [
          test_case "sink append failure observed and ring retained" `Quick
            test_sink_append_failure_is_observed_and_ring_retained;
          test_case "completed sink append failure observed" `Quick
            test_completed_turn_sink_failure_is_observed;
          test_case "turn FSM sink failure observed" `Quick
            test_turn_fsm_sink_failure_is_observed;
          test_case "observer re-raises cancellation" `Quick
            test_append_failure_observer_reraises_cancelled;
        ] );
      ( "completed_turn_outcome_of_raised",
        [
          test_case "deliberate stops are cancelled, other raises failed" `Quick
            test_raised_outcome_names_deliberate_stops;
        ] );
    ]
