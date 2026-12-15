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
      ; Alcotest.test_case "rejected transitions preserve phase dwell" `Quick
          test_rejected_transition_preserves_phase_dwell
      ]
    ]
;;
