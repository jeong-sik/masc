open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

let quoted name = "「" ^ name ^ "」"

let tokens = Models_words.tokens
let owner = Models_words.owner

(* Counted from 1, where the step is now: a change before this one can have
   moved it. *)
let number settings (at : Models_edit.at) =
  1 + Option.value ~default:at.step (Models_edit.place settings at)

let step_moved settings (at : Models_edit.at) (by : Models_edit.direction) =
  let where = owner at.owner and model = Models_words.model at.was in
  let number = number settings at in
  let place = match by with Earlier -> number - 1 | Later -> number + 1 in
  Say.make
    ~ko:(Printf.sprintf "%s에서 %s 모델을 %d번으로 옮겼습니다." where.ko model.ko place)
    ~en:(Printf.sprintf "Moved %s to number %d in %s." model.en place where.en)

let step_changed settings (at : Models_edit.at) (spec : spec) =
  let where = owner at.owner and model = Models_words.model spec in
  match at.owner with
  | In_seat which ->
      let name = (Models_words.seat which).name in
      Say.make
        ~ko:(Printf.sprintf "%s 모델을 %s 모델로 정했습니다." (quoted name.ko) model.ko)
        ~en:(Printf.sprintf "%s now uses %s." where.en model.en)
  | In_order _ | In_job _ ->
      let number = number settings at in
      Say.make
        ~ko:(Printf.sprintf "%s의 %d번을 %s 모델로 저장했습니다." where.ko number model.ko)
        ~en:(Printf.sprintf "Saved number %d of %s as %s." number where.en model.en)

let values_dropped settings (at : Models_edit.at) =
  let where = owner at.owner in
  match at.owner with
  | In_seat _ ->
      Say.make
        ~ko:(where.ko ^ "에서 함께 보내는 값을 뺐습니다.")
        ~en:(where.en ^ " sends no values along any more.")
  | In_order _ | In_job _ ->
      let number = number settings at in
      Say.make
        ~ko:(Printf.sprintf "%s의 %d번에서 함께 보내는 값을 뺐습니다." where.ko number)
        ~en:
          (Printf.sprintf "Number %d of %s sends no values along any more." number where.en)

let step_added which (spec : spec) =
  let where = owner which and model = Models_words.model spec in
  Say.make
    ~ko:(Printf.sprintf "%s에 %s 모델을 더했습니다." where.ko model.ko)
    ~en:(Printf.sprintf "Added %s to %s." model.en where.en)

let step_removed (at : Models_edit.at) =
  let where = owner at.owner and model = Models_words.model at.was in
  match at.owner with
  | In_seat which ->
      let name = (Models_words.seat which).name in
      Say.make
        ~ko:(Printf.sprintf "%s 모델을 비웠습니다." (quoted name.ko))
        ~en:(Printf.sprintf "%s has no model any more." where.en)
  | In_order _ | In_job _ ->
      Say.make
        ~ko:(Printf.sprintf "%s에서 %s 모델을 뺐습니다." where.ko model.ko)
        ~en:(Printf.sprintf "Removed %s from %s." model.en where.en)

let order_made (settings : Wire_models.t) name =
  let made =
    Say.make
      ~ko:(Printf.sprintf "「%s」 순서를 만들었습니다." name)
      ~en:(Printf.sprintf "Made “%s”." name)
  in
  if settings.orders = [] && not (Models_edit.answers_everybody settings) then
    Say.concat ~sep:" " [ made; Models_reach.keepers_stay ]
  else made

let keepers_moved settings keepers order =
  let who =
    match keepers with
    | [ name ] -> Say.make ~ko:(name ^ " Keeper를") ~en:name
    | names ->
        let count = List.length names in
        Say.make
          ~ko:(Printf.sprintf "Keeper %d명을" count)
          ~en:(Printf.sprintf "%d Keepers" count)
  in
  let moved =
    Say.make
      ~ko:(Printf.sprintf "%s 「%s」 순서로 옮겼습니다." who.ko order)
      ~en:(Printf.sprintf "Moved %s to “%s”." who.en order)
  in
  if Models_edit.moves_default settings keepers then
    Say.concat ~sep:" "
      [
        moved;
        Say.make ~ko:"이제 이 순서가 기본 순서입니다." ~en:"It is the default order now.";
      ]
  else moved

let account_moved settings ~service ~account (by : Models_edit.direction) =
  let place =
    match
      List.find_opt (fun (s : service) -> String.equal s.name service) settings.services
    with
    | None -> None
    | Some s -> List.find_index (String.equal account) (Models_edit.account_order s)
  in
  let label = Models_words.account settings account in
  let service = Models_words.service settings service in
  match place, by with
  | None, (Earlier | Later) ->
      Say.make
        ~ko:(Printf.sprintf "%s 계정 순서를 바꿨습니다." service)
        ~en:(Printf.sprintf "Changed the order of the %s accounts." service)
  | Some place, by ->
      let place = match by with Earlier -> place | Later -> place + 2 in
      Say.make
        ~ko:(Printf.sprintf "%s 서비스에서 「%s」 계정을 %d번으로 옮겼습니다." service label place)
        ~en:(Printf.sprintf "Moved “%s” to number %d in %s." label place service)

let setting settings = function
  | Rename_order { name; _ } ->
      Say.make
        ~ko:(Printf.sprintf "순서 이름을 바꿨습니다. 새 이름은 「%s」 입니다." name)
        ~en:(Printf.sprintf "Renamed the order to “%s”." name)
  | Set_default { order } -> (
      let following = List.filter (fun (k : keeper) -> k.follows_default) settings.keepers in
      match
        Models_reach.users ~walkers:(List.length following)
          ~followers:(List.length (Models_rows.go_by_default settings))
      with
      | None ->
          Say.make
            ~ko:(Printf.sprintf "따로 정하지 않은 Keeper는 이제 「%s」 순서를 씁니다." order)
            ~en:(Printf.sprintf "“%s” is now the default order." order)
      | Some who ->
          Say.make
            ~ko:(Printf.sprintf "%s 이제 「%s」 순서를 씁니다." who.ko order)
            ~en:(Printf.sprintf "“%s” is now the default order, for %s." order who.en))
  | Set_spare { order = Some order } ->
      Say.make
        ~ko:(Printf.sprintf "한 순서의 모델이 모두 안 되면 「%s」 순서로 넘어갑니다." order)
        ~en:(Printf.sprintf "When every step of an order fails, “%s” answers." order)
  | Set_spare { order = None } ->
      Say.make ~ko:"예비 순서를 없앴습니다." ~en:"There is no spare order any more."
  | Set_context_cap { tokens = None } ->
      Say.make
        ~ko:"전체 상한을 없앴습니다. 모델마다 받을 수 있는 만큼 씁니다."
        ~en:"Removed the limit. Each model uses the context it takes."
  | Set_context_cap { tokens = Some count } ->
      Say.make
        ~ko:(Printf.sprintf "전체 상한을 %s 토큰으로 정했습니다." (tokens count))
        ~en:(Printf.sprintf "Set the limit for all orders to %s tokens." (tokens count))
  | Enable_account { account; enabled } ->
      let label = Models_words.account settings account in
      if enabled then
        Say.make ~ko:(Printf.sprintf "「%s」 계정을 켰습니다." label)
          ~en:(Printf.sprintf "Turned on “%s”." label)
      else
        Say.make ~ko:(Printf.sprintf "「%s」 계정을 껐습니다." label)
          ~en:(Printf.sprintf "Turned off “%s”." label)
  | Label_account { label; _ } ->
      Say.make
        ~ko:(Printf.sprintf "계정 이름을 바꿨습니다. 새 이름은 「%s」 입니다." label)
        ~en:(Printf.sprintf "Renamed the account to “%s”." label)
  | Limit_account { account; max_concurrent = Some calls } ->
      let label = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정은 한 번에 %d개까지 부릅니다." label calls)
        ~en:(Printf.sprintf "“%s” now takes %d calls at once." label calls)
  | Limit_account { account; max_concurrent = None } ->
      let label = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정이 한 번에 부르는 수를 지웠습니다." label)
        ~en:(Printf.sprintf "“%s” says no number of calls at once any more." label)
  | Disconnect_account { account; with_steps } -> (
      let label = Models_words.account settings account in
      match with_steps with
      | _ :: _ ->
          Say.make
            ~ko:
              (Printf.sprintf "「%s」 계정을 뺐습니다. 이 계정만 부르던 칸도 지웠습니다." label)
            ~en:
              (Printf.sprintf "Disconnected “%s”. The steps only it answered are gone too."
                 label)
      | [] ->
          Say.make
            ~ko:(Printf.sprintf "「%s」 계정을 뺐습니다." label)
            ~en:(Printf.sprintf "Disconnected “%s”." label))
  | Enable_job { job; enabled } ->
      let job = owner (In_job job) in
      if enabled then
        Say.make ~ko:(job.ko ^ "을 켰습니다.") ~en:(Printf.sprintf "Turned on %s." job.en)
      else
        Say.make ~ko:(job.ko ^ "을 껐습니다.") ~en:(Printf.sprintf "Turned off %s." job.en)
  | Limit_job { job; max_output_tokens = Some count } ->
      let job = owner (In_job job) and count = tokens count in
      Say.make
        ~ko:(Printf.sprintf "%s의 답을 %s 토큰까지로 정했습니다." job.ko count)
        ~en:(Printf.sprintf "Answers of %s now stop at %s tokens." job.en count)
  | Limit_job { job; max_output_tokens = None } ->
      let job = owner (In_job job) in
      Say.make
        ~ko:(job.ko ^ "의 답 길이를 모델에 맡겼습니다.")
        ~en:(Printf.sprintf "The model decides how long the answers of %s are." job.en)
  | Describe_model { model; max_context; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델의 컨텍스트를 %s 토큰으로 적었습니다." model (tokens max_context))
        ~en:(Printf.sprintf "Wrote down %s tokens for %s." (tokens max_context) model)
  | Forget_model { model; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델 설명을 지웠습니다." model)
        ~en:(Printf.sprintf "Removed what was written down for %s." model)

let saved settings : Models_edit.t -> Say.t = function
  | Set change -> setting settings change
  | Add_step { owner; call } -> step_added owner call.spec
  | Change_step { at; call } -> step_changed settings at call.spec
  | Drop_values at -> values_dropped settings at
  | Move_step { at; by } -> step_moved settings at by
  | Remove_step at -> step_removed at
  | New_order { name; _ } -> order_made settings name
  | Limit_order { order; tokens = None } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서의 컨텍스트가 전체 상한을 따릅니다." order)
        ~en:(Printf.sprintf "“%s” now follows the limit for all orders." order)
  | Limit_order { order; tokens = Some count } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서의 컨텍스트를 %s 토큰까지로 정했습니다." order (tokens count))
        ~en:(Printf.sprintf "Set the context of “%s” to %s tokens." order (tokens count))
  | Remove_order { order; _ } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서를 지웠습니다." order)
        ~en:(Printf.sprintf "Removed “%s”." order)
  | Put_keepers { keepers; order } -> keepers_moved settings keepers order
  | For_everybody order -> (
      match List.length (Models_rows.go_by_default settings) with
      | 0 ->
          Say.make
            ~ko:(Printf.sprintf "모든 Keeper가 「%s」 순서를 씁니다." order)
            ~en:(Printf.sprintf "Every Keeper now uses “%s”." order)
      | count ->
          let what = Models_reach.jobs count in
          Say.make
            ~ko:(Printf.sprintf "모든 Keeper와 %s가 「%s」 순서를 씁니다." what.ko order)
            ~en:(Printf.sprintf "Every Keeper and %s now use “%s”." what.en order))
  | Replace_model { model; with_; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델을 %s 모델로 모두 바꿨습니다." model with_.model)
        ~en:(Printf.sprintf "Replaced %s with %s everywhere." model with_.model)
  | Move_account { service; account; by } -> account_moved settings ~service ~account by
  | Keep_aside { account; _ } ->
      let label = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정은 이름을 적은 순서에서만 씁니다." label)
        ~en:(Printf.sprintf "“%s” now answers only steps that name it." label)
  | Put_in_order { service; account } ->
      let label = Models_words.account settings account in
      let service = Models_words.service settings service in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정을 %s 순서에 넣었습니다." label service)
        ~en:(Printf.sprintf "Put “%s” in the %s order." label service)
  | Start_from { service; start = First } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 서비스는 1번 계정부터 부릅니다.")
        ~en:(service ^ " is now called from account 1.")
  | Start_from { service; start = By_keeper } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 계정을 Keeper마다 나눠서 씁니다.")
        ~en:(Printf.sprintf "Each Keeper now starts at its own %s account." service)
  | Leave_default { job; without } ->
      let who = owner (In_job job) in
      let taken =
        Say.make
          ~ko:(who.ko ^ "에 모델을 따로 정했습니다. 기본 순서의 모델을 가져왔습니다.")
          ~en:(who.en ^ " now has models of its own, those of the default order.")
      in
      let unable =
        match List.map snd without with
        | [] -> []
        | _ :: _ as models ->
            let models = String.concat ", " models in
            [
              Say.make
                ~ko:(Printf.sprintf "이 일을 할 수 없는 모델은 뺐습니다: %s." models)
                ~en:(Printf.sprintf "Left out what cannot do this job: %s." models);
            ]
      in
      let values =
        match Models_edit.left_out settings ~job ~without with
        | [] -> []
        | _ :: _ as values ->
            let values = Models_words.values values in
            [
              Say.make
                ~ko:(Printf.sprintf "이 작업이 받지 않는 값은 뺐습니다: %s." values)
                ~en:(Printf.sprintf "Left out what this job does not take: %s." values);
            ]
      in
      Say.concat ~sep:" " ((taken :: unable) @ values)
  | Follow_default job ->
      let job = owner (In_job job) in
      Say.make
        ~ko:(job.ko ^ "은 이제 기본 순서를 따릅니다.")
        ~en:(job.en ^ " now follows the default order.")

let connected label =
  Say.make ~ko:(label ^ " 계정을 연결했습니다.") ~en:(Printf.sprintf "Connected %s." label)
