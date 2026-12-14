module Q = Keeper_event_queue

let board (signal : Q.board_stimulus) =
  Option.fold ~none:true ~some:Float.is_finite signal.updated_at
  && match signal.kind with
     | Post_updated { content_updated_at } -> Float.is_finite content_updated_at
     | Post_created | Comment_added _ | Reaction_changed _ | Vote_cast _ -> true

let finite (event : Q.stimulus) =
  Float.is_finite event.arrived_at
  && match event.payload with
     | Schedule_due wake -> Float.is_finite wake.due_at
     | Board_signal signal | Board_routing_pending signal
     | Board_attention { signal; _ } -> board signal
     | Bootstrap | Tool_result_ready _ | Fusion_completed _ | Connector_attention _
     | Hitl_resolved _ | Ask_answered _ | Completion_authority_rejected _
     | Task_cancelled _ | Workspace_message _ | Delegate_completed _
     | Composition_completed _ | Owned_job_completed _ | Task_outcome _
     | Patchbay_event _ -> true
