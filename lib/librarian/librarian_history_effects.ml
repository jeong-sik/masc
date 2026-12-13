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

module Rules = Set_util.StringMap

type withdrawal =
  { id : string
  ; rules : Types.derivation list
  ; missing : string list option
  }

type t = Invalid | Checked of withdrawal list

let withdrawals removed =
  let rec collect acc = function
    | [] -> Checked acc
    | ((fact : Types.fact), (reason : Librarian_effects.removal)) :: rest ->
      let missing = match reason with
        | Support_lost { missing } -> Some missing
        | Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _ ->
          None
      in
      match fact.basis with
      | Observed _ -> if Option.is_some missing then Invalid else collect acc rest
      | Derived rules ->
        collect ({ id = Types.memory_id fact; rules; missing } :: acc) rest
  in
  collect [] removed
;;

let inspect (c : Librarian_log.commit) =
  if command_matches c then withdrawals c.effects.removed else Invalid
;;

let fold_premises f acc { rules; _ } =
  List.fold_left (fun acc (rule : Types.derivation) ->
    List.fold_left f acc rule.premise_ids) acc rules
;;

(* Do not seed the queue with a conclusion we are trying to justify.
   A direct retraction can itself be a derived fact in the same cycle.
   Only inspect the referenced IDs, without scanning the whole stock. *)
let grounded before removed =
  let index = List.fold_left (fun map {id; rules; _} ->
    Rules.add id (List.map (fun (r : Types.derivation) -> r.premise_ids) rules) map)
      Rules.empty removed in
  let seed acc key =
    if Ids.mem key before && not (Rules.mem key index) then Ids.add key acc else acc
  in
  let seeds = List.fold_left (fold_premises seed) Ids.empty removed in
  let rules = Rules.fold (fun id options acc ->
    List.fold_left (fun acc ps -> (id, ps) :: acc) acc options) index [] in
  let order = ref [] in
  let on_derived id = order := id :: !order in
  let (_ : Ids.t) = Keeper_memory_support_queue.close ~seeds ~rules ~on_derived in
  let alternatives key = Option.value ~default:[] (Rules.find_opt key index) in
  Memory_support_laws.certify Ids.mem Ids.add alternatives seeds
    (List.map (fun w -> w.id) removed) (List.rev !order)
;;

let valid evidence ~before ~after =
  match evidence with
  | Invalid -> false
  | Checked [] -> true
  | Checked removed ->
    List.for_all (fun { id; rules; missing } ->
      match missing with
      | None -> Ids.mem id before
      | Some reported ->
        let alternatives = List.map (fun (r : Types.derivation) -> r.premise_ids) rules in
        let expected = Support.missing_premises_for after rules in
        Memory_balance_laws.Support.justified (List.equal String.equal)
          (fun key -> Ids.mem key before) (fun key -> Ids.mem key after)
          id alternatives expected reported)
      removed
    && grounded before removed
;;

type entry = { row : Row.t; evidence : t; starts_empty : bool }

let entry line =
  let evidence, starts_empty = match line with
    | Librarian_log.Started s ->
      let empty = Librarian_envelope.empty ~at:s.at ~turn_log:s.turn_log in
      Checked [], s.revision = empty.revision && Librarian_envelope.digest empty = s.snapshot
    | Committed c -> inspect c, false
  in
  { row = Row.of_log line; evidence; starts_empty }
;;

let movement (c : Row.commit) : string Stock.movement =
  { at_revision = c.revision; dated = Keeper_memory_time.displayable c.at
  ; gains = List.map Types.memory_id c.added; losses = List.map fst c.removed
  ; touches = c.touched }
;;

let update = Stock.update Ids.mem Ids.remove Ids.add Int.max_int

let replaces_inventory (c : Row.commit) =
  match c.action with
  | Adopt -> c.basis <> c.after
  | Direct | Read _ | Make_room _ | Synthesize _ | Skip | Checkpoint -> false
;;

(* A different adopted snapshot has no arithmetic relationship to its
   predecessor. Check an independently known opening forwards. Older
   imported segments still carry coordinates and command evidence. *)
let older_segment entries =
  let rec check stock = function
    | [] -> true
    | { evidence = Invalid; _ } :: _ -> false
    | { row = Row.Started _; starts_empty; evidence = Checked _ } :: more ->
      check (if starts_empty then Some (Ids.empty, 0) else None) more
    | { row = Row.Committed c; evidence = Checked _ as evidence; _ } :: more ->
      match stock with
      | None -> check None more
      | Some _ when replaces_inventory c -> check None more
      | Some ((before, _) as held) ->
        match update held (movement c) with
        | Some ((after, _) as next) when valid evidence ~before ~after -> check (Some next) more
        | Some _ | None -> false
  in
  check None (List.rev entries)
;;

(* Without a derived withdrawal there is no need to reconstruct an inventory
   here. The window reader independently checks the requested chain. *)
let project ~current entries =
  let requires_stock item =
    match item.evidence with Checked [] -> false | Invalid | Checked (_ :: _) -> true
  in
  let rec verify ((after, _) as stock) = function
    | [] -> true
    | { evidence = Invalid; _ } :: _ -> false
    | { row = Row.Started _; starts_empty; evidence = Checked _ } :: more ->
      (not starts_empty || Ids.is_empty after) && older_segment more
    | { row = Row.Committed c; evidence = Checked _ as evidence; _ } :: more ->
      if replaces_inventory c then older_segment more
      else
        match update stock (Stock.reverse (movement c)) with
        | Some ((before, _) as prior) when valid evidence ~before ~after -> verify prior more
        | Some _ | None -> false
  in
  let confirmed =
    not (List.exists requires_stock entries) ||
    let after = List.fold_left (fun ids fact ->
      if Types.is_ordinary fact then Ids.add (Types.memory_id fact) ids else ids)
      Ids.empty current in
    verify (after, Ids.cardinal after) entries
  in
  if confirmed then Some (List.rev_map (fun e -> e.row) entries) else None
;;
