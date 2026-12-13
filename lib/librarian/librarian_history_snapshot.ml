module Types = Keeper_memory_os_types
module Row = Librarian_formation_row
module Current = Keeper_memory_os_current_types
module Entries = Map.Make (String)

(* Reconstruct the order used by Effects.apply without repeatedly copying
   the whole snapshot. Only the requested boundary is encoded and hashed. *)
let replay initial earlier =
  let insert at held (fact : Types.fact) =
    Entries.add (Types.memory_id fact) (at, fact) held
  in
  let add seq facts held =
    List.fold_left (fun (i, held) fact -> i + 1, insert (seq, i) held fact)
      (0, held) facts |> snd
  in
  let step held (c : Row.commit) =
    let held = List.fold_left (fun held (id, _) -> Entries.remove id held) held c.removed in
    let held = List.fold_left (fun held id ->
      Entries.update id (Option.map (fun (key, (fact : Types.fact)) ->
        key, { fact with last_seen = Float.max fact.last_seen c.at })) held) held c.touched in
    add c.seq c.added held
  in
  let held = List.fold_left step (add 0 initial Entries.empty) earlier in
  Entries.fold (fun _ row acc -> row :: acc) held []
  |> List.sort (fun (left, _) (right, _) -> compare left right)
  |> List.map snd
;;

let matches ~initial ~earlier ~(rewrite : Row.commit)
    ~(detail : Librarian_memory_change.t) ~expected =
  let previous = replay initial earlier in
  let effects =
    { Librarian_effects.empty with
      added = rewrite.added; touched = rewrite.touched; removed = detail.removed }
  in
  let facts = Librarian_effects.apply ~at:rewrite.at previous effects in
  let invalidated = List.filter_map (function
    | fact, Librarian_effects.Support_lost { missing } ->
      Some { Current.fact; missing_premise_ids = missing }
    | _, (Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _) ->
      None) detail.removed in
  List.length facts = expected &&
  match Keeper_memory_os_support_core.compute_change ~previous ~next:facts ~invalidated with
  | Error _ -> false
  | Ok change ->
    let candidate : Current.t =
      { revision = rewrite.revision; updated_at = rewrite.at; source = detail.source; facts; change }
    in
    Librarian_envelope.digest candidate = rewrite.after
;;
