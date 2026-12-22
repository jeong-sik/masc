(** The Keeper emits a validated turn transition to the audit sink and records guard violations. *)

open Masc
module F = Keeper_turn_fsm
module P = Otel_metric_store

let run_eio f = Eio_main.run (fun _env -> f ())

let with_audit_sink f =
  let key = "MASC_KEEPER_TRANSITION_LOG" in
  let previous = Sys.getenv_opt key in
  let path = Filename.temp_file "masc_turn_fsm_emit" ".jsonl" in
  Fun.protect
    ~finally:(fun () ->
      (match previous with Some value -> Unix.putenv key value | None -> Unix.unsetenv key);
      Sys.remove path)
    (fun () -> Unix.putenv key path; f path)
;;

let read_audit_transitions path ~keeper_name ~turn_id =
  let read line =
    let row = Yojson.Safe.from_string line in
    let field = Yojson.Safe.Util.member in
    Alcotest.(check string) "Keeper" keeper_name
      (field "keeper" row |> Yojson.Safe.Util.to_string);
    match Keeper_transition_audit.turn_fsm_transition_of_json (field "turn_fsm_transition" row) with
    | Error detail -> Alcotest.fail detail
    | Ok transition ->
      Alcotest.(check int) "turn" turn_id transition.turn_fsm_turn_id;
      transition
  in
  In_channel.with_open_text path In_channel.input_lines |> List.map read
;;

let test_emit_transition_carries_typed_record () =
  with_audit_sink (fun path ->
    let keeper_name = "typed-fsm-log-details" and turn_id = 92417 in
    let ctx = { F.stop_signaled_before = false; stop_signaled_after = false } in
    run_eio (fun () ->
      F.emit_transition ~keeper_name ~turn_id F.Streaming;
      F.emit_transition ~ctx ~keeper_name ~turn_id ~prev:F.Streaming F.Completing);
    match read_audit_transitions path ~keeper_name ~turn_id with
    | [initial; completed] ->
      let check_record ~prev ~state ~action ~before ~after
          (r : Keeper_transition_audit.turn_fsm_transition_record) =
        Alcotest.(check string) "previous state" prev r.turn_fsm_prev_state;
        Alcotest.(check string) "new state" state r.turn_fsm_new_state;
        Alcotest.(check string)
          "action"
          action
          (Keeper_transition_audit.fsm_action_to_string r.turn_fsm_action);
        Alcotest.(check (option bool)) "stop before" before r.turn_fsm_stop_signaled_before;
        Alcotest.(check (option bool)) "stop after" after r.turn_fsm_stop_signaled_after
      in
      check_record ~prev:"-" ~state:"streaming" ~action:"initial"
        ~before:None ~after:None initial;
      check_record ~prev:"streaming" ~state:"completing" ~action:"StreamComplete"
        ~before:(Some false) ~after:(Some false) completed
    | rows -> Alcotest.failf "expected two audit transitions, got %d" (List.length rows))
;;

let test_streaming_cancellation_action reason expected () =
  with_audit_sink (fun path ->
    let keeper_name = "cancel-source" and turn_id = 92418 in
    run_eio (fun () ->
      F.emit_transition ~keeper_name ~turn_id ~prev:F.Streaming (F.Cancelled reason));
    match read_audit_transitions path ~keeper_name ~turn_id with
    | [record] ->
      Alcotest.(check string) "audited cause" expected
        (Keeper_transition_audit.fsm_action_to_string record.turn_fsm_action);
      Alcotest.(check (option bool)) "no invented prior stop" None record.turn_fsm_stop_signaled_before;
      Alcotest.(check (option bool)) "no invented subsequent stop" None record.turn_fsm_stop_signaled_after
    | rows -> Alcotest.failf "expected one cancellation, got %d rows" (List.length rows))
;;

let test_gate_interrupt mode expected () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "keeper-gate-interrupt" "" in
  let config = Workspace.default_config base_path in
  let config_path = Filename.concat base_path "runtime.toml" in
  Fs_compat.save_file config_path {|[runtime]
default = "main"
[providers.gate_fixture]
protocol = "claude-code"
command = "/must-not-dispatch"
[runtime.orders.main]
steps = [{ service = "claude-code", model = "model" }]
[runtime.services.claude-code.models.model]
max-context = 200000
|};
  (match Runtime.init_default ~config_path with Ok () -> () | Error e -> Alcotest.fail e);
  let keeper_name = "gate-interrupt" and turn_id = 8251 in
  let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "trace_id", `String "gate-trace"]) with
    | Ok meta -> meta
    | Error error -> Alcotest.fail error in
  let entry =
    match mode with
    | `Missing -> None
    | `Skip -> Some (Keeper_registry.register_offline ~base_path keeper_name meta)
    | `Stop ->
      let entry = Keeper_registry.For_testing.register ~base_path keeper_name meta in
      Atomic.set entry.fiber_stop true;
      Some entry in
  Fun.protect ~finally:(fun () ->
    Dated_jsonl.set_append_guard (fun append -> append ());
    Option.iter (fun e -> ignore (Keeper_registry.unregister_exact e)) entry;
    Fs_compat.remove_tree base_path) @@ fun () ->
  with_audit_sink @@ fun path ->
  let turn_state : Keeper_unified_turn_types.turn_state =
    { manifest_seq = 0; last_execution = None; degraded_retry_settled = None
    ; deferred_runtime_lane = None; failure_reason = None; runtime_attempt_errors = []
    ; lane_terminal_error = None } in
  let cause = Keeper_registry_types.Operator_interrupt in
  F.emit_transition ~keeper_name ~turn_id ~prev:F.Idle F.Phase_gating;
  Dated_jsonl.set_append_guard (fun append ->
    append ();
    if Option.is_some (Keeper_execution_receipt.latest_json config keeper_name)
    then raise cause);
  (match Keeper_unified_turn_phase_gate.decide_and_record ~config ~meta
           ~keeper_turn_id:turn_id ~turn_state ~registry_base_path:base_path
           ~append_phase_gate_decision:(fun _ state -> state) with
   | _ -> Alcotest.fail "expected interruption after receipt"
   | exception exn when exn == cause -> ()
   | exception exn -> Alcotest.failf "unexpected exception: %s" (Printexc.to_string exn));
  let actions = read_audit_transitions path ~keeper_name ~turn_id
    |> List.map (fun (row : Keeper_transition_audit.turn_fsm_transition_record) ->
        Keeper_transition_audit.fsm_action_to_string row.turn_fsm_action) in
  Alcotest.(check (list string)) "closed before receipt notification" ("StartTurn" :: expected) actions
;;

let test_success_tail pending () =
  with_audit_sink (fun path ->
    let keeper_name = "pending-success" and turn_id = 92419 in
    run_eio (fun () -> F.emit_success ~keeper_name ~turn_id ~pending);
    let actions =
      read_audit_transitions path ~keeper_name ~turn_id
      |> List.map (fun (row : Keeper_transition_audit.turn_fsm_transition_record) ->
        Keeper_transition_audit.fsm_action_to_string row.turn_fsm_action)
    in
    Alcotest.(check (list string)) "no success edge out of an unpaired tool call"
      (if pending = 0 then ["StreamComplete"; "FinishTurn"] else []) actions)
;;

module Finish = Keeper_turn_finish
module M = Keeper_runtime_manifest

type cut = Preparing | In_driver | After_receipt | After_finish

let test_manifest_cut ?(cause = Keeper_registry_types.Operator_interrupt)
    ?(expected_code = `String "external_cancel") point () =
  let root = Filename.temp_dir "keeper-cut-turn" "" in
  let rec remove path =
    if (Unix.lstat path).st_kind = Unix.S_DIR then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path
  in
  Fun.protect ~finally:(fun () -> remove root) (fun () ->
    let config = Workspace.default_config root in
    let keeper_name = "cut" and trace_id = "interrupted" and keeper_turn_id = 17 in
    let path = M.path_for_trace config ~keeper_name ~trace_id in
    let receipt_path = M.execution_receipt_path_for_today config ~keeper_name in
    let cut () = raise cause in
    run_eio (fun () ->
      match Finish.with_run ~config ~keeper_name ~trace_id ~keeper_turn_id (fun state ->
        if point = Preparing then cut ();
        Finish.enter_driver state;
        Finish.attempt state ~runtime_id:"candidate";
        if point = In_driver then cut ();
        Finish.published state ~runtime_id:"settled" ~receipt_path;
        Finish.attempt state ~runtime_id:"late";
        if point = After_receipt then cut ();
        Finish.finish state (fun () ->
          M.make ~keeper_name ~trace_id ~keeper_turn_id ~event:M.Turn_finished
            ~runtime_id:"settled" ~receipt_path ~status:"ok" ()
          |> M.append_best_effort config);
        cut ()) with
      | () -> Alcotest.fail "interruption swallowed"
      | exception exn ->
        Alcotest.(check bool) "same exception object" true (exn == cause));
    let row = match In_channel.with_open_text path In_channel.input_lines with
      | [line] ->
        (match M.decode_persisted_row (Yojson.Safe.from_string line) with
         | Ok (M.Active_row row) -> row
         | Ok (M.Unsupported_row _) | Error _ -> Alcotest.fail "invalid finish manifest")
      | rows -> Alcotest.failf "expected one finish, got %d rows" (List.length rows)
    in
    Alcotest.(check bool) "finish event" true (row.event = M.Turn_finished);
    Alcotest.(check (option int)) "same turn" (Some keeper_turn_id) row.keeper_turn_id;
    Alcotest.(check string) "same trace" trace_id row.trace_id;
    Alcotest.(check string) "normal finish survives late interruption"
      (if point = After_finish then "ok" else "cancelled") row.status;
    let confirmed = point = After_receipt || point = After_finish in
    Alcotest.(check (option string)) "only a confirmed receipt has a link"
      (if confirmed then Some receipt_path else None) row.links.receipt_path;
    Alcotest.(check (option string)) "a candidate does not answer a turn"
      (if confirmed then Some "settled" else None) row.runtime_id;
    if point <> After_finish then (
      let public_reason record =
        let open Yojson.Safe.Util in
        M.public_to_json record |> member "decision" |> to_assoc |> List.assoc_opt "terminal_reason_code"
      in
      Alcotest.(check bool) "public cancellation retains the observed reason" true
        (public_reason row = Some expected_code);
      let unexpected = `Assoc ["interrupted_stage", `String "driver"; "terminal_reason_code", `String "private"] in
      Alcotest.(check bool) "unknown details stay private" true
        (public_reason { row with decision = unexpected } = None);
      let field name = Yojson.Safe.Util.member name row.decision in
      Alcotest.(check bool) "an unobserved append remains unknown" true
        (field "receipt_append_ok" = (if confirmed then `Bool true else `Null));
      Alcotest.(check bool) "candidate only in driver" true
        (field "candidate_runtime_id" = (if point = In_driver then `String "candidate" else `Null)));
    Alcotest.(check bool) "no fabricated receipt" false (Sys.file_exists receipt_path))
;;

let read_fsm_guard_count ~stage =
  P.metric_value_or_zero P.metric_fsm_guard_violation
    ~labels:[ "action", "KeeperTurnFSM.Next"; "stage", stage ]
    ()

let test_rejected_transition_preserves_phase_dwell () =
  with_audit_sink (fun path ->
    let keeper_name = Filename.remove_extension (Filename.basename path) in
    let turn_id = 13457 in
    let emit ~prev state = F.emit_transition ~keeper_name ~turn_id ~prev state in
    let reject ~prev state =
      let from_label = F.state_symbol prev and to_label = F.state_symbol state in
      let stage = from_label ^ "->" ^ to_label in
      let before = read_fsm_guard_count ~stage in
      let detail =
        Printf.sprintf "fsm:transition:violation keeper=%s turn=%d from=%s to=%s \
                        reason=not_in_keeper_turn_fsm_next"
          keeper_name turn_id from_label to_label
      in
      Alcotest.check_raises stage (Invalid_argument detail) (fun () -> emit ~prev state);
      Alcotest.(check (float 0.)) (stage ^ " guard count")
        (before +. 1.) (read_fsm_guard_count ~stage)
    in
    let check_dwell label from_phase expected =
      let samples =
        P.metric_value_or_zero
          (P.histogram_count_name Keeper_metrics.(to_string TurnPhaseDuration))
          ~labels:[ "keeper", keeper_name; "from", from_phase ] ()
      in
      Alcotest.(check (float 0.)) label expected samples
    in
    run_eio (fun () ->
      reject ~prev:F.Idle F.Done;
      check_dwell "first refusal records no sample" "idle" 0.;
      emit ~prev:F.Idle F.Phase_gating;
      check_dwell "first acceptance establishes the baseline" "idle" 0.;
      reject ~prev:F.Phase_gating F.Streaming;
      check_dwell "refusal after the baseline records no sample" "phase_gating" 0.;
      emit ~prev:F.Phase_gating F.Done;
      check_dwell "next acceptance records one sample" "phase_gating" 1.);
    let edges =
      read_audit_transitions path ~keeper_name ~turn_id
      |> List.map (fun (r : Keeper_transition_audit.turn_fsm_transition_record) ->
        r.turn_fsm_prev_state, r.turn_fsm_new_state)
    in
    Alcotest.(check (list (pair string string))) "audit contains only the accepted edges"
      [ "idle", "phase_gating"; "phase_gating", "done" ] edges)
;;

let () =
  Alcotest.run "keeper_turn_fsm_emit"
    [ "emission",
      [ Alcotest.test_case "initial and classified transitions reach the audit sink" `Quick
          test_emit_transition_carries_typed_record
      ; Alcotest.test_case "input request retains its cause" `Quick
          (test_streaming_cancellation_action F.Cancelled_input_required "InputRequired")
      ; Alcotest.test_case "external cancellation retains its cause" `Quick
          (test_streaming_cancellation_action F.Cancelled_external "ExternalCancel")
      ; Alcotest.test_case "supervisor stop retains its action" `Quick
          (test_streaming_cancellation_action F.Cancelled_supervisor_stop "HonorStopSignal")
      ; Alcotest.test_case "stop committed before interruption" `Quick
          (test_gate_interrupt `Stop ["SupervisorRequestsStop"; "HonorStopSignal"])
      ; Alcotest.test_case "skip committed before interruption" `Quick
          (test_gate_interrupt `Skip ["PhaseGateSkip"])
      ; Alcotest.test_case "missing registration before interruption" `Quick
          (test_gate_interrupt `Missing ["GenericFail"])
      ; Alcotest.test_case "successful complete tool history" `Quick (test_success_tail 0)
      ; Alcotest.test_case "unpaired tool keeps audit incomplete" `Quick (test_success_tail 1)
      ; Alcotest.test_case "preparation interrupted" `Quick (test_manifest_cut Preparing)
      ; Alcotest.test_case "driver interrupted" `Quick (test_manifest_cut In_driver)
      ; Alcotest.test_case "driver stopped by supervisor" `Quick
          (test_manifest_cut ~cause:Keeper_owner_signals.Stop_active_child
             ~expected_code:(`String "supervisor_stop") In_driver)
      ; Alcotest.test_case "driver cancelled without a known cause" `Quick
          (test_manifest_cut ~cause:(Eio.Cancel.Cancelled Exit) ~expected_code:`Null In_driver)
      ; Alcotest.test_case "receipt already confirmed" `Quick (test_manifest_cut After_receipt)
      ; Alcotest.test_case "finish already recorded" `Quick (test_manifest_cut After_finish)
      ; Alcotest.test_case "rejected transitions preserve phase dwell" `Quick
          test_rejected_transition_preserves_phase_dwell
      ]
    ]
;;
