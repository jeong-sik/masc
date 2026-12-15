module State = Keeper_event_queue_state
module Queue = Keeper_event_queue
module Law = Keeper_event_queue_transition_laws.Generation
module Owner = Keeper_event_queue_operation_owner

type choice = Law.choice = Keep | Replace | Conflict

let forwarded (row : State.schedule_occurrence) =
  match row.occurrence_state with
  | Occurrence_transfer_projecting_to _ | Occurrence_transferred_to _ -> true
  | Occurrence_pending | Occurrence_completed _ | Occurrence_cancelled _ -> false

let matches (source : Queue.stimulus) = function
  | State.Full_source other -> Keeper_event_queue_time.exact {source with urgency = other.urgency} other
  | State.Compact_source ref_ ->
    Keeper_event_queue_time.finite source
    && String.equal source.post_id ref_.post_id
    && Keeper_event_queue_time.same_clock source.arrived_at ref_.arrived_at
    && String.equal ref_.source_ref (State.source_snapshot_ref {source with urgency = ref_.urgency})

let select state ~identical (left : State.schedule_occurrence) (right : State.schedule_occurrence) =
  (* A genuine return leaves a full receiving binding even once both
     dispositions have become compact. Priority can change between hops.
     The sender's revision and the time of projection have no local rank. *)
  let compatible () =
    String.equal left.occurrence_id right.occurrence_id
    && List.exists (fun (t : State.accepted_transfer) ->
        String.equal t.source.post_id left.occurrence_id
        && matches t.source left.occurrence_source
        && matches t.source right.occurrence_source)
      (State.accepted_transfer_projections state)
  in
  Law.select (fun a b -> Int64.compare a b < 0)
    left.occurrence_incarnation right.occurrence_incarnation
    (forwarded left) (forwarded right) identical compatible

let retain ~state ~previous ~incoming =
  match State.schedule_occurrence_of_witness previous, State.schedule_occurrence_of_witness incoming with
  | Some left, Some right -> select state ~identical:(fun () -> Owner.same_witness previous incoming) left right
  | None, _ | Some _, None -> Conflict

let in_queue state receipt =
  List.exists (function
    | State.Current_receipt current -> Owner.matches_witness receipt current
    | State.Projected_witness witness -> Owner.same_witness witness receipt)
    (State.projected_dispositions state)

let resolve ~state rows receipt =
  let open Result.Syntax in
  let* rows = match receipt with
    | None -> Ok rows
    | Some witness ->
      (match State.schedule_occurrence_of_witness witness with
       | None -> Error "schedule occurrence receipt is not a scheduled source"
       | Some archived ->
         (* A failed append can leave the previous receipt in both stores.
            Compare the complete disposition, then prefer its full queue
            representation (which still includes the cancellation reason). *)
         if List.exists (fun (row : State.schedule_occurrence) ->
              Int64.equal row.occurrence_incarnation archived.occurrence_incarnation) rows
            && in_queue state witness
         then Ok rows
         else Ok (archived :: rows))
  in
  (* Check every adjacent generation so a newer transfer cannot hide
     contradictory older rows. Each queue observation occurs exactly once. *)
  let compare (a : State.schedule_occurrence) (b : State.schedule_occurrence) =
    Int64.compare a.occurrence_incarnation b.occurrence_incarnation
  in
  let rec walk current = function
    | [] -> Ok (Some current)
    | next :: rest ->
      match select state ~identical:(fun () -> false) current next with
      | Replace -> walk next rest
      | Keep -> walk current rest
      | Conflict -> Error (Printf.sprintf
          "conflicting durable queue dispositions for occurrence %s incarnations %Ld and %Ld"
          current.occurrence_id current.occurrence_incarnation next.occurrence_incarnation)
  in
  match List.sort compare rows with
  | [] -> Ok None
  | row :: rest -> walk row rest
