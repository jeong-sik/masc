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

module Row = Librarian_formation_row
module Inventory = Librarian_history_inventory

type t = { consistent : bool; edit : Inventory.edit }

let inspect (c : Librarian_log.commit) =
  let valid_loss ((f : Types.fact), (removal : Librarian_effects.removal)) =
    match removal, f.basis with
    | Support_lost _, Observed _ -> false
    | Support_lost _, Derived _
    | (Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _), _ ->
      true
  in
  { consistent = command_matches c && List.for_all valid_loss c.effects.removed
  ; edit = Inventory.edit ~at:c.at ~revision:c.revision c.effects }
;;

let movement e = Inventory.movement e.edit
let advance stock e = if e.consistent then Inventory.advance stock e.edit else None
let undo ?observed_at stock e =
  if e.consistent then Inventory.undo ?observed_at stock e.edit else None
;;

type entry = Start of Row.t * bool | Commit of Row.t * t * bool

let entry line =
  let row = Row.of_log line in
  match line with
  | Librarian_log.Started s ->
    let empty = Librarian_envelope.empty ~at:s.at ~turn_log:s.turn_log in
    Start (row, s.revision = empty.revision && Librarian_envelope.digest empty = s.snapshot)
  | Committed c ->
    let replaces = match c.cause with
      | Adopt _ -> c.basis <> c.after
      | Direct _ | Read _ | Make_room _ | Molt_and_synthesize _ | Skip _ | Checkpoint _ -> false
    in
    Commit (row, inspect c, replaces)
;;

let ordinary_row = function Start (row, _) | Commit (row, _, _) -> row

(* Adoption cuts the link to the current image. Check the earlier
   segments independently, even when every fact was observed. *)
let older_segment entries =
  let rec collect rows = function
    | [] -> Inventory.possible ~starts_empty:false rows
    | Start (_, starts_empty) :: more ->
      Inventory.possible ~starts_empty rows && collect [] more
    | Commit (_, e, replaces) :: more ->
      e.consistent &&
      if replaces then Inventory.possible ~starts_empty:false rows && collect [] more
      else collect (e.edit :: rows) more
  in
  collect [] entries
;;

let project ~current entries =
  let rec verify stock = function
    | [] -> true
    | Start (_, starts_empty) :: more ->
      (not starts_empty || Inventory.count stock = 0) && older_segment more
    | Commit (_, e, true) :: more -> e.consistent && older_segment more
    | Commit (_, e, false) :: more ->
      match undo stock e with
      | Some prior -> verify prior more
      | None -> false
  in
  if verify (Inventory.snapshot current) entries
  then Some (List.rev_map ordinary_row entries) else None
;;
