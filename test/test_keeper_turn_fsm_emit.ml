(** The Keeper emits a validated turn transition to the audit sink and records guard violations. *)

open Masc
module F = Keeper_turn_fsm
module P = Otel_metric_store

let run_eio f = Eio_main.run (fun _env -> f ())

(* ── Compile-time signature anchor ─────────────────────────── *)

let test_emit_transition_signature_stable () =
  (* Pass concrete values so a signature drift (e.g. removing
     [?prev], or moving [keeper_name] off labelled args) fails
     to type-check. *)
  run_eio (fun () ->
    F.emit_transition
      ~keeper_name:"alice"
      ~turn_id:42
      ~prev:F.Phase_gating
      (F.Cancelled F.Cancelled_supervisor_stop);
    F.emit_transition
      ~keeper_name:"bob"
      ~turn_id:0
      (F.Failed (F.Failure_runtime_error "noop"));
    F.emit_transition ~keeper_name:"carol" ~turn_id:1 F.Idle);
  Alcotest.(check bool)
    "emit_transition accepts ?prev / labelled args / int turn_id"
    true
    true
;;

(* The transition record's home is [Keeper_transition_audit]'s durable sink,
   which [MASC_KEEPER_TRANSITION_LOG] points at a file here. This used to read
   the same record out of the operator log ring, back when [emit_transition]
   also wrote an INFO line per transition; that line was a second copy of what
   this sink already holds, so it went and the assertion followed the record
   to the surface that owns it. *)
let test_emit_transition_carries_typed_record () =
  let keeper_name = "typed-fsm-log-details" in
  let turn_id = 92417 in
  let sink = Filename.temp_file "masc_turn_fsm_emit" ".jsonl" in
  Unix.putenv "MASC_KEEPER_TRANSITION_LOG" sink;
  let ctx =
    { F.stop_signaled_before = false; stop_signaled_after = false }
  in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MASC_KEEPER_TRANSITION_LOG" "";
      try Sys.remove sink with Sys_error _ -> ())
    (fun () ->
      run_eio (fun () ->
        F.emit_transition
          ~ctx
          ~keeper_name
          ~turn_id
          ~prev:F.Streaming
          F.Completing);
      let rows =
        let ic = open_in sink in
        Fun.protect
          ~finally:(fun () -> close_in_noerr ic)
          (fun () ->
            let rec read acc =
              match input_line ic with
              | line -> read (line :: acc)
              | exception End_of_file -> List.rev acc
            in
            read [])
      in
      let entry =
        rows
        |> List.filter_map (fun line ->
          match Yojson.Safe.from_string line with
          | json ->
            if Yojson.Safe.Util.(json |> member "keeper" |> to_string_option)
               = Some keeper_name
            then Some (Yojson.Safe.Util.member "turn_fsm_transition" json)
            else None
          | exception Yojson.Json_error _ -> None)
        |> List.rev
        |> function
        | [] -> None
        | newest :: _ -> Some newest
      in
      match entry with
      | None -> Alcotest.fail "typed FSM transition not found in the audit sink"
      | Some transition_json ->
        (match
           Keeper_transition_audit.turn_fsm_transition_of_json transition_json
         with
         | Error error -> Alcotest.fail error
         | Ok transition ->
           Alcotest.(check int) "turn id" turn_id transition.turn_fsm_turn_id;
           Alcotest.(check string)
             "previous state"
             "streaming"
             transition.turn_fsm_prev_state;
           Alcotest.(check string)
             "new state"
             "completing"
             transition.turn_fsm_new_state;
           Alcotest.(check string)
             "action"
             "StreamComplete"
             transition.turn_fsm_action;
           Alcotest.(check (option bool))
             "stop before"
             (Some false)
             transition.turn_fsm_stop_signaled_before;
           Alcotest.(check (option bool))
             "stop after"
             (Some false)
             transition.turn_fsm_stop_signaled_after))
;;

let read_fsm_guard_count ~stage =
  P.metric_value_or_zero P.metric_fsm_guard_violation
    ~labels:[ "action", "KeeperTurnFSM.Next"; "stage", stage ]
    ()

let test_invalid_emit_transition_fails_closed_and_bumps_counter () =
  let stage = "idle->done" in
  let before = read_fsm_guard_count ~stage in
  let raised =
    try
      run_eio (fun () ->
        F.emit_transition
          ~keeper_name:"alice"
          ~turn_id:13457
          ~prev:F.Idle
          F.Done);
      None
    with
    | Invalid_argument message -> Some message
  in
  let after = read_fsm_guard_count ~stage in
  (* The message an operator reads in a crash dump: the edge as TLA symbols
     and the reason, built from the typed violation at this point. *)
  Alcotest.(check (option string))
    "invalid emit_transition re-raises with the edge and reason"
    (Some
       "fsm:transition:violation keeper=alice turn=13457 from=idle to=done \
        reason=not_in_keeper_turn_fsm_next")
    raised;
  Alcotest.(check (float 0.0001))
    "invalid emit_transition bumps fsm guard counter"
    (before +. 1.0)
    after
;;

let () =
  Alcotest.run "keeper_turn_fsm_emit"
    [ "emission",
      [ Alcotest.test_case "emit_transition surface stable" `Quick test_emit_transition_signature_stable
      ; Alcotest.test_case "emit_transition carries typed log details" `Quick test_emit_transition_carries_typed_record
      ; Alcotest.test_case "invalid emit_transition fails closed and bumps counter" `Quick test_invalid_emit_transition_fails_closed_and_bumps_counter
      ]
    ]
;;
