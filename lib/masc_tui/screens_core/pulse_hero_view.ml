open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
let caps = Presenter.default_capabilities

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
      else Fleet_roster.fleet_infra_counts model.fleet
    in
    let company_count =
      Observed.map
        (fun _ -> Int.max hero.company_count (List.length groups))
        model.fleet.keepers
    in
    let infra_mix =
      if fleet_vm + fleet_ssh + fleet_dk > 0 then
        let base = Render_util.int_s fleet_vm ^ "vm · " ^ Render_util.int_s fleet_ssh ^ "ssh" in
        Some (if fleet_dk > 0 then base ^ " · " ^ Render_util.int_s fleet_dk ^ "dk" else base)
      else
        match Observed.to_option company_count with
        | Some n ->
            Some
              (match lang with
               | Say.Lang_ko -> Render_util.int_s n ^ " 조직"
               | Say.Lang_en -> Render_util.int_s n ^ " cos")
        | None -> None
    in
    let roster_ks =
      match Observed.to_option model.fleet.keepers with
      | Some ks -> ks
      | None -> []
    in
    let fleet_hc = Fleet_roster.fleet_health_counts roster_ks in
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
      then Render_util.int_s hero_active_k ^ "/" ^ Render_util.int_s hero_total_k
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
                Render_util.int_s pr.reachable_count ^ "/" ^ Render_util.int_s pr.runtimes_count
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
          let ns = Render_util.int_s n in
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
              let ns = Render_util.int_s n in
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
          let pct_s = Render_util.int_s pct_i ^ "%" in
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
                Render_util.int_s wm.claims_count ^ " 주장 · " ^ Render_util.int_s wm.facts_count ^ " 사실"
            | Say.Lang_en ->
                Render_util.int_s wm.claims_count ^ " claims · " ^ Render_util.int_s wm.facts_count ^ " facts"
          in
          let conf_s, conf_st =
            if wm.conflicts_count > 0 then
              ( (match lang with
                 | Say.Lang_ko ->
                     Glyph.to_utf8 Glyph.Action_required ^ " "
                     ^ Render_util.int_s wm.conflicts_count ^ " 충돌"
                 | Say.Lang_en ->
                     Glyph.to_utf8 Glyph.Action_required ^ " "
                     ^ Render_util.int_s wm.conflicts_count ^ " conflicts"),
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
            | Some wi -> "Wiki " ^ Render_util.int_s wi.pages_total ^ "p"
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
            | Some wi -> "Wiki " ^ Render_util.int_s wi.pages_total ^ "p"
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
             Render_util.put_left_right grid ~clip:(Rect.make ~x:lc.x ~y:lc.y ~w:lc.w ~h:1)
               ~y:lc.y
               ~left_text:
                 (Printf.sprintf "%s %s"
                    (Say.resolve lang (Say.make ~ko:"플릿" ~en:"Fleet"))
                    (String.concat Typography.sep_dot
                       (fleet_count :: Option.to_list infra_mix)))
               ~left_style:anchor_st ~right_text:turns_str ~right_style:struct_st;
             Render_util.put_left_right grid ~clip:(Rect.make ~x:rc.x ~y:rc.y ~w:rc.w ~h:1)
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
             Render_util.put_left_right grid ~clip:(Rect.make ~x:lc.x ~y:y2 ~w:lc.w ~h:1)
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
             let wm_compact_left =
               match model.knowledge.world_memory with
               | Observed.Failed { reason; _ } ->
                   let clean_r = Text_util.sanitize_single_line reason in
                   if String.equal (String.trim clean_r) "" then wm_hero_str
                   else wm_hero_str ^ ": " ^ clean_r
               | Observed.Value _ | Observed.Loading _ | Observed.Unreported
               | Observed.Absent ->
                   wm_hero_str
             in
             let conf_opt =
               match model.knowledge.world_memory with
               | Observed.Value { data = wm; _ } when wm.conflicts_count > 0 ->
                   Some
                     (Say.resolve lang
                        (Say.make
                           ~ko:(Printf.sprintf "%s%d 충돌"
                                  (Glyph.to_utf8 Glyph.Action_required)
                                  wm.conflicts_count)
                           ~en:(Printf.sprintf "%s%d conflicts"
                                  (Glyph.to_utf8 Glyph.Action_required)
                                  wm.conflicts_count)))
               | Observed.Value _ | Observed.Failed _ | Observed.Loading _
               | Observed.Unreported | Observed.Absent ->
                   None
             in
             let unattrib_opt =
               if unattrib_n > 0 then
                 Some
                   (Say.resolve lang
                      (Say.make
                         ~ko:(Printf.sprintf "%s%d 미귀속"
                                (Glyph.to_utf8 Glyph.Warning_triangle) unattrib_n)
                         ~en:(Printf.sprintf "%s%d unattributed"
                                (Glyph.to_utf8 Glyph.Warning_triangle) unattrib_n)))
               else None
             in
             let alert_parts = List.filter_map Fun.id [ conf_opt; unattrib_opt ] in
             if alert_parts <> [] then begin
               let alert_s = String.concat " · " alert_parts in
               let r_clip = Rect.make ~x:rc.x ~y:y2 ~w:rc.w ~h:1 in
               let rw = Int.min r_clip.w (Grapheme.display_width alert_s) in
               let left_max = Int.max 0 (r_clip.w - rw - 1) in
               if left_max > 0 then
                 ignore
                   (Cell_grid.put_text ~clip:r_clip grid ~x:r_clip.x ~y:y2
                      ~style:wm_hero_st
                      (Grapheme.truncate_to_width ~max_width:left_max
                         wm_compact_left));
               if rw > 0 then
                 ignore
                   (Cell_grid.put_text ~clip:r_clip grid ~x:(Rect.right r_clip - rw)
                      ~y:y2 ~style:attn_st
                      (Grapheme.truncate_to_width ~max_width:rw alert_s))
             end
             else
               Render_util.put_left_right grid ~clip:(Rect.make ~x:rc.x ~y:y2 ~w:rc.w ~h:1)
                 ~y:y2 ~left_text:wm_compact_left ~left_style:wm_hero_st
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
                  ( Glyph.to_utf8 Glyph.Live_failing ^ " " ^ Render_util.int_s failing_total,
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
                         | Say.Lang_ko -> icon ^ " " ^ Render_util.int_s n ^ "조직"
                         | Say.Lang_en -> icon ^ " " ^ Render_util.int_s n ^ " cos"),
                        style )
                  | Observed.Failed _ ->
                      ( Say.resolve lang
                          (Say.make ~ko:"키퍼 조회 실패" ~en:"Keeper lookup failed"),
                        crit_st )
                  | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
                      (format_observed_marker ~lang company_count, whisper_st)
              in
              Render_util.put_left_right grid ~clip:r0 ~y:r0.y
                ~left_text:
                  (Say.resolve lang (Say.make ~ko:"플릿 · 인프라" ~en:"Fleet & Infra"))
                ~left_style:struct_st ~right_text:status_badge
                ~right_style:status_st;
              if body_h >= 2 then
                Render_util.put_left_right grid ~clip:r1 ~y:r1.y
                  ~left_text:fleet_count
                  ~left_style:anchor_st ~right_text:(Option.value ~default:"" infra_mix)
                  ~right_style:act_st;
              if body_h >= 3 then begin
                let disk_alert =
                  match
                    Option.bind (Infra_store.sandbox_snapshot model.infra)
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
                          let full_lbl =
                            Say.resolve lang
                              (Say.make ~ko:"디스크 부족" ~en:"Disk full")
                          in
                          match hs.capacity_percent with
                          | Some pct ->
                              Printf.sprintf "%s %s %.0f%%"
                                (Glyph.to_utf8 Glyph.Warning_triangle)
                                full_lbl pct
                          | None ->
                              Printf.sprintf "%s %s"
                                (Glyph.to_utf8 Glyph.Warning_triangle)
                                full_lbl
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
                    Render_util.put_left_right grid ~clip:r2 ~y:r2.y ~left_text:turns_str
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
                      Render_util.put_left_right grid ~clip:r2 ~y:r2.y ~left_text:turns_str
                        ~left_style:whisper_st ~right_text:right_txt
                        ~right_style:whisper_st
              end
          | 1 ->
              (* KPI 2: 24h Cache & Spend with explicit provenance *)
              Render_util.put_left_right grid ~clip:r0 ~y:r0.y
                ~left_text:spend_kpi_label
                ~left_style:struct_st ~right_text:spend_str ~right_style:spend_st;
              if body_h >= 2 then
                Render_util.put_left_right grid ~clip:r1 ~y:r1.y ~left_text:cache_str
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
                | Say.Lang_ko -> Render_util.int_s hero.active_goals_count ^ " 목표"
                | Say.Lang_en -> Render_util.int_s hero.active_goals_count ^ " goals"
              in
              Render_util.put_left_right grid ~clip:r0 ~y:r0.y
                ~left_text:
                  (Say.resolve lang (Say.make ~ko:"작업 · 검증" ~en:"Tasks & Verify"))
                ~left_style:struct_st ~right_text:goal_chip ~right_style:act_st;
              if body_h >= 2 then
                Render_util.put_left_right grid ~clip:r1 ~y:r1.y ~left_text:done_lbl
                  ~left_style:done_st ~right_text:ver_badge_str
                  ~right_style:ver_badge_st;
              if body_h >= 3 then begin
                let wip_txt =
                  let wip_part =
                    match in_prog_opt with
                    | Some n ->
                        Some
                          (match lang with
                           | Say.Lang_ko -> Render_util.int_s n ^ " 진행"
                           | Say.Lang_en -> Render_util.int_s n ^ " wip")
                    | None -> None
                  in
                  let chk_part =
                    match verification_counts with
                    | Some (passed, rejected) ->
                        let total = passed + rejected in
                        Some
                          (match lang with
                           | Say.Lang_ko -> Render_util.int_s total ^ " 검증"
                           | Say.Lang_en -> Render_util.int_s total ^ " chk")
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
              Render_util.put_left_right grid ~clip:r0 ~y:r0.y
                ~left_text:
                  (Say.resolve lang
                     (Say.make ~ko:"월드 기억 · 캔들" ~en:"Memory & Candle"))
                ~left_style:struct_st ~right_text:candle_str
                ~right_style:candle_st;
              if body_h >= 2 then
                Render_util.put_left_right grid ~clip:r1 ~y:r1.y ~left_text:wm_hero_str
                  ~left_style:wm_hero_st ~right_text:"" ~right_style:struct_st;
              if body_h >= 3 then begin
                if unattrib_n > 0 then begin
                  let right_note =
                    Say.resolve lang
                      (Say.make
                         ~ko:(Printf.sprintf "%s%d 미귀속"
                                (Glyph.to_utf8 Glyph.Warning_triangle)
                                unattrib_n)
                         ~en:(Printf.sprintf "%s%d unattributed"
                                (Glyph.to_utf8 Glyph.Warning_triangle)
                                unattrib_n))
                  in
                  let rw = Int.min r2.w (Grapheme.display_width right_note) in
                  let left_max = Int.max 0 (r2.w - rw - 1) in
                  if left_max > 0 then
                    ignore
                      (Cell_grid.put_text ~clip:r2 grid ~x:r2.x ~y:r2.y
                         ~style:wm_conf_st
                         (Grapheme.truncate_to_width ~max_width:left_max
                            wm_conf_str));
                  if rw > 0 then
                    ignore
                      (Cell_grid.put_text ~clip:r2 grid ~x:(Rect.right r2 - rw)
                         ~y:r2.y ~style:attn_st
                         (Grapheme.truncate_to_width ~max_width:rw right_note))
                end
                else
                  let right_note =
                    match Observed.to_option model.knowledge.wiki_index with
                    | Some wi -> Printf.sprintf "Wiki %dp" wi.pages_total
                    | None -> ""
                  in
                  Render_util.put_left_right grid ~clip:r2 ~y:r2.y ~left_text:wm_conf_str
                    ~left_style:wm_conf_st ~right_text:right_note
                    ~right_style:whisper_st
              end
        end
      in
      List.iteri draw_kpi_cell cells;
      Card.draw_hairline ~bg grid ~rect ~y:(Rect.bottom rect - 1) ~theme
    end
