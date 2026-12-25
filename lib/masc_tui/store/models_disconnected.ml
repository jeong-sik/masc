open Masc_tui_core
open Masc_tui_protocol
open Wire_models

(* Of more, only their number is said: the person has just read the list. *)
let steps_named = 3

(* The lists the steps were in, each with their models. *)
let by_list settings steps =
  let at : Wire_models_write.lone_step -> Wire_models_write.owner * int = function
    | In_an_order { order; step } -> (In_order order, step)
    | In_a_job { job; step } -> (In_job job, step)
    | In_a_seat seat -> (In_seat seat, 0)
  in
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
