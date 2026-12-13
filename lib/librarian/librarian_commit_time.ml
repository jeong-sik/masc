module Clock = Librarian_recovery_laws.Clock
module Inheritance = Librarian_recovery_laws.Inheritance
module Types = Keeper_memory_os_types
module By_id = Map.Make (String)

let valid at =
  Float.is_finite at && at >= 0. && Result.is_ok (Time_codec.rfc3339_of_unix_checked at)
;;

let refuse (problem : Clock.problem) =
  let field =
    match problem with
    | Row_time -> "at"
    | First_seen -> "added.first_seen"
    | Last_seen -> "added.last_seen"
  in
  Error (field ^ " must be nonnegative Unix seconds in the RFC 3339 range")
;;

let clock at = if valid at then Ok () else refuse Row_time

(* Only reconstruct provenance on the historical path. In particular a
   removed record supplied by a typed caller cannot attest to itself. *)
let index facts =
  List.fold_left
    (fun held fact -> By_id.add (Types.memory_id fact) fact held)
    By_id.empty facts
;;

let inherited ~at ~(cause : Librarian_log.cause) ~(effects : Librarian_effects.t)
      held (fact : Types.fact) =
  let id = Types.memory_id fact in
  let matching kind =
    List.filter_map (fun (source, why) -> if kind source why then Some source else None)
      effects.removed
  in
  let fresh, sources =
    match cause with
    | Direct { write = Supersede { old; claim; _ }; _ }
      when Types.is_ordinary fact && String.equal claim fact.claim ->
      true, matching (fun source -> function
        | Superseded_by target ->
          String.equal id target && Types.is_ordinary source
          && String.equal old (Types.memory_id source)
        | Dropped _ | Merged_into _ | Revised_into _ | Retracted _ | Support_lost _
        | Molted _ -> false)
    | Read { shown = With_memory; _ } | Make_room _ | Molt_and_synthesize _ ->
      let evidence = List.exists (fun (target, offsets) ->
          String.equal target id && not (List.is_empty offsets)) effects.sources in
      evidence, matching (fun _ -> function
        | Merged_into target | Revised_into target -> String.equal target id
        | Dropped _ | Superseded_by _ | Retracted _ | Support_lost _ | Molted _ -> false)
    | Direct { write = (Remember _ | Supersede _ | Retract _); _ }
    | Read { shown = Item_alone _; _ } | Skip _ | Checkpoint _ | Adopt _ -> true, []
  in
  let confirmed source =
    let old = Types.memory_id source in
    not (String.equal old id) &&
    match By_id.find_opt old (Lazy.force held) with
    | Some prior -> prior = source
    | None -> false
  in
  if List.for_all confirmed sources then
    Inheritance.expected Float.min Float.max at fresh
      (List.map (fun (source : Types.fact) -> source.first_seen, source.last_seen) sources)
  else None
;;

let check ~prior ~at ~cause ~(effects : Librarian_effects.t) =
  let held = lazy (index prior) in
  let previous fact = inherited ~at ~cause ~effects held fact in
  let first (fact : Types.fact) =
    Inheritance.accepts valid Float.equal fact.first_seen
      (fun () -> Option.map fst (previous fact))
  and last (fact : Types.fact) =
    Inheritance.accepts valid Float.equal fact.last_seen
      (fun () -> Option.map snd (previous fact))
  in
  match Inheritance.check first last (valid at) effects.added with
  | None -> Ok ()
  | Some problem -> refuse problem
;;
