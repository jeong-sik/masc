module Types = Keeper_memory_os_types
module Direct = Memory_balance_laws.Direct

let command_matches (c : Librarian_log.commit) =
  match c.cause with
  | Adopt _ | Skip _ | Read _ | Make_room _ | Molt_and_synthesize _ | Checkpoint _ -> true
  | Direct { by; write; trace } ->
    let identity claim category basis =
      let origin : Types.origin = { kind = Authored; trace_id = trace } in
      let fact = Types.observed ~claim ~category ~origin ~now:c.at in
      Types.memory_id { fact with basis }
    in
    let request =
      match write with
      | Remember { claim; category; basis } -> Direct.Remember (identity claim category basis)
      | Supersede { old; claim; category; basis } ->
        Direct.Supersede (old, identity claim category basis)
      | Retract { id; reason = _ } -> Direct.Retract id
    in
    let loss (fact, (removal : Librarian_effects.removal)) =
      let reason = match removal with
        | Superseded_by id -> Direct.Replacement id
        | Retracted r ->
          let agrees = match write with
            | Retract { reason; _ } -> r.by = by && String.equal r.reason reason
            | Remember _ | Supersede _ -> false
          in
          Direct.Retraction agrees
        | Support_lost _ -> Direct.Support_lost
        | Dropped _ | Merged_into _ | Revised_into _ | Molted _ -> Direct.Other
      in
      Types.memory_id fact, reason
    in
    Direct.consistent String.equal request
      (List.map Types.memory_id c.effects.added) c.effects.touched
      (List.map loss c.effects.removed)
;;

module Ids = Set_util.StringSet
module Row = Librarian_formation_row
module Stock = Memory_balance_laws.Stock
module Support = Keeper_memory_os_support_core

type loss = { id : string; rules : Types.derivation list; missing : string list }
type t = Invalid | Checked of loss list

let inspect (c : Librarian_log.commit) =
  let rec collect losses = function
    | [] -> Checked losses
    | ((fact : Types.fact), (reason : Librarian_effects.removal)) :: rest ->
      match reason with
      | Support_lost { missing } ->
        (match fact.basis with
         | Observed _ -> Invalid
         | Derived rules ->
           let id = Types.memory_id fact in
           collect ({ id; rules; missing } :: losses) rest)
      | Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _ ->
        collect losses rest
  in
  if command_matches c then collect [] c.effects.removed else Invalid
;;

let valid evidence ~before ~after =
  match evidence with
  | Invalid -> false
  | Checked losses ->
    List.for_all (fun { id; rules; missing } ->
      let alternatives = List.map (fun (r : Types.derivation) -> r.premise_ids) rules in
      let expected = Support.missing_premises_for after rules in
      Memory_balance_laws.Support.justified (List.equal String.equal)
        (fun key -> Ids.mem key before) (fun key -> Ids.mem key after)
        id alternatives expected missing)
      losses
;;

type entry = { row : Row.t; evidence : t }

let entry line =
  let evidence = match line with
    | Librarian_log.Started _ -> Checked []
    | Committed c -> inspect c
  in
  { row = Row.of_log line; evidence }
;;

(* Without a loss of support there is no need to reconstruct an inventory
   here. The window reader independently checks the requested chain. *)
let project ~current entries =
  let requires_stock item =
    match item.evidence with Checked [] -> false | Invalid | Checked (_ :: _) -> true
  in
  let adopted : Row.action -> bool = function
    | Adopt -> true
    | Direct | Read _ | Make_room _ | Synthesize _ | Skip | Checkpoint -> false
  in
  let rec verify stock rows = function
    | [] -> Some rows
    | { evidence = Invalid; _ } :: _ -> None
    | { row; evidence = Checked losses as evidence } :: more ->
      let rows = row :: rows in
      match row, stock with
      | Row.Started _, _ | Row.Committed _, None ->
        if List.is_empty losses then verify None rows more else None
      | Row.Committed c, Some _ when adopted c.action ->
        (* No proof may cross an adoption into a different inventory. *)
        if List.is_empty losses then verify None rows more else None
      | Row.Committed c, Some ((after, _) as held) ->
        let movement : string Stock.movement =
          { at_revision = c.revision; dated = Keeper_memory_time.displayable c.at
          ; gains = List.map Types.memory_id c.added; losses = List.map fst c.removed
          ; touches = c.touched }
        in
        match Stock.update Ids.mem Ids.remove Ids.add Int.max_int held (Stock.reverse movement) with
        | Some ((before, _) as prior) when valid evidence ~before ~after ->
          verify (Some prior) rows more
        | Some _ | None -> None
  in
  if not (List.exists requires_stock entries) then Some (List.rev_map (fun e -> e.row) entries)
  else
    let after = List.fold_left (fun ids fact ->
      if Types.is_ordinary fact then Ids.add (Types.memory_id fact) ids else ids)
      Ids.empty current in
    verify (Some (after, Ids.cardinal after)) [] entries
;;
