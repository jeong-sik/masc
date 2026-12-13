module Types = Keeper_memory_os_types
module Direct = Memory_balance_laws.Direct

let consistent (c : Librarian_log.commit) =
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
