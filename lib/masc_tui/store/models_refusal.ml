open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Wire_models_answer

let tokens = Models_words.tokens

let efforts_taken = function
  | [] ->
      Say.make ~ko:"이 모델은 강도를 받지 않습니다." ~en:"This model takes no effort."
  | takes ->
      let list = String.concat ", " (List.map effort_token takes) in
      Say.make
        ~ko:(Printf.sprintf "이 모델이 받는 강도는 %s 입니다." list)
        ~en:(Printf.sprintf "This model takes %s." list)

let users ~keepers ~default ~spare ~fusion_seats =
  Say.concat ~sep:", "
    (List.concat
       [
         (match keepers with
          | [] -> []
          | _ :: _ ->
              let who = Models_reach.keepers (List.length keepers) in
              [ Say.make ~ko:who.ko ~en:("by " ^ who.en) ]);
         (if default then [ Say.make ~ko:"따로 정하지 않은 Keeper" ~en:"as the default" ]
          else []);
         (if spare then [ Say.make ~ko:"예비" ~en:"as the spare" ] else []);
         (match fusion_seats with
          | [] -> []
          | _ :: _ ->
              let seats = "Fusion " ^ String.concat ", " fusion_seats in
              [ Say.make ~ko:seats ~en:("by " ^ seats) ]);
       ])

(* An account as the screen calls it, with its service. *)
let account settings name =
  match Models_words.account_named settings name with
  | Some (service, account) ->
      Say.make
        ~ko:(Printf.sprintf "%s 「%s」" service.label account.label)
        ~en:(Printf.sprintf "the %s account “%s”" service.label account.label)
  | None ->
      Say.make
        ~ko:(Printf.sprintf "「%s」" name)
        ~en:(Printf.sprintf "the account “%s”" name)

let refusal settings = function
  | Unknown_service { service; _ } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 서비스에 연결한 계정이 없습니다.")
        ~en:(Printf.sprintf "No account is connected to %s." service)
  | Unknown_window { model; _ } ->
      Say.make
        ~ko:(model ^ " 모델의 컨텍스트 크기를 적어 주세요.")
        ~en:(Printf.sprintf "Say how large the context of %s is." model)
  | Effort_not_taken { takes; _ } -> efforts_taken takes
  | Window_too_small { window; floor; _ } ->
      Say.make
        ~ko:
          (Printf.sprintf "컨텍스트가 %s 토큰뿐입니다. %s 토큰보다 크게 해 주세요."
             (tokens window) (tokens floor))
        ~en:
          (Printf.sprintf "The context is only %s tokens. Make it larger than %s."
             (tokens window) (tokens floor))
  | Request_refused { detail; _ } -> Say.literal detail
  | Nobody_answers
      { place = { step = Some _; _ } | { step = None; owner = Some (In_seat _) } } ->
      Say.make ~ko:"켜진 계정이 없습니다." ~en:"No account is on."
  | Nobody_answers { place = { step = None; owner = None } } ->
      Say.make ~ko:"부를 수 있는 모델이 하나도 안 남습니다."
        ~en:"This would leave no model that can be called."
  | Nobody_answers { place = { step = None; owner = Some ((In_order _ | In_job _) as owner) } }
    ->
      let owner = Models_words.owner owner in
      Say.make
        ~ko:(owner.ko ^ "에 부를 수 있는 모델이 하나도 안 남습니다.")
        ~en:(Printf.sprintf "This would leave %s without a model that can be called." owner.en)
  | Count_missing { account = name } ->
      let account = account settings name in
      Say.make
        ~ko:(account.ko ^ " 계정의 「한 번에 부르는 수」를 먼저 정해 주세요.")
        ~en:(Printf.sprintf "Set “Calls at once” of %s first." account.en)
  | Deadline_missing { account = name } ->
      let account = account settings name in
      Say.make
        ~ko:
          (Printf.sprintf
             "내부 작업은 %s 계정의 답을 언제까지 기다릴지 알아야 합니다. Ctrl+E로 설정 파일을 열어 \
              [providers.%s] 아래에 exact-body-timeout-s 값을 적어 주세요."
             account.ko name)
        ~en:
          (Printf.sprintf
             "An internal job has to know how long to wait for %s. Press Ctrl+E and set \
              exact-body-timeout-s under [providers.%s]."
             account.en name)
  | Limit_missing { job } ->
      let job = Models_words.owner (In_job job) in
      Say.make
        ~ko:(job.ko ^ "은 답 길이를 정해야 돌아갑니다.")
        ~en:(job.en ^ " runs only with a limit on its answers.")
  | Answer_form_unstated { model; _ } ->
      Say.make
        ~ko:
          (model
          ^ " 모델이 정해진 형식으로 답하는지 알 수 없어 내부 작업에는 쓸 수 없습니다. 다른 모델을 \
             고르세요.")
        ~en:
          (Printf.sprintf
             "Nothing says whether %s answers in a set form, so an internal job cannot use it. \
              Choose another model."
             model)
  | Service_does_no_jobs { service; _ } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 모델은 내부 작업에 쓸 수 없습니다. 순서에는 쓸 수 있습니다.")
        ~en:(Printf.sprintf "Internal jobs cannot use the models of %s. Orders can." service)
  | Cannot_judge { model; _ } ->
      Say.make
        ~ko:(model ^ " 모델은 이 일을 할 수 없습니다. 다른 모델을 고르세요.")
        ~en:(model ^ " cannot do this job. Choose another model.")
  | Reads_no_images { model; _ } ->
      Say.make
        ~ko:(model ^ " 모델은 그림을 읽는다고 확인되지 않았습니다. 다른 모델을 고르세요.")
        ~en:(model ^ " is not known to read images. Choose another model.")
  | Makes_no_images { model; _ } ->
      Say.make
        ~ko:(model ^ " 모델은 그림을 만들지 못합니다. 다른 모델을 고르세요.")
        ~en:(model ^ " does not make images. Choose another model.")
  | Accounts_undecided { service; _ } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 계정 순서를 먼저 정해 주세요.")
        ~en:(Printf.sprintf "Put the %s accounts in order first." service)
  | Order_in_use { order; keepers; default; spare; fusion_seats } ->
      let users = users ~keepers ~default ~spare ~fusion_seats in
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서를 아직 쓰는 곳이 있습니다: %s" order users.ko)
        ~en:(Printf.sprintf "“%s” is still used %s." order users.en)
  | Order_exists { order } ->
      (* An order has it, or something else the settings call by name. *)
      Say.make
        ~ko:(Printf.sprintf "「%s」 이름은 이미 쓰고 있습니다. 다른 이름을 적어 주세요." order)
        ~en:(Printf.sprintf "The name “%s” is already taken. Use another one." order)
  | Order_absent { order } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서가 없습니다." order)
        ~en:(Printf.sprintf "There is no order “%s”." order)
  | Model_in_use { model; orders; jobs; seats; _ } ->
      let places =
        List.concat
          [
            List.map (fun name -> Models_words.owner (In_order name)) orders;
            List.map (fun name -> Models_words.owner (In_job name)) jobs;
            List.map (fun seat -> Models_words.owner (In_seat seat)) seats;
          ]
      in
      let places = Say.concat ~sep:", " places in
      Say.make
        ~ko:(Printf.sprintf "%s 모델을 아직 부르는 곳이 있습니다: %s" model places.ko)
        ~en:(Printf.sprintf "%s is still called by %s." model places.en)
  | Differs_only_in_case { named = Order_name; name; known } ->
      Say.make
        ~ko:
          (Printf.sprintf
             "「%s」 이름은 이미 있는 「%s」 순서와 대소문자만 다릅니다. 다른 이름을 적어 주세요."
             name known)
        ~en:
          (Printf.sprintf
             "“%s” differs from the order “%s” only in upper and lower case. Choose another \
              name."
             name known)
  | Differs_only_in_case { named = Account_name; name; known } ->
      Say.make
        ~ko:
          (Printf.sprintf
             "「%s」 이름은 이미 있는 「%s」 계정과 대소문자만 다릅니다. 다른 이름을 적어 주세요."
             name known)
        ~en:
          (Printf.sprintf
             "“%s” differs from the account “%s” only in upper and lower case. Choose another \
              name."
             name known)
  | Differs_only_in_case { named = Model_name _; name; known } ->
      Say.make
        ~ko:
          (Printf.sprintf
             "「%s」 모델은 이미 쓰는 「%s」 모델과 대소문자만 다릅니다. 한 가지로 적어 주세요." name
             known)
        ~en:
          (Printf.sprintf
             "“%s” differs from “%s” only in upper and lower case. Write the model one way." name
             known)
  | Invalid { message; _ } -> Say.literal message

let place = function
  | Unknown_service { place; _ }
  | Unknown_window { place; _ }
  | Effort_not_taken { place; _ }
  | Window_too_small { place; _ }
  | Request_refused { place; _ }
  | Answer_form_unstated { place; _ }
  | Service_does_no_jobs { place; _ }
  | Cannot_judge { place; _ }
  | Reads_no_images { place; _ }
  | Makes_no_images { place; _ }
  | Nobody_answers
      { place = ({ step = Some _; _ } | { step = None; owner = Some (In_seat _) }) as place } ->
      Some place
  | Nobody_answers { place = { step = None; owner = Some (In_order _ | In_job _) | None } }
  | Count_missing _ | Deadline_missing _ | Limit_missing _ | Accounts_undecided _
  | Order_in_use _ | Order_exists _ | Order_absent _ | Model_in_use _
  | Differs_only_in_case _ | Invalid _ ->
      None

let obstacle settings : Models_edit.obstacle -> Say.t = function
  | Order_missing order -> refusal settings (Order_absent { order })
  | Order_taken order -> refusal settings (Order_exists { order })
  | Job_missing job ->
      let job = Models_words.owner (In_job job) in
      Say.make ~ko:(job.ko ^ "이 없어졌습니다.") ~en:(job.en ^ " is gone.")
  | Step_missing at ->
      let model = Models_words.model at.was in
      Say.make
        ~ko:(model.ko ^ " 모델이 그 사이에 없어졌습니다.")
        ~en:(model.en ^ " is gone.")
  | Service_missing service ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 서비스가 없어졌습니다.")
        ~en:(service ^ " is gone.")
  | Account_missing { account; _ } ->
      let account = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정이 없어졌습니다." account)
        ~en:(Printf.sprintf "“%s” is gone." account)
