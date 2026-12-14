module Q = Keeper_event_queue
module State = Keeper_event_queue_state
module Owner = Keeper_event_queue_owner_lock
module Laws = Keeper_event_queue_transition_laws.Verdict

type admission = Insert | Resume | Confirm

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
  State.source_snapshot_ref normalized

let signature owner (source : Q.stimulus) =
  digest [key owner source.post_id; fingerprint source] ^ "\n"

let kind (source : Q.stimulus) =
  match source.payload with
  | Q.Task_outcome outcome -> Some (State.Source_task_outcome, Q.task_outcome_post_id outcome)
  | Q.Completion_authority_rejected rejection ->
    Some (State.Source_completion_authority_rejected,
          Q.completion_authority_rejection_post_id rejection)
  | Q.Board_signal _ | Q.Board_routing_pending _ | Q.Board_attention _ | Q.Bootstrap
  | Q.Tool_result_ready _ | Q.Fusion_completed _ | Q.Schedule_due _ | Q.Connector_attention _
  | Q.Hitl_resolved _ | Q.Ask_answered _ | Q.Task_cancelled _ | Q.Workspace_message _
  | Q.Delegate_completed _ | Q.Composition_completed _ | Q.Owned_job_completed _ -> None

let is_verdict (receipt : State.transition_receipt) =
  Option.is_some (kind (State.transition_source receipt.transition))

let receipt ~owner ~directory (source : Q.stimulus) =
  let open Result.Syntax in
  let path = path ~owner ~directory ~post_id:source.post_id in
  let* previous = Fs_compat.load_owned_regular_file ~ownership_root:(Owner.base_path owner) path
    |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string in
  match previous with
  | None -> Ok Laws.Absent
  | Some bytes -> Ok (Laws.observe true (String.equal bytes (signature owner source)) true)

let import_terminal ?(save = Fs_compat.save_file_atomic_strict) ~owner ~directory (source : Q.stimulus) =
  let open Result.Syntax in
  match kind source with
  | None -> Ok ()
  | Some (_, post_id) when not (String.equal post_id source.post_id) ->
    Error "verdict transition post does not match its payload"
  | Some (_, post_id) ->
    let* prior = receipt ~owner ~directory source in
    match prior with
    | Laws.Conflict | Laws.Pending -> Error "conflicting Task verdict receipt"
    | Laws.Absent | Laws.Settled ->
      (* A visible receipt can be a retry after a failed parent sync.
         Cross the durability boundary again before the outbox can retire. *)
      save (path ~owner ~directory ~post_id) (signature owner source)

let record ~owner ~directory (transition : State.transition_receipt) =
  import_terminal ~owner ~directory (State.transition_source transition.transition)

let inspect source_kind (source : Q.stimulus) state =
  let add ~terminal acc (candidate : Q.stimulus) =
    let target = String.equal candidate.post_id source.post_id in
    let exact = target && Q.stimulus_identity_equal source
        {candidate with urgency = source.urgency} in
    Laws.combine acc (Laws.observe target exact terminal)
  in
  let pending = List.fold_left
      (fun acc (s : State.pending_selection) -> add ~terminal:false acc s.source)
      Laws.Absent (State.pending_selections state) in
  let outbox = List.fold_left
      (fun acc (entry : State.outbox_entry) ->
        List.fold_left (add ~terminal:true) acc entry.stimuli)
      pending (State.transition_outbox state) in
  List.fold_left (fun acc -> function
    | State.Current_receipt r -> add ~terminal:true acc (State.transition_source r.transition)
    | State.Projected_witness witness ->
      let target = String.equal witness.post_id source.post_id in
      let exact = target && source_kind = witness.source_kind
          && String.equal witness.source_ref
               (State.source_snapshot_ref {source with urgency = witness.urgency;
                                                       arrived_at = witness.source_arrived_at}) in
      Laws.combine acc (Laws.observe target exact true))
    outbox (State.projected_dispositions state)

let classify ?(sync_receipt = Fs_compat.sync_file_and_parent_strict)
      ~owner ~directory (source : Q.stimulus) state =
  let open Result.Syntax in
  match kind source with
  | None -> Error "Task verdict required"
  | Some (_, post_id) when not (String.equal post_id source.post_id) ->
    Error "verdict post does not match its payload"
  | Some (source_kind, _) ->
    let* prior = receipt ~owner ~directory source in
    let module Receipt = Keeper_event_queue_transition_laws.Receipt in
    match Receipt.route prior (inspect source_kind source state) with
    | Receipt.Insert -> Ok Insert
    | Receipt.Resume -> Ok Resume
    | Receipt.Confirm_queue -> Ok Confirm
    | Receipt.Sync_digest ->
      (* A failed import may have renamed the digest before its directory
         sync failed. A previously confirmed queue cannot certify this file. *)
      let+ () = sync_receipt (path ~owner ~directory ~post_id:source.post_id) in
      Confirm
    | Receipt.Withhold -> Error "conflicting Task verdict or queue evidence"
