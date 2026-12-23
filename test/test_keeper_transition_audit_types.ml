open Alcotest

module T = Keeper_transition_audit_types
module FSM = Keeper_state_machine

let test_transition_json_preserves_observed_facts () =
  let record : T.transition_record =
    { events_fired = [ FSM.Operator_pause ]
    ; selected_event = FSM.Operator_pause
    ; prev_phase = FSM.Running
    ; new_phase = FSM.Paused
    ; transition_outcome = Transition_applied
    ; wall_clock_at_decision = 1.25
    }
  in
  let json = T.to_json record in
  let open Yojson.Safe.Util in
  check string "event type" "operator_pause" (json |> member "event_type" |> to_string);
  check string "previous phase" "running" (json |> member "prev_phase" |> to_string);
  check string "new phase" "paused" (json |> member "new_phase" |> to_string);
  check string "outcome" "applied" (json |> member "transition_outcome" |> to_string);
  check (float 1e-9) "decision timestamp" 1.25
    (json |> member "wall_clock_at_decision" |> to_float);
  check int "transition JSON has only observed fields" 7
    (match json with `Assoc fields -> List.length fields | _ -> 0)
;;

let test_completed_turn_json_fields () =
  let record : T.completed_turn_record =
    { turn_id = 42
    ; started_at = 10.0
    ; ended_at = 12.5
    ; outcome = T.Turn_failed
    ; wake = None
    }
  in
  let written ?wake outcome =
    Yojson.Safe.to_string (T.completed_turn_to_json { record with outcome; wake })
  in
  let row ?wake outcome =
    Printf.sprintf {|{"turn_id":42,"started_at":10.0,"ended_at":12.5,"outcome":"%s"%s}|}
      outcome
      (match wake with
       | None -> ""
       | Some (kind, stimuli) ->
         Printf.sprintf {|,"wake":{"kind":"%s","stimulus_kinds":%s}|} kind stimuli)
  in
  check string "a turn without a wake" (row "failed") (written T.Turn_failed);
  check string "the stimuli that woke it"
    (row ~wake:("woken", {|["schedule_due","tool_result_ready"]|}) "substantive")
    (written ~wake:(T.Woken [ "schedule_due"; "tool_result_ready" ]) T.Turn_substantive);
  check string "a deferred chat turn" (row ~wake:("chat_request", "[]") "deferred")
    (written ~wake:T.Chat_request T.Turn_deferred);
  check string "a rested proactive turn" (row ~wake:("proactive_tick", "[]") "rested")
    (written ~wake:T.Proactive_tick T.Turn_rested);
  check string "a cancelled chat turn" (row ~wake:("chat_request", "[]") "cancelled")
    (written ~wake:T.Chat_request T.Turn_cancelled)
;;

let () =
  run
    "Keeper_transition_audit_types"
    [ ( "transition_observation"
      , [ test_case
            "JSON preserves exact transition facts"
            `Quick
            test_transition_json_preserves_observed_facts
        ] )
    ; ( "completed_turn"
      , [ test_case "JSON names the outcome and the wake" `Quick test_completed_turn_json_fields
        ] )
    ]
;;
