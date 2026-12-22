open Masc_tui_protocol
open Wire_models

type place = { order : string; index : int; step : step; calls : call list; fits : bool }

let places (settings : Wire_models.t) ~own =
  let named name = List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders in
  let its_own (order : order) =
    List.mapi
      (fun index (step : step) ->
        { order = order.name; index; step; calls = step.calls; fits = true })
      order.steps
  in
  (* A turn calls no runtime twice, and goes on to no step that reads less at
     once than its order. *)
  let to_spare (order : order) (spare : order) =
    let is_called (call : call) =
      let is_it (own : call) = String.equal own.runtime_id call.runtime_id in
      List.exists (fun (step : step) -> List.exists is_it step.calls) order.steps
    in
    List.mapi
      (fun index (step : step) ->
        let fits = not (List.mem index order.spare_unreached) in
        let calls = if fits then List.filter (fun c -> not (is_called c)) step.calls else [] in
        { order = spare.name; index; step; calls; fits })
      spare.steps
  in
  match named own, Option.bind settings.spare_order named with
  | None, _ -> []
  | Some order, Some spare when not (String.equal spare.name own) ->
      its_own order @ to_spare order spare
  | Some order, (Some _ | None) -> its_own order

type walk = { before : place list; here : place option; after : place list }

(* The steps around the one that is called next. While nobody is called, all of
   them are before it. *)
let walk settings ~own (next : keeper_position option) =
  let is_next { order; index; _ } =
    match next with
    | Some next -> String.equal next.order order && Int.equal next.step index
    | None -> false
  in
  let rec go before = function
    | [] -> { before = List.rev before; here = None; after = [] }
    | place :: after when is_next place ->
        { before = List.rev before; here = Some place; after }
    | place :: after -> go (place :: before) after
  in
  go [] (places settings ~own)

type passed = Misfit | Too_small | Accounts of skip list

let passed settings ~own (keeper : keeper) =
  let { before; here; after = _ } = walk settings ~own keeper.next in
  let skips { order; index; _ } =
    List.filter
      (fun (skip : skip) -> String.equal skip.order order && Int.equal skip.step index)
      keeper.skipped
  in
  let why place =
    match place.step.refusal, place.fits, skips place with
    | Some _, _, _ -> Some (place, Misfit)
    | None, false, _ -> Some (place, Too_small)
    | None, true, [] -> None
    | None, true, (_ :: _ as skips) -> Some (place, Accounts skips)
  in
  List.filter_map why (before @ Option.to_list here)

type behind = { same_model : bool; later : place option }

let is_ready (call : call) =
  match Models_standing.tone ~enabled:call.enabled call.standing with
  | Ready -> true
  | Resting | Needs_person | Off -> false

let can_answer place = List.exists is_ready place.calls

let behind settings ~own (next : keeper_position) =
  let { before = _; here; after } = walk settings ~own (Some next) in
  let is_ready_too (call : call) =
    is_ready call && not (String.equal call.account next.account)
  in
  {
    same_model =
      (match here with
       | Some { calls; _ } -> List.exists is_ready_too calls
       | None -> false);
    later = List.find_opt can_answer after;
  }

let may_go_unanswered settings (keeper : keeper) =
  match keeper.order, keeper.next with
  | Some own, Some next ->
      let step = Models_edit.step_at settings (In_order next.order) next.step in
      Models_standing.is_unsure step ~runtime_id:next.runtime_id
      && not (List.exists can_answer (places settings ~own))
  | Some _, None | None, (Some _ | None) -> false

let is_cut_off settings (order : order) =
  let is_on (call : call) = call.enabled in
  let takes_over { order = its; step; fits; _ } =
    fits
    && (not (String.equal its order.name))
    && Option.is_none step.refusal
    && List.exists is_on step.calls
  in
  order.spare_unreached <> []
  && not (List.exists takes_over (places settings ~own:order.name))
