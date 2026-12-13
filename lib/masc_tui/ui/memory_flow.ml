open Masc_tui_core
open Masc_tui_term

type revision_tick = {
  rev : int;
  at_unix : float;
  added : int;
  removed : int;
}

type window_kind =
  | Window_24h
  | Window_7d
  | Window_30d
  | Window_revs of { from_rev : int; to_rev : int }

type chart_mode =
  | Flow_io
  | Net_total

type input = {
  revisions : revision_tick list;
  from_unix : float option;
  to_unix : float option;
  end_total : int option;
  is_world : bool;
  window : window_kind;
}

type built = {
  spec : Chart.Spec.t;
  subtitle : Say.t option;
  observed_count : int;
}

let toggle_mode = function
  | Flow_io -> Net_total
  | Net_total -> Flow_io

let mode_label = function
  | Flow_io -> Say.make ~ko:"유입/유출 ▲▼" ~en:"Flow ▲/▼"
  | Net_total -> Say.make ~ko:"순 총량" ~en:"Net Total"

let chart_height_for ~avail_h =
  if avail_h >= 15 then 7
  else if avail_h >= 6 then 2
  else 0

let time_window_of_kind = function
  | Window_24h -> Chart.Time_window.Last_24h
  | Window_7d -> Chart.Time_window.Last_7d
  | Window_30d -> Chart.Time_window.Last_30d
  | Window_revs { from_rev; to_rev } ->
      Chart.Time_window.Rev_span { from_rev; to_rev }

let window_duration_s = function
  | Window_24h -> 86400.0
  | Window_7d -> 7.0 *. 86400.0
  | Window_30d -> 30.0 *. 86400.0
  | Window_revs _ -> 0.0

let bucket_count_for = function
  | Window_24h -> 24
  | Window_7d -> 28
  | Window_30d -> 30
  | Window_revs { from_rev; to_rev } -> 1 + Int.min 47 (to_rev - from_rev)

let in_range (inp : input) (row : revision_tick) =
  match inp.window with
  | Window_revs { from_rev; to_rev } ->
      0 <= from_rev && from_rev <= row.rev && row.rev <= to_rev
  | Window_24h | Window_7d | Window_30d ->
      match inp.from_unix, inp.to_unix with
      | Some lo, Some hi when Float.is_finite lo && Float.is_finite hi && lo < hi ->
          (* World transmits whole seconds. Its first event can be in
             the same second as a fractional lower bound. *)
          let lo = if inp.is_world then Float.floor lo else lo in
          lo <= row.at_unix && row.at_unix <= hi
      | None, _ | _, None -> true
      | Some _, Some _ -> false

(* Split an inclusive range into n buckets. The first offset in bucket i
   is ceil((span + 1) * i / n). Split the quotient before multiplying so
   even 0..max_int is representable. Only 0 <= i < n <= 48 is needed. *)
let revision_bucket ~span ~n offset =
  let first i = span / n * i + ((span mod n + 1) * i + n - 1) / n in
  let rec locate lo hi =
    if hi <= lo + 1 then lo
    else
      let mid = (lo + hi) / 2 in
      if offset < first mid then locate lo mid else locate mid hi
  in
  locate 0 n

let finite_pos = Memory_instant.known

let resolve_time_bounds ~now_unix (inp : input) (valid : revision_tick list) =
  match inp.from_unix, inp.to_unix with
  | Some a, Some b when Float.is_finite a && Float.is_finite b && b > a -> (a, b)
  | _ -> (
      match inp.window with
      | Window_revs _ -> (0., 0.)
      | Window_24h | Window_7d | Window_30d ->
          let dur = window_duration_s inp.window in
          let max_tick =
            List.fold_left
              (fun acc (r : revision_tick) -> Float.max acc r.at_unix)
              0.0 valid
          in
          let hi =
            if finite_pos now_unix then Float.max now_unix max_tick
            else if finite_pos max_tick then max_tick
            else dur
          in
          (Float.max 0.0 (hi -. dur), hi))

let sample_of_int n =
  if n <= 0 then Chart.Series.Zero else Chart.Series.Value (float_of_int n)

let stats_of_array (arr : int array) =
  let n = Array.length arr in
  if n = 0 then (Observed.absent, Observed.absent, Observed.absent)
  else
    let sum = ref 0. in
    let peak = ref 0 in
    for i = 0 to n - 1 do
      let v = arr.(i) in
      sum := !sum +. Float.of_int v;
      if v > !peak then peak := v
    done;
    let cur = float_of_int arr.(n - 1) in
    let pk = float_of_int !peak in
    let avg = !sum /. float_of_int n in
    ( Observed.known ~observed_at:Clock.Mono.zero cur
    , Observed.known ~observed_at:Clock.Mono.zero pk
    , Observed.known ~observed_at:Clock.Mono.zero avg )

let balances (inp : input) total rows =
  let module Balance = Memory_balance_laws in
  let nonnegative (r : revision_tick) = r.rev >= 0 && r.added >= 0 && r.removed >= 0 in
  let rec consistent previous = function
    | [] -> true
    | (row : revision_tick) :: rest ->
        nonnegative row &&
        (row.rev <> previous || (not inp.is_world && row.added = 0 && row.removed = 0))
        && consistent row.rev rest
  in
  if total < 0 || not (consistent (-1) rows) then None
  else
    let newest_first = List.rev_map (fun (r : revision_tick) ->
      { Balance.revision = r.rev; placed = finite_pos r.at_unix && in_range inp r;
        added = r.added; removed = r.removed }) rows in
    Balance.reconstruct Int.max_int total newest_first

let build ~now_unix ~mode (inp : input) =
  let ordered =
    List.stable_sort (fun (a : revision_tick) (b : revision_tick) ->
      let tc = Float.compare a.at_unix b.at_unix in
      if tc <> 0 then tc else Int.compare a.rev b.rev) inp.revisions
  in
  (* Individual dated changes survive an incomplete timeline. The total
     needs every change in order, even when just one point can be dated. *)
  let valid, balance, incomplete =
    match mode with
    | Flow_io ->
      List.filter (fun (r : revision_tick) -> finite_pos r.at_unix && in_range inp r) ordered, None, false
    | Net_total ->
      match Option.bind inp.end_total (fun n -> balances inp n ordered) with
      | Some _ as series -> ordered, series, false
      | None -> [], None, true
  in
  let observed_count = List.length valid in
  let window = match inp.window, valid with
    | Window_revs _, [only] ->
      Chart.Time_window.Rev_span {from_rev = only.rev; to_rev = only.rev}
    | (Window_revs _ | Window_24h | Window_7d | Window_30d), _ ->
      time_window_of_kind inp.window
  in
  let subtitle =
    match valid with
    | [] when incomplete ->
        Some (Say.make ~ko:"구간 끝의 총량이나 변경 기록을 확인할 수 없습니다."
                ~en:"Missing end count or incomplete changes for this window.")
    | [] ->
        Some
          (Say.make
             ~ko:"창 내 관측 리비전 없음 · [w] 창 확대"
             ~en:"No observed revisions in window · [w] expand window")
    | [ single ] ->
        Some
          (Say.make
             ~ko:(Printf.sprintf "관측 리비전 1건 (r%d)" single.rev)
             ~en:(Printf.sprintf "1 observed revision (r%d)" single.rev))
    | _ :: _ :: _ -> None
  in
  let hotkey_hint = Some "[M]" in
  let title =
    match mode with
    | Flow_io ->
        Say.make ~ko:"기억 흐름 ▲/▼" ~en:"Memory Flow ▲/▼"
    | Net_total ->
        if inp.is_world then
          Say.make ~ko:"기억 총량 (주장)" ~en:"Memory Net Total (claims)"
        else
          Say.make ~ko:"기억 총량 (사실)" ~en:"Memory Net Total (facts)"
  in
  match observed_count with
  | 0 ->
      let empty_series label gradient : Chart.Series.t =
        {
          label;
          unit = Format_val.Count;
          gradient;
          samples = [||];
          current = Observed.absent;
          peak = Observed.absent;
          avg = Observed.absent;
          delta_pct = None;
        }
      in
      let kind =
        match mode with
        | Flow_io ->
            Chart.Spec.Dual_inverted
              {
                upper =
                  empty_series
                    (Say.make ~ko:"+추가" ~en:"+Added")
                    Chart.Gradient.Efficiency;
                lower =
                  empty_series
                    (Say.make ~ko:"-제거" ~en:"-Removed")
                    Chart.Gradient.Warm_flow;
                scale = Chart.Scale.Synced_pair;
                window;
              }
        | Net_total ->
            Chart.Spec.Time_series
              {
                series =
                  empty_series
                    (Say.make ~ko:"총량" ~en:"Total")
                    Chart.Gradient.Ai_flow;
                scale = Chart.Scale.Auto_ceil { floor = 0.0; nice_step = true };
                window;
              }
      in
      {
        spec = { Chart.Spec.title; kind; hotkey_hint };
        subtitle;
        observed_count = 0;
      }
  | _ ->
      let n_buckets = match inp.window, valid with
        | Window_revs _, [_] -> 1
        | (Window_revs _ | Window_24h | Window_7d | Window_30d), _ -> bucket_count_for inp.window in
      let bucket : revision_tick -> int =
        match inp.window with
        | Window_revs { from_rev; to_rev } ->
            let span = to_rev - from_rev in
            fun r -> revision_bucket ~span ~n:n_buckets (r.rev - from_rev)
        | Window_24h | Window_7d | Window_30d ->
            let t_start, t_end = resolve_time_bounds ~now_unix inp valid in
            let span = t_end -. t_start in
            fun r ->
              let ratio = (r.at_unix -. t_start) /. span in
              let clamped = Float.max 0.0 (Float.min 1.0 ratio) in
              Int.min (n_buckets - 1) (int_of_float (clamped *. float_of_int n_buckets))
      in
      let kind =
        match balance with
        | None ->
            let added_b = Array.make n_buckets 0 in
            let removed_b = Array.make n_buckets 0 in
            List.iter (fun r ->
              let i = bucket r in
              added_b.(i) <- added_b.(i) + Int.max 0 r.added;
              removed_b.(i) <- removed_b.(i) + Int.max 0 r.removed) valid;
            let up_cur, up_pk, up_avg = stats_of_array added_b in
            let dn_cur, dn_pk, dn_avg = stats_of_array removed_b in
            Chart.Spec.Dual_inverted
              {
                upper =
                  {
                    label = Say.make ~ko:"+추가" ~en:"+Added";
                    unit = Format_val.Count;
                    gradient = Chart.Gradient.Efficiency;
                    samples = Array.map sample_of_int added_b;
                    current = up_cur;
                    peak = up_pk;
                    avg = up_avg;
                    delta_pct = None;
                  };
                lower =
                  {
                    label = Say.make ~ko:"-제거" ~en:"-Removed";
                    unit = Format_val.Count;
                    gradient = Chart.Gradient.Warm_flow;
                    samples = Array.map sample_of_int removed_b;
                    current = dn_cur;
                    peak = dn_pk;
                    avg = dn_avg;
                    delta_pct = None;
                  };
                scale = Chart.Scale.Synced_pair;
                window;
              }
        | Some (opening, posts) ->
            (* The proof gives one count per change in time order. A
               bucket closes on its last change. Empty buckets carry
               the preceding balance without repeating the arithmetic. *)
            let placed = Array.make n_buckets None in
            let posts = Array.of_list posts in
            List.iteri (fun i row -> placed.(bucket row) <- Some posts.(i)) valid;
            let running = ref opening in
            let stock = Array.map (fun value ->
              running := Option.value ~default:!running value;
              !running) placed in
            let cur, pk, avg = stats_of_array stock in
            let delta_pct =
              let first = stock.(0) in
              let last = stock.(n_buckets - 1) in
              if n_buckets > 1 && first > 0 then
                Some (100.0 *. float_of_int (last - first) /. float_of_int first)
              else None
            in
            Chart.Spec.Time_series
              {
                series =
                  {
                    label = Say.make ~ko:"총량" ~en:"Total";
                    unit = Format_val.Count;
                    gradient = Chart.Gradient.Ai_flow;
                    samples = Array.map sample_of_int stock;
                    current = cur;
                    peak = pk;
                    avg;
                    delta_pct;
                  };
                scale = Chart.Scale.Auto_ceil { floor = 0.0; nice_step = true };
                window;
              }
      in
      {
        spec = { Chart.Spec.title; kind; hotkey_hint };
        subtitle;
        observed_count;
      }

let end_label = Say.make ~ko:"구간 끝" ~en:"End"

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ~caps ~lang ~now_unix ~mode
    inp =
  if Rect.is_empty rect then ()
  else
    let built = build ~now_unix ~mode inp in
    let bg = Color.of_rgb theme.surface_1 in
    match built.observed_count, built.subtitle with
    | 0, Some notice ->
        (* Honest empty state with title row + whisper notice, zero synthetic plot *)
        let hdr =
          Printf.sprintf "%s  %s"
            (Say.resolve lang built.spec.title)
            (Say.resolve lang (mode_label mode))
        in
        ignore
          (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:rect.y
             ~style:(Typography.structure ~bg ~bold:true theme)
             (Grapheme.truncate_to_width ~max_width:rect.w hdr));
        if rect.h >= 2 then begin
          let msg = Say.resolve lang notice in
          let mid_y = rect.y + Int.max 1 (rect.h / 2) in
          let fit = Grapheme.truncate_to_width ~max_width:rect.w msg in
          let cx =
            rect.x + Int.max 0 ((rect.w - Grapheme.display_width fit) / 2)
          in
          ignore
            (Cell_grid.put_text ~clip:rect grid ~x:cx ~y:mid_y
               ~style:(Typography.whisper ~bg theme)
               fit)
        end
    | 1, Some sub when rect.h >= 3 ->
        let chart_r =
          Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:(rect.h - 1)
        in
        ignore
          (Chart.draw grid ~end_label ~rect:chart_r ~theme ~caps ~lang ~show_title:true
             built.spec);
        let sub_txt = Say.resolve lang sub in
        ignore
          (Cell_grid.put_text ~clip:rect grid ~x:rect.x
             ~y:(Rect.bottom rect - 1)
             ~style:(Typography.whisper ~bg theme)
             (Grapheme.truncate_to_width ~max_width:rect.w sub_txt))
    | _ ->
        ignore
          (Chart.draw grid ~end_label ~rect ~theme ~caps ~lang ~show_title:true built.spec)

type merge_tick = {
  rev : int;
  at_unix : float;
  consolidated : int;
  removed_or_invalidated : int;
}

type merge_velocity_input = {
  ticks : merge_tick list;
  from_unix : float option;
  to_unix : float option;
  window : window_kind;
}

let merge_velocity_height_for ~avail_w ~avail_h =
  if avail_w < 36 then 0
  else if avail_h >= 15 then 7
  else if avail_h >= 14 then 6
  else 0

let used_rows_for_chart_mode ~rect_h = function
  | Chart.Render_mode.Dual_mirror_chart { half_rows; _ } ->
      let has_zero_line = (2 * half_rows) + 3 <= rect_h in
      let plot_end = 1 + (2 * half_rows) + (if has_zero_line then 1 else 0) in
      if plot_end < rect_h then plot_end + 1
      else Int.min rect_h plot_end
  | Chart.Render_mode.Inline_sparkline _ -> Int.min 2 rect_h
  | Chart.Render_mode.Numeric_delta_pill -> Int.min 1 rect_h
  | Chart.Render_mode.Full_area_chart _
  | Chart.Render_mode.Half_block_gauge _ ->
      rect_h

let build_merge_velocity ~now_unix (inp : merge_velocity_input) : built =
  let mapped_revs =
    List.map
      (fun (t : merge_tick) : revision_tick ->
        {
          rev = t.rev;
          at_unix = t.at_unix;
          added = t.consolidated;
          removed = t.removed_or_invalidated;
        })
      inp.ticks
  in
  let base =
    build ~now_unix ~mode:Flow_io
      ({
         revisions = mapped_revs;
         from_unix = inp.from_unix;
         to_unix = inp.to_unix;
         end_total = None;
         is_world = false;
         window = inp.window;
       }
        : input)
  in
  let kind =
    match base.spec.kind with
    | Chart.Spec.Dual_inverted { upper; lower; scale; window } ->
        Chart.Spec.Dual_inverted
          {
            upper =
              {
                upper with
                label = Say.make ~ko:"⊕병합·수정" ~en:"Merge/Rev";
                gradient = Chart.Gradient.Ai_flow;
              };
            lower =
              {
                lower with
                label = Say.make ~ko:"-제거·무효" ~en:"Drop/Inv";
                gradient = Chart.Gradient.Warm_flow;
              };
            scale;
            window;
          }
    | (Chart.Spec.Time_series _ | Chart.Spec.Ratio_gauge _ | Chart.Spec.Stacked_bar _) as other ->
        other
  in
  {
    base with
    spec =
      {
        Chart.Spec.title =
          Say.make ~ko:"병합·정리 추이 ⊕/▼" ~en:"Merge & Prune Velocity ⊕/▼";
        kind;
        hotkey_hint = None;
      };
  }

let draw_merge_velocity grid ~(rect : Rect.t) ~(theme : Theme.t) ~caps ~lang
    ~now_unix inp =
  if Rect.is_empty rect then 0
  else
    let built = build_merge_velocity ~now_unix inp in
    let bg = Color.of_rgb theme.surface_1 in
    match built.observed_count, built.subtitle with
    | 0, Some notice ->
        ignore
          (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:rect.y
             ~style:(Typography.structure ~bg ~bold:true theme)
             (Grapheme.truncate_to_width ~max_width:rect.w
                (Say.resolve lang built.spec.title)));
        if rect.h >= 2 then begin
          ignore
            (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:(rect.y + 1)
               ~style:(Typography.whisper ~bg theme)
               (Grapheme.truncate_to_width ~max_width:rect.w
                  (Say.resolve lang notice)));
          2
        end
        else 1
    | 1, Some sub when rect.h >= 3 ->
        let chart_r = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:(rect.h - 1) in
        let mode =
          Chart.draw grid ~end_label ~rect:chart_r ~theme ~caps ~lang ~show_title:true
            built.spec
        in
        let chart_rows = used_rows_for_chart_mode ~rect_h:chart_r.h mode in
        let sub_y = rect.y + Int.min (rect.h - 1) chart_rows in
        ignore
          (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:sub_y
             ~style:(Typography.whisper ~bg theme)
             (Grapheme.truncate_to_width ~max_width:rect.w (Say.resolve lang sub)));
        sub_y - rect.y + 1
    | _ ->
        let mode =
          Chart.draw grid ~end_label ~rect ~theme ~caps ~lang ~show_title:true built.spec
        in
        used_rows_for_chart_mode ~rect_h:rect.h mode
