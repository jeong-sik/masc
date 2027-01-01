open Masc_tui_core
open Masc_tui_protocol
open Wire_models

type lost = {
  only : string option;
  movers : int;
  losing : int;
  from : int option;
  to_ : int;
}

let is_on order (keeper : keeper) = Option.equal String.equal keeper.order (Some order)

(* The order a change puts Keepers on, and those that are not there yet. *)
let moves (settings : Wire_models.t) (edit : Models_edit.t) =
  let to_ order goes =
    Some
      ( order
      , List.filter (fun keeper -> goes keeper && not (is_on order keeper)) settings.keepers )
  in
  match edit with
  | For_everybody order | New_order { name = order; for_everybody = true; _ } ->
      to_ order (fun _ -> true)
  | Put_keepers { keepers; order } -> to_ order (fun k -> List.mem k.name keepers)
  | Set (Set_default { order }) -> to_ order (fun k -> k.follows_default)
  | Remove_order { order; keepers_to = Some target } -> to_ target (is_on order)
  | Remove_order { keepers_to = None; _ }
  | Remove_orders _
  | Set
      ( Rename_order _ | Set_spare _ | Set_takes_spare _ | Set_context_cap _ | Describe_model _ | Forget_model _
      | Enable_account _ | Label_account _ | Limit_account _ | Disconnect_account _
      | Enable_job _ | Limit_job _ )
  | Add_step _ | Change_step _ | Drop_values _ | Move_step _ | Remove_step _
  | New_order { for_everybody = false; _ }
  | Limit_order _ | Replace_model _ | Move_account _ | Keep_aside _ | Put_in_order _
  | Start_from _ | Leave_default _ | Follow_default _ ->
      None

let window_of (settings : Wire_models.t) name =
  Option.bind
    (List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders)
    (fun (o : order) -> o.window)

let lost before after order (movers : keeper list) =
  let was (keeper : keeper) = Option.bind keeper.order (window_of before) in
  Option.bind (window_of after order) (fun to_ ->
      let loses from = Models_drop.is_told ~from ~to_ in
      match List.filter loses (List.filter_map was movers) with
      | [] -> None
      | first :: rest as losing ->
          Some
            {
              only = (match movers with [ one ] -> Some one.name | [] | _ :: _ -> None);
              movers = List.length movers;
              losing = List.length losing;
              from = (if List.for_all (Int.equal first) rest then Some first else None);
              to_;
            })

let will_lose settings edit =
  Option.bind (moves settings edit) (fun (order, movers) -> lost settings settings order movers)

let have_lost edit ~before (after : Wire_models.t) =
  Option.bind (moves before edit) (fun (order, movers) ->
      let is_there (mover : keeper) =
        List.exists
          (fun (k : keeper) -> String.equal k.name mover.name && is_on order k)
          after.keepers
      in
      lost before after order (List.filter is_there movers))

let emptied ~(before : Wire_models.t) (after : Wire_models.t) =
  let is_used (settings : Wire_models.t) name = List.exists (is_on name) settings.keepers in
  List.filter_map
    (fun ({ name; _ } : order) ->
      if is_used before name && not (is_used after name) then Some name else None)
    after.orders

let says_emptied = function
  | [] -> None
  | [ name ] ->
      Some
        (Say.make
           ~ko:(Printf.sprintf "「%s」 순서를 사용하는 Keeper가 이제 없습니다." name)
           ~en:(Printf.sprintf "No Keeper uses “%s” now." name))
  | _ :: _ :: _ as names ->
      let count = List.length names in
      Some
        (Say.make
           ~ko:(Printf.sprintf "순서 %d개는 사용하는 Keeper가 이제 없습니다." count)
           ~en:(Printf.sprintf "No Keeper uses %d of the orders now." count))

(* A Keeper can have a limit of its own that is lower than both, and the server does
   not say it here. So it is the order that drops. *)
let says tense { only; movers; losing; from; to_ } =
  let used_by who_ko who_en ~is_one =
    Say.make ~ko:(who_ko ^ " 사용하는 순서")
      ~en:(Printf.sprintf "The order that %s %s" who_en (if is_one then "uses" else "use"))
  in
  let is_one = losing = 1 in
  let who =
    match only with
    | Some name -> used_by (Printf.sprintf "「%s」 Keeper가" name) name ~is_one
    | None when losing = movers ->
        let who = Models_reach.keepers movers in
        used_by (who.ko ^ "이") who.en ~is_one
    | None ->
        used_by
          (Printf.sprintf "Keeper %d명 중 %d명이" movers losing)
          (Printf.sprintf "%d of %d Keepers" losing movers)
          ~is_one
  in
  Models_drop.says tense ~who ~from to_
