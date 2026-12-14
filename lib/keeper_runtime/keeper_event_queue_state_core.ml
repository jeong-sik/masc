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
  | Fusion_terminal of Keeper_event_queue.fusion_completion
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
  | Projected_fusion_terminal
  | Projected_hitl_terminal
  | Projected_turn_completed

type projected_source_kind =
  | Source_board_signal
  | Source_board_attention
  | Source_bootstrap
  | Source_fusion_completed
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
  | Source_owned_job_completed
  | Source_tool_result_ready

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
  | Projected_fusion_terminal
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
  |> Yojson.Safe.to_string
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
  List.fold_left
    (fun queue entry ->
       Keeper_event_queue.enqueue queue entry.source)
    Keeper_event_queue.empty
    state.pending_entries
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

let projected_kind_of_transition = function
  | Cancel_accepted cancellation ->
    Projected_cancel { reason_ref = disposition_reason_ref cancellation.reason }
  | Transfer_accepted transfer ->
    Projected_transfer
      { from_keeper = transfer.from_keeper
      ; to_keeper = transfer.to_keeper
      ; target_trace_id = transfer.target_trace_id
      }
  | Ack_source_terminal { source_receipt = Fusion_terminal _; _ } ->
    Projected_fusion_terminal
  | Ack_source_terminal { source_receipt = Hitl_terminal _; _ } ->
    Projected_hitl_terminal
  | Ack_source_terminal { source_receipt = Turn_completed; _ } ->
    Projected_turn_completed
;;

let projected_source_kind = function
  | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _ -> Source_board_signal
  | Keeper_event_queue.Board_attention _ -> Source_board_attention
  | Keeper_event_queue.Bootstrap -> Source_bootstrap
  | Keeper_event_queue.Fusion_completed _ -> Source_fusion_completed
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
  | Keeper_event_queue.Owned_job_completed _ -> Source_owned_job_completed
;;

let transition_ref transition =
  let module Ref = Keeper_event_queue_transition_reference in
  let source_ref = source_snapshot_ref (transition_source transition) in
  match transition with
  | Cancel_accepted cancellation ->
    Ref.digest
      [ "kind", `String "cancel"
      ; "source_ref", `String source_ref
      ; "source_incarnation", `Intlit (Int64.to_string cancellation.source_incarnation)
      ; "operator_operation_id", `String cancellation.operator_operation_id
      ; "reason", `String cancellation.reason
      ]
  | Transfer_accepted transfer ->
    Ref.transfer ~source_ref ~source_incarnation:transfer.source_incarnation
      ~operator_operation_id:transfer.operator_operation_id ~from_keeper:transfer.from_keeper
      ~to_keeper:transfer.to_keeper ~target_trace_id:transfer.target_trace_id
  | Ack_source_terminal terminal ->
    let kind = match terminal.source_receipt with
      | Fusion_terminal _ -> "fusion"
      | Hitl_terminal _ -> "hitl"
      | Turn_completed -> "turn_completed"
    in
    Ref.digest
      [ "kind", `String "source_terminal"
      ; "source_ref", `String source_ref
      ; "source_incarnation", `Intlit (Int64.to_string terminal.source_incarnation)
      ; "operator_operation_id", `String terminal.operator_operation_id
      ; "source_receipt_kind", `String kind
      ]
;;

let witness_of_receipt receipt =
  let transition = receipt.transition in
  let source = transition_source transition in
  { transition_id = receipt.transition_id
  ; event_id = receipt.event_id
  ; applied_at = receipt.applied_at
  ; operator_operation_id = disposition_operation_id transition
  ; transition_ref = transition_ref transition
  ; source_ref = source_snapshot_ref source
  ; post_id = source.post_id
  ; urgency = source.urgency
  ; source_arrived_at = source.arrived_at
  ; source_kind = projected_source_kind source.payload
  ; source_incarnation = transition_source_incarnation transition
  ; kind = projected_kind_of_transition transition
  }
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
  if String.equal witness.transition_ref (transition_ref transition)
  then
    Ok
      { transition_id = witness.transition_id
      ; event_id = witness.event_id
      ; applied_at = witness.applied_at
      ; transition
      }
  else Error "projected disposition transition fingerprint conflicts"
;;

let durable_matches_receipt disposition (receipt : transition_receipt) =
  match disposition with
  | Current_receipt current ->
    String.equal current.transition_id receipt.transition_id
    && String.equal current.event_id receipt.event_id
    && Float.equal current.applied_at receipt.applied_at
    && current.transition = receipt.transition
  | Projected_witness witness ->
    String.equal witness.transition_id receipt.transition_id
    && String.equal witness.event_id receipt.event_id
    && Float.equal witness.applied_at receipt.applied_at
    && String.equal witness.transition_ref (transition_ref receipt.transition)
;;

let transition_receipt_is_projected receipt state =
  List.exists
    (fun disposition -> durable_matches_receipt disposition receipt)
    (projected_dispositions state)
;;

(* A wire snapshot can list different urgencies in any order. Regroup in
   linear time, preserving the order and incarnation of every existing entry
   within its lane. The new arrival goes last in its own lane. *)
let insert_new_source ~admitted_revision ~first_admitted_at (source : Keeper_event_queue.stimulus) state =
  if List.compare_length_with state.pending_entries max_pending_entries >= 0 then
    Error (Printf.sprintf "event queue pending capacity reached (%d)" max_pending_entries)
  else if Int64.equal state.next_arrival Int64.max_int then
    Error "event queue arrival number exhausted"
  else
    let inserted =
      { source; admitted_revision; arrival = state.next_arrival
      ; checkpoint_retentions = 0; first_admitted_at }
    in
    let ordered immediate normal low =
      List.rev_append immediate (List.rev_append normal (List.rev low))
    in
    let rec collect immediate normal low = function
      | [] ->
        (match source.urgency with
         | Immediate -> ordered (inserted :: immediate) normal low
         | Normal -> ordered immediate (inserted :: normal) low
         | Low -> ordered immediate normal (inserted :: low))
      | (entry : pending_selection) :: rest ->
        (match entry.source.urgency with
         | Immediate -> collect (entry :: immediate) normal low rest
         | Normal -> collect immediate (entry :: normal) low rest
         | Low -> collect immediate normal (entry :: low) rest)
    in
    Ok
      { state with
        pending_entries = collect [] [] [] state.pending_entries
      ; next_arrival = Int64.succ state.next_arrival
      }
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
  match identity with
  | By_event ->
    present_or_admit
      (exists (fun candidate ->
         same_post candidate && Keeper_event_queue.admission_identity_equal candidate source))
  | Unique_post_id ->
    if exists (fun candidate ->
         same_post candidate && not (Keeper_event_queue.stimulus_identity_equal candidate source))
    then Error (Printf.sprintf "conflicting durable stimulus already exists for post_id=%s"
                  source.post_id)
    else present_or_admit (exists same_post)
;;

let validate_accepted_transfer (transfer : accepted_transfer) =
  if String.equal (String.trim transfer.source.post_id) ""
  then Error "accepted transfer source post id must not be empty"
  else if Int64.compare transfer.source_incarnation 0L < 0
  then Error "accepted transfer source incarnation must not be negative"
  else if String.equal (String.trim transfer.operator_operation_id) ""
  then Error "accepted transfer operator operation id must not be empty"
  else if String.equal (String.trim transfer.from_keeper) ""
  then Error "accepted transfer source Keeper must not be empty"
  else if String.equal (String.trim transfer.to_keeper) ""
  then Error "accepted transfer target Keeper must not be empty"
  else if String.equal transfer.from_keeper transfer.to_keeper
  then Error "accepted transfer source and target Keepers must differ"
  else Ok ()
;;

let project_accepted_transfer ?admitted_at (transfer : accepted_transfer) state =
  let open Result.Syntax in
  let* () = validate_accepted_transfer transfer in
  let module Destination = Keeper_event_queue_transition_laws.Destination in
  let same_operation (candidate : accepted_transfer) =
    Destination.same_key String.equal
      transfer.from_keeper transfer.operator_operation_id
      candidate.from_keeper candidate.operator_operation_id
  in
  let unique_post (stimulus : Keeper_event_queue.stimulus) =
    match stimulus.payload with
    | Task_outcome _ | Completion_authority_rejected _ | Schedule_due _ -> true
    | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
    | Tool_result_ready _ | Fusion_completed _ | Connector_attention _ | Hitl_resolved _
    | Ask_answered _ | Task_cancelled _ | Workspace_message _ | Delegate_completed _
    | Composition_completed _ | Owned_job_completed _ -> false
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
      Destination.decide same_operation (( = ) transfer)
        matches (fun (entry : pending_selection) -> entry.source = transfer.source)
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

let take_at_most limit xs =
  let rec loop acc remaining = function
    | [] -> List.rev acc
    | _ when remaining <= 0 -> List.rev acc
    | x :: rest -> loop (x :: acc) (remaining - 1) rest
  in
  loop [] limit xs
;;

(* schema-compat: projected_dispositions rows keep the same constructors and
   JSON fields; only which prior receipts enter the list changed. *)
let mark_transition_projected ~transition_id ~retain_previous state =
  let matching, remaining =
    List.partition
      (fun (entry : outbox_entry) ->
         String.equal entry.receipt.transition_id transition_id)
      state.transition_outbox
  in
  match matching with
  | [ entry ] ->
    (* #38527: the retiring projection is the only moment the prior receipt
       can be judged. A standing asker -- today, a durable paused-work
       disposition receipt keyed by the same operation id, which re-asks by
       [prior_disposition_by_operation_id] -- says the receipt stays; every
       receipt nobody can re-ask (each turn-completion ack, each
       superseded-occurrence cancellation) is dropped here instead of
       accumulating, because the reaction ledger is where its delivery stays
       answerable. The newest receipt still lives in [last_transition], which
       the [projected_dispositions] reader folds in. *)
    let projected_dispositions =
      match state.last_transition with
      | Some receipt when retain_previous receipt ->
        durable_of_projected_receipt receipt :: state.projected_dispositions
      | Some _ | None -> state.projected_dispositions
    in
    let evicted_transition_ids =
      let cleaned =
        List.filter
          (fun id -> not (String.equal id entry.receipt.transition_id))
          state.evicted_transition_ids
      in
      match state.last_transition with
      | Some receipt when not (retain_previous receipt) ->
        let without_prev =
          List.filter
            (fun id -> not (String.equal id receipt.transition_id))
            cleaned
        in
        take_at_most max_transition_outbox_entries (receipt.transition_id :: without_prev)
      | Some _ | None -> cleaned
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
     O(log N), while [entry.source = source] inside the bucket preserves exact
     snapshot equality (including urgency, created_at, and payload fields that
     are not part of the deduplication key). *)
  let take_matching (source : Keeper_event_queue.stimulus) available_map =
    let key = Keeper_event_queue.stimulus_identity source in
    match Keeper_event_queue.Stimulus_identity_map.find_opt key available_map with
    | None -> None, available_map
    | Some bucket ->
      let rec pull skipped = function
        | [] -> None, available_map
        | (entry : pending_selection) :: rest when entry.source = source ->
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
    let next_len = List.length next.pending_entries in
    let prev_len = List.length state.pending_entries in
    if next_len > max_pending_entries && next_len > prev_len
    then
      Error
        (Printf.sprintf
           "event queue pending capacity reached (%d)"
           max_pending_entries)
    else Ok next)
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
    | [ actual ] -> (actual = selection, actual.source = selection.source)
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
      let sorted_pending =
        pending state |> Keeper_event_queue.sort_by_urgency
      in
      Ok (with_pending sorted_pending state, next_revision)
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
      let sorted_pending = state |> pending |> Keeper_event_queue.sort_by_urgency in
      Ok (with_pending sorted_pending state, next_revision)
;;

open Result.Syntax

let pending_transition_id = function
  | Cancel_accepted cancellation ->
    "pending-cancel:" ^ cancellation.operator_operation_id
  | Transfer_accepted transfer ->
    "pending-transfer:" ^ transfer.operator_operation_id
  | Ack_source_terminal source_terminal ->
    "pending-source-terminal-ack:" ^ source_terminal.operator_operation_id
;;

let event_id_of_transition transition_id =
  "keeper-event-queue-transition:" ^ transition_id
;;

let transition_equal left right =
  match left, right with
  | Cancel_accepted left, Cancel_accepted right -> left = right
  | Transfer_accepted left, Transfer_accepted right -> left = right
  | Ack_source_terminal left, Ack_source_terminal right ->
    left = right
  | Cancel_accepted _, (Transfer_accepted _ | Ack_source_terminal _)
  | Transfer_accepted _, (Cancel_accepted _ | Ack_source_terminal _)
  | Ack_source_terminal _, (Cancel_accepted _ | Transfer_accepted _) -> false
;;

let transition_receipt_equal (left : transition_receipt) (right : transition_receipt) =
  String.equal left.transition_id right.transition_id
  && String.equal left.event_id right.event_id
  && Float.equal left.applied_at right.applied_at
  && left.transition = right.transition
;;

let validate_accepted_cancellation (cancellation : accepted_cancellation) =
  if String.equal (String.trim cancellation.source.post_id) ""
  then Error "accepted cancellation source post id must not be empty"
  else if Int64.compare cancellation.source_incarnation 0L < 0
  then Error "accepted cancellation source incarnation must not be negative"
  else if String.equal (String.trim cancellation.operator_operation_id) ""
  then Error "accepted cancellation operator operation id must not be empty"
  else if String.equal (String.trim cancellation.reason) ""
  then Error "accepted cancellation reason must not be empty"
  else Ok ()
;;

let source_terminal_receipt_of_stimulus source =
  match source.Keeper_event_queue.payload with
  | Keeper_event_queue.Fusion_completed completion ->
    Ok (Fusion_terminal completion)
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
  | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _ ->
    Error "source event does not carry a typed terminal receipt"
;;

let validate_accepted_source_terminal
      (source_terminal : accepted_source_terminal)
  =
  if String.equal (String.trim source_terminal.source.post_id) ""
  then Error "source-terminal ACK source post id must not be empty"
  else if Int64.compare source_terminal.source_incarnation 0L < 0
  then Error "source-terminal ACK source incarnation must not be negative"
  else if String.equal (String.trim source_terminal.operator_operation_id) ""
  then Error "source-terminal ACK operation id must not be empty"
  else (
    match source_terminal.source_receipt with
    | Turn_completed -> Ok ()
    | (Fusion_terminal _ | Hitl_terminal _) as expected ->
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
    | [ source ] -> (
        match transition with
        | Cancel_accepted cancellation -> cancellation.source = source
        | Transfer_accepted transfer -> transfer.source = source
        | Ack_source_terminal source_terminal ->
            source_terminal.source = source)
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
    let evicted_transition_ids =
      List.filter
        (fun id -> not (String.equal id receipt.transition_id))
        state.evicted_transition_ids
    in
    Ok
      ( { state with
          evicted_transition_ids
        ; transition_outbox =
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
  | Keeper_event_queue_transition_laws.RD_Fresh -> Ok None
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
     | [ source ] when source <> cancellation.source ->
       Error "accepted cancellation source snapshot changed"
     | [ source ] ->
       let pending =
         List.fold_left
           Keeper_event_queue.enqueue
           Keeper_event_queue.empty
           retained
       in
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
     | [ source ] when source <> transfer.source ->
       Error "accepted transfer source snapshot changed"
     | [ source ] ->
       let pending =
         List.fold_left
           Keeper_event_queue.enqueue
           Keeper_event_queue.empty
           retained
       in
       apply_pending_transition
         ~applied_at
         ~transition
         ~source
         ~pending
         state)
;;

let accepted_pending_source_terminal_ack_replay source_terminal state =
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

(* The prefix is part of every durable turn-terminal ACK operation id, so a
   replayed ACK finds its receipt by the same id. *)
let turn_terminal_operation_id
      ~admitted_revision
      source
  =
  Printf.sprintf
    "turn-attempt-terminal:%Ld:%s"
    admitted_revision
    (source_snapshot_ref source)
;;

let schedule_cancel_operation_id
      ~keeper_name
      ~admitted_revision
      source
  =
  Printf.sprintf
    "schedule-cancel:%s:%s:%Ld"
    keeper_name
    (source_snapshot_ref source)
    admitted_revision
;;

let is_schedule_cancel_cancellation
      ~keeper_name
      (cancellation : accepted_cancellation)
  =
  String.equal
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
    let* () = validate_accepted_source_terminal source_terminal in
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
     | [ source ] when source <> source_terminal.source ->
       Error "source-terminal ACK source snapshot changed"
     | [ source ] ->
       let pending =
         List.fold_left
           Keeper_event_queue.enqueue
           Keeper_event_queue.empty
           retained
       in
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
  let completed_receipt = function
    | Turn_completed -> true
    | Fusion_terminal _ | Hitl_terminal _ -> false
  in
  let completed_witness = function
    | Projected_turn_completed -> true
    | Projected_cancel _
    | Projected_transfer _
    | Projected_fusion_terminal
    | Projected_hitl_terminal -> false
  in
  match prior_disposition_by_operation_id operator_operation_id state with
  | Some
      (Current_receipt
        ({ transition =
             Ack_source_terminal
               { source = prior_source
               ; source_receipt = prior_receipt
               ; _
               }
         ; _
         } as receipt))
    when prior_source = source && completed_receipt prior_receipt ->
    Ok (state, Transition_already_applied receipt)
  | Some (Projected_witness witness)
    when completed_witness witness.kind
         && String.equal witness.source_ref (source_snapshot_ref source)
         && Int64.equal witness.source_incarnation admitted_revision ->
    let receipt =
      { transition_id = witness.transition_id
      ; event_id = witness.event_id
      ; applied_at = witness.applied_at
      ; transition = Ack_source_terminal source_terminal
      }
    in
    Ok (state, Transition_already_applied receipt)
  | Some
      (Current_receipt
         { transition =
             Cancel_accepted _ | Transfer_accepted _ | Ack_source_terminal _
         ; _
         }
      | Projected_witness _) ->
    Error
      (Printf.sprintf
         "turn terminal operation conflict: %s"
         operator_operation_id)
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
          (fun entry -> Keeper_event_queue.stimulus_identity_equal source entry.source)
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
         && actual.stimuli = entry.stimuli ->
    Ok replayed
  | Some _ | None ->
    Error
      (Printf.sprintf
         "pending transition WAL replay conflict: %s"
         entry.receipt.transition_id)
;;

let replay_transition_outbox_entry entry state =
  match
    List.find_opt
      (fun (current : outbox_entry) ->
         String.equal current.receipt.transition_id entry.receipt.transition_id)
      state.transition_outbox
  with
  | Some current when current = entry -> Ok state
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
       (match entry.receipt.transition, entry.stimuli with
     | Cancel_accepted cancellation, [ source ] when source = cancellation.source ->
       restore_pending_transition entry state (fun state ->
         cancel_pending_accepted
           ~applied_at:entry.receipt.applied_at
           ~cancellation
           state)
     | Cancel_accepted _, [ _ ] ->
       Error "pending cancellation WAL source conflicts with its receipt"
     | Cancel_accepted _, ([] | _ :: _ :: _) ->
       Error "pending cancellation WAL must carry exactly one source"
     | Transfer_accepted transfer, [ source ] when source = transfer.source ->
       restore_pending_transition entry state (fun state ->
         transfer_pending_accepted
           ~applied_at:entry.receipt.applied_at
           ~transfer
           state)
     | Transfer_accepted _, [ _ ] ->
       Error "pending transfer WAL source conflicts with its receipt"
     | Transfer_accepted _, ([] | _ :: _ :: _) ->
       Error "pending transfer WAL must carry exactly one source"
     | Ack_source_terminal source_terminal, [ source ]
       when source = source_terminal.source ->
       restore_pending_transition entry state (fun state ->
         ack_pending_source_terminal
           ~applied_at:entry.receipt.applied_at
           ~source_terminal
           state)
     | Ack_source_terminal _, [ _ ] ->
       Error "pending source-terminal ACK WAL source conflicts with its receipt"
     | Ack_source_terminal _, ([] | _ :: _ :: _) ->
       Error "pending source-terminal ACK WAL must carry exactly one source"
    ))
;;
