open Result.Syntax
module Semantic = Keeper_semantic_execution
module Owner = Keeper_owner_registry
module Checkpoint = Keeper_checkpoint_store
module Snapshot = Keeper_repetition_snapshot

module Native = Keeper_official_client_session_store
type yield_source =
  | Captured_agent_core of Keeper_turn_history.snapshot
  | Returned_agent_core of Keeper_turn_history.t
  | Returned_official_client of { settled_session : Native.t; frame : Snapshot.t }
type authority =
  | Agent_core of {checkpoint:Agent_core.Checkpoint.t; source_reference:Keeper_checkpoint_ref.t}
  | Official_client of Semantic.official_client_checkpoint
type admission =
  { authority : authority
  ; mutable transmitted_input : string option
  ; selected : Semantic.gate_resolution
  ; runtime_lane : Keeper_turn_driver.deferred_runtime_lane option
  ; resolution : Keeper_event_queue.hitl_resolution
  }
let checkpoint value = match value.authority with Agent_core value -> Some value.checkpoint | Official_client _ -> None
let official_client value = match value.authority with Official_client value -> Some value | Agent_core _ -> None
let runtime_lane value = value.runtime_lane
let resolution value = value.resolution
let source_reference value = match value.authority with Agent_core value -> Some value.source_reference | Official_client _ -> None
let owner result = Result.map_error Owner.command_error_to_string result

let observe ~base_path ~keeper_name (obligation : Semantic.gate_obligation) =
  let* observed = Keeper_approval_queue.observe_waiting_request ~base_path ~id:obligation.approval_id
    |> Result.map_error Keeper_approval_queue_result.storage_error_to_string in
  match observed with
  | None -> Error "Gate obligation has no durable authority"
  | Some observed ->
    let request = observed.waiting_request in
    if request.keeper_name <> keeper_name || request.tool_name <> obligation.tool_name
       || request.input_hash <> obligation.input_hash then Error "Gate obligation identity changed"
    else Ok observed

let bind ~base_path ~keeper_name approval_id =
  let* observed = Keeper_approval_queue.observe_waiting_request ~base_path ~id:approval_id
    |> Result.map_error Keeper_approval_queue_result.storage_error_to_string in
  match observed with
  | None -> Error "deferred Gate request is absent from durable authority"
  | Some observed ->
    let request = observed.waiting_request in
    if request.keeper_name <> keeper_name then Error "Gate request belongs to another Keeper"
    else Semantic.gate_obligation ~approval_id ~tool_name:request.tool_name ~input_hash:request.input_hash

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

let current_with_original ~config ~operation_id ~session_dir ~session_id (waiting : Semantic.gate_wait) =
  let* () = check_session_dir ~config ~session_dir ~session_id in
  let* reference = match waiting.checkpoint with Semantic.Agent_core value -> Ok value
    | Semantic.Official_client _ -> Error "official-client Gate has no Agent Core checkpoint" in
  let* original = retained ~config ~operation_id ~reference in
  let* current = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
    |> Result.map_error (fun _ -> "current Keeper checkpoint is unavailable") in
  let original_checkpoint = Checkpoint.exact_snapshot_checkpoint original in
  let current_checkpoint = Checkpoint.exact_snapshot_checkpoint current in
  if not (List_util.is_prefix ~equal:( = ) original_checkpoint.messages current_checkpoint.messages) then
    Error "current history no longer retains the exact original Gate input; reconciliation is required"
  else
    let* source = Keeper_repetition_scope.load original_checkpoint.context |> Result.map_error Snapshot.error_to_string in
    let* target = Keeper_repetition_scope.load current_checkpoint.context |> Result.map_error Snapshot.error_to_string in
    let* frame = Snapshot.restore_scope ~scope:(Keeper_execution_scope_id.direct_operation operation_id) ~source ~target
      |> Result.map_error Snapshot.error_to_string in
    let context = Agent_core.Context.copy current_checkpoint.context ~eio:true in
    Keeper_repetition_scope.save context frame;
    Ok (current, {current_checkpoint with context})

let resolution_of_observation obligation = function
  | Keeper_approval_queue_rules_types.Decision.Approve ->
    {Semantic.obligation; decision=Semantic.Gate_approved}
  | Keeper_approval_queue_rules_types.Decision.Reject detail ->
    {Semantic.obligation; decision=Semantic.Gate_denied detail}

let validate_native ~base_path ~keeper_name checkpoint =
  let* expected =
    Native.load_for_runtime
      ~base_path
      ~keeper_name
      ~client_kind:checkpoint.Semantic.client_kind
      ~runtime_id:checkpoint.runtime_id
    |> Result.map_error Native.read_error_to_string
  in
  Native.validate_continuation ~checkpoint ~expected ~client_kind:checkpoint.Semantic.client_kind
    ~runtime_id:checkpoint.runtime_id ~tool_surface_sha256:checkpoint.tool_surface_sha256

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
  let* obligations = List.fold_left (fun result approval_id ->
    let* obligations = result in
    let* obligation = bind ~base_path ~keeper_name approval_id in
    if List.mem obligation obligations then Ok obligations else Ok (obligations @ [obligation]))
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
      | Some (lane : Keeper_turn_driver.deferred_runtime_lane) ->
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

let reconcile ~config ~(meta : Keeper_meta_contract.keeper_meta) =
  let base_path = config.Workspace.base_path and keeper_name = meta.name in
  let* bindings = Owner.direct_gate_bindings ~base_path ~keeper_name |> owner in
  let* () = List.fold_left (fun result (operation_id, binding) ->
    let* () = result in
    let prepared = match binding.Semantic.unconfirmed_wait with
      | Some waiting -> Ok waiting
      | None -> prepare_binding ~config ~keeper_name binding in
    match prepared with
    | Error detail -> Log.Keeper.warn "Gate preparation remains pending: %s" detail; Ok ()
    | Ok waiting ->
      let confirm () =
        let* () = match waiting.Semantic.checkpoint with
          | Semantic.Official_client checkpoint -> validate_native ~base_path ~keeper_name checkpoint
          | Semantic.Agent_core reference ->
            let session_dir = Keeper_fs.keeper_session_dir config (Keeper_id.Trace_id.to_string reference.trace_id) in
            let* bytes = match binding.preparation with
              | Semantic.Prepared_agent_core {canonical_checkpoint_bytes; _} -> Ok canonical_checkpoint_bytes
              | Semantic.Prepared_official_client _ -> Error "Gate preparation changed source owner" in
            let* snapshot = Checkpoint.exact_snapshot_of_head_bytes ~session_dir ~expected_session_id:reference.trace_id bytes
              |> Result.map_error (fun _ -> Printf.sprintf "original Gate source remains unavailable or invalid (trace=%s turn=%d sha256=%s)"
                (Keeper_id.Trace_id.to_string reference.trace_id) reference.turn_count reference.sha256) in
            let* () = if Keeper_checkpoint_ref.equal reference (Checkpoint.exact_snapshot_reference snapshot) then Ok ()
              else Error "Gate preparation payload belongs to another checkpoint" in
            let* frame = Keeper_repetition_scope.load (Checkpoint.exact_snapshot_checkpoint snapshot).context
              |> Result.map_error Snapshot.error_to_string in
            let* () = match Snapshot.active frame with
              | Some scope when Keeper_execution_scope_id.equal scope (Keeper_execution_scope_id.direct_operation operation_id) -> Ok ()
              | Some _ | None -> Error "unconfirmed Gate checkpoint belongs to another operation" in
            confirm_retention (Checkpoint.retain_exact_snapshot ~session_dir snapshot) in
        Owner.reconcile_direct_gate_binding ~base_path ~keeper_name ~operation_id ~binding ~waiting |> owner in
      (match confirm () with
       | Ok () -> Ok ()
       | Error detail ->
         Log.Keeper.warn "Gate source reconciliation remains pending: %s" detail;
         Ok ())) (Ok ()) bindings in
  let* waits = Owner.direct_gate_waits ~base_path ~keeper_name |> owner in
  let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  List.fold_left (fun result (operation_id, state) ->
    let* () = result in
    match state.Semantic.resolution with
    | Some _ -> Ok ()
    | None ->
      let session_dir = Keeper_fs.keeper_session_dir config session_id in
      let rec first_resolved = function
        | [] -> Ok ()
        | obligation :: remaining ->
          let* observed = observe ~base_path ~keeper_name obligation in
          match observed.waiting_decision with
          | None -> first_resolved remaining
          | Some decision ->
            let* () = match state.waiting.checkpoint with
              | Semantic.Agent_core _ -> current_with_original ~config ~operation_id ~session_dir ~session_id state.waiting |> Result.map (fun _ -> ())
              | Semantic.Official_client checkpoint -> validate_native ~base_path ~keeper_name checkpoint in
            Owner.resolve_direct_gate ~base_path ~keeper_name ~operation_id
              ~resolution:(resolution_of_observation obligation decision) |> owner |> Result.map (fun _ -> ()) in
      first_resolved state.waiting.obligations) (Ok ()) waits

let denial_input (selected : Semantic.gate_resolution) =
  match selected.decision with
  | Semantic.Gate_approved -> Error "approval requires durable replay evidence"
  | Semantic.Gate_denied detail ->
    let encoded = Yojson.Safe.to_string (`Assoc ["approval_id", `String selected.obligation.approval_id;
      "tool_name", `String selected.obligation.tool_name; "input_hash", `String selected.obligation.input_hash;
      "denied", `String detail]) in
    let evidence_fingerprint = Agent_core_sha256.(digest_string encoded |> to_hex) in
    let* identity = Keeper_approval_input_admission.identity
      ~approval_id:selected.obligation.approval_id ~evidence_fingerprint
      |> Result.map_error Keeper_approval_input_admission.error_to_string in
    Ok (identity, Agent_core.Types.make_message ~origin:Recovery_instruction ~role:User
      [Text ("Gate request " ^ selected.obligation.approval_id ^ " was denied: " ^ detail)])

(* A Gate can wait across an assignment change, including removal of its
   old lane. Resolve the Keeper's current route before installing a checkpoint
   or spending the Gate. Only a retry of that same route owns its saved order. *)
let resume_runtime_lane ~keeper_name (retry : Semantic.runtime_retry) =
  let* assignment_id = Keeper_meta_contract.runtime_route_of_keeper_name keeper_name
    |> Option.to_result ~none:"current Gate retry assignment is unavailable" in
  let* lane = match Runtime.resolve_assignment_for_keeper ~keeper_name assignment_id with
    | `Missing -> Error "current Gate retry assignment is unavailable"
    | `Unavailable missing -> Error (Runtime.missing_catalog_model_to_string missing)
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
      Keeper_turn_driver.restore_deferred_runtime_lane ~assignment_id
        ~failed_runtime_id:retry.failed_runtime_id ~next_runtime_id ~later_runtime_ids
        ~failure:(Agent_core.Error.Internal "restored Gate and runtime continuation")
      |> Keeper_turn_driver.resumed_runtime_lane ~keeper_name ~spill ~now:(Time_compat.now ()) in
    if List.for_all (fun id -> List.mem id current) (Keeper_turn_driver.resumed_walk_ids resumed)
    then Ok resumed
    else Error "Gate retry candidates changed during admission"

module For_testing = struct
  let resume_runtime_lane = resume_runtime_lane
end

let load_ready ~config ~(meta : Keeper_meta_contract.keeper_meta) ~operation_id ~session_dir =
  let base_path = config.Workspace.base_path and keeper_name = meta.name in
  let* state = Owner.direct_gate_state ~base_path ~keeper_name ~operation_id |> owner in
  match state with
  | None -> Ok None
  | Some {resolution=None; _} -> Error "unresolved Gate operation was claimed"
  | Some {waiting; resolution=Some selected} ->
    let* observed = observe ~base_path ~keeper_name selected.obligation in
    let* () = match observed.waiting_decision with
      | Some decision when resolution_of_observation selected.obligation decision = selected -> Ok ()
      | Some _ | None -> Error "durable Gate resolution changed before resume" in
    let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
    let* authority, runtime_lane = match waiting.checkpoint with
    | Semantic.Official_client checkpoint ->
      let* () = validate_native ~base_path ~keeper_name checkpoint in
      Ok (Official_client checkpoint, None)
    | Semantic.Agent_core reference ->
    let* source, checkpoint = current_with_original ~config ~operation_id ~session_dir ~session_id waiting in
    let* runtime_lane = match waiting.runtime_retry with
      | None -> Ok None
      | Some retry -> resume_runtime_lane ~keeper_name retry |> Result.map Option.some in
    let* () = Checkpoint.save_agent_core_if_source ~keeper_name ~session_dir
        ~expected_source_ref:(Checkpoint.exact_snapshot_reference source)
        ~boundary:Agent_core.Checkpoint_objects.Turn_continues checkpoint
      |> Checkpoint.require_confirmed_installation
      |> Result.map ignore
      |> Result.map_error (fun _ -> "current-history Gate admission is not durably confirmed") in
    let* checkpoint = match selected.decision with
      | Semantic.Gate_approved -> Ok checkpoint
      | Semantic.Gate_denied _ ->
        let* identity, message = denial_input selected in
        Keeper_approval_input_checkpoint.admit ~keeper_name ~session_dir ~identity ~message
          (Keeper_turn_history.Full checkpoint) in
    Ok (Agent_core {checkpoint; source_reference=reference}, runtime_lane) in
    let* () = Owner.resume_direct_gate ~base_path ~keeper_name ~operation_id ~waiting ~resolution:selected |> owner in
    let resolution =
      {Keeper_event_queue.approval_id=selected.obligation.approval_id;
       decision=(match selected.decision with Semantic.Gate_approved -> Keeper_event_queue.Hitl_approved
         | Semantic.Gate_denied detail -> Keeper_event_queue.Hitl_rejected detail);
       channel=observed.waiting_request.continuation_channel} in
    Ok (Some {authority; transmitted_input=None; selected; resolution; runtime_lane})

let discharge ~config ~keeper_name ~operation_id ~user_message ~checkpoint admission =
  let* identity, message = match admission.selected.decision with
    | Semantic.Gate_denied _ -> denial_input admission.selected
    | Semantic.Gate_approved ->
      let model_message = Keeper_gate_replay.user_message_with_hitl_resolution
        ~base_path:config.Workspace.base_path ~user_message (Some admission.resolution) in
      (match model_message.replay_evidence with
       | [ evidence ] -> Keeper_gate_replay.approval_input evidence
           |> Result.map_error Keeper_approval_input_admission.error_to_string
       | [] | _ :: _ :: _ -> Error "direct Gate replay requires its own exact evidence") in
  if not (Keeper_approval_input_admission.contains ~identity ~message checkpoint.Agent_core.Checkpoint.messages)
  then Error "Gate evidence is not present in the admitted checkpoint"
  else Owner.discharge_direct_gate ~base_path:config.Workspace.base_path ~keeper_name ~operation_id
    ~obligation:admission.selected.obligation |> owner

let observe_native_input ?blocks ~(prepared : Keeper_gate_replay.model_message) ~config ~user_message admission ~transmitted =
  match admission.authority with
  | Agent_core _ -> Ok ()
  | Official_client _ ->
    let expected = Keeper_gate_replay.user_message_with_hitl_resolution
      ~base_path:config.Workspace.base_path ~user_message (Some admission.resolution) in
    let* () =
      if prepared.resolutions = [ admission.resolution ]
         && expected.resolutions = [ admission.resolution ]
      then Ok ()
      else Error "native Gate input must contain only its admitted resolution"
    in
    let* () = match admission.selected.decision, prepared.replay_evidence, expected.replay_evidence with
      | Semantic.Gate_approved, [ prepared ], [ durable ] ->
        let input_identity evidence = Keeper_gate_replay.approval_input evidence
          |> Result.map fst |> Result.map_error Keeper_approval_input_admission.error_to_string in
        let* prepared_identity = input_identity prepared in
        let* durable_identity = input_identity durable in
        if prepared_identity <> durable_identity then Error "native Gate input does not identify the durable replay receipt"
        else Ok ()
      | (Semantic.Gate_denied _ | Semantic.Gate_approved), [], [] ->
        if prepared.instruction_resolutions = [ admission.resolution ]
           && expected.instruction_resolutions = [ admission.resolution ] then Ok ()
        else Error "native Gate input does not identify the admitted resolution instruction"
      | (Semantic.Gate_approved | Semantic.Gate_denied _), _, _ ->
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
    else (admission.transmitted_input <- Some transmitted; Ok ())

let complete_native ~config ~keeper_name ~operation_id admission =
  match admission.authority with
  | Agent_core _ -> Ok ()
  | Official_client checkpoint ->
    let* () = match admission.transmitted_input with
      | Some _ -> Ok ()
      | None -> Error "native Gate continuation has no transmitted-input receipt" in
    let* expected = Native.load ~base_path:config.Workspace.base_path ~keeper_name |> Result.map_error Native.read_error_to_string in
    let* () = Native.validate_completed_continuation ~checkpoint ~expected in
    Owner.discharge_direct_gate ~base_path:config.Workspace.base_path ~keeper_name ~operation_id
      ~obligation:admission.selected.obligation |> owner

let load ~config ~meta ~operation_id ~session_dir =
  match load_ready ~config ~meta ~operation_id ~session_dir with
  | Ok _ as ready -> ready
  | Error detail ->
    let base_path = config.Workspace.base_path in
    let keeper_name = meta.Keeper_meta_contract.name in
    let* state = Owner.direct_gate_state ~base_path ~keeper_name ~operation_id |> owner in
    (match state with
     | None -> Error detail
     | Some state ->
       let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner in
       match operation with
       | None -> Error "Gate operation disappeared during admission"
       | Some operation ->
         let* _ = Owner.defer_direct_gate ~base_path ~keeper_name ~operation_id
           ~execution_digest:operation.execution_digest ~waiting:state.waiting |> owner in
         Error detail)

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

let record_completed ~config ~keeper_name admission =
  match admission.authority, admission.transmitted_input with
  | Official_client checkpoint, Some _ ->
    let* expected = Native.load ~base_path:config.Workspace.base_path ~keeper_name |> Result.map_error Native.read_error_to_string in
    let* () = Native.validate_completed_continuation ~checkpoint ~expected in
    Keeper_approval_queue.record_native_continuation_delivery
      ~base_path:config.Workspace.base_path ~keeper_name ~resolution:admission.resolution
  | Official_client _, None -> Ok Keeper_approval_queue.Continuation_projection_not_ready
  | Agent_core _, _ ->
    Keeper_approval_queue.ensure_settled_continuation_chat_projection
      ~base_path:config.Workspace.base_path ~keeper_name ~resolution:admission.resolution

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
                  ( Native.Pre_dispatch_failed | Native.Spawn_resources_busy | Native.Spawn_refused_same_input | Native.Spawn_failed_cause_unknown
                  | Native.Owner_stopped_turn | Native.Retryable_turn_failed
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

(* A failed official-client continuation has nothing to yield from. Its lane
   hands back no Agent Core checkpoint, because the session store owns resume,
   and the failed Resume left that session unsettled, which
   [Native.validate_continuation] refuses. So the operation ends here, and it
   ends with what happened: the full session when the record says this Gate's
   own resume found it full, and otherwise the run's own failure. *)
let failed_run_end ~config ~keeper_name ~run_failure admission =
  match admission.authority with
  | Agent_core _ -> Ok None
  | Official_client checkpoint ->
    let* expected = Native.load ~base_path:config.Workspace.base_path ~keeper_name |> Result.map_error Native.read_error_to_string in
    match session_full_cause ~checkpoint
        ~approval_id:admission.selected.obligation.approval_id expected with
    | Some full -> Ok (Some full)
    | None -> Ok (Some run_failure)

let finish_run ~config ~keeper_name ~operation_id admission run_result =
  match admission.authority, run_result with
  | Agent_core _, Error _ -> run_result
  | ((Agent_core _ | Official_client _), Ok _) | (Official_client _, Error _) ->
    match complete_native ~config ~keeper_name ~operation_id admission with
    | Error detail ->
      (match run_result with
       | Ok _ -> Error (Agent_core.Error.Internal detail)
       | Error _ ->
         Log.Keeper.warn "direct Gate input remains unsettled after runtime failure: %s" detail;
         run_result)
    | Ok () ->
      (match record_completed ~config ~keeper_name admission with
       | Ok Keeper_approval_queue.Continuation_projection_recorded -> ()
       | Ok Keeper_approval_queue.Continuation_projection_not_ready ->
         Log.Keeper.warn "settled direct Gate input has no completed resolution projection"
       | Error detail ->
         Log.Keeper.warn "direct Gate continuation settlement remains pending: %s" detail);
      run_result
