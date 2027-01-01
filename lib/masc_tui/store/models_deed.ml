open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

let say = Say.make
let tokens = Models_words.tokens
let owner = Models_words.owner

(* An image seat has one step, so it goes without a number. *)
let step settings (at : Models_edit.at) =
  Models_words.step_of at.owner (Models_edit.number settings at - 1)

let step_changed settings (at : Models_edit.at) (spec : spec) =
  let where = step settings at and model = Models_words.model spec in
  match at.owner with
  | In_seat _ ->
      say
        ~ko:(Printf.sprintf "%s의 모델을 %s 모델로 정한 것" where.ko model.ko)
        ~en:(Printf.sprintf "giving %s %s" where.en model.en)
  | In_order _ | In_job _ ->
      say
        ~ko:(Printf.sprintf "%s을 %s 모델로 저장한 것" where.ko model.ko)
        ~en:(Printf.sprintf "saving %s as %s" where.en model.en)

let step_moved settings (at : Models_edit.at) by =
  let where = owner at.owner and model = Models_words.model at.was in
  let place = Models_edit.target (Models_edit.number settings at) by in
  say
    ~ko:(Printf.sprintf "%s에서 %s 모델을 %d번으로 옮긴 것" where.ko model.ko place)
    ~en:(Printf.sprintf "moving %s to number %d in %s" model.en place where.en)

let account_moved settings ~service ~account by =
  let label = Models_words.account settings account in
  let named = Models_words.service settings service in
  match Models_edit.account_number settings ~service ~account with
  | None ->
      say
        ~ko:(Printf.sprintf "%s 계정 순서를 바꾼 것" named)
        ~en:(Printf.sprintf "changing the order of the %s accounts" named)
  | Some number ->
      let place = Models_edit.target number by in
      say
        ~ko:(Printf.sprintf "%s 제공자에서 「%s」 계정을 %d번으로 옮긴 것" named label place)
        ~en:(Printf.sprintf "moving “%s” to number %d in %s" label place named)

let setting settings = function
  | Rename_order { order; name } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서의 이름을 바꾼 것" order)
        ~en:(Printf.sprintf "renaming “%s” to “%s”" order name)
  | Set_default { order } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서를 기본 순서로 지정한 것" order)
        ~en:(Printf.sprintf "making “%s” the default order" order)
  | Set_spare { order = Some order } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서를 예비 순서로 지정한 것" order)
        ~en:(Printf.sprintf "making “%s” the spare order" order)
  | Set_spare { order = None } ->
      say ~ko:"예비 순서를 해제한 것" ~en:"clearing the spare order"
  | Set_takes_spare { order; takes_spare = true } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서를 예비 순서로 넘어가게 한 것" order)
        ~en:(Printf.sprintf "letting “%s” go on to the spare order" order)
  | Set_takes_spare { order; takes_spare = false } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서를 예비 순서로 넘어가지 않게 한 것" order)
        ~en:(Printf.sprintf "keeping “%s” off the spare order" order)
  | Set_context_cap { tokens = None } ->
      say ~ko:"기본 컨텍스트 상한을 없앤 것"
        ~en:"removing the default context limit"
  | Set_context_cap { tokens = Some count } ->
      say
        ~ko:(Printf.sprintf "기본 컨텍스트 상한을 %s 토큰으로 정한 것" (tokens count))
        ~en:(Printf.sprintf "setting the default context limit to %s tokens" (tokens count))
  | Enable_account { account; enabled } ->
      let label = Models_words.account settings account in
      if enabled then
        say ~ko:(Printf.sprintf "「%s」 계정을 켠 것" label)
          ~en:(Printf.sprintf "turning on “%s”" label)
      else
        say ~ko:(Printf.sprintf "「%s」 계정을 끈 것" label)
          ~en:(Printf.sprintf "turning off “%s”" label)
  | Label_account { account; label } ->
      let before = Models_words.account settings account in
      say
        ~ko:(Printf.sprintf "「%s」 계정의 이름을 바꾼 것" before)
        ~en:(Printf.sprintf "renaming “%s” to “%s”" before label)
  | Limit_account { account; max_concurrent = Some calls } ->
      let label = Models_words.account settings account in
      say
        ~ko:(Printf.sprintf "「%s」 계정의 동시 호출 제한을 %d개로 설정한 것" label calls)
        ~en:(Printf.sprintf "setting the concurrency limit for “%s” to %d" label calls)
  | Limit_account { account; max_concurrent = None } ->
      let label = Models_words.account settings account in
      say
        ~ko:(Printf.sprintf "「%s」 계정의 동시 호출 제한을 해제한 것" label)
        ~en:(Printf.sprintf "removing the concurrency limit for “%s”" label)
  | Disconnect_account { account; with_steps = _ } ->
      let label = Models_words.account settings account in
      say
        ~ko:(Printf.sprintf "「%s」 계정의 연결을 끊은 것" label)
        ~en:(Printf.sprintf "disconnecting “%s”" label)
  | Enable_job { job; enabled } ->
      let job = owner (In_job job) in
      if enabled then say ~ko:(job.ko ^ "을 켠 것") ~en:("turning on " ^ job.en)
      else say ~ko:(job.ko ^ "을 끈 것") ~en:("turning off " ^ job.en)
  | Limit_job { job; max_output_tokens = Some count } ->
      let job = owner (In_job job) and count = tokens count in
      say
        ~ko:(Printf.sprintf "%s의 최대 출력 길이를 %s 토큰으로 설정한 것" job.ko count)
        ~en:(Printf.sprintf "setting the max output length of %s to %s tokens" job.en count)
  | Limit_job { job; max_output_tokens = None } ->
      let job = owner (In_job job) in
      say
        ~ko:(job.ko ^ "의 출력 길이 제한을 모델 기본값으로 둔 것")
        ~en:("resetting the max output length of " ^ job.en ^ " to the model default")
  | Describe_model { model; max_context; _ } ->
      say
        ~ko:(Printf.sprintf "%s 모델의 컨텍스트 크기를 %s 토큰으로 설정한 것" model (tokens max_context))
        ~en:(Printf.sprintf "setting the context size of %s to %s tokens" model (tokens max_context))
  | Forget_model { model; _ } ->
      say
        ~ko:(Printf.sprintf "%s 모델 설명을 삭제한 것" model)
        ~en:("deleting custom model metadata for " ^ model)

let everybody_moved settings order =
  match List.length (Models_rows.go_by_default settings) with
  | 0 ->
      say
        ~ko:(Printf.sprintf "모든 Keeper를 「%s」 순서로 옮긴 것" order)
        ~en:(Printf.sprintf "moving every Keeper to “%s”" order)
  | count ->
      let what = Models_reach.jobs count in
      say
        ~ko:(Printf.sprintf "모든 Keeper와 %s를 「%s」 순서로 옮긴 것" what.ko order)
        ~en:(Printf.sprintf "moving every Keeper and %s to “%s”" what.en order)

let of_edit settings : Models_edit.t -> Say.t = function
  | Set change -> setting settings change
  | Add_step { owner = which; call } ->
      let where = owner which and model = Models_words.model call.spec in
      say
        ~ko:(Printf.sprintf "%s에 %s 모델을 더한 것" where.ko model.ko)
        ~en:(Printf.sprintf "adding %s to %s" model.en where.en)
  | Change_step { at; call } -> step_changed settings at call.spec
  | Drop_values at ->
      let where = step settings at in
      say
        ~ko:(where.ko ^ "에서 추가 요청 옵션을 제거한 것")
        ~en:("removing request options from " ^ where.en)
  | Move_step { at; by } -> step_moved settings at by
  | Remove_step at ->
      let where = owner at.owner and model = Models_words.model at.was in
      say
        ~ko:(Printf.sprintf "%s에서 %s 모델을 제거한 것" where.ko model.ko)
        ~en:(Printf.sprintf "removing %s from %s" model.en where.en)
  | New_order { name; for_everybody = true; _ } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서를 만들고 모든 Keeper를 옮긴 것" name)
        ~en:(Printf.sprintf "creating “%s” and moving every Keeper to it" name)
  | New_order { name; for_everybody = false; _ } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서를 만든 것" name)
        ~en:(Printf.sprintf "creating “%s”" name)
  | Limit_order { order; tokens = None } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서의 컨텍스트를 기본 상한으로 둔 것" order)
        ~en:(Printf.sprintf "resetting “%s” to the default context limit" order)
  | Limit_order { order; tokens = Some count } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서의 컨텍스트를 %s 토큰으로 설정한 것" order (tokens count))
        ~en:(Printf.sprintf "setting the context of “%s” to %s tokens" order (tokens count))
  | Remove_order { order; _ } ->
      say
        ~ko:(Printf.sprintf "「%s」 순서를 삭제한 것" order)
        ~en:(Printf.sprintf "deleting “%s”" order)
  | Remove_orders orders ->
      let count = List.length orders in
      say
        ~ko:(Printf.sprintf "사용하는 Keeper가 없는 순서 %d개를 삭제한 것" count)
        ~en:
          (if count = 1 then "deleting 1 unused order"
           else Printf.sprintf "deleting %d unused orders" count)
  | Put_keepers { keepers; order } ->
      let who = Models_reach.moved_keepers keepers in
      say
        ~ko:(Printf.sprintf "%s 「%s」 순서로 옮긴 것" who.ko order)
        ~en:(Printf.sprintf "moving %s to “%s”" who.en order)
  | For_everybody order -> everybody_moved settings order
  | Replace_model { model; with_; _ } ->
      say
        ~ko:(Printf.sprintf "%s 모델을 %s 모델로 모두 바꾼 것" model with_.model)
        ~en:(Printf.sprintf "replacing %s with %s everywhere" model with_.model)
  | Move_account { service; account; by } -> account_moved settings ~service ~account by
  | Keep_aside { service; account } ->
      let label = Models_words.account settings account in
      let service = Models_words.service settings service in
      say
        ~ko:(Printf.sprintf "「%s」 계정을 %s 계정 순서에서 제외한 것" label service)
        ~en:(Printf.sprintf "excluding “%s” from the %s account order" label service)
  | Put_in_order { service; account } ->
      let label = Models_words.account settings account in
      let service = Models_words.service settings service in
      say
        ~ko:(Printf.sprintf "「%s」 계정을 %s 계정 순서에 포함한 것" label service)
        ~en:(Printf.sprintf "including “%s” in the %s account order" label service)
  | Start_from { service; start = First } ->
      let service = Models_words.service settings service in
      say
        ~ko:(service ^ " 제공자를 1번 계정부터 호출하게 설정한 것")
        ~en:(Printf.sprintf "setting %s to start from account 1" service)
  | Start_from { service; start = By_keeper } ->
      let service = Models_words.service settings service in
      say
        ~ko:(service ^ " 계정을 Keeper별로 분산 배정하게 설정한 것")
        ~en:(Printf.sprintf "distributing Keepers across %s accounts" service)
  | Leave_default { job; without = _ } ->
      let job = owner (In_job job) in
      say
        ~ko:(job.ko ^ "에 모델을 따로 지정한 것")
        ~en:(Printf.sprintf "assigning custom models to %s" job.en)
  | Follow_default job ->
      let job = owner (In_job job) in
      say
        ~ko:(job.ko ^ "이 기본 순서를 따르게 한 것")
        ~en:(Printf.sprintf "having %s follow the default order" job.en)

let connected label =
  say ~ko:(label ^ " 계정을 연결한 것") ~en:("connecting " ^ label)
