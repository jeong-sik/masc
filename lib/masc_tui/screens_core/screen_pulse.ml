open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

let small_int_lut = Array.init 100 Int.to_string

let[@inline] int_s n =
  if n >= 0 && n < 100 then Array.unsafe_get small_int_lut n
  else Int.to_string n

let small_pad2_lut =
  Array.init 100 (fun n ->
      if n < 10 then Int.to_string n ^ " " else Int.to_string n)

let[@inline] int_pad2_s n =
  if n >= 0 && n < 100 then Array.unsafe_get small_pad2_lut n
  else Int.to_string n

let buckets_hdr_str =
  Glyph.to_utf8 Glyph.Action_required ^ "  " ^ Glyph.to_utf8 Glyph.Live_working
  ^ "  " ^ Glyph.to_utf8 Glyph.Live_healthy ^ "  "
  ^ Glyph.to_utf8 Glyph.Live_failing

let sep_dot_space = Glyph.to_utf8 Glyph.Separator_dot ^ " "

(* ---------- Shared Pulse Selectors & Formatters ---------- *)

let attention_items_for_grouping (m : Model.t) =
  List.map
    (fun (e : Attention.entry) : Wire_fleet.attention_item ->
      let bucket =
        match e.kind with
        | Health.Pending_ask _ -> Wire_fleet.Bucket_asks
        | Health.Held_tool_approval _ -> Wire_fleet.Bucket_approvals
        | Health.Goal_confirmation _ -> Wire_fleet.Bucket_confirmations
      in
      {
        Wire_fleet.id = e.id;
        bucket;
        kind = e.kind;
        title = e.title;
        summary = e.summary;
        created_at_unix = e.created_at_unix;
        keeper = e.keeper;
      })
    m.attention.items

let company_groups_for_pulse (m : Model.t) =
  let attn_items = attention_items_for_grouping m in
  let keeper_costs_24h = Runtime_store.keeper_costs_24h_assoc m.runtime in
  Fleet_store.company_groups_with_costs ~attention:attn_items
    ~now_unix:m.freshness.last_wall_unix ~keeper_costs_24h m.fleet

let sparkline_samples_of_floats (xs : float list) =
  match xs with
  | [] -> [||]
  | _ ->
      let arr = Array.of_list xs in
      Array.map
        (fun v ->
          if not (Float.is_finite v) then Chart.Series.Unread
          else if v <= 0.0 then Chart.Series.Zero
          else Chart.Series.Value v)
        arr

let fleet_sparkline_samples (groups : Wire_fleet.company_group list) =
  let max_len =
    List.fold_left
      (fun acc (g : Wire_fleet.company_group) ->
        Int.max acc (List.length g.sparkline_24h))
      0 groups
  in
  if max_len = 0 then [||]
  else
    let sums = Array.make max_len 0.0 in
    let seen = Array.make max_len false in
    List.iter
      (fun (g : Wire_fleet.company_group) ->
        let arr = Array.of_list g.sparkline_24h in
        let n = Array.length arr in
        let offset = max_len - n in
        for i = 0 to n - 1 do
          let v = arr.(i) in
          if Float.is_finite v then begin
            sums.(offset + i) <- sums.(offset + i) +. Float.max 0.0 v;
            seen.(offset + i) <- true
          end
        done)
      groups;
    Array.init max_len (fun i ->
        if not seen.(i) then Chart.Series.Unread
        else if sums.(i) <= 0.0 then Chart.Series.Zero
        else Chart.Series.Value sums.(i))

let heap_summary (m : Model.t) =
  match m.server_identity.health with
  | Some { gc = Some { live_words = Some live; heap_words = Some heap; _ }; _ }
    when heap > 0 ->
      let live_b = float_of_int live *. 8.0 in
      let heap_b = float_of_int heap *. 8.0 in
      Some
        (Printf.sprintf "%s/%s"
           (Format_val.format_value Format_val.Bytes live_b)
           (Format_val.format_value Format_val.Bytes heap_b))
  | Some _ | None -> None

let latest_velocity_pair (m : Model.t) =
  match Observed.to_option m.runtime.efficiency with
  | None -> None
  | Some eff -> (
      match List.rev eff.velocity with
      | [] -> None
      | last :: _ -> (
          let up =
            match
              ( Observed.to_option last.input_tok_per_min,
                Observed.to_option last.cache_read_tok_per_min )
            with
            | Some a, Some b -> Some (Float.max a b)
            | Some a, None -> Some a
            | None, Some b -> Some b
            | None, None -> None
          in
          let dn = Observed.to_option last.output_tok_per_min in
          match (up, dn) with
          | Some u, Some d -> Some (u, d)
          | Some _, None | None, Some _ | None, None -> None))

let top_contributors_summary (m : Model.t) =
  match Observed.to_option m.fleet.keepers with
  | None | Some [] -> ""
  | Some ks ->
      let score (k : Wire_fleet.keeper_summary) =
        match Observed.to_option k.total_turns with Some n -> n | None -> 0
      in
      let rec top3 b1 b2 b3 = function
        | [] -> (b1, b2, b3)
        | (k : Wire_fleet.keeper_summary) :: rest ->
            let s = score k in
            let better b =
              match b with None -> true | Some (_, bs) -> s > bs
            in
            if better b1 then top3 (Some (k.name, s)) b1 b2 rest
            else if better b2 then top3 b1 (Some (k.name, s)) b2 rest
            else if better b3 then top3 b1 b2 (Some (k.name, s)) rest
            else top3 b1 b2 b3 rest
      in
      let b1, b2, b3 = top3 None None None ks in
      let fmt = function
        | None -> None
        | Some (name, s) ->
            Some (if s > 0 then name ^ "(" ^ int_s s ^ ")" else name)
      in
      String.concat ", " (List.filter_map fmt [ b1; b2; b3 ])

let format_observed_marker ~lang (obs : _ Observed.t) =
  match obs with
  | Observed.Loading _ -> Glyph.to_utf8 Glyph.Ellipsis
  | Observed.Absent -> Glyph.to_utf8 Glyph.Missing_absent
  | Observed.Unreported ->
      Say.resolve lang (Say.make ~ko:"? 미보고" ~en:"? Unreported")
  | Observed.Failed _ ->
      Say.resolve lang (Say.make ~ko:"✕ 오류" ~en:"✕ Error")
  | Observed.Value _ -> Glyph.to_utf8 Glyph.Missing_absent

let candle_hero_display ~lang ~(theme : Theme.t) ~bg ~(model : Model.t)
    ~(hero : Model.pulse_hero_metrics) =
  let spark = Glyph.to_utf8 Glyph.Ai_spark in
  match hero.candle_circulating_milli with
  | Some raw ->
      ( Printf.sprintf "%s %s" spark (Render_util.format_milli_candles raw),
        Typography.ai ~bg ~bold:true theme )
  | None -> (
      match model.work.candle_ledger with
      | Observed.Value { data; _ } ->
          ( Printf.sprintf "%s %s" spark
              (Render_util.format_milli_candles data.issued_milli),
            Typography.ai ~bg ~bold:true theme )
      | ( Observed.Loading _ | Observed.Absent | Observed.Unreported
        | Observed.Failed _ ) as obs ->
          let st =
            match obs with
            | Observed.Failed _ ->
                Typography.status ~bg ~bold:true theme Theme.Status_critical
            | Observed.Loading _ | Observed.Absent | Observed.Unreported
            | Observed.Value _ ->
                Typography.whisper ~bg theme
          in
          ( Printf.sprintf "%s %s" spark (format_observed_marker ~lang obs),
            st ))

let candle_unattributed_count (m : Model.t) =
  match Observed.to_option m.work.candle_ledger with
  | Some l -> l.diagnostics.unattributed_count
  | None -> 0

let put_left_right grid ~(clip : Rect.t) ~y ~left_text ~left_style ~right_text
    ~right_style =
  if clip.w <= 0 then ()
  else
    let nat_r =
      if String.equal right_text "" then 0
      else Grapheme.display_width right_text
    in
    let rw =
      if nat_r = 0 then 0
      else Int.min (Int.max (clip.w / 2) (clip.w * 3 / 5)) nat_r
    in
    let left_max =
      if rw > 0 then Int.max 0 (clip.w - rw - 1) else clip.w
    in
    let adv =
      if left_max > 0 then
        Cell_grid.put_text ~clip grid ~x:clip.x ~y ~style:left_style
          (Grapheme.truncate_to_width ~max_width:left_max left_text)
      else 0
    in
    if rw > 0 then begin
      let fit_r, fw =
        if nat_r <= rw then (right_text, nat_r)
        else
          let f = Grapheme.truncate_to_width ~max_width:rw right_text in
          (f, Grapheme.display_width f)
      in
      let rx = Rect.right clip - fw in
      if rx >= clip.x + adv + 1 then
        ignore (Cell_grid.put_text ~clip grid ~x:rx ~y ~style:right_style fit_r)
    end

(* ---------- Top 4-KPI Hero Band (h=4, surface_1 + v-hairlines, ZERO nested boxes) ---------- *)

let verification_outcome_counts (scorecard : Wire_fleet.daily_scorecard) =
  match Observed.to_option scorecard.verifications_passed_24h,
        Observed.to_option scorecard.verifications_rejected_24h with
  | Some passed, Some rejected -> Some (passed, rejected)
  | (None, _ | Some _, None) -> None

let render_kpi_hero_band grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~(groups : Wire_fleet.company_group list)
    ~(hero : Model.pulse_hero_metrics) ~(sc : Wire_fleet.daily_scorecard) ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let bg = Color.of_rgb theme.surface_1 in
    let task_counts =
      lazy (Work_store.effective_task_counts model.work)
    in
    let verification_counts = verification_outcome_counts sc in
    let anchor_st = Typography.anchor ~bg theme in
    let pri_st = Typography.primary ~bg theme in
    let struct_st = Typography.structure ~bg theme in
    let whisper_st = Typography.whisper ~bg theme in
    let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
    let act_st = Typography.status ~bg ~bold:true theme Theme.Status_active in
    let attn_st =
      Typography.status ~bg ~bold:true theme Theme.Status_attention
    in
    Cell_grid.fill_rect ~clip:rect grid ~rect ~style:pri_st ();
    let compact =
      Layout.equal_breakpoint bp Layout.Compact
      || Layout.equal_breakpoint bp Layout.Micro
    in
    (* Precompute truthful metric values across live 8935 & isolated 18935 *)
    let fleet_vm, fleet_ssh, fleet_dk =
      if hero.microvm_count + hero.ssh_count + hero.docker_count > 0 then
        (hero.microvm_count, hero.ssh_count, hero.docker_count)
      else Fleet_store.fleet_infra_counts model.fleet
    in
    let company_count =
      Observed.map
        (fun _ -> Int.max hero.company_count (List.length groups))
        model.fleet.keepers
    in
    let infra_mix =
      if fleet_vm + fleet_ssh + fleet_dk > 0 then
        let base = int_s fleet_vm ^ "vm · " ^ int_s fleet_ssh ^ "ssh" in
        Some (if fleet_dk > 0 then base ^ " · " ^ int_s fleet_dk ^ "dk" else base)
      else
        match heap_summary model with
        | Some h ->
            Some
              (match lang with
               | Say.Lang_ko -> "힙 " ^ h
               | Say.Lang_en -> "Heap " ^ h)
        | None -> (
            match Observed.to_option company_count with
            | Some n ->
                Some
                  (match lang with
                   | Say.Lang_ko -> int_s n ^ " 조직"
                   | Say.Lang_en -> int_s n ^ " cos")
            | None -> None)
    in
    let roster_ks =
      match Observed.to_option model.fleet.keepers with
      | Some ks -> ks
      | None -> []
    in
    let fleet_hc = Fleet_store.fleet_health_counts roster_ks in
    let hero_active_k, hero_total_k, failing_total =
      if fleet_hc.total > 0 then
        (fleet_hc.active, fleet_hc.total, fleet_hc.failing)
      else
        let ft =
          List.fold_left
            (fun acc (g : Wire_fleet.company_group) -> acc + g.failing_count)
            0 groups
        in
        (hero.running_keepers, hero.total_keepers, ft)
    in
    let fleet_count =
      if Observed.is_value model.fleet.fleet_reading
         || Observed.is_value model.fleet.keepers
      then int_s hero_active_k ^ "/" ^ int_s hero_total_k
      else format_observed_marker ~lang model.fleet.keepers
    in
    let turns_str =
      let fmt_turns n =
        let v = Format_val.format_value Format_val.Count (float_of_int n) in
        match lang with
        | Say.Lang_ko -> v ^ " 턴"
        | Say.Lang_en -> v ^ " turns"
      in
      match Observed.to_option hero.turns_24h with
      | Some n -> fmt_turns n
      | None -> format_observed_marker ~lang hero.turns_24h
    in
    let crit_st = Typography.status ~bg ~bold:true theme Theme.Status_critical in
    let cache_pct_opt = Observed.to_option hero.cache_hit_pct in
    let cache_str =
      Format_val.format_observed Format_val.Percent hero.cache_hit_pct ~lang
    in
    let cache_st =
      match hero.cache_hit_pct with
      | Observed.Value { data; _ } ->
          if data >= 80.0 then ok_st else anchor_st
      | Observed.Failed _ -> crit_st
      | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
          whisper_st
    in
    let spend_bd = Runtime_store.spend_24h_breakdown model.runtime in
    let spend_obs =
      match spend_bd.total_usd with
      | Observed.Value _ as v -> v
      | Observed.Loading _ | Observed.Absent | Observed.Unreported
      | Observed.Failed _ -> (
          match sc.cost_24h_usd with
          | Observed.Value _ as v -> v
          | Observed.Loading _ | Observed.Absent | Observed.Unreported
          | Observed.Failed _ ->
              hero.spend_24h_usd)
    in
    let spend_str = Format_val.format_observed Format_val.Usd spend_obs ~lang in
    let spend_st =
      match spend_obs with
      | Observed.Value _ -> act_st
      | Observed.Failed _ -> crit_st
      | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
          whisper_st
    in
    let spend_kpi_label =
      match spend_bd.source with
      | Runtime_store.Spend_provider_24h ->
          Say.resolve lang
            (Say.make ~ko:"24h 캐시 · 프로바이더" ~en:"24h Cache · Prov")
      | Runtime_store.Spend_keeper_turns_24h ->
          Say.resolve lang
            (Say.make ~ko:"24h 캐시 · 키퍼 귀속" ~en:"24h Cache · Keeper")
      | Runtime_store.Spend_unreported ->
          Say.resolve lang (Say.make ~ko:"24h 캐시 · 비용" ~en:"24h Cache & Cost")
    in
    let calls_p95_str, calls_p95_st =
      match
        ( Observed.to_option hero.tool_calls_24h,
          Observed.to_option hero.p95_latency_ms )
      with
      | Some c, Some ms ->
          ( Format_val.format_value Format_val.Count (float_of_int c)
            ^ " · p95 "
            ^ Format_val.format_value Format_val.Milliseconds ms,
            struct_st )
      | Some c, None ->
          let v = Format_val.format_value Format_val.Count (float_of_int c) in
          ( (match lang with
             | Say.Lang_ko -> v ^ " 호출"
             | Say.Lang_en -> v ^ " calls"),
            struct_st )
      | None, Some ms ->
          ( "p95 " ^ Format_val.format_value Format_val.Milliseconds ms,
            struct_st )
      | None, None -> (
          match Observed.to_option model.runtime.runtime_probe with
          | Some pr ->
              let ratio_s =
                int_s pr.reachable_count ^ "/" ^ int_s pr.runtimes_count
              in
              ( (match lang with
                 | Say.Lang_ko -> ratio_s ^ " 슬롯"
                 | Say.Lang_en -> ratio_s ^ " slots"),
                struct_st )
          | None ->
              ( Format_val.format_observed Format_val.Count
                  (Observed.map float_of_int hero.tool_calls_24h)
                  ~lang,
                whisper_st ))
    in
    let done_lbl, done_st, done_compact_lbl =
      match Observed.to_option hero.tasks_done_24h with
      | Some n ->
          let ns = int_s n in
          let lbl =
            match lang with
            | Say.Lang_ko -> ns ^ " 완료"
            | Say.Lang_en -> ns ^ " done"
          in
          let clbl =
            if not (compact || rect.h <= 3) then lbl
            else
              match lang with
              | Say.Lang_ko -> ns ^ "완료"
              | Say.Lang_en -> ns ^ " done"
          in
          (lbl, anchor_st, clbl)
      | None -> (
          let total_opt =
            match Observed.to_option hero.tasks_done_total with
            | Some _ as v -> v
            | None -> (
                match Lazy.force task_counts with
                | Some c -> Some c.done_total
                | None -> None)
          in
          match total_opt with
          | Some n ->
              let ns = int_s n in
              let lbl =
                match lang with
                | Say.Lang_ko -> "누적 " ^ ns
                | Say.Lang_en -> "Total " ^ ns
              in
              let clbl =
                if not (compact || rect.h <= 3) then lbl
                else
                  match lang with
                  | Say.Lang_ko -> "누적 " ^ ns
                  | Say.Lang_en -> "Tot " ^ ns
              in
              (lbl, anchor_st, clbl)
          | None ->
              let m =
                Format_val.format_observed Format_val.Count
                  (Observed.map float_of_int hero.tasks_done_24h)
                  ~lang
              in
              (m, whisper_st, m))
    in
    let in_prog_opt =
      match Observed.to_option hero.tasks_in_progress with
      | Some _ as v -> v
      | None -> (
          match Lazy.force task_counts with
          | Some c -> Some c.in_progress
          | None -> None)
    in
    let ver_ratio_opt =
      match verification_counts with
      | Some (passed, rejected) when passed + rejected > 0 ->
          Some (float_of_int passed /. float_of_int (passed + rejected))
      | Some _ | None -> None
    in
    let ver_badge_str, ver_badge_st =
      match ver_ratio_opt with
      | Some ratio ->
          let pct_i = int_of_float (Float.round (ratio *. 100.0)) in
          let pct_s = int_s pct_i ^ "%" in
          ( (match lang with
             | Say.Lang_ko -> "24h 검증 " ^ pct_s
             | Say.Lang_en -> "24h verify " ^ pct_s),
            if ratio >= 0.8 then ok_st else attn_st )
      | None when Option.is_some verification_counts ->
          (Say.resolve lang (Say.make ~ko:"24h 판정 0건" ~en:"0 verdicts in 24h"), whisper_st)
      | None -> (format_observed_marker ~lang sc.verifications_passed_24h, whisper_st)
    in
    let candle_str, candle_st =
      candle_hero_display ~lang ~theme ~bg ~model ~hero
    in
    let unattrib_n = candle_unattributed_count model in
    let wm_hero_str, wm_hero_st, wm_conf_str, wm_conf_st =
      match model.knowledge.world_memory with
      | Observed.Value { data = wm; _ } ->
          let main =
            match lang with
            | Say.Lang_ko ->
                int_s wm.claims_count ^ " 주장 · " ^ int_s wm.facts_count ^ " 사실"
            | Say.Lang_en ->
                int_s wm.claims_count ^ " claims · " ^ int_s wm.facts_count ^ " facts"
          in
          let conf_s, conf_st =
            if wm.conflicts_count > 0 then
              ( (match lang with
                 | Say.Lang_ko ->
                     Glyph.to_utf8 Glyph.Action_required ^ " "
                     ^ int_s wm.conflicts_count ^ " 충돌"
                 | Say.Lang_en ->
                     Glyph.to_utf8 Glyph.Action_required ^ " "
                     ^ int_s wm.conflicts_count ^ " conflicts"),
                attn_st )
            else
              ( (match lang with
                 | Say.Lang_ko ->
                     Glyph.to_utf8 Glyph.Live_healthy ^ " 0 충돌"
                 | Say.Lang_en ->
                     Glyph.to_utf8 Glyph.Live_healthy ^ " 0 conflicts"),
                ok_st )
          in
          (main, anchor_st, conf_s, conf_st)
      | Observed.Failed { reason; _ } ->
          ( Glyph.to_utf8 Glyph.Live_failing ^ " "
            ^ (match lang with
               | Say.Lang_ko -> "기억 조회 실패"
               | Say.Lang_en -> "Memory failed"),
            crit_st,
            reason,
            crit_st )
      | Observed.Loading _ ->
          let wiki_s =
            match Observed.to_option model.knowledge.wiki_index with
            | Some wi -> "Wiki " ^ int_s wi.pages_total ^ "p"
            | None ->
                Glyph.to_utf8 Glyph.Transport_reconnecting ^ " "
                ^ (match lang with
                   | Say.Lang_ko -> "기억 동기화"
                   | Say.Lang_en -> "Memory sync")
          in
          (wiki_s, anchor_st, "", whisper_st)
      | Observed.Unreported | Observed.Absent ->
          let wiki_s =
            match Observed.to_option model.knowledge.wiki_index with
            | Some wi -> "Wiki " ^ int_s wi.pages_total ^ "p"
            | None ->
                Say.resolve lang
                  (Say.make ~ko:"기억 미보고" ~en:"Memory unreported")
          in
          (wiki_s, whisper_st, "", whisper_st)
    in
    if compact || rect.h <= 3 then begin
      (* Compact 2x2 KPI Strip (h=3: 2 KPI rows + 1 bottom border_subtle hairline) *)
      let content_h = Int.min 2 rect.h in
      let cols_r =
        Layout.split_h ~gap:1
          (Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:content_h)
          [ Layout.Flex 1; Layout.Flex 1 ]
      in
      (match cols_r with
       | [ left_k; right_k ] ->
           if Rect.right left_k >= rect.x && Rect.right left_k < Rect.right rect
           then
             Card.draw_v_hairline ~bg grid ~x:(Rect.right left_k) ~y:rect.y
               ~h:content_h ~theme;
           let lpx = Layout.card_pad_x_for_width bp left_k.w in
           let rpx = Layout.card_pad_x_for_width bp right_k.w in
           let lc = Rect.inset ~left:lpx ~right:lpx left_k in
           let rc = Rect.inset ~left:rpx ~right:rpx right_k in
           if content_h >= 1 then begin
             put_left_right grid ~clip:(Rect.make ~x:lc.x ~y:lc.y ~w:lc.w ~h:1)
               ~y:lc.y
               ~left_text:
                 (Printf.sprintf "%s %s"
                    (Say.resolve lang (Say.make ~ko:"플릿" ~en:"Fleet"))
                    (String.concat Typography.sep_dot
                       (fleet_count :: Option.to_list infra_mix)))
               ~left_style:anchor_st ~right_text:turns_str ~right_style:struct_st;
             put_left_right grid ~clip:(Rect.make ~x:rc.x ~y:rc.y ~w:rc.w ~h:1)
               ~y:rc.y
               ~left_text:
                 (Printf.sprintf "%s %s · %s"
                    (Say.resolve lang (Say.make ~ko:"캐시" ~en:"Cache"))
                    cache_str spend_str)
               ~left_style:cache_st ~right_text:calls_p95_str
               ~right_style:whisper_st
           end;
           if content_h >= 2 then begin
             let y2 = rect.y + 1 in
             let wip_compact =
               match in_prog_opt with
               | Some n ->
                   Say.resolve lang
                     (Say.make
                        ~ko:(Printf.sprintf " · %d진행" n)
                        ~en:(Printf.sprintf " · %d wip" n))
               | None -> ""
             in
             put_left_right grid ~clip:(Rect.make ~x:lc.x ~y:y2 ~w:lc.w ~h:1)
               ~y:y2
               ~left_text:
                 (Say.resolve lang
                    (Say.make
                       ~ko:(Printf.sprintf "작업 %s%s · %d목표"
                              done_compact_lbl wip_compact
                              hero.active_goals_count)
                       ~en:(Printf.sprintf "Tasks %s%s · %dg"
                              done_compact_lbl wip_compact
                              hero.active_goals_count)))
               ~left_style:pri_st ~right_text:ver_badge_str
               ~right_style:ver_badge_st;
             put_left_right grid ~clip:(Rect.make ~x:rc.x ~y:y2 ~w:rc.w ~h:1)
               ~y:y2 ~left_text:wm_hero_str ~left_style:wm_hero_st
               ~right_text:candle_str ~right_style:candle_st
           end
       | _ -> ());
      if rect.h >= 3 then
        Card.draw_hairline ~bg grid ~rect ~y:(Rect.bottom rect - 1) ~theme
    end
    else begin
      (* Wide / Standard 4-Column Hero Band (h=4: 3 content rows + bottom hairline) *)
      let body_h = Int.max 1 (rect.h - 1) in
      let band_r = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:body_h in
      let cells =
        Layout.split_h ~gap:1 band_r
          [ Layout.Flex 1; Layout.Flex 1; Layout.Flex 1; Layout.Flex 1 ]
      in
      let fleet_samples = fleet_sparkline_samples groups in
      let draw_kpi_cell idx (cell : Rect.t) =
        if idx > 0 && cell.x - 1 >= rect.x && cell.x - 1 < Rect.right rect then
          Card.draw_v_hairline ~bg grid ~x:(cell.x - 1) ~y:cell.y ~h:cell.h
            ~theme;
        let inner =
          let px = Layout.card_pad_x_for_width bp cell.w in
          Rect.inset ~left:px ~right:px cell
        in
        if not (Rect.is_empty inner) then begin
          let r0 = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
          let r1 = Rect.make ~x:inner.x ~y:(inner.y + 1) ~w:inner.w ~h:1 in
          let r2 = Rect.make ~x:inner.x ~y:(inner.y + 2) ~w:inner.w ~h:1 in
          match idx with
          | 0 ->
              (* KPI 1: Fleet & Infra *)
              let status_badge, status_st =
                if failing_total > 0 then
                  ( Glyph.to_utf8 Glyph.Live_failing ^ " " ^ int_s failing_total,
                    crit_st )
                else
                  match company_count with
                  | Observed.Value { data = n; _ } as obs ->
                      let glyph, style =
                        if Observed.is_stale obs then Glyph.Transport_stale, whisper_st
                        else Glyph.Live_healthy, ok_st
                      in
                      let icon = Glyph.to_utf8 glyph in
                      ( (match lang with
                         | Say.Lang_ko -> icon ^ " " ^ int_s n ^ "조직"
                         | Say.Lang_en -> icon ^ " " ^ int_s n ^ " cos"),
                        style )
                  | Observed.Failed _ ->
                      ( Say.resolve lang
                          (Say.make ~ko:"키퍼 조회 실패" ~en:"Keeper lookup failed"),
                        crit_st )
                  | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
                      (format_observed_marker ~lang company_count, whisper_st)
              in
              put_left_right grid ~clip:r0 ~y:r0.y
                ~left_text:
                  (Say.resolve lang (Say.make ~ko:"플릿 · 인프라" ~en:"Fleet & Infra"))
                ~left_style:struct_st ~right_text:status_badge
                ~right_style:status_st;
              if body_h >= 2 then
                put_left_right grid ~clip:r1 ~y:r1.y
                  ~left_text:fleet_count
                  ~left_style:anchor_st ~right_text:(Option.value ~default:"" infra_mix)
                  ~right_style:act_st;
              if body_h >= 3 then begin
                let disk_alert =
                  match
                    Option.bind (Observed.to_option model.infra.sandboxes)
                      Wire_infra.host_storage_of_snapshot
                  with
                  | Some hs when Wire_infra.host_storage_is_alert hs ->
                      let tone =
                        if Wire_infra.host_storage_is_critical hs then
                          Theme.Status_critical
                        else Theme.Status_attention
                      in
                      let lbl =
                        if Wire_infra.host_storage_has_recent_enospc hs then
                          match hs.capacity_percent with
                          | Some pct ->
                              Printf.sprintf "%s Disk %.0f%% · ENOSPC×%d"
                                (Glyph.to_utf8 Glyph.Warning_triangle)
                                pct hs.enospc_observations
                          | None ->
                              Printf.sprintf "%s ENOSPC×%d"
                                (Glyph.to_utf8 Glyph.Warning_triangle)
                                hs.enospc_observations
                        else
                          match hs.capacity_percent with
                          | Some pct ->
                              Printf.sprintf "%s Disk %.0f%%"
                                (Glyph.to_utf8 Glyph.Warning_triangle)
                                pct
                          | None ->
                              Printf.sprintf "%s %s"
                                (Glyph.to_utf8 Glyph.Warning_triangle)
                                (Say.resolve lang
                                   (Say.make ~ko:"디스크 주의" ~en:"Disk alert"))
                      in
                      Some (lbl, Typography.status ~bg ~bold:true theme tone)
                  | Some _ | None -> None
                in
                match disk_alert with
                | Some (disk_lbl, disk_st) ->
                    put_left_right grid ~clip:r2 ~y:r2.y ~left_text:turns_str
                      ~left_style:whisper_st ~right_text:disk_lbl
                      ~right_style:disk_st
                | None ->
                    if Array.length fleet_samples > 0 then begin
                      let adv =
                        Cell_grid.put_text ~clip:r2 grid ~x:r2.x ~y:r2.y
                          ~style:whisper_st
                          (Grapheme.truncate_to_width ~max_width:(r2.w / 2) turns_str)
                      in
                      let sx = r2.x + adv + 2 in
                      let sw = Int.min 12 (Rect.right r2 - sx) in
                      if sw >= 4 then
                        ignore
                          (Chart.draw_sparkline_run ~clip:r2 grid
                             ~x:(Rect.right r2 - sw) ~y:r2.y ~width:sw ~theme ~bg
                             ~unicode:caps.unicode_blocks
                             ~gradient:Chart.Gradient.Cool_flow fleet_samples)
                    end
                    else
                      let right_txt = Option.value ~default:"" (heap_summary model) in
                      put_left_right grid ~clip:r2 ~y:r2.y ~left_text:turns_str
                        ~left_style:whisper_st ~right_text:right_txt
                        ~right_style:whisper_st
              end
          | 1 ->
              (* KPI 2: 24h Cache & Spend with explicit provenance *)
              put_left_right grid ~clip:r0 ~y:r0.y
                ~left_text:spend_kpi_label
                ~left_style:struct_st ~right_text:spend_str ~right_style:spend_st;
              if body_h >= 2 then
                put_left_right grid ~clip:r1 ~y:r1.y ~left_text:cache_str
                  ~left_style:cache_st
                  ~right_text:calls_p95_str ~right_style:calls_p95_st;
              if body_h >= 3 then begin
                let right_meta =
                  let fallback_meta () =
                    match latest_velocity_pair model with
                    | Some (u, d) ->
                        Printf.sprintf "%s%s %s%s"
                          (Glyph.to_utf8 Glyph.Delta_up)
                          (Format_val.format_value Format_val.Count u)
                          (Glyph.to_utf8 Glyph.Delta_down)
                          (Format_val.format_value Format_val.Count d)
                    | None -> (
                        match Observed.to_option hero.tool_error_rate_pct with
                        | Some e -> Printf.sprintf "%.1f%% err" e
                        | None -> "24h")
                  in
                  match spend_bd.source with
                  | Runtime_store.Spend_provider_24h -> (
                      match
                        ( Observed.to_option spend_bd.keeper_attributed_usd
                        , spend_bd.system_unattributed_usd )
                      with
                      | Some kp_usd, Some _ ->
                          Printf.sprintf "%s %s"
                            (Say.resolve lang (Say.make ~ko:"키퍼" ~en:"Kp"))
                            (Format_val.format_value Format_val.Usd kp_usd)
                      | Some _, None | None, (Some _ | None) ->
                          fallback_meta ())
                  | Runtime_store.Spend_keeper_turns_24h
                  | Runtime_store.Spend_unreported ->
                      fallback_meta ()
                in
                let rm_w =
                  Int.min (r2.w / 2) (Grapheme.display_width right_meta)
                in
                let bar_w = Int.max 0 (Int.min 12 (r2.w - rm_w - 2)) in
                (match cache_pct_opt with
                 | Some p when bar_w >= 4 ->
                     let ratio = Float.max 0.0 (Float.min 1.0 (p /. 100.0)) in
                     ignore
                       (Chart.draw_ratio_bar_run ~clip:r2 grid ~x:r2.x ~y:r2.y
                          ~width:bar_w ~theme ~bg ~unicode:caps.unicode_blocks
                          ~gradient:Chart.Gradient.Efficiency ~ratio)
                 | Some _ | None -> ());
                if rm_w > 0 then begin
                  let fit =
                    Grapheme.truncate_to_width ~max_width:rm_w right_meta
                  in
                  let fw = Grapheme.display_width fit in
                  ignore
                    (Cell_grid.put_text ~clip:r2 grid ~x:(Rect.right r2 - fw)
                       ~y:r2.y ~style:whisper_st fit)
                end
              end
          | 2 ->
              (* KPI 3: Tasks & Verification *)
              let goal_chip =
                match lang with
                | Say.Lang_ko -> int_s hero.active_goals_count ^ " 목표"
                | Say.Lang_en -> int_s hero.active_goals_count ^ " goals"
              in
              put_left_right grid ~clip:r0 ~y:r0.y
                ~left_text:
                  (Say.resolve lang (Say.make ~ko:"작업 · 검증" ~en:"Tasks & Verify"))
                ~left_style:struct_st ~right_text:goal_chip ~right_style:act_st;
              if body_h >= 2 then
                put_left_right grid ~clip:r1 ~y:r1.y ~left_text:done_lbl
                  ~left_style:done_st ~right_text:ver_badge_str
                  ~right_style:ver_badge_st;
              if body_h >= 3 then begin
                let wip_txt =
                  let wip_part =
                    match in_prog_opt with
                    | Some n ->
                        Some
                          (match lang with
                           | Say.Lang_ko -> int_s n ^ " 진행"
                           | Say.Lang_en -> int_s n ^ " wip")
                    | None -> None
                  in
                  let chk_part =
                    match verification_counts with
                    | Some (passed, rejected) ->
                        let total = passed + rejected in
                        Some
                          (match lang with
                           | Say.Lang_ko -> int_s total ^ " 검증"
                           | Say.Lang_en -> int_s total ^ " chk")
                    | None -> None
                  in
                  match wip_part, chk_part with
                  | Some a, Some b -> a ^ Typography.sep_dot ^ b
                  | Some a, None -> a
                  | None, Some b -> b
                  | None, None -> ""
                in
                let w_w = Int.min (r2.w * 2 / 3) (Grapheme.display_width wip_txt) in
                let bar_w = Int.max 0 (Int.min 10 (r2.w - w_w - 2)) in
                (match ver_ratio_opt with
                 | Some r when bar_w >= 4 ->
                     ignore
                       (Chart.draw_ratio_bar_run ~clip:r2 grid ~x:r2.x ~y:r2.y
                          ~width:bar_w ~theme ~bg ~unicode:caps.unicode_blocks
                          ~gradient:Chart.Gradient.Efficiency ~ratio:r)
                 | Some _ | None -> ());
                if w_w > 0 then begin
                  let fit = Grapheme.truncate_to_width ~max_width:w_w wip_txt in
                  let fw = Grapheme.display_width fit in
                  ignore
                    (Cell_grid.put_text ~clip:r2 grid ~x:(Rect.right r2 - fw)
                       ~y:r2.y ~style:whisper_st fit)
                end
              end
          | _ ->
              (* KPI 4: World Memory & Candle (Violet Status_ai) *)
              put_left_right grid ~clip:r0 ~y:r0.y
                ~left_text:
                  (Say.resolve lang
                     (Say.make ~ko:"월드 기억 · 캔들" ~en:"Memory & Candle"))
                ~left_style:struct_st ~right_text:candle_str
                ~right_style:candle_st;
              if body_h >= 2 then
                put_left_right grid ~clip:r1 ~y:r1.y ~left_text:wm_hero_str
                  ~left_style:wm_hero_st ~right_text:"" ~right_style:struct_st;
              if body_h >= 3 then begin
                let right_note, right_st =
                  if unattrib_n > 0 then
                    ( Say.resolve lang
                        (Say.make
                           ~ko:(Printf.sprintf "%s%d 미귀속"
                                  (Glyph.to_utf8 Glyph.Warning_triangle)
                                  unattrib_n)
                           ~en:(Printf.sprintf "%s%d unattributed"
                                  (Glyph.to_utf8 Glyph.Warning_triangle)
                                  unattrib_n)),
                      attn_st )
                  else
                    match Observed.to_option model.knowledge.wiki_index with
                    | Some wi -> (Printf.sprintf "Wiki %dp" wi.pages_total, whisper_st)
                    | None -> ("", whisper_st)
                in
                put_left_right grid ~clip:r2 ~y:r2.y ~left_text:wm_conf_str
                  ~left_style:wm_conf_st ~right_text:right_note
                  ~right_style:right_st
              end
        end
      in
      List.iteri draw_kpi_cell cells;
      Card.draw_hairline ~bg grid ~rect ~y:(Rect.bottom rect - 1) ~theme
    end

(* ---------- Panel A: Collapsible Human Attention Queue (1-line green strip when 0) ---------- *)

(* The reads the queue's rows are built from, and the reads the one-line strip
   also draws its signals from. *)
let attention_strip_reads (m : Model.t) =
  let epoch = m.epoch and now = m.freshness.last_mono in
  Attention_reads.worse
    (Work_store.attention_queue_reads ~epoch ~now m.work)
    (Attention_reads.of_sources
       [
         Attention_reads.source ~epoch ~now m.work.schedules;
         Attention_reads.source ~epoch ~now m.runtime.lane_addon_asks;
         Attention_reads.source ~epoch ~now m.fleet.fleet_reading;
       ])

let attention_panel_height (m : Model.t) ~max_rows =
  let n = Attention.count m.attention in
  if n = 0 then 1 else Int.min max_rows (Int.max 4 (n + 2))

let render_attention_panel grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let n = Attention.count model.attention in
    if n = 0 then begin
      (* Sleek 1-line strip with Left_rail — honest about failed/degraded/loading/unreported *)
      let bg = Color.of_rgb theme.surface_1 in
      let whisper_st = Typography.whisper ~bg theme in
      let reads = attention_strip_reads model in
      let now_unix = model.freshness.last_wall_unix in
      let overdue_or_failed_scheds =
        List.fold_left
          (fun acc (sc : Wire_work.schedule_row) ->
            match sc.status with
            | Wire_work.Sched_cancelled | Wire_work.Sched_expired -> acc
            | Wire_work.Sched_failed | Wire_work.Sched_due -> acc + 1
            | Wire_work.Sched_scheduled | Wire_work.Sched_running
            | Wire_work.Sched_succeeded ->
                let wake_failed =
                  match sc.last_disposition with
                  | Wire_work.Wake_failed _ -> true
                  | Wire_work.Wake_succeeded | Wire_work.Wake_running
                  | Wire_work.Wake_never -> false
                in
                let due_ts =
                  Option.value sc.next_due_at_unix ~default:sc.due_at_unix
                in
                let overdue =
                  match sc.status with
                  | Wire_work.Sched_scheduled -> now_unix > 0.0 && due_ts < now_unix
                  | Wire_work.Sched_running | Wire_work.Sched_succeeded
                  | Wire_work.Sched_failed | Wire_work.Sched_due
                  | Wire_work.Sched_cancelled | Wire_work.Sched_expired -> false
                in
                if wake_failed || overdue then acc + 1 else acc)
          0 (Work_store.schedules_list model.work)
      in
      let open_addon_asks =
        match Observed.to_option model.runtime.lane_addon_asks with
        | None -> 0
        | Some xs ->
            List.fold_left
              (fun acc (a : Wire_runtime.lane_addon_ask_row) ->
                match a.resolution with
                | Wire_work.Ask_open -> acc + 1
                | Wire_work.Ask_answered _ | Wire_work.Ask_withdrawn _ -> acc)
              0 xs
      in
      let fleet_action_required =
        match Observed.to_option model.fleet.fleet_reading with
        | Some r -> r.operator_action_required
        | None -> false
      in
      (* What the reads say on their own, when nothing below outranks it. *)
      let reads_pill =
        match reads with
        | Attention_reads.Some_failed ->
          ( Theme.Status_critical
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 조회 실패"
                        (Glyph.to_utf8 Glyph.Live_failing))
                 ~en:(Printf.sprintf "%s Attention fetch failed"
                        (Glyph.to_utf8 Glyph.Live_failing))) )
        | Attention_reads.Some_loading ->
          ( Theme.Status_active
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 불러오는 중..."
                        (Glyph.to_utf8 Glyph.Transport_reconnecting))
                 ~en:(Printf.sprintf "%s Loading attention queue..."
                        (Glyph.to_utf8 Glyph.Transport_reconnecting))) )
        | Attention_reads.Some_unreported ->
          ( Theme.Status_historical
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 미관측"
                        (Glyph.to_utf8 Glyph.Missing_unreported))
                 ~en:(Printf.sprintf "%s Attention not yet loaded"
                        (Glyph.to_utf8 Glyph.Missing_unreported))) )
        | Attention_reads.(Some_stale | Some_rereading | Some_reread_failed) ->
          ( Theme.Status_attention
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 갱신 지연"
                        (Glyph.to_utf8 Glyph.Transport_stale))
                 ~en:(Printf.sprintf "%s Attention data stale"
                        (Glyph.to_utf8 Glyph.Transport_stale))) )
        | Attention_reads.Whole ->
          ( Theme.Status_ok
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 없음 %s 0건"
                        (Glyph.to_utf8 Glyph.Live_healthy)
                        (Glyph.to_utf8 Glyph.Separator_dot))
                 ~en:(Printf.sprintf "%s All clear %s 0 pending"
                        (Glyph.to_utf8 Glyph.Live_healthy)
                        (Glyph.to_utf8 Glyph.Separator_dot))) )
      in
      let tone, pill_txt =
        match reads, model.fleet.fleet_degradation with
        | Attention_reads.Some_failed, (Some _ | None) -> reads_pill
        | ( Attention_reads.(
              ( Whole | Some_rereading | Some_stale | Some_reread_failed
              | Some_unreported | Some_loading ))
          , Some deg ) ->
            ( Theme.Status_attention
            , Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "%s 플릿 저하: %s"
                          (Glyph.to_utf8 Glyph.Action_required) deg.reason)
                   ~en:(Printf.sprintf "%s Fleet degraded: %s"
                          (Glyph.to_utf8 Glyph.Action_required) deg.reason)) )
        | ( Attention_reads.(
              ( Whole | Some_rereading | Some_stale | Some_reread_failed
              | Some_unreported | Some_loading ))
          , None ) ->
            if open_addon_asks > 0 || overdue_or_failed_scheds > 0 then
              let parts =
                List.filter_map Fun.id
                  [
                    (if open_addon_asks > 0 then
                       Some
                         (Say.resolve lang
                            (Say.make
                               ~ko:(Printf.sprintf "애드온 질문 %d건" open_addon_asks)
                               ~en:(Printf.sprintf "%d addon asks" open_addon_asks)))
                     else None);
                    (if overdue_or_failed_scheds > 0 then
                       Some
                         (Say.resolve lang
                            (Say.make
                               ~ko:(Printf.sprintf "일정 경고 %d건" overdue_or_failed_scheds)
                               ~en:(Printf.sprintf "%d schedule alerts" overdue_or_failed_scheds)))
                     else None);
                  ]
              in
              ( Theme.Status_attention
              , Printf.sprintf "%s %s"
                  (Glyph.to_utf8 Glyph.Action_required)
                  (String.concat Typography.sep_dot parts) )
            else if fleet_action_required then
              ( Theme.Status_attention
              , Say.resolve lang
                  (Say.make
                     ~ko:(Printf.sprintf "%s 운영자 확인 필요 (플릿 신호)"
                            (Glyph.to_utf8 Glyph.Action_required))
                     ~en:(Printf.sprintf "%s Operator attention required"
                            (Glyph.to_utf8 Glyph.Action_required))) )
            else reads_pill
      in
      let pill_st = Typography.status ~bg ~bold:true theme tone in
      Cell_grid.fill_rect ~clip:rect grid ~rect ~style:pill_st ();
      Card.draw_left_rail ~bg ~tone grid ~x:rect.x ~y:rect.y ~h:1 ~theme;
      let hint =
        Say.resolve lang (Say.make ~ko:"[2] 작업 수신함" ~en:"[2] Work Inbox")
      in
      let strip_pad = Layout.card_pad_x_for_width bp rect.w in
      let content =
        Rect.inset ~left:(Int.max 2 strip_pad) ~right:strip_pad rect
      in
      put_left_right grid ~clip:content ~y:rect.y ~left_text:pill_txt
        ~left_style:pill_st ~right_text:hint ~right_style:whisper_st
    end
    else begin
      let title =
        Say.resolve lang
          (Say.make ~ko:"운영자 확인 필요" ~en:"Human Attention")
      in
      (* The count is of the rows that were read: "3" alone would read as all
         there is. The card's bottom line says which read is missing or
         behind, and the badge turns critical when a read failed. The words
         are not in the badge: there they would take the header's width from
         the key hints.

         A value that is being read again says nothing. A change behind the
         queue passes through that state until its read answers, and a read
         that does not answer fails at its deadline and is named then. A
         value left waiting on a read of an earlier epoch counts as aged, and
         so does one whose answer a second notice had already overtaken,
         until the read sent for that notice answers. *)
      let reads =
        Work_store.attention_queue_reads ~epoch:model.epoch
          ~now:model.freshness.last_mono model.work
      in
      let badge_tone =
        match Attention_reads.weight reads with
        | Attention_reads.Quiet | Attention_reads.Noted -> Theme.Status_attention
        | Attention_reads.Alarming -> Theme.Status_critical
      in
      let reads_note =
        match reads with
        | Attention_reads.(Whole | Some_rereading) -> None
        | Attention_reads.Some_stale ->
            Some (Say.make ~ko:"일부 갱신 지연" ~en:"some data stale")
        | Attention_reads.Some_unreported ->
            Some (Say.make ~ko:"일부 미관측" ~en:"some not yet loaded")
        | Attention_reads.Some_loading ->
            Some (Say.make ~ko:"일부 불러오는 중" ~en:"some still loading")
        | Attention_reads.Some_reread_failed ->
            Some
              (Say.make ~ko:"일부 갱신 실패 · 마지막으로 읽은 목록"
                 ~en:"some refreshes failed · showing the last read")
        | Attention_reads.Some_failed ->
            Some
              (Say.make ~ko:"일부 조회 실패 · 목록이 전부가 아닐 수 있음"
                 ~en:"some reads failed · the list may be incomplete")
      in
      let badge : Card.badge =
        {
          glyph = Some Glyph.Action_required;
          text =
            Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%d건" n)
                 ~en:(Printf.sprintf "%d live" n));
          tone = Some badge_tone;
        }
      in
      let hotkey =
        Say.resolve lang
          (Say.make ~ko:"[J] 이동 · [Enter] 상세" ~en:"[J] Jump · [Enter] Dive")
      in
      let pane_focused =
        Model.body_has_focus model
        && Model.equal_pulse_pane (Model.active_pulse_pane model)
             Model.Pulse_attention
      in
      let inner =
        Card.draw ~cache grid ~rect ~theme
          {
            (Card.default_spec ~title) with
            badge = Some badge;
            hotkey = Some hotkey;
            footer_hint = Option.map (Say.resolve lang) reads_note;
            focused = pane_focused;
            elevated = true;
          }
      in
      if not (Rect.is_empty inner) then begin
        let pad_x = Layout.card_pad_x_for_width bp inner.w in
        let items = Array.of_list model.attention.items in
        let count = Array.length items in
        let sel =
          Attention.selected_index_in_filtered ~query:"" model.attention
        in
        let start, _ =
          Table.compute_viewport ~total_rows:count ~viewport_rows:inner.h
            ~scroll:0 ~selected:sel
        in
        let max_show = Int.min inner.h (Int.max 0 (count - start)) in
        for i = 0 to max_show - 1 do
          let idx = start + i in
          let e = items.(idx) in
          let py = inner.y + i in
          let row_r = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
          let is_row_selected = Option.equal Int.equal (Some idx) sel in
          let is_sel = pane_focused && is_row_selected in
          let rbg =
            Color.of_rgb
              (if is_sel then theme.selection_bg
               else if is_row_selected then theme.surface_2
               else theme.surface_2)
          in
          Cell_grid.fill_rect ~clip:inner grid ~rect:row_r
            ~style:(Typography.primary ~bg:rbg theme) ();
          if is_sel then
            Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
              ~style:(Typography.accent ~bg:rbg ~bold:true theme)
              Glyph.Left_rail
          else if is_row_selected then
            Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
              ~style:
                (Style.make ~fg:(Color.of_rgb theme.border_inactive) ~bg:rbg ())
              Glyph.Left_rail;
          let attn_st =
            Typography.status ~bg:rbg ~bold:true theme Theme.Status_attention
          in
          let keeper_st =
            if is_sel then Typography.anchor ~bg:rbg theme
            else Typography.primary ~bg:rbg theme
          in
          let sum_st = Typography.structure ~bg:rbg theme in
          let hint_st = Typography.whisper ~bg:rbg theme in
          let tag = Say.resolve lang (Render_util.attention_kind_tag e.kind) in
          let keeper =
            match e.keeper with
            | Some k -> k
            | None -> (
                match Render_util.attention_kind_keeper e.kind with
                | Some k -> k
                | None -> e.title)
          in
          let action_hint =
            match e.kind with
            | Health.Held_tool_approval _ ->
                if Rbac.is_allowed model.auth_session Rbac.Admin_only then
                  "[Y/N]"
                else ""
            | Health.Pending_ask _ ->
                if Rbac.is_allowed model.auth_session Rbac.Admin_only then
                  Say.resolve lang (Say.make ~ko:"[Y] 답변" ~en:"[Y] Answer")
                else ""
            | Health.Goal_confirmation _ ->
                if Rbac.is_allowed model.auth_session Rbac.Admin_only then
                  Say.resolve lang (Say.make ~ko:"[Enter] 확인" ~en:"[Enter] Confirm")
                else ""
          in
          let ah_w = Grapheme.display_width action_hint in
          let right_edge = Rect.right inner - pad_x in
          let x = ref (inner.x + Int.max 2 pad_x) in
          let a0 =
            Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:attn_st
              (Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Action_required) tag)
          in
          x := !x + a0 + 2;
          let k_clipped = Grapheme.truncate_to_width ~max_width:18 keeper in
          let a1 =
            Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:keeper_st
              k_clipped
          in
          x := !x + a1 + 2;
          let right_x = right_edge - ah_w in
          let sum_w = Int.max 0 (right_x - !x - 2) in
          if sum_w > 3 then begin
            let sum_txt =
              if String.equal (String.trim e.summary) "" then e.title
              else e.summary
            in
            ignore
              (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:sum_st
                 (Grapheme.truncate_to_width ~max_width:sum_w sum_txt))
          end;
          if right_x > !x then
            ignore
              (Cell_grid.put_text ~clip:row_r grid ~x:right_x ~y:py
                 ~style:hint_st action_hint)
        done
      end
    end

(* ---------- Panel B: Autonomous Companies (0 ungrouped, sparklines, infra & spend) ---------- *)

let build_sandbox_sets (model : Model.t) =
  match Observed.to_option model.infra.sandboxes with
  | None -> None
  | Some sb ->
      let vm_tbl : (string, unit) Hashtbl.t =
        Hashtbl.create (Int.max 8 (List.length sb.microvm_guests))
      in
      List.iter
        (fun (x : Wire_infra.microvm_guest) -> Hashtbl.replace vm_tbl x.keeper ())
        sb.microvm_guests;
      let ssh_tbl : (string, unit) Hashtbl.t = Hashtbl.create 16 in
      List.iter
        (fun (p : Wire_infra.ssh_pool) ->
          List.iter
            (fun (s : Wire_infra.ssh_keeper_session) ->
              Hashtbl.replace ssh_tbl s.keeper ())
            p.keeper_sessions)
        sb.ssh_pools;
      List.iter
        (fun (u : Wire_infra.ssh_unbound_keeper) ->
          Hashtbl.replace ssh_tbl u.keeper ())
        sb.ssh_unbound_keepers;
      Some (vm_tbl, ssh_tbl)

let company_infra_tag ~sandbox_sets (g : Wire_fleet.company_group) =
  let vm_n, ssh_n, dk_n = (g.microvm_count, g.ssh_count, g.docker_count) in
  if vm_n + ssh_n + dk_n > 0 then
    if vm_n > 0 && ssh_n > 0 then int_s vm_n ^ "vm·" ^ int_s ssh_n ^ "ssh"
    else if vm_n > 0 then int_s vm_n ^ "vm"
    else if ssh_n > 0 then int_s ssh_n ^ "ssh"
    else int_s dk_n ^ "dk"
  else
    match Lazy.force sandbox_sets with
    | None -> ""
    | Some (vm_tbl, ssh_tbl) ->
        let v = ref 0 and s = ref 0 in
        List.iter
          (fun (k : Wire_fleet.keeper_summary) ->
            if Hashtbl.mem vm_tbl k.name then incr v;
            if Hashtbl.mem ssh_tbl k.name then incr s)
          g.keepers;
        if !v > 0 && !s > 0 then int_s !v ^ "vm·" ^ int_s !s ^ "ssh"
        else if !v > 0 then int_s !v ^ "vm"
        else if !s > 0 then int_s !s ^ "ssh"
        else ""

let build_done_tasks_by_assignee (model : Model.t) =
  let tbl : (string, int) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun (t : Wire_work.task) ->
      match t.status with
      | Wire_work.Done { assignee; _ } ->
          let prev = match Hashtbl.find_opt tbl assignee with Some n -> n | None -> 0 in
          Hashtbl.replace tbl assignee (prev + 1)
      | Wire_work.Todo
      | Wire_work.Claimed _
      | Wire_work.InProgress _
      | Wire_work.AwaitingVerification _
      | Wire_work.Cancelled _ ->
          ())
    (Work_store.tasks model.work);
  tbl

let company_spend_or_turns ~done_by_assignee (g : Wire_fleet.company_group) =
  if g.cost_24h_usd > 0.005 then
    Format_val.format_value Format_val.Usd g.cost_24h_usd
  else if g.turns_24h > 0 then
    Format_val.format_value Format_val.Count (float_of_int g.turns_24h) ^ "t"
  else
    let tbl = Lazy.force done_by_assignee in
    let done_tasks =
      List.fold_left
        (fun acc (k : Wire_fleet.keeper_summary) ->
          match Hashtbl.find_opt tbl k.name with
          | Some n -> acc + n
          | None -> acc)
        0 g.keepers
    in
    if done_tasks > 0 then "+" ^ int_s done_tasks ^ "t"
    else
      let total_t =
        List.fold_left
          (fun acc (k : Wire_fleet.keeper_summary) ->
            match Observed.to_option k.total_turns with
            | Some n -> acc + n
            | None -> acc)
          0 g.keepers
      in
      if total_t > 0 then
        Format_val.format_value Format_val.Count (float_of_int total_t) ^ "t"
      else Glyph.to_utf8 Glyph.Missing_absent

let live_failing_keepers_of_groups (groups : Wire_fleet.company_group list) =
  List.concat_map
    (fun (g : Wire_fleet.company_group) ->
      List.filter
        (fun (k : Wire_fleet.keeper_summary) ->
          match k.health with
          | Wire_fleet.Keeper_failing -> true
          | Wire_fleet.Keeper_healthy
          | Wire_fleet.Keeper_working
          | Wire_fleet.Keeper_idle
          | Wire_fleet.Keeper_degraded
          | Wire_fleet.Keeper_recovering
          | Wire_fleet.Keeper_paused
          | Wire_fleet.Keeper_offline
          | Wire_fleet.Keeper_booting ->
              false)
        g.keepers)
    groups

let resting_keepers_of_groups ~(fleet : Fleet_store.t)
    (groups : Wire_fleet.company_group list) =
  List.concat_map
    (fun (g : Wire_fleet.company_group) ->
      List.filter
        (fun (k : Wire_fleet.keeper_summary) ->
          Option.is_some (Fleet_store.path_rest_for ~keeper:k fleet))
        g.keepers)
    groups

let companies_panel_height ~(model : Model.t) ~live_failing_keepers
    ~resting_keepers (groups : Wire_fleet.company_group list) ~bp =
  let n = Int.max 1 (List.length groups) in
  let has_fail_banner =
    live_failing_keepers <> []
    || resting_keepers <> []
    || model.fleet.unreadable_keepers <> []
  in
  let fail_rows = if has_fail_banner then 1 else 0 in
  match bp with
  | Layout.Compact | Layout.Micro ->
      (* 2 card borders + 1 table header + optional 1-row live fault banner *)
      Layout.adaptive_list_height ~items:n ~overhead:(3 + fail_rows) ~min_h:6
        ~max_h:(9 + fail_rows) ()
  | Layout.Wide | Layout.Standard ->
      (* 2 card borders + 1 table header + 1 hairline sep + optional 1-row live fault banner *)
      Layout.adaptive_list_height ~items:n ~overhead:(4 + fail_rows) ~min_h:8
        ~max_h:(12 + fail_rows) ()

let render_companies_panel grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~(groups : Wire_fleet.company_group list)
    ~live_failing_keepers ~resting_keepers ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let total_keepers =
      List.fold_left
        (fun acc (g : Wire_fleet.company_group) -> acc + List.length g.keepers)
        0 groups
    in
    let title, subtitle =
      match model.fleet.keepers with
      | Observed.Value _ ->
          let organizations = List.length groups in
          let label =
            match lang with
            | Say.Lang_ko -> int_s organizations ^ "개 자율 조직"
            | Say.Lang_en -> int_s organizations ^ " Autonomous Companies"
          in
          let keepers =
            match lang with
            | Say.Lang_ko -> int_s total_keepers ^ " 키퍼"
            | Say.Lang_en -> int_s total_keepers ^ " Keepers"
          in
          let spend = Runtime_store.spend_24h_breakdown model.runtime in
          let subtitle =
            match spend.system_unattributed_usd with
            | None -> keepers
            | Some usd ->
                let system =
                  match lang with Say.Lang_ko -> "시스템" | Say.Lang_en -> "Sys"
                in
                keepers ^ " · " ^ system ^ " "
                ^ Format_val.format_value Format_val.Usd usd
          in
          (label, Some subtitle)
      | Observed.Loading _ | Observed.Failed _ | Observed.Absent | Observed.Unreported ->
          ( (match lang with
             | Say.Lang_ko -> "자율 조직"
             | Say.Lang_en -> "Autonomous Companies"),
            None )
    in
    let hotkey =
      Say.resolve lang
        (Say.make ~ko:"[4] 키퍼 · [Enter] 상세" ~en:"[4] Keepers · [Enter]")
    in
    let pane_focused =
      Model.body_has_focus model
      && Model.equal_pulse_pane (Model.active_pulse_pane model)
           Model.Pulse_companies
    in
    let comp_badge =
      if Observed.is_stale model.fleet.keepers then
        Some
          {
            Card.glyph = Some Glyph.Transport_stale;
            text = Say.resolve lang (Say.make ~ko:"지연" ~en:"Stale");
            tone = Some Theme.Status_attention;
          }
      else if model.fleet.roster_truncated then
        let tot = Option.value model.fleet.roster_total ~default:total_keepers in
        Some
          {
            Card.glyph = Some Glyph.Warning_triangle;
            text = int_s total_keepers ^ "/" ^ int_s tot;
            tone = Some Theme.Status_attention;
          }
      else None
    in
    let inner =
      Card.draw ~cache grid ~rect ~theme
        {
          (Card.default_spec ~title) with
          subtitle;
          badge = comp_badge;
          hotkey = Some hotkey;
          focused = pane_focused;
        }
    in
    if not (Rect.is_empty inner) then begin
      let bg = Color.of_rgb theme.surface_1 in
      let hdr_bg = Color.of_rgb theme.surface_2 in
      let pad_x = Layout.card_pad_x_for_width bp inner.w in
      let whisper_st = Typography.whisper ~bg theme in
      let hdr_st = Typography.structure ~bg:hdr_bg ~bold:true theme in
      let crit_st = Typography.status ~bg ~bold:true theme Theme.Status_critical in
      match model.fleet.keepers with
      | Observed.Loading _ ->
          let msg =
            Say.resolve lang
              (Say.make
                 ~ko:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " 키퍼 조직 불러오는 중...")
                 ~en:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " Loading companies & fleet..."))
          in
          ignore
            (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x) ~y:inner.y
               ~style:whisper_st msg)
      | Observed.Failed { reason; _ } ->
          let msg =
            Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Live_failing) reason
          in
          ignore
            (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x) ~y:inner.y
               ~style:crit_st
               (Grapheme.truncate_to_width
                  ~max_width:(Int.max 0 (inner.w - (2 * pad_x)))
                  msg))
      | Observed.Absent | Observed.Unreported ->
          let msg =
            Say.resolve lang
              (Say.make
                 ~ko:(Glyph.to_utf8 Glyph.Live_idle ^ " 조직 데이터 대기 중")
                 ~en:(Glyph.to_utf8 Glyph.Live_idle ^ " Awaiting fleet snapshot"))
          in
          ignore
            (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x) ~y:inner.y
               ~style:whisper_st msg)
      | Observed.Value _ -> (
          if groups = [] then
            let unreadable_count = List.length model.fleet.unreadable_keepers in
            if unreadable_count > 0 then
              let msg =
                Say.resolve lang
                  (Say.make
                     ~ko:(Printf.sprintf "%s 설정을 읽지 못한 키퍼 %d개"
                            (Glyph.to_utf8 Glyph.Live_failing) unreadable_count)
                     ~en:(Printf.sprintf "%s %d keepers with unreadable meta"
                            (Glyph.to_utf8 Glyph.Live_failing) unreadable_count))
              in
              ignore
                (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x)
                   ~y:inner.y ~style:crit_st msg)
            else
              let msg =
                Say.resolve lang
                  (Say.make
                     ~ko:(Glyph.to_utf8 Glyph.Live_idle ^ " 등록된 키퍼 없음")
                     ~en:(Glyph.to_utf8 Glyph.Live_idle ^ " No keepers registered"))
              in
              ignore
                (Cell_grid.put_text ~clip:inner grid ~x:(inner.x + pad_x)
                   ~y:inner.y ~style:whisper_st msg)
          else
            let unreadable_count = List.length model.fleet.unreadable_keepers in
            let show_fail_footer =
              (live_failing_keepers <> [] || resting_keepers <> []
              || unreadable_count > 0)
              && inner.h >= 4
            in
            let table_h =
              Int.max 1 (inner.h - (if show_fail_footer then 1 else 0))
            in
            let compact =
              Layout.equal_breakpoint bp Layout.Compact
              || Layout.equal_breakpoint bp Layout.Micro
            in
            let show_hdr = table_h >= 2 in
            let show_hdr_sep = (not compact) && show_hdr && table_h >= 4 in
            let hdr_rows =
              (if show_hdr then 1 else 0) + (if show_hdr_sep then 1 else 0)
            in
            let start_y = inner.y + hdr_rows in
            let show_infra = inner.w >= 66 in
            let show_spark = inner.w >= 44 in
            let spark_w =
              if compact || inner.w < 58 then 8 else Int.min 12 (inner.w / 6)
            in
            let out_w = 7 in
            let infra_w = if show_infra then 9 else 0 in
            let act_w = 5 in
            let buckets_w = if inner.w >= 54 then 12 else 0 in
            let right_pad = pad_x in
            let left_gutter = Int.max 2 pad_x in
            let fixed_w =
              left_gutter + right_pad + act_w + 1
              + (if buckets_w > 0 then buckets_w + 2 else 0)
              + (if show_spark then spark_w + 2 else 0)
              + out_w + 1
              + (if show_infra then infra_w + 1 else 0)
            in
            let name_w = Int.max 12 (inner.w - fixed_w) in
            if show_hdr then begin
              let hdr_r = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
              Cell_grid.fill_rect ~clip:inner grid ~rect:hdr_r ~style:hdr_st ();
              let hx = ref (inner.x + left_gutter) in
              ignore
                (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                   ~style:hdr_st
                   (Grapheme.truncate_to_width ~max_width:name_w
                      (Say.resolve lang (Say.make ~ko:"조직" ~en:"Company"))));
              hx := !hx + name_w + 1;
              ignore
                (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                   ~style:hdr_st
                   (Grapheme.truncate_to_width ~max_width:act_w
                      (Say.resolve lang (Say.make ~ko:"활성" ~en:"Act"))));
              hx := !hx + act_w + 1;
              if buckets_w > 0 then begin
                ignore
                  (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                     ~style:hdr_st buckets_hdr_str);
                hx := !hx + buckets_w + 2
              end;
              if show_spark then begin
                ignore
                  (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                     ~style:hdr_st
                     (Grapheme.truncate_to_width ~max_width:spark_w "24h"));
                hx := !hx + spark_w + 2
              end;
              if show_infra then begin
                ignore
                  (Cell_grid.put_text ~clip:hdr_r grid ~x:!hx ~y:inner.y
                     ~style:hdr_st
                     (Grapheme.truncate_to_width ~max_width:infra_w
                        (Say.resolve lang (Say.make ~ko:"인프라" ~en:"Infra"))));
                hx := !hx + infra_w + 1
              end;
              let out_hdr =
                Say.resolve lang (Say.make ~ko:"성과" ~en:"Output")
              in
              let oh_w = Grapheme.display_width out_hdr in
              ignore
                (Cell_grid.put_text ~clip:hdr_r grid
                   ~x:(Rect.right inner - right_pad - oh_w)
                   ~y:inner.y ~style:hdr_st out_hdr)
            end;
            if show_hdr_sep then
              Card.draw_hairline ~bg grid ~rect:inner ~y:(inner.y + 1) ~theme;
            let groups_arr = Array.of_list groups in
            let total_groups = Array.length groups_arr in
            let sel_group_idx =
              let by_selected_keeper =
                match model.fleet.selected_keeper with
                | None -> None
                | Some name ->
                    let rec find i =
                      if i >= total_groups then None
                      else if
                        List.exists
                          (fun (m : Wire_fleet.keeper_summary) ->
                            String.equal m.name name)
                          groups_arr.(i).keepers
                      then Some i
                      else find (i + 1)
                    in
                    find 0
              in
              match by_selected_keeper with
              | Some idx -> idx
              | None ->
                  if total_groups <= 0 then 0
                  else
                    Int.max 0
                      (Int.min (total_groups - 1) model.fleet.selected_index)
            in
            let sandbox_sets = lazy (build_sandbox_sets model) in
            let done_by_assignee = lazy (build_done_tasks_by_assignee model) in
            let viewport_rows = Int.max 0 (table_h - hdr_rows) in
            let start_group, _ =
              Table.compute_viewport ~total_rows:total_groups ~viewport_rows
                ~scroll:model.fleet.pulse_scroll_offset
                ~selected:(Some sel_group_idx)
            in
            let max_rows =
              Int.min viewport_rows (Int.max 0 (total_groups - start_group))
            in
            let attn_fg =
              Color.of_rgb (Theme.status_color theme Theme.Status_attention)
            in
            let work_fg =
              Color.of_rgb (Theme.status_color theme Theme.Status_active)
            in
            let ok_fg = Color.of_rgb (Theme.status_color theme Theme.Status_ok) in
            let crit_fg =
              Color.of_rgb (Theme.status_color theme Theme.Status_critical)
            in
            let mut_fg = Color.of_rgb theme.text_muted in
            let base_pri_st = Typography.primary ~bg theme in
            let base_struct_st = Typography.structure ~bg theme in
            let base_whisper_ni_st = Typography.whisper ~bg ~italic:false theme in
            let base_ok_st = Typography.status ~bg theme Theme.Status_ok in
            let base_attn_bold_st =
              Style.make ~fg:attn_fg ~bg ~attrs:Attr.bold ()
            in
            let base_work_bold_st =
              Style.make ~fg:work_fg ~bg ~attrs:Attr.bold ()
            in
            let base_ok_bold_st = Style.make ~fg:ok_fg ~bg ~attrs:Attr.bold () in
            let base_crit_bold_st =
              Style.make ~fg:crit_fg ~bg ~attrs:Attr.bold ()
            in
            let base_mut_st = Style.make ~fg:mut_fg ~bg () in
            for i = 0 to max_rows - 1 do
              let idx = start_group + i in
              let g = groups_arr.(idx) in
              let py = start_y + i in
              let row_r = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
              let is_row_selected = Int.equal idx sel_group_idx in
              let is_sel = pane_focused && is_row_selected in
              let rbg, name_st, struct_st, row_whisper_st, row_whisper_ni_st,
                  row_ok_st, row_attn_st, row_pri_st, row_mut_st,
                  row_b_attn_st, row_b_work_st, row_b_ok_st, row_b_crit_st =
                if is_sel || is_row_selected then begin
                  let rbg =
                    Color.of_rgb
                      (if is_sel then theme.selection_bg else theme.surface_2)
                  in
                  let pri = Typography.primary ~bg:rbg theme in
                  Cell_grid.fill_rect ~clip:inner grid ~rect:row_r ~style:pri ();
                  if is_sel then
                    Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
                      ~style:(Typography.accent ~bg:rbg ~bold:true theme)
                      Glyph.Left_rail
                  else
                    Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
                      ~style:
                        (Style.make ~fg:(Color.of_rgb theme.border_inactive)
                           ~bg:rbg ())
                      Glyph.Left_rail;
                  ( rbg,
                    (if is_sel then Typography.anchor ~bg:rbg theme else pri),
                    Typography.structure ~bg:rbg theme,
                    Typography.whisper ~bg:rbg theme,
                    Typography.whisper ~bg:rbg ~italic:false theme,
                    Typography.status ~bg:rbg theme Theme.Status_ok,
                    Typography.status ~bg:rbg ~bold:true theme
                      Theme.Status_attention,
                    pri,
                    Style.make ~fg:mut_fg ~bg:rbg (),
                    Style.make ~fg:attn_fg ~bg:rbg ~attrs:Attr.bold (),
                    Style.make ~fg:work_fg ~bg:rbg ~attrs:Attr.bold (),
                    Style.make ~fg:ok_fg ~bg:rbg ~attrs:Attr.bold (),
                    Style.make ~fg:crit_fg ~bg:rbg ~attrs:Attr.bold () )
                end
                else
                  ( bg,
                    base_pri_st,
                    base_struct_st,
                    whisper_st,
                    base_whisper_ni_st,
                    base_ok_st,
                    base_attn_bold_st,
                    base_pri_st,
                    base_mut_st,
                    base_attn_bold_st,
                    base_work_bold_st,
                    base_ok_bold_st,
                    base_crit_bold_st )
              in
              let x = ref (inner.x + left_gutter) in
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:name_st
                   (Grapheme.truncate_to_width ~max_width:name_w g.company));
              x := !x + name_w + 1;
              let hc = Fleet_store.fleet_health_counts g.keepers in
              let act_s = int_s hc.active ^ "/" ^ int_s hc.total in
              let act_st =
                if hc.failing > 0 then row_attn_st
                else if hc.active > 0 then row_ok_st
                else row_whisper_ni_st
              in
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:act_st
                   (Grapheme.truncate_to_width ~max_width:act_w act_s));
              x := !x + act_w + 1;
              if buckets_w > 0 then begin
                let put_count n bold_st =
                  let s, st =
                    if n > 0 then (int_pad2_s n, bold_st)
                    else (sep_dot_space, row_mut_st)
                  in
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:st s);
                  x := !x + 3
                in
                put_count g.attention_count row_b_attn_st;
                put_count (hc.working + hc.degraded) row_b_work_st;
                put_count hc.healthy row_b_ok_st;
                put_count hc.failing row_b_crit_st;
                x := !x + 2
              end;
              if show_spark then begin
                let samples = sparkline_samples_of_floats g.sparkline_24h in
                if Array.length samples > 0 then
                  ignore
                    (Chart.draw_sparkline_run ~clip:row_r grid ~x:!x ~y:py
                       ~width:spark_w ~theme ~bg:rbg
                       ~unicode:caps.unicode_blocks
                       ~gradient:Chart.Gradient.Cool_flow samples)
                else
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                       ~style:row_whisper_st
                       (Glyph.to_utf8 Glyph.Missing_absent));
                x := !x + spark_w + 2
              end;
              if show_infra then begin
                let tag = company_infra_tag ~sandbox_sets g in
                if String.length tag > 0 then
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                       ~style:struct_st
                       (Grapheme.truncate_to_width ~max_width:infra_w tag));
                x := !x + infra_w + 1
              end;
              let out_txt = company_spend_or_turns ~done_by_assignee g in
              let fit_out =
                Grapheme.truncate_to_width ~max_width:out_w out_txt
              in
              let ow = Grapheme.display_width fit_out in
              let ox = Int.max !x (Rect.right inner - right_pad - ow) in
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:ox ~y:py
                   ~style:(if g.cost_24h_usd > 0.005 then row_pri_st else struct_st)
                   fit_out)
            done;
            if show_fail_footer then begin
              let fy = Rect.bottom inner - 1 in
              let fail_r = Rect.make ~x:inner.x ~y:fy ~w:inner.w ~h:1 in
              let is_critical =
                live_failing_keepers <> [] || unreadable_count > 0
              in
              let footer_tone =
                if is_critical then Theme.Status_critical
                else Theme.Status_attention
              in
              let footer_st =
                if is_critical then crit_st
                else Typography.status ~bg ~bold:true theme Theme.Status_attention
              in
              Card.draw_left_rail ~bg ~tone:footer_tone grid ~x:inner.x ~y:fy
                ~h:1 ~theme;
              let fail_part =
                match live_failing_keepers with
                | [] -> None
                | first :: _ ->
                    let names =
                      live_failing_keepers
                      |> List.map (fun (k : Wire_fleet.keeper_summary) -> k.name)
                      |> String.concat ", "
                    in
                    let cause =
                      match
                        Fleet_store.diagnostics_for ~keeper:first.name
                          model.fleet
                      with
                      | Some d -> (
                          match
                            (d.runtime_blocker_summary, d.last_failure_cause)
                          with
                          | Some s, _ -> " (" ^ s ^ ")"
                          | None, Some c -> " (" ^ c ^ ")"
                          | None, None -> "")
                      | None -> ""
                    in
                    Some
                      (Say.resolve lang
                         (Say.make
                            ~ko:(Printf.sprintf "%s 실시간 오류: %s%s"
                                   (Glyph.to_utf8 Glyph.Live_failing)
                                   names cause)
                            ~en:(Printf.sprintf "%s Live fault: %s%s"
                                   (Glyph.to_utf8 Glyph.Live_failing)
                                   names cause)))
              in
              let rest_part =
                match resting_keepers with
                | [] -> None
                | _ :: _ ->
                    let names =
                      resting_keepers
                      |> List.map (fun (k : Wire_fleet.keeper_summary) -> k.name)
                      |> String.concat ", "
                    in
                    Some
                      (Say.resolve lang
                         (Say.make
                            ~ko:(Printf.sprintf "%s 경로 휴식: %s"
                                   (Glyph.to_utf8 Glyph.Live_paused) names)
                            ~en:(Printf.sprintf "%s Path rest: %s"
                                   (Glyph.to_utf8 Glyph.Live_paused) names)))
              in
              let unread_part =
                if unreadable_count > 0 then
                  Some
                    (Say.resolve lang
                       (Say.make
                          ~ko:(Printf.sprintf "%d 메타 오류" unreadable_count)
                          ~en:(Printf.sprintf "%d unreadable" unreadable_count)))
                else None
              in
              let line =
                String.concat Typography.sep_dot
                  (List.filter_map Fun.id [ fail_part; rest_part; unread_part ])
              in
              ignore
                (Cell_grid.put_text ~clip:fail_r grid ~x:(inner.x + 2) ~y:fy
                   ~style:footer_st
                   (Grapheme.truncate_to_width
                      ~max_width:(Int.max 0 (inner.w - 3))
                      line))
            end)
    end

(* ---------- Panel C: Active Goals & 24h Daily Scorecard (Kills Left Void!) ---------- *)

let render_goals_and_scorecard_panel grid ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~(model : Model.t) ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let goals = Work_store.pulse_active_goals model.work in
    let goals_read = Work_store.goals_read model.work in
    let goals_notice =
      let text ~ko ~en = Some (Say.resolve lang (Say.make ~ko ~en)) in
      match goals_read with
      | Observed.Loading _ -> text ~ko:"목표 불러오는 중" ~en:"Loading goals"
      | Observed.Failed _ -> text ~ko:"목표 조회 실패" ~en:"Goals unavailable"
      | Observed.Value { freshness = Observed.Stale; _ } ->
          text ~ko:"목표 마지막 조회" ~en:"Last goal read"
      | Observed.Unreported | Observed.Absent ->
          text ~ko:"목표 미관측" ~en:"Goals not observed"
      | Observed.Value { freshness = Observed.Fresh; _ } -> None
    in
    let pane_focused =
      Model.body_has_focus model
      && Model.equal_pulse_pane (Model.active_pulse_pane model) Model.Pulse_goals
    in
    let title =
      Say.resolve lang
        (Say.make ~ko:"진행 중인 목표" ~en:"Active Goals")
    in
    let badge =
      if goals <> [] && Option.is_none goals_notice then
        let n_s = int_s (List.length goals) in
        Some
          {
            Card.glyph = None;
            text =
              (match lang with
               | Say.Lang_ko -> n_s ^ " 진행"
               | Say.Lang_en -> n_s ^ " active");
            tone = Some Theme.Status_active;
          }
      else None
    in
    let inner =
      Card.draw ~cache grid ~rect ~theme
        {
          (Card.default_spec ~title) with
          badge;
          subtitle = (if goals = [] then None else goals_notice);
          hotkey =
            Some
              (Say.resolve lang
                 (Say.make ~ko:"[2] 목표" ~en:"[2] Goals"));
          focused = pane_focused;
        }
    in
    let pad_x = Layout.card_pad_x_for_width bp inner.w in
    let content = Card.pad_inner ~pad_x inner in
    if not (Rect.is_empty content) then begin
      let bg = Color.of_rgb theme.surface_1 in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let attn_st =
        Typography.status ~bg ~bold:true theme Theme.Status_attention
      in
      let planning_fresh =
        match model.work.planning with
        | Observed.Value { freshness = Observed.Fresh; _ } -> true
        | Observed.Value { freshness = Observed.Stale; _ } | Observed.Failed _ | Observed.Loading _
        | Observed.Unreported | Observed.Absent -> false
      in
      let goal_completion_tbl =
        if planning_fresh && goals <> [] then Some (Hashtbl.create 16) else None
      in
      let unlinked =
        let acc = ref 0 in
        List.iter
          (fun (tk : Wire_work.task) ->
            match tk.goal_link with
            | Wire_work.Unlinked -> incr acc
            | Wire_work.Linked gid -> (
                match goal_completion_tbl with
                | None -> ()
                | Some tbl ->
                    let is_done =
                      match tk.status with
                      | Wire_work.Done _ -> 1
                      | Wire_work.Todo
                      | Wire_work.Claimed _
                      | Wire_work.InProgress _
                      | Wire_work.AwaitingVerification _
                      | Wire_work.Cancelled _ -> 0
                    in
                    (match Hashtbl.find_opt tbl gid with
                     | Some (d, tot) ->
                         d := !d + is_done;
                         incr tot
                     | None -> Hashtbl.add tbl gid (ref is_done, ref 1))))
          (Work_store.tasks model.work);
        !acc
      in
      let unattrib = candle_unattributed_count model in
      let top_c = top_contributors_summary model in
      let top_line =
        if String.equal top_c "" then ""
        else
          Say.resolve lang
            (Say.make ~ko:("상위: " ^ top_c) ~en:("Top: " ^ top_c))
      in
      let vel_line =
        match latest_velocity_pair model with
        | Some (u, d) ->
            Printf.sprintf "%s %s %s %s"
              (Glyph.to_utf8 Glyph.Delta_up)
              (Format_val.format_value Format_val.Count u)
              (Glyph.to_utf8 Glyph.Delta_down)
              (Format_val.format_value Format_val.Count d)
        | None -> ""
      in
      let has_top_vel =
        (not (String.equal top_line "")) || not (String.equal vel_line "")
      in
      let has_warn = unlinked > 0 || unattrib > 0 in
      (* Reserve only non-redundant footer rows (top contributors / velocity
         and unlinked/unattributed warnings); 24h KPIs already live in the top
         Hero KPI Band. *)
      let score_rows =
        let want =
          (if has_top_vel then 1 else 0) + (if has_warn then 1 else 0)
        in
        if content.h >= want + 2 then want
        else if content.h >= 3 && has_warn then 1
        else 0
      in
      let goals_budget = Int.max 0 (content.h - score_rows) in
      let y = ref content.y in
      let goals_bottom = content.y + goals_budget in
      if goals_budget > 0 then begin
        if goals = [] then begin
          ignore
            (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:!y
               ~style:whisper_st
               (Grapheme.truncate_to_width ~max_width:content.w
                  (match goals_notice with
                  | Some notice -> notice
                  | None ->
                      Say.resolve lang
                        (Say.make
                           ~ko:"진행 중인 목표 없음 · [2] 파이프라인에서 생성"
                           ~en:"No active goals · create in [2] Pipeline"))));
          incr y
        end
        else
          let arr = Array.of_list goals in
          let n_goals = Array.length arr in
          let sel_goal_idx =
            if n_goals <= 0 then 0
            else Int.max 0 (Int.min (n_goals - 1) model.work.pulse_goal_index)
          in
          let show_measure = goals_budget >= (n_goals * 2) in
          let rows_per_goal = if show_measure then 2 else 1 in
          let vis_goals = Int.max 1 (goals_budget / rows_per_goal) in
          let start_goal_idx =
            if n_goals <= vis_goals then 0
            else
              Int.max 0
                (Int.min (n_goals - vis_goals) (sel_goal_idx - vis_goals + 1))
          in
          let base_pri_st = Typography.primary ~bg theme in
          let base_anchor_st = Typography.anchor ~bg theme in
          let base_ok_bold_st =
            Typography.status ~bg ~bold:true theme Theme.Status_ok
          in
          let base_act_bold_st =
            Typography.status ~bg ~bold:true theme Theme.Status_active
          in
          for i = start_goal_idx to n_goals - 1 do
            if !y < goals_bottom then begin
              let g = arr.(i) in
              let py = !y in
              let is_row_selected = Int.equal i sel_goal_idx in
              let is_sel = pane_focused && is_row_selected in
              let rbg, row_pri_st, row_anchor_st, row_struct_st,
                  row_ok_st, row_act_st, row_attn_st =
                if is_sel || is_row_selected then begin
                  let rbg =
                    Color.of_rgb
                      (if is_sel then theme.selection_bg else theme.surface_2)
                  in
                  let pri = Typography.primary ~bg:rbg theme in
                  let row_full = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
                  Cell_grid.fill_rect ~clip:inner grid ~rect:row_full ~style:pri ();
                  let rail_st =
                    if is_sel then Typography.accent ~bg:rbg ~bold:true theme
                    else
                      Style.make ~fg:(Color.of_rgb theme.border_inactive)
                        ~bg:rbg ()
                  in
                  Cell_grid.put_glyph ~clip:row_full grid ~x:inner.x ~y:py
                    ~style:rail_st Glyph.Left_rail;
                  ( rbg,
                    pri,
                    Typography.anchor ~bg:rbg theme,
                    Typography.structure ~bg:rbg theme,
                    Typography.status ~bg:rbg ~bold:true theme Theme.Status_ok,
                    Typography.status ~bg:rbg ~bold:true theme Theme.Status_active,
                    Typography.status ~bg:rbg ~bold:true theme
                      Theme.Status_attention )
                end
                else
                  ( bg,
                    base_pri_st,
                    base_anchor_st,
                    struct_st,
                    base_ok_bold_st,
                    base_act_bold_st,
                    attn_st )
              in
              let row_r = Rect.make ~x:content.x ~y:py ~w:content.w ~h:1 in
              let phase_g, phase_st =
                match g.phase with
                | Wire_work.Awaiting_confirmation ->
                    (Glyph.Action_required, row_attn_st)
                | Wire_work.Verifying -> (Glyph.Live_working, row_act_st)
                | Wire_work.Executing
                | Wire_work.Completed
                | Wire_work.Dropped
                | Wire_work.Paused _
                | Wire_work.Blocked _ ->
                    (Glyph.Live_healthy, row_ok_st)
              in
              let completion =
                match goal_completion_tbl with
                | None -> None
                | Some tbl -> (
                    match Hashtbl.find_opt tbl g.id with
                    | Some (d, tot) when !tot > 0 -> Some (!d, !tot)
                    | Some _ | None -> None)
              in
              let cnt_txt =
                match completion, g.phase with
                | Some (done_count, total), _ -> (
                    match lang with
                    | Say.Lang_ko ->
                        "표시 " ^ int_s done_count ^ "/" ^ int_s total
                    | Say.Lang_en ->
                        int_s done_count ^ "/" ^ int_s total ^ " shown")
                | None, Wire_work.Awaiting_confirmation ->
                    Say.resolve lang (Say.make ~ko:"확정 대기" ~en:"confirm")
                | None, Wire_work.Verifying ->
                    Say.resolve lang (Say.make ~ko:"검증 단계" ~en:"verification")
                | None, (Wire_work.Executing | Wire_work.Completed | Wire_work.Dropped
                        | Wire_work.Paused _ | Wire_work.Blocked _) ->
                    Glyph.to_utf8 Glyph.Missing_absent
              in
              let cnt_w = Grapheme.display_width cnt_txt in
              let bar_w = if content.w >= 42 && Option.is_some completion then 8 else 0 in
              let right_total_w =
                cnt_w + (if bar_w > 0 then bar_w + 1 else 0)
              in
              let p_adv =
                Cell_grid.put_text ~clip:row_r grid ~x:content.x ~y:py
                  ~style:phase_st
                  (Glyph.to_utf8 phase_g ^ " P" ^ int_s g.priority ^ " ")
              in
              let tx = content.x + p_adv in
              let right_x = Rect.right content - right_total_w in
              let title_w = Int.max 0 (right_x - tx - 2) in
              if title_w > 3 then
                ignore
                  (Cell_grid.put_text ~clip:row_r grid ~x:tx ~y:py
                     ~style:
                       (if is_sel then row_anchor_st
                        else
                          match g.phase with
                          | Wire_work.Awaiting_confirmation -> row_anchor_st
                          | Wire_work.Executing
                          | Wire_work.Verifying
                          | Wire_work.Completed
                          | Wire_work.Dropped
                          | Wire_work.Paused _
                          | Wire_work.Blocked _ ->
                              row_pri_st)
                     (Grapheme.truncate_to_width ~max_width:title_w g.title));
              (match completion with
              | Some (done_count, total) when bar_w > 0 && right_x > tx ->
                  ignore
                    (Chart.draw_ratio_bar_run ~clip:row_r grid ~x:right_x ~y:py
                       ~width:bar_w ~theme ~bg:rbg ~unicode:caps.unicode_blocks
                       ~gradient:Chart.Gradient.Efficiency
                       ~ratio:(float_of_int done_count /. float_of_int total))
              | Some _ | None -> ());
              let cx = Rect.right content - cnt_w in
              if cx > tx then
                ignore
                  (Cell_grid.put_text ~clip:row_r grid ~x:cx ~y:py
                     ~style:row_struct_st cnt_txt);
              incr y;
              if show_measure && !y < goals_bottom && not (String.equal (String.trim g.measure) "") then begin
                let mr = Rect.make ~x:(content.x + 2) ~y:!y ~w:(Int.max 0 (content.w - 2)) ~h:1 in
                ignore
                  (Cell_grid.put_text ~clip:mr grid ~x:mr.x ~y:!y ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:mr.w g.measure));
                incr y
              end
            end
          done
      end;
      if score_rows > 0 then begin
        let cy = ref (Rect.bottom content - score_rows) in
        let show_top_row =
          has_top_vel && ((not has_warn) || score_rows >= 2)
        in
        if show_top_row && !cy < Rect.bottom content then begin
          let r2 = Rect.make ~x:content.x ~y:!cy ~w:content.w ~h:1 in
          put_left_right grid ~clip:r2 ~y:!cy ~left_text:top_line
            ~left_style:struct_st ~right_text:vel_line ~right_style:whisper_st;
          incr cy
        end;
        if has_warn && !cy < Rect.bottom content then begin
          let r3 = Rect.make ~x:content.x ~y:!cy ~w:content.w ~h:1 in
          Card.draw_left_rail ~bg ~tone:Theme.Status_attention grid ~x:content.x
            ~y:!cy ~h:1 ~theme;
          let parts =
            (if unlinked > 0 then
               [
                 (match lang with
                  | Say.Lang_ko -> "미연결 작업 " ^ int_s unlinked ^ "건"
                  | Say.Lang_en -> int_s unlinked ^ " unlinked tasks");
               ]
             else [])
            @
            if unattrib > 0 then
              [
                (match lang with
                 | Say.Lang_ko -> int_s unattrib ^ " 미귀속 캔들"
                 | Say.Lang_en -> int_s unattrib ^ " unattributed candle");
              ]
            else []
          in
          let warn =
            Glyph.to_utf8 Glyph.Warning_triangle
            ^ " "
            ^ String.concat Typography.sep_dot parts
          in
          ignore
            (Cell_grid.put_text ~clip:r3 grid ~x:(content.x + 2) ~y:!cy
               ~style:attn_st
               (Grapheme.truncate_to_width
                  ~max_width:(Int.max 0 (content.w - 2))
                  warn))
        end
      end
    end

(* ---------- Panel D: World Pulse (Signal-First Board + World Memory & Candle Footer) ---------- *)

let[@inline] is_trim_ws = function
  | ' ' | '\t' | '\n' | '\r' | '\012' -> true
  | _ -> false

let one_line_excerpt_bounded ~max_width s =
  let len = String.length s in
  let rec skip_l i =
    if i < len && is_trim_ws (String.unsafe_get s i) then skip_l (i + 1) else i
  in
  let start = skip_l 0 in
  if start >= len || max_width <= 0 then ""
  else
    let rec skip_r i =
      if i > start && is_trim_ws (String.unsafe_get s (i - 1)) then
        skip_r (i - 1)
      else i
    in
    let stop = skip_r len in
    let trimmed_len = stop - start in
    let budget = (max_width + 4) * 6 in
    let copy_len =
      if trimmed_len <= budget then trimmed_len
      else
        let rec align k =
          if k > 0 && (Char.code (String.unsafe_get s (start + k)) land 0xC0) = 0x80
          then align (k - 1)
          else k
        in
        align budget
    in
    let b = Bytes.create copy_len in
    for i = 0 to copy_len - 1 do
      let c = String.unsafe_get s (start + i) in
      let c' =
        match c with '\n' | '\r' | '\t' -> ' ' | _ -> c
      in
      Bytes.unsafe_set b i c'
    done;
    Bytes.unsafe_to_string b

let render_world_pulse_panel grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~(hero : Model.pulse_hero_metrics) ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let threads = Knowledge_store.hottest_signal_threads model.knowledge in
    let pane_focused =
      Model.body_has_focus model
      && Model.equal_pulse_pane (Model.active_pulse_pane model) Model.Pulse_world
    in
    let title =
      Say.resolve lang
        (Say.make ~ko:"월드 펄스 · 인기 토론" ~en:"World Pulse · Hot Threads")
    in
    let badge : Card.badge =
      let n = List.length threads in
      {
        glyph = Some Glyph.Live_healthy;
        text =
          (match lang with
           | Say.Lang_ko -> "인기순 · " ^ int_s n
           | Say.Lang_en -> "Hot · " ^ int_s n);
        tone = Some Theme.Status_active;
      }
    in
    let hotkey =
      Say.resolve lang
        (if rect.w >= 74 then
           Say.make ~ko:"[Enter] 스레드 · [3] 지식"
             ~en:"[Enter] Thread · [3] Knowledge"
         else Say.make ~ko:"[3] 지식" ~en:"[3] Knowledge")
    in
    let inner =
      Card.draw ~cache grid ~rect ~theme
        {
          (Card.default_spec ~title) with
          badge = Some badge;
          hotkey = Some hotkey;
          focused = pane_focused;
        }
    in
    let pad_x = Layout.card_pad_x_for_width bp inner.w in
    let content = Card.pad_inner ~pad_x inner in
    if not (Rect.is_empty content) then begin
      let bg = Color.of_rgb theme.surface_1 in
      let pill_bg = Color.of_rgb theme.surface_2 in
      let pri_st = Typography.primary ~bg theme in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
      let attn_st =
        Typography.status ~bg ~bold:true theme Theme.Status_attention
      in
      let mem_rows = if content.h >= 6 then 2 else 1 in
      let div_rows = if content.h >= 5 then 1 else 0 in
      let thread_rows = Int.max 0 (content.h - mem_rows - div_rows) in
      let y = ref content.y in
      let thread_bottom = content.y + thread_rows in
      if thread_rows > 0 then begin
        match model.knowledge.board with
        | Observed.Loading _ ->
            ignore
              (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:!y
                 ~style:whisper_st
                 (Say.resolve lang
                    (Say.make
                       ~ko:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " 신호 스레드 불러오는 중...")
                       ~en:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " Loading signal threads..."))));
            incr y
        | Observed.Absent | Observed.Unreported | Observed.Failed _ | Observed.Value _ ->
            if threads = [] then begin
              ignore
                (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:!y
                   ~style:whisper_st
                   (Grapheme.truncate_to_width ~max_width:content.w
                      (Say.resolve lang
                         (Say.make
                            ~ko:(Glyph.to_utf8 Glyph.Live_idle ^ " 활성 신호 스레드 없음 (Verify 노이즈 제외)")
                            ~en:(Glyph.to_utf8 Glyph.Live_idle ^ " No active signal threads (Verify noise hidden)")))));
              incr y
            end
            else
              let arr = Array.of_list threads in
              let total = Array.length arr in
              let sel_thread_idx =
                if total <= 0 then 0
                else
                  Int.max 0
                    (Int.min (total - 1) model.knowledge.pulse_thread_index)
              in
              let rich_mode = thread_rows >= 8 && content.w >= 48 in
              let rows_per_thread = if rich_mode then 3 else 1 in
              let vis_threads = Int.max 1 (thread_rows / rows_per_thread) in
              let start_thread_idx =
                if total <= vis_threads then 0
                else
                  Int.max 0
                    (Int.min (total - vis_threads)
                       (sel_thread_idx - vis_threads + 1))
              in
              let pill_struct_bold_st =
                Typography.structure ~bg:pill_bg ~bold:true theme
              in
              let base_anchor_st = Typography.anchor ~bg theme in
              let base_accent_bold_st = Typography.accent ~bg ~bold:true theme in
              let base_whisper_ni_st =
                Typography.whisper ~bg ~italic:false theme
              in
              let rec draw_thread i =
                if i >= total || !y >= thread_bottom then ()
                else begin
                  let p = arr.(i) in
                  let py = !y in
                  let is_row_selected = Int.equal i sel_thread_idx in
                  let is_sel = pane_focused && is_row_selected in
                  let row_anchor_st, row_pri_st, row_struct_st, row_accent_st,
                      row_whisper_st, row_whisper_ni_st =
                    if is_sel || is_row_selected then begin
                      let rbg =
                        Color.of_rgb
                          (if is_sel then theme.selection_bg else theme.surface_2)
                      in
                      let pri = Typography.primary ~bg:rbg theme in
                      let row_full = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
                      Cell_grid.fill_rect ~clip:inner grid ~rect:row_full
                        ~style:pri ();
                      let rail_st =
                        if is_sel then Typography.accent ~bg:rbg ~bold:true theme
                        else
                          Style.make ~fg:(Color.of_rgb theme.border_inactive)
                            ~bg:rbg ()
                      in
                      Cell_grid.put_glyph ~clip:row_full grid ~x:inner.x ~y:py
                        ~style:rail_st Glyph.Left_rail;
                      ( Typography.anchor ~bg:rbg theme,
                        pri,
                        Typography.structure ~bg:rbg theme,
                        Typography.accent ~bg:rbg ~bold:true theme,
                        Typography.whisper ~bg:rbg theme,
                        Typography.whisper ~bg:rbg ~italic:false theme )
                    end
                    else
                      ( base_anchor_st,
                        pri_st,
                        struct_st,
                        base_accent_bold_st,
                        whisper_st,
                        base_whisper_ni_st )
                  in
                  let row_r = Rect.make ~x:content.x ~y:py ~w:content.w ~h:1 in
                  let x = ref content.x in
                  (* Subtle hearth pill *)
                  (match p.hearth with
                   | Some h when not (String.equal (String.trim h) "") ->
                       let ht =
                         " #" ^ Grapheme.truncate_to_width ~max_width:10 h ^ " "
                       in
                       let h_adv =
                         Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                           ~style:pill_struct_bold_st ht
                       in
                       x := !x + h_adv + 1
                   | Some _ | None -> ());
                  (* Succession chain depth badge *)
                  (match p.chain_depth with
                   | Some d when d > 1 ->
                       let c_adv =
                         Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                           ~style:row_accent_st ("[x" ^ int_s d ^ "] ")
                       in
                       x := !x + c_adv
                   | Some _ | None -> ());
                  let eff_ts =
                    match p.updated_at_unix with
                    | Some u when u > p.created_at_unix -> u
                    | Some _ | None -> p.created_at_unix
                  in
                  let age_txt =
                    match
                      Render_util.format_relative_age
                        ~now_unix:model.freshness.last_wall_unix
                        ~at_unix:eff_ts
                    with
                    | Some a -> a
                    | None -> ""
                  in
                  let reply_txt =
                    if p.comment_count > 0 then int_s p.comment_count ^ "c"
                    else ""
                  in
                  if rich_mode && py + 1 < thread_bottom then begin
                    (* Line 1: Hearth + [xN] + Bold text_bright Title *)
                    let title_w = Int.max 0 (Rect.right content - !x) in
                    if title_w > 3 then
                      ignore
                        (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                           ~style:row_anchor_st
                           (Grapheme.truncate_to_width ~max_width:title_w p.title));
                    incr y;
                    (* Line 2: @author · excerpt ... reply_cnt · italic age *)
                    let py2 = !y in
                    let row2 = Rect.make ~x:content.x ~y:py2 ~w:content.w ~h:1 in
                    let rx = ref (Rect.right content) in
                    if not (String.equal age_txt "") then begin
                      let aw = Grapheme.display_width age_txt in
                      rx := !rx - aw;
                      if !rx > content.x + 8 then
                        ignore
                          (Cell_grid.put_text ~clip:row2 grid ~x:!rx ~y:py2
                             ~style:whisper_st age_txt)
                    end;
                    if not (String.equal reply_txt "") then begin
                      let has_age = not (String.equal age_txt "") in
                      let rw = String.length reply_txt in
                      let sw = if has_age then 3 else 0 in
                      rx := !rx - sw - rw;
                      if !rx > content.x + 8 then begin
                        let a =
                          Cell_grid.put_text ~clip:row2 grid ~x:!rx ~y:py2
                            ~style:struct_st reply_txt
                        in
                        if has_age then
                          ignore
                            (Cell_grid.put_text ~clip:row2 grid ~x:(!rx + a)
                               ~y:py2 ~style:base_whisper_ni_st
                               Typography.sep_dot)
                      end
                    end;
                    let left_limit = Int.max content.x (!rx - 2) in
                    let ax = ref (content.x + 1) in
                    let author_s = "@" ^ p.author in
                    let a_adv =
                      Cell_grid.put_text ~clip:row2 grid ~x:!ax ~y:py2
                        ~style:struct_st
                        (Grapheme.truncate_to_width
                           ~max_width:(Int.min 20 (Int.max 0 (left_limit - !ax)))
                           author_s)
                    in
                    ax := !ax + a_adv;
                    let rem_w = left_limit - !ax - 3 in
                    if rem_w > 6 then begin
                      let excerpt = one_line_excerpt_bounded ~max_width:rem_w p.body in
                      if not (String.equal excerpt "") then begin
                        let s_adv =
                          Cell_grid.put_text ~clip:row2 grid ~x:!ax ~y:py2
                            ~style:base_whisper_ni_st
                            Typography.sep_dot
                        in
                        ax := !ax + s_adv;
                        ignore
                          (Cell_grid.put_text ~clip:row2 grid ~x:!ax ~y:py2
                             ~style:whisper_st
                             (Grapheme.truncate_to_width ~max_width:rem_w excerpt))
                      end
                    end;
                    incr y;
                    (* Subtle hairline divider between rich items when room allows *)
                    if i + 1 < total && !y + 2 <= thread_bottom then begin
                      Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:!y ~theme;
                      incr y
                    end;
                    draw_thread (i + 1)
                  end
                  else begin
                    (* Compact single-line thread row *)
                    let meta_w =
                      let rw = String.length reply_txt in
                      let aw = Grapheme.display_width age_txt in
                      if rw > 0 && aw > 0 then rw + 3 + aw else rw + aw
                    in
                    let right_x = Rect.right content - meta_w in
                    let title_w = Int.max 0 (right_x - !x - 1) in
                    if title_w > 3 then
                      ignore
                        (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                           ~style:
                             (if is_sel || i = 0 then row_anchor_st
                              else row_pri_st)
                           (Grapheme.truncate_to_width ~max_width:title_w p.title));
                    if meta_w > 0 && right_x > !x then begin
                      let mx = ref right_x in
                      if not (String.equal reply_txt "") then begin
                        let a =
                          Cell_grid.put_text ~clip:row_r grid ~x:!mx ~y:py
                            ~style:row_struct_st reply_txt
                        in
                        mx := !mx + a;
                        if not (String.equal age_txt "") then
                          let s =
                            Cell_grid.put_text ~clip:row_r grid ~x:!mx ~y:py
                              ~style:row_whisper_ni_st
                              Typography.sep_dot
                          in
                          mx := !mx + s
                      end;
                      if not (String.equal age_txt "") then
                        ignore
                          (Cell_grid.put_text ~clip:row_r grid ~x:!mx ~y:py
                             ~style:row_whisper_st age_txt)
                    end;
                    incr y;
                    draw_thread (i + 1)
                  end
                end
              in
              draw_thread start_thread_idx
      end;
      (* Footer Hairline Band: Live World Memory + Candle Highlight *)
      let mem_y = Rect.bottom content - mem_rows in
      if div_rows = 1 && mem_y - 1 >= content.y then
        Card.draw_hairline ~pad_x ~bg
          ~label:(Say.resolve lang (Say.make ~ko:"월드 기억 · 캔들" ~en:"World Memory & Candle"))
          grid ~rect:inner ~y:(mem_y - 1) ~theme;
      if mem_y >= content.y && mem_y < Rect.bottom content then begin
        let row1 = Rect.make ~x:content.x ~y:mem_y ~w:content.w ~h:1 in
        let unattrib = candle_unattributed_count model in
        match model.knowledge.world_memory with
        | Observed.Failed { reason; _ } ->
            let err_st =
              Typography.status ~bg ~bold:true theme Theme.Status_critical
            in
            let err_msg =
              Printf.sprintf "%s %s: %s"
                (Glyph.to_utf8 Glyph.Live_failing)
                (Say.resolve lang
                   (Say.make ~ko:"월드 기억 조회 실패" ~en:"World Memory failed"))
                reason
            in
            let candle_s, candle_st =
              candle_hero_display ~lang ~theme ~bg ~model ~hero
            in
            put_left_right grid ~clip:row1 ~y:mem_y ~left_text:err_msg
              ~left_style:err_st ~right_text:candle_s ~right_style:candle_st
        | Observed.Loading _ ->
            let loading_msg =
              Printf.sprintf "%s %s"
                (Glyph.to_utf8 Glyph.Transport_reconnecting)
                (Say.resolve lang
                   (Say.make ~ko:"월드 기억 스냅샷 불러오는 중…"
                      ~en:"Loading World Memory snapshot…"))
            in
            let candle_s, candle_st =
              candle_hero_display ~lang ~theme ~bg ~model ~hero
            in
            put_left_right grid ~clip:row1 ~y:mem_y ~left_text:loading_msg
              ~left_style:whisper_st ~right_text:candle_s ~right_style:candle_st
        | Observed.Unreported | Observed.Absent ->
            let unrep_msg =
              match model.knowledge.world_memory with
              | Observed.Unreported ->
                  Printf.sprintf "%s %s"
                    (Glyph.to_utf8 Glyph.Missing_unreported)
                    (Say.resolve lang
                       (Say.make ~ko:"월드 기억 미보고"
                          ~en:"World Memory unreported"))
              | Observed.Absent | Observed.Loading _ | Observed.Failed _
              | Observed.Value _ ->
                  Printf.sprintf "%s %s"
                    (Glyph.to_utf8 Glyph.Missing_absent)
                    (Say.resolve lang
                       (Say.make ~ko:"월드 기억 비어 있음"
                          ~en:"World Memory empty"))
            in
            let candle_s, candle_st =
              candle_hero_display ~lang ~theme ~bg ~model ~hero
            in
            put_left_right grid ~clip:row1 ~y:mem_y ~left_text:unrep_msg
              ~left_style:whisper_st ~right_text:candle_s ~right_style:candle_st
        | Observed.Value { data = wm; _ } ->
            let headline =
              match wm.briefing.text with
              | Some txt when not (String.equal (String.trim txt) "") -> (
                  match String.split_on_char '\n' (String.trim txt) with
                  | h :: _ -> String.trim h
                  | [] -> "")
              | Some _ | None ->
                  Say.resolve lang
                    (match wm.briefing.status with
                     | Wire_knowledge.Briefing_current ->
                         Say.make ~ko:"브리핑 최신" ~en:"Briefing current"
                     | Wire_knowledge.Briefing_stale ->
                         Say.make ~ko:"브리핑 갱신 필요" ~en:"Briefing stale"
                     | Wire_knowledge.Briefing_missing ->
                         Say.make ~ko:"인벤토리 동기화" ~en:"Inventory synced"
                     | Wire_knowledge.Briefing_unavailable ->
                         Say.make ~ko:"브리핑 미가용" ~en:"Briefing unavailable")
            in
            let conflicts_str, conf_st =
              if wm.conflicts_count > 0 then
                ( Printf.sprintf "%s %d %s"
                    (Glyph.to_utf8 Glyph.Action_required)
                    wm.conflicts_count
                    (Say.resolve lang (Say.make ~ko:"충돌" ~en:"conflicts")),
                  attn_st )
              else
                ( Printf.sprintf "%s 0 %s"
                    (Glyph.to_utf8 Glyph.Live_healthy)
                    (Say.resolve lang (Say.make ~ko:"충돌" ~en:"conflicts")),
                  ok_st )
            in
            let counts_str =
              Printf.sprintf "%d %s %s %d %s %s " wm.claims_count
                (Say.resolve lang (Say.make ~ko:"주장" ~en:"claims"))
                (Glyph.to_utf8 Glyph.Separator_dot)
                wm.facts_count
                (Say.resolve lang (Say.make ~ko:"사실" ~en:"facts"))
                (Glyph.to_utf8 Glyph.Separator_dot)
            in
            let stats_w =
              Grapheme.display_width counts_str
              + Grapheme.display_width conflicts_str
            in
            let stats_x = Rect.right content - stats_w in
            let hl_w = Int.max 0 (stats_x - content.x - 2) in
            if hl_w > 6 then
              ignore
                (Cell_grid.put_text ~clip:row1 grid ~x:content.x ~y:mem_y
                   ~style:pri_st
                   (Grapheme.truncate_to_width ~max_width:hl_w headline));
            if stats_x >= content.x then begin
              let a1 =
                Cell_grid.put_text ~clip:row1 grid ~x:stats_x ~y:mem_y
                  ~style:struct_st counts_str
              in
              ignore
                (Cell_grid.put_text ~clip:row1 grid ~x:(stats_x + a1) ~y:mem_y
                   ~style:conf_st conflicts_str)
            end;
            if mem_rows >= 2 && mem_y + 1 < Rect.bottom content then begin
              let row2 =
                Rect.make ~x:content.x ~y:(mem_y + 1) ~w:content.w ~h:1
              in
              let wiki_part =
                match Observed.to_option model.knowledge.wiki_index with
                | Some wi ->
                    if wi.lint.total_findings > 0 then
                      Printf.sprintf "Wiki %dp (%s%d)" wi.pages_total
                        (Glyph.to_utf8 Glyph.Warning_triangle)
                        wi.lint.total_findings
                    else Printf.sprintf "Wiki %dp" wi.pages_total
                | None -> ""
              in
              let left_line = wiki_part in
              let right_candle, right_st =
                if unattrib > 0 then
                  ( Printf.sprintf "%s%d %s"
                      (Glyph.to_utf8 Glyph.Warning_triangle)
                      unattrib
                      (Say.resolve lang
                         (Say.make ~ko:"미귀속" ~en:"unattributed")),
                    attn_st )
                else candle_hero_display ~lang ~theme ~bg ~model ~hero
              in
              put_left_right grid ~clip:row2 ~y:(mem_y + 1)
                ~left_text:left_line
                ~left_style:whisper_st
                ~right_text:right_candle ~right_style:right_st
            end
      end
    end

(* ---------- Compact Available Runtimes · Usage & Balance Strip (h=2, surface_1) ---------- *)

let pulse_window_short_label = function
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
      | Wire_runtime.Window_label_monthly -> "30d"
      | Wire_runtime.Window_label_other raw ->
          Grapheme.truncate_to_width ~max_width:6 (String.trim raw))

let pulse_is_window_stale ~now_unix (w : Wire_runtime.usage_window) =
  match (now_unix, w.resets_at_unix) with
  | Some now, Some rst when Float.is_finite rst && rst > 0.0 ->
      Float.compare rst now <= 0
      && Float.compare w.observed_at_unix rst < 0
  | Some _, Some _ | Some _, None | None, _ -> false

let pulse_runtime_metric ~lang ~now_unix ~(rt : Runtime_store.t)
    (acct : Wire_runtime.account_usage) =
  match acct.cost_state with
  | Format_val.Credit_amount { remaining; total = _; currency } -> (
      match Runtime_store.account_credit_balances_summary ?now_unix acct with
      | _ :: _ :: _ as bals -> (String.concat " + " bals, Theme.Status_ok)
      | [] | [ _ ] ->
          (Format_val.format_credit_amount ~currency remaining, Theme.Status_ok))
  | Format_val.Overage { in_use } ->
      ( Format_val.format_cost acct.cost_state ~lang
      , if in_use then Theme.Status_active else Theme.Status_ok )
  | Format_val.Amount _ -> (
      let cap_rem =
        match acct.state with
        | Wire_runtime.Account_reported ws ->
            List.find_map
              (fun (w : Wire_runtime.usage_window) ->
                match w.utilization with
                | Wire_runtime.Util_usd { used; limit = Some lim }
                  when Float.is_finite lim && lim > 0.0 ->
                    Some (Float.max 0.0 (lim -. used))
                | Wire_runtime.Util_usd _
                | Wire_runtime.Util_credit_balance _
                | Wire_runtime.Util_fraction _
                | Wire_runtime.Util_percent _
                | Wire_runtime.Util_credit_unlimited
                | Wire_runtime.Util_credit_overage _
                | Wire_runtime.Util_credit_retracted ->
                    None)
              ws
        | Wire_runtime.Account_not_reported_since_start
        | Wire_runtime.Account_reported_no_windows _ ->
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
      | Wire_runtime.Account_reported ws ->
          let has_unlimited =
            List.exists
              (fun (w : Wire_runtime.usage_window) ->
                match w.utilization with
                | Wire_runtime.Util_credit_unlimited -> true
                | Wire_runtime.Util_fraction _
                | Wire_runtime.Util_percent _
                | Wire_runtime.Util_usd _
                | Wire_runtime.Util_credit_balance _
                | Wire_runtime.Util_credit_overage _
                | Wire_runtime.Util_credit_retracted ->
                    false)
              ws
          in
          if has_unlimited then
            (Say.resolve lang (Say.make ~ko:"무제한" ~en:"unlim"), Theme.Status_ok)
          else
            let best_win =
              List.fold_left
                (fun best (w : Wire_runtime.usage_window) ->
                  if pulse_is_window_stale ~now_unix w then best
                  else
                    match (w.role, w.utilization) with
                    | ( Wire_runtime.Role_counts_other_use
                      | Wire_runtime.Role_unclassified_limit ), _ ->
                        best
                    | Wire_runtime.Role_gates_model_calls,
                      Wire_runtime.Util_fraction f
                      when Float.is_finite f ->
                        let pct = Float.max 0.0 (Float.min 100.0 (f *. 100.0)) in
                        (match best with
                         | Some (_, bp) when Float.compare bp pct >= 0 -> best
                         | Some _ | None -> Some (w, pct))
                    | Wire_runtime.Role_gates_model_calls,
                      Wire_runtime.Util_percent p ->
                        let pct =
                          Float.max 0.0 (Float.min 100.0 (float_of_int p))
                        in
                        (match best with
                         | Some (_, bp) when Float.compare bp pct >= 0 -> best
                         | Some _ | None -> Some (w, pct))
                    | Wire_runtime.Role_gates_model_calls,
                      ( Wire_runtime.Util_fraction _
                      | Wire_runtime.Util_usd _
                      | Wire_runtime.Util_credit_balance _
                      | Wire_runtime.Util_credit_unlimited
                      | Wire_runtime.Util_credit_overage _
                      | Wire_runtime.Util_credit_retracted ) ->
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
      | Wire_runtime.Account_not_reported_since_start
      | Wire_runtime.Account_reported_no_windows _ ->
          ( Format_val.format_cost Format_val.Subscription_zero ~lang
          , Theme.Status_active ))
  | Format_val.Unreported -> (
      match Runtime_store.account_usability ?now_unix rt acct with
      | Runtime_store.Usable_api_unreported Runtime_store.Api_local_runtime ->
          (Say.resolve lang (Say.make ~ko:"로컬" ~en:"local"), Theme.Status_ok)
      | Runtime_store.Usable_api_unreported
          Runtime_store.Api_no_credential_required ->
          ( Say.resolve lang (Say.make ~ko:"인증 불필요" ~en:"no auth")
          , Theme.Status_ok )
      | Runtime_store.Usable_api_unreported
          Runtime_store.Api_client_managed_unreported ->
          ( Say.resolve lang (Say.make ~ko:"미보고" ~en:"unreported")
          , Theme.Status_active )
      | Runtime_store.Usable_api_unreported Runtime_store.Api_person_scoped ->
          ( Say.resolve lang (Say.make ~ko:"계정별" ~en:"per-person")
          , Theme.Status_active )
      | Runtime_store.Usable_api_unreported
          Runtime_store.Api_configured_unreported ->
          ( Say.resolve lang (Say.make ~ko:"잔액 미보고" ~en:"balance unreported")
          , Theme.Status_active )
      | Runtime_store.Usable_api_unreported Runtime_store.Api_spend_only
      | Runtime_store.Usable_credit | Runtime_store.Usable_overage _
      | Runtime_store.Usable_subscription | Runtime_store.Unusable _ ->
          (Format_val.format_cost acct.cost_state ~lang, Theme.Status_active))
  | Format_val.Exhausted_zero ->
      (* Usable accounts with Exhausted_zero have an elapsed reset window *)
      (Say.resolve lang (Say.make ~ko:"리셋됨" ~en:"reset"), Theme.Status_ok)

let has_pulse_runtime_strip (model : Model.t) =
  match Observed.to_option model.runtime.usage_windows with
  | Some { accounts = _ :: _; _ } -> true
  | Some { accounts = []; _ } | None -> false

let render_runtime_usage_strip grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  if Rect.is_empty rect || rect.h < 2 then ()
  else
    let lang = model.lang in
    let rt = model.runtime in
    let bg = Color.of_rgb theme.surface_1 in
    let pri_st = Typography.primary ~bg theme in
    let whisper_st = Typography.whisper ~bg theme in
    let struct_st = Typography.structure ~bg theme in
    let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
    Cell_grid.fill_rect ~clip:rect grid ~rect ~style:pri_st ();
    let now_unix =
      if Float.is_finite model.freshness.last_wall_unix
         && model.freshness.last_wall_unix > 0.0
      then Some model.freshness.last_wall_unix
      else None
    in
    let up = Runtime_store.partition_accounts_by_usability ?now_unix rt in
    let usable =
      up.usable_credits @ up.usable_subscriptions @ up.usable_api_ready
    in
    let usable_n = List.length usable in
    let unusable_n = List.length up.unusable in
    let credit_totals =
      Runtime_store.summarize_credit_balances_of_partition ?now_unix up
    in
    let inner =
      Rect.make ~x:(rect.x + 1) ~y:rect.y
        ~w:(Int.max 0 (rect.w - 2))
        ~h:rect.h
    in
    if Rect.is_empty inner then ()
    else begin
      let totals_suffix =
        if credit_totals = [] then ""
        else " " ^ sep_dot_space ^ String.concat " + " credit_totals
      in
      let left_hdr =
        Printf.sprintf "%s %s %s%s"
          (Glyph.to_utf8 Glyph.Live_healthy)
          (Say.resolve lang
             (Say.make ~ko:"사용 가능 런타임" ~en:"Available Runtimes"))
          (int_s usable_n) totals_suffix
      in
      let right_hdr =
        if unusable_n > 0 then
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "사용 불가 %d 숨김 · [5] 전체" unusable_n)
               ~en:(Printf.sprintf "%d unusable hidden · [5] Quotas" unusable_n))
        else
          Say.resolve lang
            (Say.make ~ko:"[5] 런타임 전체" ~en:"[5] All Quotas")
      in
      let hdr_clip = Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:1 in
      put_left_right grid ~clip:hdr_clip ~y:inner.y ~left_text:left_hdr
        ~left_style:(if usable_n > 0 then ok_st else whisper_st)
        ~right_text:right_hdr ~right_style:whisper_st;
      let row_y = inner.y + 1 in
      let row_clip = Rect.make ~x:inner.x ~y:row_y ~w:inner.w ~h:1 in
      if usable = [] then
        let empty_msg =
          Say.resolve lang
            (Say.make
               ~ko:
                 (Printf.sprintf
                    "현재 사용 가능한 런타임 없음 · [5]에서 사용 불가 %d개 확인"
                    unusable_n)
               ~en:
                 (Printf.sprintf
                    "No usable runtimes right now · press [5] to inspect %d unusable"
                    unusable_n))
        in
        ignore
          (Cell_grid.put_text ~clip:row_clip grid ~x:inner.x ~y:row_y
             ~style:whisper_st
             (Grapheme.truncate_to_width ~max_width:inner.w empty_msg))
      else
        let right_limit = Rect.right inner in
        let rec draw_items cx remaining_items =
          match remaining_items with
          | [] -> ()
          | acct :: rest ->
              let alias =
                Grapheme.truncate_to_width ~max_width:18
                  (Runtime_store.account_display_name ~lang rt acct)
              in
              let metric_s, tone =
                pulse_runtime_metric ~lang ~now_unix ~rt acct
              in
              let sep_w = if cx = inner.x then 0 else 3 in
              let item_w =
                Grapheme.display_width alias + 1
                + Grapheme.display_width metric_s
              in
              let overflow_reserve = if rest = [] then 0 else 6 in
              if cx + sep_w + item_w + overflow_reserve <= right_limit then begin
                let x0 =
                  if cx = inner.x then cx
                  else
                    cx
                    + Cell_grid.put_text ~clip:row_clip grid ~x:cx ~y:row_y
                        ~style:struct_st (" " ^ sep_dot_space)
                in
                let a1 =
                  Cell_grid.put_text ~clip:row_clip grid ~x:x0 ~y:row_y
                    ~style:pri_st (alias ^ " ")
                in
                let m_st = Typography.status ~bg ~bold:true theme tone in
                let a2 =
                  Cell_grid.put_text ~clip:row_clip grid ~x:(x0 + a1) ~y:row_y
                    ~style:m_st metric_s
                in
                draw_items (x0 + a1 + a2) rest
              end
              else if cx > inner.x then
                let more_s = Printf.sprintf " +%d" (List.length remaining_items) in
                ignore
                  (Cell_grid.put_text ~clip:row_clip grid ~x:cx ~y:row_y
                     ~style:whisper_st more_s)
              else
                let fit =
                  Grapheme.truncate_to_width ~max_width:inner.w
                    (alias ^ " " ^ metric_s)
                in
                ignore
                  (Cell_grid.put_text ~clip:row_clip grid ~x:inner.x ~y:row_y
                     ~style:pri_st fit)
        in
        draw_items inner.x usable
    end

(* ---------- Adaptive Layout Orchestration (Wide / Standard / Compact) ---------- *)

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Theme.of_preset model.theme_preset in
    match Rbac_policy.decide_workspace model.auth_session Nav.Pulse with
    | Rbac.Denied reason ->
        Render_util.draw_locked_panel grid ~cache ~rect ~theme ~model
          ~title:(Nav.workspace_label Nav.Pulse) ~reason
    | Rbac.Allowed ->
    let bp =
      Layout.classify_viewport ~cols:(Cell_grid.cols grid)
        ~rows:(Cell_grid.rows grid)
    in
    let groups = company_groups_for_pulse model in
    let sc = Model.effective_scorecard model in
    let hero =
      Model.pulse_hero_metrics_with ~company_count:(List.length groups)
        ~scorecard:sc model
    in
    let live_failing_keepers = live_failing_keepers_of_groups groups in
    let resting_keepers = resting_keepers_of_groups ~fleet:model.fleet groups in
    let gap_x = Layout.card_gap_x bp in
    let gap_y = Layout.card_gap_y bp in
    (* Pulse has no sub-tab bar: add a subtle 1-row top breathing cushion on
       Wide/Standard when height permits so the Hero Band never hugs row 0. *)
    let work_r =
      match bp with
      | Layout.Wide | Layout.Standard when rect.h >= 24 ->
          Rect.make ~x:rect.x ~y:(rect.y + 1) ~w:rect.w ~h:(rect.h - 1)
      | Layout.Wide | Layout.Standard | Layout.Compact | Layout.Micro -> rect
    in
    let hero_h =
      match bp with
      | Layout.Wide | Layout.Standard -> Int.min 4 work_r.h
      | Layout.Compact | Layout.Micro -> Int.min 3 work_r.h
    in
    let hero_r, below_hero = Rect.split_v work_r ~top_h:hero_h in
    render_kpi_hero_band grid ~rect:hero_r ~theme ~model ~groups ~hero ~sc ~bp;
    let show_rt_strip =
      has_pulse_runtime_strip model
      &&
      match bp with
      | Layout.Wide | Layout.Standard -> below_hero.h >= 24 && below_hero.w >= 80
      | Layout.Compact | Layout.Micro -> false
    in
    let after_strip =
      if show_rt_strip then begin
        let top_gap = if gap_y > 0 then 1 else 0 in
        let strip_r =
          Rect.make ~x:below_hero.x ~y:(below_hero.y + top_gap) ~w:below_hero.w
            ~h:2
        in
        render_runtime_usage_strip grid ~rect:strip_r ~theme ~model;
        let used = top_gap + 2 in
        Rect.make ~x:below_hero.x ~y:(below_hero.y + used) ~w:below_hero.w
          ~h:(Int.max 0 (below_hero.h - used))
      end
      else below_hero
    in
    let main_r =
      if gap_y > 0 && after_strip.h > gap_y + 4 then
        Rect.make ~x:after_strip.x ~y:(after_strip.y + gap_y) ~w:after_strip.w
          ~h:(after_strip.h - gap_y)
      else after_strip
    in
    if not (Rect.is_empty main_r) then
      match bp with
      | Layout.Wide | Layout.Standard -> (
          let cols_r =
            Layout.split_h ~gap:gap_x main_r
              [
                Layout.Ratio
                  (Model.effective_split_ratio_for_width ~total_w:main_r.w
                     ~base:0.46 model);
                Layout.Flex 1;
              ]
          in
          match cols_r with
          | [ left_col; right_col ] ->
              let attn_h =
                attention_panel_height model
                  ~max_rows:(if Layout.equal_breakpoint bp Layout.Wide then 7 else 5)
              in
              let comp_h =
                companies_panel_height ~model ~live_failing_keepers
                  ~resting_keepers groups ~bp
              in
              let left_rows =
                Layout.split_v ~gap:gap_y left_col
                  [
                    Layout.Fixed attn_h;
                    Layout.Min_max
                      {
                        min = Int.min comp_h 7;
                        max = comp_h;
                        weight = 2;
                      };
                    Layout.Flex 1;
                  ]
              in
              (match left_rows with
               | [ attn_r; comp_r; goals_r ] ->
                   render_attention_panel grid ~cache ~rect:attn_r ~theme ~model
                     ~bp;
                   render_companies_panel grid ~cache ~rect:comp_r ~theme ~model
                     ~groups ~live_failing_keepers ~resting_keepers ~bp;
                   render_goals_and_scorecard_panel grid ~cache ~rect:goals_r
                     ~theme ~model ~bp
               | _ -> ());
              render_world_pulse_panel grid ~cache ~rect:right_col ~theme ~model
                ~hero ~bp
          | _ -> ())
      | Layout.Compact | Layout.Micro -> (
          let attn_h = attention_panel_height model ~max_rows:4 in
          let comp_h =
            companies_panel_height ~model ~live_failing_keepers
              ~resting_keepers groups ~bp
          in
          let rows_r =
            Layout.split_v ~gap:0 main_r
              [
                Layout.Fixed attn_h;
                Layout.Min_max { min = 6; max = comp_h; weight = 2 };
                Layout.Min_max { min = 4; max = 5; weight = 1 };
                Layout.Flex 2;
              ]
          in
          match rows_r with
          | [ a_r; c_r; g_r; w_r ] ->
              render_attention_panel grid ~cache ~rect:a_r ~theme ~model ~bp;
              render_companies_panel grid ~cache ~rect:c_r ~theme ~model ~groups
                ~live_failing_keepers ~resting_keepers ~bp;
              render_goals_and_scorecard_panel grid ~cache ~rect:g_r ~theme
                ~model ~bp;
              render_world_pulse_panel grid ~cache ~rect:w_r ~theme ~model ~hero
                ~bp
          | _ -> ())
