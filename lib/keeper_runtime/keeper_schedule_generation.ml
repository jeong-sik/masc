module State = Keeper_event_queue_state
module Queue = Keeper_event_queue
module Law = Keeper_event_queue_transition_laws.Generation
module Observation = Keeper_event_queue_transition_laws.Observation
module Owner = Keeper_event_queue_operation_owner

type choice = Law.choice = Keep | Replace | Conflict

let valid_address (source : Queue.stimulus) =
  match Queue.scheduled_wake source with
  | None -> true
  | Some wake ->
    Law.address (String.trim source.post_id <> "")
      (String.equal source.post_id wake.occurrence_id)
      (String.equal wake.occurrence_id "") (Option.is_some wake.result_delivery)
;;

let validate_address source =
  if valid_address source then Ok ()
  else Error ("scheduled occurrence and queue post differ: " ^ source.post_id)
;;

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

module Binding = Keeper_schedule_binding

let earlier a b = Int64.compare a b < 0

let linked ~base_path ~keeper_name ~state ~bindings
      (left : State.schedule_occurrence) (right : State.schedule_occurrence) () =
  let old, recent =
    if earlier left.occurrence_incarnation right.occurrence_incarnation
    then left, right else right, left in
  let live arrival =
    match recent.occurrence_state with
    | Occurrence_pending ->
      List.exists (fun (entry : State.pending_selection) ->
        Int64.equal entry.arrival arrival
        && Int64.equal recent.occurrence_incarnation entry.admitted_revision
        && matches entry.source recent.occurrence_source)
        (State.pending_selections state)
    | Occurrence_transfer_projecting_to _ | Occurrence_transferred_to _
    | Occurrence_completed _ | Occurrence_cancelled _ -> true
  in
  let stamp ((t : State.accepted_transfer), proposed) =
    if not (String.equal t.to_keeper keeper_name
            && String.equal t.source.post_id old.occurrence_id
            && matches t.source old.occurrence_source
            && matches t.source recent.occurrence_source)
    then Ok None
    else match proposed with
      | Some _ -> Ok proposed
      | None -> Binding.lookup ~base_path ~keeper_name t
  in
  if not (String.equal old.occurrence_id recent.occurrence_id) then Ok false
  else
    let stamps = List.map stamp (Lazy.force bindings) in
    if Law.linked earlier old.occurrence_incarnation recent.occurrence_incarnation
         live (function Ok stamp -> stamp | Error (_ : string) -> None) stamps
    then Ok true
    else
      (* A receipt that could not be read may be the missing link. *)
      match List.find_map (function Error detail -> Some detail | Ok _ -> None) stamps with
      | Some detail -> Error detail
      | None -> Ok false
;;

let committed state =
  lazy (List.rev_map (fun t -> t, None) (State.accepted_transfer_projections state))
;;

let select compatible ~identical (left : State.schedule_occurrence) (right : State.schedule_occurrence) =
  let link = lazy (compatible left right ()) in
  match
    Law.select earlier left.occurrence_incarnation right.occurrence_incarnation
      (forwarded left) (forwarded right) identical (fun () -> Lazy.force link = Ok true)
  with
  | Conflict when Lazy.is_val link -> Result.map (fun (_ : bool) -> Conflict) (Lazy.force link)
  | (Keep | Replace | Conflict) as choice -> Ok choice

let retain ~base_path ~keeper_name ~state ~previous ~incoming =
  match State.schedule_occurrence_of_witness previous, State.schedule_occurrence_of_witness incoming with
  | Some left, Some right ->
    select (linked ~base_path ~keeper_name ~state ~bindings:(committed state))
      ~identical:(fun () -> Owner.same_witness previous incoming) left right
  | None, _ | Some _, None -> Ok Conflict

let in_queue state receipt =
  List.exists (function
    | State.Current_receipt current -> Owner.matches_witness receipt current
    | State.Projected_witness witness -> Owner.same_witness witness receipt)
    (State.projected_dispositions state)

let walk ~state compatible rows receipt =
  let open Result.Syntax in
  let* () =
    if List.for_all (fun (row : State.schedule_occurrence) ->
      match row.occurrence_source with
      | Full_source source ->
        String.equal row.occurrence_id source.post_id && valid_address source
      | Compact_source ref_ -> String.equal row.occurrence_id ref_.post_id) rows
    then Ok () else Error (Observation.Inconsistent "scheduled occurrence does not match its queue identity")
  in
  let* rows = match receipt with
    | None -> Ok rows
    | Some witness ->
      (match State.schedule_occurrence_of_witness witness with
       | None -> Error (Observation.Inconsistent "schedule occurrence receipt is not a scheduled source")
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
    (* The walk stops at the first pair that is not linked, so [unread] is
       about that pair. *)
    let unread = ref None in
    let step prior next =
      match select compatible ~identical:(fun () -> false) prior next with
      | Ok choice -> choice
      | Error detail -> unread := Some detail; Conflict in
    (match Law.walk step row rest with
     | Law.Selected current -> Ok (Some current)
     | Law.Disputed (prior, next) ->
       Error (match !unread with
         | Some detail -> Observation.Unavailable detail
         | None -> Observation.Inconsistent (Printf.sprintf
             "conflicting durable queue dispositions for occurrence %s incarnations %Ld and %Ld"
             prior.occurrence_id prior.occurrence_incarnation next.occurrence_incarnation)))
;;

let resolve ~base_path ~keeper_name ~state =
  walk ~state (linked ~base_path ~keeper_name ~state ~bindings:(committed state))
;;

let plan_incoming ~base_path ~keeper_name ~current ~next ~inserted ~receipt
      (transfer : State.accepted_transfer) =
  let open Result.Syntax in
  let* () = validate_address transfer.source in
  let occurrence_id = transfer.source.post_id in
  let* stamp =
    match List.filter (fun (entry : State.pending_selection) ->
      Keeper_event_queue_time.exact entry.source transfer.source) (State.pending_selections next) with
    | [entry] -> Ok (entry.admitted_revision, entry.arrival)
    | [] | _ :: _ :: _ -> Error "schedule transfer has no unique receiving entry"
  in
  let previous = lazy (
    let prior = State.schedule_occurrences current
      |> List.filter_map (fun (r : State.schedule_occurrence) ->
        if String.equal r.occurrence_id occurrence_id then Some r.occurrence_incarnation else None) in
    match receipt with
    | None -> prior
    | Some (w : State.projected_disposition_witness) -> w.source_incarnation :: prior) in
  let* install = Binding.prepare ~base_path ~keeper_name ~previous transfer ~inserted stamp in
  (* The proposed stamp is available only for a new insertion. An
     attachment must stand on previously committed bindings. *)
  let bindings =
    if inserted then lazy ((transfer, Some stamp) :: Lazy.force (committed current))
    else committed current in
  let rows = State.schedule_occurrences next
    |> List.filter (fun (r : State.schedule_occurrence) -> String.equal r.occurrence_id occurrence_id) in
  let* selected = walk ~state:next (linked ~base_path ~keeper_name ~state:next ~bindings) rows receipt
    |> Result.map_error (function Observation.Unavailable detail | Inconsistent detail -> detail) in
  match selected with
  | Some {occurrence_state = Occurrence_pending; _} -> Ok install
  | None
  | Some {occurrence_state = Occurrence_transfer_projecting_to _ | Occurrence_transferred_to _
                           | Occurrence_completed _ | Occurrence_cancelled _; _} ->
    Error "target already disposed of this scheduled occurrence"
;;

module Posts = Map.Make (String)

type standing = Deliverable | Retired_duplicate | Uncertain of string

(* Only a single pending copy of an earlier, positively recorded
   terminal is irrelevant to the next firing. Unreadable receipts and
   ambiguous observations must still block supersession. *)
let retired_duplicate ~resolve ~source ~incarnation rows archived =
  let pending, prior = List.partition (fun (row : State.schedule_occurrence) ->
    row.occurrence_state = State.Occurrence_pending) rows in
  match pending with
  | [row] when Int64.equal row.occurrence_incarnation incarnation ->
    (match resolve prior archived with
     | Ok (Some (past : State.schedule_occurrence)) ->
       let recorded = match past.occurrence_state with
         | Occurrence_cancelled (_, Terminal_evidence_recorded)
         | Occurrence_completed Terminal_evidence_recorded -> true
         | Occurrence_cancelled (_, Terminal_evidence_pending _)
         | Occurrence_completed (Terminal_evidence_pending _)
         | Occurrence_pending | Occurrence_transferred_to _
         | Occurrence_transfer_projecting_to _ -> false in
       Law.retired earlier past.occurrence_incarnation incarnation recorded
         (matches source past.occurrence_source)
     | Error _ | Ok None -> false)
  | [] | [_] | _ :: _ :: _ -> false
;;

(* Index this immutable queue once. Only an actual schedule needs a
   point read, and only its own history can prevent its selection. *)
let pending_checker ~base_path ~keeper_name ~state ~receipt =
  let resolve = resolve ~base_path ~keeper_name ~state in
  let index = lazy (
    List.fold_left (fun posts (row : State.schedule_occurrence) ->
      Posts.update row.occurrence_id (function
        | None -> Some [row]
        | Some rows -> Some (row :: rows)) posts)
      Posts.empty (State.schedule_occurrences state))
  in
  fun (source : Queue.stimulus) incarnation ->
    if Option.is_none (Queue.scheduled_wake source) then Deliverable
    else if not (valid_address source) then Uncertain "invalid scheduled occurrence identity"
    else
      let occurrence_id = source.post_id in
      match receipt ~occurrence_id with
      | Error detail -> Uncertain detail
      | Ok archived ->
        let rows = Option.value ~default:[] (Posts.find_opt occurrence_id (Lazy.force index)) in
        match resolve rows archived with
        | Error (Observation.Unavailable detail | Inconsistent detail) ->
          if retired_duplicate ~resolve ~source ~incarnation rows archived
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
