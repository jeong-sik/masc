open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* --- Tab 2: Memory (Rich Explorer + 24-bin Age Ladder + Braille Trend + Librarian) --- *)

let writer_state_badge = function
  | Wire_world_memory.Writer_open ->
      (Glyph.Live_healthy, Theme.Status_ok, Say.make ~ko:"기록 가능" ~en:"Open")
  | Wire_world_memory.Writer_idle ->
      (Glyph.Live_idle, Theme.Status_ok, Say.make ~ko:"유휴" ~en:"Idle")
  | Wire_world_memory.Writer_asking ->
      (Glyph.Action_required, Theme.Status_attention, Say.make ~ko:"질문 중" ~en:"Asking")
  | Wire_world_memory.Writer_resting ->
      (Glyph.Live_paused, Theme.Status_historical, Say.make ~ko:"휴식 중" ~en:"Resting")
  | Wire_world_memory.Writer_refused_at_bottom ->
      (Glyph.Warning_triangle, Theme.Status_attention, Say.make ~ko:"바닥 거절" ~en:"Refused")
  | Wire_world_memory.Writer_booting ->
      (Glyph.Live_working, Theme.Status_active, Say.make ~ko:"기동 중" ~en:"Booting")
  | Wire_world_memory.Writer_retired ->
      (Glyph.Live_paused, Theme.Status_historical, Say.make ~ko:"은퇴" ~en:"Retired")
  | Wire_world_memory.Writer_stopped reason ->
      ( Glyph.Live_failing
      , Theme.Status_critical
      , Say.make ~ko:("중지: " ^ reason) ~en:("Stopped: " ^ reason) )
  | Wire_world_memory.Writer_no_writer ->
      (Glyph.Missing_absent, Theme.Status_historical, Say.make ~ko:"라이터 없음" ~en:"No Writer")

let render_memory_tab grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~name ~focused =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let subbar_h = if rect.h >= 4 then 1 else 0 in
    let subbar_rect, rect =
      if subbar_h = 1 then Rect.split_v rect ~top_h:1
      else (Rect.empty, rect)
    in
    let personal =
      match Model.personal_memory_in_front model with
      | Some view when String.equal view.keeper name -> Some view
      | Some _ | None -> None
    in
    if subbar_h = 1 then begin
      let ksv = model.knowledge.keeper_memory_subview in
      let shown subview =
        Option.is_none personal
        && Knowledge_state.equal_keeper_memory_subview ksv subview
      in
      let sub_pills =
        [
          ( Ops_common.say model ~ko:"[v] 탐색·Diff" ~en:"[v] Explorer & Diff"
          , shown Knowledge_state.Kmem_diff_flow
          , Some Theme.Status_active );
          ( Ops_common.say model ~ko:"헬스" ~en:"Health"
          , shown Knowledge_state.Kmem_health
          , Some Theme.Status_ok );
          ( Ops_common.say model ~ko:"팩트 트리" ~en:"Facts Tree"
          , shown Knowledge_state.Kmem_facts_tree
          , Some Theme.Status_ai );
          ( Ops_common.say model ~ko:"저널" ~en:"Journal"
          , shown Knowledge_state.Kmem_journal
          , Some Theme.Status_attention );
          ( Ops_common.say model ~ko:"[E] 개인 기억" ~en:"[E] Personal"
          , Option.is_some personal
          , Some Theme.Status_attention );
        ]
      in
      ignore (Ops_common.draw_pills grid ~rect:subbar_rect ~theme ~bg sub_pills)
    end;
    match personal with
    | Some view ->
        Keeper_personal_memory_view.draw grid ~rect ~theme ~model ~view
    | None ->
    match model.knowledge.memory_diagram with
    | Some diagram
      when Knowledge_memory_store.memory_diagram_matches_scope
             ~keeper_opt:(Some name) diagram ->
        let content = Card.pad_inner ~pad_x rect in
        Masc_tui_screens_core.Memory_explorer.render_memory_diagram ~grid
          ~rect:content ~theme ~lang:model.lang ~now:model.freshness.last_mono ~diagram
    | Some _ | None ->
    if
      not
        (Knowledge_state.equal_keeper_memory_subview
           model.knowledge.keeper_memory_subview Knowledge_state.Kmem_diff_flow)
    then begin
      let content = Card.pad_inner ~pad_x rect in
      if not (Rect.is_empty content) then begin
        let lines =
          Memory_detail_lines.keeper_memory_subview_lines ~width:content.w ~name
            model.knowledge
        in
        let line_count = List.length lines in
        let chart_rows =
          if
            Knowledge_state.equal_keeper_memory_subview
              model.knowledge.keeper_memory_subview Knowledge_state.Kmem_health
          then
            (* Charts use the rows left after the scrollable diagnostics. *)
            let chart_space, _ =
              Rect.split_v content ~top_h:(Int.max 0 (content.h - line_count))
            in
            Masc_tui_screens_core.Memory_explorer.render_keeper_health_charts
              ~grid ~rect:chart_space ~theme ~model ~keeper:name
          else 0
        in
        let _, content = Rect.split_v content ~top_h:chart_rows in
        let max_skip = Int.max 0 (line_count - content.h) in
        let skip =
          Int.min max_skip (Int.max 0 model.nav.keeper_detail_scroll_offset)
        in
        let y = ref content.y and bot = Rect.bottom content in
        List.iter
          (fun (ln : Detail_text.styled_line) ->
            if !y < bot then begin
              let put st =
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w ~style:st ln.text)
              in
              (match ln.tone with
              | Detail_text.Line_section ->
                  Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                    ~y:!y ~theme
              | Detail_text.Line_selected ->
                  let row_rect =
                    Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1
                  in
                  let sel_bg = Color.of_rgb theme.selection_bg in
                  Cell_grid.fill_rect ~clip:content grid ~rect:row_rect
                    ~style:
                      (Style.make ~fg:(Color.of_rgb theme.text_primary)
                         ~bg:sel_bg ())
                    ();
                  put (Typography.anchor ~bg:sel_bg theme)
              | Detail_text.Line_accent ->
                  put
                    (Typography.status ~bg ~bold:true theme Theme.Status_active)
              | Detail_text.Line_error ->
                  put (Typography.status ~bg theme Theme.Status_critical)
              | Detail_text.Line_warn ->
                  put (Typography.status ~bg theme Theme.Status_attention)
              | Detail_text.Line_ok ->
                  put (Typography.status ~bg theme Theme.Status_ok)
              | Detail_text.Line_plain -> put (Typography.structure ~bg theme));
              incr y
            end)
          (Store_scroll.drop skip lines)
      end
    end
    else begin
    let footer_h = if rect.h >= 7 then 2 else 0 in
    let body_rect, writer_rect =
      Rect.split_v rect ~top_h:(Int.max 0 (rect.h - footer_h))
    in
    let content = Card.pad_inner ~pad_x body_rect in
    let writer_c = Card.pad_inner ~pad_x writer_rect in
    let draw_librarian_footer (ws_opt : Wire_memory_diff.keeper_writer_status option) =
      if footer_h >= 2 && not (Rect.is_empty writer_c) then begin
        Card.draw_hairline ~pad_x:0 ~bg
          ~label:
            (Ops_common.say model ~ko:"사서 라이터 · 복구 액션"
               ~en:"Librarian Writer & Recovery")
          grid ~rect:writer_c ~y:writer_c.y ~theme;
        let py = writer_c.y + 1 in
        let format_snap = function
          | Some (Wire_world_memory.Snapshot_file_present { sha; _ }) ->
              let short =
                if String.length sha > 8 then String.sub sha 0 8 else sha
              in
              " · snap:" ^ short
          | Some (Wire_world_memory.Snapshot_file_fault f) -> " · snap:" ^ f
          | None -> ""
        in
        let status_line, tone =
          match ws_opt with
          | Some
              (Wire_memory_diff.Keeper_writer_active
                 { state; available_act_tokens; snapshot_file }) ->
              let g, t, lbl = writer_state_badge state in
              let snap = format_snap snapshot_file in
              let acts =
                if available_act_tokens = [] then ""
                else
                  "  " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " "
                  ^ Ops_common.say model ~ko:"복구: " ~en:"Acts: "
                  ^ String.concat " "
                      (List.map (fun tok -> "[" ^ tok ^ "]") available_act_tokens)
              in
              (Glyph.to_utf8 g ^ " " ^ Say.resolve model.lang lbl ^ snap ^ acts, t)
          | Some Wire_memory_diff.Keeper_writer_none ->
              ( Glyph.to_utf8 Glyph.Missing_absent ^ " "
                ^ Ops_common.say model ~ko:"활성 라이터 없음" ~en:"No active writer"
              , Theme.Status_historical )
          | Some Wire_memory_diff.Keeper_writer_none_in_process ->
              ( Glyph.to_utf8 Glyph.Live_paused ^ " "
                ^ Ops_common.say model ~ko:"프로세스 내 라이터 비활성"
                    ~en:"No in-process writer"
              , Theme.Status_historical )
          | None -> (
              match Observed.to_option model.knowledge.world_memory with
              | Some wm -> (
                  match wm.librarian_writers with
                  | Wire_world_memory.Writers_running { keepers; _ } -> (
                      match
                        List.find_opt
                          (fun (r : Wire_world_memory.librarian_writer_row) ->
                            String.equal r.keeper name)
                          keepers
                      with
                      | Some row ->
                          let g, t, lbl = writer_state_badge row.state in
                          let snap = format_snap row.snapshot_file in
                          let acts =
                            if row.available_act_tokens = [] then ""
                            else
                              " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " "
                              ^ String.concat " "
                                  (List.map (fun tk -> "[" ^ tk ^ "]")
                                     row.available_act_tokens)
                          in
                          ( Glyph.to_utf8 g ^ " " ^ Say.resolve model.lang lbl
                            ^ snap ^ acts
                          , t )
                      | None ->
                          ( Glyph.to_utf8 Glyph.Live_idle ^ " "
                            ^ Ops_common.say model ~ko:"대기 중" ~en:"Standing by"
                          , Theme.Status_historical ))
                  | Wire_world_memory.Writers_none_in_process ->
                      ( Glyph.to_utf8 Glyph.Missing_absent ^ " "
                        ^ Ops_common.say model ~ko:"라이터 없음" ~en:"No writer"
                      , Theme.Status_historical ))
              | None ->
                  ( Glyph.to_utf8 Glyph.Missing_unreported ^ " "
                    ^ Ops_common.say model ~ko:"라이터 상태 미보고"
                        ~en:"Writer unreported"
                  , Theme.Status_historical ))
        in
        let act_receipt =
          match model.knowledge.last_memory_act_answer with
          | Some (k, ans) when String.equal k name -> (
              match ans with
              | Wire_world_memory.Memory_act_done st ->
                  let _, _, lbl = writer_state_badge st in
                  " · " ^ Ops_common.say model ~ko:"최근 결과: " ~en:"Last: "
                  ^ Say.resolve model.lang lbl
              | Wire_world_memory.Memory_act_refused { code; _ } ->
                  " · " ^ Ops_common.say model ~ko:"거절: " ~en:"Refused: " ^ code
              | Wire_world_memory.Memory_act_invalid msg -> " · " ^ msg
              | Wire_world_memory.Memory_act_no_writer ->
                  " · " ^ Ops_common.say model ~ko:"라이터 없음" ~en:"No writer")
          | Some _ | None -> ""
        in
        ignore
          (Ops_common.put_line ~clip:writer_c grid ~x:writer_c.x ~y:py
             ~max_w:writer_c.w
             ~style:(Typography.status ~bg theme tone)
             (status_line ^ act_receipt))
      end
    in
    let writer_status_opt =
      match
        Observed.to_option
          (Knowledge_memory_store.memory_diff_for ~keeper:(Some name)
             ~window:model.knowledge.memory_diff_window model.knowledge)
      with
      | Some
          {
            scope = Wire_memory_diff.Scope_keeper kp;
            body = Wire_memory_diff.Keeper_diff { writer_status; _ };
            _;
          }
        when String.equal kp name ->
          writer_status
      | Some
          {
            scope = Wire_memory_diff.Scope_world | Wire_memory_diff.Scope_keeper _;
            body = Wire_memory_diff.Keeper_diff _ | Wire_memory_diff.World_diff _;
            _;
          }
      | None ->
          None
    in
    Masc_tui_screens_core.Memory_explorer.render_keeper_memory ~grid
      ~rect:content ~theme ~bp:(Ops_common.layout_bp model) ~model ~keeper:name
      ~focused ~diff_scroll:model.nav.keeper_detail_scroll_offset;
    draw_librarian_footer writer_status_opt
    end
