open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let render_catalog_tree ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp ~(model : Model.t) =
  let lang = model.lang in
  let rt = model.runtime in
  let catalog = Runtime_tools_store.tool_catalog rt in
  let dash_opt = Observed.to_option (Tool_dashboard.catalog rt.tools_dashboard) in
  let sub_s =
    match dash_opt with
    | Some d ->
        Printf.sprintf "%d reg · %d called · %d total" d.registered_count
          d.distinct_tools_called d.total_calls
    | None -> Printf.sprintf "%d tools" catalog.count
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~focused:(Pane_focus.body_has_focus model) ~subtitle:sub_s
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[Enter] 도구 상세 · [/] 필터"
                 ~en:"[Enter] Tool Dive · [/] Filter"))
         (Say.resolve lang
            (Say.make ~ko:"도구 카탈로그 트리 (도메인 → 패밀리 → 도구)"
               ~en:"Tools Catalog Tree (Domain → Family → Tool)")))
  in
  if not (Rect.is_empty inner) then begin
    if catalog.count = 0 then
      H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp inner) ~theme
        ~lang ~filter_query:rt.filter_query (Tool_dashboard.catalog rt.tools_dashboard)
    else
      let columns : Table.column list =
        [
          {
            id = "tool";
            header = Say.make ~ko:"도구" ~en:"Tool";
            priority = 0;
            min_width = 18;
            max_width = None;
            weight = 4;
            align = Table.Left;
          };
          {
            id = "calls";
            header = Say.make ~ko:"호출" ~en:"Calls";
            priority = 0;
            min_width = 6;
            max_width = Some 9;
            weight = 1;
            align = Table.Right;
          };
          {
            id = "fail";
            header = Say.literal "Fail%";
            priority = 1;
            min_width = 6;
            max_width = Some 8;
            weight = 1;
            align = Table.Right;
          };
          {
            id = "p95";
            header = Say.literal "P95";
            priority = 1;
            min_width = 7;
            max_width = Some 10;
            weight = 1;
            align = Table.Right;
          };
          {
            id = "direct";
            header = Say.make ~ko:"직접" ~en:"Direct";
            priority = 2;
            min_width = 6;
            max_width = Some 7;
            weight = 1;
            align = Table.Center;
          };
          {
            id = "perm";
            header = Say.make ~ko:"권한" ~en:"Permission";
            priority = 2;
            min_width = 10;
            max_width = Some 16;
            weight = 2;
            align = Table.Left;
          };
          {
            id = "vis";
            header = Say.make ~ko:"목록 노출" ~en:"Catalog visibility";
            priority = 2;
            min_width = 7;
            max_width = Some 18;
            weight = 1;
            align = Table.Center;
          };
          {
            id = "surf";
            header = Say.make ~ko:"표면" ~en:"Surfaces";
            priority = 1;
            min_width = 10;
            max_width = Some 22;
            weight = 2;
            align = Table.Left;
          };
        ]
      in
      let unreported_cell =
        Table.text_cell ~fg:(Color.of_rgb theme.text_muted) "—"
      in
      let unreadable_cell =
        Table.Badge
          {
            glyph = Some Glyph.Warning_triangle;
            text = "ERR";
            tone = Theme.Status_critical;
          }
      in
      let selected = Option.map (fun (s : Runtime_tools_store.tool_selection) -> s.item_row)
          catalog.selected in
      let rows_acc = ref [] in
      let push row = rows_acc := row :: !rows_acc in
      let unassigned = Say.resolve lang (Say.make ~ko:"미분류" ~en:"Unassigned") in
      List.iter
        (fun (dg : Runtime_tools_store.tool_domain_group) ->
          push
            {
              Table.id = "dom:" ^ dg.domain;
              cells =
                [
                  ( "tool"
                  , Table.text_cell ~fg:(Color.of_rgb theme.accent)
                      ~attrs:Attr.bold
                      (Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Expand_open)
                         (String.uppercase_ascii dg.domain)) );
                  ( "calls"
                  , match dg.total_calls with
                    | Runtime_tools_store.Unreported_calls -> unreported_cell
                    | Observed_calls n -> Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                        (Int.to_string n)
                    | Partial_calls n -> Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                        (Printf.sprintf "≥%d" n) );
                ];
            };
          let show_families = List.length dg.families > 1 in
          List.iter
            (fun (fg : Runtime_tools_store.tool_family_group) ->
              if show_families then
                push
                  {
                    Table.id = "fam:" ^ dg.domain ^ ":"
                               ^ Option.value fg.family ~default:"";
                    cells =
                      [
                        ( "tool"
                        , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                            ~attrs:Attr.bold
                            (Printf.sprintf "  %s %s (%d)"
                               (Glyph.to_utf8 Glyph.Tree_tee) (Option.value fg.family ~default:unassigned)
                               (List.length fg.tools)) );
                      ];
                  };
              List.iter
                (fun (t : Wire_tool_catalog.tool_catalog_entry) ->
                  let calls_s =
                    Format_val.format_observed Format_val.Count
                      (Observed.map float_of_int (Wire_tool_catalog.tool_calls t))
                      ~lang
                  in
                  let rate = Wire_tool_catalog.tool_failure_percent t in
                  let fail_fg =
                    match Observed.to_option rate with
                    | Some f when f > 0.0 -> Some (Color.of_rgb theme.status_attention)
                    | Some _ | None -> Some (Color.of_rgb theme.text_muted)
                  in
                  let p95_s =
                    Format_val.format_observed Format_val.Milliseconds
                      (Wire_tool_catalog.tool_p95 t) ~lang
                  in
                  let direct_cell =
                    match t.direct_call_allowed with
                    | Some true ->
                        Table.Badge
                          { glyph = None; text = "yes"; tone = Theme.Status_ok }
                    | Some false ->
                        Table.Badge
                          { glyph = None; text = "no"; tone = Theme.Status_historical }
                    | None ->
                        Table.text_cell ~fg:(Color.of_rgb theme.text_muted) "—"
                  in
                  let perm_cell =
                    match t.required_permission with
                    | Wire_tool_catalog.Field_reported permission ->
                        Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                          (Masc_domain.permission_to_string permission)
                    | Wire_tool_catalog.Field_not_reported -> unreported_cell
                    | Wire_tool_catalog.Field_unreadable _ -> unreadable_cell
                  in
                  (* Hidden tools stay in place; the badge takes the tone of
                     Direct's "no". *)
                  let vis_cell =
                    match t.visibility with
                    | Wire_tool_catalog.Field_reported
                        (Wire_tool_catalog.Visibility_hidden as visibility) ->
                        Table.Badge
                          {
                            glyph = None;
                            text = Wire_tool_catalog.tool_visibility_to_wire visibility;
                            tone = Theme.Status_historical;
                          }
                    | Wire_tool_catalog.Field_reported
                        (Wire_tool_catalog.Visibility_default as visibility) ->
                        Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          (Wire_tool_catalog.tool_visibility_to_wire visibility)
                    | Wire_tool_catalog.Field_not_reported -> unreported_cell
                    | Wire_tool_catalog.Field_unreadable _ -> unreadable_cell
                  in
                  let surf_s =
                    if t.surfaces = [] then "—"
                    else String.concat "," (List.take 3 t.surfaces)
                  in
                  push
                    {
                      Table.id = "tool:" ^ t.name;
                      cells =
                        [
                          ("tool", Table.text_cell ("    " ^ t.name));
                          ("calls", Table.text_cell calls_s);
                          ( "fail"
                          , Table.text_cell ?fg:fail_fg
                              (Format_val.format_observed Format_val.Percent
                                 rate ~lang) );
                          ("p95", Table.text_cell p95_s);
                          ("direct", direct_cell);
                          ("perm", perm_cell);
                          ("vis", vis_cell);
                          ( "surf"
                          , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                              surf_s );
                        ];
                    })
                fg.tools)
            dg.families)
        catalog.groups;
      let rows = List.rev !rows_acc in
      ignore
        (Table.draw grid ~rect:inner ~theme ~caps:H.default_caps ~lang
           ~col_gap:(Layout.table_col_gap bp)
           ~scroll:rt.tools_catalog_scroll_offset ?selected
           ~focused:(Pane_focus.body_has_focus model) ~columns rows)
  end

let render_keeper_skills ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp ~(model : Model.t) =
  let lang = model.lang in
  let rt = model.runtime in
  let sel_keeper = Model.tools_surface_keeper model in
  let left_rect, right_rect =
    if Model.is_zoomed_active model then
      (Rect.empty, rect)
    else
      let left_ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:0.52 model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.50 bp rect
  in
  let k_sub =
    match sel_keeper with Some k -> "@" ^ k | None -> "—"
  in
  let left_inner =
    Card.draw ~cache grid ~rect:left_rect ~theme
      (H.card_spec ~focused:(Pane_focus.pane_focused model 0) ~subtitle:k_sub
         ~hotkey:(Say.resolve lang (Say.make ~ko:"[↑↓] 스크롤" ~en:"[↑↓] Scroll"))
         (Say.resolve lang
            (Say.make ~ko:"Keeper 유효 도구 표면" ~en:"Effective Keeper Surface")))
  in
  let lc = H.pad_content ~bp left_inner in
  if not (Rect.is_empty lc) then begin
    let y = ref lc.y and bot = Rect.bottom lc in
    match sel_keeper with
    | None ->
             H.draw_empty_notice ~grid ~rect:lc ~theme
               (Say.resolve lang
                  (Say.make ~ko:"< / > Keeper를 선택하면 유효 도구 표면이 조회됩니다"
                     ~en:"Use < / > to select a keeper for effective tool surface"))
    | Some keeper ->
        let surface = Tool_dashboard.surface ~keeper rt.tools_dashboard in
        (match Observed.to_option surface with
         | None -> H.draw_observed_placeholder ~grid ~rect:lc ~theme ~lang surface
         | Some (Wire_tool_catalog.Keeper_surface_unavailable { keeper_name; reason; detail }) ->
             Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:lc.x ~y:!y
               ~h:(Int.min 2 (bot - !y)) ~theme;
             ignore
               (H.put_clipped ~grid ~clip:lc ~x:(lc.x + 2) ~y:!y
                  ~max_w:(Int.max 0 (lc.w - 2))
                  ~style:(H.status_style ~theme ~attrs:Attr.bold Theme.Status_attention)
                  (Printf.sprintf "@%s unavailable: %s" keeper_name reason));
             incr y;
             if !y < bot then
               ignore
                 (H.put_clipped ~grid ~clip:lc ~x:(lc.x + 2) ~y:!y
                    ~max_w:(Int.max 0 (lc.w - 2))
                    ~style:(H.whisper_style ~theme ()) detail)
         | Some
             (Wire_tool_catalog.Keeper_surface_available
                {
                  keeper_name;
                  runtime_id;
                  tool_delivery;
                  tool_surface_bytes;
                  skill_tool_surface_bytes;
                  skill_discovery_bytes;
                  skill_body_bytes;
                  tool_surface_sha256;
                  tools;
                  skills_left_out;
                  lane_addon_conflicts;
                }) ->
             let put_kv k v =
               if !y < bot then begin
                 H.put_kv ~grid ~clip:lc ~x:lc.x ~y:!y ~max_w:lc.w ~theme
                   ~key_w:12 ~key:k v;
                 incr y
               end
             in
             put_kv "Keeper" (Printf.sprintf "@%s · %s" keeper_name runtime_id);
             put_kv "Delivery"
               (Printf.sprintf "%s · sha %s" tool_delivery
                  (match tool_surface_sha256 with
                   | Some s -> H.short_hash ~len:10 s
                   | None -> "—"));
             put_kv "Budgets"
               (Printf.sprintf "tools %s · sk_tools %s · disc %s · body %s"
                  (Format_val.format_value Format_val.Bytes (float_of_int tool_surface_bytes))
                  (Format_val.format_value Format_val.Bytes (float_of_int skill_tool_surface_bytes))
                  (Format_val.format_value Format_val.Bytes (float_of_int skill_discovery_bytes))
                  (Format_val.format_value Format_val.Bytes (float_of_int skill_body_bytes)));
             if skills_left_out <> [] && !y < bot then begin
               Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:lc.x
                 ~y:!y ~h:1 ~theme;
               ignore
                 (H.put_clipped ~grid ~clip:lc ~x:(lc.x + 2) ~y:!y
                    ~max_w:(Int.max 0 (lc.w - 2))
                    ~style:(H.status_style ~theme Theme.Status_attention)
                    ("Left out: " ^ String.concat ", " skills_left_out));
               incr y
             end;
             if lane_addon_conflicts <> [] && !y < bot then begin
               Card.draw_left_rail ~tone:Theme.Status_critical grid ~x:lc.x ~y:!y
                 ~h:1 ~theme;
               ignore
                 (H.put_clipped ~grid ~clip:lc ~x:(lc.x + 2) ~y:!y
                    ~max_w:(Int.max 0 (lc.w - 2))
                    ~style:(H.status_style ~theme Theme.Status_critical)
                    ("Conflicts: " ^ String.concat ", " lane_addon_conflicts));
               incr y
             end;
             if lc.h >= 8 && !y < bot then incr y;
             if !y < bot then begin
               H.draw_divider ~grid ~rect:lc ~y:!y ~theme
                 ~label:(Printf.sprintf "Effective Tools (%d)" (List.length tools))
                 ();
               incr y
             end;
             let skip =
               Int.min
                 (Int.max 0 (List.length tools - Int.max 1 (bot - !y)))
                 (Int.max 0 rt.scroll_offset)
             in
             let tx = if lc.w >= 28 then lc.x + 2 else lc.x in
             List.iter
               (fun (et : Wire_tool_catalog.effective_keeper_tool_entry) ->
                 if !y < bot then begin
                   H.put_left_right ~grid ~clip:lc ~x:tx
                     ~right_x:(Rect.right lc) ~y:!y ~min_left:8
                     ~left_style:(H.text_style ~theme ())
                     ~right_style:(H.whisper_style ~theme ()) ~left:et.name
                     ~right:et.origin ();
                   incr y
                 end)
               (List.drop skip tools))
  end;
  let skill_hotkey =
    if Rbac.is_allowed model.auth_session Rbac.Admin_only then
      Some
        (Say.resolve lang
           (Say.make
              ~ko:"[Enter] 열람 · [n/e/x] 편집 · [R] 갱신"
              ~en:"[Enter] Read · [n/e/x] Edit · [R] Refresh"))
    else None
  in
  let right_inner =
    Card.draw ~cache grid ~rect:right_rect ~theme
      (H.card_spec ~focused:(Pane_focus.detail_pane_focused ~detail_index:1 model)
         ?hotkey:skill_hotkey
         (Say.resolve lang
            (Say.make ~ko:"스킬 프로파일 · 그림자 · 거절"
               ~en:"Skills Profiles, Shadows & Rejections")))
  in
  let rc = H.pad_content ~bp right_inner in
  if not (Rect.is_empty rc) then begin
    match rt.skills with
    | Observed.Value { data = sk; _ } ->
        let filtered_sf = Runtime_skills_store.filtered_skill_surfaces rt in
        let y = ref rc.y and bot = Rect.bottom rc in
        if !y < bot then begin
          let rev_s =
            match sk.snapshot_revision with Some r -> " · rev " ^ r | None -> ""
          in
          ignore
            (H.put_clipped ~grid ~clip:rc ~x:rc.x ~y:!y ~max_w:rc.w
               ~style:(H.anchor_style ~theme ())
               (Printf.sprintf "State: %s%s · %d skills · %d shadows · %d rejected"
                  sk.state rev_s (List.length filtered_sf)
                  (List.length sk.shadows) (List.length sk.rejections)));
          incr y
        end;
        if sk.rejections <> [] && !y < bot then begin
          Card.draw_left_rail ~tone:Theme.Status_critical grid ~x:rc.x ~y:!y
            ~h:1 ~theme;
          ignore
            (H.put_clipped ~grid ~clip:rc ~x:(rc.x + 2) ~y:!y
               ~max_w:(Int.max 0 (rc.w - 2))
               ~style:(H.status_style ~theme Theme.Status_critical)
               ("Rejected: "
                ^ H.redact_secrets_in_text
                    (String.concat "; " (List.take 3 sk.rejections))));
          incr y
        end;
        if sk.shadows <> [] && !y < bot then begin
          Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:rc.x ~y:!y
            ~h:1 ~theme;
          ignore
            (H.put_clipped ~grid ~clip:rc ~x:(rc.x + 2) ~y:!y
               ~max_w:(Int.max 0 (rc.w - 2))
               ~style:(H.status_style ~theme Theme.Status_attention)
               ("Shadowed: " ^ String.concat ", " (List.take 4 sk.shadows)));
          incr y
        end;
        if rc.h >= 8 && !y < bot then incr y;
        if !y < bot then begin
          H.draw_divider ~grid ~rect:rc ~y:!y ~theme
            ~label:(Say.resolve lang (Say.make ~ko:"스킬 목록" ~en:"Skill Surfaces"))
            ();
          incr y
        end;
        let sel_idx =
          Int.max 0 (Int.min (List.length filtered_sf - 1) rt.skill_selected_index)
        in
        let skip =
          Int.min
            (Int.max 0 (List.length filtered_sf - Int.max 1 (bot - !y)))
            (Int.max 0 rt.skill_scroll_offset)
        in
        let pane1_focused =
          Pane_focus.detail_pane_focused ~detail_index:1 model
        in
        List.iteri
          (fun rel_i (sf : Wire_skills.skill_surface_entry) ->
            let abs_i = skip + rel_i in
            if !y < bot then begin
              let is_sel = Int.equal abs_i sel_idx in
              let kind_tone =
                match sf.kind with
                | Wire_skills.Skill_instruction -> Theme.Status_ok
                | Wire_skills.Skill_unavailable -> Theme.Status_attention
              in
              let prefix =
                if is_sel && pane1_focused then "▸ "
                else if is_sel then "· "
                else "  "
              in
              let tag = Printf.sprintf "%s[%s] " prefix (Wire_skills.skill_surface_kind_label sf.kind) in
              let adv =
                H.put_clipped ~grid ~clip:rc ~x:rc.x ~y:!y ~max_w:17
                  ~style:(H.status_style ~theme ~attrs:Attr.bold kind_tone) tag
              in
              let extra =
                match (sf.error, sf.summary) with
                | Some e, _ -> " · err: " ^ H.redact_secrets_in_text e
                | None, Some s ->
                    " · " ^ H.redact_secrets_in_text (H.sanitize_single_line s)
                | None, None -> ""
              in
              let row_style =
                if is_sel && pane1_focused then
                  H.accent_style ~theme ~attrs:Attr.bold ()
                else H.text_style ~theme ()
              in
              ignore
                (H.put_clipped ~grid ~clip:rc ~x:(rc.x + adv) ~y:!y
                   ~max_w:(Int.max 0 (rc.w - adv))
                   ~style:row_style (sf.reference ^ extra));
              incr y
            end)
          (List.drop skip filtered_sf)
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        H.draw_observed_placeholder ~grid ~rect:rc ~theme ~lang obs
  end

let render ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt = model.runtime in
  let bar_rect, body_rect =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ a; b ] -> (a, b)
    | _ -> (Rect.empty, rect)
  in
  let pills =
    [
      {
        H.label = Say.resolve lang (Say.make ~ko:"사용량 추이" ~en:"Usage Calls");
        active =
          Runtime_state.equal_tools_subview rt.tools_subview
            Runtime_state.Tools_usage_calls;
        tone = Some Theme.Status_active;
        glyph = Some Glyph.Live_healthy;
      };
      {
        H.label = Say.resolve lang (Say.make ~ko:"카탈로그 트리" ~en:"Catalog Tree");
        active =
          Runtime_state.equal_tools_subview rt.tools_subview
            Runtime_state.Tools_catalog_tree;
        tone = Some Theme.Status_ok;
        glyph = None;
      };
      {
        H.label =
          Say.resolve lang
            (Say.make ~ko:"Keeper 표면 · 스킬" ~en:"Keeper Surface & Skills");
        active =
          Runtime_state.equal_tools_subview rt.tools_subview
            Runtime_state.Tools_keeper_skills;
        tone = Some Theme.Status_ai;
        glyph = None;
      };
      {
        H.label =
          Say.resolve lang
            (Say.make ~ko:"품질 · 게이트 · 대기" ~en:"Quality · Gate · Waiting");
        active =
          Runtime_state.equal_tools_subview rt.tools_subview
            Runtime_state.Tools_quality_gate;
        tone = Some Theme.Status_attention;
        glyph = None;
      };
      {
        H.label =
          Say.resolve lang
            (Say.make ~ko:"프롬프트 · 프리셋 · 파라미터"
               ~en:"Prompts · Presets · Params");
        active =
          Runtime_state.equal_tools_subview rt.tools_subview
            Runtime_state.Tools_prompts_presets;
        tone = Some Theme.Status_ai;
        glyph = None;
      };
    ]
  in
  let tools_right_hint =
    match rt.tools_subview with
    | Runtime_state.Tools_usage_calls ->
        Say.make ~ko:"[v] 하위뷰 · [w] 기간 · /exec"
          ~en:"[v] View · [w] Window · /exec"
    | Runtime_state.Tools_catalog_tree ->
        Say.make ~ko:"[v] 하위뷰 · [Enter] 열람 · /exec"
          ~en:"[v] View · [Enter] Inspect · /exec"
    | Runtime_state.Tools_keeper_skills ->
        Say.make ~ko:"[v] 하위뷰 · < / > Keeper · /exec"
          ~en:"[v] View · < / > Keeper · /exec"
    | Runtime_state.Tools_quality_gate ->
        Say.make ~ko:"[v] 하위뷰 · < / > Keeper · [r] 새로고침"
          ~en:"[v] View · < / > Keeper · [r] Refresh"
    | Runtime_state.Tools_prompts_presets ->
        Say.make ~ko:"[v] 하위뷰 · < / > 섹션 · [r] 새로고침"
          ~en:"[v] View · < / > Section · [r] Refresh"
  in
  ignore
    (H.draw_pills ~grid ~rect:bar_rect ~theme
       ~right_hint:(Say.resolve lang tools_right_hint)
       pills);
  match rt.tools_subview with
  | Runtime_state.Tools_usage_calls -> (
      let slot = Runtime_tools_store.selected_tool_usage rt in
      match slot with
      | Observed.Value { data = summary; observed_at; _ } ->
          Runtime_tool_series_view.draw ~table_focused:(Pane_focus.body_has_focus model)
            ~grid ~cache ~rect:body_rect ~theme ~bp ~model ~observed_at ~summary
      | Observed.Unreported | Observed.Loading _ | Observed.Absent | Observed.Failed _ ->
          let inner =
            Card.draw ~cache grid ~rect:body_rect ~theme
              (H.card_spec
                 (Say.resolve lang (Say.make ~ko:"도구 사용량" ~en:"Tool Usage")))
          in
          H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp inner)
            ~theme ~lang slot)
  | Runtime_state.Tools_catalog_tree ->
      render_catalog_tree ~grid ~cache ~rect:body_rect ~theme ~bp ~model
  | Runtime_state.Tools_keeper_skills ->
      render_keeper_skills ~grid ~cache ~rect:body_rect ~theme ~bp ~model
  | Runtime_state.Tools_quality_gate ->
      Runtime_quality_gate_view.render ~model ~cache ~rect:body_rect ~theme ~bp grid
  | Runtime_state.Tools_prompts_presets ->
      Runtime_prompts_view.render ~model ~cache ~rect:body_rect ~theme ~bp grid
