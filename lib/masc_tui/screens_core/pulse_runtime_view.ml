open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* ---------- Compact Available Runtimes · Usage & Balance Strip (h=1, surface_1) ---------- *)

let own_limit_short_label : Runtime_accounts_graphql_t.own_limit -> string = function
  | Five_hour_extra -> "5h+"
  | Seven_day_extra -> "7d+"
  | Month -> "30d"
  | Whole_plan -> "plan"
  | Current -> "now"
  | Key_credit -> "key"
  | Key_spend -> "spent"
  | Session -> "sess"
  | Included_credit -> "incl"
  | Purchased_credit -> "paid"
  | Balance -> "bal"
  | Extra_credit -> "extra"
  | Free_requests -> "free"
  | Tool_calls -> "tools"

let pulse_window_short_label = function
  | Wire_account_usage.Window_five_hour -> "5h"
  | Wire_account_usage.Window_seven_day -> "7d"
  | Wire_account_usage.Window_duration_minutes m ->
      if m >= 1440 && m mod 1440 = 0 then Printf.sprintf "%dd" (m / 1440)
      else if m >= 60 && m mod 60 = 0 then Printf.sprintf "%dh" (m / 60)
      else Printf.sprintf "%dm" m
  | Wire_account_usage.Window_own_limit limit -> own_limit_short_label limit
  | Wire_account_usage.Window_provider_label label ->
      Grapheme.truncate_to_width ~max_width:6 (String.trim label)

let pulse_is_window_stale ~now_unix (w : Wire_account_usage.usage_window) =
  match now_unix with
  | Some now -> Wire_account_usage.is_window_reset_elapsed ~now_unix:now w
  | None -> false

let pulse_runtime_metric ~lang ~now_unix ~(rt : Runtime_state.t)
    (acct : Wire_account_usage.account_usage) =
  match acct.cost_state with
  | Format_val.Credit_amount { remaining; total = _; currency } -> (
      match Runtime_accounts_store.account_credit_balances_summary ?now_unix acct with
      | _ :: _ :: _ as bals -> (String.concat " + " bals, Theme.Status_ok)
      | [] | [ _ ] ->
          (Format_val.format_credit_amount ~currency remaining, Theme.Status_ok))
  | Format_val.Overage { in_use } ->
      ( Format_val.format_cost acct.cost_state ~lang
      , if in_use then Theme.Status_active else Theme.Status_ok )
  | Format_val.Amount _ -> (
      let cap_rem =
        match acct.state with
        | Wire_account_usage.Account_reported ws ->
            List.find_map
              (fun (w : Wire_account_usage.usage_window) ->
                match w.utilization with
                | Wire_account_usage.Util_usd { used; limit = Some lim }
                  when Float.is_finite lim && lim > 0.0 ->
                    Some (Float.max 0.0 (lim -. used))
                | Wire_account_usage.Util_usd _
                | Wire_account_usage.Util_credit_balance _
                | Wire_account_usage.Util_fraction _
                | Wire_account_usage.Util_percent _
                | Wire_account_usage.Util_credit_unlimited
                | Wire_account_usage.Util_credit_overage _
                | Wire_account_usage.Util_credit_retracted ->
                    None)
              ws
        | Wire_account_usage.Account_not_reported_since_start
        | Wire_account_usage.Account_reported_no_windows _ ->
            None
      in
      match cap_rem with
      | Some rem -> (Format_val.format_value Format_val.Usd rem, Theme.Status_ok)
      | None ->
          ( Format_val.format_cost acct.cost_state ~lang
            ^ " "
            ^ Say.resolve lang (Say.make ~ko:"사용" ~en:"used")
          , Theme.Status_active ))
  | Format_val.Subscription_zero -> (
      match acct.state with
      | Wire_account_usage.Account_reported ws ->
          let has_unlimited =
            List.exists
              (fun (w : Wire_account_usage.usage_window) ->
                match w.utilization with
                | Wire_account_usage.Util_credit_unlimited -> true
                | Wire_account_usage.Util_fraction _
                | Wire_account_usage.Util_percent _
                | Wire_account_usage.Util_usd _
                | Wire_account_usage.Util_credit_balance _
                | Wire_account_usage.Util_credit_overage _
                | Wire_account_usage.Util_credit_retracted ->
                    false)
              ws
          in
          if has_unlimited then
            (Say.resolve lang (Say.make ~ko:"무제한" ~en:"unlim"), Theme.Status_ok)
          else
            let best_win =
              List.fold_left
                (fun best (w : Wire_account_usage.usage_window) ->
                  if pulse_is_window_stale ~now_unix w then best
                  else
                    match (w.role, w.utilization) with
                    | ( Wire_account_usage.Role_counts_other_use
                      | Wire_account_usage.Role_display_only_credit
                      | Wire_account_usage.Role_unclassified_limit ), _ ->
                        best
                    | Wire_account_usage.Role_gates_model_calls,
                      Wire_account_usage.Util_fraction f
                      when Float.is_finite f ->
                        let pct = Float.max 0.0 (Float.min 100.0 (f *. 100.0)) in
                        (match best with
                         | Some (_, bp) when Float.compare bp pct >= 0 -> best
                         | Some _ | None -> Some (w, pct))
                    | Wire_account_usage.Role_gates_model_calls,
                      Wire_account_usage.Util_percent p ->
                        let pct =
                          Float.max 0.0 (Float.min 100.0 (float_of_int p))
                        in
                        (match best with
                         | Some (_, bp) when Float.compare bp pct >= 0 -> best
                         | Some _ | None -> Some (w, pct))
                    | Wire_account_usage.Role_gates_model_calls,
                      ( Wire_account_usage.Util_fraction _
                      | Wire_account_usage.Util_usd _
                      | Wire_account_usage.Util_credit_balance _
                      | Wire_account_usage.Util_credit_unlimited
                      | Wire_account_usage.Util_credit_overage _
                      | Wire_account_usage.Util_credit_retracted ) ->
                        best)
                None ws
            in
            (match best_win with
             | Some (w, pct) ->
                 let tone =
                   if pct >= 80.0 then Theme.Status_attention
                   else Theme.Status_active
                 in
                 ( Printf.sprintf "%s %.0f%%"
                     (pulse_window_short_label w.kind) pct
                 , tone )
             | None ->
                 ( Format_val.format_cost Format_val.Subscription_zero ~lang
                 , Theme.Status_active ))
      | Wire_account_usage.Account_not_reported_since_start
      | Wire_account_usage.Account_reported_no_windows _ ->
          ( Format_val.format_cost Format_val.Subscription_zero ~lang
          , Theme.Status_active ))
  | Format_val.Unreported -> (
      match Runtime_accounts_store.account_usability rt acct with
      | Runtime_accounts_store.Usable_api_unreported Runtime_accounts_store.Api_local_runtime ->
          (Say.resolve lang (Say.make ~ko:"로컬" ~en:"local"), Theme.Status_ok)
      | Runtime_accounts_store.Usable_api_unreported
          Runtime_accounts_store.Api_no_credential_required ->
          ( Say.resolve lang (Say.make ~ko:"인증 불필요" ~en:"no auth")
          , Theme.Status_ok )
      | Runtime_accounts_store.Usable_api_unreported
          Runtime_accounts_store.Api_client_managed_unreported ->
          ( Say.resolve lang (Say.make ~ko:"미보고" ~en:"unreported")
          , Theme.Status_active )
      | Runtime_accounts_store.Usable_api_unreported Runtime_accounts_store.Api_person_scoped ->
          ( Say.resolve lang (Say.make ~ko:"계정별" ~en:"per-person")
          , Theme.Status_active )
      | Runtime_accounts_store.Usable_api_unreported
          Runtime_accounts_store.Api_configured_unreported ->
          ( Say.resolve lang (Say.make ~ko:"잔액 미보고" ~en:"balance unreported")
          , Theme.Status_active )
      | Runtime_accounts_store.Usable_api_unreported Runtime_accounts_store.Api_key_missing ->
          ( Say.resolve lang (Say.make ~ko:"키 없음" ~en:"no key")
          , Theme.Status_attention )
      | Runtime_accounts_store.Usable_api_unreported
          Runtime_accounts_store.Api_credential_unreported ->
          ( Say.resolve lang (Say.make ~ko:"인증 미보고" ~en:"auth unreported")
          , Theme.Status_historical )
      | Runtime_accounts_store.Usable_api_unreported Runtime_accounts_store.Api_spend_only
      | Runtime_accounts_store.Usable_credit | Runtime_accounts_store.Usable_overage _
      | Runtime_accounts_store.Usable_subscription | Runtime_accounts_store.Held_back _
      | Runtime_accounts_store.No_runtime ->
          (Format_val.format_cost acct.cost_state ~lang, Theme.Status_active))
  | Format_val.Exhausted_zero ->
      (* The last report says the limit is spent, and the server's standing
         holds nothing back (D4): the limit is drawn, not judged. *)
      (Format_val.format_cost acct.cost_state ~lang, Theme.Status_attention)

let has_pulse_runtime_strip (model : Model.t) =
  match Observed.to_option model.runtime.usage_windows with
  | Some { accounts = _ :: _; _ } -> true
  | Some { accounts = []; _ } | None -> false

let render_runtime_usage_strip grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  if Rect.is_empty rect || rect.h < 1 then ()
  else
    let lang = model.lang in
    let rt = model.runtime in
    let bg = Color.of_rgb theme.surface_1 in
    let pri_st = Typography.primary ~bg theme in
    let whisper_st = Typography.whisper ~bg theme in
    let struct_st = Typography.structure ~bg theme in
    let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
    let attn_st = Typography.status ~bg ~bold:true theme Theme.Status_attention in
    Cell_grid.fill_rect ~clip:rect grid ~rect ~style:pri_st ();
    let now_unix =
      if Float.is_finite model.freshness.last_wall_unix
         && model.freshness.last_wall_unix > 0.0
      then Some model.freshness.last_wall_unix
      else None
    in
    let up = Runtime_accounts_store.partition_accounts_by_usability ?now_unix rt in
    let usable =
      up.usable_credits @ up.usable_subscriptions @ up.usable_api_ready
    in
    let usable_n = List.length usable in
    let unusable_n = List.length up.unusable in
    let credit_totals =
      Runtime_accounts_store.summarize_credit_balances_of_partition ?now_unix up
    in
    let inner =
      Rect.make ~x:(rect.x + 1) ~y:rect.y
        ~w:(Int.max 0 (rect.w - 2))
        ~h:1
    in
    if Rect.is_empty inner then ()
    else begin
      let totals_suffix =
        if credit_totals = [] then ""
        else " " ^ Render_util.sep_dot_space ^ String.concat " + " credit_totals
      in
      let hdr_glyph =
        if usable_n > 0 then Glyph.Live_healthy
        else if unusable_n > 0 then Glyph.Warning_triangle
        else Glyph.Live_idle
      in
      let left_hdr =
        Printf.sprintf "%s %s %s%s"
          (Glyph.to_utf8 hdr_glyph)
          (Say.resolve lang (Say.make ~ko:"런타임" ~en:"Runtimes"))
          (Render_util.int_s usable_n) totals_suffix
      in
      let right_hdr =
        if unusable_n > 0 then
          if usable_n = 0 then
            Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "사용 불가 %d · [5]" unusable_n)
                 ~en:(Printf.sprintf "%d unusable · [5]" unusable_n))
          else
            Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "숨김 %d · [5]" unusable_n)
                 ~en:(Printf.sprintf "%d hidden · [5]" unusable_n))
        else "[5]"
      in
      let row_y = inner.y in
      let right_w = Grapheme.display_width right_hdr in
      let right_x = Int.max inner.x (Rect.right inner - right_w) in
      if right_w > 0 && right_x > inner.x then
        ignore
          (Cell_grid.put_text ~clip:inner grid ~x:right_x ~y:row_y
             ~style:whisper_st right_hdr);
      let left_limit = Int.max inner.x (right_x - 2) in
      let left_clip =
        Rect.make ~x:inner.x ~y:row_y ~w:(left_limit - inner.x) ~h:1
      in
      let hdr_adv =
        Cell_grid.put_text ~clip:left_clip grid ~x:inner.x ~y:row_y
          ~style:
            (if usable_n > 0 then ok_st
             else if unusable_n > 0 then attn_st
             else whisper_st)
          (Grapheme.truncate_to_width ~max_width:left_clip.w left_hdr)
      in
      let start_x = inner.x + hdr_adv in
      if usable <> [] && start_x + 6 < left_limit then begin
        let rec draw_items cx remaining_items =
          match remaining_items with
          | [] -> ()
          | acct :: rest ->
              let alias =
                Grapheme.truncate_to_width ~max_width:18
                  (Runtime_accounts_store.account_display_name ~lang rt acct)
              in
              let metric_s, tone =
                pulse_runtime_metric ~lang ~now_unix ~rt acct
              in
              let sep_s = " " ^ Render_util.sep_dot_space in
              let sep_w = Grapheme.display_width sep_s in
              let item_w =
                Grapheme.display_width alias + 1
                + Grapheme.display_width metric_s
              in
              let overflow_reserve = if rest = [] then 0 else 5 in
              if cx + sep_w + item_w + overflow_reserve <= left_limit then begin
                let x0 =
                  cx
                  + Cell_grid.put_text ~clip:left_clip grid ~x:cx ~y:row_y
                      ~style:struct_st sep_s
                in
                let a1 =
                  Cell_grid.put_text ~clip:left_clip grid ~x:x0 ~y:row_y
                    ~style:pri_st (alias ^ " ")
                in
                let m_st = Typography.status ~bg ~bold:true theme tone in
                let a2 =
                  Cell_grid.put_text ~clip:left_clip grid ~x:(x0 + a1) ~y:row_y
                    ~style:m_st metric_s
                in
                draw_items (x0 + a1 + a2) rest
              end
              else
                let more_s = Printf.sprintf " +%d" (List.length remaining_items) in
                let more_st =
                  match tone with
                  | Theme.Status_critical when cx = start_x ->
                      Typography.status ~bg ~bold:true theme Theme.Status_critical
                  | Theme.Status_critical | Theme.Status_ok | Theme.Status_active
                  | Theme.Status_attention | Theme.Status_ai
                  | Theme.Status_historical ->
                      whisper_st
                in
                if cx + Grapheme.display_width more_s <= left_limit then
                  ignore
                    (Cell_grid.put_text ~clip:left_clip grid ~x:cx ~y:row_y
                       ~style:more_st more_s)
        in
        draw_items start_x usable
      end
    end
