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
    let sel_tab_id =
      Option.map (fun (tb : Wire_browser_lane.browser_tab_row) -> tb.id)
        (Runtime_browser_store.selected_browser_tab rt)
    in
    let tab_matches tid =
      match sel_tab_id with
      | Some cur -> Int.equal cur tid
      | None -> true
    in
    let candidates =
      (match rt.browser_last_receipt with
      | Observed.Value { observed_at; data = r; _ } ->
          let tag = if r.ok then "ok" else "err" in
          [ (observed_at, Printf.sprintf "op:%s %s" tag (H.redact_secrets_in_text r.summary)) ]
      | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ -> [])
      @ (match rt.browser_scene with
        | Observed.Value { observed_at; data = tid, sc; _ } when tab_matches tid ->
            [ (observed_at, Printf.sprintf "scene:#%d (%d nodes)" tid (List.length sc.nodes)) ]
        | Observed.Value _ | Observed.Loading _ | Observed.Absent
        | Observed.Unreported | Observed.Failed _ ->
            [])
      @
      match rt.browser_screenshot with
      | Observed.Value { observed_at; data = tid, sh; _ } when tab_matches tid ->
          [ (observed_at, Printf.sprintf "shot:#%d (%dB)" tid sh.base64_bytes) ]
      | Observed.Value _ | Observed.Loading _ | Observed.Absent
      | Observed.Unreported | Observed.Failed _ ->
          []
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
                 ~ko:"[Space] 전환 · [c] 조작 · [O] 씬 · [W] 캡처 · [o] 열기"
                 ~en:"[Space] Switch · [c] Act · [O] Scene · [W] Shot · [o] Open"))
         (Say.resolve lang
            (Say.make ~ko:"브라우저 레인 클라이언트 · 탭"
               ~en:"Browser Clients & Open Tabs")))
  in
  if not (Rect.is_empty right_inner) then begin
    let issues_h =
      if browser_issues <> [] && right_inner.h >= 12 then
        Int.min 3 (List.length browser_issues)
      else 0
    in
    let main_h = Int.max 0 (right_inner.h - issues_h) in
    let clients_h =
      if main_h <= 0 then 0 else Int.min main_h (Int.max 4 ((main_h * 45) / 100))
    in
    let tabs_h = Int.max 0 (main_h - clients_h) in
    let clients_rect =
      Rect.make ~x:right_inner.x ~y:right_inner.y ~w:right_inner.w ~h:clients_h
    in
    let issues_rect =
      Rect.make ~x:right_inner.x ~y:(right_inner.y + clients_h) ~w:right_inner.w
        ~h:issues_h
    in
    let tabs_rect =
      Rect.make ~x:right_inner.x ~y:(right_inner.y + clients_h + issues_h)
        ~w:right_inner.w ~h:tabs_h
    in
    (* Top: Clients table *)
    (match rt.browser_lane with
     | Observed.Value _ when clients <> [] ->
         let columns : Table.column list =
           [
             {
               id = "client";
               header = Say.make ~ko:"스페이스/클라이언트" ~en:"Space/Client";
               priority = 0;
               min_width = 14;
               max_width = None;
               weight = 3;
               align = Table.Left;
             };
             {
               id = "browser";
               header = Say.make ~ko:"브라우저" ~en:"Browser/Ver";
               priority = 1;
               min_width = 10;
               max_width = Some 18;
               weight = 2;
               align = Table.Left;
             };
             {
               id = "presence";
               header = Say.make ~ko:"존재/소유" ~en:"Pres/Owner";
               priority = 1;
               min_width = 10;
               max_width = Some 16;
               weight = 1;
               align = Table.Left;
             };
             {
               id = "activity";
               header = Say.make ~ko:"활성 작업" ~en:"Active Actor·Action";
               priority = 2;
               min_width = 12;
               max_width = None;
               weight = 2;
               align = Table.Left;
             };
           ]
         in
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
              ~focused:clients_focused ~columns rows)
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
    if issues_h > 0 then begin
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
        (List.take issues_h browser_issues)
    end;
    (* Bottom: Per-Tab Listing for selected client *)
    if tabs_h >= 2 then begin
      let pad_x = H.pad_x ~bp tabs_rect in
      let sel_cl_label =
        match Runtime_browser_store.selected_browser_client rt with
        | Some cl ->
            Printf.sprintf "%s (%d) · %s"
              (Say.resolve lang (Say.make ~ko:"열린 탭" ~en:"Open Tabs"))
              (List.length tabs)
              (H.short_hash ~len:10 cl.client_id)
        | None -> Say.resolve lang (Say.make ~ko:"열린 탭" ~en:"Open Tabs")
      in
      H.draw_divider ~grid ~rect:tabs_rect ~y:tabs_rect.y ~theme ~pad_x
        ~label:sel_cl_label ();
      let tabs_body =
        Rect.make ~x:tabs_rect.x ~y:(tabs_rect.y + 1) ~w:tabs_rect.w
          ~h:(Int.max 0 (tabs_rect.h - 1))
      in
      match Runtime_browser_store.selected_browser_client rt with
      | None ->
          H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp tabs_body) ~theme
            (Say.resolve lang
               (Say.make ~ko:"브라우저 클라이언트를 선택하면 탭이 표시됩니다"
                  ~en:"Select a browser client to inspect open tabs"))
      | Some cl -> (
          match Runtime_browser_store.browser_tabs_for ~client_id:cl.client_id rt with
          | Observed.Value { data = resp; _ } -> (
              match resp.error with
              | Some err ->
                  H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp tabs_body)
                    ~theme
                    (Printf.sprintf "%s %s"
                       (Glyph.to_utf8 Glyph.Warning_triangle) err)
              | None when tabs = [] ->
                  H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp tabs_body)
                    ~theme
                    (Say.resolve lang
                       (Say.make ~ko:"열린 탭 없음 · [t] 새로고침"
                          ~en:"No open tabs · [t] refresh"))
              | None ->
                  let columns : Table.column list =
                    [
                      {
                        id = "id";
                        header = Say.literal "#ID";
                        priority = 1;
                        min_width = 4;
                        max_width = Some 6;
                        weight = 1;
                        align = Table.Right;
                      };
                      {
                        id = "act";
                        header = Say.literal "●";
                        priority = 1;
                        min_width = 2;
                        max_width = Some 3;
                        weight = 1;
                        align = Table.Center;
                      };
                      {
                        id = "origin";
                        header = Say.make ~ko:"출처" ~en:"Origin";
                        priority = 2;
                        min_width = 5;
                        max_width = Some 8;
                        weight = 1;
                        align = Table.Left;
                      };
                      {
                        id = "title";
                        header = Say.make ~ko:"제목" ~en:"Title";
                        priority = 0;
                        min_width = 14;
                        max_width = None;
                        weight = 3;
                        align = Table.Left;
                      };
                      {
                        id = "url";
                        header = Say.literal "URL";
                        priority = 0;
                        min_width = 14;
                        max_width = None;
                        weight = 2;
                        align = Table.Left;
                      };
                    ]
                  in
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
                       ~focused:tabs_focused ~columns rows))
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
