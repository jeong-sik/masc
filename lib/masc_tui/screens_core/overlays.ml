open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let palette_modal_rect ~(rect : Rect.t) =
  let desired_w = Int.max 74 (rect.w * 2 / 3) in
  let w = Int.min (Int.max 0 (rect.w - 2)) (Int.min 104 desired_w) in
  let h = Int.min (Int.max 0 (rect.h - 2)) 22 in
  Rect.centered ~outer:rect ~w ~h

(* ---------- Overlay 1: Ctrl+K Universal Command & Entity Palette ---------- *)

type palette_row =
  | Palette_header of string
  | Palette_overflow of string
  | Palette_item of {
      selectable_idx : int option;
      badge : string;
      title : string;
      meta : string;
      tone : Theme.status_token option;
    }

let palette_section_header ~lang = function
  | Update_nav.Pal_sec_commands ->
      Say.resolve lang (Say.make ~ko:"명령" ~en:"Commands")
  | Update_nav.Pal_sec_workspaces ->
      Say.resolve lang (Say.make ~ko:"화면 · 메뉴" ~en:"Screens & Menus")
  | Update_nav.Pal_sec_keepers ->
      Say.resolve lang (Say.make ~ko:"키퍼" ~en:"Keepers")
  | Update_nav.Pal_sec_companies ->
      Say.resolve lang (Say.make ~ko:"조직" ~en:"Companies")
  | Update_nav.Pal_sec_goals_tasks ->
      Say.resolve lang (Say.make ~ko:"목표 · 작업" ~en:"Goals & Tasks")
  | Update_nav.Pal_sec_board_wiki ->
      Say.resolve lang (Say.make ~ko:"보드 · 위키" ~en:"Board & Wiki")
  | Update_nav.Pal_sec_sandboxes ->
      Say.resolve lang (Say.make ~ko:"샌드박스" ~en:"Sandboxes")
  | Update_nav.Pal_sec_settings ->
      Say.resolve lang (Say.make ~ko:"설정 키" ~en:"Settings Keys")
  | Update_nav.Pal_sec_slash ->
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "슬래시 명령 (%d)" (List.length Slash.all))
           ~en:(Printf.sprintf "Slash Commands (%d)" (List.length Slash.all)))

let equal_palette_section a b =
  match a, b with
  | Update_nav.Pal_sec_commands, Update_nav.Pal_sec_commands
  | Update_nav.Pal_sec_workspaces, Update_nav.Pal_sec_workspaces
  | Update_nav.Pal_sec_keepers, Update_nav.Pal_sec_keepers
  | Update_nav.Pal_sec_companies, Update_nav.Pal_sec_companies
  | Update_nav.Pal_sec_goals_tasks, Update_nav.Pal_sec_goals_tasks
  | Update_nav.Pal_sec_board_wiki, Update_nav.Pal_sec_board_wiki
  | Update_nav.Pal_sec_sandboxes, Update_nav.Pal_sec_sandboxes
  | Update_nav.Pal_sec_settings, Update_nav.Pal_sec_settings
  | Update_nav.Pal_sec_slash, Update_nav.Pal_sec_slash ->
      true
  | ( Update_nav.Pal_sec_commands
    | Update_nav.Pal_sec_workspaces
    | Update_nav.Pal_sec_keepers
    | Update_nav.Pal_sec_companies
    | Update_nav.Pal_sec_goals_tasks
    | Update_nav.Pal_sec_board_wiki
    | Update_nav.Pal_sec_sandboxes
    | Update_nav.Pal_sec_settings
    | Update_nav.Pal_sec_slash )
    , _ ->
      false

let build_universal_palette_rows (m : Model.t) =
  let lang = m.lang in
  let entries, overflow = Update_nav.palette_entries_with_overflow m in
  let overflow_for sec =
    List.find_map
      (fun (s, n) -> if equal_palette_section s sec then Some n else None)
      overflow
  in
  let rows = ref [] in
  let prev_sec = ref None in
  let flush_overflow () =
    match !prev_sec with
    | None -> ()
    | Some sec -> (
        match overflow_for sec with
        | Some n when n > 0 ->
            let msg =
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "  +%d개 더 있음 — 검색어를 입력해 좁히세요" n)
                   ~en:(Printf.sprintf "  +%d more — type to narrow" n))
            in
            rows := Palette_overflow msg :: !rows
        | Some _ | None -> ())
  in
  List.iteri
    (fun idx (e : Update_nav.palette_entry) ->
      let changed =
        match !prev_sec with
        | Some s -> not (equal_palette_section s e.section)
        | None -> true
      in
      if changed then begin
        flush_overflow ();
        rows := Palette_header (palette_section_header ~lang e.section) :: !rows;
        prev_sec := Some e.section
      end;
      rows :=
        Palette_item
          {
            selectable_idx = Some idx;
            badge = e.badge;
            title = e.title;
            meta = e.meta;
            tone = e.tone;
          }
        :: !rows)
    entries;
  flush_overflow ();
  List.rev !rows

let render_palette grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  let modal_r = palette_modal_rect ~rect in
  if Rect.is_empty modal_r then ()
  else
    let lang = model.lang in
    let title =
      match model.palette.mode with
      | Model.Palette_commands ->
          Say.resolve lang
            (Say.make ~ko:"Ctrl+K · 통합 명령 · 엔티티 팔레트"
               ~en:"Ctrl+K · Universal Command & Entity Palette")
      | Model.Palette_keepers ->
          Say.resolve lang
            (Say.make ~ko:"Ctrl+G · 키퍼 빠른 전환" ~en:"Ctrl+G · Keeper Switcher")
      | Model.Palette_discord_replies _ ->
          Say.resolve lang
            (Say.make ~ko:"답장할 Discord 원본 선택" ~en:"Select a Discord message to reply to")
      | Model.Palette_models ->
          Say.resolve lang
            (Say.make ~ko:"Ctrl+L · 런타임 · 모델 선택" ~en:"Ctrl+L · Runtime / Model Picker")
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          badge = None;
          hotkey =
            Some
              (Say.resolve lang
                 (Say.make ~ko:"[Enter] 실행 · [Esc] 닫기"
                    ~en:"[Enter] Run · [Esc] Close"));
          focused = true;
          elevated = true;
        }
    in
    if not (Rect.is_empty inner) then begin
      let pad_x = if inner.w >= 60 then 2 else 1 in
      let bg = Color.of_rgb theme.surface_2 in
      let anchor_st = Typography.anchor ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let acc_st = Typography.accent ~bg ~bold:true theme in
      let q_left = inner.x + pad_x in
      let q_w = Int.max 0 (inner.w - (2 * pad_x)) in
      let q_row = Rect.make ~x:q_left ~y:inner.y ~w:q_w ~h:1 in
      let prompt = Glyph.to_utf8 Glyph.Prompt_caret ^ " " in
      let p_adv =
        Cell_grid.put_text ~clip:q_row grid ~x:q_left ~y:inner.y ~style:acc_st
          prompt
      in
      let cursor_style =
        Style.make ~fg:(Color.of_rgb theme.selection_fg)
          ~bg:(Color.of_rgb theme.selection_bg) ()
      in
      if String.equal model.palette.query "" then begin
        (* Render block cursor BEFORE placeholder so cell 0 of wide CJK glyphs
           (e.g. '검') is never overwritten by a 1-cell cursor cell. *)
        let cur_x = q_left + p_adv in
        if cur_x < Rect.right q_row then
          Cell_grid.put_ascii ~clip:q_row grid ~x:cur_x ~y:inner.y
            ~style:cursor_style ' ';
        let placeholder_x = cur_x + 2 in
        if placeholder_x < Rect.right q_row then
          let placeholder =
            Say.resolve lang
              (match model.palette.mode with
               | Model.Palette_discord_replies _ ->
                   Say.make ~ko:"작성자, 본문, 원본 ID 검색" ~en:"Search author, message, or source ID"
               | Model.Palette_commands | Model.Palette_keepers | Model.Palette_models ->
                   Say.make ~ko:"검색어 입력 (워크스페이스, 키퍼, 목표, 설정, /명령)..."
                     ~en:"Fuzzy search workspaces, keepers, goals, settings, /commands...")
          in
          ignore
            (Cell_grid.put_text ~clip:q_row grid ~x:placeholder_x ~y:inner.y
               ~style:whisper_st
               (Grapheme.truncate_to_width
                  ~max_width:(Int.max 0 (Rect.right q_row - placeholder_x))
                  placeholder))
      end
      else begin
        let q_adv =
          Cell_grid.put_text ~clip:q_row grid ~x:(q_left + p_adv) ~y:inner.y
            ~style:anchor_st
            (Grapheme.truncate_to_width
               ~max_width:(Int.max 0 (q_w - p_adv - 2))
               model.palette.query)
        in
        let cur_x = q_left + p_adv + q_adv in
        if cur_x < Rect.right q_row then
          Cell_grid.put_ascii ~clip:q_row grid ~x:cur_x ~y:inner.y
            ~style:cursor_style ' '
      end;
      let show_mode_bar =
        inner.h >= 4
        && (match model.palette.mode with
            | Model.Palette_discord_replies _ -> false
            | Model.Palette_commands | Model.Palette_keepers | Model.Palette_models -> true)
      in
      if show_mode_bar then begin
        let mode_y = inner.y + 1 in
        let mode_r = Rect.make ~x:q_left ~y:mode_y ~w:q_w ~h:1 in
        let modes =
          [
            ( Model.Palette_commands
            , Say.resolve lang (Say.make ~ko:"^K 명령·전체" ~en:"^K Commands") );
            ( Model.Palette_keepers
            , Say.resolve lang (Say.make ~ko:"^G 키퍼" ~en:"^G Keepers") );
            ( Model.Palette_models
            , Say.resolve lang (Say.make ~ko:"^L 모델" ~en:"^L Models") );
          ]
        in
        let mx = ref q_left in
        List.iteri
          (fun idx (md, lbl) ->
            if idx > 0 then begin
              let sep = "  " ^ Glyph.to_utf8 Glyph.Separator_dot ^ "  " in
              let adv =
                Cell_grid.put_text ~clip:mode_r grid ~x:!mx ~y:mode_y
                  ~style:whisper_st sep
              in
              mx := !mx + adv
            end;
            let active = Model.equal_palette_mode model.palette.mode md in
            let st =
              if active then Typography.anchor ~bg ~underline:true theme
              else Typography.structure ~bg theme
            in
            let prefix = if active then Glyph.to_utf8 Glyph.Left_rail ^ " " else "" in
            let adv =
              Cell_grid.put_text ~clip:mode_r grid ~x:!mx ~y:mode_y ~style:st
                (prefix ^ lbl)
            in
            mx := !mx + adv)
          modes;
        Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 2) ~theme
      end
      else if inner.h >= 2 then
        Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:(inner.y + 1) ~theme;
      let list_y = inner.y + if show_mode_bar then 3 else 2 in
      let list_h = Int.max 0 (Rect.bottom inner - list_y) in
      if list_h > 0 then begin
        let rows =
          match model.palette.mode with
          | Model.Palette_commands -> build_universal_palette_rows model
          | Model.Palette_discord_replies _ ->
              Update_nav.palette_discord_sources model
              |> List.mapi (fun idx ({ target; speaker; excerpt } : Model.discord_source) ->
                     let id = target.origin.original_message_id in
                     let badge =
                       if String.length id <= 12 then id
                       else "…" ^ String.sub id (String.length id - 10) 10
                     in
                     Palette_item
                       { selectable_idx = Some idx;
                         badge;
                         title = speaker ^ " · " ^ excerpt;
                         meta = target.origin.channel_id;
                         tone = None })
          | Model.Palette_keepers ->
              Update_nav.palette_filtered_keepers model
              |> List.mapi (fun idx (k : Wire_fleet.keeper_summary) ->
                     let g, tone =
                       Render_util.keeper_health_glyph_and_tone k.health
                     in
                     Palette_item
                       {
                         selectable_idx = Some idx;
                         badge = Glyph.to_utf8 g;
                         title = k.name;
                         meta = Printf.sprintf "%s · %s" k.company k.runtime_id;
                         tone = Some tone;
                       })
          | Model.Palette_models ->
              Update_nav.palette_filtered_models model
              |> List.mapi (fun idx (r : Wire_runtime.runtime_option) ->
                     let def = if r.is_default then " [default]" else "" in
                     let mdl =
                       match r.model with Some s -> s | None -> r.provider
                     in
                     Palette_item
                       {
                         selectable_idx = Some idx;
                         badge = r.provider;
                         title = r.id ^ def;
                         meta = mdl;
                         tone =
                           Some
                             (if r.is_default then Theme.Status_ok
                              else Theme.Status_active);
                       })
        in
        if rows = [] then
          ignore
            (Cell_grid.put_text ~clip:inner grid ~x:q_left ~y:list_y
               ~style:whisper_st
               (Say.resolve lang
                  (Say.make ~ko:"일치하는 항목이 없습니다."
                     ~en:"No matching items.")))
        else
          let arr = Array.of_list rows in
          let total = Array.length arr in
          let selectable_count =
            List.fold_left
              (fun acc row ->
                match row with
                | Palette_item { selectable_idx = Some _; _ } -> acc + 1
                | Palette_header _
                | Palette_overflow _
                | Palette_item { selectable_idx = None; _ } ->
                    acc)
              0 rows
          in
          let clamped_sel =
            Update_nav.clamp_index selectable_count model.palette.selected
          in
          let selected_row_pos =
            let rec find i =
              if i >= total then 0
              else
                match arr.(i) with
                | Palette_item { selectable_idx = Some si; _ }
                  when selectable_count > 0 && Int.equal si clamped_sel ->
                    i
                | Palette_header _ | Palette_overflow _ | Palette_item _ ->
                    find (i + 1)
            in
            find 0
          in
          let start, _ =
            Table.compute_viewport ~total_rows:total ~viewport_rows:list_h
              ~scroll:model.nav.palette_scroll_offset
              ~selected:(Some selected_row_pos)
          in
          let right_edge = Rect.right inner - pad_x in
          for i = 0 to list_h - 1 do
            let idx = start + i in
            if idx < total then begin
              let py = list_y + i in
              let row_r = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
              match arr.(idx) with
              | Palette_header hdr ->
                  Card.draw_hairline ~pad_x ~label:hdr ~focused:false ~bg grid
                    ~rect:inner ~y:py ~theme
              | Palette_overflow msg ->
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:q_left ~y:py
                       ~style:whisper_st
                       (Grapheme.truncate_to_width ~max_width:q_w msg))
              | Palette_item { selectable_idx; badge; title; meta; tone } ->
                  let is_sel =
                    match selectable_idx with
                    | Some si ->
                        selectable_count > 0 && Int.equal si clamped_sel
                    | None -> false
                  in
                  let rbg =
                    Color.of_rgb
                      (if is_sel then theme.selection_bg else theme.surface_2)
                  in
                  let title_st =
                    if is_sel then Typography.anchor ~bg:rbg theme
                    else Typography.primary ~bg:rbg theme
                  in
                  let meta_st = Typography.whisper ~bg:rbg theme in
                  (* Preserve semantic badge colors on calm selection_bg! *)
                  let badge_st =
                    match tone with
                    | Some tok -> Typography.status ~bg:rbg ~bold:true theme tok
                    | None -> Typography.accent ~bg:rbg ~bold:true theme
                  in
                  Cell_grid.fill_rect ~clip:inner grid ~rect:row_r
                    ~style:(Typography.primary ~bg:rbg theme) ();
                  if is_sel then
                    Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
                      ~style:(Typography.accent ~bg:rbg ~bold:true theme)
                      Glyph.Left_rail;
                  let bx = inner.x + Int.max 2 pad_x in
                  let badge_w =
                    Int.min 12 (Int.max 4 (Grapheme.display_width badge))
                  in
                  ignore
                    (Cell_grid.put_text ~clip:row_r grid ~x:bx ~y:py
                       ~style:badge_st
                       (Grapheme.truncate_to_width ~max_width:badge_w badge));
                  let tx = bx + badge_w + 2 in
                  let meta_w =
                    if String.equal meta "" then 0
                    else Int.min (inner.w / 3) (Grapheme.display_width meta)
                  in
                  let mx = right_edge - meta_w in
                  let tw =
                    Int.max 0
                      ((if meta_w > 0 then mx - 2 else right_edge) - tx)
                  in
                  if tw > 0 then
                    ignore
                      (Cell_grid.put_text ~clip:row_r grid ~x:tx ~y:py
                         ~style:title_st
                         (Grapheme.truncate_to_width ~max_width:tw title));
                  if meta_w > 0 && mx > tx then
                    ignore
                      (Cell_grid.put_text ~clip:row_r grid ~x:mx ~y:py
                         ~style:meta_st
                         (Grapheme.truncate_to_width ~max_width:meta_w meta))
            end
          done
      end
    end

(* ---------- Overlay 6: ? Dynamic SSOT Help (2-Column with v-hairline & keycaps) ---------- *)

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
        (Say.make ~ko:"? · 동적 단축키 도움말 (SSOT)"
           ~en:"? · Dynamic SSOT Keymap Help")
    in
    let inner =
      Card.draw ~cache grid ~rect:modal_r ~theme
        {
          (Card.default_spec ~title) with
          hotkey =
            Some
              (Say.resolve lang
                 (Say.make ~ko:"[↑↓] 스크롤 · [Esc / ?] 닫기"
                    ~en:"[↑↓] Scroll · [Esc / ?] Close"));
          focused = true;
          elevated = true;
        }
    in
    let pad_x = if inner.w >= 72 then 2 else 1 in
    let content0 = Card.pad_inner ~pad_x inner in
    if not (Rect.is_empty content0) then begin
      let tui_lbl = Model.tui_build_label model in
      let server_lbl = Model.server_build_label model in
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
          let mismatch = Model.build_commit_mismatch model in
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
      let groups =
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
      let is_left_cat = function
        | Keymap.Cat_navigation | Keymap.Cat_actions -> true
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
        let prioritized = right_groups @ left_groups in
        render_help_column grid ~rect:content ~theme ~scroll prioritized
    end

(* ---------- Public Overlay Dispatcher (Exhaustive on Nav.overlay) ---------- *)

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  match model.nav.overlay with
  | None -> ()
  | Some overlay ->
      if Rect.is_empty rect then ()
      else
        let theme = Theme.of_preset model.theme_preset in
        match overlay with
        | Nav.Palette -> render_palette grid ~cache ~rect ~theme ~model
        | Nav.Account -> Overlay_account.render grid ~cache ~rect ~theme ~model
        | Nav.Settings active_tab ->
            Overlay_settings.render_settings grid ~cache ~rect ~theme ~model
              ~active_tab
        | Nav.Incidents ->
            Overlay_incidents.render_incidents_drawer grid ~cache ~rect ~theme
              ~model
        | Nav.Queue_context active_tab ->
            Overlay_queue_context.render_queue_context_drawer grid ~cache ~rect
              ~theme ~model ~active_tab
        | Nav.Inline_action kind ->
            Overlay_inline_action.render_inline_action_modal grid ~cache ~rect
              ~theme ~model ~kind
        | Nav.Ask_answer ->
            Overlay_ask_answer.render_ask_answer_modal grid ~cache ~rect ~theme
              ~model
        | Nav.Help -> render_help_overlay grid ~cache ~rect ~theme ~model
        | Nav.System_gate gate ->
            Overlay_system_gate.render_system_gate grid ~cache ~rect ~theme
              ~model ~gate
