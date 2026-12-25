open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

(* ---------- Panel D: World Pulse (Signal-First Board + World Memory & Candle Footer) ---------- *)

let[@inline] is_trim_ws = function
  | ' ' | '\t' | '\n' | '\r' | '\012' -> true
  | _ -> false

let one_line_excerpt_bounded ~max_width s =
  let len = String.length s in
  let rec skip_l i =
    if i < len && is_trim_ws (String.unsafe_get s i) then skip_l (i + 1) else i
  in
  let start = skip_l 0 in
  if start >= len || max_width <= 0 then ""
  else
    let rec skip_r i =
      if i > start && is_trim_ws (String.unsafe_get s (i - 1)) then
        skip_r (i - 1)
      else i
    in
    let stop = skip_r len in
    let trimmed_len = stop - start in
    let budget = (max_width + 4) * 6 in
    let copy_len =
      if trimmed_len <= budget then trimmed_len
      else
        let rec align k =
          if k > 0 && (Char.code (String.unsafe_get s (start + k)) land 0xC0) = 0x80
          then align (k - 1)
          else k
        in
        align budget
    in
    let b = Bytes.create copy_len in
    for i = 0 to copy_len - 1 do
      let c = String.unsafe_get s (start + i) in
      let c' =
        match c with '\n' | '\r' | '\t' -> ' ' | _ -> c
      in
      Bytes.unsafe_set b i c'
    done;
    Bytes.unsafe_to_string b

let render_world_pulse_panel grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let threads = Knowledge_board_store.hottest_signal_threads model.knowledge in
    let pane_focused =
      Pane_focus.body_has_focus model
      && Model.equal_pulse_pane (Model.active_pulse_pane model) Model.Pulse_world
    in
    let title =
      Say.resolve lang
        (Say.make ~ko:"월드 Pulse · 인기 토론" ~en:"World Pulse · Hot Threads")
    in
    let badge : Card.badge =
      let n = List.length threads in
      {
        glyph = Some Glyph.Live_healthy;
        text =
          (match lang with
           | Say.Lang_ko -> "인기순 · " ^ Render_util.int_s n
           | Say.Lang_en -> "Hot · " ^ Render_util.int_s n);
        tone = Some Theme.Status_active;
      }
    in
    let hotkey =
      Say.resolve lang
        (if rect.w >= 74 then
           Say.make ~ko:"[Enter] 스레드 · [3] 지식"
             ~en:"[Enter] Thread · [3] Knowledge"
         else Say.make ~ko:"[3] 지식" ~en:"[3] Knowledge")
    in
    let inner =
      Card.draw ~cache grid ~rect ~theme
        {
          (Card.default_spec ~title) with
          badge =
            (if Observed.is_value model.knowledge.board then Some badge else None);
          hotkey = (if pane_focused then Some hotkey else None);
          footer_hint =
            Option.map (Say.resolve lang)
              (Render_util.unread_board_note model.knowledge.board);
          focused = pane_focused;
        }
    in
    let pad_x = Layout.card_pad_x_for_width bp inner.w in
    let content = Card.pad_inner ~pad_x inner in
    if not (Rect.is_empty content) then begin
      let bg = Color.of_rgb theme.surface_1 in
      let pill_bg = Color.of_rgb theme.surface_2 in
      let pri_st = Typography.primary ~bg theme in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let thread_rows = content.h in
      let y = ref content.y in
      let thread_bottom = content.y + thread_rows in
      if thread_rows > 0 then begin
        match model.knowledge.board with
        | Observed.Loading _ ->
            ignore
              (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:!y
                 ~style:whisper_st
                 (Say.resolve lang
                    (Say.make
                       ~ko:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " 신호 스레드 불러오는 중...")
                       ~en:(Glyph.to_utf8 Glyph.Transport_reconnecting ^ " Loading signal threads..."))));
            incr y
        | Observed.Failed failure ->
            let line =
              match Observed.refusal_notice failure with
              | Some notice -> Say.resolve lang notice
              | None ->
                  Glyph.to_utf8 Glyph.Live_failing ^ " "
                  ^ Chat_secrets.scrub_secrets_in_text failure.reason
            in
            ignore
              (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:!y
                 ~style:(Typography.status ~bg ~bold:true theme Theme.Status_critical)
                 (Grapheme.truncate_to_width ~max_width:content.w line));
            incr y
        | Observed.Absent | Observed.Unreported ->
            ignore
              (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:!y
                 ~style:whisper_st
                 (Grapheme.truncate_to_width ~max_width:content.w
                    (Say.resolve lang
                       (Say.make
                          ~ko:(Glyph.to_utf8 Glyph.Live_idle ^ " Board 글 대기 중")
                          ~en:(Glyph.to_utf8 Glyph.Live_idle ^ " Awaiting Board posts")))));
            incr y
        | Observed.Value _ ->
            if threads = [] then begin
              ignore
                (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:!y
                   ~style:whisper_st
                   (Grapheme.truncate_to_width ~max_width:content.w
                      (Say.resolve lang
                         (Say.make
                            ~ko:(Glyph.to_utf8 Glyph.Live_idle ^ " 활성 신호 스레드 없음")
                            ~en:(Glyph.to_utf8 Glyph.Live_idle ^ " No active signal threads")))));
              incr y
            end
            else
              let arr = Array.of_list threads in
              let total = Array.length arr in
              let sel_thread_idx =
                if total <= 0 then 0
                else
                  Int.max 0
                    (Int.min (total - 1) model.knowledge.pulse_thread_index)
              in
              let rich_mode = thread_rows >= 8 && content.w >= 48 in
              let rows_per_thread = if rich_mode then 3 else 1 in
              let vis_threads = Int.max 1 (thread_rows / rows_per_thread) in
              let start_thread_idx =
                if total <= vis_threads then 0
                else
                  Int.max 0
                    (Int.min (total - vis_threads)
                       (sel_thread_idx - vis_threads + 1))
              in
              let pill_struct_bold_st =
                Typography.structure ~bg:pill_bg ~bold:true theme
              in
              let base_anchor_st = Typography.anchor ~bg theme in
              let base_accent_bold_st = Typography.accent ~bg ~bold:true theme in
              let base_whisper_ni_st =
                Typography.whisper ~bg ~italic:false theme
              in
              let rec draw_thread i =
                if i >= total || !y >= thread_bottom then ()
                else begin
                  let p = arr.(i) in
                  let py = !y in
                  let is_row_selected = Int.equal i sel_thread_idx in
                  let is_sel = pane_focused && is_row_selected in
                  let row_anchor_st, row_pri_st, row_struct_st, row_accent_st,
                      row_whisper_st, row_whisper_ni_st =
                    if is_sel || is_row_selected then begin
                      let rbg =
                        Color.of_rgb
                          (if is_sel then theme.selection_bg else theme.surface_2)
                      in
                      let pri = Typography.primary ~bg:rbg theme in
                      let row_full = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
                      Cell_grid.fill_rect ~clip:inner grid ~rect:row_full
                        ~style:pri ();
                      let rail_st =
                        if is_sel then Typography.accent ~bg:rbg ~bold:true theme
                        else
                          Style.make ~fg:(Color.of_rgb theme.border_inactive)
                            ~bg:rbg ()
                      in
                      Cell_grid.put_glyph ~clip:row_full grid ~x:inner.x ~y:py
                        ~style:rail_st Glyph.Left_rail;
                      ( Typography.anchor ~bg:rbg theme,
                        pri,
                        Typography.structure ~bg:rbg theme,
                        Typography.accent ~bg:rbg ~bold:true theme,
                        Typography.whisper ~bg:rbg theme,
                        Typography.whisper ~bg:rbg ~italic:false theme )
                    end
                    else
                      ( base_anchor_st,
                        pri_st,
                        struct_st,
                        base_accent_bold_st,
                        whisper_st,
                        base_whisper_ni_st )
                  in
                  let row_r = Rect.make ~x:content.x ~y:py ~w:content.w ~h:1 in
                  let x = ref content.x in
                  (* Subtle hearth pill *)
                  (match p.hearth with
                   | Some h when not (String.equal (String.trim h) "") ->
                       let ht =
                         " #" ^ Grapheme.truncate_to_width ~max_width:10 h ^ " "
                       in
                       let h_adv =
                         Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                           ~style:pill_struct_bold_st ht
                       in
                       x := !x + h_adv + 1
                   | Some _ | None -> ());
                  (* Succession chain depth badge *)
                  (match p.line with
                   | Some { length; _ } ->
                       let c_adv =
                         Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                           ~style:row_accent_st ("[x" ^ Render_util.int_s length ^ "] ")
                       in
                       x := !x + c_adv
                   | None -> ());
                  let eff_ts =
                    match p.updated_at_unix with
                    | Some u when u > p.created_at_unix -> u
                    | Some _ | None -> p.created_at_unix
                  in
                  let age_txt =
                    match
                      Render_util.format_relative_age
                        ~now_unix:model.freshness.last_wall_unix
                        ~at_unix:eff_ts
                    with
                    | Some a -> a
                    | None -> ""
                  in
                  let reply_txt =
                    if p.comment_count > 0 then Render_util.int_s p.comment_count ^ "c"
                    else ""
                  in
                  if rich_mode && py + 1 < thread_bottom then begin
                    (* Line 1: Hearth + [xN] + Bold text_bright Title *)
                    let title_w = Int.max 0 (Rect.right content - !x) in
                    if title_w > 3 then
                      ignore
                        (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                           ~style:row_anchor_st
                           (Grapheme.truncate_to_width ~max_width:title_w p.title));
                    incr y;
                    (* Line 2: @author · excerpt ... reply_cnt · italic age *)
                    let py2 = !y in
                    let row2 = Rect.make ~x:content.x ~y:py2 ~w:content.w ~h:1 in
                    let rx = ref (Rect.right content) in
                    if not (String.equal age_txt "") then begin
                      let aw = Grapheme.display_width age_txt in
                      rx := !rx - aw;
                      if !rx > content.x + 8 then
                        ignore
                          (Cell_grid.put_text ~clip:row2 grid ~x:!rx ~y:py2
                             ~style:whisper_st age_txt)
                    end;
                    if not (String.equal reply_txt "") then begin
                      let has_age = not (String.equal age_txt "") in
                      let rw = String.length reply_txt in
                      let sw = if has_age then 3 else 0 in
                      rx := !rx - sw - rw;
                      if !rx > content.x + 8 then begin
                        let a =
                          Cell_grid.put_text ~clip:row2 grid ~x:!rx ~y:py2
                            ~style:struct_st reply_txt
                        in
                        if has_age then
                          ignore
                            (Cell_grid.put_text ~clip:row2 grid ~x:(!rx + a)
                               ~y:py2 ~style:base_whisper_ni_st
                               Typography.sep_dot)
                      end
                    end;
                    let left_limit = Int.max content.x (!rx - 2) in
                    let ax = ref (content.x + 1) in
                    let author_s = "@" ^ p.author in
                    let a_adv =
                      Cell_grid.put_text ~clip:row2 grid ~x:!ax ~y:py2
                        ~style:struct_st
                        (Grapheme.truncate_to_width
                           ~max_width:(Int.min 20 (Int.max 0 (left_limit - !ax)))
                           author_s)
                    in
                    ax := !ax + a_adv;
                    let rem_w = left_limit - !ax - 3 in
                    if rem_w > 6 then begin
                      let excerpt = one_line_excerpt_bounded ~max_width:rem_w p.body in
                      if not (String.equal excerpt "") then begin
                        let s_adv =
                          Cell_grid.put_text ~clip:row2 grid ~x:!ax ~y:py2
                            ~style:base_whisper_ni_st
                            Typography.sep_dot
                        in
                        ax := !ax + s_adv;
                        ignore
                          (Cell_grid.put_text ~clip:row2 grid ~x:!ax ~y:py2
                             ~style:whisper_st
                             (Grapheme.truncate_to_width ~max_width:rem_w excerpt))
                      end
                    end;
                    incr y;
                    (* Subtle hairline divider between rich items when room allows *)
                    if i + 1 < total && !y + 2 <= thread_bottom then begin
                      Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:!y ~theme;
                      incr y
                    end;
                    draw_thread (i + 1)
                  end
                  else begin
                    (* Compact single-line thread row *)
                    let meta_w =
                      let rw = String.length reply_txt in
                      let aw = Grapheme.display_width age_txt in
                      if rw > 0 && aw > 0 then rw + 3 + aw else rw + aw
                    in
                    let right_x = Rect.right content - meta_w in
                    let title_w = Int.max 0 (right_x - !x - 1) in
                    if title_w > 3 then
                      ignore
                        (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py
                           ~style:
                             (if is_sel || i = 0 then row_anchor_st
                              else row_pri_st)
                           (Grapheme.truncate_to_width ~max_width:title_w p.title));
                    if meta_w > 0 && right_x > !x then begin
                      let mx = ref right_x in
                      if not (String.equal reply_txt "") then begin
                        let a =
                          Cell_grid.put_text ~clip:row_r grid ~x:!mx ~y:py
                            ~style:row_struct_st reply_txt
                        in
                        mx := !mx + a;
                        if not (String.equal age_txt "") then
                          let s =
                            Cell_grid.put_text ~clip:row_r grid ~x:!mx ~y:py
                              ~style:row_whisper_ni_st
                              Typography.sep_dot
                          in
                          mx := !mx + s
                      end;
                      if not (String.equal age_txt "") then
                        ignore
                          (Cell_grid.put_text ~clip:row_r grid ~x:!mx ~y:py
                             ~style:row_whisper_st age_txt)
                    end;
                    incr y;
                    draw_thread (i + 1)
                  end
                end
              in
              draw_thread start_thread_idx
      end
    end
