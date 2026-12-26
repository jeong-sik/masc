(* Callers hold the same mutex as their refusal table. Scope keys are
   interned at materialization, so even a delayed publisher on a different
   row keeps the key alive until its update. An answer on its own never
   keeps a retired binding alive. *)
module Make (Key : Hashtbl.HashedType) = struct
  module Times = Ephemeron.K1.Make (Key)
  module Publication = Runtime_standing_laws.Publication

  type snapshot = float Times.t
  let times = ref (Times.create 4)
  let lt = Runtime_standing_time.lt

  let remember scope answered_at =
    if Float.is_finite answered_at then
      let previous = Times.find_opt !times scope in
      let next = Publication.extend lt previous (Some answered_at) in
      (* [Times.copy] shares individual ephemerons. Replacing their
         data would also change a saved test snapshot. *)
      if next != previous then
        Option.iter (fun at ->
          Times.remove !times scope;
          Times.add !times scope at) next

  let last scope = Times.find_opt !times scope
  let eligible scope at = Publication.eligible lt (Times.find_opt !times scope) at
  let forget scope = Times.remove !times scope

  let after_answer scope noted_at =
    match Times.find_opt !times scope with
    | None -> true
    | Some at -> lt at noted_at

  let snapshot () = Times.copy !times
  let reset () = Times.reset !times
  let restore saved = times := Times.copy saved
end
