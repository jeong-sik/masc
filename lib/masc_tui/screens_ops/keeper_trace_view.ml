open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

let render_logs_tab grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let content = Card.pad_inner ~pad_x rect in
    if not (Rect.is_empty content) then begin
      let ks = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
      let lines = Keeper_detail_lines.keeper_logs_lines ~width:content.w ~name ks in
      let max_skip = Int.max 0 (List.length lines - content.h) in
      let skip = Int.min max_skip (Int.max 0 ks.logs_scroll_offset) in
      let y = ref content.y and bot = Rect.bottom content in
      List.iter
        (fun (ln : Detail_text.styled_line) ->
          if !y < bot then begin
            (match ln.tone with
            | Detail_text.Line_section ->
                Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                  ~y:!y ~theme
            | Detail_text.Line_accent ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:
                       (Typography.status ~bg ~bold:true theme
                          Theme.Status_active)
                     ln.text)
            | Detail_text.Line_error ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_critical)
                     ln.text)
            | Detail_text.Line_warn ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_attention)
                     ln.text)
            | Detail_text.Line_ok ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_ok)
                     ln.text)
            | Detail_text.Line_selected ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w ~style:(Typography.anchor ~bg theme)
                     ln.text)
            | Detail_text.Line_plain ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w ~style:(Typography.structure ~bg theme)
                     ln.text));
            incr y
          end)
        (Store_scroll.drop skip lines)
    end

let render_runtime_trace_section grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let content = Card.pad_inner ~pad_x rect in
    if Rect.is_empty content then ()
    else
      let ks = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
      match Infra_store.runtime_trace_for ~keeper:name model.infra with
      | None ->
          Ops_common.draw_observed_empty grid ~rect:content ~theme
            ~lang:model.lang model.infra.runtime_trace
            ~empty_msg:
              (Say.make ~ko:"런타임 트레이스 데이터 없음"
                 ~en:"No runtime trace recorded")
      | Some tr ->
          let y = ref content.y and bot = Rect.bottom content in
          if !y < bot then begin
            ignore
              (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                 ~max_w:content.w ~style:(Typography.accent ~bg ~bold:true theme)
                 (Printf.sprintf "Keeper: @%s · Trace: %s · Health: %s" tr.keeper
                    tr.trace_id tr.health));
            incr y
          end;
          if !y < bot then begin
            let turn_s =
              match tr.turn_id with Some t -> Printf.sprintf "#%d" t | None -> "-"
            in
            let stale_s =
              match tr.stale_reason with Some sr -> " · stale: " ^ sr | None -> ""
            in
            ignore
              (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                 ~max_w:content.w ~style:(Typography.structure ~bg theme)
                 (Printf.sprintf "Turn: %s · Manifest: %d · Receipts: %d%s"
                    turn_s tr.manifest_returned_rows tr.receipt_returned_rows
                    stale_s));
            incr y
          end;
          if !y < bot then begin
            Card.draw_hairline ~pad_x:0 ~bg
              ~label:
                (Ops_common.say model ~ko:"트레이스 원문"
                   ~en:"Runtime Trace Payload")
              grid ~rect:content ~y:!y ~theme;
            incr y
          end;
          let tree_h = Int.max 0 (bot - !y) in
          if tree_h > 0 then begin
            let tree_rect =
              Rect.make ~x:content.x ~y:!y ~w:content.w ~h:tree_h
            in
            Json_tree.draw_viewport grid ~rect:tree_rect ~theme ~max_depth:4
              ~redact_secrets:true ~scroll:ks.runtime_trace_scroll_offset tr.raw
          end

let render_trace_tab grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let ks = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
    let y = ref rect.y and bot = Rect.bottom rect in
    if rect.h >= 2 && !y < bot then begin
      let hint =
        Ops_common.say model ~ko:"[t / { }] 섹션" ~en:"[t / { }] Section"
      in
      let hw = Grapheme.display_width hint in
      let pill_w =
        if rect.w > hw + 18 then Int.max 8 (rect.w - hw - pad_x - 2)
        else rect.w
      in
      let pill_r = Rect.make ~x:rect.x ~y:!y ~w:pill_w ~h:1 in
      let pills =
        List.map
          (fun sec ->
            ( Say.resolve model.lang (Keeper_context_store.trace_section_label sec)
            , Keeper_context_store.equal_trace_section sec ks.trace_section
            , None ))
          Keeper_context_store.all_trace_sections
      in
      ignore (Ops_common.draw_pills grid ~rect:pill_r ~theme ~bg pills);
      if rect.w > hw + 18 then
        ignore
          (Ops_common.put_line ~clip:rect grid
             ~x:(Rect.right rect - pad_x - hw)
             ~y:!y ~max_w:hw ~style:(Typography.whisper ~bg theme) hint);
      incr y
    end;
    if rect.h >= 6 && !y < bot then begin
      Card.draw_hairline ~pad_x ~bg grid ~rect ~y:!y ~theme;
      incr y
    end;
    let body_r = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:(Int.max 0 (bot - !y)) in
    if not (Rect.is_empty body_r) then
      match ks.trace_section with
      | Keeper_context_store.Trace_context ->
          Keeper_context_view.draw_context_tab grid ~rect:body_r ~theme ~model
            ~name
      | Keeper_context_store.Trace_tool_calls ->
          Keeper_context_view.draw_tool_calls_tab grid ~rect:body_r ~theme
            ~model ~name
      | Keeper_context_store.Trace_metrics_logs ->
          render_logs_tab grid ~rect:body_r ~theme ~model ~name
      | Keeper_context_store.Trace_runtime ->
          render_runtime_trace_section grid ~rect:body_r ~theme ~model ~name
