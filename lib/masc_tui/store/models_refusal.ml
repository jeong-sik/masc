open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Wire_models_answer

let tokens = Models_words.tokens

let efforts_taken = function
  | [] ->
      Say.make ~ko:"이 모델은 추론 강도 설정을 지원하지 않습니다."
        ~en:"This model does not support reasoning effort."
  | takes ->
      let list = String.concat ", " (List.map effort_token takes) in
      Say.make
        ~ko:(Printf.sprintf "이 모델이 지원하는 추론 강도는 %s입니다." list)
        ~en:(Printf.sprintf "Supported reasoning effort values for this model: %s." list)

let users ~keepers ~default ~spare ~fusion_seats =
  Say.concat ~sep:", "
    (List.concat
       [
         (match keepers with
          | [] -> []
          | _ :: _ ->
              let who = Models_reach.keepers (List.length keepers) in
              [ Say.make ~ko:who.ko ~en:who.en ]);
         (if default then [ Say.make ~ko:"기본 순서" ~en:"default order" ]
          else []);
         (if spare then [ Say.make ~ko:"예비 순서" ~en:"spare order" ] else []);
         (match fusion_seats with
          | [] -> []
          | _ :: _ ->
              let seats = Models_fusion.seats fusion_seats in
              [ Say.make ~ko:seats.ko ~en:seats.en ]);
       ])

let refusal settings = function
  | Unknown_service { service; _ } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 제공자에 연결된 계정이 없습니다.")
        ~en:(Printf.sprintf "No account is connected to %s." service)
  | Unknown_window { model; _ } ->
      Say.make
        ~ko:(model ^ " 모델의 컨텍스트 크기를 입력해 주세요.")
        ~en:(Printf.sprintf "Enter the context size for %s." model)
  | Effort_not_taken { takes; _ } -> efforts_taken takes
  | Window_too_small { window; floor; _ } ->
      Say.make
        ~ko:
          (Printf.sprintf "컨텍스트가 %s 토큰입니다. %s 토큰보다 크게 설정해 주세요."
             (tokens window) (tokens floor))
        ~en:
          (Printf.sprintf "Context size is %s tokens. Set it larger than %s."
             (tokens window) (tokens floor))
  | Request_refused { detail; _ } -> Say.literal detail
  | Nobody_answers
      { place = { step = Some _; _ } | { step = None; owner = Some (In_seat _) } } ->
      Say.make ~ko:"활성화된 계정이 없습니다." ~en:"No account is enabled."
  | Nobody_answers { place = { step = None; owner = None } } ->
      Say.make ~ko:"호출할 수 있는 모델이 하나도 남지 않습니다."
        ~en:"No callable model would remain."
  | Nobody_answers { place = { step = None; owner = Some ((In_order _ | In_job _) as owner) } }
    ->
      let owner = Models_words.owner owner in
      Say.make
        ~ko:
          (owner.ko ^ "에 호출할 수 있는 모델이 하나도 남지 않습니다. 다른 모델을 먼저 추가하세요.")
        ~en:
          (Printf.sprintf
             "No callable model would remain in %s. Add another model first."
             owner.en)
  | Count_missing { account = name } ->
      let account = Models_words.account_of settings name in
      Say.make
        ~ko:(account.ko ^ " 계정의 「동시 호출 제한」을 먼저 설정해 주세요.")
        ~en:(Printf.sprintf "Set the concurrency limit for %s first." account.en)
  | Deadline_missing { account = name } ->
      let account = Models_words.account_of settings name in
      Say.make
        ~ko:
          (Printf.sprintf
             "내부 작업은 %s 계정의 응답 제한 시간이 필요합니다. Ctrl+E로 설정 파일을 열어 \
              [providers.%s] 아래에 exact-body-timeout-s 값을 입력해 주세요."
             account.ko name)
        ~en:
          (Printf.sprintf
             "Internal jobs require a response timeout for %s. Press Ctrl+E and set \
              exact-body-timeout-s under [providers.%s]."
             account.en name)
  | Limit_missing { job } ->
      let job = Models_words.owner (In_job job) in
      Say.make
        ~ko:(job.ko ^ "은 출력 길이를 설정해야 실행됩니다.")
        ~en:(job.en ^ " requires a max output length to run.")
  | Answer_form_unstated { model; _ } ->
      Say.make
        ~ko:
          (model
          ^ " 모델이 정해진 출력 형식을 지원하는지 확인되지 않아 내부 작업에는 사용할 수 없습니다. \
             다른 모델을 선택하세요.")
        ~en:
          (Printf.sprintf
             "Structured output support is unverified for %s, so internal jobs cannot use it. \
              Choose another model."
             model)
  | Service_does_no_jobs { service; _ } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 제공자 모델은 내부 작업에 사용할 수 없습니다. 모델 순서에는 사용할 수 있습니다.")
        ~en:(Printf.sprintf "Models from %s cannot be used for internal jobs. They can be used in model orders." service)
  | Cannot_judge { model; _ } ->
      Say.make
        ~ko:(model ^ " 모델은 이 작업에 사용할 수 없습니다. 다른 모델을 선택하세요.")
        ~en:(model ^ " cannot be used for this job. Choose another model.")
  | Reads_no_images { model; _ } ->
      Say.make
        ~ko:(model ^ " 모델은 이미지 읽기를 지원하는지 확인되지 않았습니다. 다른 모델을 선택하세요.")
        ~en:(model ^ " is not confirmed to support reading images. Choose another model.")
  | Makes_no_images { model; _ } ->
      Say.make
        ~ko:(model ^ " 모델은 이미지 만들기를 지원하는지 확인되지 않았습니다. 다른 모델을 선택하세요.")
        ~en:(model ^ " is not confirmed to support image generation. Choose another model.")
  | Accounts_undecided { service; _ } ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 제공자의 계정 순서를 먼저 정해 주세요.")
        ~en:(Printf.sprintf "Set the account order for %s first." service)
  | Order_in_use { order; keepers; default; spare; fusion_seats } ->
      let users = users ~keepers ~default ~spare ~fusion_seats in
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서를 아직 사용하는 곳이 있습니다: %s" order users.ko)
        ~en:(Printf.sprintf "“%s” is still in use (%s)." order users.en)
  | Order_exists { order } ->
      (* An order has it, or something else the settings call by name. *)
      Say.make
        ~ko:(Printf.sprintf "「%s」 이름은 이미 사용 중입니다. 다른 이름을 입력해 주세요." order)
        ~en:(Printf.sprintf "The name “%s” is already in use. Choose another name." order)
  | Order_absent { order } ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서를 찾을 수 없습니다." order)
        ~en:(Printf.sprintf "Order “%s” does not exist." order)
  | Model_in_use { model; places; _ } ->
      let places = Say.concat ~sep:", " (List.map Models_words.owner (owners places)) in
      Say.make
        ~ko:(Printf.sprintf "%s 모델을 아직 사용하는 곳이 있습니다: %s" model places.ko)
        ~en:(Printf.sprintf "%s is still used by %s." model places.en)
  | Differs_only_in_case { named = Order_name; name; known } ->
      Say.make
        ~ko:
          (Printf.sprintf
             "「%s」 이름은 기존 「%s」 순서와 대소문자만 다릅니다. 다른 이름을 입력해 주세요."
             name known)
        ~en:
          (Printf.sprintf
             "“%s” differs from order “%s” only in letter case. Choose another name."
             name known)
  | Differs_only_in_case { named = Account_name; name; known } ->
      Say.make
        ~ko:
          (Printf.sprintf
             "「%s」 이름은 기존 「%s」 계정과 대소문자만 다릅니다. 다른 이름을 입력해 주세요."
             name known)
        ~en:
          (Printf.sprintf
             "“%s” differs from account “%s” only in letter case. Choose another name."
             name known)
  | Differs_only_in_case { named = Model_name _; name; known } ->
      Say.make
        ~ko:
          (Printf.sprintf
             "「%s」 모델은 기존 「%s」 모델과 대소문자만 다릅니다. 표기를 통일해 주세요." name
             known)
        ~en:
          (Printf.sprintf
             "“%s” differs from “%s” only in letter case. Use one consistent casing." name
             known)
  | Already_connected { account = name } ->
      let account = Models_words.account_of settings name in
      Say.make
        ~ko:(account.ko ^ " 계정으로 이미 연결되어 있습니다.")
        ~en:(Printf.sprintf "Already connected as %s." account.en)
  | Login_not_finished ->
      Say.make ~ko:"로그인이 완료되지 않았습니다. 다시 로그인하세요."
        ~en:"Sign-in did not complete. Sign in again."
  | Not_on_this_computer { missing } ->
      Say.make
        ~ko:(Printf.sprintf "이 컴퓨터에서 찾을 수 없습니다: %s" missing)
        ~en:(Printf.sprintf "Not found on this machine: %s" missing)
  | Not_a_key ->
      Say.make ~ko:"올바른 API 키 형식이 아닙니다. 키만 한 줄로 붙여 넣으세요."
        ~en:"Invalid API key format. Paste only the key on a single line."
  | Key_refused ->
      Say.make ~ko:"제공자가 API 키를 거절했습니다. 올바른 키를 입력하세요."
        ~en:"The provider rejected the API key. Enter a valid key."
  | Not_a_model_server { detail } ->
      Say.make
        ~ko:(Printf.sprintf "모델 서버 응답이 아닙니다: %s" detail)
        ~en:(Printf.sprintf "Server did not respond as a model endpoint: %s" detail)
  | Invalid { message } -> Say.literal message

type remedy = Say_window | Give_key | Drop_step of lone_step | Fill_order of string

let remedy = function
  | Unknown_window _ -> Some Say_window
  | Not_a_key | Key_refused -> Some Give_key
  | Nobody_answers { place = { owner = Some (In_order order); step = Some step } } ->
      Some (Drop_step (In_an_order { order; step }))
  | Nobody_answers { place = { owner = Some (In_job job); step = Some step } } ->
      Some (Drop_step (In_a_job { job; step }))
  | Nobody_answers { place = { owner = Some (In_seat seat); step = _ } } ->
      Some (Drop_step (In_a_seat seat))
  | Nobody_answers { place = { owner = Some (In_order name); step = None } } ->
      Some (Fill_order name)
  | Nobody_answers { place = { owner = Some (In_job _) | None; step = _ } }
  | Unknown_service _ | Effort_not_taken _ | Window_too_small _ | Request_refused _
  | Count_missing _ | Deadline_missing _ | Limit_missing _ | Answer_form_unstated _
  | Service_does_no_jobs _ | Cannot_judge _ | Reads_no_images _ | Makes_no_images _
  | Accounts_undecided _ | Order_in_use _ | Order_exists _ | Order_absent _
  | Model_in_use _ | Differs_only_in_case _ | Already_connected _ | Login_not_finished
  | Not_on_this_computer _ | Not_a_model_server _ | Invalid _ ->
      None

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
  | Differs_only_in_case _ | Already_connected _ | Login_not_finished
  | Not_on_this_computer _ | Not_a_key | Key_refused | Not_a_model_server _ | Invalid _ ->
      None

let obstacle settings : Models_edit.obstacle -> Say.t = function
  | Order_missing order -> refusal settings (Order_absent { order })
  | Order_taken order -> refusal settings (Order_exists { order })
  | Job_missing job ->
      let job = Models_words.owner (In_job job) in
      Say.make ~ko:(job.ko ^ "을 찾을 수 없습니다.") ~en:(job.en ^ " no longer exists.")
  | Step_missing at ->
      let model = Models_words.model at.was in
      Say.make
        ~ko:(model.ko ^ " 모델 항목이 그 사이에 사라졌습니다.")
        ~en:(model.en ^ " no longer exists.")
  | Service_missing service ->
      let service = Models_words.service settings service in
      Say.make
        ~ko:(service ^ " 제공자를 찾을 수 없습니다.")
        ~en:(service ^ " no longer exists.")
  | Account_missing { account; _ } ->
      let account = Models_words.account settings account in
      Say.make
        ~ko:(Printf.sprintf "「%s」 계정을 찾을 수 없습니다." account)
        ~en:(Printf.sprintf "Account “%s” no longer exists." account)
  | Settings_moved_on ->
      Say.make ~ko:"그 사이에 설정이 변경되어 연결을 끊지 않았습니다. 다시 d를 누르세요."
        ~en:"Settings changed in the meantime, so the account was not disconnected. Press d again."
