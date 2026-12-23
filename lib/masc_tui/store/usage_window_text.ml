open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol

let compact_label = function
  | Wire_runtime.Window_five_hour -> "5h"
  | Wire_runtime.Window_seven_day -> "7d"
  | Wire_runtime.Window_duration_minutes m ->
      if m >= 1440 && m mod 1440 = 0 then Printf.sprintf "%dd" (m / 1440)
      else if m >= 60 && m mod 60 = 0 then Printf.sprintf "%dh" (m / 60)
      else Printf.sprintf "%dm" m
  | Wire_runtime.Window_provider_label s -> (
      match Wire_runtime.classify_window_provider_label s with
      | Wire_runtime.Window_label_session -> "sess"
      | Wire_runtime.Window_label_weekly -> "7d"
      | Wire_runtime.Window_label_daily -> "24h"
      | Wire_runtime.Window_label_monthly -> "1mo"
      | Wire_runtime.Window_label_other raw ->
          Grapheme.truncate_to_width ~max_width:6
            (Text_util.sanitize_single_line raw))

let used_pct (w : Wire_runtime.usage_window) =
  match w.utilization with
  | Wire_runtime.Util_fraction f ->
      Some (Float.max 0.0 (Float.min 100.0 (f *. 100.0)))
  | Wire_runtime.Util_percent p ->
      Some (Float.max 0.0 (Float.min 100.0 (float_of_int p)))
  | Wire_runtime.Util_credit_unlimited
  | Wire_runtime.Util_credit_overage _ -> None
  | Wire_runtime.Util_usd _
  | Wire_runtime.Util_credit_balance _
  | Wire_runtime.Util_credit_retracted ->
      None

let format_used_pct pct =
  if pct > 99.0 && pct < 100.0 then ">99%"
  else if pct > 0.0 && pct < 1.0 then "<1%"
  else Printf.sprintf "%.0f%%" pct
