module Clock = Keeper_event_queue_time

type accepted_cancellation =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; reason : string
  }

type accepted_transfer =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; from_keeper : string
  ; to_keeper : string
  ; target_trace_id : Keeper_id.Trace_id.t
  }

type source_terminal_receipt =
  | Hitl_terminal of Keeper_event_queue.hitl_resolution
  | Turn_completed

type accepted_source_terminal =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; source_receipt : source_terminal_receipt
  }

type transition =
  | Cancel_accepted of accepted_cancellation
  | Transfer_accepted of accepted_transfer
  | Ack_source_terminal of accepted_source_terminal

type transition_receipt =
  { transition_id : string
  ; event_id : string
  ; applied_at : float
  ; transition : transition
  }

type projected_disposition_kind =
  | Projected_cancel of { reason_ref : string }
  | Projected_transfer of
      { from_keeper : string
      ; to_keeper : string
      ; target_trace_id : Keeper_id.Trace_id.t
      }
  | Projected_hitl_terminal
  | Projected_turn_completed

type projected_source_kind =
  | Source_board_signal
  | Source_board_attention
  | Source_bootstrap
  | Source_schedule_due
  | Source_connector_attention
  | Source_hitl_resolved
  | Source_ask_answered
  | Source_completion_authority_rejected
  | Source_task_outcome
  | Source_task_cancelled
  | Source_workspace_message
  | Source_delegate_completed
  | Source_composition_completed
  | Source_fork_completed
  | Source_check_run_finished
  | Source_tool_result_ready
  | Source_patchbay_event

type projected_disposition_witness =
  { transition_id : string
  ; event_id : string
  ; applied_at : float
  ; operator_operation_id : string
  ; transition_ref : string
  ; source_ref : string
  ; post_id : string
  ; urgency : Keeper_event_queue.urgency
  ; source_arrived_at : float
  ; source_kind : projected_source_kind
  ; source_incarnation : int64
  ; kind : projected_disposition_kind
  }

type durable_disposition =
  | Current_receipt of transition_receipt
  | Projected_witness of projected_disposition_witness

type outbox_entry =
  { receipt : transition_receipt
  ; stimuli : Keeper_event_queue.stimulus list
  }

type pending_selection =
  { source : Keeper_event_queue.stimulus
  ; admitted_revision : int64
  ; arrival : int64
  ; checkpoint_retentions : int
  ; first_admitted_at : float option
  }

type t =
  { revision : int64
  ; next_arrival : int64
  ; pending_entries : pending_selection list
  ; last_transition : transition_receipt option
  ; projected_dispositions : durable_disposition list
  ; evicted_transition_ids : string list
  ; transition_outbox : outbox_entry list
  ; accepted_transfer_projections : accepted_transfer list
  ; last_non_immediate_served : Keeper_event_queue.urgency option
  }

type transition_result =
  | Transition_applied of transition_receipt
  | Transition_already_applied of transition_receipt

type transfer_projection_result =
  | Transfer_projected
  | Transfer_already_projected

let empty =
  { revision = 0L
  ; next_arrival = 0L
  ; pending_entries = []
  ; last_transition = None
  ; projected_dispositions = []
  ; evicted_transition_ids = []
  ; transition_outbox = []
  ; accepted_transfer_projections = []
  ; last_non_immediate_served = None
  }
;;

let revision state = state.revision
let pending_selections state = state.pending_entries
let last_non_immediate_served state = state.last_non_immediate_served

let intake_ordered_selections state =
  List.stable_sort
    (fun left right ->
       Keeper_event_queue.compare_selection_urgency
         ~last_non_immediate_served:state.last_non_immediate_served
         left.source.urgency
         right.source.urgency)
    state.pending_entries
;;

let non_immediate_urgency = function
  | (Keeper_event_queue.Normal | Keeper_event_queue.Low) as urgency ->
    Some urgency
  | Keeper_event_queue.Immediate -> None
;;

let non_immediate_urgency_of_transition = function
  | Ack_source_terminal { source; _ } -> non_immediate_urgency source.urgency
  | Cancel_accepted _ | Transfer_accepted _ -> None
;;

let non_immediate_urgency_of_witness (witness : projected_disposition_witness) =
  match witness.kind with
  | Projected_hitl_terminal
  | Projected_turn_completed ->
    non_immediate_urgency witness.urgency
  | Projected_cancel _ | Projected_transfer _ -> None
;;

(* Derive the last non-immediate urgency from retained transition evidence
   when decoding a snapshot:
   1. [transition_outbox] holds the newest transition applied to the queue
      before outbox projection completes;
   2. [last_transition] holds the most recently projected full receipt;
   3. [projected_dispositions] holds newest-first displaced history ( whose
      first element may be an Immediate transition even when an earlier
      disposition served Normal or Low). *)
let max_pending_entries = 4096
let max_transition_outbox_entries = 256

let derived_last_non_immediate_served
      ~transition_outbox
      ~last_transition
      ~projected_dispositions
  =
  (* [transition_outbox] is appended in FIFO order (oldest first, newest last),
     so scan newest-first to recover the latest served non-immediate urgency. *)
  let from_outbox =
    List.find_map
      (fun (entry : outbox_entry) ->
         non_immediate_urgency_of_transition entry.receipt.transition)
      (List.rev transition_outbox)
  in
  match from_outbox with
  | Some _ as served -> served
  | None ->
    let from_last =
      Option.bind last_transition (fun (receipt : transition_receipt) ->
        non_immediate_urgency_of_transition receipt.transition)
    in
    (match from_last with
     | Some _ as served -> served
     | None ->
       List.find_map
         (function
           | Current_receipt receipt ->
             non_immediate_urgency_of_transition receipt.transition
           | Projected_witness witness ->
             non_immediate_urgency_of_witness witness)
         projected_dispositions)
;;

let same_entry (left : pending_selection) (right : pending_selection) =
  Int64.equal left.arrival right.arrival
;;

let source_snapshot_ref source =
  Keeper_event_queue.stimulus_to_yojson source
  |> Keeper_event_queue_encoding.line
  |> Agent_core_sha256.digest_string
  |> Agent_core_sha256.to_hex
;;

let disposition_reason_ref reason =
  ("keeper.event_queue.cancel_reason.v1\000" ^ reason)
  |> Agent_core_sha256.digest_string
  |> Agent_core_sha256.to_hex
;;

let count_class_of_list = function
  | [] -> Keeper_event_queue_transition_laws.CC_Zero
  | [ _ ] -> Keeper_event_queue_transition_laws.CC_One
  | _ :: _ :: _ -> Keeper_event_queue_transition_laws.CC_Many
;;

let resolve_pending_selection
      ~source_ref
      ~source_incarnation
      state
  =
  let matching =
    List.filter
      (fun selection ->
         String.equal
           (source_snapshot_ref selection.source)
           source_ref)
      state.pending_entries
  in
  let incarnation_equal =
    match matching with
    | [ selection ] ->
      Int64.equal selection.admitted_revision source_incarnation
    | _ -> false
  in
  (match
     Keeper_event_queue_transition_laws.selection_decide
       (count_class_of_list matching)
       incarnation_equal
   with
  | Keeper_event_queue_transition_laws.SEL_Exact -> (
      match matching with
      | [ selection ] -> Ok selection
      | _ -> Error "event queue source reference is ambiguous")
  | Keeper_event_queue_transition_laws.SEL_Incarnation_changed ->
      Error "event queue source incarnation changed"
  | Keeper_event_queue_transition_laws.SEL_Not_pending ->
      Error "event queue source is no longer pending"
  | Keeper_event_queue_transition_laws.SEL_Ambiguous ->
      Error "event queue source reference is ambiguous")
;;

let pending state =
  List.map (fun entry -> entry.source) state.pending_entries |> Keeper_event_queue.of_list
;;

let last_transition state = state.last_transition

let disposition_operation_id = function
  | Cancel_accepted cancellation -> cancellation.operator_operation_id
  | Transfer_accepted transfer -> transfer.operator_operation_id
  | Ack_source_terminal source_terminal ->
    source_terminal.operator_operation_id
;;

let projected_dispositions state =
  List.map (fun receipt -> Current_receipt receipt) (Option.to_list state.last_transition)
  @ state.projected_dispositions
;;

let transition_outbox state = state.transition_outbox
let evicted_transition_ids state = state.evicted_transition_ids

let transition_id_is_evicted transition_id state =
  List.exists (String.equal transition_id) state.evicted_transition_ids
;;

let accepted_transfer_projections state = state.accepted_transfer_projections

let transition_source = function
  | Cancel_accepted cancellation -> cancellation.source
  | Transfer_accepted transfer -> transfer.source
  | Ack_source_terminal terminal -> terminal.source
;;

let transition_source_incarnation = function
  | Cancel_accepted cancellation -> cancellation.source_incarnation
  | Transfer_accepted transfer -> transfer.source_incarnation
  | Ack_source_terminal terminal -> terminal.source_incarnation
;;

let projected_source_kind = function
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _ -> Source_board_signal
  | Keeper_event_queue.Board_attention _ -> Source_board_attention
  | Keeper_event_queue.Bootstrap -> Source_bootstrap
  | Keeper_event_queue.Schedule_due _ -> Source_schedule_due
  | Keeper_event_queue.Connector_attention _ -> Source_connector_attention
  | Keeper_event_queue.Hitl_resolved _ -> Source_hitl_resolved
  | Keeper_event_queue.Ask_answered _ -> Source_ask_answered
  | Keeper_event_queue.Completion_authority_rejected _ ->
    Source_completion_authority_rejected
  | Keeper_event_queue.Task_outcome _ -> Source_task_outcome
  | Keeper_event_queue.Task_cancelled _ -> Source_task_cancelled
  | Keeper_event_queue.Workspace_message _ -> Source_workspace_message
  | Keeper_event_queue.Delegate_completed _ -> Source_delegate_completed
  | Keeper_event_queue.Composition_completed _ -> Source_composition_completed
  | Keeper_event_queue.Tool_result_ready _ -> Source_tool_result_ready
  | Keeper_event_queue.Fork_completed _ -> Source_fork_completed
  | Keeper_event_queue.Check_run_finished _ -> Source_check_run_finished
  | Keeper_event_queue.Patchbay_event _ -> Source_patchbay_event
;;

let transition_equal left right =
  left = right && Clock.exact (transition_source left) (transition_source right)
;;

let transition_receipt_equal (left : transition_receipt) (right : transition_receipt) =
  String.equal left.transition_id right.transition_id
  && String.equal left.event_id right.event_id
  && Clock.same_clock left.applied_at right.applied_at
  && transition_equal left.transition right.transition
;;

let witness_equal (left : projected_disposition_witness) right =
  left = right
  && Clock.same_clock left.source_arrived_at right.source_arrived_at
  && Clock.same_clock left.applied_at right.applied_at
;;

let witness_of_receipt receipt =
  let module Ref = Keeper_event_queue_transition_reference in
  let transition = receipt.transition in
  let source = transition_source transition in
  let source_ref = source_snapshot_ref source in
  let witness ~operator_operation_id ~source_ref ~source_incarnation ~transition_ref kind =
    { transition_id = receipt.transition_id
    ; event_id = receipt.event_id
    ; applied_at = receipt.applied_at
    ; operator_operation_id
    ; transition_ref
    ; source_ref
    ; post_id = source.post_id
    ; urgency = source.urgency
    ; source_arrived_at = source.arrived_at
    ; source_kind = projected_source_kind source.payload
    ; source_incarnation
    ; kind
    }
  in
  match transition with
  | Cancel_accepted cancellation ->
    (* The retry can supply the original reason. Use its exact projection
       here while the full receipt still has that reason. *)
    let evidence =
      Keeper_compact_cancellation_laws.project disposition_reason_ref Ref.cancellation
        { operation = cancellation.operator_operation_id
        ; source = source_ref
        ; incarnation = cancellation.source_incarnation
        ; reason = cancellation.reason
        }
    in
    witness ~operator_operation_id:evidence.operation_id ~source_ref:evidence.source_ref
      ~source_incarnation:evidence.admitted ~transition_ref:evidence.transition_ref
      (Projected_cancel { reason_ref = evidence.reason_ref })
  | Transfer_accepted
      { operator_operation_id; source_incarnation; from_keeper; to_keeper; target_trace_id; _ } ->
    let transition_ref =
      Ref.transfer ~source_ref ~source_incarnation ~operator_operation_id
        ~from_keeper ~to_keeper ~target_trace_id
    in
    witness ~operator_operation_id ~source_ref ~source_incarnation ~transition_ref
      (Projected_transfer { from_keeper; to_keeper; target_trace_id })
  | Ack_source_terminal { operator_operation_id; source_incarnation; source_receipt; _ } ->
    let terminal, kind = match source_receipt with
      | Hitl_terminal _ -> Ref.Hitl, Projected_hitl_terminal
      | Turn_completed -> Ref.Turn, Projected_turn_completed
    in
    let transition_ref = Ref.terminal ~source_ref ~source_incarnation ~operator_operation_id terminal in
    witness ~operator_operation_id ~source_ref ~source_incarnation ~transition_ref kind
;;

let durable_of_projected_receipt receipt =
  Projected_witness (witness_of_receipt receipt)
;;

let durable_transition_id = function
  | Current_receipt receipt -> receipt.transition_id
  | Projected_witness witness -> witness.transition_id
;;

let durable_operation_id = function
  | Current_receipt receipt -> disposition_operation_id receipt.transition
  | Projected_witness witness -> witness.operator_operation_id
;;

let witness_receipt_for_exact_transition witness transition =
  (* The digest does not cover the denormalized fields alongside it.
     Reconstruct those from the supplied transition before using them. *)
  let receipt =
    { transition_id = witness.transition_id
    ; event_id = witness.event_id
    ; applied_at = witness.applied_at
    ; transition
    }
  in
  if Clock.finite (transition_source transition)
     && witness_equal (witness_of_receipt receipt) witness
  then Ok receipt
  else Error "projected disposition conflicts with reconstructed receipt"
;;

let durable_matches_receipt disposition (receipt : transition_receipt) =
  match disposition with
  | Current_receipt current -> transition_receipt_equal current receipt
  | Projected_witness witness ->
    String.equal witness.transition_id receipt.transition_id
    && Clock.finite (transition_source receipt.transition)
    && witness_equal (witness_of_receipt receipt) witness
;;

let transition_receipt_is_projected receipt state =
  List.exists
    (fun disposition -> durable_matches_receipt disposition receipt)
    (projected_dispositions state)
;;

let capacity_error =
  Printf.sprintf "event queue pending capacity reached (%d)" max_pending_entries
;;

(* A snapshot may list the lanes in any order. Preserve every old
   incarnation and the order within each lane, then append new arrivals
   to their own lanes. One transaction assigns one admission revision. *)
let insert_new_sources ~admitted_revision ~first_admitted_at sources state =
  let count = List.length sources in
  if count = 0 then Ok state
  else if count > max_pending_entries - List.length state.pending_entries
  then Error capacity_error
  else if Int64.compare state.next_arrival (Int64.sub Int64.max_int (Int64.of_int count)) > 0
  then Error "event queue arrival number exhausted"
  else
    let new_entries =
      List.mapi (fun offset source ->
        { source; admitted_revision
        ; arrival = Int64.add state.next_arrival (Int64.of_int offset)
        ; checkpoint_retentions = 0; first_admitted_at }) sources
    in
    let rec collect immediate normal low entries more =
      match entries with
      | [] ->
        (match more with
         | [] -> List.rev_append immediate (List.rev_append normal (List.rev low))
         | _ :: _ -> collect immediate normal low more [])
      | (entry : pending_selection) :: rest ->
        (match entry.source.urgency with
         | Immediate -> collect (entry :: immediate) normal low rest more
         | Normal -> collect immediate (entry :: normal) low rest more
         | Low -> collect immediate normal (entry :: low) rest more)
    in
    Ok
      { state with
        pending_entries = collect [] [] [] state.pending_entries new_entries
      ; next_arrival = Int64.add state.next_arrival (Int64.of_int count)
      }
;;

let insert_new_source ~admitted_revision ~first_admitted_at source state =
  insert_new_sources ~admitted_revision ~first_admitted_at [source] state
;;

type result_wakes =
  { wake_pending : bool
  ; deferred : bool
  }

(* Only result hints take this path. A schedule needs its occurrence
   checked and a fork has a separate durable history. Neither can enter
   this interface. Producers and the single-source path share one key. *)
let admit_tool_results ~arrived_at ~admitted_at results state =
  let module Queue = Keeper_event_queue in
  let module Index = Queue.Stimulus_identity_set in
  let module Batch = Keeper_event_queue_transition_laws.WakeBatch in
  let open Result.Syntax in
  let rec stimuli acc = function
    | [] -> Ok (List.rev acc)
    | (result : Queue.tool_result_ready) :: rest ->
      let source =
        { Queue.post_id = "keeper-tool-result:" ^ result.tr_receipt_id
        ; urgency = Immediate; arrived_at; payload = Tool_result_ready result }
      in
      let* () = Queue.validate_delivery_identity source in
      stimuli (source :: acc) rest
  in
  if not (Float.is_finite admitted_at && Float.is_finite arrived_at) then
    Error "event queue admission time must be finite"
  else
    let* inputs = stimuli [] results in
    let index set source = Index.add (Queue.admission_identity source) set in
    let pending = List.fold_left (fun set (item : pending_selection) -> index set item.source)
        Index.empty state.pending_entries in
    let known = List.fold_left (fun set (item : outbox_entry) ->
        List.fold_left index set item.stimuli) pending state.transition_outbox in
    let available = max 0 (max_pending_entries - List.length state.pending_entries) in
    let fresh, deferred = Batch.select Queue.admission_identity Index.mem Index.add
        available known inputs in
    let+ next = insert_new_sources ~admitted_revision:state.revision
        ~first_admitted_at:(Some admitted_at) fresh state in
    let wake_pending = Batch.should_signal Queue.admission_identity Index.mem
        pending inputs fresh in
    next, { wake_pending; deferred }
;;

type admission_identity =
  | By_event
  | Unique_post_id

type admission =
  | Accounted_for
  | Admit of (admitted_at:float -> (t, string) result)

let plan_admission identity (source : Keeper_event_queue.stimulus) state =
  let exists predicate =
    List.exists (fun (entry : pending_selection) -> predicate entry.source) state.pending_entries
    || List.exists (fun (entry : outbox_entry) -> List.exists predicate entry.stimuli)
         state.transition_outbox
  in
  let same_post (candidate : Keeper_event_queue.stimulus) =
    String.equal candidate.post_id source.post_id
  in
  let present_or_admit present =
    if present then Ok Accounted_for
    else
      Ok (Admit (fun ~admitted_at ->
        if Float.is_finite admitted_at
        then insert_new_source ~admitted_revision:state.revision
               ~first_admitted_at:(Some admitted_at) source state
        else Error "event queue admission time must be finite"))
  in
  let open Result.Syntax in
  let* () = Keeper_event_queue.validate_delivery_identity source in
  let* () = match Keeper_event_queue.fork_completion source with
    | None -> Ok ()
    | Some incoming ->
      let conflicts candidate =
        match Keeper_event_queue.fork_completion candidate with
        | Some entry when String.equal entry.fk_id incoming.fk_id ->
          not (Keeper_event_queue.admission_identity_equal candidate source)
        | Some _ | None -> false in
      if exists conflicts then Error "fork identity already has a different result"
      else Ok () in
  match identity with
  | By_event ->
    present_or_admit
      (exists (fun candidate ->
         same_post candidate && Keeper_event_queue.admission_identity_equal candidate source))
  | Unique_post_id ->
    (* Another event under this post id conflicts. Whether two sources are one
       event is the producer admission identity: a [Patchbay_event] delivered
       again with another wake is the row already held, and every payload
       whose admission identity keeps its urgency conflicts as before. *)
    if exists (fun candidate ->
         same_post candidate && not (Keeper_event_queue.admission_identity_equal candidate source))
    then Error (Printf.sprintf "conflicting durable stimulus already exists for post_id=%s"
                  source.post_id)
    else present_or_admit (exists same_post)
;;

(* The snapshot keeps control characters as spaces and replaces broken ones. An
   id that this changes would come back blank, or as the id of another
   operation, and either closes this Keeper's whole queue. *)
let is_operation_id id =
  (not (String.equal (String.trim id) ""))
  && String.equal id (Safe_ops.sanitize_text_utf8 id)
;;

let validate_accepted_transfer (transfer : accepted_transfer) =
  if Option.is_some (Keeper_event_queue.fork_completion transfer.source)
  then Error "a private fork cannot be transferred"
  else if String.equal (String.trim transfer.source.post_id) ""
  then Error "accepted transfer source post id must not be empty"
  else if Int64.compare transfer.source_incarnation 0L < 0
  then Error "accepted transfer source incarnation must not be negative"
  else if not (is_operation_id transfer.operator_operation_id)
  then Error "accepted transfer operator operation id must be non-empty text without control characters"
  else if String.equal (String.trim transfer.from_keeper) ""
  then Error "accepted transfer source Keeper must not be empty"
  else if String.equal (String.trim transfer.to_keeper) ""
  then Error "accepted transfer target Keeper must not be empty"
  else if String.equal transfer.from_keeper transfer.to_keeper
  then Error "accepted transfer source and target Keepers must differ"
  else if not (Keeper_event_queue_operation_id.is_operator
                 ~keeper_name:transfer.from_keeper transfer.operator_operation_id)
  then Error "accepted transfer cannot claim an automatic operation id"
  else Keeper_event_queue.validate_delivery_identity transfer.source
;;

let project_accepted_transfer ?admitted_at (transfer : accepted_transfer) state =
  let open Result.Syntax in
  let* () = validate_accepted_transfer transfer in
  let* () =
    if Clock.finite transfer.source then Ok ()
    else Error "target transfer source timestamps must be finite"
  in
  let module Destination = Keeper_event_queue_transition_laws.Destination in
  let same_operation (candidate : accepted_transfer) =
    Destination.same_key String.equal
      transfer.from_keeper transfer.operator_operation_id
      candidate.from_keeper candidate.operator_operation_id
  in
  let unique_post (stimulus : Keeper_event_queue.stimulus) =
    match stimulus.payload with
    | Task_outcome _ | Completion_authority_rejected _ | Schedule_due _ -> true
    (* The row id names the event, and the queue admits one row per event
       whatever wake each cable gave it ([Unique_post_id] admission). A row
       under that id at the target is this event, not a new one. *)
    | Patchbay_event _ -> true
    | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
    | Tool_result_ready _ | Connector_attention _ | Hitl_resolved _
    | Ask_answered _ | Task_cancelled _ | Workspace_message _ | Delegate_completed _
    | Composition_completed _ | Check_run_finished _ | Fork_completed _ -> false
  in
  let matches (entry : pending_selection) =
    String.equal entry.source.post_id transfer.source.post_id
    && (unique_post transfer.source || unique_post entry.source
        || Keeper_event_queue.stimulus_identity_equal entry.source transfer.source)
  in
  let bind next =
    { next with
      accepted_transfer_projections = state.accepted_transfer_projections @ [ transfer ]
    }
  in
  if Option.fold ~none:false ~some:(fun time -> not (Float.is_finite time)) admitted_at
  then Error "event queue admission time must be finite"
  else
    (* Even before the first sender's ledger has caught up, a return
       transfer needs a live pending selection at its destination. *)
    match
      Destination.decide same_operation
        (fun previous -> previous = transfer && Clock.exact previous.source transfer.source)
        matches (fun (entry : pending_selection) -> Clock.exact entry.source transfer.source)
        state.accepted_transfer_projections state.pending_entries
    with
    | Replay -> Ok (state, Transfer_already_projected)
    | Operation_conflict -> Error "target transfer operation ID conflicts with its durable projection"
    | Receive ->
      (* A source transition can still be represented by the WAL alone.
         Replaying it does not advance the snapshot revision. As with
         reprioritization, fence the new entry with its commit revision. *)
      if Int64.equal state.revision Int64.max_int then Error "event queue revision exhausted"
      else
        let* next = insert_new_source ~admitted_revision:(Int64.succ state.revision)
            ~first_admitted_at:admitted_at transfer.source state in
        Ok (bind next, Transfer_projected)
    | Attach -> Ok (bind state, Transfer_already_projected)
    | Source_conflict -> Error "target transfer source identity has a different durable snapshot"
    | Ambiguous -> Error "target transfer source identity is duplicated in durable state"
;;

;;

let mark_transition_projected ~transition_id ~retain_previous state =
  let matching, remaining =
    List.partition
      (fun (entry : outbox_entry) ->
         String.equal entry.receipt.transition_id transition_id)
      state.transition_outbox
  in
  match matching with
  | [ entry ] ->
    (* The caller checks retention when a receipt leaves the full slot.
       An HTTP operator or a paused operation can still replay a compact
       receipt by id. Automated events with no such caller stay answerable
       through their reaction ledger. *)
    let open Result.Syntax in
    let* retain =
      match state.last_transition with
      | Some receipt when retain_previous receipt ->
        if Clock.finite (transition_source receipt.transition) then Ok true
        else Error "cannot compact a retained source with a nonfinite timestamp"
      | Some _ | None -> Ok false
    in
    let projected_dispositions =
      match state.last_transition with
      | Some receipt when retain ->
        durable_of_projected_receipt receipt :: state.projected_dispositions
      | Some _ | None -> state.projected_dispositions
    in
    let evicted_transition_ids =
      match state.last_transition with
      | Some receipt when not retain ->
        List.take max_transition_outbox_entries
          (receipt.transition_id :: state.evicted_transition_ids)
      | Some _ | None -> state.evicted_transition_ids
    in
    Ok
      { state with
        last_transition = Some entry.receipt
      ; projected_dispositions
      ; evicted_transition_ids
      ; transition_outbox = remaining
      }
  | _ :: _ :: _ ->
    Error
      (Printf.sprintf
         "duplicate event queue transition id in outbox: %s"
         transition_id)
  | [] ->
    (match
       List.find_opt
         (fun disposition ->
            String.equal (durable_transition_id disposition) transition_id)
         (projected_dispositions state)
     with
     | Some _ -> Ok state
     | None ->
       if transition_id_is_evicted transition_id state
       then Ok state
       else Error (Printf.sprintf "event queue transition not found: %s" transition_id))
;;
let reconcile_pending ~first_admitted_at pending state =
  let available_by_identity =
    List.fold_left
      (fun acc (entry : pending_selection) ->
         let key = Keeper_event_queue.stimulus_identity entry.source in
         let existing =
           Option.value
             ~default:[]
             (Keeper_event_queue.Stimulus_identity_map.find_opt key acc)
         in
         Keeper_event_queue.Stimulus_identity_map.add
           key
           (existing @ [ entry ])
           acc)
      Keeper_event_queue.Stimulus_identity_map.empty
      state.pending_entries
  in
  (* [Stimulus_identity_map] indexes by [stimulus_identity] (kind + post_id) in
     O(log N). Compare the full snapshot inside the bucket. Structural
     [=] would give a legacy NaN sibling a fresh arrival on every write. *)
  let take_matching (source : Keeper_event_queue.stimulus) available_map =
    let key = Keeper_event_queue.stimulus_identity source in
    match Keeper_event_queue.Stimulus_identity_map.find_opt key available_map with
    | None -> None, available_map
    | Some bucket ->
      let rec pull skipped = function
        | [] -> None, available_map
        | (entry : pending_selection) :: rest when Clock.retained entry.source source ->
          let remaining = List.rev_append skipped rest in
          let updated_map =
            match remaining with
            | [] -> Keeper_event_queue.Stimulus_identity_map.remove key available_map
            | _ :: _ -> Keeper_event_queue.Stimulus_identity_map.add key remaining available_map
          in
          Some entry, updated_map
        | entry :: rest -> pull (entry :: skipped) rest
      in
      pull [] bucket
  in
  let rec reconcile available acc next_arrival = function
    | [] -> List.rev acc, next_arrival
    | source :: rest ->
      let existing, available = take_matching source available in
      let entry, next_arrival =
        match existing with
        | Some entry -> entry, next_arrival
        | None ->
          ( { source; admitted_revision = state.revision
            ; arrival = next_arrival; checkpoint_retentions = 0
            ; first_admitted_at }
          , Int64.succ next_arrival )
      in
      reconcile available (entry :: acc) next_arrival rest
  in
  (* Urgency order is a property of the pending list, not of the
     reprioritize/defer transitions alone: an [Immediate] arrival lands ahead
     of every [Normal] entry on arrival, and the sort is stable so arrival
     order is kept among entries of the same urgency. *)
  let pending_entries, next_arrival =
    Keeper_event_queue.sort_by_urgency pending
    |> Keeper_event_queue.to_list
    |> Keeper_event_queue.uniq_stimuli
    |> reconcile available_by_identity [] state.next_arrival
  in
  { state with pending_entries; next_arrival }
;;

let with_pending pending state = reconcile_pending ~first_admitted_at:None pending state

let with_pending_at ~admitted_at pending state =
  if not (Float.is_finite admitted_at)
  then Error "event queue admission time must be finite"
  else (
    let next = reconcile_pending ~first_admitted_at:(Some admitted_at) pending state in
    (* General queue replacement can introduce a source without going
       through plan_admission. Reconciliation retains the arrival of every
       exact sibling, so only new identities need the wire check. *)
    let rec check count = function
      | [] ->
        if count > max_pending_entries && count > List.length state.pending_entries
        then Error capacity_error
        else Ok next
      | (item : pending_selection) :: rest ->
        if Int64.compare item.arrival state.next_arrival < 0
        then check (count + 1) rest
        else
          match Keeper_event_queue.validate_delivery_identity item.source with
          | Error _ as error -> error
          | Ok () -> check (count + 1) rest
    in
    if Int64.compare next.next_arrival state.next_arrival < 0
    then Error "event queue arrival number exhausted"
    else check 0 next.pending_entries)
;;

let with_revision revision state = { state with revision }

(* For this single-entry selection, rank [Immediate] first and use
   [last_non_immediate_served] to prefer a [Normal] or [Low] lane without
   wall-clock aging. Within a lane, the first ready entry in [pending_entries]
   wins, preserving FIFO arrival order and [defer_pending_batch] lane rotation.
   The lane preference does not bound an individual entry's wait. *)
let first_ready_entry ~last_non_immediate_served ~ready entries =
  entries
  |> List.filter (fun entry -> ready entry.source)
  |> List.fold_left
       (fun best entry ->
          match best with
          | None -> Some entry
          | Some current ->
            let cmp =
              Keeper_event_queue.compare_selection_urgency
                ~last_non_immediate_served
                entry.source.urgency
                current.source.urgency
            in
            if cmp < 0
            then Some entry
            else Some current)
       None
;;

let peek_when ~now:_ ~ready state =
  Option.map
    (fun entry -> entry.source)
    (first_ready_entry
       ~last_non_immediate_served:state.last_non_immediate_served
       ~ready
       state.pending_entries)
;;

let validate_pending_selection
      ~(selection : pending_selection)
      state
  =
  let matching =
    state.pending_entries
    |> List.filter (fun entry ->
      Keeper_event_queue.stimulus_identity_equal
        selection.source
        entry.source)
  in
  let entry_equal, source_equal =
    match matching with
    | [ actual ] ->
      let same = Clock.exact actual.source selection.source in
      (same && actual = selection && Option.equal Clock.same_clock
         actual.first_admitted_at selection.first_admitted_at, same)
    | _ -> (false, false)
  in
  (match
     Keeper_event_queue_transition_laws.validate_decide
       (count_class_of_list matching)
       entry_equal
       source_equal
   with
  | Keeper_event_queue_transition_laws.PV_Exact -> Ok ()
  | Keeper_event_queue_transition_laws.PV_Snapshot_changed ->
      Error "event queue pending selection typed snapshot changed"
  | Keeper_event_queue_transition_laws.PV_Incarnation_changed ->
      Error "event queue pending selection incarnation changed"
  | Keeper_event_queue_transition_laws.PV_Not_present ->
      Error "event queue pending selection is no longer present"
  | Keeper_event_queue_transition_laws.PV_Duplicated ->
      Error "event queue pending selection is present more than once")
;;

let ack_pending ~(selection : pending_selection) state =
  match validate_pending_selection ~selection state with
  | Error _ as error -> error
  | Ok () ->
    let pending_entries =
      List.filter (Fun.negate (( = ) selection)) state.pending_entries
    in
    let last_non_immediate_served =
      match non_immediate_urgency selection.source.urgency with
      | Some _ as served -> served
      | None -> state.last_non_immediate_served
    in
    Ok { state with pending_entries; last_non_immediate_served }
;;

(* A checkpoint-yield turn retains Connector_attention entries instead of
   acking them (see [Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome]).
   That retention is a typed fact about delivery, so it is counted on the
   entry itself — durably, because the retention decision spans cycles and a
   server restart must not reset it. The returned selection carries the new
   count: validation is structural, so the caller's pre-bump snapshot is
   spent and must not be reused for a later ack or defer of this entry. *)
let note_checkpoint_retention ~(selection : pending_selection) state =
  match validate_pending_selection ~selection state with
  | Error _ as error -> error
  | Ok () ->
    let retentions = selection.checkpoint_retentions + 1 in
    let updated = { selection with checkpoint_retentions = retentions } in
    let pending_entries =
      List.map
        (fun entry -> if entry = selection then updated else entry)
        state.pending_entries
    in
    Ok ({ state with pending_entries }, (updated, retentions))
;;

let reprioritize_pending
      ~(selection : pending_selection)
      ~urgency
      state
  =
  match validate_pending_selection ~selection state with
  | Error _ as error -> error
  | Ok () ->
    if selection.source.urgency = urgency
    then Ok (state, state.revision)
    else if Int64.equal state.revision Int64.max_int
    then Error "event queue revision exhausted"
    else
      let next_revision = Int64.succ state.revision in
      let updated =
        { source = { selection.source with urgency }
        ; admitted_revision = next_revision
        ; arrival = selection.arrival
        ; checkpoint_retentions = selection.checkpoint_retentions
        ; first_admitted_at = selection.first_admitted_at
        }
      in
      let pending_entries =
        List.map
          (fun entry -> if entry = selection then updated else entry)
          state.pending_entries
      in
      let state = { state with pending_entries } in
      Ok (with_pending (pending state) state, next_revision)
;;

let defer_pending_batch ~selections state =
  let rec validate = function
    | [] -> Ok ()
    | selection :: rest ->
      (match validate_pending_selection ~selection state with
       | Error _ as error -> error
       | Ok () -> validate rest)
  in
  match validate selections with
  | Error _ as error -> error
  | Ok () ->
    match selections with
    | [] -> Ok (state, state.revision)
    | _ :: _ when Int64.equal state.revision Int64.max_int ->
      Error "event queue revision exhausted"
    | _ :: _ ->
      let next_revision = Int64.succ state.revision in
      let channels = List.filter_map (fun (selection : pending_selection) ->
        Keeper_event_queue.connector_attention_channel selection.source.payload) selections in
      let moves (entry : pending_selection) =
        List.mem entry selections
        || match Keeper_event_queue.connector_attention_channel entry.source.payload with
           | None -> false
           | Some channel ->
             List.exists (Keeper_continuation_channel.same_conversation channel) channels
      in
      (* Partition the original queue once. Iterating admitted rows and
         individually moving them would put an admitted conversation prefix
         behind its unadmitted suffix, or reverse the prefix itself. *)
      let deferred, remaining = List.partition moves state.pending_entries in
      let deferred = List.map (fun entry ->
        {entry with admitted_revision=next_revision}) deferred in
      let state = {state with pending_entries=remaining @ deferred} in
      Ok (with_pending (pending state) state, next_revision)
;;

open Result.Syntax

let pending_transition_id transition =
  let action = match transition with
    | Cancel_accepted _ -> Keeper_queue_operation_laws.Cancel
    | Transfer_accepted _ -> Transfer
    | Ack_source_terminal _ -> Acknowledge
  in
  Keeper_event_queue_operation_id.transition action (disposition_operation_id transition)
;;

let event_id_of_transition transition_id =
  "keeper-event-queue-transition:" ^ transition_id
;;

let validate_accepted_cancellation (cancellation : accepted_cancellation) =
  if String.equal (String.trim cancellation.source.post_id) ""
  then Error "accepted cancellation source post id must not be empty"
  else if Int64.compare cancellation.source_incarnation 0L < 0
  then Error "accepted cancellation source incarnation must not be negative"
  else if not (is_operation_id cancellation.operator_operation_id)
  then Error "accepted cancellation operator operation id must be non-empty text without control characters"
  (* The snapshot keeps the text with control characters turned into spaces,
     and one blank reason there would close this Keeper's whole queue. *)
  else if String.equal (String.trim (Safe_ops.sanitize_text_utf8 cancellation.reason)) ""
  then Error "accepted cancellation reason must not be empty"
  else Keeper_event_queue.validate_delivery_identity cancellation.source
;;

let source_terminal_receipt_of_stimulus source =
  match source.Keeper_event_queue.payload with
  | Keeper_event_queue.Hitl_resolved resolution -> Ok (Hitl_terminal resolution)
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Schedule_due _
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Completion_authority_rejected _
  (* The approval twin of the rejection: it is not a repair receipt either,
     and its producer is the one being woken. *)
  | Keeper_event_queue.Task_outcome _
  | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Workspace_message _
  (* Transferable receipts are the ones an operator can hand to another
     Keeper. A delegation answer belongs to the Keeper that asked; moving it
     would deliver an answer to someone who never asked. *)
  | Keeper_event_queue.Delegate_completed _
  (* Same reason: an answer belongs to the Keeper that asked the question. *)
  | Keeper_event_queue.Ask_answered _
  (* Same reason: an async composition's result belongs to the Keeper that
     submitted it. *)
  | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Check_run_finished _
  | Keeper_event_queue.Fork_completed _
  (* A patchbay event carries a sentence and, for the end of a deliberation
     or of a check, the words it ended with, and no terminal payload an
     operator could acknowledge in the Keeper's place. *)
  | Keeper_event_queue.Patchbay_event _ ->
    Error "source event does not carry a typed terminal receipt"
;;

let validate_accepted_source_terminal
      (source_terminal : accepted_source_terminal)
  =
  if String.equal (String.trim source_terminal.source.post_id) ""
  then Error "source-terminal ACK source post id must not be empty"
  else if Int64.compare source_terminal.source_incarnation 0L < 0
  then Error "source-terminal ACK source incarnation must not be negative"
  else if not (is_operation_id source_terminal.operator_operation_id)
  then Error "source-terminal ACK operation id must be non-empty text without control characters"
  else (
    match source_terminal.source_receipt with
    | Turn_completed -> Ok ()
    | Hitl_terminal _ as expected ->
      let* receipt = source_terminal_receipt_of_stimulus source_terminal.source in
      if receipt = expected
      then Ok ()
      else Error "source-terminal ACK receipt does not match source payload")
;;

let validate_transition = function
  | Cancel_accepted cancellation -> validate_accepted_cancellation cancellation
  | Transfer_accepted transfer -> validate_accepted_transfer transfer
  | Ack_source_terminal source_terminal ->
    validate_accepted_source_terminal source_terminal
;;

let transition_kind_of = function
  | Cancel_accepted _ -> Keeper_event_queue_transition_laws.TK_Cancel
  | Transfer_accepted _ -> Keeper_event_queue_transition_laws.TK_Transfer
  | Ack_source_terminal _ -> Keeper_event_queue_transition_laws.TK_Ack_terminal
;;

(* Pure receipt-vs-stimuli invariant shared by the live pending-transition
   path and the persist decode boundary. *)
let validate_transition_for_stimuli transition stimuli =
  let source_matches =
    match stimuli with
    | [ source ] -> Clock.exact (transition_source transition) source
    | _ -> false
  in
  (match
     Keeper_event_queue_transition_laws.stimuli_decide
       (transition_kind_of transition)
       (count_class_of_list stimuli)
       source_matches
   with
  | Keeper_event_queue_transition_laws.SD_Accept -> Ok ()
  | Keeper_event_queue_transition_laws.SD_Source_mismatch -> (
      match transition with
      | Cancel_accepted _ ->
          Error
            "accepted cancellation source does not match its exact event stimulus"
      | Transfer_accepted _ ->
          Error
            "accepted transfer source does not match its exact event stimulus"
      | Ack_source_terminal _ ->
          Error "source-terminal receipt does not match its exact event stimulus")
  | Keeper_event_queue_transition_laws.SD_Count_error -> (
      match transition with
      | Cancel_accepted _ ->
          Error
            "accepted cancellation requires exactly one accepted event stimulus"
      | Transfer_accepted _ ->
          Error
            "accepted transfer requires exactly one accepted event stimulus"
      | Ack_source_terminal _ ->
          Error
            "source-terminal ACK requires exactly one accepted event stimulus"))
;;

let receipt_for_pending_transition ~applied_at ~transition =
  let transition_id = pending_transition_id transition in
  { transition_id
  ; event_id = event_id_of_transition transition_id
  ; applied_at
  ; transition
  }
;;

let apply_pending_transition ~applied_at ~transition ~source ~pending state =
  if not (Float.is_finite applied_at)
  then Error "event queue transition application time must be finite"
  else if List.length state.transition_outbox >= max_transition_outbox_entries
  then
    Error
      (Printf.sprintf
         "event queue transition outbox capacity reached (%d)"
         max_transition_outbox_entries)
  else
    let* () = validate_transition transition in
    let* () = validate_transition_for_stimuli transition [ source ] in
    let receipt = receipt_for_pending_transition ~applied_at ~transition in
    let state = with_pending pending state in
    let last_non_immediate_served =
      match non_immediate_urgency_of_transition transition with
      | Some _ as served -> served
      | None -> state.last_non_immediate_served
    in
    Ok
      ( { state with
          transition_outbox =
            state.transition_outbox @ [ { receipt; stimuli = [ source ] } ]
        ; last_non_immediate_served
        }
      , Transition_applied receipt )
;;

let prior_disposition_by_operation_id operation_id state =
  let is_same_operation disposition =
    String.equal (durable_operation_id disposition) operation_id
  in
  match
    List.find_opt
      (fun (entry : outbox_entry) ->
         String.equal
           (disposition_operation_id entry.receipt.transition)
           operation_id)
      state.transition_outbox
  with
  | Some entry -> Some (Current_receipt entry.receipt)
  | None -> List.find_opt is_same_operation (projected_dispositions state)
;;

let prior_disposition_kind_of_operation ~requested = function
  | None -> Keeper_event_queue_transition_laws.PD_None
  | Some (Current_receipt receipt) ->
      if transition_equal receipt.transition requested
      then Keeper_event_queue_transition_laws.PD_Current_exact
      else Keeper_event_queue_transition_laws.PD_Current_other
  | Some (Projected_witness witness) -> (
      match witness_receipt_for_exact_transition witness requested with
      | Ok _ -> Keeper_event_queue_transition_laws.PD_Projected_exact
      | Error _ -> Keeper_event_queue_transition_laws.PD_Projected_other)
;;

let accepted_pending_replay ~kind ~requested ~operator_operation_id ~conflict
    state
  =
  (match
     Keeper_event_queue_transition_laws.replay_decide
       kind
       (prior_disposition_kind_of_operation
          ~requested
          (prior_disposition_by_operation_id operator_operation_id state))
   with
  | Keeper_event_queue_transition_laws.RD_Fresh ->
    if Keeper_event_queue_operation_id.is_retired
         ~evicted_transition_ids:state.evicted_transition_ids operator_operation_id
    then Error conflict
    else Ok None
  | Keeper_event_queue_transition_laws.RD_Already -> (
      match prior_disposition_by_operation_id operator_operation_id state with
      | Some (Current_receipt receipt) -> Ok (Some receipt)
      | Some (Projected_witness witness) ->
          witness_receipt_for_exact_transition witness requested
          |> Result.map Option.some
          |> Result.map_error (fun _ -> conflict)
      | None -> Error conflict)
  | Keeper_event_queue_transition_laws.RD_Conflict -> Error conflict)
;;

let accepted_pending_cancellation_replay cancellation state =
  accepted_pending_replay
    ~kind:Keeper_event_queue_transition_laws.TK_Cancel
    ~requested:(Cancel_accepted cancellation)
    ~operator_operation_id:cancellation.operator_operation_id
    ~conflict:
      (Printf.sprintf
         "accepted cancellation operation conflict: %s"
         cancellation.operator_operation_id)
    state
;;

let cancel_pending_accepted
      ~applied_at
      ~cancellation
      state
  =
  let transition = Cancel_accepted cancellation in
  match accepted_pending_cancellation_replay cancellation state with
  | Error _ as error -> error
  | Ok (Some receipt) ->
    Ok (state, Transition_already_applied receipt)
  | Ok None ->
    let* () = validate_accepted_cancellation cancellation in
    let* () =
      (* Identity and admission revision, not full structural equality:
         a live entry can carry checkpoint retentions the receipt cannot
         know, so exact-selection comparison would fail against a retained
         entry. *)
      resolve_pending_selection
        ~source_ref:(source_snapshot_ref cancellation.source)
        ~source_incarnation:cancellation.source_incarnation
        state
      |> Result.map (fun _ -> ())
    in
    let matching, retained =
      Keeper_event_queue.to_list (pending state)
      |> List.partition (fun source ->
        Keeper_event_queue.stimulus_identity_equal cancellation.source source)
    in
    (match matching with
     | [] -> Error "accepted cancellation source is not pending"
     | _ :: _ :: _ -> Error "accepted cancellation source identity is duplicated"
     | [ source ] when not (Clock.exact source cancellation.source) ->
       Error "accepted cancellation source snapshot changed"
     | [ source ] ->
       let pending = Keeper_event_queue.of_list retained in
       apply_pending_transition
         ~applied_at
         ~transition
         ~source
         ~pending
         state)
;;

let accepted_pending_transfer_replay transfer state =
  accepted_pending_replay
    ~kind:Keeper_event_queue_transition_laws.TK_Transfer
    ~requested:(Transfer_accepted transfer)
    ~operator_operation_id:transfer.operator_operation_id
    ~conflict:
      (Printf.sprintf
         "accepted transfer operation conflict: %s"
         transfer.operator_operation_id)
    state
;;

let transfer_pending_accepted
      ~applied_at
      ~transfer
      state
  =
  let transition = Transfer_accepted transfer in
  match accepted_pending_transfer_replay transfer state with
  | Error _ as error -> error
  | Ok (Some receipt) -> Ok (state, Transition_already_applied receipt)
  | Ok None ->
    let* () = validate_accepted_transfer transfer in
    let* () =
      (* Identity and admission revision, not full structural equality:
         a live entry can carry checkpoint retentions the receipt cannot
         know, so exact-selection comparison would fail against a retained
         entry. *)
      resolve_pending_selection
        ~source_ref:(source_snapshot_ref transfer.source)
        ~source_incarnation:transfer.source_incarnation
        state
      |> Result.map (fun _ -> ())
    in
    let matching, retained =
      Keeper_event_queue.to_list (pending state)
      |> List.partition (fun source ->
        Keeper_event_queue.stimulus_identity_equal transfer.source source)
    in
    (match matching with
     | [] -> Error "accepted transfer source is not pending"
     | _ :: _ :: _ -> Error "accepted transfer source identity is duplicated"
     | [ source ] when not (Clock.exact source transfer.source) ->
       Error "accepted transfer source snapshot changed"
     | [ source ] ->
       let pending = Keeper_event_queue.of_list retained in
       apply_pending_transition
         ~applied_at
         ~transition
         ~source
         ~pending
         state)
;;

let accepted_pending_source_terminal_ack_replay source_terminal state =
  (* The fingerprint encodes only the terminal kind. Its typed receipt
     must also agree with the full payload supplied on replay. *)
  let* () = validate_accepted_source_terminal source_terminal in
  accepted_pending_replay
    ~kind:Keeper_event_queue_transition_laws.TK_Ack_terminal
    ~requested:(Ack_source_terminal source_terminal)
    ~operator_operation_id:source_terminal.operator_operation_id
    ~conflict:
      (Printf.sprintf
         "source-terminal ACK operation conflict: %s"
         source_terminal.operator_operation_id)
    state
;;

let turn_terminal_operation_id ~admitted_revision source =
  Keeper_event_queue_operation_id.turn ~admitted_revision ~source_ref:(source_snapshot_ref source)
;;

let schedule_cancel_operation_id ~keeper_name ~admitted_revision source =
  Keeper_event_queue_operation_id.schedule ~keeper_name ~admitted_revision
    ~source_ref:(source_snapshot_ref source)
;;

(* The scheduler queues an occurrence as a row of its own, or a cable carries
   its tick. *)
let schedule_can_leave = function
  | Source_schedule_due | Source_patchbay_event -> true
  | Source_board_signal | Source_board_attention | Source_bootstrap
  | Source_connector_attention | Source_hitl_resolved | Source_ask_answered
  | Source_completion_authority_rejected | Source_task_outcome | Source_task_cancelled
  | Source_workspace_message | Source_delegate_completed | Source_composition_completed
  | Source_fork_completed | Source_check_run_finished | Source_tool_result_ready -> false
;;

let is_schedule_cancel_cancellation
      ~keeper_name
      (cancellation : accepted_cancellation)
  =
  schedule_can_leave (projected_source_kind cancellation.source.payload)
  && String.equal
    cancellation.operator_operation_id
    (schedule_cancel_operation_id
       ~keeper_name
       ~admitted_revision:cancellation.source_incarnation
       cancellation.source)
;;

let ack_pending_source_terminal
      ~applied_at
      ~source_terminal
      state
  =
  let ack = Ack_source_terminal source_terminal in
  match accepted_pending_source_terminal_ack_replay source_terminal state with
  | Error _ as error -> error
  | Ok (Some receipt) -> Ok (state, Transition_already_applied receipt)
  | Ok None ->
    let* () =
      (* Identity and admission revision, not full structural equality:
         a live entry can carry checkpoint retentions the receipt cannot
         know, so exact-selection comparison would fail against a retained
         entry. *)
      resolve_pending_selection
        ~source_ref:(source_snapshot_ref source_terminal.source)
        ~source_incarnation:source_terminal.source_incarnation
        state
      |> Result.map (fun _ -> ())
    in
    let matching, retained =
      Keeper_event_queue.to_list (pending state)
      |> List.partition (fun source ->
        Keeper_event_queue.stimulus_identity_equal source_terminal.source source)
    in
    (match matching with
     | [] -> Error "source-terminal ACK source is not pending"
     | _ :: _ :: _ ->
       Error "source-terminal ACK source identity is duplicated"
     | [ source ] when not (Clock.exact source source_terminal.source) ->
       Error "source-terminal ACK source snapshot changed"
     | [ source ] ->
       let pending = Keeper_event_queue.of_list retained in
       apply_pending_transition
         ~applied_at
         ~transition:ack
         ~source
         ~pending
       state)
;;

let terminalize_pending_turn_completed
      ~applied_at
      ~selection
      state
  =
  let { source; admitted_revision } = selection in
  let operator_operation_id =
    turn_terminal_operation_id
      ~admitted_revision
      source
  in
  let source_terminal =
    { source
    ; source_incarnation = admitted_revision
    ; operator_operation_id
    ; source_receipt = Turn_completed
    }
  in
  let* prior = accepted_pending_source_terminal_ack_replay source_terminal state in
  match prior with
  | Some receipt -> Ok (state, Transition_already_applied receipt)
  | None ->
    let* () = validate_pending_selection ~selection state in
    ack_pending_source_terminal
      ~applied_at
      ~source_terminal
      state
;;

(* A turn leaves its batch pending until its terminal receipt, and a
   schedule withdrawal, a transfer or another source's terminal may remove an
   entry of that batch meanwhile; a withdrawal fold reads the pending list
   once and may find an entry already settled when it reaches it. The
   operation's own receipt answers first, so a replay still reads as a
   replay; only an operation with no receipt whose source identity is gone
   from the pending entries has nothing left to do. *)
let pending_source_left ~operator_operation_id ~source state =
  Option.is_none (prior_disposition_by_operation_id operator_operation_id state)
  && not
       (List.exists
          (fun entry ->
             match Keeper_event_queue.scheduled_wake source with
             | Some _ ->
               (* A new priority changes the exact selection. The old
                  turn or withdrawal must see that conflict, not absence. *)
               String.equal source.post_id entry.source.post_id
               && Option.is_some (Keeper_event_queue.scheduled_wake entry.source)
             | None -> Keeper_event_queue.stimulus_identity_equal source entry.source)
          state.pending_entries)
;;

let pending_turn_selection_withdrawn ~(selection : pending_selection) state =
  pending_source_left
    ~operator_operation_id:
      (turn_terminal_operation_id
         ~admitted_revision:selection.admitted_revision
         selection.source)
    ~source:selection.source
    state
;;

let pending_cancellation_source_withdrawn ~(cancellation : accepted_cancellation) state =
  pending_source_left
    ~operator_operation_id:cancellation.operator_operation_id
    ~source:cancellation.source
    state
;;

type admitted_selection_standing =
  | Admitted_selection_pending
  | Admitted_selection_withdrawn

let admitted_selection_standing ~selection state =
  if pending_turn_selection_withdrawn ~selection state
  then Ok Admitted_selection_withdrawn
  else
    validate_pending_selection ~selection state
    |> Result.map (fun () -> Admitted_selection_pending)
;;

let restore_pending_transition entry state apply =
  let* replayed, result = apply state in
  let actual_receipt =
    match result with
    | Transition_applied receipt | Transition_already_applied receipt -> receipt
  in
  match
    List.find_opt
      (fun (actual : outbox_entry) ->
         transition_receipt_equal entry.receipt actual.receipt)
      replayed.transition_outbox
  with
  | Some actual
    when transition_receipt_equal entry.receipt actual_receipt
         && List.equal Clock.exact actual.stimuli entry.stimuli ->
    Ok replayed
  | Some _ | None ->
    Error
      (Printf.sprintf
         "pending transition WAL replay conflict: %s"
         entry.receipt.transition_id)
;;

let replay_transition_outbox_entry entry state =
  let open Result.Syntax in
  let* () = validate_transition_for_stimuli entry.receipt.transition entry.stimuli in
  match
    List.find_opt
      (fun (current : outbox_entry) ->
         String.equal current.receipt.transition_id entry.receipt.transition_id)
      state.transition_outbox
  with
  | Some current
    when transition_receipt_equal current.receipt entry.receipt
         && List.equal Clock.exact current.stimuli entry.stimuli -> Ok state
  | Some current ->
    Error
      (Printf.sprintf
         "event queue WAL conflicts with checkpointed outbox: %s"
         current.receipt.transition_id)
  | None ->
    (match
       List.find_opt
         (fun disposition -> durable_matches_receipt disposition entry.receipt)
         (projected_dispositions state)
     with
     | Some _ -> Ok state
     | None ->
       let applied_at = entry.receipt.applied_at in
       restore_pending_transition entry state (fun state ->
         match entry.receipt.transition with
         | Cancel_accepted cancellation ->
           cancel_pending_accepted ~applied_at ~cancellation state
         | Transfer_accepted transfer ->
           transfer_pending_accepted ~applied_at ~transfer state
         | Ack_source_terminal source_terminal ->
           ack_pending_source_terminal ~applied_at ~source_terminal state))
;;
