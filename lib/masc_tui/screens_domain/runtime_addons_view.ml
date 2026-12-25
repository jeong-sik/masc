open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let addon_phase_badge ~lang = function
  | Wire_lane_addons.Addon_observing ->
      (Say.resolve lang (Say.make ~ko:"관측 중" ~en:"Observing"), Theme.Status_ok)
  | Wire_lane_addons.Addon_attached ->
      (Say.resolve lang (Say.make ~ko:"연결됨" ~en:"Attached"), Theme.Status_active)
  | Wire_lane_addons.Addon_detaching ->
      (Say.resolve lang (Say.make ~ko:"분리 중" ~en:"Detaching"), Theme.Status_attention)
  | Wire_lane_addons.Addon_detached ->
      (Say.resolve lang (Say.make ~ko:"분리됨" ~en:"Detached"), Theme.Status_historical)
  | Wire_lane_addons.Addon_failed ->
      (Say.resolve lang (Say.make ~ko:"실패" ~en:"Failed"), Theme.Status_critical)
  | Wire_lane_addons.Addon_phase_other s ->
      (Grapheme.truncate_to_width ~max_width:8 s, Theme.Status_historical)

(* The add-on instances, and the selected one below them. *)
let draw_instances ~(model : Model.t) ~cache
    ~(addons : Wire_lane_addons.addon_instance list) ~rect:(left_rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt = model.runtime in
  let observer_glyph, observer_label, observer_tone =
    Masc_tui_screens_core.Render_util.freshness_pill ~model ~compact:false
  in
  let left_inner =
    Card.draw ~cache grid ~rect:left_rect ~theme
      (H.card_spec ~focused:(Pane_focus.pane_focused model 0)
         ~badge:
           (H.make_badge ~glyph:observer_glyph ~tone:observer_tone observer_label)
         ~hotkey:
           (Say.resolve lang
              (if Rbac.is_allowed model.auth_session Rbac.Admin_only
                  && Option.is_some (Option.bind (Runtime_addons_store.selected_addon_instance rt)
                                       Wire_music.studio_instance)
               then Say.make ~ko:"[Enter] Music Studio 열기 · [O] 관측"
                      ~en:"[Enter] Open Music Studio · [O] Observe"
               else Say.make
                 ~ko:"[n] 연결 · [e] 액션 · [c] 응답/실행 · [O] 관측 · [D] 슬라이스 · [x] 분리"
                 ~en:"[n] Attach · [e] Action · [c] Ask/Act · [O] Obs · [D] Slice · [x] Detach"))
         (Say.resolve lang (Say.make ~ko:"Add-on Lane" ~en:"Add-on Lanes")))
  in
  if not (Rect.is_empty left_inner) then begin
    let detail_h =
      if left_inner.h >= 12 && Option.is_some (Runtime_addons_store.selected_addon_instance rt)
      then 5
      else if left_inner.h >= 10 && Option.is_some (Runtime_addons_store.selected_addon_instance rt)
      then 4
      else 0
    in
    let tbl_rect =
      Rect.make ~x:left_inner.x ~y:left_inner.y ~w:left_inner.w
        ~h:(Int.max 0 (left_inner.h - detail_h))
    in
    (match rt.lane_addons with
     | Observed.Value _ when addons <> [] ->
         let columns : Table.column list =
           [
             {
               id = "addon";
               header = Say.make ~ko:"Add-on" ~en:"Add-on";
               priority = 0;
               min_width = 14;
               max_width = None;
               weight = 3;
               align = Table.Left;
             };
             {
               id = "pres";
               header = Say.make ~ko:"상태" ~en:"Pres";
               priority = 1;
               min_width = 5;
               max_width = Some 8;
               weight = 1;
               align = Table.Left;
             };
             {
               id = "phase";
               header = Say.make ~ko:"단계" ~en:"Phase";
               priority = 1;
               min_width = 5;
               max_width = Some 9;
               weight = 1;
               align = Table.Left;
             };
             {
               id = "exec";
               header = Say.make ~ko:"실행" ~en:"Exec";
               priority = 2;
               min_width = 6;
               max_width = Some 10;
               weight = 1;
               align = Table.Left;
             };
             {
               id = "obs";
               header = Say.make ~ko:"관측/행" ~en:"Obs#/Rows";
               priority = 2;
               min_width = 8;
               max_width = Some 12;
               weight = 1;
               align = Table.Right;
             };
             {
               id = "decl";
               header = Say.make ~ko:"선언" ~en:"Decl";
               priority = 3;
               min_width = 7;
               max_width = Some 12;
               weight = 1;
               align = Table.Left;
             };
           ]
         in
         let rows =
           List.map
             (fun (inst : Wire_lane_addons.addon_instance) ->
               let pres_lbl, pres_tone =
                 match inst.runtime_presence with
                 | Wire_lane_addons.Addon_live ->
                     (Say.resolve lang (Say.make ~ko:"실행 중" ~en:"Live"), Theme.Status_ok)
                 | Wire_lane_addons.Addon_retained ->
                     (Say.resolve lang (Say.make ~ko:"보존" ~en:"Retained"), Theme.Status_historical)
               in
               let ph_lbl, ph_tone = addon_phase_badge ~lang inst.phase in
               let exec_txt =
                 match inst.execution_kind with
                 | Some "host_process" -> "host"
                 | Some "container" -> "container"
                 | Some s -> s
                 | None -> Glyph.to_utf8 Glyph.Missing_absent
               in
               let obs_txt =
                 Printf.sprintf "#%d/%d%s" inst.observation_seq inst.rows_count
                   (if inst.observation_pending then "*" else "")
               in
               let decl_txt =
                 match Runtime_addons_store.declaration_for_addon inst rt with
                 | Some d ->
                     Printf.sprintf "%s/%s"
                       (if d.enabled then "on" else "off")
                       d.application_kind
                 | None -> Glyph.to_utf8 Glyph.Missing_absent
               in
               let title_s =
                 if String.equal inst.title inst.addon_id then inst.title
                 else Printf.sprintf "%s (%s)" inst.title inst.addon_id
               in
               {
                 Table.id = inst.instance_id;
                 cells =
                   [
                     ("addon", Table.text_cell title_s);
                     ( "pres"
                     , Table.Badge
                         { glyph = None; text = pres_lbl; tone = pres_tone } );
                     ( "phase"
                     , Table.Badge
                         { glyph = None; text = ph_lbl; tone = ph_tone } );
                     ( "exec"
                     , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                         exec_txt );
                     ("obs", Table.text_cell obs_txt);
                     ( "decl"
                     , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                         decl_txt );
                   ];
               })
             addons
         in
         let sel = Text_util.clamp_index (List.length addons) rt.addon_selected_index in
         ignore
           (Table.draw grid ~rect:tbl_rect ~theme ~caps:H.default_caps ~lang
              ~col_gap:(Layout.table_col_gap bp) ~scroll:rt.addon_scroll_offset
              ~selected:sel ~focused:(Pane_focus.pane_focused model 0) ~columns rows)
     | Observed.Value _ ->
         H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp tbl_rect) ~theme
           (Say.resolve lang
              (if String.equal (String.trim rt.filter_query) "" then
                 Say.make ~ko:"실행 중인 Add-on Lane 없음"
                   ~en:"No Add-on lanes observed"
               else
                 Say.make ~ko:"필터에 일치하는 Add-on 없음"
                   ~en:"No Add-on lanes match filter"))
     | ( Observed.Loading _
       | Observed.Absent
       | Observed.Unreported
       | Observed.Failed _ ) as obs ->
         H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp tbl_rect)
           ~theme ~lang obs);
    if detail_h > 0 then begin
      match Runtime_addons_store.selected_addon_instance rt with
      | None -> ()
      | Some inst ->
          let det_r =
            Rect.make ~x:left_inner.x ~y:(left_inner.y + tbl_rect.h)
              ~w:left_inner.w ~h:detail_h
            |> H.pad_content ~bp
          in
          let y = ref det_r.y and bot = Rect.bottom det_r in
          if !y < bot then begin
            H.draw_divider ~grid ~rect:det_r ~y:!y ~theme
              ~label:inst.instance_id ();
            incr y
          end;
          if !y < bot then begin
            let vis_s =
              match inst.visibility_kind, inst.visibility_keeper with
              | Some k, Some kp -> Printf.sprintf "%s:@%s" k kp
              | Some k, None -> k
              | None, _ -> Glyph.to_utf8 Glyph.Missing_absent
            in
            let host_s =
              match inst.host_cycles, inst.host_issue_kind with
              | Some c, Some iss ->
                  Printf.sprintf "cycles=%d wait=%d issue=%s" c
                    inst.host_waiting_count iss
              | Some c, None ->
                  Printf.sprintf "cycles=%d wait=%d" c inst.host_waiting_count
              | None, _ -> Glyph.to_utf8 Glyph.Missing_absent
            in
            let line =
              Printf.sprintf "vis=%s · host[%s]%s" vis_s host_s
                (match inst.resolved_image with
                | Some img -> " · img=" ^ H.short_hash ~len:14 img
                | None -> "")
            in
            ignore
              (H.put_clipped ~grid ~clip:det_r ~x:det_r.x ~y:!y ~max_w:det_r.w
                 ~style:(H.secondary_style ~theme ()) line);
            incr y
          end;
          if !y < bot then begin
            let acts =
              if inst.action_names = [] then
                Say.resolve lang (Say.make ~ko:"액션 스키마 없음" ~en:"no action_schema")
              else String.concat ", " inst.action_names
            in
            H.put_kv ~grid ~clip:det_r ~x:det_r.x ~y:!y ~max_w:det_r.w ~theme
              ~key_w:8 ~key:"Actions" acts;
            incr y
          end;
          if !y < bot then begin
            let op_status =
              let rec_part =
                match Observed.to_option rt.addon_last_action_receipt with
                | Some r ->
                    let d =
                      match r.detail with
                      | Some s -> " · " ^ H.redact_secrets_in_text s
                      | None -> ""
                    in
                    Printf.sprintf "act=%s(%s)%s" r.state r.request_id d
                | None -> ""
              in
              let slice_part =
                match Observed.to_option rt.addon_slice with
                | Some sl -> Printf.sprintf "slice=%d rows" sl.row_count
                | None -> ""
              in
              let ask_part =
                match Observed.to_option rt.lane_addon_asks with
                | Some (_ :: _ as xs) ->
                    Printf.sprintf "asks=%d" (List.length xs)
                | Some [] | None -> ""
              in
              [ rec_part; slice_part; ask_part ]
              |> List.filter (fun s -> not (String.equal s ""))
              |> String.concat " · "
            in
            if not (String.equal op_status "") then
              H.put_kv ~grid ~clip:det_r ~x:det_r.x ~y:!y ~max_w:det_r.w ~theme
                ~key_w:8 ~key:"Op" op_status
          end
    end
  end

(* The packages that can be attached, and a preview of the selected one. *)
let draw_catalog ~(model : Model.t) ~cache ~(left_rect : Rect.t)
    ~(right_rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt = model.runtime in
  let entries = Runtime_addons_store.filtered_addon_catalog_entries rt in
  let dir_sub =
    match Observed.to_option rt.addon_package_catalog with
    | Some cat -> Some cat.root
    | None -> None
  in
  let cat_inner =
    Card.draw ~cache grid ~rect:left_rect ~theme
      (H.card_spec ?subtitle:dir_sub ~focused:(Pane_focus.pane_focused model 0)
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[Enter] 열기/미리보기 · [p] 런타임"
                 ~en:"[Enter] Open/Preview · [p] Runtime"))
         (Say.resolve lang
            (Say.make ~ko:"Add-on 패키지 카탈로그" ~en:"Add-on Package Catalog")))
  in
  if not (Rect.is_empty cat_inner) then begin
    match rt.addon_package_catalog with
    | Observed.Value _ when entries <> [] ->
        let columns : Table.column list =
          [
            {
              id = "kind";
              header = Say.make ~ko:"유형" ~en:"Kind";
              priority = 1;
              min_width = 4;
              max_width = Some 6;
              weight = 1;
              align = Table.Left;
            };
            {
              id = "cat";
              header = Say.make ~ko:"분류" ~en:"Category";
              priority = 1;
              min_width = 8;
              max_width = Some 16;
              weight = 1;
              align = Table.Left;
            };
            {
              id = "name";
              header = Say.make ~ko:"패키지 @ 리비전" ~en:"Package @ Revision";
              priority = 0;
              min_width = 16;
              max_width = None;
              weight = 3;
              align = Table.Left;
            };
            {
              id = "desc";
              header = Say.make ~ko:"설명" ~en:"Description";
              priority = 2;
              min_width = 12;
              max_width = None;
              weight = 2;
              align = Table.Left;
            };
          ]
        in
        let rows =
          List.mapi
            (fun idx entry ->
              match entry with
              | Wire_lane_addon_packages.Catalog_package
                  { manifest_path; id; title; revision; description; ui_category } ->
                  let cat_s = Option.value ~default:"addon" ui_category in
                  let desc_s =
                    Option.value ~default:manifest_path description
                  in
                  {
                    Table.id = Printf.sprintf "pkg:%s" manifest_path;
                    cells =
                      [
                        ( "kind"
                        , Table.Badge
                            {
                              glyph = None;
                              text = "PKG";
                              tone = Theme.Status_ok;
                            } );
                        ( "cat"
                        , Table.text_cell
                            ~fg:(Color.of_rgb theme.text_secondary) cat_s );
                        ( "name"
                        , Table.text_cell (Printf.sprintf "%s @ %s" id revision) );
                        ( "desc"
                        , Table.text_cell
                            (H.sanitize_single_line
                               (Printf.sprintf "%s · %s" title desc_s)) );
                      ];
                  }
              | Wire_lane_addon_packages.Catalog_issue { path; message } ->
                  {
                    Table.id = Printf.sprintf "iss:%d:%s" idx path;
                    cells =
                      [
                        ( "kind"
                        , Table.Badge
                            {
                              glyph = Some Glyph.Warning_triangle;
                              text = "ERR";
                              tone = Theme.Status_critical;
                            } );
                        ("cat", Table.text_cell "issue");
                        ("name", Table.text_cell path);
                        ( "desc"
                        , Table.text_cell (H.sanitize_single_line message) );
                      ];
                  })
            entries
        in
        let sel =
          Text_util.clamp_index (List.length entries) rt.addon_catalog_selected_index
        in
        ignore
          (Table.draw grid ~rect:cat_inner ~theme ~caps:H.default_caps ~lang
             ~col_gap:(Layout.table_col_gap bp)
             ~scroll:rt.addon_catalog_scroll_offset ~selected:sel
             ~focused:(Pane_focus.pane_focused model 0) ~columns rows)
    | Observed.Value _ ->
        H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp cat_inner) ~theme
          (Say.resolve lang
             (Say.make ~ko:"일치하는 Add-on 패키지 없음"
                ~en:"No Add-on packages found"))
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp cat_inner)
          ~theme ~lang obs
  end;
  let prev_inner =
    Card.draw ~cache grid ~rect:right_rect ~theme
      (H.card_spec ~focused:(Pane_focus.detail_pane_focused ~detail_index:1 model)
         ~hotkey:
           (Say.resolve lang
              (if Model.is_zoomed_active model then
                 Say.make ~ko:"[↑↓] 스크롤 · [p] 런타임"
                   ~en:"[↑↓] Scroll · [p] Runtime"
               else
                 Say.make ~ko:"[→/Tab] 스크롤 · [↑↓] 이동 · [p] 런타임"
                   ~en:"[→/Tab] Scroll · [↑↓] Move · [p] Runtime"))
         (Say.resolve lang
            (Say.make ~ko:"패키지 미리보기" ~en:"Package Preview")))
  in
  let rc = H.pad_content ~bp prev_inner in
  if not (Rect.is_empty rc) then begin
    match Runtime_addons_store.selected_addon_catalog_entry rt with
    | Some (Wire_lane_addon_packages.Catalog_package { manifest_path; title; _ }) -> (
        match Runtime_addons_store.addon_preview_for ~manifest_path rt with
        | Some preview ->
            let lines =
              Runtime_detail_lines.addon_catalog_preview_lines ~width:rc.w preview
            in
            let max_skip = Int.max 0 (List.length lines - rc.h) in
            let skip = Int.min max_skip (Int.max 0 rt.detail_scroll_offset) in
            let y = ref rc.y and bot = Rect.bottom rc in
            List.iter
              (fun (ln : Detail_text.styled_line) ->
                if !y < bot then begin
                  let st =
                    match ln.tone with
                    | Detail_text.Line_section | Detail_text.Line_accent ->
                        H.accent_style ~theme ~attrs:Attr.bold ()
                    | Detail_text.Line_error ->
                        H.status_style ~theme Theme.Status_critical
                    | Detail_text.Line_warn ->
                        H.status_style ~theme Theme.Status_attention
                    | Detail_text.Line_ok ->
                        H.status_style ~theme Theme.Status_ok
                    | Detail_text.Line_selected | Detail_text.Line_plain ->
                        H.text_style ~theme ()
                  in
                  ignore
                    (H.put_clipped ~grid ~clip:rc ~x:rc.x ~y:!y ~max_w:rc.w
                       ~style:st ln.text);
                  incr y
                end)
              (List.drop skip lines)
        | None -> (
            match rt.addon_package_preview with
            | (Observed.Loading _ | Observed.Failed _) as obs ->
                H.draw_observed_placeholder ~grid ~rect:rc ~theme ~lang obs
            | Observed.Value _ | Observed.Absent | Observed.Unreported ->
                H.draw_empty_notice ~grid ~rect:rc ~theme
                  (Printf.sprintf "%s · %s" title
                     (Say.resolve lang
                        (Say.make ~ko:"[Enter] 패키지 미리보기 조회"
                           ~en:"Press [Enter] to load package preview")))))
    | Some (Wire_lane_addon_packages.Catalog_issue { path; message }) ->
        H.draw_empty_notice ~grid ~rect:rc ~theme
          (Printf.sprintf "%s · %s" path message)
    | None ->
        H.draw_observed_placeholder ~grid ~rect:rc ~theme ~lang
          ~filter_query:rt.filter_query rt.addon_package_catalog
  end

let render ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt = model.runtime in
  let addons = Runtime_addons_store.filtered_addon_instances rt in
  let clients = Runtime_browser_store.filtered_browser_clients rt in
  let tabs = Runtime_browser_store.filtered_browser_tabs rt in
  let live_addons =
    List.fold_left
      (fun acc (inst : Wire_lane_addons.addon_instance) ->
        match inst.runtime_presence with
        | Wire_lane_addons.Addon_live -> acc + 1
        | Wire_lane_addons.Addon_retained -> acc)
      0 addons
  in
  let decl_count =
    match Observed.to_option rt.lane_addons with
    | Some snap -> List.length snap.declarations
    | None -> 0
  in
  let browser_issues =
    match Observed.to_option rt.browser_lane with
    | Some bl -> bl.issues
    | None -> []
  in
  let bar_rect, body_rect =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ a; b ] -> (a, b)
    | _ -> (Rect.empty, rect)
  in
  let addon_asks_pill =
    match Observed.to_option rt.lane_addon_asks with
    | Some (_ :: _ as xs) ->
        [
          {
            H.label =
              Printf.sprintf "%s %d"
                (Say.resolve lang (Say.make ~ko:"Add-on 질문" ~en:"Add-on Asks"))
                (List.length xs);
            active = true;
            tone = Some Theme.Status_attention;
            glyph = Some Glyph.Warning_triangle;
          };
        ]
    | Some [] | None -> []
  in
  let pills =
    [
      {
        H.label =
          Printf.sprintf "%s %d/%d (%d decl)"
            (Say.resolve lang (Say.make ~ko:"Add-on" ~en:"Add-ons"))
            live_addons (List.length addons) decl_count;
        active = (not rt.addon_catalog_mode) && Pane_focus.pane_focused model 0;
        tone = Some (if live_addons > 0 then Theme.Status_ok else Theme.Status_historical);
        glyph = Some (if live_addons > 0 then Glyph.Live_healthy else Glyph.Live_idle);
      };
      {
        H.label =
          Printf.sprintf "%s %d · %s %d"
            (Say.resolve lang (Say.make ~ko:"브라우저" ~en:"Browser"))
            (List.length clients)
            (Say.resolve lang (Say.make ~ko:"탭" ~en:"Tabs"))
            (List.length tabs);
        active = (not rt.addon_catalog_mode) && Pane_focus.pane_focused model 1;
        tone = Some (if clients <> [] then Theme.Status_active else Theme.Status_historical);
        glyph = None;
      };
      {
        H.label =
          Say.resolve lang
            (Say.make ~ko:"[p] 패키지 카탈로그" ~en:"[p] Package Catalog");
        active = rt.addon_catalog_mode;
        tone = Some Theme.Status_ai;
        glyph = None;
      };
    ]
    @ addon_asks_pill
    @
    if browser_issues <> [] then
      [
        {
          H.label =
            Printf.sprintf "%s %d"
              (Say.resolve lang (Say.make ~ko:"이슈" ~en:"Issues"))
              (List.length browser_issues);
          active = true;
          tone = Some Theme.Status_attention;
          glyph = Some Glyph.Warning_triangle;
        };
      ]
    else []
  in
  let zoomed_catalog = rt.addon_catalog_mode && Model.is_zoomed_active model in
  ignore
    (H.draw_pills ~grid ~rect:bar_rect ~theme
       ~right_hint:
         (if zoomed_catalog then
            Say.resolve lang
              (Say.make ~ko:"[↑↓] 스크롤 · [p] 런타임 복귀"
                 ~en:"[↑↓] Scroll · [p] Runtime view")
          else if rt.addon_catalog_mode then
            Say.resolve lang
              (Say.make ~ko:"[Enter] 열기/미리보기 · [Tab] 좌/우 · [p] 런타임 복귀"
                 ~en:"[Enter] Open/Preview · [Tab] Pane · [p] Runtime view")
          else
            Say.resolve lang
              (Say.make ~ko:"[n] 부착 · [c] 실행/조작 · [O] 관측/씬 · [p] 카탈로그"
                 ~en:"[n] Attach · [c] Act/Interact · [O] Obs/Scene · [p] Catalog"))
       pills);
  let left_rect, right_rect =
    if zoomed_catalog
    then (Rect.empty, body_rect)
    else
      let left_ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.52
          model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.50 bp body_rect
  in
  if rt.addon_catalog_mode then
    draw_catalog ~model ~cache ~left_rect ~right_rect ~theme ~bp grid
  else begin
    draw_instances ~model ~cache ~addons ~rect:left_rect ~theme ~bp grid;
    Runtime_browser_view.draw ~model ~cache ~clients ~tabs ~browser_issues
      ~rect:right_rect ~theme ~bp grid
  end

let render_machine_stream ~(model : Model.t) ~(view : Runtime_state.machine_view)
    ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let status, tone =
    match model.freshness.view_stream, view.publication with
    | Some (Health.Disconnected _), _ ->
        (* Nothing opens this stream again while the screen stays open. *)
        (Say.make ~ko:"나갔다 다시 들어오세요" ~en:"Leave and come back", Theme.Status_attention)
    | Some (Health.Reconnecting _ | Health.Workspace_mismatch _), _ ->
        (Say.make ~ko:"연결 끊김" ~en:"Disconnected", Theme.Status_attention)
    | Some (Health.Stale _), _ ->
        (Say.make ~ko:"응답 지연" ~en:"Connection stalled", Theme.Status_attention)
    | (None | Some (Health.Connecting | Health.Live _)), Some Wire_machine_stream.Unavailable ->
        (Say.make ~ko:"화면을 받을 수 없음" ~en:"Stream unavailable", Theme.Status_attention)
    | (None | Some (Health.Connecting | Health.Live _)), Some Wire_machine_stream.No_machine ->
        (Say.make ~ko:"실행 중인 머신 없음" ~en:"No machine running", Theme.Status_historical)
    | (None | Some (Health.Connecting | Health.Live _)), Some (Wire_machine_stream.Frame _) ->
        (match view.screen with
         | Runtime_state.Screen_shown _ -> (Say.make ~ko:"실시간" ~en:"Live", Theme.Status_ok)
         | Runtime_state.Screen_waiting ->
             (Say.make ~ko:"화면 읽는 중" ~en:"Reading screen", Theme.Status_historical)
         | Runtime_state.Screen_failed _ ->
             (Say.make ~ko:"화면을 읽지 못함" ~en:"Screen read failed", Theme.Status_attention))
    | (None | Some (Health.Connecting | Health.Live _)), None ->
        (Say.make ~ko:"프레임 대기 중" ~en:"Waiting for frames", Theme.Status_historical)
  in
  let source = Wire_machine_stream.label view.subscription.source in
  let card =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~focused:true
         ~subtitle:source
         ~hotkey:(Say.resolve lang (Say.make ~ko:"[Esc] 돌아가기" ~en:"[Esc] Back"))
         ~badge:(H.make_badge ~tone (Say.resolve lang status))
         (Say.resolve lang (Say.make ~ko:"머신 스트림" ~en:"Machine Stream")))
  in
  let content = H.pad_content ~bp card in
  match view.publication, view.screen with
  | Some (Wire_machine_stream.Frame _), Runtime_state.Screen_shown pixels ->
      Halfblock.draw_rgba grid ~rect:content pixels
  | Some (Wire_machine_stream.Frame _), Runtime_state.Screen_failed reason ->
      H.draw_empty_notice ~grid ~rect:content ~theme (Say.resolve lang status ^ ": " ^ reason)
  | Some (Wire_machine_stream.Frame _), Runtime_state.Screen_waiting
  | ( Some (Wire_machine_stream.No_machine | Wire_machine_stream.Unavailable) | None ),
    (Runtime_state.Screen_waiting | Runtime_state.Screen_shown _ | Runtime_state.Screen_failed _) ->
      H.draw_empty_notice ~grid ~rect:content ~theme (Say.resolve lang status)
