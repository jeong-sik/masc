open Result.Syntax

type turn =
  | Not_started
  | Taken_without_turn of float
  | Started of float
  | Finished of
      { at : float
      ; disposition : Keeper_reaction_ledger.Turn_disposition.t
      }
  | Cancelled of float

let turn_of_evidence (evidence : Keeper_reaction_ledger.event_queue_reaction_evidence) =
  let started = Option.map (fun at -> at, Started at) evidence.turn_started_recorded_at in
  let finished =
    match evidence.turn_finished, evidence.turn_finished_recorded_at with
    | Some disposition, Some at -> Some (at, Finished { at; disposition })
    | None, _ | _, None -> None
  in
  let cancelled =
    Option.map (fun at -> at, Cancelled at) evidence.event_queue_cancelled_recorded_at
  in
  let later earlier fact =
    match earlier, fact with
    | None, fact -> fact
    | earlier, None -> earlier
    | Some (before, _), Some (at, _) -> if Float.compare at before < 0 then earlier else fact
  in
  match
    List.fold_left later None [ started; finished; cancelled ],
    evidence.event_queue_ack_recorded_at
  with
  | Some (_, turn), _ -> turn
  | None, Some at -> Taken_without_turn at
  | None, None -> Not_started

let turn ~base_path ~keeper_name ~ask ~answered_at =
  let stimulus_id =
    Keeper_reaction_ledger.stimulus_id_of_event_queue
      (Keeper_ask_answer_wake.answer_pointer ~answered_at ask)
  in
  match
    (* The read waits for the Keeper's evidence lock. In a pool job that wait
       would hold a pool worker. *)
    Eio_guard.run_in_systhread ~label:__FUNCTION__ (fun () ->
      Keeper_reaction_ledger.event_queue_reaction_evidence_result ~base_path ~keeper_name
        ~stimulus_id)
  with
  | Ok (Keeper_reaction_ledger.Evidence_complete evidence) -> Ok (turn_of_evidence evidence)
  | Ok (Keeper_reaction_ledger.Evidence_quarantined { first_reason; evidence = _ }) ->
    Error (Keeper_reaction_ledger.row_quarantine_reason_to_string first_reason)
  | Error error ->
    Error (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string error)

type tool_call =
  { tool : string
  ; at : float
  }

type tool_results =
  { succeeded : int
  ; failed : int
  ; unconfirmed : int
  ; latest : tool_call option
  }

let no_results = { succeeded = 0; failed = 0; unconfirmed = 0; latest = None }

let add_call results (call : tool_call) (outcome : Tool_result.recorded_call_outcome) =
  let latest =
    match results.latest with
    | Some seen when Float.compare seen.at call.at > 0 -> results.latest
    | Some _ | None -> Some call
  in
  match outcome with
  | Recorded_succeeded -> { results with succeeded = results.succeeded + 1; latest }
  | Recorded_failed -> { results with failed = results.failed + 1; latest }
  | Recorded_deferred | Recorded_unsettled | Recorded_malformed ->
    { results with unconfirmed = results.unconfirmed + 1; latest }

(* [None]: the row records a value the log keeps under the answer without a
   tool having run, so it has no execution of its own. *)
let call_of_row row =
  let field name =
    match row with
    | `Assoc fields -> List.assoc_opt name fields
    | _ -> None
  in
  match field "physical_execution_id", field "tool", field "ts" with
  | None, _, _ -> Ok None
  | Some (`String execution), Some (`String tool), Some (`Float at) ->
    Ok (Some (execution, { tool; at }))
  | Some _, _, _ -> Error "a tool-call row for this answer is damaged"

let tool_results ~base_path ~keeper_name ~ask_id ~answered_at =
  let* source_id =
    Option.to_result ~none:"the answer has no usable time"
      (Keeper_ask.answer_source_id ~ask_id ~answered_at)
  in
  match Keeper_tool_call_log.configured_masc_root (), Keeper_tool_call_log.store () with
  | Some root, Some store
    when String.equal root (Common.masc_dir_from_base_path ~base_path) ->
    (* The index waits for its lock on this fiber and reads on a thread of its
       own. In a pool job that wait would hold a pool worker. *)
    Keeper_tool_call_index.fold_by_answer_source ~store ~keeper_name ~source_id
      ~init:(no_results, Set_util.StringSet.empty)
      ~f:(fun (results, seen) row ->
        let* call = call_of_row row in
        match call with
        | None -> Ok (results, seen)
        | Some (execution, _) when Set_util.StringSet.mem execution seen ->
          Error "the tool-call log repeats an execution"
        | Some (execution, call) ->
          Ok
            ( add_call results call (Tool_result.recorded_call_outcome row)
            , Set_util.StringSet.add execution seen ))
    |> Result.map fst
  | (Some _ | None), (Some _ | None) ->
    Error "the tool-call log is not open for this workspace"
