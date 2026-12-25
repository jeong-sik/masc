open Masc_tui_protocol

type t = As_it_was of Models_panel.t | Asking of Models_panel.t

let to_correct (remedies : Models_refusal.remedy list) : Models_panel.t -> Models_panel.t =
  let has remedy = List.mem remedy remedies in
  function
  | Model choice when has Say_window -> Model (Models_choice.ask choice)
  | Connect connect when has Give_key -> Connect (Models_connect.on_field Key connect)
  | ( Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Get_in _ | Joining _
    | Check _ | Disconnect _ | Remove_login _ ) as panel ->
      panel

(* What stands in the way of taking an account out. *)
let cost remedies : Models_panel.cost option =
  let emptied : Models_refusal.remedy -> string option = function
    | Fill_order name -> Some name
    | Drop_step _ | Say_window | Give_key -> None
  in
  let lost : Models_refusal.remedy -> Wire_models_write.lone_step option = function
    | Drop_step step -> Some step
    | Fill_order _ | Say_window | Give_key -> None
  in
  match List.filter_map emptied remedies, List.filter_map lost remedies with
  | (_ :: _ as orders), _ -> Some (Whole_orders orders)
  | [], (_ :: _ as steps) -> Some (Steps { steps; cursor = 0 })
  | [], [] -> None

let after ~is_of_now refusals (panel : Models_panel.t) =
  let remedies = List.filter_map Models_refusal.remedy refusals in
  match panel, cost remedies with
  | Disconnect { account; cost = _ }, Some cost ->
      let cost = if is_of_now then cost else Not_asked in
      Asking (Disconnect { account; cost })
  | Disconnect _, None
  | ( ( Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Get_in _ | Joining _
      | Check _ | Remove_login _ )
    , (Some _ | None) ) ->
      As_it_was (to_correct remedies panel)
