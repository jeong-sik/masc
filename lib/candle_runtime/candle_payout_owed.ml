(* See candle_payout_owed.mli. *)

open Result.Syntax

let row ~at ~goal_id ~(verdict : Goal_verification.verdict)
  ~(confirmation : Goal_verification.confirmation) ~passed_at =
  let* confirmed_at =
    Candle_stamp.copied ~what:"the confirmation's confirmed_at" confirmation.confirmed_at
  in
  Ok
    { Candle_event.at
    ; body =
        Candle_event.Payout_owed
          { goal_id; request_id = verdict.request_id
          ; verification_run_id = verdict.verification_run_id; passed_at; confirmed_at }
    }
;;

(* Whether it wrote the row. *)
let write ~now (config : Workspace_utils_backend_setup.config) ~goal_id verdict confirmation =
  Result.map_error
    (Candle_ledger.update_error_to_string Fun.id)
    (Candle_ledger.update ~base_path:config.base_path (fun view ->
       match
         Candle_payout.owed_pass
           ~goal_id
           ~request_id:verdict.Goal_verification.request_id
           ~verification_run_id:verdict.verification_run_id
           ~passed_at:verdict.recorded_at
           (Candle_ledger.goal_events view ~goal_id)
       with
       | None -> Ok ([], false)
       | Some passed_at ->
         let* at = Candle_stamp.at ~now in
         let* owed = row ~at ~goal_id ~verdict ~confirmation ~passed_at in
         Ok ([ owed ], true)))
;;

let record ~now (config : Workspace_utils_backend_setup.config) (goal : Goal_store.goal) verdict
      confirmation =
  let refused detail =
    "candle payout owed: " ^ detail
    ^ "; human confirmation may already be recorded; repair the reported problem, inspect the same proof and confirm again"
  in
  match Candle_status.for_recording ~base_path:config.base_path with
  | Candle_status.Recording_off -> Ok false
  | Candle_status.Recording_disabled { reason } ->
    Error (refused ("configuration unavailable: " ^ reason))
  | Candle_status.Recording_unavailable { reason } ->
    Error (refused ("ledger recovery unavailable: " ^ reason))
  | Candle_status.Recording_enabled _ ->
    Result.map_error refused (write ~now config ~goal_id:goal.id verdict confirmation)
;;

(* The run whose confirmation completed the Goal. A confirmation without its
   phase completed nothing: the operator confirms again. *)
let completed_by config (goal : Goal_store.goal) =
  match goal.phase with
  | Goal_phase.Executing | Goal_phase.Verifying | Goal_phase.Awaiting_confirmation
  | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _ -> Ok None
  | Goal_phase.Completed ->
    let* record = Goal_verification.get_record_authoritative config ~goal_id:goal.id in
    (match record with
     | Some { Goal_verification.completion = Goal_verification.Human_confirmed (verdict, confirmation); _ } ->
       Ok (Some (verdict, confirmation))
     | None
     | Some
         { completion =
             ( Goal_verification.Completion_idle | Goal_verification.Proof_pending _
             | Goal_verification.Proof_proven _ | Goal_verification.Proof_refuted _ )
         ; _
         } -> Ok None)
;;

let record_later_run ~now config goal_id =
  match Goal_store.find_goal config ~goal_id with
  | Goal_store.Goal_absent -> Ok ()
  | Goal_store.Store_unavailable unavailable -> Error (Goal_store.unavailable_to_string unavailable)
  | Goal_store.Goal_found goal ->
    let* run = completed_by config goal in
    (match run with
     | None -> Ok ()
     | Some (verdict, confirmation) ->
       Result.map (fun (_ : bool) -> ()) (write ~now config ~goal_id verdict confirmation))
;;

let record_later_runs ~now (config : Workspace_utils_backend_setup.config) =
  match Candle_status.for_recording ~base_path:config.base_path with
  | Candle_status.Recording_off | Candle_status.Recording_disabled _
  | Candle_status.Recording_unavailable _ -> Ok ()
  | Candle_status.Recording_enabled _ ->
    let* view =
      Result.map_error Candle_ledger.read_error_to_string (Candle_ledger.read ~base_path:config.base_path)
    in
    (* One Goal's failure does not keep the others, or the open payouts of this
       pass, from their turn. *)
    let failures =
      List.filter_map
        (fun goal_id ->
           match record_later_run ~now config goal_id with
           | Ok () -> None
           | Error detail -> Some (goal_id ^ ": " ^ detail)
           | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
           | exception exn -> Some (goal_id ^ ": unexpected exception: " ^ Printexc.to_string exn))
        (Candle_ledger.may_owe_another view)
    in
    (match failures with
     | [] -> Ok ()
     | _ :: _ -> Error (String.concat "; " failures))
;;
