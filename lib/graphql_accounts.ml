module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
open Graphql_goal_activity

(* ------------------------------------------------------------------------- *)
(* Query.runtimeAccounts                                                     *)
(* ------------------------------------------------------------------------- *)

(* The operator's accounts as [Runtime_accounts_view] holds them: where each
   credential lives, the runtimes on it, what its provider reported about
   its usage windows, and its standing. Every sum with a payload is a union
   of objects. A variant without a payload cannot be an object, so it takes
   a field that says what it is: the time an account has been silent since,
   or an enum of the payload-free alternatives. *)

let usage_source_name = function
  | Runtime_provider_usage_window.Claude_code_rate_limit_event ->
      "CLAUDE_CODE_RATE_LIMIT_EVENT"
  | Runtime_provider_usage_window.Codex_account_rate_limits_updated ->
      "CODEX_ACCOUNT_RATE_LIMITS_UPDATED"
  | Runtime_provider_usage_window.Codex_account_rate_limits_read ->
      "CODEX_ACCOUNT_RATE_LIMITS_READ"
  | Runtime_provider_usage_window.Openrouter_key_read -> "OPENROUTER_KEY_READ"
  | Runtime_provider_usage_window.Openrouter_credits_read ->
      "OPENROUTER_CREDITS_READ"
  | Runtime_provider_usage_window.Zai_quota_limit_read -> "ZAI_QUOTA_LIMIT_READ"
  | Runtime_provider_usage_window.Kimi_coding_usages_read ->
      "KIMI_CODING_USAGES_READ"
  | Runtime_provider_usage_window.Ollama_balance_read -> "OLLAMA_BALANCE_READ"
  | Runtime_provider_usage_window.Deepseek_balance_read ->
      "DEEPSEEK_BALANCE_READ"
  | Runtime_provider_usage_window.Antigravity_usage_read ->
      "ANTIGRAVITY_USAGE_READ"
  | Runtime_provider_usage_window.Muse_usage_read -> "MUSE_USAGE_READ"
  | Runtime_provider_usage_window.Opencode_go_usage_read ->
      "OPENCODE_GO_USAGE_READ"

let usage_source_typ =
  Schema.enum "UsageSource"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_source_name v) ~value:v)
         Runtime_provider_usage_window.all_of_source)

let usage_window_role_name = function
  | Runtime_provider_usage_window.Gates_model_calls -> "GATES_MODEL_CALLS"
  | Runtime_provider_usage_window.Counts_other_use -> "COUNTS_OTHER_USE"
  | Runtime_provider_usage_window.Display_only_credit -> "DISPLAY_ONLY_CREDIT"
  | Runtime_provider_usage_window.Unclassified_limit -> "UNCLASSIFIED_LIMIT"

let usage_window_role_typ =
  Schema.enum "UsageWindowRole"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_window_role_name v) ~value:v)
         Runtime_provider_usage_window.all_of_window_role)

(* A union member's field that shares a response key with another member's
   must have the same type, or a query that selects both is refused:
   [fraction] and [percent] differ in name for that reason.

   The two windows a provider names by their length. A window that states
   some other length, or only a label, is the other two members of the union. *)
type usage_window_name =
  | Uwn_five_hour
  | Uwn_seven_day
[@@deriving enumerate]

let usage_window_name_name = function
  | Uwn_five_hour -> "FIVE_HOUR"
  | Uwn_seven_day -> "SEVEN_DAY"

let usage_window_name_typ =
  Schema.enum "UsageWindowName"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_window_name_name v) ~value:v)
         all_of_usage_window_name)

let usage_own_limit_name : Runtime_provider_usage_window.own_limit -> string = function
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

let usage_own_limit_typ =
  Schema.enum "UsageOwnLimit"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_own_limit_name v) ~value:v)
         Runtime_provider_usage_window.all_of_own_limit)

let usage_window_kind_typ : (Graphql_request_context.ctx, [ `UsageWindowKind ]) Schema.abstract_typ =
  Schema.union "UsageWindowKind"

let usage_window_kind_as_label =
  Schema.add_type usage_window_kind_typ
    (Schema.obj "UsageWindowKindLabel"
       ~fields:
         [ Schema.field "label"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ ((label, _) : string * Runtime_provider_usage_window.own_limit option) ->
               label)
         ; Schema.field "limit" ~typ:usage_own_limit_typ ~args:Arg.[]
             ~resolve:(fun _ ((_, limit) : string * Runtime_provider_usage_window.own_limit option) ->
               limit)
         ])

let usage_window_kind_as_minutes =
  Schema.add_type usage_window_kind_typ
    (Schema.obj "UsageWindowKindMinutes"
       ~fields:
         [ Schema.field "minutes"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~resolve:(fun _ (minutes : int) -> minutes)
         ])

let usage_window_kind_as_named =
  Schema.add_type usage_window_kind_typ
    (Schema.obj "UsageWindowKindNamed"
       ~fields:
         [ Schema.field "name"
             ~typ:(Schema.non_null usage_window_name_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (name : usage_window_name) -> name)
         ])

(* A balance the provider states without an amount, or takes back. Neither
   has a payload, so the two share one member that names which it is. *)
type usage_credit_mark =
  | Ucm_unlimited
  | Ucm_retracted
[@@deriving enumerate]

let usage_credit_mark_name = function
  | Ucm_unlimited -> "UNLIMITED"
  | Ucm_retracted -> "RETRACTED"

let usage_credit_mark_typ =
  Schema.enum "UsageCreditMark"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (usage_credit_mark_name v) ~value:v)
         all_of_usage_credit_mark)

let usage_utilization_typ : (Graphql_request_context.ctx, [ `UsageUtilization ]) Schema.abstract_typ =
  Schema.union "UsageUtilization"

let usage_utilization_as_credit_balance =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationCreditBalance"
       ~fields:
         [ Schema.field "currency"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ ((currency, _, _) : string * float option * float) ->
               currency)
         ; Schema.field "total" ~typ:Schema.float ~args:Arg.[]
             ~resolve:(fun _ ((_, total, _) : string * float option * float) ->
               total)
         ; Schema.field "remaining"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ ((_, _, remaining) : string * float option * float) ->
               remaining)
         ])

let usage_utilization_as_credit_mark =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationCreditMark"
       ~fields:
         [ Schema.field "mark"
             ~typ:(Schema.non_null usage_credit_mark_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (mark : usage_credit_mark) -> mark)
         ])

let usage_utilization_as_credit_overage =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationCreditOverage"
       ~fields:
         [ Schema.field "inUse"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ (in_use : bool) -> in_use)
         ])

let usage_utilization_as_fraction =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationFraction"
       ~fields:
         [ Schema.field "fraction"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ (fraction : float) -> fraction)
         ])

let usage_utilization_as_percent =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationPercent"
       ~fields:
         [ Schema.field "percent"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~resolve:(fun _ (percent : int) -> percent)
         ])

let usage_utilization_as_usd =
  Schema.add_type usage_utilization_typ
    (Schema.obj "UsageUtilizationUsd"
       ~fields:
         [ Schema.field "used"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ ((used, _) : float * float option) -> used)
         ; Schema.field "limit" ~typ:Schema.float ~args:Arg.[]
             ~resolve:(fun _ ((_, limit) : float * float option) -> limit)
         ])

let usage_window_kind_of ~limit_id (kind : Runtime_provider_usage_window.window_kind) =
  match kind with
  | Runtime_provider_usage_window.Five_hour ->
      usage_window_kind_as_named Uwn_five_hour
  | Runtime_provider_usage_window.Seven_day ->
      usage_window_kind_as_named Uwn_seven_day
  | Runtime_provider_usage_window.Duration_minutes minutes ->
      usage_window_kind_as_minutes
        (Runtime_provider_usage_window.Positive_minutes.to_int minutes)
  | Runtime_provider_usage_window.Provider_label label ->
      usage_window_kind_as_label (label, Runtime_provider_usage_window.own_limit ~limit_id kind)

let usage_utilization_of (u : Runtime_provider_usage_window.utilization) =
  match u with
  | Runtime_provider_usage_window.Fraction value ->
      usage_utilization_as_fraction value
  | Runtime_provider_usage_window.Percent value ->
      usage_utilization_as_percent value
  | Runtime_provider_usage_window.Usd { used; limit } ->
      usage_utilization_as_usd (used, limit)
  | Runtime_provider_usage_window.Credit_balance { currency; total; remaining } ->
      usage_utilization_as_credit_balance (currency, total, remaining)
  | Runtime_provider_usage_window.Credit_unlimited ->
      usage_utilization_as_credit_mark Ucm_unlimited
  | Runtime_provider_usage_window.Credit_overage { in_use } ->
      usage_utilization_as_credit_overage in_use
  | Runtime_provider_usage_window.Credit_retracted ->
      usage_utilization_as_credit_mark Ucm_retracted

let usage_model_group_typ =
  Schema.obj "UsageModelGroup"
    ~fields:
      [ Schema.field "index" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
          ~resolve:(fun _ (g : Runtime_provider_usage_window.Model_group.t) -> g.index)
      ; Schema.field "count" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
          ~resolve:(fun _ (g : Runtime_provider_usage_window.Model_group.t) -> g.count)
      ]

let usage_window_typ =
  Schema.obj "UsageWindow"
    ~fields:
      [ Schema.field "limitId" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            r.Runtime_provider_usage_window.window
              .Runtime_provider_usage_window.limit_id)
      ; Schema.field "modelGroup" ~typ:usage_model_group_typ ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) -> r.window.model_group)
      ; Schema.field "window"
          ~typ:(Schema.non_null usage_window_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            let window = r.Runtime_provider_usage_window.window in
            usage_window_kind_of ~limit_id:window.limit_id window.kind)
      ; Schema.field "utilization"
          ~typ:(Schema.non_null usage_utilization_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            usage_utilization_of
              r.Runtime_provider_usage_window.window
                .Runtime_provider_usage_window.utilization)
      ; Schema.field "resetsAt" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            Option.map float_of_int
              r.Runtime_provider_usage_window.window
                .Runtime_provider_usage_window.resets_at)
      ; Schema.field "observedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            r.Runtime_provider_usage_window.observed_at)
      ; Schema.field "source"
          ~typ:(Schema.non_null usage_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            r.Runtime_provider_usage_window.source)
      ; Schema.field "role"
          ~typ:(Schema.non_null usage_window_role_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_provider_usage_window.recorded) ->
            r.Runtime_provider_usage_window.window
              .Runtime_provider_usage_window.role)
      ]

(* Where an account's credential lives: a reference, never the secret. *)
let runtime_account_credential_source_typ :
    (Graphql_request_context.ctx, [ `RuntimeAccountCredentialSource ]) Schema.abstract_typ =
  Schema.union "RuntimeAccountCredentialSource"

let runtime_account_credential_as_env =
  Schema.add_type runtime_account_credential_source_typ
    (Schema.obj "RuntimeAccountCredentialEnv"
       ~fields:
         [ Schema.field "name"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (name : string) -> name)
         ])

let runtime_account_credential_as_file =
  Schema.add_type runtime_account_credential_source_typ
    (Schema.obj "RuntimeAccountCredentialFile"
       ~fields:
         [ Schema.field "path"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (path : string) -> path)
         ])

let runtime_account_credential_as_official_client_home =
  Schema.add_type runtime_account_credential_source_typ
    (Schema.obj "RuntimeAccountCredentialOfficialClientHome"
       ~fields:
         [ Schema.field "client"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ ((client, _) : string * string) -> client)
         ; Schema.field "home"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ ((_, home) : string * string) -> home)
         ])

let runtime_account_credential_as_provider_row =
  Schema.add_type runtime_account_credential_source_typ
    (Schema.obj "RuntimeAccountCredentialProviderRow"
       ~fields:
         [ Schema.field "provider"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (provider : string) -> provider)
         ])

let runtime_account_credential_source_of
    (source : Runtime_quota_window.source) =
  match source with
  | Runtime_quota_window.Source_env name ->
      runtime_account_credential_as_env name
  | Runtime_quota_window.Source_file path ->
      runtime_account_credential_as_file path
  | Runtime_quota_window.Source_official_client_home { client; home } ->
      runtime_account_credential_as_official_client_home (client, home)
  | Runtime_quota_window.Source_provider_row provider ->
      runtime_account_credential_as_provider_row provider

(* What the account's provider has reported since this process started. *)
let runtime_account_usage_typ :
    (Graphql_request_context.ctx, [ `RuntimeAccountUsage ]) Schema.abstract_typ =
  Schema.union "RuntimeAccountUsage"

let runtime_account_usage_as_not_reported =
  Schema.add_type runtime_account_usage_typ
    (Schema.obj "RuntimeAccountUsageNotReported"
       ~fields:
         [ Schema.field "since"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ (since : float) -> since)
         ])

let runtime_account_usage_as_reported =
  Schema.add_type runtime_account_usage_typ
    (Schema.obj "RuntimeAccountUsageReported"
       ~fields:
         [ Schema.field "windows"
             ~typ:(Schema.non_null (Schema.list (Schema.non_null usage_window_typ)))
             ~args:Arg.[]
             ~resolve:(fun _ (windows : Runtime_provider_usage_window.recorded list) ->
               windows)
         ])

let runtime_account_usage_as_reported_no_windows =
  Schema.add_type runtime_account_usage_typ
    (Schema.obj "RuntimeAccountUsageReportedNoWindows"
       ~fields:
         [ Schema.field "source"
             ~typ:(Schema.non_null usage_source_typ)
             ~args:Arg.[]
             ~resolve:(fun _ ((source, _) : Runtime_provider_usage_window.source * float) ->
               source)
         ; Schema.field "observedAt"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ ((_, observed_at) : Runtime_provider_usage_window.source * float) ->
               observed_at)
         ])

(* An account row carries the time this process began to listen, which is the
   one fact an account that has not reported has. *)
type runtime_account_row =
  { ra_since : float
  ; ra_account : Runtime_accounts_view.account
  }

let runtime_account_usage_of ~since (usage : Runtime_provider_usage_window.scope_state) =
  match usage with
  | Runtime_provider_usage_window.Not_reported_since_start ->
      runtime_account_usage_as_not_reported since
  | Runtime_provider_usage_window.Reported_no_windows { source; observed_at } ->
      runtime_account_usage_as_reported_no_windows (source, observed_at)
  | Runtime_provider_usage_window.Reported (first, rest) ->
      runtime_account_usage_as_reported (first :: rest)

(* [providerId], not [id]: Relay keys a store record by any [id] it reads,
   and a provider row name is not a global [Node] id. *)
let runtime_account_provider_typ =
  Schema.obj "RuntimeAccountProvider"
    ~fields:
      [ Schema.field "providerId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_accounts_view.provider_ref) ->
            p.Runtime_accounts_view.id)
      ; Schema.field "displayName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Runtime_accounts_view.provider_ref) ->
            p.Runtime_accounts_view.display_name)
      ]

let runtime_account_typ =
  Schema.obj "RuntimeAccount"
    ~fields:
      [ Schema.field "label"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.label)
      ; Schema.field "scopeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.scope_id)
      ; Schema.field "credentialSource"
          ~typ:(Schema.non_null runtime_account_credential_source_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            runtime_account_credential_source_of
              row.ra_account.Runtime_accounts_view.credential_source)
      ; Schema.field "runtimeIds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.runtime_ids)
      ; Schema.field "credentialState"
          ~typ:(Schema.non_null Graphql_runtime_config.runtime_credential_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.credential_state)
      ; Schema.field "providers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_account_provider_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.providers)
      ; Schema.field "usage"
          ~typ:(Schema.non_null runtime_account_usage_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            runtime_account_usage_of ~since:row.ra_since
              row.ra_account.Runtime_accounts_view.usage)
      ; Schema.field "standing" ~typ:Graphql_runtime_config.runtime_standing_typ ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.standing)
      ; Schema.field "accountFactNotedAt" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (row : runtime_account_row) ->
            row.ra_account.Runtime_accounts_view.account_fact_noted_at)
      ]

(* ------------------------------------------------------------------------- *)
(* Query.providerAccounts                                                    *)
(* ------------------------------------------------------------------------- *)

(* What an account is: a login, or a key account with what its key file
   gave. One enum, so a login has no key state and a key account has one.
   [Provider_accounts_view.kind] carries the key state in a [Key] block that
   [load] builds fresh, and graphql compares enum values with [==], so the
   enum is given this payload-free projection of it. *)
type provider_account_kind =
  | Pak_login
  | Pak_key_readable
  | Pak_key_missing
  | Pak_key_unreadable
  | Pak_key_not_looked_at
[@@deriving enumerate]

let provider_account_kind_of = function
  | Provider_accounts_view.Login -> Pak_login
  | Provider_accounts_view.Key Provider_accounts_view.Key_readable ->
      Pak_key_readable
  | Provider_accounts_view.Key Provider_accounts_view.Key_missing ->
      Pak_key_missing
  | Provider_accounts_view.Key Provider_accounts_view.Key_unreadable ->
      Pak_key_unreadable
  | Provider_accounts_view.Key Provider_accounts_view.Key_not_looked_at ->
      Pak_key_not_looked_at

let provider_account_kind_name = function
  | Pak_login -> "LOGIN"
  | Pak_key_readable -> "KEY_READABLE"
  | Pak_key_missing -> "KEY_MISSING"
  | Pak_key_unreadable -> "KEY_UNREADABLE"
  | Pak_key_not_looked_at -> "KEY_NOT_LOOKED_AT"

let provider_account_kind_typ =
  Schema.enum "ProviderAccountKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (provider_account_kind_name v) ~value:v)
         all_of_provider_account_kind)

let provider_account_blocked_name = function
  | Provider_accounts_view.Removal_start_given_up -> "REMOVAL_START_GIVEN_UP"
  | Provider_accounts_view.Removal_key_not_removed -> "REMOVAL_KEY_NOT_REMOVED"
  | Provider_accounts_view.Removal_home_not_removed ->
      "REMOVAL_HOME_NOT_REMOVED"
  | Provider_accounts_view.Replacement_start_given_up ->
      "REPLACEMENT_START_GIVEN_UP"

let provider_account_blocked_typ =
  Schema.enum "ProviderAccountBlocked"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (provider_account_blocked_name v) ~value:v)
         Provider_accounts_view.all_blocked)

let provider_account_typ =
  Schema.obj "ProviderAccount"
    ~fields:
      [ Schema.field "providerAccountId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Provider_accounts_view.account) ->
            a.Provider_accounts_view.provider_account_id)
      ; Schema.field "integrationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Provider_accounts_view.account) ->
            a.Provider_accounts_view.integration_id)
      ; Schema.field "kind"
          ~typ:(Schema.non_null provider_account_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Provider_accounts_view.account) ->
            provider_account_kind_of a.Provider_accounts_view.kind)
      ; Schema.field "blocked" ~typ:provider_account_blocked_typ ~args:Arg.[]
          ~resolve:(fun _ (a : Provider_accounts_view.account) ->
            a.Provider_accounts_view.blocked)
      ]

let provider_unread_name = function
  | Provider_accounts_view.Unread_configuration_unavailable ->
      "CONFIGURATION_UNAVAILABLE"
  | Provider_accounts_view.Unread_template_not_declared ->
      "TEMPLATE_NOT_DECLARED"
  | Provider_accounts_view.Unread_not_materialized -> "NOT_MATERIALIZED"

let provider_unread_typ =
  Schema.enum "ProviderRuntimeUnread"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (provider_unread_name v) ~value:v)
         Provider_accounts_view.all_unread)

let provider_runtime_typ =
  Schema.obj "ProviderRuntime"
    ~fields:
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            r.Provider_accounts_view.runtime_id)
      ; Schema.field "providerAccountId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            r.Provider_accounts_view.provider_account_id)
      ; Schema.field "model"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            r.Provider_accounts_view.asked.Authz_runtime_event.model)
      ; Schema.field "effort" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            Option.map Llm_provider.Reasoning_effort.to_string
              r.Provider_accounts_view.asked.Authz_runtime_event.effort)
      ; Schema.field "thinking" ~typ:Schema.bool ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            r.Provider_accounts_view.asked.Authz_runtime_event.thinking)
      ; Schema.field "unread" ~typ:provider_unread_typ ~args:Arg.[]
          ~resolve:(fun _ (r : Provider_accounts_view.runtime) ->
            r.Provider_accounts_view.unread)
      ]

let provider_accounts_typ =
  Schema.obj "ProviderAccounts"
    ~fields:
      [ Schema.field "accounts"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null provider_account_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Provider_accounts_view.t) ->
            v.Provider_accounts_view.accounts)
      ; Schema.field "runtimes"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null provider_runtime_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Provider_accounts_view.t) ->
            v.Provider_accounts_view.runtimes)
      ]
