open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

let render_activity_logs ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let inf = model.infra in
  let vis_logs = Infra_store.visible_logs inf in
  let vis_events = Infra_store.visible_activity_events inf in
  let events_n =
    if vis_events = [] then 0 else List.length vis_events
  in
  let timeline_source, logs_n =
    match inf.source_filter with
    | Infra_store.Source_logs ->
        let arr = Array.of_list vis_logs in
        (`Logs arr, Array.length arr)
    | Infra_store.Source_events ->
        (`Events (Array.of_list vis_events), List.length vis_logs)
    | Infra_store.Source_all ->
        if events_n = 0 then
          let arr = Array.of_list vis_logs in
          (`Logs arr, Array.length arr)
        else if vis_logs = [] then
          (`Events (Array.of_list vis_events), 0)
        else
          ( `Mixed (Array.of_list (Infra_store.visible_timeline inf)),
            List.length vis_logs )
  in
  let timeline_len =
    match timeline_source with
    | `Logs arr -> Array.length arr
    | `Events arr -> Array.length arr
    | `Mixed arr -> Array.length arr
  in
  let bar_rect, body_rect =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ a; b ] -> (a, b)
    | _ -> (Rect.empty, rect)
  in
  let log_level_rank = function
    | Wire_infra.Log_debug -> 0
    | Wire_infra.Log_info -> 1
    | Wire_infra.Log_warn -> 2
    | Wire_infra.Log_error -> 3
  in
  let level_active lvl =
    Option.equal (fun a b -> Int.equal (log_level_rank a) (log_level_rank b))
      inf.log_level_filter lvl
  in
  let src_is_all =
    match inf.source_filter with
    | Infra_store.Source_all -> true
    | Infra_store.Source_logs | Infra_store.Source_events -> false
  in
  let src_is_logs =
    match inf.source_filter with
    | Infra_store.Source_logs -> true
    | Infra_store.Source_all | Infra_store.Source_events -> false
  in
  let src_is_events =
    match inf.source_filter with
    | Infra_store.Source_events -> true
    | Infra_store.Source_all | Infra_store.Source_logs -> false
  in
  let narrow_bar = bar_rect.w < 115 in
  let stream_gap_pills =
    if inf.stream_gap_count > 0 then
      [
        {
          H.label =
            Printf.sprintf "Stream_gap: %d dropped" inf.stream_gap_count;
          active = true;
          tone = Some Theme.Status_attention;
          glyph = Some Glyph.Warning_triangle;
        };
      ]
    else []
  in
  let keeper_and_query_pills =
    (match inf.log_keeper_filter with
     | Some kp ->
         [
           {
             H.label = "@" ^ kp;
             active = true;
             tone = Some Theme.Status_active;
             glyph = None;
           };
         ]
     | None -> [])
    @
    let residual_q = Infra_store.log_filter_text inf in
    if String.equal residual_q "" then []
    else
      [
        {
          H.label = "/" ^ residual_q;
          active = true;
          tone = Some Theme.Status_active;
          glyph = None;
        };
      ]
  in
  let pills =
    if narrow_bar then
      let kind_s =
        match inf.source_filter with
        | Infra_store.Source_all ->
            Printf.sprintf "%s(%d)"
              (Say.resolve lang (Say.make ~ko:"전체" ~en:"All"))
              (events_n + logs_n)
        | Infra_store.Source_logs ->
            Printf.sprintf "%s(%d)"
              (Say.resolve lang (Say.make ~ko:"로그" ~en:"Logs"))
              logs_n
        | Infra_store.Source_events ->
            Printf.sprintf "%s(%d)"
              (Say.resolve lang (Say.make ~ko:"이벤트" ~en:"Events"))
              events_n
      in
      let lvl_s =
        if src_is_events then ""
        else
          match inf.log_level_filter with
          | None -> " · " ^ Say.resolve lang (Say.make ~ko:"전체" ~en:"ALL")
          | Some Wire_infra.Log_error -> " · ERR"
          | Some Wire_infra.Log_warn -> " · WRN"
          | Some Wire_infra.Log_info -> " · INF"
          | Some Wire_infra.Log_debug -> " · DBG"
      in
      [
        {
          H.label =
            Printf.sprintf "%s: %s%s [s/Space]"
              (Say.resolve lang (Say.make ~ko:"필터" ~en:"Filter"))
              kind_s lvl_s;
          active = true;
          tone = Some Theme.Status_active;
          glyph = Some Glyph.Live_healthy;
        };
      ]
      @ stream_gap_pills @ keeper_and_query_pills
    else
      [
        {
          H.label =
            (match lang with Say.Lang_ko -> "전체 (" | Say.Lang_en -> "All (")
            ^ Int.to_string (events_n + logs_n) ^ ")";
          active = src_is_all;
          tone = Some Theme.Status_active;
          glyph = Some Glyph.Live_healthy;
        };
        {
          H.label =
            (match lang with
             | Say.Lang_ko -> "서버 로그 ("
             | Say.Lang_en -> "Server Logs (")
            ^ Int.to_string logs_n ^ ")";
          active = src_is_logs;
          tone = Some Theme.Status_ok;
          glyph = None;
        };
        {
          H.label =
            (match lang with
             | Say.Lang_ko -> "MASC 이벤트 ("
             | Say.Lang_en -> "MASC Events (")
            ^ Int.to_string events_n ^ ")";
          active = src_is_events;
          tone = Some Theme.Status_ai;
          glyph = None;
        };
      ]
      @ stream_gap_pills
      @ (if src_is_events then []
         else
           [
             {
               H.label = "ERR";
               active = level_active (Some Wire_infra.Log_error);
               tone = Some Theme.Status_critical;
               glyph = None;
             };
             {
               H.label = "WRN";
               active = level_active (Some Wire_infra.Log_warn);
               tone = Some Theme.Status_attention;
               glyph = None;
             };
             {
               H.label = "INF";
               active = level_active (Some Wire_infra.Log_info);
               tone = Some Theme.Status_ok;
               glyph = None;
             };
             {
               H.label = "DBG";
               active = level_active (Some Wire_infra.Log_debug);
               tone = Some Theme.Status_historical;
               glyph = None;
             };
           ])
      @ keeper_and_query_pills
  in
  let acting_list = Infra_lists.acting_keepers model in
  let pills =
    pills
    @ [
        {
          H.label =
            (match lang with
             | Say.Lang_ko -> "[a] 활동 ("
             | Say.Lang_en -> "[a] Acting (")
            ^ Int.to_string (List.length acting_list) ^ ")";
          active = inf.acting_rail_open;
          tone =
            Some
              (if acting_list <> [] then Theme.Status_ok
               else Theme.Status_historical);
          glyph = Some Glyph.Live_working;
        };
      ]
  in
  let bar_right_hint =
    if bar_rect.w >= 120 then Some "logs/stream + observer SSE · [s] · [a] Acting"
    else if bar_rect.w >= 96 && inf.stream_gap_count = 0 then Some "[s] src · [a] act"
    else None
  in
  ignore (H.draw_pills ~grid ~rect:bar_rect ~theme ?right_hint:bar_right_hint pills);
  let left_rect, right_rect, acting_rect_opt =
    if Model.is_zoomed_active model then
      (Rect.empty, body_rect, None)
    else if inf.acting_rail_open && body_rect.w >= 104 then
      let left_r, mid_r =
        Sidebar_layout.activity_logs_three_pane_ratios ~total_w:body_rect.w model
      in
      match
        Layout.split_h_bp bp body_rect
          [ Layout.Ratio left_r; Layout.Ratio mid_r; Layout.Flex 1 ]
      with
      | [ a; b; c ] -> (a, b, Some c)
      | _ ->
          let left_ratio =
            Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w
              ~base:0.62 model
          in
          let l, r =
            Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
              ~top_ratio:0.56 bp body_rect
          in
          (l, r, None)
    else
      let left_ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.62
          model
      in
      let l, r =
        Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
          ~top_ratio:0.56 bp body_rect
      in
      (l, r, None)
  in
  let stream_inner =
    Card.draw ~cache grid ~rect:left_rect ~theme
      (H.card_spec ~focused:(Pane_focus.pane_focused model 0)
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[s] 소스 · [Space] 레벨 · [/] 필터"
                 ~en:"[s] Source · [Space] Level · [/] Filter"))
         (Say.resolve lang
            (Say.make ~ko:"실시간 활동 · 시스템 로그" ~en:"Activity & System Logs")))
  in
  if not (Rect.is_empty stream_inner) then begin
    if timeline_len = 0 then
      H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp stream_inner) ~theme
        (if inf.logs_loaded || inf.activity_events <> [] then
           Say.resolve lang
             (Say.make ~ko:"필터에 일치하는 항목이 없습니다"
                ~en:"No entries match active filters")
         else
           Say.resolve lang
             (Say.make ~ko:"로그·이벤트 스트림 연결 대기 중…"
                ~en:"Waiting for log & event streams…"))
    else begin
      let columns : Table.column list =
        [
          {
            id = "time";
            header = Say.make ~ko:"시각" ~en:"Time";
            priority = 2;
            min_width = 8;
            max_width = Some 8;
            weight = 1;
            align = Table.Left;
          };
          {
            id = "src";
            header = Say.make ~ko:"출처" ~en:"SRC";
            priority = 1;
            min_width = 4;
            max_width = Some 5;
            weight = 1;
            align = Table.Left;
          };
          {
            id = "lvl";
            header = Say.make ~ko:"종류" ~en:"Lvl";
            priority = 1;
            min_width = 4;
            max_width = Some 5;
            weight = 1;
            align = Table.Left;
          };
          {
            id = "comp";
            header = Say.make ~ko:"컴포넌트" ~en:"Comp";
            priority = 3;
            min_width = 8;
            max_width = Some 14;
            weight = 1;
            align = Table.Left;
          };
          {
            id = "keeper";
            header = Say.make ~ko:"Keeper" ~en:"Keeper";
            priority = 1;
            min_width = 14;
            max_width = Some 22;
            weight = 2;
            align = Table.Left;
          };
          {
            id = "summary";
            header = Say.make ~ko:"요약" ~en:"Summary";
            priority = 0;
            min_width = 16;
            max_width = None;
            weight = 4;
            align = Table.Left;
          };
        ]
      in
      let muted_fg = Color.of_rgb theme.text_muted in
      let sec_fg = Color.of_rgb theme.text_secondary in
      let acc_fg = Color.of_rgb theme.accent in
      let absent_glyph = Glyph.to_utf8 Glyph.Missing_absent in
      let log_src_cell =
        Table.Badge
          { glyph = None; text = "LOG"; tone = Theme.Status_historical }
      in
      let evt_src_cell =
        Table.Badge { glyph = None; text = "EVT"; tone = Theme.Status_ai }
      in
      let obs_comp_cell = Table.text_cell ~fg:sec_fg "observer" in
      let format_log_row (e : Wire_infra.system_log_entry) =
        let lvl_txt, lvl_tone = Domain_helpers.log_level_badge e.level in
        let keeper_txt =
          match e.keeper with
          | Some k when not (String.equal (String.trim k) "") -> k
          | Some _ | None -> absent_glyph
        in
        let comp_txt =
          if not (String.equal (String.trim e.module_name) "") then
            e.module_name
          else e.source
        in
        {
          Table.id = "log:" ^ Int.to_string e.seq;
          cells =
            [
              ( "time"
              , Table.text_cell ~fg:muted_fg ~attrs:Attr.italic
                  (H.format_local_hhmmss ~tz_offset_sec:model.tz_offset_sec e.ts)
              );
              ("src", log_src_cell);
              ( "lvl"
              , Table.Badge { glyph = None; text = lvl_txt; tone = lvl_tone } );
              ("comp", Table.text_cell ~fg:sec_fg comp_txt);
              ("keeper", Table.text_cell ~fg:acc_fg keeper_txt);
              ("summary", Table.text_cell (H.sanitize_single_line e.message));
            ];
        }
      in
      let format_event_row idx (ev : Infra_store.activity_row) =
        let kind_lbl = Infra_store.activity_kind_label ev.kind in
        let kind_tone =
          match ev.kind with
          | Infra_store.Activity_stream_gap -> Theme.Status_attention
          | Infra_store.Activity_tool_call
          | Infra_store.Activity_turn_complete
          | Infra_store.Activity_agent_core
          | Infra_store.Activity_other ->
              Theme.Status_active
        in
        let keeper_txt =
          match ev.keeper with
          | Some k when not (String.equal (String.trim k) "") -> k
          | Some _ | None -> absent_glyph
        in
        let ts_str =
          if Float.is_finite ev.at_unix && ev.at_unix > 0.0 then
            H.format_local_hhmmss ~tz_offset_sec:model.tz_offset_sec
              (Wire_common.format_unix_rfc3339 ev.at_unix)
          else absent_glyph
        in
        {
          Table.id = "evt:" ^ Int.to_string idx;
          cells =
            [
              ("time", Table.text_cell ~fg:muted_fg ~attrs:Attr.italic ts_str);
              ("src", evt_src_cell);
              ( "lvl"
              , Table.Badge
                  { glyph = None; text = kind_lbl; tone = kind_tone } );
              ("comp", obs_comp_cell);
              ("keeper", Table.text_cell ~fg:acc_fg keeper_txt);
              ("summary", Table.text_cell (H.sanitize_single_line ev.summary));
            ];
        }
      in
      let row_at idx =
        match timeline_source with
        | `Logs arr -> format_log_row (Array.unsafe_get arr idx)
        | `Events arr -> format_event_row idx (Array.unsafe_get arr idx)
        | `Mixed arr -> (
            match Array.unsafe_get arr idx with
            | Infra_store.Entry_log e -> format_log_row e
            | Infra_store.Entry_event ev -> format_event_row idx ev)
      in
      let sel = Text_util.clamp_index timeline_len inf.selected_index in
      ignore
        (Table.draw_virtual grid ~rect:stream_inner ~theme ~caps:H.default_caps
           ~lang ~col_gap:(Layout.table_col_gap bp) ~scroll:inf.scroll_offset
           ~selected:sel ~focused:(Pane_focus.pane_focused model 0) ~columns
           ~total_rows:timeline_len row_at)
    end
  end;
  (* Right: Structured K/V Detail Card for both Server Logs and MASC Events *)
  let sel_entry =
    if timeline_len = 0 then None
    else
      let idx = Text_util.clamp_index timeline_len inf.selected_index in
      match timeline_source with
      | `Logs arr -> Some (Infra_store.Entry_log (Array.unsafe_get arr idx))
      | `Events arr -> Some (Infra_store.Entry_event (Array.unsafe_get arr idx))
      | `Mixed arr -> Some (Array.unsafe_get arr idx)
  in
  let det_subtitle =
    match sel_entry with
    | Some (Infra_store.Entry_log e) -> Some ("LOG #" ^ string_of_int e.seq)
    | Some (Infra_store.Entry_event ev) ->
        Some ("EVT · " ^ Infra_store.activity_kind_label ev.kind)
    | None -> None
  in
  let det_inner =
    Card.draw ~cache grid ~rect:right_rect ~theme
      (H.card_spec ?subtitle:det_subtitle
         ~focused:(Pane_focus.detail_pane_focused ~detail_index:1 model)
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[Space] 속성 접기/펼치기 · [y] 복사"
                 ~en:"[Space] Fold Attrs · [y] Copy"))
         (Say.resolve lang
            (Say.make ~ko:"구조화 K/V 상세" ~en:"Structured K/V Detail")))
  in
  if not (Rect.is_empty det_inner) then begin
    match sel_entry with
    | None ->
        H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp det_inner) ~theme
          (Say.resolve lang
             (Say.make ~ko:"로그·이벤트 항목을 선택하면 상세 속성이 표시됩니다"
                ~en:"Select a log or event entry to inspect structured fields"))
    | Some (Infra_store.Entry_log e) ->
        let pad_x = H.pad_x ~bp det_inner in
        let lvl_txt, lvl_tone = Domain_helpers.log_level_badge e.level in
        let local_ts =
          H.format_local_datetime ~tz_offset_sec:model.tz_offset_sec e.ts
        in
        let kp =
          match e.keeper with
          | Some k -> "@" ^ k
          | None -> Glyph.to_utf8 Glyph.Missing_absent
        in
        let turn =
          match e.turn_id with
          | Some t -> Printf.sprintf " · turn #%d" t
          | None -> ""
        in
        let cat = match e.category with Some c -> " · " ^ c | None -> "" in
        let band_h = if det_inner.h >= 6 then 2 else 1 in
        Card.draw_section_band ~pad_x grid
          ~rect:(Rect.make ~x:det_inner.x ~y:det_inner.y ~w:det_inner.w ~h:band_h)
          ~theme
          ~left_title:(Printf.sprintf "[LOG/%s] %s/%s" lvl_txt e.source e.module_name)
          ~right_meta:local_ts
          ?subtitle:(if band_h >= 2 then Some (kp ^ turn ^ cat) else None)
          ();
        let content =
          Rect.make ~x:det_inner.x ~y:(det_inner.y + band_h) ~w:det_inner.w
            ~h:(Int.max 0 (det_inner.h - band_h))
          |> H.pad_content ~bp
        in
        if not (Rect.is_empty content) then begin
          let y = ref content.y and bot = Rect.bottom content in
          let msg_lines =
            Chat_tool_output.wrap_plain_lines
              ~width:(Int.max 1 (content.w - 2))
              (Chat_secrets.scrub_secrets_in_text e.message)
          in
          let msg_n = List.length msg_lines in
          let tree_lines =
            Json_tree.flatten ~max_depth:5 ~redact_secrets:true e.details
          in
          let vis_tree, hidden_tree =
            Inspector_lines.log_detail_visible_tree_lines
              ~fold:model.nav.detail_payload_fold tree_lines
          in
          let tree_rows =
            List.length vis_tree + if hidden_tree > 0 then 1 else 0
          in
          let max_scroll =
            Int.max 0 (msg_n + 2 + tree_rows - Int.max 1 content.h)
          in
          let eff_scroll =
            Int.min max_scroll (Int.max 0 inf.detail_scroll_offset)
          in
          let msg_skip = Int.min msg_n eff_scroll in
          let vis_msg = List.drop msg_skip msg_lines in
          let vis_msg_n = Int.min (List.length vis_msg) (Int.max 0 (bot - !y)) in
          if vis_msg_n > 0 then begin
            Card.draw_left_rail ~tone:lvl_tone grid ~x:content.x ~y:!y
              ~h:vis_msg_n ~theme;
            List.iter
              (fun line ->
                if !y < bot then begin
                  ignore
                    (H.put_clipped ~grid ~clip:content ~x:(content.x + 2) ~y:!y
                       ~max_w:(Int.max 0 (content.w - 2))
                       ~style:(H.text_style ~theme ()) line);
                  incr y
                end)
              vis_msg
          end;
          if eff_scroll <= msg_n && !y < bot then incr y;
          if eff_scroll <= msg_n + 1 && !y < bot then begin
            let attr_label =
              if hidden_tree > 0 then
                Say.resolve lang
                  (Say.make
                     ~ko:
                       (Printf.sprintf "속성 트리 (%d줄 접힘 · [Space])"
                          hidden_tree)
                     ~en:
                       (Printf.sprintf "Attributes (%d folded · [Space])"
                          hidden_tree))
              else if List.length tree_lines > 12 then
                Say.resolve lang
                  (Say.make ~ko:"속성 트리 ([Space] 접기)"
                     ~en:"Attributes ([Space] fold)")
              else Say.resolve lang (Say.make ~ko:"속성 트리" ~en:"Attributes")
            in
            H.draw_divider ~grid ~rect:content ~y:!y ~theme ~label:attr_label ();
            incr y
          end;
          let tree_h = Int.max 0 (bot - !y) in
          if tree_h > 0 then begin
            let tree_scroll = Int.max 0 (eff_scroll - (msg_n + 2)) in
            let tree_vis_count =
              Int.max 0 (List.length vis_tree - tree_scroll)
            in
            let draw_h = Int.min tree_h tree_vis_count in
            if draw_h > 0 then begin
              let tree_rect =
                Rect.make ~x:content.x ~y:!y ~w:content.w ~h:draw_h
              in
              ignore
                (Json_tree.draw grid ~rect:tree_rect ~theme ~scroll:tree_scroll
                   vis_tree);
              y := !y + draw_h
            end;
            if hidden_tree > 0 && !y < bot then begin
              ignore
                (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                   ~max_w:content.w ~style:(H.accent_style ~theme ())
                   (Say.resolve lang
                      (Say.make
                         ~ko:
                           (Printf.sprintf "▸ … +%d줄 더 있음 — [Space] 펼치기"
                              hidden_tree)
                         ~en:
                           (Printf.sprintf "▸ … +%d more lines — [Space] expand"
                              hidden_tree))));
              incr y
            end
          end
        end
    | Some (Infra_store.Entry_event ev) ->
        let pad_x = H.pad_x ~bp det_inner in
        let kind_lbl = Infra_store.activity_kind_label ev.kind in
        let kind_tone =
          match ev.kind with
          | Infra_store.Activity_stream_gap -> Theme.Status_attention
          | Infra_store.Activity_tool_call
          | Infra_store.Activity_turn_complete
          | Infra_store.Activity_agent_core
          | Infra_store.Activity_other ->
              Theme.Status_ai
        in
        let local_ts =
          if Float.is_finite ev.at_unix && ev.at_unix > 0.0 then
            H.format_local_datetime ~tz_offset_sec:model.tz_offset_sec
              (Wire_common.format_unix_rfc3339 ev.at_unix)
          else Glyph.to_utf8 Glyph.Missing_absent
        in
        let kp =
          match ev.keeper with
          | Some k -> "@" ^ k
          | None -> Glyph.to_utf8 Glyph.Missing_absent
        in
        let observer_path = Wire_observer.observer_stream_path in
        let band_h = if det_inner.h >= 6 then 2 else 1 in
        Card.draw_section_band ~pad_x grid
          ~rect:(Rect.make ~x:det_inner.x ~y:det_inner.y ~w:det_inner.w ~h:band_h)
          ~theme
          ~left_title:(Printf.sprintf "[EVT/%s] observer SSE" kind_lbl)
          ~right_meta:local_ts
          ?subtitle:(if band_h >= 2 then Some (kp ^ " · " ^ observer_path) else None)
          ();
        let content =
          Rect.make ~x:det_inner.x ~y:(det_inner.y + band_h) ~w:det_inner.w
            ~h:(Int.max 0 (det_inner.h - band_h))
          |> H.pad_content ~bp
        in
        if not (Rect.is_empty content) then begin
          let sum_lines =
            Chat_tool_output.wrap_plain_lines ~width:(Int.max 1 (content.w - 2))
              (Chat_secrets.scrub_secrets_in_text ev.summary)
          in
          let detail_lines =
            match ev.detail with
            | Some d when not (String.equal (String.trim d) "") ->
                Chat_tool_output.wrap_plain_lines
                  ~width:(Int.max 1 (content.w - 2))
                  (Chat_secrets.scrub_secrets_in_text d)
            | Some _ | None -> []
          in
          let all_rows =
            List.map (fun l -> `Summary l) sum_lines
            @ [
                `Kv (Say.resolve lang (Say.make ~ko:"소스" ~en:"Origin"), "MASC Observer SSE");
                `Kv (Say.resolve lang (Say.make ~ko:"Keeper" ~en:"Keeper"), kp);
                `Blank;
                `Divider (Say.resolve lang (Say.make ~ko:"이벤트 상세" ~en:"Event Detail"));
              ]
            @ List.map (fun l -> `Detail l) detail_lines
          in
          let vis_h = Int.max 1 content.h in
          let max_skip = Int.max 0 (List.length all_rows - vis_h) in
          let skip = Int.min max_skip (Int.max 0 inf.detail_scroll_offset) in
          let y = ref content.y and bot = Rect.bottom content in
          let kv_x = if content.w >= 24 then content.x + 2 else content.x in
          let kv_w = Int.max 0 (Rect.right content - kv_x) in
          List.iter
            (function
              | `Blank ->
                  if !y < bot then incr y
              | `Summary line ->
                  if !y < bot then begin
                    Card.draw_left_rail ~tone:kind_tone grid ~x:content.x ~y:!y
                      ~h:1 ~theme;
                    ignore
                      (H.put_clipped ~grid ~clip:content ~x:(content.x + 2)
                         ~y:!y ~max_w:(Int.max 0 (content.w - 2))
                         ~style:(H.text_style ~theme ()) line);
                    incr y
                  end
              | `Kv (k, v) ->
                  if !y < bot then begin
                    H.put_kv ~grid ~clip:content ~x:kv_x ~y:!y
                      ~max_w:kv_w ~theme ~key_w:9 ~key:k v;
                    incr y
                  end
              | `Divider lbl ->
                  if !y < bot then begin
                    H.draw_divider ~grid ~rect:content ~y:!y ~theme ~label:lbl ();
                    incr y
                  end
              | `Detail line ->
                  if !y < bot then begin
                    ignore
                      (H.put_clipped ~grid ~clip:content ~x:(content.x + 2)
                         ~y:!y ~max_w:(Int.max 0 (content.w - 2))
                         ~style:(H.secondary_style ~theme ()) line);
                    incr y
                  end)
            (List.drop skip all_rows)
        end
  end;
  match acting_rect_opt with
  | Some act_rect when not (Rect.is_empty act_rect) ->
      let act_inner =
        Card.draw ~cache grid ~rect:act_rect ~theme
          (H.card_spec ~focused:(Pane_focus.pane_focused model 2)
             ~hotkey:
               (Say.resolve lang
                  (Say.make ~ko:"[Enter] 트레이스 · [a] 닫기"
                     ~en:"[Enter] Trace · [a] Hide"))
             (Say.resolve lang
                (Say.make ~ko:"활동 중 Keeper" ~en:"Acting Keepers")))
      in
      if not (Rect.is_empty act_inner) then begin
        if acting_list = [] then
          H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp act_inner) ~theme
            (Say.resolve lang
               (Say.make ~ko:"현재 활동 중인 Keeper 없음"
                  ~en:"No actively acting keepers"))
        else
          let total = List.length acting_list in
          let sel = Text_util.clamp_index total inf.acting_selected_index in
          let start_i, _ =
            Table.compute_viewport ~total_rows:total ~viewport_rows:act_inner.h
              ~scroll:0 ~selected:(Some sel)
          in
          let y = ref act_inner.y and bot = Rect.bottom act_inner in
          List.iteri
            (fun local_i kp ->
              let idx = start_i + local_i in
              if !y < bot then begin
                let is_sel = Int.equal idx sel in
                let act_focused = Pane_focus.pane_focused model 2 in
                let row_rect =
                  Rect.make ~x:act_inner.x ~y:!y ~w:act_inner.w ~h:1
                in
                let row_bg =
                  if is_sel then H.selected_row_bg ~theme ~focused:act_focused
                  else theme.surface_1
                in
                if is_sel then
                  H.paint_selected_row_bg ~grid ~clip:act_inner ~row_rect ~theme
                    ~focused:act_focused ();
                let st =
                  H.row_text_style ~theme ~selected:is_sel ~focused:act_focused
                    ~bg:row_bg
                in
                ignore
                  (H.put_clipped ~grid ~clip:row_rect ~x:(act_inner.x + 2) ~y:!y
                     ~max_w:(Int.max 0 (act_inner.w - 3))
                     ~style:st
                     (Printf.sprintf "%s @%s"
                        (Glyph.to_utf8 Glyph.Live_working)
                        kp));
                incr y
              end)
            (List.drop start_i acting_list)
      end
  | Some _ | None -> ()
