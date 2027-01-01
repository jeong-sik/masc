open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

let quoted name = "「" ^ name ^ "」"

let tokens = Models_words.tokens
let owner = Models_words.owner

let number = Models_edit.number

let step_moved settings (at : Models_edit.at) (by : Models_edit.direction) =
  let where = owner at.owner and model = Models_words.model at.was in
  let place = Models_edit.target (number settings at) by in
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
      let number = number settings at and was = Models_words.model at.was in
      if was = model then
        Say.make
          ~ko:(Printf.sprintf "%s의 %d번을 %s 모델로 저장했습니다." where.ko number model.ko)
          ~en:(Printf.sprintf "Saved number %d of %s as %s." number where.en model.en)
      else
        Say.make
          ~ko:
            (Printf.sprintf "%s의 %d번을 바꿨습니다. %s → %s." where.ko number was.ko model.ko)
          ~en:(Printf.sprintf "Changed number %d of %s: %s → %s." number where.en was.en model.en)

let values_dropped settings (at : Models_edit.at) =
  let where = owner at.owner in
  match at.owner with
  | In_seat _ ->
      Say.make
        ~ko:(where.ko ^ "에서 추가 요청 옵션을 제거했습니다.")
        ~en:(where.en ^ " no longer sends extra request options.")
  | In_order _ | In_job _ ->
      let number = number settings at in
      Say.make
        ~ko:(Printf.sprintf "%s의 %d번에서 추가 요청 옵션을 제거했습니다." where.ko number)
        ~en:
          (Printf.sprintf "Removed extra request options from step %d of %s." number where.en)

let step_added which (spec : spec) =
  let where = owner which and model = Models_words.model spec in
  Say.make
    ~ko:(Printf.sprintf "%s에 %s 모델을 추가했습니다." where.ko model.ko)
    ~en:(Printf.sprintf "Added %s to %s." model.en where.en)

let step_removed (at : Models_edit.at) =
  let where = owner at.owner and model = Models_words.model at.was in
  match at.owner with
  | In_seat which ->
      let name = (Models_words.seat which).name in
      Say.make
        ~ko:(Printf.sprintf "%s 모델을 비웠습니다." (quoted name.ko))
        ~en:(Printf.sprintf "Cleared the model for %s." where.en)
  | In_order _ | In_job _ ->
      Say.make
        ~ko:(Printf.sprintf "%s에서 %s 모델을 제거했습니다." where.ko model.ko)
        ~en:(Printf.sprintf "Removed %s from %s." model.en where.en)

let order_made name =
  Say.make
    ~ko:(Printf.sprintf "「%s」 순서를 만들었습니다." name)
    ~en:(Printf.sprintf "Made “%s”." name)

let keepers_moved settings keepers order =
  let who = Models_reach.moved_keepers keepers in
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

let account_moved settings ~service ~account by =
  let label = Models_words.account settings account in
  let named = Models_words.service settings service in
  match Models_edit.account_number settings ~service ~account with
  | None ->
      Say.make
        ~ko:(Printf.sprintf "%s 계정 순서를 바꿨습니다." named)
        ~en:(Printf.sprintf "Changed the order of the %s accounts." named)
  | Some number ->
      let place = Models_edit.target number by in
      Say.make
        ~ko:(Printf.sprintf "%s 제공자에서 「%s」 계정을 %d번으로 옮겼습니다." named label place)
        ~en:(Printf.sprintf "Moved “%s” to number %d in %s." label place named)

(* What is left to do in the patches that have the order written in them: a change of the
   order does not reach them. *)
let and_in_patches settings order says ~ko ~en =
  match Models_rows.patches_naming settings order with
  | [] -> says
  | first :: rest ->
      let patches = Models_words.some_patches first rest in
      Say.concat ~sep:" " [ says; Say.make ~ko:(ko patches.ko) ~en:(en patches.en) ]

let setting settings = function
  | Rename_order { order; name } ->
      Say.make
        ~ko:(Printf.sprintf "순서 이름을 바꿨습니다. 새 이름은 「%s」입니다." name)
        ~en:(Printf.sprintf "Renamed the order to “%s”." name)
      |> and_in_patches settings order
           ~ko:(Printf.sprintf "%s에서도 이름을 바꾸세요.")
           ~en:(Printf.sprintf "Change the name in %s too.")
  | Set_default { order } -> (
      let following = List.filter (fun (k : keeper) -> k.follows_default) settings.keepers in
      match
        Models_reach.users ~walkers:(List.length following)
          ~followers:(List.length (Models_rows.go_by_default settings))
      with
      | None ->
          Say.make
            ~ko:(Printf.sprintf "따로 정하지 않은 Keeper는 이제 「%s」 순서를 사용합니다." order)
            ~en:(Printf.sprintf "“%s” is now the default order." order)
      | Some who ->
          Say.make
            ~ko:(Printf.sprintf "%s 이제 「%s」 순서를 사용합니다." who.ko order)
            ~en:(Printf.sprintf "“%s” is now the default order, for %s." order who.en))
  | Set_spare { order = Some order } ->
      Say.make
        ~ko:(Printf.sprintf "한 순서의 모델이 모두 실패하면 「%s」 순서로 넘어갑니다." order)
        ~en:(Printf.sprintf "When every model in an order fails, “%s” is used as fallback." order)
  | Set_spare { order = None } ->
      Say.make ~ko:"예비 순서를 해제했습니다." ~en:"Cleared the spare order."
  | Set_takes_spare { order; takes_spare = true } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서의 모델이 모두 실패하면 예비 순서로 넘어갑니다." order)
        ~en:(Printf.sprintf "When every model in “%s” fails, the spare order is used." order)
  | Set_takes_spare { order; takes_spare = false } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서는 모델이 모두 실패해도 예비 순서로 넘어가지 않습니다." order)
        ~en:(Printf.sprintf "“%s” does not go on to the spare order, even when every model fails." order)
  | Set_context_cap { tokens = None } ->
      Say.make
        ~ko:
          "기본 컨텍스트 상한을 해제했습니다. 별도 상한이 없는 순서와 내부 작업은 각 모델의 최대 \
           컨텍스트를 사용합니다."
        ~en:
          "Removed the default context limit. Internal jobs and orders without their own limit \
           use each model's full context."
  | Set_context_cap { tokens = Some count } ->
      Say.make
        ~ko:(Printf.sprintf "기본 컨텍스트 상한을 %s 토큰으로 설정했습니다." (tokens count))
        ~en:(Printf.sprintf "Set the default context limit to %s tokens." (tokens count))
  | Enable_account { account; enabled } ->
      let label = Models_words.account settings account in
      if enabled then
        Say.make ~ko:(Printf.sprintf "「%s」 계정을 켰습니다." label)
          ~en:(Printf.sprintf "Enabled “%s”." label)
      else
        Say.make ~ko:(Printf.sprintf "「%s」 계정을 껐습니다." label)
          ~en:(Printf.sprintf "Disabled “%s”." label)
  | Label_account { label; _ } ->
      Say.make
        ~ko:(Printf.sprintf "계정 이름을 바꿨습니다. 새 이름은 「%s」입니다." label)
        ~en:(Printf.sprintf "Renamed the account to “%s”." label)
  | Limit_account { account; max_concurrent = Some calls } ->
      let label = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정의 동시 호출 제한을 %d개로 설정했습니다." label calls)
        ~en:(Printf.sprintf "Set concurrency limit for “%s” to %d." label calls)
  | Limit_account { account; max_concurrent = None } ->
      let label = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정의 동시 호출 제한을 해제했습니다." label)
        ~en:(Printf.sprintf "Removed concurrency limit for “%s”." label)
  | Disconnect_account { account; with_steps } ->
      Models_disconnected.says settings ~account ~with_steps
  | Enable_job { job; enabled } ->
      let job = owner (In_job job) in
      if enabled then
        Say.make ~ko:(job.ko ^ "을 켰습니다.") ~en:(Printf.sprintf "Enabled %s." job.en)
      else
        Say.make ~ko:(job.ko ^ "을 껐습니다.") ~en:(Printf.sprintf "Disabled %s." job.en)
  | Limit_job { job; max_output_tokens = Some count } ->
      let job = owner (In_job job) and count = tokens count in
      Say.make
        ~ko:(Printf.sprintf "%s의 최대 출력 길이를 %s 토큰으로 설정했습니다." job.ko count)
        ~en:(Printf.sprintf "Set max output length for %s to %s tokens." job.en count)
  | Limit_job { job; max_output_tokens = None } ->
      let job = owner (In_job job) in
      Say.make
        ~ko:(job.ko ^ "의 출력 길이 제한을 모델 기본값으로 되돌렸습니다.")
        ~en:(Printf.sprintf "Reset max output length for %s to model default." job.en)
  | Describe_model { model; max_context; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델의 컨텍스트 크기를 %s 토큰으로 설정했습니다." model (tokens max_context))
        ~en:(Printf.sprintf "Set context size for %s to %s tokens." model (tokens max_context))
  | Forget_model { model; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델 설명을 삭제했습니다." model)
        ~en:(Printf.sprintf "Deleted custom metadata for %s." model)

(* What was written down of a model along with the step. *)
let with_its_size (describe : Models_edit.description option) says =
  match describe with
  | None -> says
  | Some { max_context; _ } ->
      let size = tokens max_context in
      Say.concat ~sep:" "
        [
          says;
          Say.make
            ~ko:(Printf.sprintf "이 모델의 컨텍스트 크기는 %s 토큰입니다." size)
            ~en:(Printf.sprintf "The context size of the model is %s tokens." size);
        ]

let sizes_of (calls : Models_edit.call list) =
  List.filter_map
    (fun ({ spec; describe } : Models_edit.call) ->
      Option.map
        (fun ({ max_context; _ } : Models_edit.description) ->
          let size = tokens max_context in
          Say.make
            ~ko:(Printf.sprintf "%s 모델의 컨텍스트 크기는 %s 토큰입니다." spec.model size)
            ~en:(Printf.sprintf "The context size of %s is %s tokens." spec.model size))
        describe)
    calls

let everybody_on settings order =
  let all =
    match List.length (Models_rows.go_by_default settings) with
    | 0 ->
        Say.make
          ~ko:(Printf.sprintf "모든 Keeper가 「%s」 순서를 사용합니다." order)
          ~en:(Printf.sprintf "Every Keeper now uses “%s”." order)
    | count ->
        let what = Models_reach.jobs count in
        Say.make
          ~ko:(Printf.sprintf "모든 Keeper와 %s가 「%s」 순서를 사용합니다." what.ko order)
          ~en:(Printf.sprintf "Every Keeper and %s now use “%s”." what.en order)
  in
  all :: Models_reach.released Did settings

let saved settings : Models_edit.t -> Say.t = function
  | Set change -> setting settings change
  | Add_step { owner; call } -> with_its_size call.describe (step_added owner call.spec)
  | Change_step { at; call } -> with_its_size call.describe (step_changed settings at call.spec)
  | Drop_values at -> values_dropped settings at
  | Move_step { at; by } -> step_moved settings at by
  | Remove_step at -> step_removed at
  | New_order { name; first; next; limit; for_everybody } ->
      let made =
        match limit with
        | None -> order_made name
        | Some count ->
            Say.make
              ~ko:
                (Printf.sprintf "「%s」 순서를 만들고 컨텍스트를 %s 토큰까지로 정했습니다." name
                   (tokens count))
              ~en:
                (Printf.sprintf "Made “%s” and set its context to %s tokens." name
                   (tokens count))
      in
      let who = if for_everybody then everybody_on settings name else [] in
      Say.concat ~sep:" " ((made :: sizes_of (first :: next)) @ who)
  | Limit_order { order; tokens = None } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서의 컨텍스트가 기본 상한을 따릅니다." order)
        ~en:(Printf.sprintf "“%s” now goes by the default context limit." order)
  | Limit_order { order; tokens = Some count } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서의 컨텍스트를 %s 토큰까지로 정했습니다." order (tokens count))
        ~en:(Printf.sprintf "Set the context of “%s” to %s tokens." order (tokens count))
  | Remove_order { order; _ } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서를 삭제했습니다." order)
        ~en:(Printf.sprintf "Deleted “%s”." order)
      |> and_in_patches settings order
           ~ko:(Printf.sprintf "%s에서 다른 순서를 고르세요.")
           ~en:(Printf.sprintf "Choose another order in %s.")
  | Remove_orders orders ->
      let count = List.length orders in
      Say.make
        ~ko:(Printf.sprintf "사용하는 Keeper가 없는 순서 %d개를 삭제했습니다." count)
        ~en:
          (if count = 1 then "Deleted 1 unused order."
           else Printf.sprintf "Deleted %d unused orders." count)
  | Put_keepers { keepers; order } -> keepers_moved settings keepers order
  | For_everybody order -> Say.concat ~sep:" " (everybody_on settings order)
  | Replace_model { model; with_; describe; _ } ->
      with_its_size describe
        (Say.make
           ~ko:(Printf.sprintf "%s 모델을 %s 모델로 모두 바꿨습니다." model with_.model)
           ~en:(Printf.sprintf "Replaced %s with %s everywhere." model with_.model))
  | Move_account { service; account; by } -> account_moved settings ~service ~account by
  | Keep_aside { service; account } ->
      let label = Models_words.account settings account in
      let service = Models_words.service settings service in
      Say.concat ~sep:" "
        [
          Say.make
            ~ko:(Printf.sprintf "「%s」 계정을 %s 계정 순서에서 제외했습니다." label service)
            ~en:(Printf.sprintf "Excluded “%s” from the %s account order." label service);
          Models_words.only_where_chosen;
        ]
  | Put_in_order { service; account } ->
      let label = Models_words.account settings account in
      let service = Models_words.service settings service in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정을 %s 계정 순서에 포함했습니다." label service)
        ~en:(Printf.sprintf "Included “%s” in the %s account order." label service)
  | Start_from { service; start = First } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 제공자는 1번 계정부터 호출합니다.")
        ~en:(service ^ " now starts from account 1.")
  | Start_from { service; start = By_keeper } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 계정을 Keeper별로 분산 배정합니다.")
        ~en:(Printf.sprintf "Keepers are now distributed across %s accounts." service)
  | Leave_default { job; without } ->
      let who = owner (In_job job) in
      let taken =
        Say.make
          ~ko:(who.ko ^ "에 모델을 따로 지정했습니다. 기본 순서의 모델을 가져왔습니다.")
          ~en:(who.en ^ " now uses custom models initialized from the default order.")
      in
      let unable =
        match List.map snd without with
        | [] -> []
        | _ :: _ as models ->
            let models = String.concat ", " models in
            [
              Say.make
                ~ko:(Printf.sprintf "이 작업에 사용할 수 없는 모델은 제외했습니다: %s." models)
                ~en:(Printf.sprintf "Excluded models unsupported for this job: %s." models);
            ]
      in
      let values =
        match Models_edit.left_out settings ~job ~without with
        | [] -> []
        | _ :: _ as values ->
            let values = Models_words.values values in
            [
              Say.make
                ~ko:(Printf.sprintf "이 작업이 지원하지 않는 옵션은 제외했습니다: %s." values)
                ~en:(Printf.sprintf "Excluded options unsupported for this job: %s." values);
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
