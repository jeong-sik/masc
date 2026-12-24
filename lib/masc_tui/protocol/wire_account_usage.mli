(** Provider account usage wire codecs: the windows, credit, and what blocks an account. *)

open Masc_tui_core

val runtime_accounts_path : string
(** [GET /graphql] of [Query.runtimeAccounts]: the operator's accounts and
    their usage windows. Admin only (RFC operator-quota-under-accounts §4.2). *)

type usage_window_kind =
  | Window_five_hour
  | Window_seven_day
  | Window_duration_minutes of int
  | Window_provider_label of string

type usage_window_role =
  | Role_gates_model_calls
  | Role_counts_other_use
  | Role_display_only_credit
  | Role_unclassified_limit

type usage_window_source =
  | Antigravity_usage
  | Antigravity_model_group of { index : int; count : int }
  | Other_usage

type usage_utilization =
  | Util_fraction of float
  | Util_percent of int
  | Util_usd of { used : float; limit : float option }
  | Util_credit_balance of {
      currency : string;
      total : float option;
      remaining : float;
    }
  | Util_credit_unlimited
  | Util_credit_overage of { in_use : bool }
  | Util_credit_retracted

type usage_window = {
  limit_id : string option;
  kind : usage_window_kind;
  role : usage_window_role;
  source : usage_window_source option;
  utilization : usage_utilization;
  resets_at_unix : float option;
  observed_at_unix : float;
}

type account_usage_state =
  | Account_not_reported_since_start
  | Account_reported_no_windows of {
      observed_at_unix : float;
      source : usage_window_source;
    }
  | Account_reported of usage_window list

type credential_state =
  | Credential_configured
  | Credential_not_required
  | Credential_client_managed
  | Credential_person_scoped
  | Credential_missing
  | Credential_unconfigured

type usage_provider_ref = {
  id : string;
  display_name : string;
}

(** Where an account's credential lives, as [Query.runtimeAccounts] names
    it: a reference, never the secret. *)
type credential_source =
  | Source_env of string  (** the environment variable name *)
  | Source_file of string  (** the key file path *)
  | Source_official_client_home of { client : string; home : string }
  | Source_provider_row of string  (** inline or no credential: the provider row id *)

type account_usage = {
  scope : string;
  scope_id : string;
  credential_source : credential_source;
  runtime_ids : string list;
      (** The runtimes that use this account, by [runtime_option.id]. The
          runtime document names no account; this is the only join. *)
  credential_state : credential_state option;
  providers : usage_provider_ref list;
  state : account_usage_state;
  cost_state : Format_val.cost_state;
  standing : Wire_runtime_standing.t option;
      (** The account's standing from its runtimes' standings, as the server
          decides it (D4). [None] when no runtime uses the account: the
          server sends [null] for it. *)
}

type provider_usage_windows = { accounts : account_usage list }

val spent_gating_windows :
  is_spent:(usage_window -> bool) -> usage_window list -> usage_window list
(** Spent limits affecting the entire account. Each Antigravity group must
    have a spent limit. Reports without groups retain the all-windows rule. *)

val is_window_reset_elapsed : now_unix:float -> usage_window -> bool
(** [true] when a window states a finite reset time that has already passed
    relative to [now_unix] and the observation was taken before that reset. *)

val classify_account_cost_state :
  ?now_unix:float -> account_usage_state -> Format_val.cost_state
(** Classify account billing/quota state strictly into {!Format_val.cost_state}:
    - An explicit gating [Util_usd] cap reached ([used >= limit]) maps to
      [Exhausted_zero] (["$0 Exhausted"]).
    - Positive API credit balance wins over zero-balance rows in other
      currencies (e.g. DeepSeek multi-currency) and over spent plan windows,
      mapping to [Credit_amount { remaining; total; currency }].
    - [Util_credit_unlimited] maps to [Subscription_zero] (["$0 Sub"]);
      [Util_credit_overage { in_use }] maps to [Overage { in_use }] when in use
      or when no active plan window remains, otherwise [Subscription_zero].
    - All-zero credit balances with no active subscription map to
      [Exhausted_zero] (["$0 Exhausted"]).
    - An included-credit window past its reset counts as an active plan: the
      period it was read in is over, so its reading is neither an amount nor a
      spent balance.
    - Unspent [Util_usd] maps to [Amount used]; subscription windows map to
      [Subscription_zero] (["$0 Sub"]).
    - [Account_not_reported_since_start] / [Account_reported_no_windows] /
      [Util_credit_retracted] map to [Unreported] (["? Unreported"]). *)

val decode_provider_usage_windows :
  Yojson.Safe.t -> (provider_usage_windows, string) result
(** Decode the answer of {!runtime_accounts_path}. An enum value or a union
    member this client does not know is an error, and so is an answer with no
    [runtimeAccounts]. *)

val decode_provider_usage_windows_at :
  now_unix:float -> Yojson.Safe.t -> (provider_usage_windows, string) result
(** Like {!decode_provider_usage_windows}, passing [now_unix] to
    {!classify_account_cost_state} so windows whose reset has already elapsed
    do not keep reporting stale exhaustion. *)

type window_label_kind =
  | Window_label_session
  | Window_label_weekly
  | Window_label_daily
  | Window_label_monthly
  | Window_label_other of string

val classify_window_provider_label : string -> window_label_kind
