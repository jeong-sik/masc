module Schema = Gql_field_error.Schema
module View = Models_view
module Accounts = Models_account_view
module Connect = Models_connect_view
module Effort = Llm_provider.Reasoning_effort
module Usage = Runtime_provider_usage_window

type settings =
  { generated_at : string
  ; view : Models_view.t
  }

type 'ctx types =
  { settings : ('ctx, settings option) Schema.typ
  ; connections : ('ctx, Connect.t option) Schema.typ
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

(* The library finds the name of an enum value by its address, so none of these
   may carry one: a value built anew for an answer reads as null. *)
type usage_window =
  | Five_hour
  | Seven_day
  | Minutes
  | Five_hour_extra
  | Seven_day_extra
  | Month
  | Whole_plan
  | Current
  | Key_credit
  | Key_spend
  | Session
  | Included_credit
  | Purchased_credit
  | Balance
  | Extra_credit
  | Free_requests
  | Tool_calls
  | Other
[@@deriving enumerate]

let own_limit : Usage.own_limit -> usage_window = function
  | Five_hour_extra -> Five_hour_extra
  | Seven_day_extra -> Seven_day_extra
  | Month -> Month
  | Whole_plan -> Whole_plan
  | Current -> Current
  | Key_credit -> Key_credit
  | Key_spend -> Key_spend
  | Session -> Session
  | Included_credit -> Included_credit
  | Purchased_credit -> Purchased_credit
  | Balance -> Balance
  | Extra_credit -> Extra_credit
  | Free_requests -> Free_requests
  | Tool_calls -> Tool_calls
;;

let usage_window : Accounts.window -> usage_window * int option = function
  | Five_hours -> Five_hour, None
  | Seven_days -> Seven_day, None
  | Minutes minutes -> Minutes, Some minutes
  | Own own -> own_limit own, None
  | Unknown -> Other, None
;;

let usage_window_name : usage_window -> string = function
  | Five_hour -> "FIVE_HOUR"
  | Seven_day -> "SEVEN_DAY"
  | Minutes -> "MINUTES"
  | Five_hour_extra -> "FIVE_HOUR_EXTRA"
  | Seven_day_extra -> "SEVEN_DAY_EXTRA"
  | Month -> "MONTH"
  | Whole_plan -> "WHOLE_PLAN"
  | Current -> "CURRENT"
  | Key_credit -> "KEY_CREDIT"
  | Key_spend -> "KEY_SPEND"
  | Session -> "SESSION"
  | Included_credit -> "INCLUDED_CREDIT"
  | Purchased_credit -> "PURCHASED_CREDIT"
  | Balance -> "BALANCE"
  | Extra_credit -> "EXTRA_CREDIT"
  | Free_requests -> "FREE_REQUESTS"
  | Tool_calls -> "TOOL_CALLS"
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
  | Table -> "TABLE"
;;

type found_source =
  | Own_login
  | Kept_login
  | Environment
  | Local_server
[@@deriving enumerate]

let found_source : Connect.source -> found_source = function
  | Own_login _ -> Own_login
  | Kept_login _ -> Kept_login
  | Environment _ -> Environment
  | Local_server _ -> Local_server
;;

let found_source_name = function
  | Own_login -> "OWN_LOGIN"
  | Kept_login -> "KEPT_LOGIN"
  | Environment -> "ENVIRONMENT"
  | Local_server -> "LOCAL_SERVER"
;;

type connect_by =
  | Login
  | Terminal
  | Key
  | Address
  | Open
[@@deriving enumerate]

let connect_by : Connect.by -> connect_by = function
  | Login -> Login
  | Terminal _ -> Terminal
  | Key -> Key
  | Address -> Address
  | Nothing -> Open
;;

let connect_by_name = function
  | Login -> "LOGIN"
  | Terminal -> "TERMINAL"
  | Key -> "KEY"
  | Address -> "ADDRESS"
  | Open -> "OPEN"
;;

let enum name name_of all =
  Schema.enum name ~values:(List.map (fun v -> Schema.enum_value (name_of v) ~value:v) all)
;;

let job_lack () = enum "ModelJobLack" job_lack_name View.all_of_job_lack

let source_name source = found_source_name (found_source source)
let by_name by = connect_by_name (connect_by by)

let req typ = Schema.non_null typ
let all typ = req (Schema.list (req typ))
let field name typ resolve = Schema.field name ~typ ~args:[] ~resolve:(fun _ v -> resolve v)

let request_value () =
  Schema.obj "ModelRequestValue"
    ~fields:
      [ field "key" (req Schema.string) fst
      ; field "valueJson" (req Schema.string) (fun (_, value) ->
          Yojson.Safe.to_string (Runtime_models_wire.request_value_to_yojson value))
      ]
;;

let asked_fields ~request_value asks =
  let asked name typ value = field name typ (fun source -> value (asks source)) in
  [ asked "service" (req Schema.string) (fun (step : Runtime_schema.order_step) ->
      Runtime_service.name step.service)
  ; asked "model" (req Schema.string) (fun (step : Runtime_schema.order_step) -> step.model)
  ; asked "effort" Schema.string (fun (step : Runtime_schema.order_step) ->
      Option.map Effort.to_string step.effort)
  ; asked "thinking" Schema.bool (fun (step : Runtime_schema.order_step) -> step.thinking)
  ; asked
      "ownAccounts"
      (Schema.list (req Schema.string))
      (fun (step : Runtime_schema.order_step) -> step.accounts)
  ; asked "request" (all request_value) (fun (step : Runtime_schema.order_step) -> step.request)
  ]
;;

let types ~standing ~request_value ~job_lack =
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
  let call_type =
    Schema.obj "ModelCall"
      ~fields:
        [ field "account" (req string) (fun (call : View.call) -> call.account)
        ; field "runtimeId" (req string) (fun (call : View.call) -> call.runtime_id)
        ; field "enabled" (req bool) (fun (call : View.call) -> call.enabled)
        ; field "standing" standing (fun (call : View.call) -> call.standing)
        ]
  in
  let step_type =
    Schema.obj "ModelStep"
      ~fields:
        (asked_fields ~request_value (fun (step : View.step) -> step.asks)
         @ [ field "window" int (fun (step : View.step) -> step.window)
           ; field "calls" (all call_type) (fun (step : View.step) -> step.calls)
           ; field "refusal" string (fun (step : View.step) -> step.refusal)
           ])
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
        ; field "takesSpare" (req bool) (fun (order : View.order) -> order.takes_spare)
        ; field "goesOnToSpare" (req bool) (fun (order : View.order) -> order.goes_on_to_spare)
        ; field "spareUnreached" (all int) (fun (order : View.order) -> order.spare_unreached)
        ]
  in
  let job_type =
    Schema.obj "ModelJob"
      ~fields:
        [ field "name" (req string) (fun (job : View.job) -> job.name)
        ; field "description" string (fun (job : View.job) -> job.description)
        ; field "required" (req bool) (fun (job : View.job) -> job.required)
        ; field "enabled" (req bool) (fun (job : View.job) -> job.enabled)
        ; field "maxOutputTokens" int (fun (job : View.job) -> job.max_output_tokens)
        ; field "followsDefault" (req bool) (fun (job : View.job) -> job.follows_default)
        ; field "steps" (all step_type) (fun (job : View.job) -> job.steps)
        ; field "lacks" job_lack (fun (job : View.job) -> job.lacks)
        ; field "answersNow" position_type (fun (job : View.job) -> job.answers_now)
        ; field "resumesAt" float (fun (job : View.job) -> job.resumes_at)
        ]
  in
  let pick_type =
    Schema.obj "ModelPick"
      ~fields:
        [ field "model" (req string) (fun (pick : View.answerer) -> pick.model)
        ; field "effort" string (fun (pick : View.answerer) ->
            Option.map Effort.to_string pick.effort)
        ; field "account" (req string) (fun (pick : View.answerer) -> pick.account)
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
        ; field "answersNow" position_type (fun (seat : View.seat) -> seat.answers_now)
        ; field "picked" pick_type (fun (seat : View.seat) -> seat.picked)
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
  let billing_type = enum "ModelBilling" billing_name Accounts.all_of_billing in
  let account_type =
    Schema.obj "ModelAccount"
      ~fields:
        [ field "name" (req string) (fun (account : Accounts.account) -> account.name)
        ; field "label" (req string) (fun (account : Accounts.account) -> account.label)
        ; field "place" int (fun (account : Accounts.account) -> account.place)
        ; field "enabled" (req bool) (fun (account : Accounts.account) -> account.enabled)
        ; field "billing" (req billing_type) (fun (account : Accounts.account) -> account.billing)
        ; field "login" string (fun (account : Accounts.account) -> account.login)
        ; field "loginCommand" string (fun (account : Accounts.account) -> account.login_command)
        ; field "sameLoginAs" (all string) (fun (account : Accounts.account) ->
            account.same_login_as)
        ; field "scopeId" string (fun (account : Accounts.account) -> account.scope_id)
        ; field "routeRevision" (req string) (fun (account : Accounts.account) ->
            account.route_revision)
        ; field "standing" standing (fun (account : Accounts.account) -> account.standing)
        ; field "accountFactNotedAt" float (fun (account : Accounts.account) ->
            account.account_fact_noted_at)
        ; field "usage" (all usage_type) (fun (account : Accounts.account) -> account.usage)
        ; field "maxConcurrent" int (fun (account : Accounts.account) -> account.max_concurrent)
        ; field "listsModels" (req bool) (fun (account : Accounts.account) -> account.lists_models)
        ]
  in
  let efforts_type = Schema.list (req string) in
  let efforts levels =
    Option.map (List.map Effort.to_string) (Runtime_model_thinking.offered levels)
  in
  let offer_type =
    Schema.obj "ModelOffer"
      ~fields:
        [ field "model" (req string) (fun (offer : Runtime_model_offers.t) -> offer.model)
        ; field "window" int (fun (offer : Runtime_model_offers.t) -> offer.window)
        ; field "efforts" efforts_type (fun (offer : Runtime_model_offers.t) ->
            efforts offer.efforts)
        ; field "unverifiedEfforts" efforts_type (fun (offer : Runtime_model_offers.t) ->
            Option.map (List.map Effort.to_string) offer.unverified_efforts)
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
        ; field "label" (req string) (fun (row : Accounts.t) -> row.label)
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
        ; field "offers" (all offer_type) (fun (row : Accounts.t) -> row.offers.models)
        ; field "unknownModelEfforts" efforts_type (fun (row : Accounts.t) ->
            efforts row.offers.unknown_model_efforts)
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
        ; field "model" string (by (fun (by : View.answerer) -> Some by.model))
        ; field "effort" string (by (fun (by : View.answerer) ->
            Option.map Effort.to_string by.effort))
        ; field "at" (req float) (fun (answer : View.answer) -> answer.at)
        ]
  in
  let keeper_type =
    let start read (keeper : View.keeper) =
      match keeper.given with
      | Order start -> read start
      | Nothing -> None
    in
    let places read keeper =
      Option.value (start (fun start -> Some (read start)) keeper) ~default:[]
    in
    Schema.obj "ModelKeeper"
      ~fields:
        [ field "name" (req string) (fun (keeper : View.keeper) -> keeper.name)
        ; field "order" string (start (fun (start : View.turn_start) -> Some start.order))
        ; field "followsDefault" (req bool) (fun (keeper : View.keeper) -> keeper.follows_default)
        ; field "next" keeper_position_type (start (fun (start : View.turn_start) -> start.next))
        ; field "nextAfter" (all keeper_position_type)
            (places (fun (start : View.turn_start) -> start.next_after))
        ; field "resumesAt" float (start (fun (start : View.turn_start) -> start.resumes_at))
        ; field "skipped" (all skip_type)
            (places (fun (start : View.turn_start) -> start.skipped))
        ; field "lastAnswered" last_answer_type (fun (keeper : View.keeper) ->
            keeper.last_answered)
        ]
  in
  let patch_type =
    Schema.obj "ModelPatch"
      ~fields:
        [ field "id" (req string) (fun (patch : View.patch) -> patch.patch_id)
        ; field "name" (req string) (fun (patch : View.patch) -> patch.name)
        ; field "orders" (all string) (fun (patch : View.patch) -> patch.orders)
        ; field "followsDefault" (req bool) (fun (patch : View.patch) -> patch.follows_default)
        ]
  in
  let revision = Runtime_config_projection.config_source_revision_to_string in
  let settings =
    Schema.obj "ModelSettings"
      ~fields:
        [ field "generatedAt" (req string) (fun settings -> settings.generated_at)
        ; field "revision" (req string) (fun settings -> revision settings.view.revision)
        ; field "running" (req bool) (fun settings ->
            match settings.view.file with
            | Runs | Runs_another _ -> true
            | Would_run _ | No_model_yet | Refused _ -> false)
        ; field "changedRevision" string (fun settings ->
            match settings.view.file with
            | Runs_another text | Would_run text -> Some (revision text)
            | Runs | No_model_yet | Refused _ -> None)
        ; field "refusal" string (fun settings ->
            match settings.view.file with
            | Refused why -> Some why
            | Runs | Runs_another _ | Would_run _ | No_model_yet -> None)
        ; field "contextCap" int (fun settings -> settings.view.context_cap)
        ; field "defaultOrder" string (fun settings -> settings.view.default_order)
        ; field "spareOrder" string (fun settings -> settings.view.spare_order)
        ; field "orders" (all order_type) (fun settings -> settings.view.orders)
        ; field "services" (all service_type) (fun settings -> settings.view.services)
        ; field "keepers" (all keeper_type) (fun settings -> settings.view.keepers)
        ; field "jobs" (all job_type) (fun settings -> settings.view.jobs)
        ; field "media" (all media_seat_type) (fun settings -> settings.view.media)
        ; field "patches" (all patch_type) (fun settings -> settings.view.patches)
        ]
  in
  let found_type =
    Schema.obj "ModelFoundAccount"
      ~fields:
        [ field "service" (req string) (fun (found : Connect.found) ->
            Runtime_service.name found.service.service)
        ; field "label" (req string) (fun (found : Connect.found) -> found.service.label)
        ; field
            "source"
            (req (enum "ModelFoundSource" found_source_name all_of_found_source))
            (fun (found : Connect.found) -> found_source found.source)
        ; field "keptLogin" string (fun (found : Connect.found) ->
            match found.source with
            | Kept_login account -> Some account
            | Own_login _ | Environment _ | Local_server _ -> None)
        ; field "variable" string (fun (found : Connect.found) ->
            match found.source with
            | Environment variable -> Some variable
            | Own_login variable -> variable
            | Kept_login _ | Local_server _ -> None)
        ; field "login" string (fun (found : Connect.found) ->
            Option.map Runtime_account_email.to_string found.login)
        ; field "sameLoginAs" (all string) (fun (found : Connect.found) -> found.same_login_as)
        ]
  in
  let suggestion_type =
    Schema.obj "ModelSuggestion"
      ~fields:
        [ field "model" (req string) (fun (step : Runtime_model_services.first_step) -> step.model)
        ; field "effort" string (fun (step : Runtime_model_services.first_step) ->
            Option.map Effort.to_string step.effort)
        ]
  in
  let connectable_type =
    Schema.obj "ModelConnectableService"
      ~fields:
        [ field "service" string (fun (row : Connect.connectable) ->
            Option.map Runtime_service.name row.service)
        ; field "label" (req string) (fun (row : Connect.connectable) -> row.label)
        ; field "billing" (req billing_type) (fun (row : Connect.connectable) -> row.billing)
        ; field
            "by"
            (req (enum "ModelConnectBy" connect_by_name all_of_connect_by))
            (fun (row : Connect.connectable) -> connect_by row.by)
        ; field "command" string (fun (row : Connect.connectable) ->
            match row.by with
            | Terminal command -> Some command
            | Login | Key | Address | Nothing -> None)
        ; field "installed" bool (fun (row : Connect.connectable) -> row.installed)
        ; field "misdirectedAccounts" (all string) (fun (row : Connect.connectable) ->
            row.misdirected_accounts)
        ; field "page" string (fun (row : Connect.connectable) -> row.page)
        ; field "connected" (req int) (fun (row : Connect.connectable) -> row.connected)
        ; field "takesAnother" (req bool) (fun (row : Connect.connectable) -> row.takes_another)
        ; field "suggested" suggestion_type (fun (row : Connect.connectable) -> row.suggested)
        ; field "offers" (all offer_type) (fun (row : Connect.connectable) -> row.offers)
        ]
  in
  let connections =
    Schema.obj "ModelConnections"
      ~fields:
        [ field "found" (all found_type) (fun (view : Connect.t) ->
            List.filter
              (fun (found : Connect.found) -> Option.is_none found.account)
              view.found)
        ; field "services" (all connectable_type) (fun (view : Connect.t) -> view.services)
        ]
  in
  { settings; connections }
;;
