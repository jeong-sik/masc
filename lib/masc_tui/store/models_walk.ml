open Masc_tui_protocol
open Wire_models

type place = { order : string; index : int; step : step; fits : bool }

let places (settings : Wire_models.t) ~own =
  let named name = List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders in
  let of_ (order : order) ~fits =
    List.mapi
      (fun index (step : step) -> { order = order.name; index; step; fits = fits index })
      order.steps
  in
  match named own, Option.bind settings.spare_order named with
  | None, _ -> []
  | Some order, Some spare when not (String.equal spare.name own) ->
      of_ order ~fits:(fun _ -> true)
      @ of_ spare ~fits:(fun index -> not (List.mem index order.spare_unreached))
  | Some order, (Some _ | None) -> of_ order ~fits:(fun _ -> true)

let is_next (keeper : keeper) { order; index; _ } =
  match keeper.next with
  | Some next -> String.equal next.order order && Int.equal next.step index
  | None -> false

(* Up to the step that is called next, and all of them while nobody is called. *)
let rec reached keeper = function
  | [] -> []
  | place :: _ when is_next keeper place -> [ place ]
  | place :: rest -> place :: reached keeper rest

type passed = Misfit | Too_small | Nobody | Accounts of skip list

let passed ~clock settings ~own (keeper : keeper) =
  let skips { order; index; _ } =
    List.filter
      (fun (skip : skip) -> String.equal skip.order order && Int.equal skip.step index)
      keeper.skipped
  in
  (* A step has nobody left either when the ones before it called its accounts. *)
  let has_nobody (step : step) =
    let is_on (call : call) = call.enabled in
    (not (List.exists is_on step.calls))
    &&
    match Models_standing.step ~clock settings step with
    | Needs_person, _ -> true
    | (Ready | Resting | Off), _ -> false
  in
  let why place =
    match place.step.refusal, place.fits, skips place with
    | Some _, _, _ -> Some (place, Misfit)
    | None, false, _ -> Some (place, Too_small)
    | None, true, (_ :: _ as skips) -> Some (place, Accounts skips)
    | None, true, [] -> if has_nobody place.step then Some (place, Nobody) else None
  in
  List.filter_map why (reached keeper (places settings ~own))

type behind = { same_model : bool; later : keeper_position option }

let behind (next : keeper_position) after =
  let is_here (other : keeper_position) =
    String.equal other.order next.order && Int.equal other.step next.step
  in
  {
    same_model = (match after with first :: _ -> is_here first | [] -> false);
    later = List.find_opt (fun other -> not (is_here other)) after;
  }

let may_go_unanswered settings (keeper : keeper) =
  let step_of (at : keeper_position) =
    Models_edit.step_at settings (In_order at.order) at.step
  in
  let is_ready (at : keeper_position) =
    let answers (call : call) =
      String.equal call.runtime_id at.runtime_id
      &&
      match Models_standing.tone ~enabled:call.enabled call.standing with
      | Ready -> true
      | Resting | Needs_person | Off -> false
    in
    Option.fold ~none:false
      ~some:(fun (step : step) -> List.exists answers step.calls)
      (step_of at)
  in
  match keeper.next with
  | None -> false
  | Some next ->
      Models_standing.is_unsure (step_of next) ~runtime_id:next.runtime_id
      && not (List.exists is_ready keeper.next_after)
