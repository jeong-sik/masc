open Masc_tui_core

module Time_window = struct
  type t =
    | Last_1h
    | Last_24h
    | Last_7d
    | Last_14d
    | Last_30d
    | Next_7d
    | Rev_span of { from_rev : int; to_rev : int }

  let label = function
    | Last_1h -> "1h"
    | Last_24h -> "24h"
    | Last_7d -> "7d"
    | Last_14d -> "14d"
    | Last_30d -> "30d"
    | Next_7d -> "7d forecast"
    | Rev_span { from_rev; to_rev } -> Printf.sprintf "r%d..r%d" from_rev to_rev

  let ticks ?(now = "now") = function
    | Last_1h -> ("-1h", "-30m", now)
    | Last_24h -> ("-24h", "-12h", now)
    | Last_7d -> ("-7d", "-3.5d", now)
    | Last_14d -> ("-14d", "-7d", now)
    | Last_30d -> ("-30d", "-15d", now)
    | Next_7d -> ("now", "+3.5d", "+7d")
    | Rev_span { from_rev; to_rev } ->
        let rev = Printf.sprintf "r%d" in
        (rev from_rev, rev (from_rev + ((to_rev - from_rev) / 2)), rev to_rev)
end

module Gradient = struct
  type t = Theme.gradient_kind =
    | Thermal
    | Cool_flow
    | Warm_flow
    | Efficiency
    | Ai_flow
end

module Scale = struct
  type t = Rounded | Highest | Up_to of float
  type pair = Shared | Each of { upper : t; lower : t }

  let round_up value =
    let power = 10.0 ** Float.floor (Float.log10 value) in
    let steps = value /. power in
    let round_steps =
      if steps <= 1.0 then 1.0
      else if steps <= 2.0 then 2.0
      else if steps <= 5.0 then 5.0
      else 10.0
    in
    round_steps *. power

  let ceiling t ~highest =
    let highest = if highest > 0.0 then highest else 1.0 in
    match t with
    | Rounded -> round_up highest
    | Highest -> highest
    | Up_to value -> value

  let ceilings pair ~upper ~lower =
    match pair with
    | Shared ->
        let shared = ceiling Rounded ~highest:(Float.max upper lower) in
        (shared, shared)
    | Each scale -> (ceiling scale.upper ~highest:upper, ceiling scale.lower ~highest:lower)
end

module Series = struct
  type sample =
    | Unread
    | Absent
    | Zero
    | Value of float

  type t = {
    label : Say.t;
    unit : Format_val.unit_kind;
    gradient : Gradient.t;
    samples : sample array;
    current : float Observed.t;
    peak : float Observed.t;
    avg : float Observed.t;
    delta_pct : float option;
  }

  let is_nonneg_finite v = Float.is_finite v && v >= 0.0

  let sample v =
    if not (is_nonneg_finite v) then Absent
    else if v = 0.0 then Zero
    else Value v

  let measured_value = function
    | Zero -> Some 0.0
    | Value v when is_nonneg_finite v -> Some v
    | Value _ | Absent | Unread -> None

  let stats ~observed_at samples =
    let known = Observed.known ~observed_at in
    let current =
      match Array.length samples with
      | 0 -> Observed.absent
      | n -> (
          match samples.(n - 1) with
          | Unread -> Observed.unreported
          | (Zero | Value _ | Absent) as last ->
              Option.fold ~none:Observed.absent ~some:known (measured_value last))
    in
    let add (count, peak, avg) sample =
      match measured_value sample with
      | None -> (count, peak, avg)
      | Some v ->
          let count = count + 1 in
          (count, Float.max peak v, avg +. ((v -. avg) /. Float.of_int count))
    in
    match Array.fold_left add (0, 0.0, 0.0) samples with
    | 0, _, _ -> (current, Observed.absent, Observed.absent)
    | _, peak, avg -> (current, known peak, known avg)

  let measured ~observed_at ~label ~unit ~gradient samples =
    let current, peak, avg = stats ~observed_at samples in
    { label; unit; gradient; samples; current; peak; avg; delta_pct = None }

  let highest samples =
    Array.fold_left
      (fun highest sample ->
        Option.fold ~none:highest ~some:(Float.max highest) (measured_value sample))
      0.0 samples

  let all_unread samples =
    Array.length samples > 0
    && Array.for_all
         (function Unread -> true | Absent | Zero | Value _ -> false)
         samples

  let has_data samples =
    Array.exists (function Zero | Value _ -> true | Unread | Absent -> false) samples

  let dot_level ~dots ~ceiling sample =
    match measured_value sample with
    | None -> 0
    | Some 0.0 -> 1
    | Some v ->
        let share = Float.min 1.0 (v /. ceiling) in
        let above_zero = dots - 1 in
        1 + Int.max 1 (Float.to_int (Float.round (share *. Float.of_int above_zero)))

  let merge_bucket a b =
    match (a, b) with
    | Value x, Value y -> Value (Float.max x y)
    | Value x, (Zero | Absent | Unread) -> Value x
    | (Zero | Absent | Unread), Value y -> Value y
    | Zero, (Zero | Absent | Unread) -> Zero
    | (Absent | Unread), Zero -> Zero
    | Absent, (Absent | Unread) -> Absent
    | Unread, Absent -> Absent
    | Unread, Unread -> Unread

  let interpolate_pair ~t a b =
    match (a, b) with
    | Value x, Value y when is_nonneg_finite x && is_nonneg_finite y ->
        let v = x +. (t *. (y -. x)) in
        if v <= 0.0 then Zero else Value v
    | Value x, Zero when is_nonneg_finite x ->
        let v = x *. (1.0 -. t) in
        if v <= 0.0 then Zero else Value v
    | Zero, Value y when is_nonneg_finite y ->
        let v = y *. t in
        if v <= 0.0 then Zero else Value v
    | Zero, Zero -> Zero
    | (Value _ | Zero | Absent | Unread), (Value _ | Zero | Absent | Unread) ->
        if t < 0.5 then a else b

  let resample ~len samples =
    let len = Int.max 0 len in
    let n = Array.length samples in
    if len = 0 then [||]
    else if n = 0 then Array.make len Absent
    else if n = len then Array.copy samples
    else if n = 1 then
      Array.init len (fun i ->
          if i = len - 1 then samples.(0) else Absent)
    else if n < len then
      let denom = float_of_int (len - 1) in
      let max_idx = float_of_int (n - 1) in
      Array.init len (fun i ->
          if i = 0 then samples.(0)
          else if i = len - 1 then samples.(n - 1)
          else
            let pos = float_of_int i *. max_idx /. denom in
            let lo =
              Int.max 0 (Int.min (n - 2) (int_of_float (Float.floor pos)))
            in
            let hi = lo + 1 in
            let t = Float.max 0.0 (Float.min 1.0 (pos -. float_of_int lo)) in
            interpolate_pair ~t samples.(lo) samples.(hi))
    else
      Array.init len (fun bucket ->
          let lo = (bucket * n) / len in
          let hi = Int.max (lo + 1) (((bucket + 1) * n) / len) in
          let hi = Int.min n hi in
          let acc = ref samples.(lo) in
          for idx = lo + 1 to hi - 1 do
            acc := merge_bucket !acc samples.(idx)
          done;
          !acc)
end

module Spec = struct
  type kind =
    | Time_series of { series : Series.t; scale : Scale.t; window : Time_window.t }
    | Dual_inverted of {
        upper : Series.t;
        lower : Series.t;
        scale : Scale.pair;
        window : Time_window.t;
      }
    | Ratio_gauge of {
        used : float Observed.t;
        limit : float Observed.t;
        unit : Format_val.unit_kind;
        gradient : Gradient.t;
        reset_hint : Say.t option;
      }
    | Stacked_bar of {
        segments : (Say.t * float * Theme.status_token) list;
        total_label : Say.t;
        unit : Format_val.unit_kind;
      }

  type t = { title : Say.t; kind : kind; hotkey_hint : string option }
end
