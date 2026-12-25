module Q = Keeper_event_queue
module State = Keeper_event_queue_state
module Owner = Keeper_event_queue_owner_lock
module Laws = Keeper_event_queue_transition_laws.Verdict
module Archive = Keeper_event_queue_transition_laws.VerdictArchive

type admission = Insert | Resume | Confirm

type retained_verdict = No_record | Forwarded_only | Incomplete_transfers | Delivered

let digest fields =
  fields |> List.map (fun s -> `String s) |> (fun fields -> `List fields)
  |> Yojson.Safe.to_string |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex

(* The owner directory already holds the authoritative snapshot. No new
   parent must be created during projection. The filename and content reveal
   no Task, operator, producer or rejection text. *)
let key owner post_id =
  digest [ "masc.keeper.task-verdict.v1"; Keeper_id.Keeper_name.to_string (Owner.keeper_name owner);
           post_id ]

let path ~owner ~directory ~post_id =
  Filename.concat directory ("task-verdict-" ^ key owner post_id ^ ".sha256")

let fingerprint (source : Q.stimulus) =
  (* Arrival time and urgency are queue observations. A previous release
     issued Immediate approvals. Preserve the original queue row on replay. *)
  let normalized = {source with urgency = Q.Low; arrived_at = 0.} in
  let payload = Agent_core_sha256.to_hex (State.source_snapshot_ref normalized) in
  if Float.is_finite source.arrived_at then payload
  else
    (* Displacing an invalid legacy completion must keep that post in
       conflict after the full receipt has left the snapshot. *)
    digest ["masc.keeper.task-verdict.invalid-time.v1"; payload]

let signature owner (source : Q.stimulus) =
  digest [key owner source.post_id; fingerprint source] ^ "\n"

let kind (source : Q.stimulus) =
  match source.payload with
  | Q.Task_outcome outcome -> Some (State.Source_task_outcome, Q.task_outcome_post_id outcome)
  | Q.Completion_authority_rejected rejection ->
    Some (State.Source_completion_authority_rejected,
          Q.completion_authority_rejection_post_id rejection)
  | Q.Board_signal _ | Q.Board_routing_pending _ | Q.Board_attention _ | Q.Bootstrap
  | Q.Tool_result_ready _ | Q.Schedule_due _ | Q.Connector_attention _
  | Q.Hitl_resolved _ | Q.Ask_answered _ | Q.Task_cancelled _ | Q.Workspace_message _
  | Q.Delegate_completed _ | Q.Composition_completed _ | Q.Check_run_finished _ | Q.Fork_completed _
  | Q.Patchbay_event _ -> None

let is_verdict (receipt : State.transition_receipt) =
  Option.is_some (kind (State.transition_source receipt.transition))

let forwarded owner (source : Q.stimulus) =
  digest ["masc.keeper.task-verdict.forwarded.v1"; key owner source.post_id; fingerprint source] ^ "\n"

let read ~owner path =
  Fs_compat.load_owned_regular_file ~ownership_root:(Owner.base_path owner) path
  |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string

let receipt ~owner ~directory (source : Q.stimulus) =
  let open Result.Syntax in
  let+ previous = read ~owner (path ~owner ~directory ~post_id:source.post_id) in
  match previous with
  | None -> Archive.Missing
  | Some bytes when String.equal bytes (signature owner source) -> Archive.Finished
  | Some bytes when String.equal bytes (forwarded owner source) -> Archive.Forwarded
  | Some _ -> Archive.Invalid

let store ~save ~forward ~owner ~directory (source : Q.stimulus) =
  let open Result.Syntax in
  match kind source with
  | None -> Ok ()
  | Some (_, post_id) when not (String.equal post_id source.post_id) ->
    Error "verdict transition post does not match its payload"
  | Some (_, post_id) ->
    let* prior = receipt ~owner ~directory source in
    (* Re-issue the strict save even when retaining an earlier digest.
       Its rename may have been visible before a failed parent sync. *)
    let save path bytes =
      (* A retained ledger can outlive its queue files. The strict queue
         checkpoint following import confirms the directory ancestors. *)
      let* () =
        try Ok (Fs_compat.mkdir_p directory) with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn) in
      save path bytes in
    match Archive.store prior forward with
    | Missing | Invalid -> Error "conflicting Task verdict receipt"
    | Forwarded -> save (path ~owner ~directory ~post_id) (forwarded owner source)
    | Finished -> save (path ~owner ~directory ~post_id) (signature owner source)

let import_history ?(save = Fs_compat.save_file_atomic_strict) ~owner ~directory source = function
  | No_record -> Ok ()
  | Forwarded_only | Incomplete_transfers -> store ~save ~forward:true ~owner ~directory source
  | Delivered -> store ~save ~forward:false ~owner ~directory source

let record ~owner ~directory (receipt : State.transition_receipt) =
  let forward = match receipt.transition with
    | Transfer_accepted _ -> true
    | Cancel_accepted _ | Ack_source_terminal _ -> false in
  store ~save:Fs_compat.save_file_atomic_strict ~forward ~owner ~directory
    (State.transition_source receipt.transition)

let return_path ~owner ~directory post_id =
  Filename.concat directory ("task-verdict-return-" ^ key owner post_id ^ ".sha256")

let return_signature ~owner ~arrival (transfer : State.accepted_transfer) =
  digest [ "masc.keeper.task-verdict.return.v1"; key owner transfer.source.post_id
         ; Int64.to_string arrival; Agent_core_sha256.to_hex (State.source_snapshot_ref transfer.source)
         ; transfer.from_keeper; transfer.operator_operation_id
         ; Int64.to_string transfer.source_incarnation
         ; Keeper_id.Trace_id.to_string transfer.target_trace_id ] ^ "\n"

let inspect source_kind (source : Q.stimulus) state =
  let observe ~terminal (candidate : Q.stimulus) =
    let target = String.equal candidate.post_id source.post_id in
    (* A retry may differ in time and priority. It cannot turn an
       unusable stored source into evidence for a Workspace ACK. *)
    let exact = target && Result.is_ok (Keeper_verdict_input.check candidate)
        && Q.stimulus_identity_equal source {candidate with urgency = source.urgency} in
    Laws.observe target exact terminal
  in
  let candidates = List.filter (fun (entry : State.pending_selection) ->
      String.equal entry.source.post_id source.post_id) (State.pending_selections state) in
  let pending = List.fold_left (fun acc (entry : State.pending_selection) ->
      Laws.combine acc (observe ~terminal:false entry.source)) Laws.Absent candidates in
  (* A returning verdict has an exact receiving binding. The operator may
     subsequently change priority. Its arrival and payload stay fixed.
     Compare only local generations, never the remote sender's revision. *)
  let returned = match candidates with
    | [entry] when pending = Laws.Pending -> Some entry
    | [] | [_] | _ :: _ :: _ -> None in
  let add (past, received) evidence earlier =
    let received = match received with
      | Some (entry : State.pending_selection) when evidence = Laws.Settled && not (earlier entry.admitted_revision) -> None
      | Some _ | None -> received in
    Laws.combine past evidence, received in
  let full (receipt : State.transition_receipt) acc candidate =
    let prior = receipt.transition in
    let earlier revision = match prior with
      | Transfer_accepted t -> Int64.compare t.source_incarnation revision < 0
      | Cancel_accepted _ | Ack_source_terminal _ -> false in
    add acc (observe ~terminal:true candidate) earlier in
  let outbox = List.fold_left (fun acc (entry : State.outbox_entry) ->
      List.fold_left (full entry.receipt) acc entry.stimuli) (Laws.Absent, returned) (State.transition_outbox state) in
  let past, received = List.fold_left (fun acc -> function
    | State.Current_receipt r -> full r acc (State.transition_source r.transition)
    | State.Projected_witness witness ->
      let target = String.equal witness.post_id source.post_id in
      let exact = target && Float.is_finite witness.source_arrived_at
          && source_kind = witness.source_kind
          && String.equal witness.source_ref
               (Agent_core_sha256.to_hex
                  (State.source_snapshot_ref {source with urgency = witness.urgency;
                                                          arrived_at = witness.source_arrived_at})) in
      let earlier revision = match witness.kind with
        | Projected_transfer _ -> Int64.compare witness.source_incarnation revision < 0
        | Projected_cancel _ | Projected_turn_completed
        | Projected_hitl_terminal -> false in
      add acc (Laws.observe target exact true) earlier)
    outbox (State.projected_dispositions state) in
  pending, past, received

let return_matches ~owner ~directory state (entry : State.pending_selection) =
  let open Result.Syntax in
  let+ marker = read ~owner (return_path ~owner ~directory entry.source.post_id) in
  match marker with
  | Some bytes -> List.exists (fun (t : State.accepted_transfer) ->
      Keeper_event_queue_time.exact { t.source with urgency = entry.source.urgency } entry.source &&
      String.equal bytes (return_signature ~owner ~arrival:entry.arrival t))
      (State.accepted_transfer_projections state)
  | None -> false

let confirm_return ~owner ~directory state entry =
  let open Result.Syntax in
  let* matches = return_matches ~owner ~directory state entry in
  if not matches then Ok false
  else
    let+ () = Fs_compat.sync_file_and_parent_strict
        (return_path ~owner ~directory entry.source.post_id) in
    true

(* Plan under the target lock. Preflight discards the returned write.
   For a new binding to an existing entry only the current snapshot can
   authenticate a return marker. The proposed binding has no standing yet. *)
let plan_incoming ~owner ~directory ~retained_verdict ~current ~next ~inserted
      (transfer : State.accepted_transfer) =
  let open Result.Syntax in
  let source = transfer.source in
  let unchanged () = Ok () in
  let* () = Keeper_verdict_input.check source in
  match kind source with
  | None -> Ok unchanged
  | Some (source_kind, post_id) ->
    let* digest = receipt ~owner ~directory source in
    let pending, past, candidate = inspect source_kind source next in
    let* retained =
      (* A pre-upgrade completion can survive only in the ledger, even
         if the queue or its digest still records a transfer. *)
      match digest with
      | Missing | Forwarded -> retained_verdict source
      | Finished | Invalid -> Ok No_record in
    let prior = match retained with
      | No_record -> digest
      | Forwarded_only -> Archive.Forwarded
      | Delivered | Incomplete_transfers -> Archive.Finished in
    let* eligible = match candidate with
      | None -> Ok false
      | Some _ when inserted -> Ok true
      | Some entry when prior = Archive.Forwarded || past = Laws.Settled ->
        return_matches ~owner ~directory current entry
      | Some _ -> Ok false in
    let ensure_history () =
      if digest = Archive.Forwarded then Fs_compat.sync_file_and_parent_strict
          (path ~owner ~directory ~post_id)
      else import_history ~owner ~directory source retained in
    let module Plan = Keeper_event_queue_transition_laws.TransferAdmission in
    match Plan.plan inserted eligible prior pending past, candidate with
    | No_marker, _ -> Ok unchanged
    | Save_return, Some entry ->
      Ok (fun () ->
        let* () = ensure_history () in
        Fs_compat.save_file_atomic_strict (return_path ~owner ~directory post_id)
          (return_signature ~owner ~arrival:entry.arrival transfer))
    | Confirm_return, Some _ ->
      Ok (fun () ->
        let* () = ensure_history () in
        Fs_compat.sync_file_and_parent_strict (return_path ~owner ~directory post_id))
    | (Confirm_return | Save_return), None | Refuse, _ ->
      Error "transferred verdict conflicts with prior delivery"

let classify ?(sync_receipt = Fs_compat.sync_file_and_parent_strict)
      ~owner ~directory (source : Q.stimulus) state =
  let open Result.Syntax in
  let* () = Keeper_verdict_input.check source in
  match kind source with
  | None -> Error "Task verdict required"
  | Some (source_kind, _) ->
    let* prior = receipt ~owner ~directory source in
    let pending, past, candidate = inspect source_kind source state in
    let* received = match candidate with
      | Some entry when prior = Archive.Forwarded || past = Laws.Settled ->
        confirm_return ~owner ~directory state entry
      | Some _ | None -> Ok false in
    let sync outcome =
      (* A failed import may have renamed the digest before its directory
         sync failed. A previously confirmed queue cannot certify this file. *)
      let+ () = sync_receipt (path ~owner ~directory ~post_id:source.post_id) in
      outcome in
    match Archive.route prior received pending past with
    | Ordinary Insert -> Ok Insert
    | Ordinary Resume -> Ok Resume
    | Ordinary Confirm_queue -> Ok Confirm
    | Ordinary Sync_digest -> sync Confirm
    | Sync_return -> sync Resume
    | Ordinary Withhold -> Error "conflicting Task verdict or queue evidence"
