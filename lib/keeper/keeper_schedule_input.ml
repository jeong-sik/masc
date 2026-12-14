open Result.Syntax

let keeper_queue_urgency_of_schedule_urgency = function
  | Schedule_supported_kinds.Keeper_wake_immediate -> Keeper_event_queue.Immediate
  | Schedule_supported_kinds.Keeper_wake_normal -> Keeper_event_queue.Normal
  | Schedule_supported_kinds.Keeper_wake_low -> Keeper_event_queue.Low
;;

let keeper_name payload =
  let* keeper_name =
    Schedule_payload_projection.body_required_string payload "keeper_name"
  in
  if Schedule_supported_kinds.valid_keeper_wake_target_name keeper_name
  then Ok keeper_name
  else
    Error
      (Schedule_supported_kinds.keeper_wake_target_name_error ~field:"keeper_name")
;;

let body_keeper_wake_urgency payload =
  let* raw = Schedule_payload_projection.body_optional_string payload "urgency" in
  match raw with
  | None -> Ok None
  | Some value ->
    let* urgency = Schedule_supported_kinds.keeper_wake_urgency_of_string value in
    Ok (Some urgency)
;;

let original_receipt (request : Schedule_domain.schedule_request) =
  let system = match request.source with
    | System_request -> true
    | Operator_request | Automated_request -> false in
  let actor = match request.requested_by.kind with
    | System -> true
    | Human_operator | Automated_actor -> false in
  let primary (r : Patchbay_engine.wake_receipt) =
    Patchbay_runtime.wake_requester_id ~patch_id:r.primary.ref_patch_id ~cable_id:r.primary.ref_cable_id in
  let matches (r : Patchbay_engine.wake_receipt) =
    if not r.steer then true else
    let once = match request.recurrence with
      | One_shot -> true
      | Interval _ | Daily _ | Cron _ -> false in
    let matched = match Schedule_payload_projection.wake_keeper_name request with
      | None -> false
      | Some keeper_name ->
          Patchbay_runtime.matches_wake_schedule ~keeper_name ~schedule_id:request.schedule_id
            ~due_at:request.due_at r in
    let valid time = Result.is_ok (Schedule_domain.valid_unix_seconds "deadline" time) in
    Patchbay_wake_laws.Issuance.original valid Float.equal once matched request.requested_at request.due_at in
  let* receipt = Schedule_payload_projection.patchbay_wake_receipt request in
  match Patchbay_wake_laws.Cue.intake String.equal primary matches system actor request.requested_by.id receipt with
  | Detached -> Ok None
  | Attached row -> Ok (Some row)
  | Wrong_cable -> Error "patchbay wake requester differs from its primary cable"
  | Wrong_schedule -> Error "patchbay steering cue differs from its original one-shot schedule"
;;

let for_routed_occurrence
      ~(patchbay_route : Patchbay_engine.schedule_wake option)
      ~(request : Schedule_domain.schedule_request)
      ~occurrence_id ~due_at ~arrived_at
  =
  let* kind, payload =
    Schedule_payload_projection.dispatch_view_detailed request
    |> Result.map_error Schedule_payload_projection.dispatch_rejection_message
  in
  let* () = match kind with
    | Schedule_payload_projection.Keeper_wake -> Ok ()
    | Schedule_payload_projection.Lane_act -> Error "schedule is not a keeper wake"
  in
  let* keeper_name = keeper_name payload in
  let* message = Schedule_payload_projection.body_required_string payload "message" in
  let* title = Schedule_payload_projection.body_optional_string payload "title" in
  let* result_delivery = Schedule_payload_projection.body_result_delivery payload in
  let* urgency = body_keeper_wake_urgency payload in
  (* DET-OK: absent schema-v1 urgency uses the dispatch contract default;
     invalid urgency was rejected by the shared decoder above. *)
  let urgency = urgency
    |> Option.value ~default:Schedule_supported_kinds.default_keeper_wake_urgency
    |> keeper_queue_urgency_of_schedule_urgency
  in
  let* route = Schedule_payload_projection.body_keeper_wake_route payload in
  let* patchbay, message = match route, patchbay_route with
    | Schedule_payload_projection.Patchbay_route, Some selected ->
        let event = Patchbay_producer.envelope
            (Schedule_due { schedule_id = request.schedule_id; occurrence_id; keeper_name; message }) in
        let receipt : Patchbay_engine.wake_receipt =
          { steer = false; primary = selected.primary_cable; also_via = selected.other_cables;
            active_via = selected.active_cables; event } in
        Ok (Some receipt, Patchbay_runtime.schedule_wake_message ~occurrence_id ~message)
    | Patchbay_route, None -> Error "Patchbay wake is missing its selected cables"
    | (Queue_route | Receipt_route _), Some _ -> Error "unexpected scheduled Patchbay route"
    | (Queue_route | Receipt_route _), None ->
      let+ receipt = original_receipt request in
      receipt, message
  in
  let wake : Keeper_event_queue.scheduled_wake =
    { patchbay; occurrence_id
    ; schedule_instance_id = request.schedule_instance_id
    ; schedule_id = request.schedule_id
    ; due_at
    ; payload_digest = Schedule_domain.payload_digest request.payload
    ; title; message; result_delivery
    }
  in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = occurrence_id; urgency; arrived_at; payload = Schedule_due wake } in
  match patchbay with
  | Some receipt when receipt.steer &&
      not (Float.equal due_at request.due_at &&
           Keeper_stimulus_wake_policy.exact_occurrence stimulus wake) ->
      Error "patchbay steering cue does not match its scheduled occurrence"
  | Some _ | None -> Ok (keeper_name, stimulus)
;;

let for_occurrence = for_routed_occurrence ~patchbay_route:None

let verify_source ~(expected : Keeper_event_queue.stimulus) durable =
  let module State = Keeper_event_queue_state in
  let module Q = Keeper_event_queue in
  let post_id, urgency, arrived_at, matches, surface =
    match durable with
    | State.Full_source source ->
      source.post_id, source.urgency, source.arrived_at, (( = ) source), "full"
    | State.Compact_source witness ->
      let matches source = String.equal (State.source_snapshot_ref source) witness.source_ref in
      witness.post_id, witness.urgency, witness.arrived_at, matches, "compact"
  in
  let restored =
    match Q.scheduled_wake expected with
    | Some wake
      when String.equal expected.post_id post_id
           && not (String.equal "" post_id)
           && String.equal post_id wake.occurrence_id
           && Float.is_finite arrived_at ->
      let current = {expected with urgency; arrived_at} in
      let legacy = match wake.result_delivery with
        | Some _ -> None
        | None -> Some {current with payload = Schedule_due {wake with occurrence_id = ""}} in
      Keeper_event_queue_transition_laws.Occurrence.restore matches current legacy
    | None | Some _ -> None
  in
  match restored with
  | Some row -> Ok row
  | None ->
    Error (Printf.sprintf "scheduled keeper wake %s source conflicts occurrence=%s" surface expected.post_id)
;;
