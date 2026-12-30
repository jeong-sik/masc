type unit_kind =
  | Count
  | Rate_per_sec
  | Percent
  | Share_percent
  | Milliseconds
  | Bytes
  | Tokens
  | Usd
  | Candles

type cost_state =
  | Amount of float
  | Credit_amount of {
      remaining : float;
      total : float option;
      currency : string;
    }
  | Overage of { in_use : bool }
  | Subscription_zero
  | Exhausted_zero
  | Unreported

let format_compact_number v =
  let abs_v = Float.abs v in
  let sign = if v < 0. then "-" else "" in
  if abs_v >= 1e9 then Printf.sprintf "%s%.1fB" sign (abs_v /. 1e9)
  else if abs_v >= 1e6 then Printf.sprintf "%s%.1fM" sign (abs_v /. 1e6)
  else if abs_v >= 1e3 then Printf.sprintf "%s%.1fk" sign (abs_v /. 1e3)
  else if Float.abs (abs_v -. Float.round abs_v) < 0.005 then
    Printf.sprintf "%s%.0f" sign abs_v
  else Printf.sprintf "%s%.1f" sign abs_v

let format_bytes v =
  let abs_v = Float.abs v in
  let sign = if v < 0. then "-" else "" in
  let kib = 1024. in
  let mib = kib *. 1024. in
  let gib = mib *. 1024. in
  let tib = gib *. 1024. in
  if abs_v >= tib then Printf.sprintf "%s%.1f TiB" sign (abs_v /. tib)
  else if abs_v >= gib then Printf.sprintf "%s%.1f GiB" sign (abs_v /. gib)
  else if abs_v >= mib then Printf.sprintf "%s%.1f MiB" sign (abs_v /. mib)
  else if abs_v >= kib then Printf.sprintf "%s%.1f KiB" sign (abs_v /. kib)
  else Printf.sprintf "%s%.0f B" sign abs_v

let format_ms v =
  let abs_v = Float.abs v in
  let sign = if v < 0. then "-" else "" in
  if abs_v >= 60_000. then Printf.sprintf "%s%.1fm" sign (abs_v /. 60_000.)
  else if abs_v >= 1_000. then Printf.sprintf "%s%.1fs" sign (abs_v /. 1_000.)
  else if abs_v >= 100. then Printf.sprintf "%s%.0fms" sign abs_v
  else Printf.sprintf "%s%.1fms" sign abs_v

(* Below one cent a real charge keeps four significant digits instead of
   reading as $0.00, the same amount the dashboard's formatUsd shows. *)
let format_usd v =
  let sign = if v < 0. then "-" else "" in
  let abs_v = Float.abs v in
  if Float.equal abs_v 0. || abs_v >= 0.01 || not (Float.is_finite abs_v) then
    Printf.sprintf "%s$%.2f" sign abs_v
  else
    let fixed =
      Printf.sprintf "%.*f" (3 - int_of_float (Float.floor (Float.log10 abs_v))) abs_v
    in
    let rec last_kept i =
      if Char.equal fixed.[i] '0' then last_kept (i - 1)
      else if Char.equal fixed.[i] '.' then i - 1
      else i
    in
    Printf.sprintf "%s$%s" sign (String.sub fixed 0 (last_kept (String.length fixed - 1) + 1))

let canonicalize_currency currency =
  let norm = String.uppercase_ascii (String.trim currency) in
  match norm with
  | "" -> None
  | "$" -> Some "USD"
  | "RMB" -> Some "CNY"
  | "CREDIT" -> Some "CREDITS"
  | _ -> Some norm

let format_credit_amount ~currency v =
  let is_small_pos = v > 0.0 && v < 0.01 in
  let v = if Float.equal v 0.0 then 0.0 else v in
  match canonicalize_currency currency with
  | None -> Glyph.to_utf8 Glyph.Missing_unreported
  | Some _ when not (Float.is_finite v) -> Glyph.to_utf8 Glyph.Missing_unreported
  | Some "USD" -> if is_small_pos then "$<0.01" else format_usd v
  | Some "CNY" -> if is_small_pos then "CNY <0.01" else Printf.sprintf "CNY %.2f" v
  | Some "CREDITS" -> if is_small_pos then "<0.01 cr" else Printf.sprintf "%.2f cr" v
  | Some canon ->
      if is_small_pos then Printf.sprintf "<0.01 %s" canon
      else Printf.sprintf "%.2f %s" v canon

let format_milli_candles milli =
  Printf.sprintf "%s%d.%03d C" (if milli < 0 then "-" else "")
    (abs (milli / 1000)) (abs (milli mod 1000))
let format_value unit_kind v =
  if not (Float.is_finite v) then Glyph.to_utf8 Glyph.Missing_unreported
  else
    match unit_kind with
    | Count -> format_compact_number v
    | Rate_per_sec -> format_compact_number v ^ "/s"
    | Percent -> Printf.sprintf "%.1f%%" v
    | Share_percent ->
      if v < 0. || v > 100. then Glyph.to_utf8 Glyph.Missing_unreported
      else if v > 0. && v < 0.01 then "<0.01%"
      else if v > 99.99 && v < 100. then ">99.99%"
      else
        let text = Printf.sprintf "%.2f" v in
        (if String.ends_with ~suffix:"0" text
         then String.sub text 0 (String.length text - 1) else text) ^ "%"
    | Milliseconds -> format_ms v
    | Bytes -> format_bytes v
    | Tokens -> format_compact_number v ^ " tok"
    | Usd -> format_usd v
    | Candles -> Printf.sprintf "%.3f C" v

let unreported_label =
  Say.make ~ko:"? 미보고" ~en:"? Unreported"

let failed_label =
  Say.make ~ko:"✕ 오류" ~en:"✕ Error"

let sub_zero_label =
  Say.make ~ko:"$0 구독" ~en:"$0 Sub"

let exhausted_zero_label =
  Say.make ~ko:"$0 소진" ~en:"$0 Exhausted"

let format_observed unit_kind obs ~lang =
  match obs with
  | Observed.Loading _ -> Glyph.to_utf8 Glyph.Ellipsis
  | Observed.Absent -> Glyph.to_utf8 Glyph.Missing_absent
  | Observed.Unreported -> Say.resolve lang unreported_label
  | Observed.Failed _ -> Say.resolve lang failed_label
  | Observed.Value { data; freshness = _; observed_at = _; reading = _ } as obs ->
      let formatted = format_value unit_kind data in
      if Observed.is_stale obs then
        Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Transport_stale) formatted
      else formatted

let title_with_count title = function
  | Observed.Value { data = count; _ } -> Printf.sprintf "%s (%d)" title count
  | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
      title

let overage_active_label =
  Say.make ~ko:"추가 크레딧 사용 중" ~en:"Overage active"

let overage_ready_label =
  Say.make ~ko:"추가 크레딧 대기" ~en:"Overage ready"

let format_cost state ~lang =
  match state with
  | Amount v -> format_value Usd v
  | Credit_amount { remaining; total = _; currency } ->
      format_credit_amount ~currency remaining
  | Overage { in_use = true } -> Say.resolve lang overage_active_label
  | Overage { in_use = false } -> Say.resolve lang overage_ready_label
  | Subscription_zero -> Say.resolve lang sub_zero_label
  | Exhausted_zero -> Say.resolve lang exhausted_zero_label
  | Unreported -> Say.resolve lang unreported_label

let format_delta_pct pct =
  if not (Float.is_finite pct) then Glyph.to_utf8 Glyph.Missing_unreported
  else if pct > 0.05 then
    Printf.sprintf "%s+%.1f%%" (Glyph.to_utf8 Glyph.Delta_up) pct
  else if pct < -0.05 then
    Printf.sprintf "%s-%.1f%%" (Glyph.to_utf8 Glyph.Delta_down) (Float.abs pct)
  else Printf.sprintf "%s0.0%%" (Glyph.to_utf8 Glyph.Delta_flat)

let format_duration_s seconds =
  if not (Float.is_finite seconds) || seconds < 0. then
    Glyph.to_utf8 Glyph.Missing_unreported
  else
    let total = int_of_float seconds in
    if total < 60 then Printf.sprintf "%ds" total
    else if total < 3600 then
      let m = total / 60 and s = total mod 60 in
      if s = 0 then Printf.sprintf "%dm" m else Printf.sprintf "%dm%ds" m s
    else if total < 86400 then
      let h = total / 3600 and m = (total mod 3600) / 60 in
      if m = 0 then Printf.sprintf "%dh" h else Printf.sprintf "%dh%02dm" h m
    else
      let d = total / 86400 and h = (total mod 86400) / 3600 in
      if h = 0 then Printf.sprintf "%dd" d else Printf.sprintf "%dd%dh" d h

let format_age_short ~now_unix ts_unix =
  if
    (not (Float.is_finite now_unix))
    || (not (Float.is_finite ts_unix))
    || now_unix <= 0.0
    || ts_unix <= 0.0
  then Glyph.to_utf8 Glyph.Missing_absent
  else
    let delta = Float.max 0.0 (now_unix -. ts_unix) in
    if delta < 5.0 then "now" else format_duration_s delta

let format_relative_age ~now_unix ~at_unix =
  if
    (not (Float.is_finite now_unix))
    || (not (Float.is_finite at_unix))
    || now_unix <= 0.0
    || at_unix <= 0.0
  then None
  else
    let diff = Float.max 0.0 (now_unix -. at_unix) in
    Some (format_duration_s diff)

let format_ago ~now_unix ts ~lang =
  match format_relative_age ~now_unix ~at_unix:ts with
  | None -> Glyph.to_utf8 Glyph.Missing_absent
  | Some age -> Say.resolve lang (Say.make ~ko:(age ^ " 전") ~en:(age ^ " ago"))

let format_due ~now_unix ts ~lang =
  if ts >= now_unix then
    (* The time left is the age that now has at [ts]. *)
    match format_relative_age ~now_unix:ts ~at_unix:now_unix with
    | None -> Glyph.to_utf8 Glyph.Missing_absent
    | Some left -> Say.resolve lang (Say.make ~ko:(left ^ " 뒤") ~en:("in " ^ left))
  else
    match format_relative_age ~now_unix ~at_unix:ts with
    | None -> Glyph.to_utf8 Glyph.Missing_absent
    | Some late -> Say.resolve lang (Say.make ~ko:(late ^ " 늦음") ~en:(late ^ " late"))

let format_hhmm_opt ?(tz_offset_sec = 0) ts =
  if (not (Float.is_finite ts)) || ts <= 0.0 then None
  else
    let secs =
      Int64.add (Int64.of_float (Float.floor ts)) (Int64.of_int tz_offset_sec)
    in
    let day_s =
      let r = Int64.rem secs 86400L in
      Int64.to_int (if Int64.compare r 0L < 0 then Int64.add r 86400L else r)
    in
    let h = day_s / 3600 in
    let m = (day_s mod 3600) / 60 in
    Some (Printf.sprintf "%02d:%02d" h m)
