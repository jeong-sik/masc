open Result.Syntax
module Semantic = Keeper_semantic_execution
module Owner = Keeper_owner_registry
module Checkpoint = Keeper_checkpoint_store
module Snapshot = Keeper_repetition_snapshot
module Approvals = Keeper_receipt_wait_state_laws.Approvals

module Native = Keeper_official_client_session_store
type yield_source =
  | Captured_agent_core of Keeper_turn_history.snapshot
  | Returned_agent_core of Keeper_turn_history.t
  | Returned_official_client of { settled_session : Native.t; frame : Snapshot.t }
type authority =
  | Agent_core of Agent_core.Checkpoint.t
  | Official_client of Semantic.official_client_checkpoint
  | Told
      (* An earlier run of the request has the decision in its history. This
         one goes on from a place of its own and has the approval along. *)
type admission =
  { authority : authority
  ; mutable transmitted : bool
  ; obligation : Semantic.gate_obligation
  ; runtime_lane : Keeper_walk_order.deferred_runtime_lane option
  ; resolution : Keeper_event_queue.hitl_resolution
  }
let checkpoint value = match value.authority with Agent_core checkpoint -> Some checkpoint | Official_client _ | Told -> None
let official_client value = match value.authority with Official_client value -> Some value | Agent_core _ | Told -> None
let runtime_lane value = value.runtime_lane
let resolution value = value.resolution
let owner result = Result.map_error Owner.command_error_to_string result

(* [Ok None]: no stored approval answers this request, so nobody can decide
   it. *)
let observe ~base_path ~keeper_name (obligation : Semantic.gate_obligation) =
  let* observed = Keeper_approval_queue.observe_waiting_request ~base_path ~id:obligation.approval_id
    |> Result.map_error Keeper_approval_queue_result.storage_error_to_string in
  match observed with
  | None -> Ok None
  | Some observed ->
    let request = observed.waiting_request in
    if request.keeper_name <> keeper_name || request.tool_name <> obligation.tool_name
       || request.input_hash <> Agent_core_sha256.to_hex obligation.input_hash then Ok None
    else Ok (Some observed)

let bind ~base_path ~keeper_name approval_id =
  let* observed = Keeper_approval_queue.observe_waiting_request ~base_path ~id:approval_id
    |> Result.map_error Keeper_approval_queue_result.storage_error_to_string in
  match observed with
  | None -> Error "deferred Gate request is absent from durable authority"
  | Some observed ->
    let request = observed.waiting_request in
    if request.keeper_name <> keeper_name then Error "Gate request belongs to another Keeper"
    else
      let* input_hash = Agent_core_sha256.of_hex request.input_hash
        |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> "Gate input hash is invalid") in
      Semantic.gate_obligation ~approval_id ~tool_name:request.tool_name ~input_hash

(* A direct operation's session directory is its trace directory directly under
   the session root; the admitted directory must be that one. *)
let check_session_dir ~config ~session_dir ~session_id =
  if String.equal session_dir (Keeper_fs.keeper_session_dir config session_id) then Ok ()
  else Error "Gate session directory does not match its checkpoint identity"

let retained ~config ~operation_id ~reference =
  let session_dir = Keeper_fs.keeper_session_dir config
    (Keeper_id.Trace_id.to_string reference.Keeper_checkpoint_ref.trace_id) in
  let* original = Checkpoint.load_retained_exact_snapshot ~session_dir ~reference
    |> Result.map_error (fun _ -> "original Gate checkpoint is not retained") in
  let checkpoint = Checkpoint.exact_snapshot_checkpoint original in
  let* frame = Keeper_repetition_scope.load checkpoint.context |> Result.map_error Snapshot.error_to_string in
  match Snapshot.active frame with
  | Some scope when Keeper_execution_scope_id.equal scope (Keeper_execution_scope_id.direct_operation operation_id) ->
    Ok original
  | Some _ | None -> Error "retained checkpoint does not own this original direct operation"

type left_to_next_turn =
  | Conversation_elsewhere of string
  | Could_not_go_on of string

let could_not_go_on result = Result.map_error (fun why -> Could_not_go_on why) result

let current_with_original ~config ~operation_id ~session_dir ~session_id (waiting : Semantic.gate_wait) =
  let* () = check_session_dir ~config ~session_dir ~session_id |> could_not_go_on in
  let* reference = match waiting.checkpoint with Semantic.Agent_core value -> Ok value
    | Semantic.Official_client _ ->
      Error (Could_not_go_on "official-client Gate has no Agent Core checkpoint") in
  let* original = retained ~config ~operation_id ~reference |> could_not_go_on in
  let* current = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
    |> Result.map_error (fun _ -> Could_not_go_on "current Keeper checkpoint is unavailable") in
  let original_checkpoint = Checkpoint.exact_snapshot_checkpoint original in
  let current_checkpoint = Checkpoint.exact_snapshot_checkpoint current in
  if not (List_util.is_prefix ~equal:( = ) original_checkpoint.messages current_checkpoint.messages) then
    Error (Conversation_elsewhere
      "the Keeper's history no longer begins with the messages this request stopped at")
  else
    let frame_error result = Result.map_error Snapshot.error_to_string result |> could_not_go_on in
    let* source = Keeper_repetition_scope.load original_checkpoint.context |> frame_error in
    let* target = Keeper_repetition_scope.load current_checkpoint.context |> frame_error in
    let* frame = Snapshot.restore_scope ~scope:(Keeper_execution_scope_id.direct_operation operation_id) ~source ~target
      |> frame_error in
    let context = Agent_core.Context.copy current_checkpoint.context ~eio:true in
    Keeper_repetition_scope.save context frame;
    Ok (current, {current_checkpoint with context})

let resolution_of_observation obligation = function
  | Keeper_approval_queue_rules_types.Decision.Approve ->
    {Semantic.obligation; decision=Semantic.Gate_approved}
  | Keeper_approval_queue_rules_types.Decision.Reject detail ->
    {Semantic.obligation; decision=Semantic.Gate_denied detail}

(* A turn that a server stop cut on another client still holds the store's
   first place. It is closed before the request's own conversation is read. *)
let validate_native ~base_path ~keeper_name checkpoint =
  let* expected =
    Native.load_reconciled_for_runtime
      ~base_path
      ~keeper_name
      ~client_kind:checkpoint.Semantic.client_kind
      ~runtime_id:checkpoint.runtime_id
      ~current_owner_epoch:(Native.process_epoch ())
      ~required_at:(Time_compat.now ())
    |> Result.map_error Agent_core.Error.to_string
    |> could_not_go_on
  in
  Native.validate_continuation ~checkpoint ~expected ~client_kind:checkpoint.Semantic.client_kind
    ~runtime_id:checkpoint.runtime_id ~tool_surface_sha256:checkpoint.tool_surface_sha256
  |> Result.map_error (fun why -> Conversation_elsewhere why)

let capture_native ~operation_id ~(settled_session : Native.t) ~frame =
  match settled_session with
  | {Native.phase=Native.Settled {session_id;turn_id};client_kind;runtime_id;tool_surface_sha256;_} ->
    (match Snapshot.active frame with
     | Some scope when Keeper_execution_scope_id.equal scope (Keeper_execution_scope_id.direct_operation operation_id) ->
       Ok {Semantic.client_kind;runtime_id;session_id;turn_id;tool_surface_sha256;frame}
     | Some _ | None -> Error "official-client Gate yield belongs to another operation")
  | {Native.phase=(Native.Ready | Native.Start _ | Native.Active _ | Native.Turn_inflight _ | Native.Recovery_required _);_} ->
    Error "official-client Gate producer has no settled native authority"

let confirm_retention installation =
  installation
  |> Checkpoint.require_confirmed_installation
  |> Result.map ignore
  |> Result.map_error (fun _ -> "Gate checkpoint retention is not durably confirmed")

let capture_preparation ~source ~config ~operation_id ~session_dir ~session_id () =
  let* () = check_session_dir ~config ~session_dir ~session_id in
  let* source, snapshot = match source with
    | Returned_official_client {settled_session;frame} ->
      capture_native ~operation_id ~settled_session ~frame
      |> Result.map (fun checkpoint -> Semantic.Prepared_official_client checkpoint, None)
    | Captured_agent_core _ | Returned_agent_core _ ->
      let* snapshot = (match source with
        | Captured_agent_core snapshot -> Ok snapshot
        | Returned_agent_core history ->
          let* expected_session_id = Keeper_id.Trace_id.of_string session_id in
          Keeper_turn_history.exact_snapshot ~expected_session_id history
          |> Result.map_error (fun _ -> "returned Gate checkpoint is invalid")
        | Returned_official_client _ -> Error "Gate producer source owner changed") in
      let reference = Keeper_turn_history.snapshot_reference snapshot in
      let* () = if Keeper_id.Trace_id.to_string reference.trace_id = session_id
        then Ok () else Error "captured Gate checkpoint belongs to another session" in
      (* A tail's checkpoint holds its own context; the head it keeps names the
         whole history (Keeper_turn_history.persist). *)
      let checkpoint = Keeper_turn_history.checkpoint (Keeper_turn_history.snapshot_history snapshot) in
      let* frame = Keeper_repetition_scope.load checkpoint.context |> Result.map_error Snapshot.error_to_string in
      let* () = match Snapshot.active frame with
        | Some scope when Keeper_execution_scope_id.equal scope (Keeper_execution_scope_id.direct_operation operation_id) -> Ok ()
        | Some _ | None -> Error "Gate yield checkpoint belongs to another operation" in
      (* The preparation keeps a head; the objects it names are durable in
         the session before the head leaves this call. *)
      let* canonical_checkpoint_bytes = Keeper_turn_history.persist ~session_dir snapshot
        |> Result.map_error Checkpoint.persist_error_to_string in
      Ok (Semantic.Prepared_agent_core {reference; canonical_checkpoint_bytes}, Some snapshot) in
  Ok (source, snapshot)

let prepare_binding ~config ~keeper_name (binding : Semantic.gate_binding) =
  let base_path = config.Workspace.base_path in
  (* An approval that the request owes already is named by its obligation. Its
     record is read by the wait, which ends the request when it is lost. *)
  let* obligations = List.fold_left (fun result approval_id ->
    let* obligations = result in
    if List.exists (fun (owed : Semantic.gate_obligation) -> String.equal owed.approval_id approval_id) obligations
    then Ok obligations
    else
      let* obligation = bind ~base_path ~keeper_name approval_id in
      Ok (obligations @ [obligation]))
    (Ok binding.obligations) binding.approval_ids in
  match Semantic.preparation_checkpoint binding.preparation with
  | Semantic.Official_client checkpoint ->
    let* () = match binding.runtime_suffix with None -> Ok () | Some _ -> Error "native Gate cannot own an Agent Core runtime checkpoint" in
    let* waiting = Semantic.official_client_gate_wait ~checkpoint ~obligations in
    Ok waiting
  | Semantic.Agent_core reference ->
    let* waiting = match binding.runtime_suffix with
      | None -> Semantic.gate_wait ~checkpoint:reference ~obligations
      | Some (lane : Semantic.runtime_suffix) ->
        let* runtime_retry = Semantic.runtime_retry ~not_before:None ~checkpoint:reference ~assignment_id:lane.assignment_id
          ~failed_runtime_id:lane.failed_runtime_id ~next_runtime_id:lane.next_runtime_id ~later_runtime_ids:lane.later_runtime_ids in
        Semantic.gate_wait_with_runtime_retry ~checkpoint:reference ~obligations ~runtime_retry in
    Ok waiting

let suspend ~source ?runtime_lane ~config ~keeper_name ~operation_id ~session_dir ~session_id ~approval_ids () =
  let base_path = config.Workspace.base_path in
  let* existing = Owner.direct_gate_obligations ~base_path ~keeper_name ~operation_id |> owner in
  let approval_ids = List.sort_uniq String.compare
    (approval_ids @ List.map (fun (obligation : Semantic.gate_obligation) -> obligation.approval_id) existing) in
  match approval_ids with
  | [] -> Ok false
  | _ ->
    let* source = source in
    let* runtime_suffix = match runtime_lane with
      | None -> Ok None
      | Some (lane : Keeper_walk_order.deferred_runtime_lane) ->
        Semantic.runtime_suffix ~assignment_id:lane.assignment_id ~failed_runtime_id:lane.failed_runtime_id
          ~next_runtime_id:lane.next_runtime_id ~later_runtime_ids:lane.later_runtime_ids |> Result.map Option.some in
    let* preparation, snapshot = capture_preparation ~source ~config ~operation_id ~session_dir ~session_id () in
    let* binding = Semantic.gate_binding ~preparation ~approval_ids ~obligations:existing ~runtime_suffix in
    let retain_for_reconciliation binding diagnostic =
      let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner in
      match operation with
      | None -> Error "original Gate operation disappeared during checkpoint reconciliation"
      | Some operation ->
        let* _ = Owner.defer_direct_gate_reconciliation ~base_path ~keeper_name ~operation_id
          ~execution_digest:operation.execution_digest ~binding ~diagnostic |> owner in
        Log.Keeper.warn "Gate operation retained for checkpoint reconciliation: %s" diagnostic;
        Ok true in
    match prepare_binding ~config ~keeper_name binding with
    | Error diagnostic -> retain_for_reconciliation binding diagnostic
    | Ok waiting ->
      let* binding = Semantic.gate_binding_with_wait ~binding ~waiting in
      let commit () =
        let* () = match snapshot with
          | None -> Ok ()
          | Some snapshot -> confirm_retention (Keeper_turn_history.retain ~session_dir snapshot) in
        let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner in
        match operation with
        | None -> Error "original Gate operation disappeared"
        | Some operation ->
          let* _ = Owner.defer_direct_gate ~base_path ~keeper_name ~operation_id
            ~execution_digest:operation.execution_digest ~waiting |> owner in
          Ok true in
      (match commit () with
       | Ok _ as confirmed -> confirmed
       | Error diagnostic -> retain_for_reconciliation binding diagnostic)

type reconcile_error = Owner_stopping | Not_reconciled of string

let not_reconciled result = Result.map_error (fun detail -> Not_reconciled detail) result

let owner_answer result =
  Result.map_error
    (function
      | Owner.Command_lookup_failed Owner.Inventory_stopping
      | Owner.Command_rejected Keeper_owner_error.Owner_stopping -> Owner_stopping
      | ( Owner.Command_lookup_failed
            ( Owner.Inventory_not_installed _ | Owner.Owner_not_found _
            | Owner.Owner_unavailable _ | Owner.Owner_initialization_failed _ )
        | Owner.Command_lifecycle_reserved _
        | Owner.Command_rejected
            ( Keeper_owner_error.Reducer_rejected _ | Keeper_owner_error.Operation_rejected _
            | Keeper_owner_error.Store_unavailable _ | Keeper_owner_error.Store_fenced _
            | Keeper_owner_error.Owner_closed ) ) as error ->
        Not_reconciled (Owner.command_error_to_string error))
    result

(* One waiting request. It keeps the answer that [Approvals.answer] takes from
   its approvals. Whether it can still go on is not asked here: [load] asks, and
   ends it with a reason when it cannot. *)
let settle_wait ~base_path ~keeper_name (operation_id, (state : Semantic.gate_wait_state)) =
  match state.resolution with
  | Some _ -> []
  | None ->
    let read obligation (readings, failures) =
      match observe ~base_path ~keeper_name obligation with
      | Error detail -> Approvals.Undecided :: readings, Not_reconciled detail :: failures
      | Ok None ->
        Approvals.Lost {Semantic.obligation; decision=Semantic.Gate_record_lost} :: readings, failures
      | Ok (Some observed) ->
        (match observed.waiting_decision with
         | None -> Approvals.Undecided :: readings, failures
         | Some decision ->
           Approvals.Decided (resolution_of_observation obligation decision) :: readings, failures) in
    let readings, failures = List.fold_right read state.waiting.obligations ([], []) in
    match Approvals.answer readings with
    | None -> failures
    | Some resolution ->
      (match Owner.resolve_direct_gate ~base_path ~keeper_name ~operation_id ~resolution |> owner_answer with
       | Ok (_ : Keeper_chat_operation.t) -> failures
       | Error error -> error :: failures)

let reconcile ~config ~(meta : Keeper_meta_contract.keeper_meta) =
  let base_path = config.Workspace.base_path and keeper_name = meta.name in
  let* bindings = Owner.direct_gate_bindings ~base_path ~keeper_name |> owner_answer in
  let* () = List.fold_left (fun result (operation_id, binding) ->
    let* () = result in
    let prepared = match binding.Semantic.unconfirmed_wait with
      | Some waiting -> Ok waiting
      | None -> prepare_binding ~config ~keeper_name binding in
    match prepared with
    | Error detail -> Log.Keeper.warn ~keeper_name "Gate preparation remains pending: %s" detail; Ok ()
    | Ok waiting ->
      let confirm () =
        let* () = not_reconciled @@ match waiting.Semantic.checkpoint with
          | Semantic.Official_client _ -> Ok ()
          | Semantic.Agent_core reference ->
            let session_dir = Keeper_fs.keeper_session_dir config (Keeper_id.Trace_id.to_string reference.trace_id) in
            let* bytes = match binding.preparation with
              | Semantic.Prepared_agent_core {canonical_checkpoint_bytes; _} -> Ok canonical_checkpoint_bytes
              | Semantic.Prepared_official_client _ -> Error "Gate preparation changed source owner" in
            let* snapshot = Checkpoint.exact_snapshot_of_head_bytes ~session_dir ~expected_session_id:reference.trace_id bytes
              |> Result.map_error (fun _ -> Printf.sprintf "original Gate source remains unavailable or invalid (trace=%s turn=%d sha256=%s)"
                (Keeper_id.Trace_id.to_string reference.trace_id) reference.turn_count
                (Agent_core_sha256.to_hex reference.sha256)) in
            let* () = if Keeper_checkpoint_ref.equal reference (Checkpoint.exact_snapshot_reference snapshot) then Ok ()
              else Error "Gate preparation payload belongs to another checkpoint" in
            let* frame = Keeper_repetition_scope.load (Checkpoint.exact_snapshot_checkpoint snapshot).context
              |> Result.map_error Snapshot.error_to_string in
            let* () = match Snapshot.active frame with
              | Some scope when Keeper_execution_scope_id.equal scope (Keeper_execution_scope_id.direct_operation operation_id) -> Ok ()
              | Some _ | None -> Error "unconfirmed Gate checkpoint belongs to another operation" in
            confirm_retention (Checkpoint.retain_exact_snapshot ~session_dir snapshot) in
        Owner.reconcile_direct_gate_binding ~base_path ~keeper_name ~operation_id ~binding ~waiting |> owner_answer in
      (match confirm () with
       | Ok () -> Ok ()
       | Error Owner_stopping -> Error Owner_stopping
       | Error (Not_reconciled detail) ->
         Log.Keeper.warn ~keeper_name "Gate source reconciliation remains pending: %s" detail;
         Ok ())) (Ok ()) bindings in
  let* waits = Owner.direct_gate_waits ~base_path ~keeper_name |> owner_answer in
  let failures = List.concat_map (settle_wait ~base_path ~keeper_name) waits in
  let details = List.filter_map (function
    | Not_reconciled detail -> Some detail
    | Owner_stopping -> None) failures in
  match failures, details with
  | [], _ -> Ok ()
  | _ :: _, [] -> Error Owner_stopping
  | _ :: _, _ :: _ -> Error (Not_reconciled (String.concat "; " details))

let decision_input ~(obligation : Semantic.gate_obligation) ~decided content =
  let encoded = Yojson.Safe.to_string (`Assoc ["approval_id", `String obligation.approval_id;
    "tool_name", `String obligation.tool_name;
    "input_hash", `String (Agent_core_sha256.to_hex obligation.input_hash);
    decided]) in
  let evidence_fingerprint = Agent_core_sha256.hex encoded in
  let* identity = Keeper_approval_input_admission.identity
    ~approval_id:obligation.approval_id ~evidence_fingerprint
    |> Result.map_error Keeper_approval_input_admission.error_to_string in
  Ok (identity, Agent_core.Types.make_message ~origin:Recovery_instruction ~role:User content)

(* What the checkpoint of an Agent Core run keeps for the model when the host
   has no outcome to put there: a denial, and the approval of a call that the
   host does not make, so that the model makes it again. *)
let told_input ~base_path ~(obligation : Semantic.gate_obligation)
    (resolution : Keeper_event_queue.hitl_resolution) =
  match resolution.decision, Keeper_gate.maker_of_operation obligation.tool_name with
  | Keeper_event_queue.Hitl_approved, Host_makes (_ : Keeper_gate.replayable) -> Ok None
  | Keeper_event_queue.Hitl_approved, Keeper_makes ->
    let told = Keeper_gate_replay.user_message_with_hitl_resolution ~base_path ~user_message:"" (Some resolution) in
    (match told.instruction_resolutions with
     | [ _ ] ->
       decision_input ~obligation ~decided:("approved", `Bool true) told.resolution_blocks
       |> Result.map Option.some
     | [] | _ :: _ :: _ ->
       Error "the approval this request waited for can no longer be used")
  | Keeper_event_queue.Hitl_rejected detail, (Host_makes _ | Keeper_makes) ->
    decision_input ~obligation ~decided:("denied", `String detail)
      [Agent_core.Types.Text ("Gate request " ^ obligation.approval_id ^ " was denied: " ^ detail)]
    |> Result.map Option.some

(* A Gate can wait across an assignment change, including removal of its
   old lane. Resolve the Keeper's current route before installing a checkpoint
   or spending the Gate. Only a retry of that same route owns its saved order. *)
let resume_runtime_lane ~keeper_name (retry : Semantic.runtime_retry) =
  let* assignment_id = Keeper_meta_contract.runtime_route_of_keeper_name keeper_name
    |> Option.to_result ~none:"current Gate retry assignment is unavailable" in
  let* lane = match Runtime.resolve_assignment_for_keeper ~keeper_name assignment_id with
    | `Missing -> Error "current Gate retry assignment is unavailable"
    | `Lane lane -> Ok lane in
  let spill = Runtime.spill_of_keeper ~keeper_name in
  let current = Runtime_lane.walk_ids (Runtime.lane_walk ~keeper_name ~spill lane) in
  match current with
  | [] -> Error "current Gate retry assignment has no candidates"
  | head :: rest ->
    let next_runtime_id, later_runtime_ids =
      if String.equal assignment_id retry.assignment_id
      then retry.next_runtime_id, retry.later_runtime_ids
      else head, rest in
    let resumed =
      Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id
        ~failed_runtime_id:retry.failed_runtime_id ~next_runtime_id ~later_runtime_ids
        ~failure:(Agent_core.Error.Internal "restored Gate and runtime continuation")
      |> Keeper_walk_order.resumed_runtime_lane ~keeper_name ~spill ~now:(Time_compat.now ()) in
    if List.for_all (fun id -> List.mem id current) (Keeper_walk_order.resumed_walk_ids resumed)
    then Ok resumed
    else Error "Gate retry candidates changed during admission"

module For_testing = struct
  let resume_runtime_lane = resume_runtime_lane
end

let decision_changed = "the stored approval no longer says what this request was released with"

(* The stored decision that the request goes on with. An error ends the
   request, and the person who sent it reads why. *)
let decided ~base_path ~keeper_name obligation =
  let* observed = observe ~base_path ~keeper_name obligation in
  match observed with
  | None ->
    Error "the approval this request waited for is no longer stored, so nobody can decide it"
  | Some {waiting_decision=None; _} -> Error decision_changed
  | Some {waiting_decision=Some decision; waiting_request} ->
    Ok (resolution_of_observation obligation decision,
        {Keeper_event_queue.approval_id=obligation.approval_id;
         decision=Keeper_approval_queue_delivery.hitl_resolution_decision_of_approval_decision decision;
         channel=waiting_request.continuation_channel})

(* A decision that can still be used is left on its queue row, and the
   Keeper's next turn takes it from there
   ([Keeper_heartbeat_stimulus_intake.row_owner]). *)
type not_resumed =
  | Wait_unreadable of string
  | Decision_unusable of string
  | Next_turn_goes_on of left_to_next_turn

(* The history is saved only over the one that was read. A turn that saved
   first took the conversation on. *)
let save_refused = function
  | Checkpoint.Not_installed { cause = Checkpoint.Source_changed _; _ } ->
    Conversation_elsewhere "another turn saved the Keeper's history first"
  | Checkpoint.Not_installed
      { cause =
          ( Checkpoint.Source_unavailable _ | Checkpoint.Candidate_identity_invalid _
          | Checkpoint.Candidate_session_mismatch _ | Checkpoint.Candidate_turn_regressed _
          | Checkpoint.Candidate_unencodable _ | Checkpoint.Candidate_content_mismatch _
          | Checkpoint.Candidate_not_after_base _ | Checkpoint.Objects_not_installed _
          | Checkpoint.Commit_not_installed _ ) as cause
      ; _
      } ->
    Could_not_go_on
      ("current-history Gate admission was not saved: " ^ Checkpoint.checkpoint_cas_error_to_string cause)
  | Checkpoint.Installed _ ->
    Could_not_go_on "current-history Gate admission is not durably confirmed"

let resume ~config ~(meta : Keeper_meta_contract.keeper_meta) ~operation_id ~session_dir
    ~(waiting : Semantic.gate_wait) (selected : Semantic.gate_resolution) =
  let base_path = config.Workspace.base_path and keeper_name = meta.name in
  let obligation = selected.obligation in
  let unusable result = Result.map_error (fun why -> Decision_unusable why) result
  and left result = Result.map_error (fun left -> Next_turn_goes_on left) result in
  let* stored, resolution = decided ~base_path ~keeper_name obligation |> unusable in
  let* () = if stored = selected then Ok () else Error (Decision_unusable decision_changed) in
  let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let* authority, runtime_lane = match waiting.checkpoint with
    | Semantic.Official_client checkpoint ->
      let* () = validate_native ~base_path ~keeper_name checkpoint |> left in
      Ok (Official_client checkpoint, None)
    | Semantic.Agent_core _ ->
      let* source, checkpoint =
        current_with_original ~config ~operation_id ~session_dir ~session_id waiting |> left in
      let* runtime_lane = match waiting.runtime_retry with
        | None -> Ok None
        | Some retry ->
          resume_runtime_lane ~keeper_name retry |> Result.map Option.some |> could_not_go_on |> left in
      let* () = Checkpoint.save_agent_core_if_source ~keeper_name ~session_dir
          ~expected_source_ref:(Checkpoint.exact_snapshot_reference source)
          ~boundary:Agent_core.Checkpoint_objects.Turn_continues checkpoint
        |> Checkpoint.require_confirmed_installation
        |> Result.map ignore
        |> Result.map_error save_refused
        |> left in
      let* told = told_input ~base_path ~obligation resolution |> unusable in
      let* checkpoint = match told with
        | None -> Ok checkpoint
        | Some (identity, message) ->
          Keeper_approval_input_checkpoint.admit ~keeper_name ~session_dir ~identity ~message
            (Keeper_turn_history.Full checkpoint) |> could_not_go_on |> left in
      Ok (Agent_core checkpoint, runtime_lane) in
  let* () = Owner.resume_direct_gate ~base_path ~keeper_name ~operation_id ~waiting ~resolution:selected
    |> owner |> could_not_go_on |> left in
  Ok {authority; transmitted=false; obligation; resolution; runtime_lane}

let load ~config ~(meta : Keeper_meta_contract.keeper_meta) ~operation_id ~session_dir =
  let* state = Owner.direct_gate_state ~base_path:config.Workspace.base_path ~keeper_name:meta.name
      ~operation_id |> owner |> Result.map_error (fun why -> Wait_unreadable why) in
  match state with
  | None -> Ok None
  | Some {resolution=None; _} ->
    Error (Next_turn_goes_on (Could_not_go_on "unresolved Gate operation was claimed"))
  | Some {waiting; resolution=Some selected} ->
    resume ~config ~meta ~operation_id ~session_dir ~waiting selected
    |> Result.map Option.some

(* Only the approval of a call that the Keeper makes itself is still owed once
   a run has read the decision. Part of the request is done by then, so an
   error here does not tell the person to send it again. *)
let reload ~config ~keeper_name ~operation_id =
  let base_path = config.Workspace.base_path in
  let* told = Owner.direct_gate_told ~base_path ~keeper_name ~operation_id |> owner in
  match told with
  | None -> Ok None
  | Some obligation ->
    let* _, resolution = decided ~base_path ~keeper_name obligation
      |> Result.map_error (fun why ->
        why ^ ". Part of the request is done already. Check what it did before you send it again.") in
    Ok (Some {authority=Told; transmitted=true; obligation; resolution; runtime_lane=None})

(* Whether the request is past the decision now. The intake of a turn reads
   that from the approval's continuation slot, so the slot is settled before
   the request stops naming the approval: one of the two says at every moment
   whose decision it is. *)
let receive ~config ~keeper_name ~operation_id ~keep_unused admission =
  let base_path = config.Workspace.base_path and resolution = admission.resolution in
  let* slot =
    Keeper_approval_queue.ensure_settled_continuation_chat_projection
      ~base_path ~keeper_name ~keep_unused ~resolution in
  match slot with
  | Keeper_approval_queue.Continuation_projection_not_ready
  | Keeper_approval_queue.Continuation_projection_left_for_next_turn -> Ok false
  | Keeper_approval_queue.Continuation_projection_recorded ->
    let* () = Owner.discharge_direct_gate ~base_path ~keeper_name ~operation_id
      ~obligation:admission.obligation |> owner in
    Ok true

let discharge ~config ~keeper_name ~operation_id ~user_message ~checkpoint admission =
  if admission.transmitted then Ok ()
  else
  let base_path = config.Workspace.base_path and resolution = admission.resolution in
  let* told = told_input ~base_path ~obligation:admission.obligation resolution in
  let* identity, message = match told with
    | Some input -> Ok input
    | None ->
      let model_message = Keeper_gate_replay.user_message_with_hitl_resolution
        ~base_path ~user_message (Some resolution) in
      (match model_message.replay_evidence with
       | [ evidence ] -> Keeper_gate_replay.approval_input evidence
           |> Result.map_error Keeper_approval_input_admission.error_to_string
       | [] | _ :: _ :: _ -> Error "direct Gate replay requires its own exact evidence") in
  if not (Keeper_approval_input_admission.contains ~identity ~message checkpoint.Agent_core.Checkpoint.messages)
  then Error "Gate evidence is not present in the admitted checkpoint"
  else match resolution.decision, told with
    | Keeper_event_queue.Hitl_approved, Some _ ->
      (* The model still has to make the call, and settling the slot would
         close the approval that lets it. [finish_run] settles it. *)
      admission.transmitted <- true;
      Ok ()
    | Keeper_event_queue.Hitl_approved, None
    | Keeper_event_queue.Hitl_rejected _, (Some _ | None) ->
      let* past_it = receive ~config ~keeper_name ~operation_id ~keep_unused:false admission in
      if past_it then Ok ()
      else Error "the approved call has no recorded outcome, so this request cannot say that it received one"

let observe_native_input ?blocks ~(prepared : Keeper_gate_replay.model_message) ~config ~user_message admission ~transmitted =
  match admission.authority with
  | Agent_core _ | Told -> Ok ()
  | Official_client _ ->
    let expected = Keeper_gate_replay.user_message_with_hitl_resolution
      ~base_path:config.Workspace.base_path ~user_message (Some admission.resolution) in
    let* () =
      if prepared.resolutions = [ admission.resolution ]
         && expected.resolutions = [ admission.resolution ]
      then Ok ()
      else Error "native Gate input must contain only its admitted resolution"
    in
    let* () = match admission.resolution.decision, prepared.replay_evidence, expected.replay_evidence with
      | Keeper_event_queue.Hitl_approved, [ prepared ], [ durable ] ->
        let input_identity evidence = Keeper_gate_replay.approval_input evidence
          |> Result.map fst |> Result.map_error Keeper_approval_input_admission.error_to_string in
        let* prepared_identity = input_identity prepared in
        let* durable_identity = input_identity durable in
        if prepared_identity <> durable_identity then Error "native Gate input does not identify the durable replay receipt"
        else Ok ()
      | (Keeper_event_queue.Hitl_rejected _ | Keeper_event_queue.Hitl_approved), [], [] ->
        if prepared.instruction_resolutions = [ admission.resolution ]
           && expected.instruction_resolutions = [ admission.resolution ] then Ok ()
        else Error "native Gate input does not identify the admitted resolution instruction"
      | (Keeper_event_queue.Hitl_approved | Keeper_event_queue.Hitl_rejected _), _, _ ->
        Error "native Gate input has no matching durable resolution evidence" in
    (* Structured input already holds the original, so it must end with
       exactly the prepared resolution blocks rather than the whole text. *)
    let evidence_present = match blocks with
      | None -> transmitted = prepared.text
      | Some blocks ->
        let extra = List.length blocks - List.length prepared.resolution_blocks in
        extra >= 0
        && List.filteri (fun index _ -> index >= extra) blocks = prepared.resolution_blocks in
    if not evidence_present then Error "native Gate transmitted input differs from its replay evidence"
    else (admission.transmitted <- true; Ok ())

type pending = Bound_checkpoint of Keeper_checkpoint_ref.t | Bound_official_client of Semantic.official_client_checkpoint | Checkpoint_reconciliation
  | Input_wait of Semantic.input_wait
  | Input_restart of Semantic.input_restart
let pending ~base_path ~keeper_name ~operation_id =
  let* input_wait = Owner.direct_input_wait ~base_path ~keeper_name ~operation_id |> owner in
  match input_wait with
  | Some waiting -> Ok (Some (Input_wait waiting))
  | None ->
  let* cooperative = Owner.direct_checkpoint ~base_path ~keeper_name ~operation_id |> owner in
  match cooperative with
  | Some (Semantic.Agent_core checkpoint) -> Ok (Some (Bound_checkpoint checkpoint))
  | Some (Semantic.Official_client checkpoint) -> Ok (Some (Bound_official_client checkpoint))
  | None ->
  let* retry = Owner.direct_runtime_retry ~base_path ~keeper_name ~operation_id |> owner in
  match retry with
  | Some retry -> Ok (Some (Bound_checkpoint retry.Semantic.checkpoint))
  | None ->
  let* restart = Owner.direct_input_restart ~base_path ~keeper_name ~operation_id |> owner in
  match restart with
  | Some restart -> Ok (Some (Input_restart restart))
  | None ->
    let* state = Owner.direct_gate_state ~base_path ~keeper_name ~operation_id |> owner in
    match state with
    | Some state -> Ok (Some (match state.Semantic.waiting.checkpoint with
      | Semantic.Agent_core checkpoint -> Bound_checkpoint checkpoint
      | Semantic.Official_client checkpoint -> Bound_official_client checkpoint))
    | None ->
      let* binding = Owner.direct_gate_binding ~base_path ~keeper_name ~operation_id |> owner in
      if Option.is_none binding then Ok None
      else
        let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner in
        match operation with
        | Some {Keeper_chat_operation.state=Keeper_chat_operation.Queued; _} -> Ok (Some Checkpoint_reconciliation)
        | Some {Keeper_chat_operation.state=(Keeper_chat_operation.Running _ | Keeper_chat_operation.Succeeded _
            | Keeper_chat_operation.Failed _ | Keeper_chat_operation.Cancelled _); _}
        | None -> Ok None

(* The durable session is the evidence: the adapter records
   [Vendor_session_full] only for the continuation's own resume, and only the
   session that captured this Gate can carry it. Once that session is full the
   continuation cannot run anywhere, so the caller ends the operation for good
   rather than yielding it back to a Gate that would resume into the same
   refusal. *)
let session_full_cause ~(checkpoint : Semantic.official_client_checkpoint) ~approval_id
    (expected : Native.t option) =
  (* The record must be this Gate's own resume: the claim it failed resumed the
     captured turn, and any session it observed is the captured one. Another
     Gate's, or a later turn's, full session is not blamed on this one. *)
  let resumed_this_gate (recovery : Native.recovery_required) =
    (match recovery.previous_settlement with
     | Some { Native.session_id; turn_id } ->
       String.equal session_id checkpoint.session_id
       && String.equal turn_id checkpoint.turn_id
     | None -> false)
    && (match recovery.observed_session_id with
        | Some observed -> String.equal observed checkpoint.session_id
        | None -> true)
  in
  match expected with
  | Some
      { Native.phase =
          Native.Recovery_required
            ({ Native.failure = Native.Vendor_session_full activity; recovery_id; _ }
             as recovery)
      ; client_kind
      ; runtime_id
      ; _
      }
    when client_kind = checkpoint.client_kind
         && String.equal runtime_id checkpoint.runtime_id
         && resumed_this_gate recovery ->
    Some
      (Keeper_request_failure.Gate_session_full
         { approval_id; runtime_id; session_id = checkpoint.session_id; recovery_id
         ; activity })
  | Some
      { Native.phase =
          ( Native.Ready | Native.Start _ | Native.Active _ | Native.Turn_inflight _
          | Native.Recovery_required
              { Native.failure =
                  ( Native.Spawn_refused_same_input | Native.Spawn_failed_cause_unknown
                  | Native.Transport_interrupted | Native.Protocol_failed
                  | Native.Provider_rejected | Native.Input_rejected _
                  | Native.Host_hook_failed | Native.State_persistence_failed
                  | Native.Process_restarted | Native.Vendor_session_full _ )
              ; _
              }
          | Native.Settled _ )
      ; _
      }
  | None -> None

type run_end =
  | Received
  | Taken_along
  | Left

(* The end of a run, as [Composition.end_of_run] of the [approved_effect]
   proofs has it. The decision is in the history before the model is called, so
   a run that failed with no answer (a 429, a 5xx, a connection that did not
   open) leaves it unread. An unread or unused approval of the Keeper's own
   call goes where the work goes. *)
let finish_run ~config ~keeper_name ~operation_id ~model_answered ~goes_on admission run_result =
  let base_path = config.Workspace.base_path in
  let run_end =
    let* owed = Owner.direct_gate_obligations ~base_path ~keeper_name ~operation_id |> owner in
    if not (List.mem admission.obligation owed) then
      (* [discharge] settled it before the model was called. *)
      Ok Received
    else if not admission.transmitted then
      (* The run ended before the decision reached its history. *)
      Ok Left
    else
      let* heard, can_go_on = match admission.authority with
        | Agent_core _ | Told -> Ok (model_answered, true)
        | Official_client checkpoint ->
          let* expected = Native.load ~base_path ~keeper_name |> Result.map_error Native.read_error_to_string in
          let* () = Native.validate_completed_continuation ~checkpoint ~expected in
          (* [failed_run_end] ends the request when this continuation failed. *)
          Ok (true, Result.is_ok run_result) in
      (* A request that still waits for another approval does not go on. *)
      let goes_on = goes_on && can_go_on && owed = [ admission.obligation ] in
      let* past_it = receive ~config ~keeper_name ~operation_id
          ~keep_unused:(goes_on || not heard) admission in
      Ok (if past_it then Received else if goes_on then Taken_along else Left) in
  match run_end, run_result with
  | Ok ((Received | Taken_along) as run_end), (Ok _ | Error _) -> run_result, run_end
  | Ok Left, Error _ -> run_result, Left
  | Ok Left, Ok _ ->
    Error (Agent_core.Error.Internal
      "the run ended, and the decision that this request waited for is still open"), Left
  | Error detail, Ok _ -> Error (Agent_core.Error.Internal detail), Left
  | Error detail, Error _ ->
    Log.Keeper.warn "direct Gate input remains unsettled after runtime failure: %s" detail;
    run_result, Left

(* A failed official-client continuation has nothing to yield from. Its lane
   hands back no Agent Core checkpoint, because the session store owns resume,
   and the failed Resume left that session unsettled, which
   [Native.validate_continuation] refuses. So the operation ends here, and it
   ends with what happened: the full session when the record says this Gate's
   own resume found it full, and otherwise the run's own failure.

   Any other run that failed and left the decision ends the operation too. A
   wait for that approval is over at once, so it would only bring the
   operation back here.

   A client that refused to go on before it read the decision did not fail at
   the work. It leaves the request where [load] leaves one: to the Keeper's
   next turn. *)
type request_end =
  | Stays_open
  | Ends_with of Keeper_request_failure.cause
  | Goes_to_next_turn of string

let failed_run_end ~config ~keeper_name ~run_error (admission, run_end) =
  let run_error = Keeper_internal_error.without_guidance_preparation_authority run_error in
  let ended =
    match Keeper_official_client_session_refusal.of_core_error run_error, run_end with
    | Some refusal, Left ->
      Goes_to_next_turn (Keeper_official_client_session_refusal.to_string refusal)
    | Some _, (Received | Taken_along) | None, (Received | Taken_along | Left) ->
      Ends_with (Keeper_request_failure.of_core_error run_error).cause in
  match admission.authority, run_end with
  | (Agent_core _ | Told), Left -> Ok ended
  | (Agent_core _ | Told), (Received | Taken_along) -> Ok Stays_open
  | Official_client checkpoint, (Received | Taken_along | Left) ->
    let* expected = Native.load ~base_path:config.Workspace.base_path ~keeper_name
      |> Result.map_error Native.read_error_to_string in
    match session_full_cause ~checkpoint
        ~approval_id:admission.obligation.approval_id expected with
    | Some full -> Ok (Ends_with full)
    | None -> Ok ended
