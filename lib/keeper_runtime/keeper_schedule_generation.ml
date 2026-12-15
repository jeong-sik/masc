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
  match List.sort compare rows with
  | [] -> Ok None
  | row :: rest ->
    (match Law.walk (select state ~identical:(fun () -> false)) row rest with
     | Law.Selected current -> Ok (Some current)
     | Law.Disputed (prior, next) ->
       Error (Printf.sprintf
         "conflicting durable queue dispositions for occurrence %s incarnations %Ld and %Ld"
         prior.occurrence_id prior.occurrence_incarnation next.occurrence_incarnation))
;;

module Posts = Map.Make (String)

type standing = Deliverable | Retired_duplicate | Uncertain of string

(* Only a single pending copy of an earlier, positively recorded
   terminal is irrelevant to the next firing. Unreadable receipts and
   ambiguous observations must still block supersession. *)
let retired_duplicate ~state ~source ~incarnation rows archived =
  let pending, prior = List.partition (fun (row : State.schedule_occurrence) ->
    row.occurrence_state = State.Occurrence_pending) rows in
  match pending with
  | [row] when Int64.equal row.occurrence_incarnation incarnation ->
    (match resolve ~state prior archived with
     | Ok (Some past) ->
       let recorded = match past.occurrence_state with
         | Occurrence_cancelled (_, Terminal_evidence_recorded)
         | Occurrence_completed Terminal_evidence_recorded -> true
         | Occurrence_cancelled (_, Terminal_evidence_pending _)
         | Occurrence_completed (Terminal_evidence_pending _)
         | Occurrence_pending | Occurrence_transferred_to _
         | Occurrence_transfer_projecting_to _ -> false in
       recorded && Int64.compare past.occurrence_incarnation incarnation < 0
       && matches source past.occurrence_source
     | Error _ | Ok None -> false)
  | [] | [_] | _ :: _ :: _ -> false
;;

(* Index this immutable queue once. Only an actual schedule needs a
   point read, and only its own history can prevent its selection. *)
let pending_checker ~state ~receipt =
  let index = lazy (
    List.fold_left (fun posts (row : State.schedule_occurrence) ->
      Posts.update row.occurrence_id (function
        | None -> Some [row]
        | Some rows -> Some (row :: rows)) posts)
      Posts.empty (State.schedule_occurrences state))
  in
  fun (source : Queue.stimulus) incarnation ->
    if Option.is_none (Queue.scheduled_wake source) then Deliverable
    else
      let occurrence_id = source.post_id in
      match receipt ~occurrence_id with
      | Error detail -> Uncertain detail
      | Ok archived ->
        let rows = Option.value ~default:[] (Posts.find_opt occurrence_id (Lazy.force index)) in
        match resolve ~state rows archived with
        | Error detail ->
          if retired_duplicate ~state ~source ~incarnation rows archived
          then Retired_duplicate else Uncertain detail
        | Ok resolved ->
          let module Laws = Keeper_event_queue_transition_laws in
          let current = match resolved with
            | Some { occurrence_state = State.Occurrence_pending
                   ; occurrence_source = State.Full_source held; occurrence_incarnation; _ } ->
              Laws.Occurrence.select Laws.CC_One
                (Keeper_event_queue_time.exact held source)
                (Int64.equal occurrence_incarnation incarnation)
            | None
            | Some { occurrence_source = State.Compact_source _; _ }
            | Some { occurrence_state = State.Occurrence_transfer_projecting_to _
                                      | State.Occurrence_transferred_to _
                                      | State.Occurrence_completed _
                                      | State.Occurrence_cancelled _; _ } ->
              Laws.SEL_Not_pending
          in
          match current with
          | Laws.SEL_Exact -> Deliverable
          | Laws.SEL_Not_pending | Laws.SEL_Ambiguous | Laws.SEL_Incarnation_changed ->
            Uncertain ("scheduled occurrence has no matching current admission: " ^ occurrence_id)
;;
