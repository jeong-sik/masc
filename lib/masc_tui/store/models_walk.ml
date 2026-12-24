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

type last_resort = { spare : string; answers : bool }

(* Nobody knows when the turn leaves the orders. *)
let last_resort (settings : Wire_models.t) ~own (keeper : keeper) (next : keeper_position) =
  let is_in name ({ order; _ } : keeper_position) = String.equal name order in
  let is_own = is_in own in
  let goes_on (o : order) = String.equal o.name own && o.goes_on_to_spare in
  match settings.spare_order with
  | Some spare
    when (not keeper.outside_orders)
         && List.exists goes_on settings.orders
         && is_own next
         && Option.fold ~none:true ~some:is_own (behind next keeper.next_after).later ->
      (* An account that waits for its time or for a person is not among those that are
         called next. *)
      Some { spare; answers = List.exists (is_in spare) keeper.next_after }
  | Some _ | None -> None

let is_ready settings ({ order; step; runtime_id; _ } : keeper_position) =
  not
    (Models_standing.is_unsure
       (Models_edit.step_at settings (In_order order) step)
       ~runtime_id)

type outlook = Answers | Outside | Retried | Stuck

let outlook settings (keeper : keeper) =
  let calls = Option.to_list keeper.next @ keeper.next_after in
  if List.exists (is_ready settings) calls then Answers
  else if keeper.outside_orders then Outside
  else match calls with [] -> Stuck | _ :: _ -> Retried
