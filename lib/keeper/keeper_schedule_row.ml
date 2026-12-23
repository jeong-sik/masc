module Tick = Patchbay_loop_laws.Tick

let origin ~own (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload with
  | Schedule_due wake -> Tick.Scheduled (own wake)
  | Patchbay_event event -> Tick.Carried event.pe_event_id
  | Bootstrap | Board_routing_pending _ | Board_signal _ | Board_attention _
  | Connector_attention _ | Hitl_resolved _ | Ask_answered _
  | Completion_authority_rejected _ | Task_cancelled _ | Workspace_message _
  | Delegate_completed _ | Composition_completed _ | Tool_result_ready _
  | Check_run_finished _ | Fork_completed _ | Task_outcome _ -> Tick.Unrelated
;;

let left_by ?except config ~covers =
  let counts occurrence_id =
    not (Option.equal String.equal except (Some occurrence_id))
  in
  Schedule_store.read_state_result config
  |> Result.map_error Schedule_store.read_error_to_string
  |> Result.map (fun (ledger : Schedule_store.state) ->
    let tick (wake : Schedule_domain.wake_record) =
      if covers ~schedule_instance_id:wake.schedule_instance_id ~schedule_id:wake.schedule_id
      then (
        let occurrence_id =
          Schedule_occurrence_id.make
            ~schedule_instance_id:wake.schedule_instance_id
            ~schedule_id:wake.schedule_id
            ~due_at:wake.due_at
            ~payload_digest:wake.payload_digest
          |> Schedule_occurrence_id.to_string
        in
        if counts occurrence_id
        then Some (Patchbay_producer.schedule_tick_event_id ~occurrence_id)
        else None)
      else None
    in
    let ticks = List.filter_map tick ledger.wakes in
    fun (stimulus : Keeper_event_queue.stimulus) ->
      let own (wake : Keeper_event_queue.scheduled_wake) =
        covers ~schedule_instance_id:wake.schedule_instance_id ~schedule_id:wake.schedule_id
        && counts stimulus.post_id
      in
      Tick.of_schedule String.equal ticks (origin ~own stimulus))
;;
