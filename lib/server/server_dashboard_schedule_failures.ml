(* TEL-OK: a read of the schedule store and of the reaction ledgers of its
   newest wakes. A store that cannot be read is a value of the answer. *)

module Evidence = Schedule_wake_evidence

let iso_json = function
  | None -> `Null
  | Some ts -> `String (Masc_domain.iso8601_of_unix_seconds ts)
;;

(* A successful dispatch may still end in a failed Keeper turn. Use the
   resolved owner's ledger and the same precedence as the schedule detail
   and scheduleRunFailure in the dashboard. *)
let failed_turn_json evidence_snapshot wake =
  match Evidence.reaction_for_wake evidence_snapshot wake with
  | Some (Evidence.Observed (Keeper_reaction_ledger.Evidence_complete evidence)) ->
    let open Schedule_occurrence_consumption in
    let reading = reaction_reading_of_evidence evidence in
    let failed = Keeper_reaction_ledger.Turn_disposition.Failed in
    if evidence.turn_finished = Some failed && (reading = Turn_finished || reading = Consumed_ack)
    then
      Some
        (`Assoc
           [ "projection_status", `String (reaction_reading_to_string reading)
           ; ( "turn_finished_disposition"
             , `String (Keeper_reaction_ledger.Turn_disposition.to_string failed) )
           ; ( "turn_finished_recorded_at"
             , match evidence.turn_finished_recorded_at with
               | None -> `Null
               | Some ts -> `Float ts )
           ; "turn_finished_recorded_at_iso", iso_json evidence.turn_finished_recorded_at
           ])
    else None
  | None
  | Some (Evidence.Observed (Keeper_reaction_ledger.Evidence_quarantined _)
         | Evidence.Failed _ | Evidence.Not_captured) -> None
;;

let dispatch_failed (wake : Schedule_domain.wake_record) =
  match wake.settlement_kind with
  | Some (Cancelled_schedule | Orphaned_attempt) -> false
  | Some Process_interrupted -> true
  | None | Some (Accepted | Schedule_rejected | Occurrence_rejected
                 | Retryable_failure | Unsupported_payload) ->
    wake.status = Wake_failed
;;

let failure_row_json (request, wake, reaction) =
  let target, summary = Schedule_payload_projection.target_summary request in
  let text = function None -> `Null | Some value -> `String value in
  (* Reuse the wake codec for optional historical identities and settlements.
     Keep payloads, receipts and queue details out of the inbox response. *)
  let fields =
    Yojson.Safe.Util.to_assoc (Schedule_domain.wake_record_to_yojson wake)
    @ [ "finished_at_iso", iso_json wake.finished_at ]
  in
  let last_wake =
    List.filter
      (fun (key, _) ->
        match key with
        | "attempt_id" | "status" | "settlement_kind" | "finished_at"
        | "finished_at_iso" | "error" -> true
        | _ -> false)
      fields
  in
  `Assoc
    [ "schedule_id", `String request.schedule_id
    ; "schedule_instance_id", `String request.schedule_instance_id
    ; "status", `String (Schedule_domain.schedule_status_to_string request.status)
    ; "payload_target", text target
    ; "payload_summary", text summary
    ; "last_wake", `Assoc last_wake
    ; "keeper_reaction_evidence", Option.value ~default:`Null reaction
    ]
;;

let to_json ~caller config =
  let schema = "schema", `String "masc.dashboard.schedule_failures.v1" in
  match Schedule_store.read_state_result config with
  | Error error ->
    `Assoc
      [ schema
      ; "status", `String "unknown"
      ; "schedule_store_known", `Bool false
      ; ( "schedule_store_read_error"
        , `String ("schedule store read failed: " ^ Schedule_store.read_error_to_string error) )
      ]
  | Ok state ->
    let latest =
      List.filter_map
        (fun (request : Schedule_domain.schedule_request) ->
          if request.status = Cancelled then None
          else
            Schedule_store.last_wake_for_schedule_instance state
              ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id
            |> Option.map (fun wake -> request, wake))
        state.schedules
    in
    let snapshot = Evidence.capture ~config (List.map snd latest) in
    (* Judged once the failure is known. The judgement of a lane action waits
       while a lane is attached or detached, and a schedule that did not fail
       is no reason for the Inbox to wait. *)
    let failures =
      List.filter_map
        (fun (request, wake) ->
          let reaction = failed_turn_json snapshot wake in
          if (Option.is_some reaction || dispatch_failed wake)
             && Tool_schedule.schedule_readable_by ~config ~caller request
          then Some (request, wake, reaction)
          else None)
        latest
      |> List.stable_sort (fun (a, _, _) (b, _, _) -> Schedule_page.compare_requests a b)
      |> List.map failure_row_json
    in
    `Assoc
      [ schema
      ; "status", `String "ok"
      ; "schedule_store_known", `Bool true
      ; "requests", `List failures
      ]
;;
