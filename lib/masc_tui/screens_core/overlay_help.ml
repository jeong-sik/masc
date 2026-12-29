open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

(* ---------- ? Dynamic SSOT Help (2-Column with v-hairline & keycaps) ---------- *)

type help_line =
  | Help_header of string
  | Help_entry of Keymap.help_entry
  | Help_blank

let render_help_column grid ~(rect : Rect.t) ~(theme : Theme.t) ?(scroll = 0)
    (groups : Keymap.help_group list) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_2 in
    let keycap_bg = Color.of_rgb theme.surface_1 in
    let key_st = Typography.anchor ~bg:keycap_bg theme in
    let desc_st = Typography.primary ~bg theme in
    let whisper_st = Typography.whisper ~bg theme in
    let lines =
      List.concat_map
        (fun (grp : Keymap.help_group) ->
          (Help_header grp.title
           :: List.map (fun e -> Help_entry e) grp.entries)
          @ [ Help_blank ])
        groups
    in
    let arr = Array.of_list lines in
    let total = Array.length arr in
    let max_scroll = Int.max 0 (total - rect.h) in
    let start = Int.max 0 (Int.min max_scroll scroll) in
    for i = 0 to rect.h - 1 do
      let idx = start + i in
      if idx < total then
        let py = rect.y + i in
        match arr.(idx) with
        | Help_blank -> ()
        | Help_header title ->
            Card.draw_hairline ~pad_x:0 ~label:title ~focused:false ~bg grid
              ~rect ~y:py ~theme
        | Help_entry e ->
            let rr = Rect.make ~x:rect.x ~y:py ~w:rect.w ~h:1 in
            let keys_s = " " ^ String.concat "/" e.keys ^ " " in
            let base_key_w = Int.min 20 (Int.max 9 (rect.w / 2)) in
            let keys_w = Grapheme.display_width keys_s in
            let desc_w = Grapheme.display_width e.desc in
            let min_desc_w = Int.min desc_w 10 in
            let max_key_w = Int.max base_key_w (rect.w - min_desc_w - 2) in
            let key_col_w = Int.min max_key_w (Int.max base_key_w keys_w) in
            ignore
              (Cell_grid.put_text ~clip:rr grid ~x:(rect.x + 1) ~y:py
                 ~style:key_st
                 (Grapheme.truncate_to_width ~max_width:key_col_w keys_s));
            let dx = rect.x + 2 + key_col_w in
            let slash_s =
              match e.slash_twin with Some s -> " " ^ s | None -> ""
            in
            let slash_w = Grapheme.display_width slash_s in
            let sx = Rect.right rect - slash_w in
            let dw =
              Int.max 0
                ((if slash_w > 0 && sx > dx + 8 then sx - 1
                  else Rect.right rect)
                 - dx)
            in
            if dw > 0 then
              ignore
                (Cell_grid.put_text ~clip:rr grid ~x:dx ~y:py ~style:desc_st
                   (Grapheme.truncate_to_width ~max_width:dw e.desc));
            if slash_w > 0 && sx > dx + 8 then
              ignore
                (Cell_grid.put_text ~clip:rr grid ~x:sx ~y:py ~style:whisper_st
                   slash_s)
    done

let render_help_overlay grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  let w = Int.min (Int.max 0 (rect.w - 4)) 128 in
  let h = Int.min (Int.max 0 (rect.h - 2)) 28 in
  let modal_r = Rect.centered ~outer:rect ~w ~h in
  if Rect.is_empty modal_r then ()
  else
    let lang = model.lang in
    let title =
      Say.resolve lang
        (Say.make ~ko:"? · 단축키 도움말"
           ~en:"? · Keymap Help")
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          hotkey =
            Some
              (Say.resolve lang
                 (Say.make ~ko:"[↑↓] 스크롤 · [/] 검색 · [Esc] 지우기/닫기"
                    ~en:"[↑↓] Scroll · [/] Filter · [Esc] Clear/Close"));
          focused = true;
          elevated = true;
        }
    in
    let pad_x = if inner.w >= 72 then 2 else 1 in
    let content0 = Card.pad_inner ~pad_x inner in
    if not (Rect.is_empty content0) then begin
      let tui_lbl = Server_build_label.tui_build_label model in
      let server_lbl = Server_build_label.server_build_label model in
      let has_build_bar =
        ((not (String.equal tui_lbl "")) || Option.is_some server_lbl)
        && content0.h >= 4
      in
      let content =
        if not has_build_bar then content0
        else begin
          let bg = Color.of_rgb theme.surface_2 in
          let bar_r =
            Rect.make ~x:content0.x ~y:content0.y ~w:content0.w ~h:1
          in
          let right_edge = Rect.right bar_r in
          let struct_st = Typography.structure ~bg theme in
          let primary_st = Typography.primary ~bg theme in
          let whisper_st = Typography.whisper ~bg theme in
          let mismatch = Server_build_label.build_commit_mismatch model in
          let attn_st =
            Typography.status ~bg ~bold:true theme Theme.Status_attention
          in
          let cx = ref bar_r.x in
          let put_seg st txt =
            let rem = right_edge - !cx in
            if rem > 0 then begin
              let fitted = Grapheme.truncate_to_width ~max_width:rem txt in
              let adv =
                Cell_grid.put_text ~clip:bar_r grid ~x:!cx ~y:bar_r.y ~style:st
                  fitted
              in
              cx := !cx + adv
            end
          in
          if not (String.equal tui_lbl "") then begin
            put_seg struct_st "TUI ";
            put_seg primary_st tui_lbl
          end;
          (match server_lbl with
           | None -> ()
           | Some srv ->
               if not (String.equal tui_lbl "") then
                 put_seg whisper_st
                   (" " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " ");
               put_seg struct_st "Server ";
               put_seg (if mismatch then attn_st else primary_st) srv);
          if mismatch then begin
            let full_tag =
              Printf.sprintf "%s %s"
                (Glyph.to_utf8 Glyph.Warning_triangle)
                (Say.resolve lang
                   (Say.make ~ko:"커밋 불일치" ~en:"commit mismatch"))
            in
            let full_w = Grapheme.display_width full_tag in
            if !cx + 2 + full_w <= right_edge then
              ignore
                (Cell_grid.put_text ~clip:bar_r grid ~x:(right_edge - full_w)
                   ~y:bar_r.y ~style:attn_st full_tag)
            else if !cx + 2 <= right_edge then
              put_seg attn_st (" " ^ Glyph.to_utf8 Glyph.Warning_triangle)
          end;
          let header_h =
            if content0.h >= 6 then begin
              Card.draw_hairline ~pad_x ~bg grid ~rect:inner
                ~y:(content0.y + 1) ~theme;
              2
            end
            else 1
          in
          Rect.make ~x:content0.x ~y:(content0.y + header_h) ~w:content0.w
            ~h:(Int.max 0 (content0.h - header_h))
        end
      in
      let scroll = model.nav.help_scroll_offset in
      let all_groups =
        Keymap.compact_help_entries ~scope_chain:Keymap.all_scopes ~lang
        |> List.filter_map (fun (g : Keymap.help_group) ->
               let entries =
                 List.filter
                   (fun (e : Keymap.help_entry) ->
                     Rbac_policy.can_run_keymap_action_in_model model e.action)
                   g.entries
               in
               if entries = [] then None else Some { g with entries })
      in
      let q_trimmed = String.trim model.nav.help_filter_query in
      let groups =
        Keymap.filter_help_groups ~query:model.nav.help_filter_query all_groups
      in
      let match_count = Keymap.help_entry_count groups in
      let content =
        if content.h < 3 then content
        else
          let bg = Color.of_rgb theme.surface_2 in
          let pill_bg = Color.of_rgb theme.surface_1 in
          let bar_r = Rect.make ~x:content.x ~y:content.y ~w:content.w ~h:1 in
          let right_edge = Rect.right bar_r in
          let count_txt =
            if String.equal q_trimmed "" then
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "%d개 항목" match_count)
                   ~en:(Printf.sprintf "%d entries" match_count))
            else
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "%d건 일치" match_count)
                   ~en:(Printf.sprintf "%d matches" match_count))
          in
          let count_st =
            if String.equal q_trimmed "" then Typography.whisper ~bg theme
            else if match_count = 0 then
              Typography.status ~bg ~bold:true theme Theme.Status_attention
            else Typography.accent ~bg ~bold:true theme
          in
          let cw = Grapheme.display_width count_txt in
          let max_fw = Int.max 0 (bar_r.w - cw - (if cw > 0 then 2 else 0)) in
          let filter_txt, filter_st =
            if model.nav.filter_focused then
              let shown_q =
                Render_util.query_tail ~max_w:(Int.max 0 (max_fw - 5))
                  model.nav.help_filter_query
              in
              ( Printf.sprintf " / %s_ " shown_q,
                Typography.anchor ~bg:(Color.of_rgb theme.selection_bg) theme )
            else if not (String.equal q_trimmed "") then
              let shown_q =
                Render_util.query_tail ~max_w:(Int.max 0 (max_fw - 4))
                  model.nav.help_filter_query
              in
              ( Printf.sprintf " / %s " shown_q,
                Typography.accent ~bg:pill_bg ~bold:true theme )
            else
              ( Say.resolve lang Say.Settings.help_filter_placeholder,
                Typography.whisper ~bg:pill_bg theme )
          in
          if max_fw > 4 then
            ignore
              (Cell_grid.put_text ~clip:bar_r grid ~x:bar_r.x ~y:bar_r.y
                 ~style:filter_st
                 (Grapheme.truncate_to_width ~max_width:max_fw filter_txt));
          if cw > 0 && right_edge - cw >= bar_r.x then
            ignore
              (Cell_grid.put_text ~clip:bar_r grid ~x:(right_edge - cw) ~y:bar_r.y
                 ~style:count_st count_txt);
          let hdr_h =
            if content.h >= 5 then begin
              Card.draw_hairline ~pad_x ~bg grid ~rect:inner
                ~y:(content.y + 1) ~theme;
              2
            end
            else 1
          in
          Rect.make ~x:content.x ~y:(content.y + hdr_h) ~w:content.w
            ~h:(Int.max 0 (content.h - hdr_h))
      in
      if groups = [] && not (Rect.is_empty content) then
        let bg = Color.of_rgb theme.surface_2 in
        let msg =
          Say.resolve lang
            (Say.make ~ko:"일치하는 단축키가 없습니다."
               ~en:"No matching shortcuts.")
        in
        ignore
          (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:content.y
             ~style:(Typography.whisper ~bg theme)
             (Grapheme.truncate_to_width ~max_width:content.w msg))
      else
        let is_left_cat = function
          | Keymap.Cat_actions | Keymap.Cat_navigation -> true
          | Keymap.Cat_overlays | Keymap.Cat_composer | Keymap.Cat_approval ->
              false
        in
        let left_groups =
          List.filter (fun (g : Keymap.help_group) -> is_left_cat g.category)
            groups
        in
        let right_groups =
          List.filter
            (fun (g : Keymap.help_group) -> not (is_left_cat g.category))
            groups
        in
        if content.w >= 72 then
          match Layout.split_h ~gap:3 content [ Layout.Flex 1; Layout.Flex 1 ] with
          | [ l_r; r_r ] ->
              render_help_column grid ~rect:l_r ~theme ~scroll left_groups;
              Card.draw_v_hairline ~bg:(Color.of_rgb theme.surface_2) grid
                ~x:(Rect.right l_r + 1) ~y:content.y ~h:content.h ~theme;
              render_help_column grid ~rect:r_r ~theme ~scroll right_groups
          | _ -> ()
        else
          let prioritized = left_groups @ right_groups in
          render_help_column grid ~rect:content ~theme ~scroll prioritized
    end
