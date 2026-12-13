module Types = Keeper_memory_os_types
module Stock = Memory_balance_laws.Stock
module Ids = Set.Make (String)
module By_id = Map.Make (String)

let ordinary_map facts =
  List.fold_left (fun found fact ->
    if Types.is_ordinary fact then By_id.add (Types.memory_id fact) fact found
    else found) By_id.empty facts
;;

let keys map = By_id.fold (fun key _ ids -> Ids.add key ids) map Ids.empty

let agrees (image : Keeper_memory_os_current_types.t) (move : string Stock.movement) =
  let gained = Ids.of_list move.gains and lost = Ids.of_list move.losses in
  let added = ordinary_map image.change.added and removed = ordinary_map image.change.removed in
  let now = keys added and before = keys removed in
  let touched = Ids.of_list move.touches in
  (* A reobservation at or before last_seen can leave the payload alone.
     Otherwise the sole effect on an ordinary fact is to advance last_seen. *)
  let touches_agree () =
    let current = ordinary_map image.facts in
    Ids.for_all (fun key ->
      match By_id.find_opt key current, By_id.find_opt key removed with
      | None, _ -> false
      | Some fact, None -> fact.last_seen >= image.updated_at
      | Some fact, Some old ->
        let expected = { old with last_seen = Float.max old.last_seen image.updated_at } in
        let payload = Keeper_memory_os_support_core.fact_payload in
        String.equal (payload expected) (payload fact))
      touched
  in
  let appended () =
    let ordinary = List.filter_map (fun fact ->
      if Types.is_ordinary fact then Some (Types.memory_id fact) else None) image.facts in
    Memory_balance_laws.Detail.appended String.equal move.gains ordinary
  in
  Ids.equal (Ids.diff gained lost) (Ids.diff now before)
  && Ids.equal (Ids.diff lost gained) (Ids.diff before now)
  && Ids.subset (Ids.inter now before) (Ids.union touched (Ids.inter gained lost))
  && (Ids.is_empty touched || touches_agree ())
  && (List.is_empty move.gains || appended ())
;;
