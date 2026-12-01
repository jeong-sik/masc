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

let test_emit_transition_carries_typed_record () =
  with_audit_sink (fun path ->
    let keeper_name = "typed-fsm-log-details" and turn_id = 92417 in
    let ctx = { F.stop_signaled_before = false; stop_signaled_after = false } in
    run_eio (fun () ->
      F.emit_transition ~keeper_name ~turn_id F.Streaming;
      F.emit_transition ~ctx ~keeper_name ~turn_id ~prev:F.Streaming F.Completing);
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
    match In_channel.with_open_text path In_channel.input_lines |> List.map read with
    | [initial; completed] ->
      let check_record ~prev ~state ~action ~before ~after
          (r : Keeper_transition_audit.turn_fsm_transition_record) =
        Alcotest.(check string) "previous state" prev r.turn_fsm_prev_state;
        Alcotest.(check string) "new state" state r.turn_fsm_new_state;
        Alcotest.(check string) "action" action r.turn_fsm_action;
        Alcotest.(check (option bool)) "stop before" before r.turn_fsm_stop_signaled_before;
        Alcotest.(check (option bool)) "stop after" after r.turn_fsm_stop_signaled_after
      in
      check_record ~prev:"-" ~state:"streaming" ~action:"initial"
        ~before:None ~after:None initial;
      check_record ~prev:"streaming" ~state:"completing" ~action:"StreamComplete"
        ~before:(Some false) ~after:(Some false) completed
    | rows -> Alcotest.failf "expected two audit transitions, got %d" (List.length rows))
;;

let read_fsm_guard_count ~stage =
  P.metric_value_or_zero P.metric_fsm_guard_violation
    ~labels:[ "action", "KeeperTurnFSM.Next"; "stage", stage ]
    ()

let test_rejected_transition_preserves_phase_dwell () =
  with_audit_sink (fun _ ->
    let keeper_name = "fsm-refusal" and turn_id = 13457 in
    let guard_count () = read_fsm_guard_count ~stage:"idle->done" in
    let dwell_count () =
      P.metric_value_or_zero
        (P.histogram_count_name Keeper_metrics.(to_string TurnPhaseDuration))
        ~labels:[ "keeper", keeper_name; "from", "idle" ] ()
    in
    run_eio (fun () ->
      F.emit_transition ~keeper_name ~turn_id F.Idle;
      let guards = guard_count () and samples = dwell_count () in
      let raised =
        try F.emit_transition ~keeper_name ~turn_id ~prev:F.Idle F.Done; None
        with Invalid_argument message -> Some message
      in
      Alcotest.(check (option string)) "the guard reports the rejected edge"
        (Some "fsm:transition:violation keeper=fsm-refusal turn=13457 from=idle to=done reason=not_in_keeper_turn_fsm_next")
        raised;
      Alcotest.(check (float 0.)) "the guard counts the rejected edge" (guards +. 1.) (guard_count ());
      Alcotest.(check (float 0.)) "the refused edge records no phase dwell" samples (dwell_count ());
      F.emit_transition ~keeper_name ~turn_id ~prev:F.Idle F.Phase_gating;
      Alcotest.(check (float 0.)) "the accepted edge records one sample" (samples +. 1.) (dwell_count ())))
;;

let () =
  Alcotest.run "keeper_turn_fsm_emit"
    [ "emission",
      [ Alcotest.test_case "initial and classified transitions reach the audit sink" `Quick
          test_emit_transition_carries_typed_record
      ; Alcotest.test_case "rejected transitions preserve phase dwell" `Quick
          test_rejected_transition_preserves_phase_dwell
      ]
    ]
;;
