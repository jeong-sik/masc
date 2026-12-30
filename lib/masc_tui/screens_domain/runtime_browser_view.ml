open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let draw ~(model : Model.t) ~cache
    ~(clients : Wire_browser_lane.browser_client_row list)
    ~(tabs : Wire_browser_lane.browser_tab_row list)
    ~(browser_issues : Wire_browser_lane.browser_inventory_issue list) ~rect:(right_rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt = model.runtime in
  let right_focus_tag =
    let base =
      match rt.browser_right_focus with
      | `Clients -> Say.resolve lang (Say.make ~ko:"클라이언트 포커스" ~en:"Clients focus")
      | `Tabs -> Say.resolve lang (Say.make ~ko:"탭 포커스" ~en:"Tabs focus")
    in
    let current target = Runtime_browser_store.target_is_current target rt in
    let candidates =
      (match rt.browser_last_receipt with
       | Observed.Value { observed_at; data; _ } ->
           (match data with
            | Command_completed -> [observed_at, "command:ok"]
            | Interaction_completed page ->
                if current page then [observed_at, Printf.sprintf "op:#%d ok" page.target_tab]
                else []
            | Operation_failed reason ->
                [observed_at, "op:err " ^ H.redact_secrets_in_text reason]
            | Operation_deferred -> [observed_at, "op:deferred"])
       | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ -> [])
      @ (match rt.browser_scene with
         | Observed.Value { observed_at; data = sc; _ } when current sc.target ->
             [observed_at, Printf.sprintf "scene:#%d (%d nodes%s)" sc.target.target_tab
                (List.length sc.nodes) (if sc.truncated then ", partial" else "")]
         | Observed.Value _ | Observed.Loading _ | Observed.Absent
         | Observed.Unreported | Observed.Failed _ -> [])
      @
      match rt.browser_screenshot with
      | Observed.Value { observed_at; data = sh; _ } when current sh.target ->
          [observed_at, Printf.sprintf "shot:#%d (%dB)" sh.target.target_tab sh.image_bytes]
      | Observed.Value _ | Observed.Loading _ | Observed.Absent
      | Observed.Unreported | Observed.Failed _ -> []
    in
    let op_note =
      List.fold_left
        (fun acc (ts, txt) ->
          match acc with
          | None -> Some (ts, txt)
          | Some (best_ts, _) ->
              if Clock.Mono.compare ts best_ts > 0 then Some (ts, txt) else acc)
        None candidates
      |> Option.map snd
    in
    match op_note with
    | Some n -> Printf.sprintf "%s · %s" base n
    | None -> base
  in
  let right_inner =
    Card.draw ~cache grid ~rect:right_rect ~theme
      (H.card_spec ~focused:(Pane_focus.pane_focused model 1)
         ~subtitle:right_focus_tag
         ~badge:
           (H.make_badge ~glyph:Glyph.Live_idle ~tone:Theme.Status_historical
              (Say.resolve lang (Say.make ~ko:"스냅샷 · [r]" ~en:"SNAPSHOT · [r]")))
         ~hotkey:
           (Say.resolve lang
              (Say.make
                 ~ko:"[t] 탭 조회 · [Space] 전환 · [c] 조작 · [O] 씬 · [W] 캡처 · [o] 열기"
                 ~en:"[t] Read tabs · [Space] Switch · [c] Act · [O] Scene · [W] Shot · [o] Open"))
         (Say.resolve lang
            (Say.make ~ko:"작업공간 브라우저 · 탭"
               ~en:"Workspace Browser Clients & Tabs")))
  in
  if not (Rect.is_empty right_inner) then begin
    let {
      Runtime_panes.clients = clients_rect;
      issues = issues_rect;
      heading;
      tabs = tabs_body;
    } =
      Runtime_panes.browser right_inner rt
    in
    (* Top: Clients table *)
    (match rt.browser_lane with
     | Observed.Value _ when clients <> [] ->
         let rows =
           List.map
             (fun (cl : Wire_browser_lane.browser_client_row) ->
               let name_s =
                 match cl.space with
                 | Some sp ->
                     Printf.sprintf "%s (%s)" sp.space_name
                       (H.short_hash ~len:8 cl.client_id)
                 | None -> H.short_hash ~len:14 cl.client_id
               in
               let ver_s =
                 if String.equal cl.version "" then cl.browser
                 else Printf.sprintf "%s %s" cl.browser cl.version
               in
               let pres_txt, pres_tone =
                 match cl.presence_state, cl.ownership with
                 | Some "present", Some own ->
                     (Printf.sprintf "present/%s" own, Theme.Status_ok)
                 | Some "present", None -> ("present", Theme.Status_ok)
                 | Some "missing", _ -> ("missing", Theme.Status_critical)
                 | Some st, Some own ->
                     (Printf.sprintf "%s/%s" st own, Theme.Status_attention)
                 | Some st, None -> (st, Theme.Status_attention)
                 | None, Some own -> (own, Theme.Status_active)
                 | None, None -> ("live", Theme.Status_active)
               in
               let act_s =
                 match cl.interactions with
                 | act :: _ ->
                     let who = Option.value ~default:"agent" act.actor in
                     Printf.sprintf "%s·%s (%s)" who act.action act.phase
                 | [] -> (
                     match cl.last_activities with
                     | last :: _ ->
                         let who = Option.value ~default:"agent" last.work.actor in
                         Printf.sprintf "%s·%s [%s]" who last.work.action
                           last.outcome
                     | [] -> "idle")
               in
               {
                 Table.id = cl.client_id;
                 cells =
                   [
                     ("client", Table.text_cell name_s);
                     ( "browser"
                     , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                         ver_s );
                     ( "presence"
                     , Table.Badge
                         { glyph = None; text = pres_txt; tone = pres_tone } );
                     ("activity", Table.text_cell act_s);
                   ];
               })
             clients
         in
         let sel =
           Text_util.clamp_index (List.length clients) rt.browser_client_selected_index
         in
         let clients_focused =
           Pane_focus.pane_focused model 1
           && match rt.browser_right_focus with `Clients -> true | `Tabs -> false
         in
         ignore
           (Table.draw grid ~rect:clients_rect ~theme ~caps:H.default_caps ~lang
              ~col_gap:(Layout.table_col_gap bp)
              ~scroll:rt.browser_client_scroll_offset ~selected:sel
              ~focused:clients_focused
              ~columns:Runtime_table_columns.browser_clients rows)
     | Observed.Value _ ->
         H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp clients_rect) ~theme
           (Say.resolve lang
              (Say.make ~ko:"연결된 브라우저 클라이언트 없음"
                 ~en:"No connected browser clients"))
     | ( Observed.Loading _
       | Observed.Absent
       | Observed.Unreported
       | Observed.Failed _ ) as obs ->
         H.draw_observed_placeholder ~grid
           ~rect:(H.pad_content ~bp clients_rect) ~theme ~lang obs);
    (* Optional inventoryIssues warning rails *)
    if issues_rect.h > 0 then begin
      let pad_r = H.pad_content ~bp issues_rect in
      let iy = ref pad_r.y and ibot = Rect.bottom pad_r in
      List.iter
        (fun (iss : Wire_browser_lane.browser_inventory_issue) ->
          if !iy < ibot then begin
            Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:pad_r.x
              ~y:!iy ~h:1 ~theme;
            ignore
              (H.put_clipped ~grid ~clip:pad_r ~x:(pad_r.x + 2) ~y:!iy
                 ~max_w:(Int.max 0 (pad_r.w - 2))
                 ~style:(H.status_style ~theme Theme.Status_attention)
                 (Printf.sprintf "%s [%s] %s"
                    (Glyph.to_utf8 Glyph.Warning_triangle)
                    iss.kind iss.message));
            incr iy
          end)
        (List.take issues_rect.h browser_issues)
    end;
    (* Bottom: Per-Tab Listing for selected client *)
    if not (Rect.is_empty tabs_body) then begin
      let pad_x = H.pad_x ~bp heading in
      let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
      let selected = Runtime_browser_store.selected_browser_client rt in
      let listing =
        match selected with
        | Some cl -> Runtime_browser_store.browser_tabs_for ~client_id:cl.client_id rt
        | None -> Observed.absent
      in
      let title = say ~ko:"열린 탭" ~en:"Open Tabs" in
      let heading_text =
        match Observed.to_option listing with
        | None | Some (Wire_browser_lane.Tabs_refused _ | Tabs_deferred) -> title
        | Some (Tabs_read { tabs = fetched; coverage; _ }) ->
            let shown = List.length tabs and total = List.length fetched in
            let count =
              if shown = total then string_of_int total
              else Printf.sprintf "%d/%d" shown total
            in
            (match coverage with
             | All_tabs -> Printf.sprintf "%s (%s)" title count
             | Partial_tabs n ->
                 let partial = say ~ko:"부분 조회" ~en:"Partial" in
                 let unread =
                   if n = 0 then ""
                   else Printf.sprintf " · %s %d" (say ~ko:"미확인" ~en:"Unread") n
                 in
                 Printf.sprintf "%s (%s)%s" partial count unread)
      in
      let label =
        match selected with
        | Some cl -> Printf.sprintf "%s · %s" heading_text (H.short_hash ~len:10 cl.client_id)
        | None -> title
      in
      H.draw_divider ~grid ~rect:heading ~y:heading.y ~theme ~pad_x ~label ();
      let notice text =
        H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp tabs_body) ~theme text
      in
      match selected with
      | None ->
          notice (say ~ko:"브라우저 클라이언트를 선택하면 탭이 표시됩니다"
                    ~en:"Select a browser client to inspect open tabs")
      | Some _ -> (
          match listing with
          | Observed.Value { data = resp; _ } -> (
              match resp with
              | Tabs_refused reason ->
                  let detail = match reason with
                    | Some err -> H.redact_secrets_in_text err
                    | None -> say ~ko:"탭 조회 거절" ~en:"Tab read refused"
                  in
                  notice (Glyph.to_utf8 Glyph.Warning_triangle ^ " " ^ detail)
              | Tabs_deferred ->
                  notice (say ~ko:"탭 조회 보류 · [t] 새로고침"
                            ~en:"Tab read deferred · [t] refresh")
              | Tabs_read { tabs = []; coverage; _ } ->
                  (match coverage with
                   | Partial_tabs _ ->
                       notice (say ~ko:"탭 정보를 읽지 못함 · [t] 새로고침"
                                 ~en:"Could not read the tabs · [t] refresh")
                   | All_tabs ->
                       notice (say ~ko:"열린 탭 없음 · [t] 새로고침"
                                 ~en:"No open tabs · [t] refresh"))
              | Tabs_read _ when List.is_empty tabs ->
                  notice (say ~ko:"조회한 탭 중 필터와 일치하는 탭 없음"
                            ~en:"No matching tabs in the results")
              | Tabs_read _ ->
                  let rows =
                    List.map
                      (fun (tb : Wire_browser_lane.browser_tab_row) ->
                        let act_cell =
                          if tb.active then
                            Table.text_cell ~fg:(Color.of_rgb theme.status_ok)
                              ~attrs:Attr.bold
                              (Glyph.to_utf8 Glyph.Live_healthy)
                          else
                            Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                              (Glyph.to_utf8 Glyph.Live_idle)
                        in
                        let orig_lbl, orig_tone =
                          match tb.opened_by with
                          | Some Wire_browser_lane.Tab_origin_agent ->
                              ("agent", Theme.Status_ai)
                          | Some Wire_browser_lane.Tab_origin_unknown ->
                              ("user", Theme.Status_historical)
                          | None -> ("—", Theme.Status_historical)
                        in
                        let title_s =
                          let base =
                            if String.equal (String.trim tb.title) "" then
                              Option.value ~default:"(untitled)" tb.label
                            else tb.title
                          in
                          if tb.dialog_present then
                            let dk =
                              Option.value ~default:"dialog" tb.dialog_kind
                            in
                            Printf.sprintf "[%s] %s" dk base
                          else base
                        in
                        {
                          Table.id = string_of_int tb.id;
                          cells =
                            [
                              ("id", Table.text_cell (Printf.sprintf "#%d" tb.id));
                              ("act", act_cell);
                              ( "origin"
                              , Table.Badge
                                  {
                                    glyph = None;
                                    text = orig_lbl;
                                    tone = orig_tone;
                                  } );
                              ("title", Table.text_cell (H.sanitize_single_line title_s));
                              ( "url"
                              , Table.text_cell
                                  ~fg:(Color.of_rgb theme.accent)
                                  (H.sanitize_single_line tb.url) );
                            ];
                        })
                      tabs
                  in
                  let sel =
                    Text_util.clamp_index (List.length tabs) rt.browser_tab_selected_index
                  in
                  let tabs_focused =
                    Pane_focus.pane_focused model 1
                    && match rt.browser_right_focus with
                       | `Tabs -> true
                       | `Clients -> false
                  in
                  ignore
                    (Table.draw grid ~rect:tabs_body ~theme ~caps:H.default_caps
                       ~lang ~col_gap:(Layout.table_col_gap bp)
                       ~scroll:rt.browser_tab_scroll_offset ~selected:sel
                       ~focused:tabs_focused
                       ~columns:Runtime_table_columns.browser_tabs rows))
          | Observed.Absent | Observed.Unreported ->
              H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp tabs_body)
                ~theme
                (Say.resolve lang
                   (Say.make ~ko:"[t] 키로 이 클라이언트의 열린 탭 조회"
                      ~en:"Press [t] to fetch open tabs for this client"))
          | (Observed.Loading _ | Observed.Failed _) as obs ->
              H.draw_observed_placeholder ~grid
                ~rect:(H.pad_content ~bp tabs_body) ~theme ~lang obs)
    end
  end
