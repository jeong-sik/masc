module Schema = Gql_field_error.Schema
module View = Models_view
module Accounts = Models_account_view
module Effort = Llm_provider.Reasoning_effort
module Usage = Runtime_provider_usage_window

type settings =
  { generated_at : string
  ; view : Models_view.t
  }

type service_kind =
  | Client
  | Api
[@@deriving enumerate]

let service_kind : Runtime_service.t -> service_kind = function
  | Claude_code | Codex | Acp _ -> Client
  | Http _ -> Api
;;

let service_kind_name = function
  | Client -> "CLIENT"
  | Api -> "API"
;;

type service_start =
  | First
  | By_keeper
[@@deriving enumerate]

let service_start : Runtime_lane.order -> service_start = function
  | Fixed -> First
  | Spread_by_keeper -> By_keeper
;;

let service_start_name = function
  | First -> "FIRST"
  | By_keeper -> "BY_KEEPER"
;;

let billing_name : Accounts.billing -> string = function
  | Subscription -> "SUBSCRIPTION"
  | Api_key -> "API_KEY"
  | Local -> "LOCAL"
;;

type usage_window =
  | Five_hour
  | Seven_day
  | Minutes
  | Other
[@@deriving enumerate]

let usage_window : Usage.window_kind -> usage_window * int option = function
  | Five_hour -> Five_hour, None
  | Seven_day -> Seven_day, None
  | Duration_minutes minutes -> Minutes, Some (Usage.Positive_minutes.to_int minutes)
  | Provider_label _ -> Other, None
;;

let usage_window_name = function
  | Five_hour -> "FIVE_HOUR"
  | Seven_day -> "SEVEN_DAY"
  | Minutes -> "MINUTES"
  | Other -> "OTHER"
;;

let media_seat_name : Runtime_schema.media_seat -> string = function
  | Reads_images -> "READS_IMAGES"
  | Makes_images -> "MAKES_IMAGES"
;;

let job_lack_name : View.job_lack -> string = function
  | Output_limit -> "OUTPUT_LIMIT"
  | Model -> "MODEL"
  | Able_account -> "ABLE_ACCOUNT"
;;

let service_label service =
  match Runtime_service.label service with
  | Some label -> label
  | None ->
    Runtime_http_provider_addition.display_name_of_catalog_id (Runtime_service.name service)
;;

let enum name name_of all =
  Schema.enum name ~values:(List.map (fun v -> Schema.enum_value (name_of v) ~value:v) all)
;;

let settings_type ~standing ~failed_attempt =
  let req typ = Schema.non_null typ in
  let all typ = req (Schema.list (req typ)) in
  let field name typ resolve = Schema.field name ~typ ~args:[] ~resolve:(fun _ v -> resolve v) in
  let string = Schema.string
  and int = Schema.int
  and float = Schema.float
  and bool = Schema.bool in
  let position_type =
    Schema.obj "ModelPosition"
      ~fields:
        [ field "step" (req int) (fun (at : View.position) -> at.step)
        ; field "account" (req string) (fun (at : View.position) -> at.account)
        ; field "runtimeId" (req string) (fun (at : View.position) -> at.runtime_id)
        ]
  in
  let request_type =
    Schema.obj "ModelRequestValue"
      ~fields:
        [ field "key" (req string) fst
        ; field "valueJson" (req string) (fun (_, value) ->
            Yojson.Safe.to_string (Runtime_models_wire.request_value_to_yojson value))
        ]
  in
  let call_type =
    Schema.obj "ModelCall"
      ~fields:
        [ field "account" (req string) (fun (call : View.call) -> call.account)
        ; field "runtimeId" (req string) (fun (call : View.call) -> call.runtime_id)
        ; field "enabled" (req bool) (fun (call : View.call) -> call.enabled)
        ; field "standing" standing (fun (call : View.call) -> call.standing)
        ; field "lastAnsweredAt" float (fun (call : View.call) -> call.last_answered_at)
        ; field "failedAttempt" failed_attempt (fun (call : View.call) -> call.failed_attempt)
        ]
  in
  let step_type =
    Schema.obj "ModelStep"
      ~fields:
        [ field "service" (req string) (fun (step : View.step) ->
            Runtime_service.name step.asks.service)
        ; field "model" (req string) (fun (step : View.step) -> step.asks.model)
        ; field "effort" string (fun (step : View.step) ->
            Option.map Effort.to_string step.asks.effort)
        ; field "thinking" bool (fun (step : View.step) -> step.asks.thinking)
        ; field "ownAccounts" (Schema.list (req string)) (fun (step : View.step) ->
            step.asks.accounts)
        ; field "request" (all request_type) (fun (step : View.step) -> step.asks.request)
        ; field "window" int (fun (step : View.step) -> step.window)
        ; field "calls" (all call_type) (fun (step : View.step) -> step.calls)
        ; field "refusal" string (fun (step : View.step) -> step.refusal)
        ]
  in
  let order_type =
    Schema.obj "ModelOrder"
      ~fields:
        [ field "name" (req string) (fun (order : View.order) -> order.name)
        ; field "contextLimit" int (fun (order : View.order) -> order.context_limit)
        ; field "window" int (fun (order : View.order) -> order.window)
        ; field "steps" (all step_type) (fun (order : View.order) -> order.steps)
        ; field "answersNow" position_type (fun (order : View.order) -> order.answers_now)
        ; field "resumesAt" float (fun (order : View.order) -> order.resumes_at)
        ; field "fusionSeats" (all string) (fun (order : View.order) -> order.fusion_seats)
        ; field "spareUnreached" (all int) (fun (order : View.order) -> order.spare_unreached)
        ]
  in
  let job_type =
    Schema.obj "ModelJob"
      ~fields:
        [ field "name" (req string) (fun (job : View.job) -> job.name)
        ; field "required" (req bool) (fun (job : View.job) -> job.required)
        ; field "enabled" (req bool) (fun (job : View.job) -> job.enabled)
        ; field "maxOutputTokens" int (fun (job : View.job) -> job.max_output_tokens)
        ; field "followsDefault" (req bool) (fun (job : View.job) -> job.follows_default)
        ; field "steps" (all step_type) (fun (job : View.job) -> job.steps)
        ; field
            "lacks"
            (enum "ModelJobLack" job_lack_name View.all_of_job_lack)
            (fun (job : View.job) -> job.lacks)
        ; field "answersNow" position_type (fun (job : View.job) -> job.answers_now)
        ; field "resumesAt" float (fun (job : View.job) -> job.resumes_at)
        ]
  in
  let media_seat_type =
    Schema.obj "ModelMediaSeat"
      ~fields:
        [ field
            "seat"
            (req (enum "ModelMediaSeatKind" media_seat_name Runtime_schema.all_of_media_seat))
            (fun (seat : View.seat) -> seat.seat)
        ; field "step" step_type (fun (seat : View.seat) -> seat.step)
        ]
  in
  let usage_type =
    Schema.obj "ModelUsage"
      ~fields:
        [ field
            "window"
            (req (enum "ModelUsageWindow" usage_window_name all_of_usage_window))
            (fun (usage : Accounts.usage) -> fst (usage_window usage.window))
        ; field "minutes" int (fun (usage : Accounts.usage) -> snd (usage_window usage.window))
        ; field "label" string (fun (usage : Accounts.usage) -> usage.label)
        ; field "usedFraction" float (fun (usage : Accounts.usage) ->
            match usage.amount with
            | Used used -> Some used
            | Remaining _ -> None)
        ; field "remaining" float (fun (usage : Accounts.usage) ->
            match usage.amount with
            | Used _ -> None
            | Remaining { balance; currency = _ } -> Some balance)
        ; field "currency" string (fun (usage : Accounts.usage) ->
            match usage.amount with
            | Used _ -> None
            | Remaining { balance = _; currency } -> Some currency)
        ; field "resetsAt" float (fun (usage : Accounts.usage) ->
            Option.map Float.of_int usage.resets_at)
        ; field "observedAt" (req float) (fun (usage : Accounts.usage) -> usage.observed_at)
        ]
  in
  let account_type =
    Schema.obj "ModelAccount"
      ~fields:
        [ field "name" (req string) (fun (account : Accounts.account) -> account.name)
        ; field "label" (req string) (fun (account : Accounts.account) -> account.label)
        ; field "place" int (fun (account : Accounts.account) -> account.place)
        ; field "enabled" (req bool) (fun (account : Accounts.account) -> account.enabled)
        ; field
            "billing"
            (req (enum "ModelBilling" billing_name Accounts.all_of_billing))
            (fun (account : Accounts.account) -> account.billing)
        ; field "login" string (fun (account : Accounts.account) -> account.login)
        ; field "sameLoginAs" (all string) (fun (account : Accounts.account) ->
            account.same_login_as)
        ; field "standing" standing (fun (account : Accounts.account) -> account.standing)
        ; field "accountFactNotedAt" float (fun (account : Accounts.account) ->
            account.account_fact_noted_at)
        ; field "usage" (all usage_type) (fun (account : Accounts.account) -> account.usage)
        ; field "maxConcurrent" int (fun (account : Accounts.account) -> account.max_concurrent)
        ]
  in
  let offer_type =
    Schema.obj "ModelOffer"
      ~fields:
        [ field "model" (req string) (fun (offer : Runtime_model_offers.t) -> offer.model)
        ; field "window" int (fun (offer : Runtime_model_offers.t) -> offer.window)
        ; field "efforts" (Schema.list (req string)) (fun (offer : Runtime_model_offers.t) ->
            Option.map (List.map Effort.to_string) offer.efforts)
        ; field "thinkingSwitch" (req bool) (fun (offer : Runtime_model_offers.t) ->
            offer.thinking_switch)
        ; field "takesTools" (req bool) (fun (offer : Runtime_model_offers.t) -> offer.takes_tools)
        ; field "takesImages" bool (fun (offer : Runtime_model_offers.t) -> offer.takes_images)
        ; field "makesImages" bool (fun (offer : Runtime_model_offers.t) -> offer.makes_images)
        ; field "described" (req bool) (fun (offer : Runtime_model_offers.t) -> offer.described)
        ]
  in
  let service_type =
    Schema.obj "ModelService"
      ~fields:
        [ field "name" (req string) (fun (row : Accounts.t) -> Runtime_service.name row.service)
        ; field "label" (req string) (fun (row : Accounts.t) -> service_label row.service)
        ; field
            "kind"
            (req (enum "ModelServiceKind" service_kind_name all_of_service_kind))
            (fun (row : Accounts.t) -> service_kind row.service)
        ; field
            "start"
            (req (enum "ModelServiceStart" service_start_name all_of_service_start))
            (fun (row : Accounts.t) -> service_start row.start)
        ; field "accounts" (all account_type) (fun (row : Accounts.t) -> row.accounts)
        ; field "undecided" (req bool) (fun (row : Accounts.t) -> row.undecided)
        ; field "offers" (all offer_type) (fun (row : Accounts.t) -> row.offers)
        ]
  in
  let keeper_position_type =
    Schema.obj "ModelKeeperPosition"
      ~fields:
        [ field "order" (req string) (fun (place : View.place) -> place.order)
        ; field "step" (req int) (fun (place : View.place) -> place.position.step)
        ; field "account" (req string) (fun (place : View.place) -> place.position.account)
        ; field "runtimeId" (req string) (fun (place : View.place) -> place.position.runtime_id)
        ]
  in
  let skip_type =
    Schema.obj "ModelSkip"
      ~fields:
        [ field "order" (req string) (fun (skip : View.skip) -> skip.place.order)
        ; field "step" (req int) (fun (skip : View.skip) -> skip.place.position.step)
        ; field "account" (req string) (fun (skip : View.skip) -> skip.place.position.account)
        ; field "standing" (req standing) (fun (skip : View.skip) -> skip.standing)
        ]
  in
  let last_answer_type =
    let by read (answer : View.answer) = Option.bind answer.by read in
    Schema.obj "ModelLastAnswer"
      ~fields:
        [ field "runtimeId" (req string) (fun (answer : View.answer) -> answer.runtime_id)
        ; field "service" string (by (fun (by : View.answerer) ->
            Some (Runtime_service.name by.service)))
        ; field "model" string (by (fun (by : View.answerer) -> Some by.model))
        ; field "effort" string (by (fun (by : View.answerer) ->
            Option.map Effort.to_string by.effort))
        ; field "account" string (by (fun (by : View.answerer) -> Some by.account))
        ; field "at" (req float) (fun (answer : View.answer) -> answer.at)
        ]
  in
  let keeper_type =
    let start read (keeper : View.keeper) = Option.bind keeper.start read in
    Schema.obj "ModelKeeper"
      ~fields:
        [ field "name" (req string) (fun (keeper : View.keeper) -> keeper.name)
        ; field "order" string (start (fun (start : View.turn_start) -> Some start.order))
        ; field "followsDefault" (req bool) (fun (keeper : View.keeper) -> keeper.follows_default)
        ; field "next" keeper_position_type (start (fun (start : View.turn_start) -> start.next))
        ; field "resumesAt" float (start (fun (start : View.turn_start) -> start.resumes_at))
        ; field "skipped" (all skip_type) (fun (keeper : View.keeper) ->
            Option.fold keeper.start ~none:[] ~some:(fun (start : View.turn_start) -> start.skipped))
        ; field "lastAnswered" last_answer_type (fun (keeper : View.keeper) ->
            keeper.last_answered)
        ]
  in
  let revision = Runtime.config_source_revision_to_string in
  Schema.obj "ModelSettings"
    ~fields:
      [ field "generatedAt" (req string) (fun settings -> settings.generated_at)
      ; field "revision" (req string) (fun settings -> revision settings.view.revision)
      ; field "changedRevision" string (fun settings ->
          Option.map revision settings.view.changed_revision)
      ; field "contextCap" int (fun settings -> settings.view.context_cap)
      ; field "defaultOrder" string (fun settings -> settings.view.default_order)
      ; field "spareOrder" string (fun settings -> settings.view.spare_order)
      ; field "orders" (all order_type) (fun settings -> settings.view.orders)
      ; field "services" (all service_type) (fun settings -> settings.view.services)
      ; field "keepers" (all keeper_type) (fun settings -> settings.view.keepers)
      ; field "jobs" (all job_type) (fun settings -> settings.view.jobs)
      ; field "media" (all media_seat_type) (fun settings -> settings.view.media)
      ]
;;
