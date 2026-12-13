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

module Current = Keeper_memory_os_current_types
module Detail = Memory_balance_laws.Detail

(* Only retain the comparison digest in the trend. As for the snapshot
   digest, source trace bytes matter, including surrounding whitespace. *)
type source = { family : Current.source_kind; trace_hash : string }

let hash text = Agent_core_sha256.(digest_string text |> to_raw_string)
let source (s : Current.source) =
  { family = s.kind; trace_hash = hash s.trace_id }
;;

let agrees (image : Current.t) = function
  | None -> false
  | Some s ->
    s.family = image.source.kind && String.equal (hash image.source.trace_id) s.trace_hash
;;

type t =
  { consistent : bool
  ; edit : Inventory.edit
  ; expected : source option
  }

let valid_loss ((f : Types.fact), (removal : Librarian_effects.removal)) =
  match removal, f.basis with
  | Support_lost _, Observed _ -> false
  | Support_lost _, Derived _
  | (Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _), _ ->
    true
;;

let matches_origin expected (fact : Types.fact) =
  (* A legacy empty origin defers attribution to the journal. *)
  not (Types.is_ordinary fact) || String.equal fact.origin.trace_id "" ||
  Option.exists (fun (s : Current.source) -> String.equal fact.origin.trace_id s.trace_id) expected
;;

let inspect (c : Librarian_log.commit) =
  let expected = Librarian_rewrite.source c.cause c.effects in
  { consistent = command_matches c && List.for_all valid_loss c.effects.removed
                 && List.for_all (matches_origin expected) c.effects.added
  ; edit = Inventory.edit ~at:c.at ~revision:c.revision c.effects
  ; expected = Option.map source expected }
;;

let movement e = Inventory.movement e.edit
let advance stock e = if e.consistent then Inventory.advance stock e.edit else None
let undo ?image stock e =
  if e.consistent && Option.fold ~none:true ~some:(fun snap -> agrees snap e.expected) image
  then Inventory.undo ?image stock e.edit else None
;;

type change = Stable | Rewrite | Adoption
type entry = Start of Row.t * bool | Commit of Row.t * t * change

let entry line =
  let row = Row.of_log line in
  match line with
  | Librarian_log.Started s ->
    let empty = Librarian_envelope.empty ~at:s.at ~turn_log:s.turn_log in
    Start (row, s.revision = empty.revision && Librarian_envelope.digest empty = s.snapshot)
  | Committed c ->
    let change =
      if c.basis = c.after then Stable
      else match c.cause with
        | Adopt _ -> Adoption
        | Direct _ | Read _ | Make_room _ | Molt_and_synthesize _ | Skip _ | Checkpoint _ -> Rewrite
    in
    Commit (row, inspect c, change)
;;

let ordinary_row = function Start (row, _) | Commit (row, _, _) -> row

(* Compact evidence collected from the complete cold row before the
   requested range discards unrelated bodies. No private IDs or text
   from a fact, actor, trace or reason are retained here. *)
type detail =
  { edit : Inventory.edit
  ; source : source
  ; replacements : Row.removal list
  ; reasons : (string * string Direct.reason) list
  ; valid : bool
  }

let detail (c : Librarian_memory_change.t) =
  let effects = {Librarian_effects.empty with added = c.added; removed = c.removed} in
  let ordinary = Librarian_effects.ordinary_projection effects in
  let reason (fact, (r : Librarian_effects.removal)) =
    let why = match r with
      | Superseded_by target -> Direct.Replacement target
      | Retracted _ -> Direct.Retraction true
      | Support_lost _ -> Direct.Support_lost
      | Dropped _ | Molted _ | Revised_into _ | Merged_into _ -> Direct.Other
    in
    Types.memory_id fact, why
  in
  { edit = Inventory.edit ~at:c.at ~revision:c.revision ordinary
  ; source = source c.source
  ; replacements = List.map (fun (_, r) -> Row.removal_of_effect r) ordinary.removed
  ; reasons = List.map reason ordinary.removed
  ; valid = List.for_all valid_loss c.removed
            && List.for_all (matches_origin (Some c.source)) ordinary.added }
;;

let plausible action family (move : string Memory_balance_laws.Stock.movement) reasons =
  let direct kind = Detail.possible String.equal kind move.gains move.touches reasons in
  match (action : Row.action), (family : Current.source_kind) with
  | Direct, Explicit_write -> direct Detail.Write
  | Direct, Explicit_retract -> direct Detail.Withdrawal
  | (Adopt | Skip | Checkpoint), Librarian ->
    List.is_empty move.gains && List.is_empty move.touches && List.is_empty reasons
  | (Read _ | Make_room _ | Synthesize _), Librarian ->
    List.for_all (function
      | _, (Direct.Other | Support_lost) -> true
      | _, (Replacement _ | Retraction _) -> false) reasons
  | Direct, Librarian
  | (Adopt | Skip | Checkpoint | Read _ | Make_room _ | Synthesize _),
    (Explicit_write | Explicit_retract) -> false
;;

let restore (c : Row.commit) (d : detail) =
  let ( let* ) = Option.bind in
  let* edit = Inventory.attach c d.edit in
  let family = d.source.family in
  let consistent = d.valid && List.equal ( = ) (List.map snd c.removed) d.replacements
                   && plausible c.action family (Inventory.movement edit) d.reasons in
  let change = if c.basis = c.after then Stable
    else match c.action with
      | Adopt -> Adoption
      | Direct | Read _ | Make_room _ | Synthesize _ | Skip | Checkpoint -> Rewrite in
  Some (Commit (Row.Committed c, {edit; consistent; expected = Some d.source}, change))
;;

(* The boundary is a coordinate. Its complete detail may already have
   been folded, so only later rows participate in the inventory check. *)
let restore_segment ~find = function
  | [] -> None
  | boundary :: rows ->
    let rec loop newest = function
      | [] -> Some newest
      | Row.Started _ :: _ -> None
      | Row.Committed c :: rest ->
        match Option.bind (find c.seq) (restore c) with
        | Some entry -> loop (entry :: newest) rest
        | None -> None
    in
    loop [Start (boundary, false)] rows
;;

(* Adoption cuts the link to the current image. Check the earlier
   segments independently, even when every fact was observed. *)
let older_segment entries =
  let rec collect rows = function
    | [] -> Inventory.possible ~starts_empty:false rows
    | Start (_, starts_empty) :: more ->
      Inventory.possible ~starts_empty rows && collect [] more
    | Commit (_, e, Adoption) :: more ->
      e.consistent && Inventory.possible ~starts_empty:false rows && collect [] more
    | Commit (_, e, (Stable | Rewrite)) :: more ->
      e.consistent && collect (e.edit :: rows) more
  in
  collect [] entries
;;

let project ~(current : Keeper_memory_os_current_types.t) entries =
  let rec verify image stock = function
    | [] -> true
    | Start (_, starts_empty) :: more ->
      (not starts_empty || Inventory.count stock = 0) && older_segment more
    | Commit (_, e, Adoption) :: more -> e.consistent && older_segment more
    | Commit (row, e, (Stable | Rewrite as change)) :: more ->
      let witness = if change = Rewrite then image else None in
      let agrees = match witness, row with
        | Some (snap : Keeper_memory_os_current_types.t), Row.Committed c ->
          Float.equal snap.updated_at c.at
        | Some _, Row.Started _ -> false
        | None, (Row.Committed _ | Row.Started _) -> true
      in
      agrees &&
      match undo ?image:witness stock e with
      | Some prior -> verify (if change = Rewrite then None else image) prior more
      | None -> false
  in
  if verify (Some current) (Inventory.snapshot current.facts) entries
  then Some (List.rev_map ordinary_row entries) else None
;;
