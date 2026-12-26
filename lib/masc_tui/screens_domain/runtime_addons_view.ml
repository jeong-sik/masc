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

let say lang ko en = Say.resolve lang (Say.make ~ko ~en)

let application ~lang = function
  | Wire_lane_addons.Starting -> say lang "시작 중" "Starting", Theme.Status_active
  | Cleaning -> say lang "정리 중" "Cleaning", Theme.Status_attention
  | Applied -> say lang "실행 중" "Running", Theme.Status_ok
  | Inactive -> say lang "꺼짐" "Disabled", Theme.Status_historical
  | Failed -> say lang "실패" "Failed", Theme.Status_critical
  | Unknown -> say lang "미확인" "Unknown", Theme.Status_attention

let inventory_row ~lang row =
  let name, package, (text, tone) = match row with
    | Runtime_addon_rows.Installation (d, _) ->
        d.id, d.title, application ~lang d.application_kind
    | Worker inst ->
        let owner = match inst.config_declaration_id with
          | None -> say lang "수동" "Manual"
          | Some id -> id
        in
        inst.title, owner, addon_phase_badge ~lang inst.phase
    | Record inst ->
        let owner = Option.value ~default:inst.title inst.config_declaration_id in
        owner, inst.instance_id, addon_phase_badge ~lang inst.phase
    | Issue issue ->
        Option.value ~default:issue.source_path issue.id, issue.message,
        (say lang "오류" "Error", Theme.Status_critical)
  in
  let count = match Runtime_addon_rows.worker row with
    | Some instance -> string_of_int instance.rows_count
    | None -> Glyph.to_utf8 Glyph.Missing_absent
  in
  let cell value = Table.text_cell (H.sanitize_single_line (H.redact_secrets_in_text value)) in
  { Table.id = Runtime_addon_rows.id row;
    cells = [ "addon", cell name; "state", Table.Badge { glyph = None; text; tone };
              "package", cell package; "rows", Table.text_cell count ] }

let list_keys (model : Model.t) =
  let rt = model.runtime and lang = model.lang in
  match rt.addon_view with
  | History -> say lang "[D] 관측 기록" "[D] Observations"
  | Browser | Logs _ -> say lang "[Esc] 돌아가기" "[Esc] Back"
  | Catalog ->
      if Rbac.is_allowed model.auth_session Rbac.Admin_only
         && Result.is_ok (Runtime_addons_store.catalog_action_preview rt)
      then say lang "[n] 수동 연결 · [e] 등록" "[n] Attach · [e] Register"
      else say lang "[Enter] 미리보기" "[Enter] Preview"
  | Installations when Option.is_some
      (Runtime_addons_store.selected_question_to_answer ~session:model.auth_session rt) ->
      say lang "[c] 질문에 답하기" "[c] Answer"
  | Installations ->
      match Runtime_addons_store.selected_addon_instance rt with
      | None when Rbac.is_allowed model.auth_session Rbac.Admin_only
                  && Result.is_ok (Addon_inspector_reads.selected_removal rt) ->
          say lang "[x] 등록 해제 · [p] 패키지" "[x] Unregister · [p] Packages"
      | None -> say lang "[p] 패키지 찾기" "[p] Browse packages"
      | Some inst when Rbac.is_allowed model.auth_session Rbac.Admin_only
                       && Option.is_some (Wire_music.studio_instance inst) ->
          say lang "[Enter] Music Studio 열기" "[Enter] Music Studio"
      | Some _ when Option.is_some (Runtime_addons_store.selected_live_machine rt) ->
          say lang "[Enter] 머신 열기" "[Enter] Machine"
      | Some _ ->
          say lang "[c] 실행 · [O] 관측 · [x] 분리" "[c] Act · [O] Observe · [x] Detach"

let draw_inventory ~(model : Model.t) ~cache ~rect ~theme ~bp grid =
  let rt = model.runtime and lang = model.lang in
  let rows = Runtime_addon_rows.rows rt in
  let title =
    if Runtime_state.without_logs rt.addon_view = History then say lang "지난 실행" "Past runs"
    else say lang "설치와 수동 실행" "Installations and manual runs"
  in
  let focused = Pane_focus.pane_focused model 0 in
  let content = Card.draw ~cache grid ~rect ~theme
    (H.card_spec ~focused ~hotkey:(list_keys model) title)
  in
  if not (Rect.is_empty content) then
    let render ~empty_msg observation =
      match observation with
      | Observed.Value _ when rows <> [] ->
          let selected = if rt.addon_selected_index < 0 then None else Some rt.addon_selected_index in
          ignore (Table.draw grid ~rect:content ~theme ~caps:H.default_caps ~lang
            ~col_gap:(Layout.table_col_gap bp) ~scroll:rt.addon_scroll_offset
            ?selected ~focused ~columns:Runtime_table_columns.addon_instances
            (List.map (inventory_row ~lang) rows))
      | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
          H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp content) ~theme ~lang
            ~empty_msg ~filter_query:rt.filter_query observation
    in
    if Runtime_state.without_logs rt.addon_view = History then
      render ~empty_msg:(Say.make ~ko:"지난 실행이 없습니다" ~en:"No past runs") rt.addon_history
    else
      render ~empty_msg:(Say.make ~ko:"[p]에서 패키지를 고르세요" ~en:"Choose a package with [p]") rt.lane_addons

let draw_catalog ~(model : Model.t) ~cache ~rect ~(theme : Theme.t) ~bp grid =
  let rt = model.runtime and lang = model.lang in
  let entries = Runtime_addons_store.filtered_addon_catalog_entries rt in
  let focused = Pane_focus.pane_focused model 0 in
  let content = Card.draw ~cache grid ~rect ~theme
    (H.card_spec ~focused ~hotkey:(list_keys model) (say lang "패키지" "Packages")) in
  if not (Rect.is_empty content) then
    match rt.addon_package_catalog with
    | Observed.Value _ when entries <> [] ->
        let row = function
          | Wire_lane_addon_packages.Catalog_package { manifest_path; carried; id; title; revision; description; ui_category } ->
              let desc = match description with None -> title | Some text -> title ^ " · " ^ text in
              { Table.id = manifest_path;
                cells = [ "kind", Table.text_cell (if Option.is_some carried then say lang "내장" "Built-in" else say lang "파일" "File");
                          "cat", Table.text_cell (Option.value ~default:"—" ui_category);
                          "name", Table.text_cell (id ^ " @ " ^ revision);
                          "desc", Table.text_cell (H.sanitize_single_line desc) ] }
          | Catalog_issue { path; message } ->
              { Table.id = path;
                cells = [ "kind", Table.Badge { glyph = Some Glyph.Warning_triangle;
                                              text = "ERR"; tone = Theme.Status_critical };
                          "cat", Table.text_cell "—"; "name", Table.text_cell path;
                          "desc", Table.text_cell (H.redact_secrets_in_text message) ] }
        in
        let selected = Text_util.clamp_index (List.length entries) rt.addon_catalog_selected_index in
        ignore (Table.draw grid ~rect:content ~theme ~caps:H.default_caps ~lang
          ~col_gap:(Layout.table_col_gap bp) ~scroll:rt.addon_catalog_scroll_offset
          ~selected ~focused ~columns:Runtime_table_columns.addon_packages (List.map row entries))
    | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
        H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp content) ~theme ~lang
          ~filter_query:rt.filter_query rt.addon_package_catalog

let draw_detail ~(model : Model.t) ~cache ~rect ~theme ~bp grid =
  let rt = model.runtime and lang = model.lang in
  let title = match rt.addon_view with
    | History -> say lang "실행 기록" "Run details"
    | Logs _ -> say lang "Add-on 로그" "Add-on logs"
    | Catalog -> say lang "설치 전 미리보기" "Installation preview"
    | Installations | Browser -> say lang "등록과 해제" "Install and remove"
  in
  let hotkey = match rt.addon_view with
    | Logs _ -> say lang "[r] 다시 읽기 · [Esc] 돌아가기" "[r] Refresh · [Esc] Back"
    | Installations | Catalog | History | Browser -> say lang "[Tab] 이동 · [↑↓] 스크롤" "[Tab] Focus · [↑↓] Scroll"
  in
  let content = Card.draw ~cache grid ~rect ~theme
    (H.card_spec ~focused:(Pane_focus.detail_pane_focused ~detail_index:1 model) ~hotkey title)
    |> H.pad_content ~bp
  in
  if not (Rect.is_empty content) then begin
    let lines = Runtime_addon_detail.lines ~width:content.w model in
    let skip = Int.min rt.detail_scroll_offset (Detail_text.rows_max_scroll content (List.length lines)) in
    let draw i (row : Detail_text.styled_line) =
      let style = match row.tone with
        | Line_section | Line_accent -> H.accent_style ~theme ~attrs:Attr.bold ()
        | Line_error -> H.status_style ~theme Theme.Status_critical
        | Line_warn -> H.status_style ~theme Theme.Status_attention
        | Line_ok -> H.status_style ~theme Theme.Status_ok
        | Line_plain | Line_selected -> H.text_style ~theme ()
      in
      ignore (H.put_clipped ~grid ~clip:content ~x:content.x ~y:(content.y + i)
        ~max_w:content.w ~style row.text)
    in
    if lines = [] then H.draw_empty_notice ~grid ~rect:content ~theme
      (say lang "목록에서 항목을 고르세요" "Select an item in the list")
    else List.drop skip lines |> List.take content.h |> List.iteri draw
  end

let draw_bar ~(model : Model.t) ~rect ~theme grid =
  let rt = model.runtime and lang = model.lang in
  let label = match Observed.to_option rt.lane_addons with
    | Some snap when snap.configuration_complete ->
        Printf.sprintf "%s %d" (say lang "설치" "Installed") (List.length snap.declarations)
    | Some _ -> say lang "설치 · 일부 미확인" "Installed · incomplete"
    | None -> say lang "설치" "Installed"
  in
  let tab view label = { H.label; active = rt.addon_view = view; tone = None; glyph = None } in
  let tabs =
    [ tab Runtime_state.Installations label;
      tab Catalog (say lang "[p] 패키지" "[p] Packages");
      tab History (say lang "[H] 지난 실행" "[H] History") ]
    @ (if Rbac.is_allowed model.auth_session Rbac.Admin_only
          && rt.addon_view <> Browser && Option.is_some (Runtime_addon_rows.log_target rt) then
         let active = match rt.addon_view with
           | Logs _ -> true | Installations | Catalog | History | Browser -> false in
         [ { H.label = say lang "[L] 로그" "[L] Logs"; active; tone = None; glyph = None } ]
       else [])
    @ [ tab Browser (say lang "[t] 브라우저" "[t] Browser") ]
  in
  ignore (H.draw_pills ~grid ~rect ~theme tabs)

let render ~(model : Model.t) ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~bp grid =
  let rt = model.runtime in
  let panes = Runtime_panes.addons ~bp rect model in
  draw_bar ~model ~rect:panes.bar ~theme grid;
  if rt.addon_view = Catalog then draw_catalog ~model ~cache ~rect:panes.list ~theme ~bp grid
  else draw_inventory ~model ~cache ~rect:panes.list ~theme ~bp grid;
  if rt.addon_view = Browser then
    let clients = Runtime_browser_store.filtered_browser_clients rt in
    let tabs = Runtime_browser_store.filtered_browser_tabs rt in
    let browser_issues = match Observed.to_option rt.browser_lane with
      | Some bl -> bl.issues | None -> [] in
    Runtime_browser_view.draw ~model ~cache ~clients ~tabs ~browser_issues
      ~rect:panes.detail ~theme ~bp grid
  else draw_detail ~model ~cache ~rect:panes.detail ~theme ~bp grid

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
