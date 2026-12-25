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

let for_occurrence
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
  let wake : Keeper_event_queue.scheduled_wake =
    { occurrence_id
    ; schedule_instance_id = request.schedule_instance_id
    ; schedule_id = request.schedule_id
    ; due_at
    ; payload_digest = Schedule_domain.payload_digest request.payload
    ; title; message; result_delivery
    }
  in
  Ok (keeper_name,
      { Keeper_event_queue.post_id = occurrence_id; urgency; arrived_at
      ; payload = Keeper_event_queue.Schedule_due wake })
;;


let verify_source ~(expected : Keeper_event_queue.stimulus) durable =
  let module State = Keeper_event_queue_state in
  let module Q = Keeper_event_queue in
  let post_id, urgency, arrived_at, matches, surface =
    match durable with
    | State.Full_source source ->
      source.post_id, source.urgency, source.arrived_at, Keeper_event_queue_time.exact source, "full"
    | State.Compact_source witness ->
      let matches source =
        Keeper_event_queue_time.finite source
        && String.equal (Agent_core_sha256.to_hex (State.source_snapshot_ref source)) witness.source_ref
      in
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
