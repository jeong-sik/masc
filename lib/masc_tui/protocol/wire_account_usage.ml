open Masc_tui_core
open Json_decode_fields
open Wire_common
open Result.Syntax

let runtime_accounts_path = Runtime_accounts_graphql_query.get_path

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
      (** The runtimes that use this account, by [runtime_option.id]. *)
  credential_state : credential_state option;
  providers : usage_provider_ref list;
  state : account_usage_state;
  cost_state : Format_val.cost_state;
  standing : Wire_runtime_standing.t option;
      (** [None] when no runtime uses the account: the server sends it no
          standing (D4). *)
}

type provider_usage_windows = { accounts : account_usage list }

let has_active_plan_window ~is_elapsed windows =
  List.exists
    (fun (w : usage_window) ->
      match w.role with
      | Role_counts_other_use | Role_display_only_credit
      | Role_unclassified_limit ->
          false
      | Role_gates_model_calls -> (
          match w.utilization with
          | Util_fraction f -> is_elapsed w || (Float.is_finite f && f < 1.0)
          | Util_percent p -> is_elapsed w || p < 100
          (* A credit plan's included credit carries its period's reset. Past
             it the plan is refilled, whatever the last reading said. *)
          | Util_credit_balance _ -> is_elapsed w
          | Util_credit_unlimited | Util_credit_overage _ | Util_usd _
          | Util_credit_retracted ->
              false))
    windows

module Group_indices = Set.Make (Int)

let spent_model_groups ~is_spent (windows : usage_window list) =
  match windows with
  | [] -> []
  | { source = Some (Antigravity_model_group { count; _ }); observed_at_unix; _ } :: _ ->
      (* Indices belong to one snapshot. A missing or mixed group cannot
         establish that every group is blocked. Return only spent rows. *)
      let rec collect groups spent = function
        | [] ->
            if Group_indices.cardinal groups = count then List.rev spent else []
        | (w : usage_window) :: rest ->
            (match w.source with
             | Some (Antigravity_model_group g)
               when g.count = count && g.index >= 0 && g.index < count
                    && Float.equal w.observed_at_unix observed_at_unix ->
                 if is_spent w then
                   collect (Group_indices.add g.index groups) (w :: spent) rest
                 else collect groups spent rest
             | Some (Antigravity_model_group _ | Antigravity_usage | Other_usage)
             | None -> [])
      in
      collect Group_indices.empty [] windows
  | { source = (Some (Antigravity_usage | Other_usage) | None); _ } :: _ ->
      if List.for_all
           (fun (w : usage_window) -> w.source = Some Antigravity_usage && is_spent w)
           windows
      then windows else []

let spent_gating_windows ~is_spent windows =
  let gating =
    List.filter
      (fun (w : usage_window) ->
        match w.role with
        | Role_gates_model_calls -> true
        | Role_counts_other_use | Role_display_only_credit
        | Role_unclassified_limit ->
            false)
      windows
  in
  let antigravity, other =
    List.partition
      (fun (w : usage_window) ->
        match w.source with
        | Some (Antigravity_usage | Antigravity_model_group _) -> true
        | Some Other_usage | None -> false)
      gating
  in
  let spent = List.filter is_spent other in
  spent_model_groups ~is_spent antigravity @ spent

let has_spent_gating_plan_window ~is_elapsed windows =
  let is_spent (w : usage_window) =
    let raw_spent =
      match w.utilization with
      | Util_fraction f -> (not (Float.is_finite f)) || f >= 1.0
      | Util_percent p -> p >= 100
      | Util_credit_unlimited | Util_credit_overage _
      | Util_credit_balance _ | Util_usd _ | Util_credit_retracted ->
          false
    in
    raw_spent && not (is_elapsed w)
  in
  spent_gating_windows ~is_spent windows <> []

let is_window_reset_elapsed ~now_unix (w : usage_window) =
  if not (Float.is_finite now_unix && now_unix > 0.0) then false
  else
    match w.resets_at_unix with
    | Some resets_at when Float.is_finite resets_at && resets_at > 0.0 ->
        Float.compare resets_at now_unix <= 0
        && Float.compare w.observed_at_unix resets_at < 0
    | Some _ | None -> false

let classify_account_cost_state ?now_unix = function
  | Account_not_reported_since_start | Account_reported_no_windows _ ->
      Format_val.Unreported
  | Account_reported [] -> Format_val.Unreported
  | Account_reported windows -> (
      let is_elapsed w =
        match now_unix with
        | None -> false
        | Some now_unix -> is_window_reset_elapsed ~now_unix w
      in
      let has_spent_gating_usd_cap =
        List.exists
          (fun (w : usage_window) ->
            if is_elapsed w then false
            else
              match w.role, w.utilization with
              | ( Role_counts_other_use | Role_display_only_credit
                | Role_unclassified_limit ), _ ->
                  false
              | Role_gates_model_calls, Util_usd { used; limit = Some lim } ->
                  used >= lim
              | Role_gates_model_calls,
                ( Util_usd { limit = None; _ }
                | Util_credit_balance _ | Util_fraction _ | Util_percent _
                | Util_credit_unlimited | Util_credit_overage _
                | Util_credit_retracted ) ->
                  false)
          windows
      in
      let plan_spent = has_spent_gating_plan_window ~is_elapsed windows in
      let positive_credits =
        List.filter_map
          (fun (w : usage_window) ->
            if is_elapsed w then None
            else
              match w.utilization with
              | Util_credit_balance { currency; total; remaining }
                when Float.is_finite remaining && remaining > 0.0 -> (
                  let excluded =
                    match w.role with
                    | Role_display_only_credit -> plan_spent
                    | Role_gates_model_calls | Role_counts_other_use
                    | Role_unclassified_limit ->
                        false
                  in
                  if excluded then None
                  else
                    Some
                      ( Format_val.canonicalize_currency currency
                      , total
                      , remaining ))
              | Util_credit_balance _ | Util_usd _ | Util_fraction _
              | Util_percent _ | Util_credit_unlimited | Util_credit_overage _
              | Util_credit_retracted ->
                  None)
          windows
      in
      let has_credit_unlimited =
        List.exists
          (fun (w : usage_window) ->
            if is_elapsed w then false
            else
              match w.utilization with
              | Util_credit_unlimited -> true
              | Util_fraction _ | Util_percent _ | Util_usd _
              | Util_credit_balance _ | Util_credit_overage _
              | Util_credit_retracted ->
                  false)
          windows
      in
      let overage_opt =
        List.fold_left
          (fun acc (w : usage_window) ->
            if is_elapsed w then acc
            else
              match w.utilization with
              | Util_credit_overage { in_use } -> (
                  match acc with
                  | Some prev -> Some (prev || in_use)
                  | None -> Some in_use)
              | Util_fraction _ | Util_percent _ | Util_usd _
              | Util_credit_balance _ | Util_credit_unlimited
              | Util_credit_retracted ->
                  acc)
          None windows
      in
      let has_zero_credit_balance =
        List.exists
          (fun (w : usage_window) ->
            if is_elapsed w then false
            else
              match w.utilization with
              | Util_credit_balance { remaining; _ } -> remaining <= 0.0
              | Util_usd _ | Util_fraction _ | Util_percent _
              | Util_credit_unlimited | Util_credit_overage _
              | Util_credit_retracted ->
                  false)
          windows
      in
      let best_usd_cap_opt =
        List.fold_left
          (fun acc (w : usage_window) ->
            if is_elapsed w then acc
            else
              match w.utilization with
              | Util_usd { used; limit = Some lim }
                when Float.is_finite lim && lim > 0.0 && used < lim -> (
                  let rem = Float.max 0.0 (lim -. used) in
                  match acc with
                  | Some (prev_rem, _) when Float.compare prev_rem rem <= 0 -> acc
                  | Some _ | None -> Some (rem, lim))
              | Util_usd _ | Util_credit_balance _ | Util_fraction _
              | Util_percent _ | Util_credit_unlimited | Util_credit_overage _
              | Util_credit_retracted ->
                  acc)
          None windows
      in
      let unbounded_usd_opt =
        List.find_map
          (fun (w : usage_window) ->
            if is_elapsed w then None
            else
              match w.utilization with
              | Util_usd { used; limit = None } -> Some (Format_val.Amount used)
              | Util_usd { limit = Some _; _ }
              | Util_credit_balance _ | Util_fraction _
              | Util_percent _ | Util_credit_unlimited | Util_credit_overage _
              | Util_credit_retracted ->
                  None)
          windows
      in
      let has_sub =
        List.exists
          (fun (w : usage_window) ->
            match w.role, w.utilization with
            | ( Role_counts_other_use | Role_display_only_credit
              | Role_unclassified_limit ), _ ->
                false
            | Role_gates_model_calls, (Util_fraction _ | Util_percent _) -> true
            | Role_gates_model_calls,
              ( Util_credit_unlimited | Util_credit_overage _
              | Util_credit_balance _ | Util_usd _ | Util_credit_retracted ) ->
                false)
          windows
      in
      if has_spent_gating_usd_cap then Format_val.Exhausted_zero
      else
        match positive_credits with
        | (first_cur, _, _) :: _ ->
            let preferred_cur =
              if
                List.exists
                  (fun (c, _, _) -> String.equal c "USD")
                  positive_credits
              then "USD"
              else first_cur
            in
            let rem_sum, tot_opt =
              List.fold_left
                (fun (r_acc, t_acc) (c, tot, rem) ->
                  if not (String.equal c preferred_cur) then (r_acc, t_acc)
                  else
                    let t_next =
                      match (t_acc, tot) with
                      | `Init, Some t -> `Sum t
                      | `Init, None -> `Unbounded
                      | `Sum prev, Some t -> `Sum (prev +. t)
                      | `Sum _, None | `Unbounded, _ -> `Unbounded
                    in
                    (r_acc +. rem, t_next))
                (0.0, `Init) positive_credits
            in
            let total =
              match tot_opt with `Sum t -> Some t | `Init | `Unbounded -> None
            in
            (match best_usd_cap_opt with
             | Some (key_rem, key_lim)
               when String.equal preferred_cur "USD"
                    && Float.compare key_rem rem_sum < 0 ->
                 Format_val.Credit_amount
                   { remaining = key_rem; total = Some key_lim; currency = "USD" }
             | Some _ | None ->
                 Format_val.Credit_amount
                   { remaining = rem_sum; total; currency = preferred_cur })
        | [] ->
            if has_credit_unlimited then Format_val.Subscription_zero
            else
              match overage_opt with
              | Some in_use
                when in_use || plan_spent
                     || not (has_active_plan_window ~is_elapsed windows) ->
                  Format_val.Overage { in_use }
              | Some _ -> Format_val.Subscription_zero
              | None ->
                  if has_zero_credit_balance then
                    if has_active_plan_window ~is_elapsed windows then
                      Format_val.Subscription_zero
                    else Format_val.Exhausted_zero
                  else
                    match best_usd_cap_opt with
                    | Some (rem, lim) ->
                        Format_val.Credit_amount
                          { remaining = rem; total = Some lim; currency = "USD" }
                    | None -> (
                        match unbounded_usd_opt with
                        | Some usd -> usd
                        | None ->
                            if has_sub then Format_val.Subscription_zero
                            else Format_val.Unreported))

(* The Accounts read of [Query.runtimeAccounts]. [decode_provider_usage_windows]
   reads the answer with one atdgen parse: an enum value or a union member this
   client does not know fails the whole read, never half of it. Each sum below
   maps to a TUI variant with every case written out. *)
module Accounts_gql = Runtime_accounts_graphql_t

let credential_state_of_accounts_graphql :
    Accounts_gql.credential_state -> credential_state = function
  | Accounts_gql.Configured -> Credential_configured
  | Accounts_gql.Not_required -> Credential_not_required
  | Accounts_gql.Client_managed -> Credential_client_managed
  | Accounts_gql.Person_scoped -> Credential_person_scoped
  | Accounts_gql.Missing -> Credential_missing
  | Accounts_gql.Unconfigured -> Credential_unconfigured

(* Only an Antigravity report lists alternatives that gate together
   ([spent_gating_windows]); every other source gates by itself. *)
let usage_source_of_accounts_graphql ?(model_group : Accounts_gql.model_group option) :
    Accounts_gql.usage_source -> usage_window_source = function
  | Accounts_gql.Antigravity_usage_read ->
      (match model_group with
       | Some { index; count } -> Antigravity_model_group { index; count }
       | None -> Antigravity_usage)
  | Accounts_gql.Claude_code_rate_limit_event
  | Accounts_gql.Codex_account_rate_limits_updated
  | Accounts_gql.Codex_account_rate_limits_read
  | Accounts_gql.Openrouter_key_read
  | Accounts_gql.Openrouter_credits_read
  | Accounts_gql.Zai_quota_limit_read
  | Accounts_gql.Kimi_coding_usages_read
  | Accounts_gql.Ollama_balance_read
  | Accounts_gql.Deepseek_balance_read
  | Accounts_gql.Muse_usage_read
  | Accounts_gql.Opencode_go_usage_read ->
      Other_usage

let usage_role_of_accounts_graphql :
    Accounts_gql.window_role -> usage_window_role = function
  | Accounts_gql.Gates_model_calls -> Role_gates_model_calls
  | Accounts_gql.Counts_other_use -> Role_counts_other_use
  | Accounts_gql.Display_only_credit -> Role_display_only_credit
  | Accounts_gql.Unclassified_limit -> Role_unclassified_limit

let usage_window_kind_of_accounts_graphql :
    Accounts_gql.window_kind -> usage_window_kind = function
  | Accounts_gql.UsageWindowKindLabel { label } -> Window_provider_label label
  | Accounts_gql.UsageWindowKindMinutes { minutes } ->
      Window_duration_minutes minutes
  | Accounts_gql.UsageWindowKindNamed { name = Accounts_gql.Five_hour } ->
      Window_five_hour
  | Accounts_gql.UsageWindowKindNamed { name = Accounts_gql.Seven_day } ->
      Window_seven_day

let usage_utilization_of_accounts_graphql :
    Accounts_gql.utilization -> usage_utilization = function
  | Accounts_gql.UsageUtilizationFraction { fraction } -> Util_fraction fraction
  | Accounts_gql.UsageUtilizationPercent { percent } -> Util_percent percent
  | Accounts_gql.UsageUtilizationUsd { used; limit } -> Util_usd { used; limit }
  | Accounts_gql.UsageUtilizationCreditBalance { currency; total; remaining } ->
      Util_credit_balance { currency; total; remaining }
  | Accounts_gql.UsageUtilizationCreditOverage { in_use } ->
      Util_credit_overage { in_use }
  | Accounts_gql.UsageUtilizationCreditMark { mark = Accounts_gql.Unlimited } ->
      Util_credit_unlimited
  | Accounts_gql.UsageUtilizationCreditMark { mark = Accounts_gql.Retracted } ->
      Util_credit_retracted

let usage_window_of_accounts_graphql (w : Accounts_gql.window) : usage_window =
  {
    limit_id = w.limit_id;
    kind = usage_window_kind_of_accounts_graphql w.window;
    role = usage_role_of_accounts_graphql w.role;
    source = Some (usage_source_of_accounts_graphql ?model_group:w.model_group w.source);
    utilization = usage_utilization_of_accounts_graphql w.utilization;
    resets_at_unix = w.resets_at;
    observed_at_unix = w.observed_at;
  }

let account_usage_state_of_accounts_graphql :
    Accounts_gql.usage -> account_usage_state = function
  | Accounts_gql.RuntimeAccountUsageNotReported _ ->
      Account_not_reported_since_start
  | Accounts_gql.RuntimeAccountUsageReportedNoWindows { source; observed_at } ->
      Account_reported_no_windows
        {
          observed_at_unix = observed_at;
          source = usage_source_of_accounts_graphql source;
        }
  | Accounts_gql.RuntimeAccountUsageReported { windows } ->
      Account_reported (List.map usage_window_of_accounts_graphql windows)

let credential_source_of_accounts_graphql :
    Accounts_gql.credential_source -> credential_source = function
  | Accounts_gql.RuntimeAccountCredentialEnv { name } -> Source_env name
  | Accounts_gql.RuntimeAccountCredentialFile { path } -> Source_file path
  | Accounts_gql.RuntimeAccountCredentialOfficialClientHome { client; home } ->
      Source_official_client_home { client; home }
  | Accounts_gql.RuntimeAccountCredentialProviderRow { provider } ->
      Source_provider_row provider

let standing_of_accounts_graphql (s : Accounts_gql.standing) :
    Wire_runtime_standing.t =
  {
    Wire_runtime_standing.state =
      (match s.state with
       | Accounts_gql.Blocked_account -> Wire_runtime_standing.Blocked_account
       | Accounts_gql.Deferred -> Wire_runtime_standing.Deferred
       | Accounts_gql.Blocked -> Wire_runtime_standing.Blocked
       | Accounts_gql.Verified -> Wire_runtime_standing.Verified
       | Accounts_gql.Unverified -> Wire_runtime_standing.Unverified);
    cause =
      Option.map
        (function
          | Accounts_gql.Rate -> Wire_runtime_standing.Cause_rate
          | Accounts_gql.Window -> Wire_runtime_standing.Cause_window
          | Accounts_gql.Payment -> Wire_runtime_standing.Cause_payment
          | Accounts_gql.Credential -> Wire_runtime_standing.Cause_credential
          | Accounts_gql.Provider -> Wire_runtime_standing.Cause_provider
          | Accounts_gql.Connection -> Wire_runtime_standing.Cause_connection
          | Accounts_gql.Request -> Wire_runtime_standing.Cause_request
          | Accounts_gql.Key_missing -> Wire_runtime_standing.Cause_key_missing
          | Accounts_gql.Program_missing -> Wire_runtime_standing.Cause_program_missing)
        s.cause;
    until =
      Option.map
        (fun (u : Accounts_gql.standing_until) ->
          ( u.at,
            match u.by with
            | Accounts_gql.By_provider -> Wire_runtime_standing.Until_by_provider
            | Accounts_gql.By_masc -> Wire_runtime_standing.Until_by_masc ))
        s.until;
  }

let account_usage_of_accounts_graphql ?now_unix (a : Accounts_gql.account) :
    account_usage =
  let state = account_usage_state_of_accounts_graphql a.usage in
  {
    scope = a.label;
    scope_id = a.scope_id;
    credential_source = credential_source_of_accounts_graphql a.credential_source;
    runtime_ids = a.runtime_ids;
    credential_state =
      Some (credential_state_of_accounts_graphql a.credential_state);
    providers =
      List.map
        (fun (p : Accounts_gql.provider_ref) ->
          { id = p.provider_id; display_name = p.display_name })
        a.providers;
    state;
    cost_state = classify_account_cost_state ?now_unix state;
    standing = Option.map standing_of_accounts_graphql a.standing;
  }

let decode_provider_usage_windows_impl ?now_unix json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Accounts_gql.query_root) =
    try
      Ok
        (Runtime_accounts_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("runtime accounts GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("runtime accounts GraphQL JSON error: " ^ msg)
  in
  Ok
    {
      accounts =
        List.map
          (account_usage_of_accounts_graphql ?now_unix)
          root.runtime_accounts;
    }

let decode_provider_usage_windows json = decode_provider_usage_windows_impl json

let decode_provider_usage_windows_at ~now_unix json =
  decode_provider_usage_windows_impl ~now_unix json

type window_label_kind =
  | Window_label_session
  | Window_label_weekly
  | Window_label_daily
  | Window_label_monthly
  | Window_label_other of string

let classify_window_provider_label raw =
  match String.lowercase_ascii (String.trim raw) with
  | "session" -> Window_label_session
  | "weekly" | "week" -> Window_label_weekly
  | "daily" | "day" -> Window_label_daily
  | "monthly" | "month" -> Window_label_monthly
  | _ -> Window_label_other raw
