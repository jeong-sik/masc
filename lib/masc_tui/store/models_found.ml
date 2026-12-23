open Masc_tui_core
open Masc_tui_protocol
open Wire_models

(* How a step goes with the accounts the model was found on. *)
type calls = Only_those | Others_too | None_of_those

let calls service ~found accounts =
  match
    List.partition (fun name -> List.mem name found) (Models_edit.called service accounts)
  with
  | [], _ -> None_of_those
  | _ :: _, [] -> Only_those
  | _ :: _, _ :: _ -> Others_too

(* The steps the choice goes into, each with the accounts it asks for. A step keeps
   those while its service stays. *)
let asked settings (choice : Models_choice.t) line =
  let service = Models_items.service_of line in
  match choice.purpose with
  | Change _ | Add _ | First_of _ -> [ (None, Models_choice.caller choice line) ]
  | Everywhere { service = from; model } ->
      let stays = String.equal from service.name in
      List.map
        (fun (at : Models_edit.at) -> (Some at, if stays then at.was.accounts else None))
        (Models_edit.steps_calling settings ~service:from ~model)
  | Describe _ -> []

let of_choice settings (choice : Models_choice.t) line =
  match Models_items.found_on choice.listings line with
  | [] -> ([], [])
  | _ :: _ as found ->
      let service = Models_items.service_of line in
      ( found
      , List.map
          (fun (at, accounts) -> (at, accounts, calls service ~found accounts))
          (asked settings choice line) )

let named settings accounts =
  Say.concat ~sep:", "
    (List.map
       (fun name -> Models_words.quoted (Say.literal (Models_words.account settings name)))
       accounts)

type missed =
  | Not_called of { found : string list; can_choose : bool }
  | Turned_off of string list
  | Not_called_by of { found : string list; steps : Models_edit.at list }

let missed settings choice line =
  let found, steps = of_choice settings choice line in
  match List.filter (fun (_, _, calls) -> calls = None_of_those) steps with
  | [] -> None
  | (None, accounts, _) :: _ -> (
      let asked = Models_edit.asked (Models_items.service_of line) accounts in
      match List.filter (fun name -> List.mem name asked) found with
      | [] -> Some (Not_called { found; can_choose = Models_choice.callers choice line <> [] })
      | _ :: _ as off -> Some (Turned_off off))
  | (Some _, _, _) :: _ as apart ->
      Some (Not_called_by { found; steps = List.filter_map (fun (at, _, _) -> at) apart })

let is_or_are = function [ _ ] -> "is" | [] | _ :: _ -> "are"

let in_words settings = function
  | Not_called { found; can_choose } ->
      let on = named settings found in
      let says =
        Say.make
          ~ko:(Printf.sprintf "이 칸은 %s 계정을 부르지 않습니다." on.ko)
          ~en:(Printf.sprintf "This step does not call %s." on.en)
      and choose =
        if can_choose then
          [ Say.make ~ko:"계정에서 고르세요." ~en:"Choose it under Accounts." ]
        else []
      in
      Say.concat ~sep:" " (says :: choose)
  | Turned_off off ->
      let on = named settings off in
      Say.make
        ~ko:(Printf.sprintf "이 모델을 찾은 %s 계정이 꺼져 있습니다. 그 계정을 켜세요." on.ko)
        ~en:
          (Printf.sprintf "%s, where this model was found, %s off. Turn it on." on.en
             (is_or_are off))
  | Not_called_by { found; steps } ->
      let on = named settings found in
      let place ({ owner; step; _ } : Models_edit.at) = Models_words.step_of owner step in
      let places = Models_words.places (List.map place steps) in
      Say.make
        ~ko:
          (Printf.sprintf "%s 계정에서 찾은 모델인데, 이 계정을 부르지 않는 칸이 있습니다: %s."
             on.ko places.ko)
        ~en:
          (Printf.sprintf "The model was found on %s, and these steps do not call that: %s."
             on.en places.en)

let not_called settings choice line =
  Option.to_list (Option.map (in_words settings) (missed settings choice line))

let beside_others settings choice line =
  let found, steps = of_choice settings choice line in
  if List.exists (fun (_, _, calls) -> calls = Others_too) steps then found else []

let gone_past settings choice line =
  match beside_others settings choice line with
  | [] -> []
  | _ :: _ as found ->
      let on = named settings found in
      [
        Say.make
          ~ko:
            (Printf.sprintf
               "이 모델은 %s 계정에서 찾았습니다. 다른 계정에 없으면 그 계정은 지나갑니다." on.ko)
          ~en:
            (Printf.sprintf
               "This model was found on %s. An account that does not have it is gone past."
               on.en);
      ]
