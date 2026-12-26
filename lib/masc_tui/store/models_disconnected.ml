open Masc_tui_core
open Masc_tui_protocol
open Wire_models

(* Of more, only their number is said: the person has just read the list. *)
let steps_named = 3

let at : Wire_models_write.lone_step -> Wire_models_write.owner * int = function
  | In_an_order { order; step } -> (In_order order, step)
  | In_a_job { job; step } -> (In_job job, step)
  | In_a_seat seat -> (In_seat seat, 0)

let lone_step (owner : Wire_models_write.owner) step : Wire_models_write.lone_step =
  match owner with
  | In_order order -> In_an_order { order; step }
  | In_job job -> In_a_job { job; step }
  | In_seat seat -> In_a_seat seat

(* The calls of an image seat name just the one it calls now, so this is read off the
   accounts of the service. *)
let is_answered_alone (settings : Wire_models.t) name (step : step) =
  let is_named name (a : account) = String.equal a.name name in
  let called =
    match
      ( List.find_opt
          (fun (s : service) -> String.equal s.name step.spec.service)
          settings.services
      , step.spec.accounts )
    with
    | None, _ -> []
    | Some service, None ->
        List.filter (fun (a : account) -> Option.is_some a.place) service.accounts
    | Some service, Some own ->
        List.filter_map (fun name -> List.find_opt (is_named name) service.accounts) own
  in
  match List.partition (is_named name) called, step.spec.accounts with
  | ([], _), _ -> false
  | (_ :: _, _), Some [ _ ] -> true
  | (mine :: _, others), (Some _ | None) ->
      mine.enabled && not (List.exists (fun (a : account) -> a.enabled) others)

let only_of settings account =
  List.filter_map
    (fun (owner, index, step) ->
      if is_answered_alone settings account step then Some (lone_step owner index) else None)
    (Models_edit.every_step settings)

let spec_of settings lone =
  let owner, index = at lone in
  List.find_map
    (fun (other, nth, (step : step)) ->
      if other = owner && Int.equal nth index then Some step.spec else None)
    (Models_edit.every_step settings)

let is_same_model ~before ~after lone =
  Option.equal equal_spec (spec_of before lone) (spec_of after lone)

(* The lists the steps were in, each with their models. *)
let by_list settings steps =
  let gone = List.map at steps in
  let add lists (owner, index, (step : step)) =
    if not (List.mem (owner, index) gone) then lists
    else
      let model = step.spec in
      if not (List.mem_assoc owner lists) then lists @ [ (owner, [ model ]) ]
      else
        List.map
          (fun (other, models) ->
            (other, if other = owner then models @ [ model ] else models))
          lists
  in
  List.fold_left add [] (Models_edit.every_step settings)

let emptied (settings : Wire_models.t) steps =
  let lost = by_list settings steps in
  let is_emptied (o : order) =
    match List.assoc_opt (Wire_models_write.In_order o.name) lost with
    | Some models -> List.length models = List.length o.steps
    | None -> false
  in
  List.map (fun (o : order) -> o.name) (List.filter is_emptied settings.orders)

let taken_out settings steps =
  let count = List.length steps in
  if count > steps_named then
    [
      Say.make
        ~ko:(Printf.sprintf "이 계정만 사용하던 단계 %d개를 함께 제거했습니다." count)
        ~en:(Printf.sprintf "Removed %d steps that relied only on this account." count);
    ]
  else
    List.map
      (fun (owner, models) ->
        let where = Models_words.owner owner
        and models = Say.concat ~sep:", " (List.map Models_words.model models) in
        Say.make
          ~ko:(Printf.sprintf "%s에서 %s 모델을 제거했습니다." where.ko models.ko)
          ~en:(Printf.sprintf "Removed %s from %s." models.en where.en))
      (by_list settings steps)

(* Also when nobody knows who is signed in. *)
let leaves_login settings account =
  match Models_words.account_named settings account with
  | None -> false
  | Some (service, account) -> (
      match Models_standing.credential service account with
      | New_login -> true
      | New_key | Its_environment -> false)

(* The settings do not say where a key is kept, so nothing is said of one. *)
let stays settings account =
  if leaves_login settings account then
    [
      Say.make ~ko:"로그인 정보는 이 컴퓨터에 남아 있습니다."
        ~en:"The saved login remains on this machine.";
    ]
  else []

let says settings ~account ~with_steps =
  let label = Models_words.account settings account in
  let it =
    Say.make
      ~ko:(Printf.sprintf "「%s」 계정의 연결을 끊었습니다." label)
      ~en:(Printf.sprintf "Disconnected “%s”." label)
  in
  Say.concat ~sep:" " ((it :: taken_out settings with_steps) @ stays settings account)
