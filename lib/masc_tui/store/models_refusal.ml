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
  | Nobody_answers { place = { step = Some _; _ } } ->
      Say.make ~ko:"켜진 계정이 없습니다." ~en:"No account is on."
  | Nobody_answers { place = { step = None; owner = None } } ->
      Say.make ~ko:"부를 수 있는 모델이 하나도 안 남습니다."
        ~en:"This would leave no model that can be called."
  | Nobody_answers { place = { step = None; owner = Some owner } } ->
      let owner = Models_words.owner owner in
      Say.make
        ~ko:(owner.ko ^ "에 부를 수 있는 모델이 하나도 안 남습니다.")
        ~en:(Printf.sprintf "This would leave %s without a model that can be called." owner.en)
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
  | Model_in_use { model; orders; _ } ->
      let places =
        Say.concat ~sep:", "
          (List.map (fun name -> Models_words.owner (In_order name)) orders)
      in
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
  | Nobody_answers { place = { step = Some _; _ } as place } ->
      Some place
  | Nobody_answers { place = { step = None; _ } }
  | Accounts_undecided _ | Order_in_use _ | Order_exists _ | Order_absent _ | Model_in_use _
  | Differs_only_in_case _ | Invalid _ ->
      None

let obstacle settings : Models_edit.obstacle -> Say.t = function
  | Order_missing order -> refusal settings (Order_absent { order })
  | Order_taken order -> refusal settings (Order_exists { order })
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
