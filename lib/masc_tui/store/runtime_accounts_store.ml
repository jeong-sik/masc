open Masc_tui_core
open Masc_tui_protocol

type api_unreported_kind =
  | Api_local_runtime
  | Api_no_credential_required
  | Api_configured_unreported
  | Api_client_managed_unreported
  | Api_person_scoped
  | Api_key_missing
  | Api_credential_unreported
  | Api_spend_only

type account_usability =
  | Usable_credit
  | Usable_overage of { in_use : bool }
  | Usable_subscription
  | Usable_api_unreported of api_unreported_kind
  | Held_back of Wire_runtime_standing.t
  | No_runtime

type usability_partition = {
  usable_credits : Wire_account_usage.account_usage list;
  usable_subscriptions : Wire_account_usage.account_usage list;
  usable_api_ready : Wire_account_usage.account_usage list;
  unusable : (Wire_account_usage.account_usage * Wire_runtime_standing.t option) list;
}

let apply_usage_windows ~observed_at usage_windows t =
  {
    t with
    Runtime_state.usage_windows =
      Observed.settle (Observed.answer ~observed_at usage_windows) t.Runtime_state.usage_windows;
  }

let apply_setup_inventory ~observed_at inv t =
  {
    t with
    Runtime_state.setup_inventory =
      Observed.settle (Observed.answer ~observed_at inv) t.Runtime_state.setup_inventory;
  }

let is_terminal_setup_login_status status =
  Wire_setup_login.is_terminal_setup_login_status
    (Wire_setup_login.classify_setup_login_status status)

let is_setup_login ~login_id t =
  match t.Runtime_state.setup_login with
  | Some receipt -> String.equal receipt.login_id login_id
  | None -> false

let apply_setup_login_receipt (receipt : Wire_setup_login.setup_login_receipt) t =
  let same_session = is_setup_login ~login_id:receipt.login_id t in
  let is_terminal = is_terminal_setup_login_status receipt.status in
  {
    t with
    Runtime_state.setup_login = Some receipt;
    setup_login_auth_url = if same_session && not is_terminal then t.Runtime_state.setup_login_auth_url else None;
    setup_login_device_code =
      if same_session && not is_terminal then t.Runtime_state.setup_login_device_code else None;
    setup_login_stream_lost =
      same_session && not is_terminal && t.setup_login_stream_lost;
    setup_login_pending_input =
      if is_terminal || not same_session then None else t.setup_login_pending_input;
    setup_login_cancelling =
      same_session && not is_terminal && t.setup_login_cancelling;
    setup_login_input_ready =
      if is_terminal || not same_session then false
      else t.Runtime_state.setup_login_input_ready;
    setup_login_output_lines =
      if same_session then t.Runtime_state.setup_login_output_lines else [];
  }

let begin_setup_login t =
  let attempt = t.Runtime_state.setup_login_attempt + 1 in
  (attempt, { t with Runtime_state.setup_login_attempt = attempt;
                     setup_login_auth_url = None; setup_login_device_code = None })

let is_current_setup_login_attempt ~attempt t = Int.equal attempt t.Runtime_state.setup_login_attempt

let active_setup_login_id t =
  match t.Runtime_state.setup_login with
  | Some receipt
    when (not (is_terminal_setup_login_status receipt.status))
         && not (String.equal (String.trim receipt.login_id) "") ->
      Some receipt.login_id
  | Some _ | None -> None

let detach_setup_login t =
  match active_setup_login_id t with
  | Some _ ->
      {
        t with
        Runtime_state.setup_login_stream_lost = true;
        setup_login_input_ready = false;
        setup_login_pending_input = None;
        setup_login_cancelling = false;
      }
  | None -> t

let forget_setup_login t =
  {
    t with
    Runtime_state.setup_login = None;
    setup_login_auth_url = None;
    setup_login_device_code = None;
    setup_login_stream_lost = false;
    setup_login_pending_input = None;
    setup_login_cancelling = false;
    setup_login_input_ready = false;
    setup_login_output_lines = [];
  }

let setup_login_page t =
  if Option.is_none (active_setup_login_id t) || t.setup_login_stream_lost || t.setup_login_cancelling
  then None
  else t.setup_login_auth_url

let apply_setup_login_output ~text ~auth_url ~device_code t =
  let trimmed = String.trim text in
  let lines =
    if String.equal trimmed "" then t.Runtime_state.setup_login_output_lines
    else
      let next = trimmed :: t.Runtime_state.setup_login_output_lines in
      List.filteri (fun i _ -> i < 40) next
  in
  {
    t with
    Runtime_state.setup_login_auth_url =
      Wire_setup_login.hint_address ~previous:t.Runtime_state.setup_login_auth_url
        ~address:auth_url ~code:device_code;
    setup_login_device_code =
      (match device_code with
      | Some _ as c -> c
      | None -> t.Runtime_state.setup_login_device_code);
    setup_login_output_lines = lines;
  }

let may_send_setup_login_input ~login_id t =
  Option.equal String.equal (Some login_id) (active_setup_login_id t)
  && not t.setup_login_stream_lost && not t.setup_login_cancelling
  && Option.is_none t.setup_login_pending_input

let mark_setup_login_input_ready ready t =
  { t with Runtime_state.setup_login_input_ready = ready }

let runtime_options t =
  match Observed.to_option t.Runtime_state.runtime_resolved with
  | Some snap -> snap.runtimes
  | None -> []

(* A provider id hashes the connection, not the account, so the id does not
   say which login a runtime runs on; the email the setup inventory read for
   that provider does. The inventory also lists each provider's runtime ids,
   so one read answers both steps. Only a read login names an email: a
   runtime no provider lists, a provider with no row, or a login not read
   gives [None], never another provider's email. *)
let runtime_account_email t runtime_id =
  match Observed.to_option t.Runtime_state.setup_inventory with
  | None -> None
  | Some inventory -> (
      match
        List.find_opt
          (fun (integration : Wire_setup_inventory.setup_integration) ->
            List.exists (String.equal runtime_id) integration.configured_runtime_ids)
          inventory.integrations
      with
      | None -> None
      | Some integration ->
          Option.bind
            (List.find_opt
               (fun (row : Wire_setup_inventory.setup_account_email) ->
                 String.equal row.integration_id integration.id)
               inventory.account_emails)
            (fun (row : Wire_setup_inventory.setup_account_email) -> row.email))

let all_accounts t =
  match Observed.to_option t.Runtime_state.usage_windows with
  | Some uw -> uw.accounts
  | None -> []

let account_display_name ?(lang = Say.Lang_ko) t acc =
  Runtime_names.human_provider_label ~lang ~runtimes:(runtime_options t)
    ~all_accounts:(all_accounts t) acc

let max_subscription_pct (acc : Wire_account_usage.account_usage) =
  match acc.state with
  | Wire_account_usage.Account_reported windows ->
      List.fold_left
        (fun best (w : Wire_account_usage.usage_window) ->
          let pct =
            match w.role, w.utilization with
            | ( Wire_account_usage.Role_counts_other_use
              | Wire_account_usage.Role_display_only_credit
              | Wire_account_usage.Role_unclassified_limit ), _ ->
                -1.0
            | Wire_account_usage.Role_gates_model_calls, Wire_account_usage.Util_fraction f
              when Float.is_finite f ->
                f *. 100.0
            | Wire_account_usage.Role_gates_model_calls, Wire_account_usage.Util_percent p ->
                Float.of_int p
            | Wire_account_usage.Role_gates_model_calls,
              ( Wire_account_usage.Util_credit_unlimited
              | Wire_account_usage.Util_credit_overage _ ) ->
                0.0
            | Wire_account_usage.Role_gates_model_calls,
              ( Wire_account_usage.Util_fraction _
              | Wire_account_usage.Util_usd _
              | Wire_account_usage.Util_credit_balance _
              | Wire_account_usage.Util_credit_retracted ) ->
                -1.0
          in
          Float.max best pct)
        0.0 windows
  | Wire_account_usage.Account_not_reported_since_start
  | Wire_account_usage.Account_reported_no_windows _ ->
      0.0

let valid_now_unix = function
  | Some now when Float.is_finite now && now > 0.0 -> Some now
  | Some _ | None -> None

let is_window_reset_elapsed ~now_unix (w : Wire_account_usage.usage_window) =
  match now_unix with
  | Some now -> Wire_account_usage.is_window_reset_elapsed ~now_unix:now w
  | None -> false

let is_window_spent_at ~now_unix (w : Wire_account_usage.usage_window) =
  let raw_spent =
    match w.utilization with
    | Wire_account_usage.Util_fraction f -> (not (Float.is_finite f)) || f >= 1.0
    | Wire_account_usage.Util_percent p -> p >= 100
    | Wire_account_usage.Util_usd { used; limit = Some lim } -> used >= lim
    | Wire_account_usage.Util_usd { limit = None; _ } -> false
    | Wire_account_usage.Util_credit_balance { remaining; _ } ->
        (not (Float.is_finite remaining)) || remaining <= 0.0
    | Wire_account_usage.Util_credit_unlimited
    | Wire_account_usage.Util_credit_overage _
    | Wire_account_usage.Util_credit_retracted ->
        false
  in
  if not raw_spent then false else not (is_window_reset_elapsed ~now_unix w)

let matching_runtimes_of t (acct : Wire_account_usage.account_usage) =
  match Observed.to_option t.Runtime_state.runtime_resolved with
  | None -> []
  | Some snap ->
      (* The account read lists the runtimes that use the account; the
         runtime document names no account. *)
      List.filter
        (fun (r : Wire_runtime_resolved.runtime_option) -> List.mem r.id acct.runtime_ids)
        snap.runtimes

let credential_state_rank = function
  | Wire_account_usage.Credential_configured -> 0
  | Wire_account_usage.Credential_not_required -> 1
  | Wire_account_usage.Credential_client_managed -> 2
  | Wire_account_usage.Credential_person_scoped -> 3
  | Wire_account_usage.Credential_missing -> 4
  | Wire_account_usage.Credential_unconfigured -> 5

let resolve_account_credential_state (acct : Wire_account_usage.account_usage)
    (matching_runtimes : Wire_runtime_resolved.runtime_option list) =
  match acct.credential_state with
  | Some _ as cs -> cs
  | None ->
      List.fold_left
        (fun best (r : Wire_runtime_resolved.runtime_option) ->
          match (best, r.credential_state) with
          | _, None -> best
          | None, Some cs -> Some cs
          | Some b, Some cs ->
              if credential_state_rank cs < credential_state_rank b then Some cs
              else best)
        None matching_runtimes

let has_balance_or_cap (acct : Wire_account_usage.account_usage) =
  match acct.state with
  | Wire_account_usage.Account_reported ws ->
      List.exists
        (fun (w : Wire_account_usage.usage_window) ->
          match w.utilization with
          | Wire_account_usage.Util_usd { limit = Some lim; _ } ->
              Float.is_finite lim && lim > 0.0
          | Wire_account_usage.Util_credit_balance { remaining; _ } -> (
              match w.role with
              | Wire_account_usage.Role_display_only_credit -> false
              | Wire_account_usage.Role_gates_model_calls
              | Wire_account_usage.Role_counts_other_use
              | Wire_account_usage.Role_unclassified_limit ->
                  Float.is_finite remaining && remaining > 0.0)
          | Wire_account_usage.Util_usd { limit = None; _ }
          | Wire_account_usage.Util_fraction _
          | Wire_account_usage.Util_percent _
          | Wire_account_usage.Util_credit_unlimited
          | Wire_account_usage.Util_credit_overage _
          | Wire_account_usage.Util_credit_retracted ->
              false)
        ws
  | Wire_account_usage.Account_not_reported_since_start
  | Wire_account_usage.Account_reported_no_windows _ ->
      false

(* What kind of key an account that reports no balance uses. The server
   blocks an account whose key is missing (D4, order 1), so
   [Api_key_missing] here means the two server reads disagree; the row then
   shows both. *)
let api_kind_of t (acct : Wire_account_usage.account_usage) =
  let matching_runtimes = matching_runtimes_of t acct in
  let is_local_scope =
    matching_runtimes <> []
    && List.for_all
         (fun (r : Wire_runtime_resolved.runtime_option) -> r.is_local)
         matching_runtimes
  in
  if is_local_scope then Api_local_runtime
  else
    match resolve_account_credential_state acct matching_runtimes with
    | Some Wire_account_usage.Credential_not_required ->
        if matching_runtimes = [] then Api_local_runtime
        else Api_no_credential_required
    | Some Wire_account_usage.Credential_configured -> Api_configured_unreported
    | Some Wire_account_usage.Credential_client_managed ->
        Api_client_managed_unreported
    | Some Wire_account_usage.Credential_person_scoped -> Api_person_scoped
    | Some
        (Wire_account_usage.Credential_missing | Wire_account_usage.Credential_unconfigured)
      ->
        Api_key_missing
    | None -> Api_credential_unreported

let account_usability t (acct : Wire_account_usage.account_usage) =
  match acct.standing with
  | None -> No_runtime
  | Some standing -> (
      if Wire_runtime_standing.holds_calls_back standing then Held_back standing
      else
        (* A spent window or balance is a limit the account row draws; only
           the server's standing says whether calls are held back (D4). *)
        match acct.cost_state with
        | Format_val.Exhausted_zero | Format_val.Subscription_zero ->
            Usable_subscription
        | Format_val.Credit_amount _ -> Usable_credit
        | Format_val.Amount _ ->
            if has_balance_or_cap acct then Usable_credit
            else Usable_api_unreported Api_spend_only
        | Format_val.Overage { in_use } -> Usable_overage { in_use }
        | Format_val.Unreported -> Usable_api_unreported (api_kind_of t acct))

(* When the server says a held-back account's last rest ends, if that is
   still ahead. A block that waits on a fix has no such time. *)
let held_until ~now_unix (standing : Wire_runtime_standing.t option) =
  match standing with
  | Some { Wire_runtime_standing.until = Some (at, _); _ } -> (
      match now_unix with
      | Some now when Float.compare at now <= 0 -> None
      | Some _ | None -> Some at)
  | Some { Wire_runtime_standing.until = None; _ } | None -> None

let partition_accounts_by_usability ?now_unix t =
  let now_unix = valid_now_unix now_unix in
  let credits = ref [] in
  let subs = ref [] in
  let api_ready = ref [] in
  let unusable = ref [] in
  List.iter
    (fun (acc : Wire_account_usage.account_usage) ->
      match account_usability t acc with
      | Usable_credit | Usable_overage _ -> credits := acc :: !credits
      | Usable_subscription -> subs := acc :: !subs
      | Usable_api_unreported _ -> api_ready := acc :: !api_ready
      | Held_back standing -> unusable := (acc, Some standing) :: !unusable
      | No_runtime -> unusable := (acc, None) :: !unusable)
    (all_accounts t);
  let sort_credits =
    List.stable_sort
      (fun (a : Wire_account_usage.account_usage) (b : Wire_account_usage.account_usage) ->
        let rank (x : Wire_account_usage.account_usage) =
          match x.cost_state with
          | Format_val.Credit_amount _ -> 0
          | Format_val.Amount _ -> 1
          | Format_val.Overage _ -> 2
          | Format_val.Subscription_zero | Format_val.Exhausted_zero
          | Format_val.Unreported ->
              3
        in
        let r = Int.compare (rank a) (rank b) in
        if r <> 0 then r
        else
          String.compare (account_display_name t a) (account_display_name t b))
      (List.rev !credits)
  in
  let sort_subs =
    List.stable_sort
      (fun (a : Wire_account_usage.account_usage) (b : Wire_account_usage.account_usage) ->
        let c =
          Float.compare (max_subscription_pct a) (max_subscription_pct b)
        in
        if c <> 0 then c
        else
          String.compare (account_display_name t a) (account_display_name t b))
      (List.rev !subs)
  in
  let sort_api_ready =
    (* Runtime metrics carry a runtime ID. A binding can change credentials
       within the metrics window, so those counts stay in Efficiency & Spend. *)
    List.stable_sort
      (fun (a : Wire_account_usage.account_usage) (b : Wire_account_usage.account_usage) ->
        String.compare (account_display_name t a) (account_display_name t b))
      (List.rev !api_ready)
  in
  (* Holds that end on their own come first, soonest end first; then holds
     that wait on a fix; then accounts no runtime uses, as the dashboard
     folds them last (D8). *)
  let unusable_rank standing =
    match (standing, held_until ~now_unix standing) with
    | Some _, Some _ -> 0
    | Some _, None -> 1
    | None, (Some _ | None) -> 2
  in
  let sort_unusable =
    List.stable_sort
      (fun (a, sa) (b, sb) ->
        let by_name () =
          String.compare (account_display_name t a) (account_display_name t b)
        in
        match Int.compare (unusable_rank sa) (unusable_rank sb) with
        | 0 -> (
            match (held_until ~now_unix sa, held_until ~now_unix sb) with
            | Some ra, Some rb ->
                let c = Float.compare ra rb in
                if c <> 0 then c else by_name ()
            | Some _, None | None, Some _ | None, None -> by_name ())
        | c -> c)
      (List.rev !unusable)
  in
  {
    usable_credits = sort_credits;
    usable_subscriptions = sort_subs;
    usable_api_ready = sort_api_ready;
    unusable = sort_unusable;
  }

let account_credit_totals_map ~now_unix (acct : Wire_account_usage.account_usage) =
  match acct.state with
  | Wire_account_usage.Account_not_reported_since_start
  | Wire_account_usage.Account_reported_no_windows _ ->
      Runtime_state.String_map.empty
  | Wire_account_usage.Account_reported ws ->
      (* A window past its reset says nothing about now, so its amount is in
         no total, as [Wire_account_usage.classify_account_cost_state] leaves it out
         of the account's line. *)
      let ws =
        List.filter (fun w -> not (is_window_reset_elapsed ~now_unix w)) ws
      in
      let plan_spent =
        List.exists
          (fun (w : Wire_account_usage.usage_window) ->
            match w.role with
            | Wire_account_usage.Role_counts_other_use
            | Wire_account_usage.Role_display_only_credit
            | Wire_account_usage.Role_unclassified_limit ->
                false
            | Wire_account_usage.Role_gates_model_calls -> (
                match w.utilization with
                | Wire_account_usage.Util_fraction _ | Wire_account_usage.Util_percent _ ->
                    is_window_spent_at ~now_unix w
                | Wire_account_usage.Util_usd _
                | Wire_account_usage.Util_credit_balance _
                | Wire_account_usage.Util_credit_unlimited
                | Wire_account_usage.Util_credit_overage _
                | Wire_account_usage.Util_credit_retracted ->
                    false))
          ws
      in
      let key_cap_rem =
        List.fold_left
          (fun best (w : Wire_account_usage.usage_window) ->
            match w.utilization with
            | Wire_account_usage.Util_usd { used; limit = Some lim }
              when Float.is_finite lim && lim > 0.0 -> (
                let rem = Float.max 0.0 (lim -. used) in
                match best with
                | Some prev when Float.compare prev rem <= 0 -> best
                | Some _ | None -> Some rem)
            | Wire_account_usage.Util_usd _
            | Wire_account_usage.Util_credit_balance _
            | Wire_account_usage.Util_fraction _
            | Wire_account_usage.Util_percent _
            | Wire_account_usage.Util_credit_unlimited
            | Wire_account_usage.Util_credit_overage _
            | Wire_account_usage.Util_credit_retracted ->
                best)
          None ws
      in
      let raw_map =
        List.fold_left
          (fun acc (w : Wire_account_usage.usage_window) ->
            match w.utilization with
            | Wire_account_usage.Util_credit_balance { currency; remaining; _ }
              when Float.is_finite remaining
                   && remaining > 0.0
                   && not (is_window_spent_at ~now_unix w)
                   && not
                        (match w.role with
                         | Wire_account_usage.Role_display_only_credit -> plan_spent
                         | Wire_account_usage.Role_gates_model_calls
                         | Wire_account_usage.Role_counts_other_use
                         | Wire_account_usage.Role_unclassified_limit ->
                             false) ->
                (match Format_val.canonicalize_currency currency with
                 | None -> acc
                 | Some canon ->
                     let prev =
                       Option.value (Runtime_state.String_map.find_opt canon acc) ~default:0.0
                     in
                     Runtime_state.String_map.add canon (prev +. remaining) acc)
            | Wire_account_usage.Util_credit_balance _
            | Wire_account_usage.Util_usd _
            | Wire_account_usage.Util_fraction _
            | Wire_account_usage.Util_percent _
            | Wire_account_usage.Util_credit_unlimited
            | Wire_account_usage.Util_credit_overage _
            | Wire_account_usage.Util_credit_retracted ->
                acc)
          Runtime_state.String_map.empty ws
      in
      (match (Runtime_state.String_map.find_opt "USD" raw_map, key_cap_rem) with
       | Some usd_sum, Some cap_rem ->
           let eff = Float.min usd_sum cap_rem in
           if eff > 0.0 then Runtime_state.String_map.add "USD" eff raw_map
           else Runtime_state.String_map.remove "USD" raw_map
       | None, Some cap_rem when cap_rem > 0.0 ->
           Runtime_state.String_map.add "USD" cap_rem raw_map
       | Some _, None | None, Some _ | None, None -> raw_map)

let format_currency_totals_map totals =
  Runtime_state.String_map.bindings totals
  |> List.sort (fun (a, _) (b, _) ->
         match (String.equal a "USD", String.equal b "USD") with
         | true, false -> -1
         | false, true -> 1
         | _ -> String.compare a b)
  |> List.map (fun (currency, sum) ->
         Format_val.format_credit_amount ~currency sum)

let account_credit_balances_summary ?now_unix acct =
  let now_unix = valid_now_unix now_unix in
  account_credit_totals_map ~now_unix acct |> format_currency_totals_map

let summarize_credit_balances_of_partition ?now_unix (p : usability_partition) =
  let now_unix = valid_now_unix now_unix in
  let totals =
    List.fold_left
      (fun acc acct ->
        let acct_map = account_credit_totals_map ~now_unix acct in
        Runtime_state.String_map.fold
          (fun cur v m ->
            let prev = Option.value (Runtime_state.String_map.find_opt cur m) ~default:0.0 in
            Runtime_state.String_map.add cur (prev +. v) m)
          acct_map acc)
      Runtime_state.String_map.empty p.usable_credits
  in
  format_currency_totals_map totals
