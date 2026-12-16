module Q = Keeper_event_queue
module Snapshot = Keeper_queue_operation_laws.Snapshot

(* The order is fixed by the payload. Numeric comparison alone equates
   positive and negative zero, which have different JSON addresses. *)
let clocks (event : Q.stimulus) =
  let board (signal : Q.board_stimulus) =
    let content =
      match signal.kind with
      | Post_updated { content_updated_at } -> [content_updated_at]
      | Post_created | Comment_added _ | Reaction_changed _ | Vote_cast _ -> []
    in
    match signal.updated_at with None -> content | Some t -> t :: content
  in
  event.arrived_at ::
  match event.payload with
  | Schedule_due wake -> [wake.due_at]
  | Board_signal signal | Board_routing_pending signal
  | Board_attention { signal; _ } -> board signal
  | Bootstrap | Tool_result_ready _ | Fusion_completed _ | Connector_attention _
  | Hitl_resolved _ | Ask_answered _ | Completion_authority_rejected _
  | Task_cancelled _ | Workspace_message _ | Delegate_completed _
  | Composition_completed _ | Owned_job_completed _ | Check_run_finished _ | Fork_completed _ | Task_outcome _
  | Patchbay_event _ -> []

let finite event = List.for_all Float.is_finite (clocks event)

let same_clock a b =
  Int64.equal (Int64.bits_of_float a) (Int64.bits_of_float b)
  || (Float.is_nan a && Float.is_nan b)

let same_fields left right = Stdlib.compare left right = 0

let retained left right =
  left == right || Snapshot.retained same_fields clocks same_clock left right

let exact = Snapshot.exact same_fields clocks same_clock finite
