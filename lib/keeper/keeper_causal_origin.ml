let operation_id_of_admission = function
  | Keeper_approval_origin.Direct_request op_id ->
    Some (Keeper_operation_id.to_string op_id)
  | Keeper_approval_origin.Admitted _ | Keeper_approval_origin.Unavailable ->
    None

let origin_of_person ~origin_turn_ref ~operation_id = function
  | Keeper_input_speaker.Keeper sender_id ->
    Causal_origin.Delegated_turn
      { parent_keeper = Keeper_identity.Keeper_id.to_string sender_id
      ; origin_turn_ref
      ; operation_id
      }
  | Keeper_input_speaker.Owner ->
    Causal_origin.Direct_message { channel = "dashboard"; operation_id }
  | Keeper_input_speaker.Owner_account ext
  | Keeper_input_speaker.External ext
  | Keeper_input_speaker.Guest ext ->
    let channel =
      if String.equal (String.trim ext.channel) "" then "external" else ext.channel
    in
    Causal_origin.Direct_message { channel; operation_id }
  | Keeper_input_speaker.Agent_session _ ->
    Causal_origin.Direct_message { channel = "agent"; operation_id }

let origin_of_stimulus ~verification_origin
    (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload with
  | Keeper_event_queue.Patchbay_event pe ->
    Causal_origin.Patchbay_passage
      { event_id = pe.pe_event_id
      ; patch_id = None
      ; cable_id = None
      ; origin_turn_ref = Ids.Turn_ref.of_string pe.pe_event_id
      }
  | Keeper_event_queue.Schedule_due sw ->
    Causal_origin.Scheduled
      { schedule_id = sw.schedule_id
      ; occurrence_id = sw.occurrence_id
      }
  | Keeper_event_queue.Task_outcome outcome ->
    Causal_origin.Verification_followup
      { task_id = outcome.to_task_id
      ; verification_id = outcome.to_verification_id
      ; origin_turn_ref = verification_origin outcome.to_verification_id
      }
  | Keeper_event_queue.Completion_authority_rejected rejected ->
    Causal_origin.Verification_followup
      { task_id = rejected.car_task_id
      ; verification_id = rejected.car_verification_id
      ; origin_turn_ref = verification_origin rejected.car_verification_id
      }
  | Keeper_event_queue.Delegate_completed dc ->
    Causal_origin.Delegate_completion
      { child_keeper = dc.dc_keeper
      ; operation_id = dc.dc_operation_id
      }
  | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_routing_pending _ ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Board_signal
      ; event_id = stimulus.post_id
      }
  | Keeper_event_queue.Board_attention ba ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Board_attention
      ; event_id = ba.candidate_id
      }
  | Keeper_event_queue.Bootstrap ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Bootstrap
      ; event_id = stimulus.post_id
      }
  | Keeper_event_queue.Tool_result_ready tr ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Tool_result_ready
      ; event_id = tr.tr_receipt_id
      }
  | Keeper_event_queue.Connector_attention ca ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Connector_attention
      ; event_id = ca.event_id
      }
  | Keeper_event_queue.Hitl_resolved hr ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Hitl_resolved
      ; event_id = hr.approval_id
      }
  | Keeper_event_queue.Ask_answered aa ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Ask_answered
      ; event_id = aa.ask_id
      }
  | Keeper_event_queue.Task_cancelled tc ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Task_cancelled
      ; event_id = tc.tc_task_id
      }
  | Keeper_event_queue.Workspace_message wm ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Workspace_message
      ; event_id = wm.wmsg_request_id
      }
  | Keeper_event_queue.Fork_completed fc ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Fork_completed
      ; event_id = fc.fk_id
      }
  | Keeper_event_queue.Check_run_finished cr ->
    Causal_origin.Event_wake
      { wake_kind = Causal_origin.Check_run_finished
      ; event_id = cr.cr_run_id
      }

let of_turn ?origin_turn_ref ?(verification_origin = fun _ -> None) ~opening
    ~speaker ~approval_admission () =
  match opening with
  | Keeper_turn_opening.Cadence -> Causal_origin.Autonomous_cadence
  | Keeper_turn_opening.Message _ ->
    let operation_id = operation_id_of_admission approval_admission in
    (match Keeper_turn_principal.asked_by speaker with
     | Keeper_input_speaker.Person person ->
       origin_of_person ~origin_turn_ref ~operation_id person
     | Keeper_input_speaker.Host_prompt
         (Keeper_input_speaker.Request_sent_again { requested_by; request = _ }) ->
       origin_of_person ~origin_turn_ref ~operation_id requested_by
     | Keeper_input_speaker.Host_prompt
         (Keeper_input_speaker.Autonomous_wake _
         | Keeper_input_speaker.Official_client_resume) ->
       Causal_origin.Direct_message { channel = "host"; operation_id })
  | Keeper_turn_opening.Woken [] -> Causal_origin.Autonomous_cadence
  | Keeper_turn_opening.Woken (primary :: _) ->
    origin_of_stimulus ~verification_origin primary
