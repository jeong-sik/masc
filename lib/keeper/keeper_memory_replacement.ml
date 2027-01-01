module Laws = Keeper_memory_replacement_laws
module Row = Librarian_formation_row
module Memory = Keeper_memory_os_types
module Receipt = Keeper_memory_write_receipt

type evidence = Direct | Compacted
type relation = Revision | Merge
type move =
  { seq : int
  ; target : string
  ; relation : relation
  }

type history =
  | Unavailable
  | Conflict
  | Linked of
      { evidence : evidence
      ; beginning : Keeper_memory_formation.beginning
      ; matched_seq : int
      ; through_seq : int
      ; through_revision : int
      ; moves : move list
      ; removed_at : int option
      }

let by_id pairs = List.sort (fun (a, _) (b, _) -> String.compare a b) pairs

let direct_matches ~turn_ref ~turn_log (r : Receipt.replacement) (c : Librarian_log.commit) =
  let lost (fact, (reason : Librarian_effects.removal)) =
    match reason with
    | Support_lost { missing } -> Some (Memory.memory_id fact, missing)
    | Dropped _ | Superseded_by _ | Retracted _ | Revised_into _ | Merged_into _ | Molted _ -> None
  in
  let summary = Option.is_some (Librarian_log.stated_working_state c.working_state) in
  match c.cause with
  | Direct { by = Keeper; trace; write = Supersede { old; claim; _ } } ->
    String.equal trace (Ids.Turn_ref.trace_id turn_ref)
    && Option.for_all (Keeper_turn_log.Log_id.equal c.turn_log) turn_log
    && String.equal old r.before && String.equal (Memory.memory_id_of_claim claim) r.after
    && Option.for_all (Bool.equal summary) r.summary_retained
    && by_id (List.filter_map lost c.effects.removed) = by_id r.invalidations
  | Direct { by = Operator _; _ } | Direct { by = Keeper; write = (Remember _ | Retract _); _ }
  | Read _ | Adopt _ | Make_room _ | Skip _ | Molt_and_synthesize _ | Checkpoint _ -> false
;;

let effects_match (r : Receipt.replacement) (c : Row.commit) =
  let expected = (r.before, Row.Revised_into r.after)
                 :: List.map (fun (id, _) -> id, Row.Removed) r.invalidations in
  by_id c.removed = by_id expected
  && Option.for_all (fun at -> Keeper_memory_time.utc c.at = Some at) r.recorded_at
  && match r.disposition, c.added, c.touched with
     | Inserted, [fact], [] -> String.equal (Memory.memory_id fact) r.after
     | Reobserved, [], [id] -> String.equal id r.after
     | (Inserted | Reobserved), _, _ -> false
;;

let written (c : Row.commit) id =
  List.filter (String.equal id) (List.map Memory.memory_id c.added @ c.touched)
;;

(* A room merge into an existing claim can credit no new observation.
   Such a target has neither an addition nor a touch. Its continued
   presence is witnessed by the final image or by a subsequent removal.
   A later addition cannot supply that witness. *)
let change (c : Row.commit) ~same_bytes current : string Laws.change =
  let removed = List.filter (fun (id, _) -> String.equal current id) c.removed in
  match removed with
  | [] ->
    if List.exists (fun fact -> String.equal (Memory.memory_id fact) current) c.added
    then Laws.Invalid
    else Keep
  | _ :: _ :: _ -> Invalid
  | [_] when same_bytes || not (List.is_empty (written c current)) -> Invalid
  | [_, Removed] -> Removed
  | [_, (Revised_into target | Merged_into target)] ->
    if not (Memory.is_ordinary_memory_id target) || List.mem_assoc target c.removed
    then Invalid
    else
      match written c target, c.action with
      | [_], (Direct | Read _ | Make_room _ | Synthesize _)
      | [], (Read _ | Make_room _ | Synthesize _) -> Move target
      | [], Direct | _ :: _ :: _, (Direct | Read _ | Make_room _ | Synthesize _)
      | _, (Adopt | Skip | Checkpoint) -> Invalid
;;

type scan =
  { path : string Laws.path
  ; matched : (int * evidence) option
  ; moves_rev : move list
  ; removed_at : int option
  ; tail : (int * int) option
  ; gap : bool
  ; inconsistent : bool
  }

let start =
  { path = Waiting; matched = None; moves_rev = []; removed_at = None
  ; tail = None; gap = false; inconsistent = false }
;;

let inspect ~turn_ref ~turn_log (r : Receipt.replacement) s (c : Row.commit) ~live ~same_bytes =
  let s = { s with tail = Some (c.seq, c.revision) } in
  match c.action with
  | Direct when Int.equal c.revision r.revision && List.mem_assoc r.before c.removed ->
    let evidence = if Option.is_some live then Direct else Compacted in
    let agrees = not same_bytes && effects_match r c
                 && Option.for_all (direct_matches ~turn_ref ~turn_log r) live in
    { s with path = Laws.advance String.equal s.path (Anchor (r.before, r.after))
           ; matched = Some (c.seq, evidence)
           ; inconsistent = s.inconsistent || not agrees }
  | (Adopt | Skip | Checkpoint) when not same_bytes ->
    { s with gap = s.gap || Option.is_some s.matched }
  | Direct | Read _ | Make_room _ | Synthesize _ | Adopt | Skip | Checkpoint ->
    let path = Laws.advance String.equal s.path (Inspect (change c ~same_bytes)) in
    let next = { s with path } in
    match s.path, path with
    | Following _, Ended _ -> { next with removed_at = Some c.seq }
    | Following (id, _), Following (target, _) when not (String.equal id target) ->
      (match List.assoc_opt id c.removed with
       | Some (Merged_into _) ->
         { next with moves_rev = {seq = c.seq; target; relation = Merge} :: s.moves_rev }
       | Some (Revised_into _) ->
         { next with moves_rev = {seq = c.seq; target; relation = Revision} :: s.moves_rev }
       | None | Some Removed -> { next with inconsistent = true })
    | (Waiting | Following _ | Ended _ | Conflict), (Waiting | Following _ | Ended _ | Conflict) ->
      next
;;

let conclude beginning ~held (s : scan) : history =
  if s.gap then Unavailable
  else if s.inconsistent then Conflict
  else
    match s.path, s.matched, s.tail with
    | Conflict, _, _ -> Conflict
    | Waiting, _, _ -> Unavailable
    | Following (current, _), _, _ when not (held current) -> Conflict
    | (Following _ | Ended _), Some (matched_seq, evidence), Some (through_seq, through_revision) ->
      Linked { beginning; evidence; matched_seq; through_seq; through_revision;
               moves = List.rev s.moves_rev; removed_at = s.removed_at }
    | (Following _ | Ended _), None, _ | (Following _ | Ended _), Some _, None -> Unavailable
;;

let read ~keepers_dir ~keeper_id ~turn_ref ~turn_log receipt =
  match Keeper_memory_formation.fold_commits ~keepers_dir ~keeper_id ~init:start
          ~f:(inspect ~turn_ref ~turn_log receipt) ~finish:conclude with
  | Error Fact_version_unproved -> Conflict
  | Error (Snapshot_ambiguous | Snapshot_not_retained | Journal_unreadable) -> Unavailable
  | Ok history -> history
;;
