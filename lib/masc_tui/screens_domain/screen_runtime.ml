open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Theme.of_preset model.theme_preset in
    let bp = H.layout_bp ~model ~rect in
    let body = H.body_rect ~bp rect in
    match Rbac_policy.decide_runtime_tab model.auth_session model.runtime.active_tab with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache
          ~rect:body ~theme ~model
          ~title:(Nav.runtime_tab_label model.runtime.active_tab)
          ~reason
    | Rbac.Allowed -> (
        match model.runtime.active_tab with
        | Nav.Runtime_models ->
            Screen_models.draw grid ~rect:body
              {
                theme;
                lang = model.lang;
                clock =
                  {
                    now = model.freshness.last_wall_unix;
                    tz_offset_sec = model.tz_offset_sec;
                  };
                is_focused = Pane_focus.pane_focused model 0;
              }
              model.runtime.models
        | Nav.Runtime_efficiency_spend ->
            Runtime_efficiency_view.render ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Runtime_job_runs -> Screen_job_runs.draw grid ~rect:body model
        | Nav.Runtime_tools_usage ->
            Runtime_tools_view.render ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Runtime_connectors ->
            Runtime_connectors_view.render ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Runtime_addons_browser ->
            match Model.active_machine_view model with
            | Some view -> Runtime_addons_view.render_machine_stream ~model ~view ~cache ~rect:body ~theme ~bp grid
            | None -> Runtime_addons_view.render ~model ~cache ~rect:body ~theme ~bp grid)

let render_inspector
    ~(target : [ `Tool of string | `Skill of string | `Exact_run of string ])
    ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Theme.of_preset model.theme_preset in
    let bp = H.layout_bp ~model ~rect in
    let body = H.body_rect ~bp rect in
    let lang = model.lang in
    let rt = model.runtime in
    let insp, locked_title =
      match target with
      | `Tool name ->
          ( Nav.Tool_inspector name
          , Say.make ~ko:"도구 상세" ~en:"Tool Detail" )
      | `Skill ref_s ->
          ( Nav.Skill_inspector ref_s
          , Say.make ~ko:"스킬 인스펙터" ~en:"Skill Inspector" )
      | `Exact_run run_id ->
          ( Nav.Exact_run_inspector run_id
          , Say.make ~ko:"내부 작업 상세" ~en:"Internal job run" )
    in
    match Rbac_policy.decide_inspector model.auth_session insp with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache
          ~rect:body ~theme ~model ~title:locked_title ~reason
    | Rbac.Allowed ->
    let draw_inspector_lines ~(rect : Rect.t) ~scroll
        (all_lines : Detail_text.styled_line list) =
      let skip =
        Int.max 0
          (Int.min
             (Int.max 0 (List.length all_lines - Int.max 1 rect.h))
             scroll)
      in
      let y = ref rect.y and bot = Rect.bottom rect in
      let bg = Color.of_rgb theme.surface_1 in
      List.iter
        (fun (ln : Detail_text.styled_line) ->
          if !y < bot then begin
            (match ln.tone with
             | Detail_text.Line_section ->
                 Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect
                   ~y:!y ~theme
             | Detail_text.Line_accent ->
                 ignore
                   (H.put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y
                      ~max_w:rect.w
                      ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                      ln.text)
             | Detail_text.Line_warn ->
                 ignore
                   (H.put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y
                      ~max_w:rect.w
                      ~style:(H.status_style ~theme Theme.Status_attention)
                      ln.text)
             | Detail_text.Line_error ->
                 ignore
                   (H.put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y
                      ~max_w:rect.w
                      ~style:(H.status_style ~theme Theme.Status_critical)
                      ln.text)
             | Detail_text.Line_ok ->
                 ignore
                   (H.put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y
                      ~max_w:rect.w
                      ~style:(H.status_style ~theme Theme.Status_ok) ln.text)
             | Detail_text.Line_selected | Detail_text.Line_plain ->
                 ignore
                   (H.put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y
                      ~max_w:rect.w ~style:(H.text_style ~theme ()) ln.text));
            incr y
          end)
        (List.drop skip all_lines)
    in
    match target with
    | `Tool tool_name ->
        let entry_opt = Runtime_tools_store.tool_entry ~name:tool_name rt in
        let top_h = Sidebar_layout.tool_inspector_top_height ~body_h:body.h in
        let meta_rect, series_rect =
          match
            Layout.split_v_bp bp body [ Layout.Fixed top_h; Layout.Flex 1 ]
          with
          | [ a; b ] -> (a, b)
          | _ -> (body, Rect.empty)
        in
        let badge =
          match entry_opt with
          | Some e ->
              Some
                (H.make_badge ~tone:Theme.Status_active
                   (String.concat " / " (e.domain :: Option.to_list e.family)))
          | None -> None
        in
        let tool_detail_hotkey =
          if Rbac.is_allowed model.auth_session Rbac.Admin_only
          then
            Say.make
              ~ko:"[Space] 스키마/출력 접기 · [e] MCP 실행 · [Tab] 시계열 · [Esc] 뒤로"
              ~en:"[Space] Fold Schema/Out · [e] Exec MCP · [Tab] Series · [Esc] Back"
          else
            Say.make
              ~ko:"[Space] 스키마/출력 접기 · [Tab] 시계열 · [w] 기간 · [Esc] 뒤로"
              ~en:"[Space] Fold Schema/Out · [Tab] Series · [w] Window · [Esc] Back"
        in
        let meta_inner =
          Card.draw ~cache grid ~rect:meta_rect ~theme
            (H.card_spec ?badge ~focused:(Pane_focus.pane_focused model 0)
               ~hotkey:(Say.resolve lang tool_detail_hotkey)
               (Printf.sprintf "%s > %s"
                  (Say.resolve lang (Say.make ~ko:"도구 상세" ~en:"Tool Detail"))
                  tool_name))
        in
        let mc = H.pad_content ~bp meta_inner in
        if not (Rect.is_empty mc) then begin
          let all_lines =
            Inspector_lines.tool_inspector_lines ~width:mc.w ~theme model ~tool_name
          in
          draw_inspector_lines ~rect:mc ~scroll:model.nav.inspector_scroll_offset
            all_lines
        end;
        if not (Rect.is_empty series_rect) then begin
          let slot = Runtime_tools_store.tool_detail ~name:tool_name rt in
          match slot with
          | Observed.Value { data = summary; observed_at; _ } ->
              Runtime_tool_series_view.draw ~table_focused:(Pane_focus.pane_focused model 1)
                ~grid ~cache ~rect:series_rect ~theme ~bp ~model ~observed_at ~summary
          | Observed.Unreported | Observed.Loading _ | Observed.Absent | Observed.Failed _ ->
              let inner =
                Card.draw ~cache grid ~rect:series_rect ~theme
                  (H.card_spec ~focused:(Pane_focus.pane_focused model 1)
                     (Say.resolve lang
                        (Say.make ~ko:"도구별 시계열 추이"
                           ~en:"Per-Tool Time Series")))
              in
              H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp inner)
                ~theme ~lang slot
        end
    | `Skill ref_s ->
        let inner =
          Card.draw ~cache grid ~rect:body ~theme
            (H.card_spec ~focused:(Pane_focus.body_has_focus model) ~subtitle:ref_s
               ~hotkey:
                 (Say.resolve lang
                    (Say.make
                       ~ko:"[Space] 메타/진단 접기 · [e] 편집 · [p] 검증 · [R] 갱신"
                       ~en:"[Space] Fold Meta/Diag · [e] Edit · [p] Preview · [R] Refresh"))
               (Say.resolve lang
                  (Say.make ~ko:"런타임 > 스킬 인스펙터 & 편집기"
                     ~en:"Runtime > Skill Inspector & Editor")))
        in
        let content = H.pad_content ~bp inner in
        if not (Rect.is_empty content) then begin
          match rt.skill_editor_loaded with
          | Observed.Value { data = r, loaded; _ }
            when String.equal r ref_s || String.equal loaded.reference ref_s ->
              let all_lines =
                Inspector_lines.skill_inspector_lines ~width:content.w model
                  ~reference:ref_s
              in
              draw_inspector_lines ~rect:content
                ~scroll:model.nav.inspector_scroll_offset all_lines
          | Observed.Loading _ ->
              H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang
                rt.skill_editor_loaded
          | Observed.Failed _ as obs ->
              H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang obs
          | Observed.Value _ | Observed.Absent | Observed.Unreported ->
              let sf_summary =
                match Runtime_skills_store.find_skill_surface ~reference:ref_s rt with
                | Some sf ->
                    Printf.sprintf "Skill %s [%s] — loading SKILL.md…"
                      sf.reference (Wire_runtime.skill_surface_kind_label sf.kind)
                | None ->
                    Printf.sprintf "Skill %s — press [R] to refresh catalog"
                      ref_s
              in
              ignore
                (H.put_clipped ~grid ~clip:content ~x:content.x ~y:content.y
                   ~max_w:content.w ~style:(H.whisper_style ~theme ())
                   sf_summary)
        end
    | `Exact_run run_id ->
        let inner =
          Card.draw ~cache grid ~rect:body ~theme
            (H.card_spec ~focused:(Pane_focus.body_has_focus model) ~subtitle:run_id
               ~hotkey:
                 (Say.resolve lang
                    (Say.make
                       ~ko:"[Space] 페이로드 접기 · [↑↓] 스크롤 · [y] ID 복사 · [Esc] 뒤로"
                       ~en:"[Space] Fold Payload · [↑↓] Scroll · [y] Copy ID · [Esc] Back"))
               (Say.resolve lang
                  (Say.make ~ko:"런타임 > 내부 작업 기록 상세"
                     ~en:"Runtime > Internal Job Run Detail")))
        in
        let content = H.pad_content ~bp inner in
        if not (Rect.is_empty content) then begin
          match rt.exact_run_detail with
          | Observed.Value { data = rid, _; _ } when String.equal rid run_id ->
              let all_lines =
                Inspector_lines.exact_run_inspector_lines ~width:content.w model
                  ~run_id
              in
              draw_inspector_lines ~rect:content
                ~scroll:model.nav.inspector_scroll_offset all_lines
          | Observed.Loading _ ->
              H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang
                rt.exact_run_detail
          | Observed.Failed _ as obs ->
              H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang obs
          | Observed.Value _ | Observed.Absent | Observed.Unreported ->
              ignore
                (H.put_clipped ~grid ~clip:content ~x:content.x ~y:content.y
                   ~max_w:content.w ~style:(H.whisper_style ~theme ())
                   (Printf.sprintf "Run %s — press [r] to refresh" run_id))
        end
