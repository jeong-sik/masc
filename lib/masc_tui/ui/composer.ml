module Glyph = Masc_tui_core.Glyph
module Rect = Masc_tui_core.Rect
module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme
module Attr = Masc_tui_term.Attr
module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style
module Grapheme = Masc_tui_term.Grapheme
module Cell_grid = Masc_tui_term.Cell_grid
module Presenter = Masc_tui_term.Presenter

type turn_running_kind =
  | Turn_kind_active
  | Turn_kind_tool
  | Turn_kind_attention

let turn_running_kind_rank = function
  | Turn_kind_active -> 0
  | Turn_kind_tool -> 1
  | Turn_kind_attention -> 2

let equal_turn_running_kind a b =
  Int.equal (turn_running_kind_rank a) (turn_running_kind_rank b)

type pending_tx =
  | Tx_idle
  | Tx_queued
  | Tx_queued_count of int
  | Tx_sending
  | Tx_awaiting_turn
  | Tx_thinking
  | Tx_tool_running of string
  | Tx_tool_waiting of string
  | Tx_streaming
  | Tx_turn_running of { kind : turn_running_kind; label : Say.t }
  | Tx_confirming
  | Tx_interrupting
  | Tx_failed of string

type voice_state =
  | Voice_off
  | Voice_recording of { levels : float array; elapsed_s : float }
  | Voice_transcribing

type popup_item = {
  trigger : string;
  label : string;
  detail : string option;
}

type popup =
  | Popup_none
  | Popup_slash of { query : string; items : popup_item list; selected : int option }
  | Popup_mention of { query : string; items : popup_item list; selected : int option }

type mode =
  | Auto_folded_pill
  | Collapsed_bar
  | Expanded_multiline

type state = {
  target_keeper : string;
  draft : string;
  cursor : int;
  focused : bool;
  pending_tx : pending_tx;
  voice : voice_state;
  popup : popup;
  draft_count_other_keepers : int;
  attachments : string list;
  uploading_count : int;
}

let equal_pending_tx a b =
  match a, b with
  | Tx_idle, Tx_idle
  | Tx_queued, Tx_queued
  | Tx_sending, Tx_sending
  | Tx_awaiting_turn, Tx_awaiting_turn
  | Tx_thinking, Tx_thinking
  | Tx_streaming, Tx_streaming
  | Tx_confirming, Tx_confirming
  | Tx_interrupting, Tx_interrupting ->
      true
  | Tx_queued_count x, Tx_queued_count y -> Int.equal x y
  | Tx_tool_waiting x, Tx_tool_waiting y
  | Tx_tool_running x, Tx_tool_running y | Tx_failed x, Tx_failed y ->
      String.equal x y
  | Tx_turn_running x, Tx_turn_running y ->
      equal_turn_running_kind x.kind y.kind && Say.equal x.label y.label
  | ( ( Tx_idle
      | Tx_queued
      | Tx_queued_count _
      | Tx_sending
      | Tx_awaiting_turn
      | Tx_thinking
      | Tx_tool_running _
      | Tx_tool_waiting _
      | Tx_streaming
      | Tx_turn_running _
      | Tx_confirming
      | Tx_interrupting
      | Tx_failed _ )
    , ( Tx_idle
      | Tx_queued
      | Tx_queued_count _
      | Tx_sending
      | Tx_awaiting_turn
      | Tx_thinking
      | Tx_tool_running _
      | Tx_tool_waiting _
      | Tx_streaming
      | Tx_turn_running _
      | Tx_confirming
      | Tx_interrupting
      | Tx_failed _ ) ) -> false

let mode_rank = function
  | Auto_folded_pill -> 0
  | Collapsed_bar -> 1
  | Expanded_multiline -> 2

let equal_mode a b = Int.equal (mode_rank a) (mode_rank b)

let empty ~target_keeper =
  {
    target_keeper;
    draft = "";
    cursor = 0;
    focused = false;
    pending_tx = Tx_idle;
    voice = Voice_off;
    popup = Popup_none;
    draft_count_other_keepers = 0;
    attachments = [];
    uploading_count = 0;
  }

let rec pending_tx_label = function
  | Tx_idle -> None
  | Tx_queued -> Some (Say.make ~ko:"전송 대기" ~en:"Queued")
  | Tx_queued_count n when n <= 1 -> pending_tx_label Tx_queued
  | Tx_queued_count n ->
      Some
        (Say.make
           ~ko:(Printf.sprintf "대기열 %d" n)
           ~en:(Printf.sprintf "Queued %d" n))
  | Tx_sending -> Some (Say.make ~ko:"전송 중" ~en:"Sending")
  | Tx_awaiting_turn -> Some (Say.make ~ko:"응답 대기" ~en:"Waiting for response")
  (* The same words the status strip uses for a turn the server reports
     (Fleet_live_state.open_work_of_preview), so both read alike. *)
  | Tx_thinking -> Some (Say.make ~ko:"추론 중" ~en:"Thinking")
  | Tx_tool_running tool ->
      Some (Say.make ~ko:("도구 실행 중 · " ^ tool) ~en:("Running " ^ tool))
  | Tx_tool_waiting tool ->
      Some (Say.make ~ko:("도구 결과 대기 · " ^ tool) ~en:("Waiting for tool result · " ^ tool))
  | Tx_streaming -> Some (Say.make ~ko:"답변 중" ~en:"Answering")
  | Tx_turn_running { label; _ } -> Some label
  | Tx_confirming -> Some (Say.make ~ko:"전송 확인 중" ~en:"Confirming")
  | Tx_interrupting -> Some (Say.make ~ko:"중단 요청 중" ~en:"Interrupting")
  | Tx_failed _ -> Some (Say.make ~ko:"전송 실패" ~en:"Send failed")

let activity_spinner = [| "⠋"; "⠙"; "⠚"; "⠒"; "⠲"; "⠴"; "⠦"; "⠇" |]

(* Collect UTF-8 scalar boundary offsets [0; b1; ...; String.length s] so
   animated highlight slicing never splits multi-byte Hangul/UTF-8 scalars. *)
let utf8_scalar_offsets s =
  let len = String.length s in
  let rec loop i acc =
    if i >= len then Array.of_list (List.rev (len :: acc))
    else
      let d = String.get_utf_8_uchar s i in
      let step = Int.max 1 (Uchar.utf_decode_length d) in
      loop (Int.min len (i + step)) (i :: acc)
  in
  loop 0 []

let activity_runs ~theme ~bg ~lang ~animate (glyph, tone, detail) =
  let emphasis = Typography.status ~bg ~bold:true theme tone in
  let marker = emphasis, Glyph.to_utf8 glyph ^ " " in
  let detail = Say.resolve lang detail in
  (match glyph with
   | Glyph.Live_working_frame frame ->
       let frame = Int.max 0 frame mod Array.length activity_spinner in
       let marker = emphasis, activity_spinner.(frame) ^ " " in
       let label = Say.resolve lang Say.Common.working in
       let name =
         if animate then
           let offsets = utf8_scalar_offsets label in
           let n_scalars = Array.length offsets - 1 in
           if n_scalars <= 0 then [ emphasis, label ]
           else
             let cursor = frame mod n_scalars in
             let b0 = offsets.(cursor) in
             let b1 = offsets.(cursor + 1) in
             let total = String.length label in
             [ emphasis, String.sub label 0 b0;
               Typography.anchor ~bg ~underline:true theme,
               String.sub label b0 (b1 - b0);
               emphasis, String.sub label b1 (total - b1) ]
         else [ emphasis, label ]
       in
       marker :: (name @ [ Typography.status ~bg theme tone, Typography.sep_dot ^ detail ])
   | Glyph.Check_mark -> [ marker; emphasis, detail ]
   | _ -> [ marker; Typography.primary ~bg theme, detail ]) [@warning "-4"]

let draw_activity_runs grid ~(rect : Rect.t) runs =
  ignore
    (List.fold_left (fun x (style, text) ->
       let max_width = Rect.right rect - x in
       if max_width <= 0 || String.equal text "" then x
       else
         x + Cell_grid.put_text ~clip:rect grid ~x ~y:rect.y ~style
               (Grapheme.truncate_to_width ~max_width text))
       rect.x runs)

let pending_tx_badge state =
  pending_tx_label state
  |> Option.map (fun label ->
         let glyph, tone =
           match state with
           | Tx_thinking -> (Glyph.Ai_spark, Theme.Status_ai)
           | Tx_tool_running _ | Tx_tool_waiting _
           | Tx_turn_running { kind = Turn_kind_tool; _ } ->
               (Glyph.Tool_square, Theme.Status_active)
           | Tx_failed _ -> (Glyph.Live_failing, Theme.Status_critical)
           | Tx_interrupting -> (Glyph.Live_paused, Theme.Status_attention)
           | Tx_awaiting_turn -> (Glyph.Live_idle, Theme.Status_active)
           | Tx_queued | Tx_queued_count _
           | Tx_turn_running { kind = Turn_kind_attention; _ } ->
               (Glyph.Live_working, Theme.Status_attention)
           | Tx_turn_running { kind = Turn_kind_active; _ }
           | Tx_idle | Tx_sending | Tx_streaming | Tx_confirming ->
               (Glyph.Live_working, Theme.Status_active)
         in
         (glyph, tone, label))

let is_voice_active = function
  | Voice_off -> false
  | Voice_recording _ | Voice_transcribing -> true

let has_attachment_tray (st : state) =
  st.attachments <> [] || st.uploading_count > 0

let resolve_mode ~breakpoint (st : state) =
  let has_draft = String.length st.draft > 0 || has_attachment_tray st in
  let voice_on = is_voice_active st.voice in
  let has_pending = not (equal_pending_tx st.pending_tx Tx_idle) in
  match breakpoint with
  | Layout.Compact ->
      if (not st.focused) && (not has_draft) && (not voice_on) && not has_pending
      then Auto_folded_pill
      else if
        st.focused || String.contains st.draft '\n' || voice_on
        || has_attachment_tray st
      then Expanded_multiline
      else Collapsed_bar
  | Layout.Wide | Layout.Standard ->
      if
        st.focused || String.contains st.draft '\n' || voice_on
        || has_attachment_tray st
      then Expanded_multiline
      else Collapsed_bar
  | Layout.Micro -> Collapsed_bar

let expanded_height ~max_height ~draft ~voice_active ~has_tray =
  let cap = Int.max 1 (Int.min 6 max_height) in
  let draft_lines = List.length (String.split_on_char '\n' draft) in
  let extra = Bool.to_int voice_active + Bool.to_int has_tray in
  Int.max 2 (Int.min cap (draft_lines + 1 + extra))

let desired_height ~breakpoint ~max_height (st : state) =
  match resolve_mode ~breakpoint st with
  | Auto_folded_pill -> 0
  | Collapsed_bar -> 1
  | Expanded_multiline ->
      expanded_height ~max_height ~draft:st.draft
        ~voice_active:(is_voice_active st.voice)
        ~has_tray:(has_attachment_tray st)

let folded_footer_pill ~lang (st : state) =
  let hint = Say.resolve lang (Say.make ~ko:"[i] 입력" ~en:"[i] write") in
  Printf.sprintf "%s @%s %s" (Glyph.to_utf8 Glyph.Prompt_caret) st.target_keeper hint

(* Braille symmetric waveform masks (0..4 vertical amplitude centered/bottom-up). *)
let wave_left = [| 0x40; 0x40; 0x44; 0x46; 0x47 |]
let wave_right = [| 0x80; 0x80; 0xA0; 0xB0; 0xB8 |]

let level_to_dots v =
  let clamped = if not (Float.is_finite v) then 0.0 else Float.max 0.0 (Float.min 1.0 v) in
  Int.max 0 (Int.min 4 (int_of_float (Float.round (clamped *. 4.0))))

let render_voice_waveform ?clip grid ~x ~y ~width ~(theme : Theme.t) ~bg levels =
  if width <= 0 then 0
  else
    let n = Array.length levels in
    let subcols = width * 2 in
    let sample_at idx =
      if n = 0 then 0.0
      else
        let src = (idx * n) / subcols in
        levels.(Int.max 0 (Int.min (n - 1) src))
    in
    for c = 0 to width - 1 do
      let l = sample_at (2 * c) in
      let r = sample_at ((2 * c) + 1) in
      let mask = wave_left.(level_to_dots l) lor wave_right.(level_to_dots r) in
      let peak = Float.max l r in
      let fg = Color.of_rgb (Theme.gradient_sample theme Theme.Warm_flow peak) in
      let style = Style.make ~fg ~bg () in
      Cell_grid.put_braille ?clip grid ~x:(x + c) ~y ~style mask
    done;
    width

(* What completes the draft, then what it does. The chosen row has a rail and
   the selection's background. *)
let draw_popup_row grid ~(inner : Rect.t) ~(theme : Theme.t) ~y ~chosen item =
  let bg = Color.of_rgb (if chosen then theme.selection_bg else theme.surface_2) in
  let label_style =
    if chosen then Typography.primary ~bg theme else Typography.structure ~bg theme
  in
  let clip = Rect.make ~x:inner.x ~y ~w:inner.w ~h:1 in
  Cell_grid.fill_rect ~clip:inner grid ~rect:clip ~style:label_style ();
  if chosen then
    Cell_grid.put_glyph ~clip grid ~x:inner.x ~y
      ~style:(Typography.accent ~bg ~bold:true theme)
      Glyph.Left_rail;
  let room x = Int.max 0 (Rect.right inner - x - 1) in
  let put x ~max_width style text =
    x
    + Cell_grid.put_text ~clip grid ~x ~y ~style
        (Grapheme.truncate_to_width ~max_width text)
  in
  let trigger_x = inner.x + 2 in
  let label_x =
    put trigger_x
      ~max_width:(Int.min (room trigger_x) (Int.max 8 (inner.w / 2)))
      (if chosen then Typography.anchor ~bg theme
       else Typography.accent ~bg ~bold:true theme)
      item.trigger
    + 2
  in
  if room label_x > 0 then begin
    let detail_x = put label_x ~max_width:(room label_x) label_style item.label in
    match item.detail with
    | Some detail when room detail_x > 4 ->
        ignore
          (put detail_x ~max_width:(room detail_x) (Typography.whisper ~bg theme)
             (Typography.sep_dot ^ detail))
    | Some _ | None -> ()
  end

let draw_popup grid ~(anchor : Rect.t) ~(theme : Theme.t) ~lang (popup : popup) =
  let draw_items ~title ~items ~selected =
    let items = Array.of_list items in
    let count = Array.length items in
    let rows = Int.min 8 (Int.min count (anchor.y - 2)) in
    if rows <= 0 || anchor.w < 12 then None
    else begin
      let selected =
        Option.map (Masc_tui_core.Text_util.clamp_index count) selected
      in
      let h = rows + 2 in
      let rect =
        Rect.make ~x:anchor.x ~y:(anchor.y - h)
          ~w:(Int.min anchor.w (Int.max 44 (anchor.w * 3 / 4)))
          ~h
      in
      let position index : Card.badge =
        {
          glyph = None;
          text = Printf.sprintf "%d/%d" (index + 1) count;
          tone = Some Theme.Status_active;
        }
      in
      let inner =
        Card.draw grid ~rect ~theme
          {
            (Card.default_spec ~title:(Say.resolve lang title)) with
            badge = Option.map position selected;
            footer_hint =
              Some
                (Say.resolve lang
                   (Say.make ~ko:"↑↓ 선택 · Tab 완성 · Enter 실행 · Esc 닫기"
                      ~en:"↑↓ Select · Tab Complete · Enter Run · Esc Close"));
            focused = true;
            elevated = true;
          }
      in
      let first =
        match selected with
        | Some index -> Int.max 0 (index - rows + 1)
        | None -> 0
      in
      for row = 0 to rows - 1 do
        let index = first + row in
        draw_popup_row grid ~inner ~theme ~y:(inner.y + row)
          ~chosen:(Option.equal Int.equal (Some index) selected)
          items.(index)
      done;
      Some rect
    end
  in
  match popup with
  | Popup_none -> None
  | Popup_slash { query; items; selected } ->
      draw_items ~items ~selected
        ~title:
          (Say.make
             ~ko:(Printf.sprintf "슬래시 명령 /%s" query)
             ~en:(Printf.sprintf "Slash Commands /%s" query))
  | Popup_mention { query; items; selected } ->
      draw_items ~items ~selected
        ~title:
          (Say.make
             ~ko:(Printf.sprintf "엔티티 멘션 @%s" query)
             ~en:(Printf.sprintf "Mention @%s" query))

(* One composer on the screen and the inks all its parts share. *)
type canvas = {
  grid : Cell_grid.t;
  rect : Rect.t;
  theme : Theme.t;
  lang : Say.lang;
  writing : bool;  (** the composer and the terminal both have the focus *)
  bg : Color.t;
  caret : Style.t;
  target : Style.t;
  input : Style.t;
  hint : Style.t;
}

let canvas grid ~(rect : Rect.t) ~(theme : Theme.t) ~lang ~terminal_focused
    ~focused =
  let writing = focused && terminal_focused in
  let bg = Color.of_rgb (if writing then theme.surface_2 else theme.surface_1) in
  let accent = Typography.accent ~bg ~bold:true theme in
  let away = Typography.structure ~bg theme in
  {
    grid;
    rect;
    theme;
    lang;
    writing;
    bg;
    caret = (if terminal_focused then accent else away);
    target =
      (if writing then accent
       else if terminal_focused then Typography.primary ~bg ~bold:true theme
       else away);
    input =
      (if writing then Style.make ~fg:(Color.of_rgb theme.text_bright) ~bg ()
       else Typography.primary ~bg theme);
    hint = Typography.whisper ~bg theme;
  }

let text_x c = c.rect.x + 2
let row c y = Rect.make ~x:c.rect.x ~y ~w:c.rect.w ~h:1

let cursor_at c ~x ~y =
  if c.writing then
    {
      Presenter.x = Int.min (Rect.right c.rect - 1) x;
      y;
      visible = true;
      shape = Presenter.Bar;
    }
  else Presenter.hidden_cursor

(* The caret and the Keeper's name open the first row. Answers the column
   after them. *)
let draw_target c target_keeper =
  let y = c.rect.y in
  let put x style text = x + Cell_grid.put_text ~clip:(row c y) c.grid ~x ~y ~style text in
  let max_width =
    if c.rect.w >= 24 then Int.max 8 (Int.min 28 (c.rect.w / 3))
    else Int.max 4 (c.rect.w / 2)
  in
  let name = Grapheme.truncate_to_width ~max_width ("@" ^ target_keeper) in
  let after_caret =
    put (text_x c) c.caret (Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
  in
  put after_caret c.target (name ^ " ")

(* Send and editing shortcuts are shown in the footer. *)
let badges c ~show_pending_tx (st : state) =
  let bold = Typography.status ~bg:c.bg ~bold:true c.theme in
  let pending =
    if show_pending_tx then
      Option.map
        (fun (glyph, tone, label) ->
          (Glyph.to_utf8 glyph ^ " " ^ Say.resolve c.lang label, bold tone))
        (pending_tx_badge st.pending_tx)
    else None
  in
  let drafts =
    if st.draft_count_other_keepers > 0 then
      Some
        ( Say.resolve c.lang
            (Say.make
               ~ko:(Printf.sprintf "초안 %d" st.draft_count_other_keepers)
               ~en:(Printf.sprintf "drafts %d" st.draft_count_other_keepers)),
          bold Theme.Status_attention )
    else None
  in
  Option.to_list pending @ Option.to_list drafts

(* At the right end of the first row, when they fit beside what ends at
   [after]. Answers the columns the draft cannot use. *)
let draw_badges c ~after badges =
  let y = c.rect.y in
  let gap = 2 in
  let margin = if c.rect.w >= 32 then 1 else 0 in
  let width =
    List.fold_left
      (fun width (text, _) -> width + Grapheme.display_width text + gap)
      0 badges
  in
  let left = Rect.right c.rect - margin - width + gap in
  if width = 0 || left <= after + 4 then 0
  else begin
    ignore
      (List.fold_left
         (fun x (text, style) ->
           x + Cell_grid.put_text ~clip:(row c y) c.grid ~x ~y ~style text + gap)
         left badges);
    width + margin
  end

(* On the last row, or after [after] when there is only one. Answers the rows
   the draft cannot use. *)
let draw_voice c ~after voice =
  let own_row = c.rect.h >= 2 in
  let x = if own_row then text_x c else after in
  let y = if own_row then c.rect.y + c.rect.h - 1 else c.rect.y in
  let clip = Rect.make ~x ~y ~w:(Int.max 0 (Rect.right c.rect - x)) ~h:1 in
  let say style text =
    Cell_grid.put_text ~clip c.grid ~x ~y ~style (Say.resolve c.lang text)
  in
  match voice with
  | Voice_off -> 0
  | Voice_recording { levels; elapsed_s } ->
      let dot = Glyph.to_utf8 Glyph.Live_working in
      let label_width =
        say
          (Typography.status ~bg:c.bg ~bold:true c.theme Theme.Status_critical)
          (Say.make
             ~ko:(Printf.sprintf "%s 음성 녹음 %.1fs " dot elapsed_s)
             ~en:(Printf.sprintf "%s REC %.1fs " dot elapsed_s))
      in
      ignore
        (render_voice_waveform ~clip c.grid ~x:(x + label_width) ~y
           ~width:(Int.max 0 (Int.min 28 (clip.w - label_width - 1)))
           ~theme:c.theme ~bg:c.bg levels);
      Bool.to_int own_row
  | Voice_transcribing ->
      let turning = Glyph.to_utf8 Glyph.Transport_reconnecting in
      ignore
        (say
           (Typography.status ~bg:c.bg ~italic:true c.theme Theme.Status_active)
           (Say.make ~ko:(turning ^ " 음성 인식 중…") ~en:(turning ^ " Transcribing…")));
      Bool.to_int own_row

(* The draft beside the Keeper's name, on a composer of one row. *)
let draw_one_line c ~x ~reserved ~cursor (st : state) =
  let y = c.rect.y in
  let max_width = Int.max 0 (Rect.right c.rect - x - reserved) in
  let put style text =
    ignore (Cell_grid.put_text ~clip:(row c y) c.grid ~x ~y ~style text)
  in
  let cursor_column =
    if String.equal st.draft "" then begin
      put c.hint
        (Grapheme.truncate_to_width ~max_width
           (Say.resolve c.lang
              (Say.make ~ko:"i 입력 · / 명령 · @ 멘션 · V 음성"
                 ~en:"i write · / cmd · @ mention · V voice")));
      0
    end
    else
      let line =
        match String.index_opt st.draft '\n' with
        | Some newline -> String.sub st.draft 0 newline
        | None -> st.draft
      in
      let shown, column =
        if st.focused then Composer_line.pan ~max_width ~cursor_byte:cursor line
        else (Grapheme.truncate_to_width ~max_width line, 0)
      in
      put c.input shown;
      column
  in
  if max_width = 0 then Presenter.hidden_cursor
  else cursor_at c ~x:(x + cursor_column) ~y

(* Each chip needs some columns to say anything; one that lacks them is left
   out and the next may still fit. *)
let draw_attachments c ~y (st : state) =
  let chip ~least ~style x text =
    let max_width = Rect.right c.rect - 1 - x in
    if max_width < least then x
    else
      x
      + Cell_grid.put_text ~clip:(row c y) c.grid ~x ~y ~style
          (Grapheme.truncate_to_width ~max_width text)
      + 1
  in
  let file = chip ~least:6 ~style:(Typography.accent ~bg:c.bg ~bold:true c.theme) in
  let after_files = List.fold_left file (text_x c) st.attachments in
  let after_uploads =
    if st.uploading_count > 0 then
      chip ~least:8
        ~style:(Typography.status ~bg:c.bg ~italic:true c.theme Theme.Status_active)
        after_files
        (Say.resolve c.lang
           (Say.make
              ~ko:(Printf.sprintf "업로드 중(%d)…" st.uploading_count)
              ~en:(Printf.sprintf "Uploading(%d)…" st.uploading_count)))
    else after_files
  in
  if st.attachments <> [] then
    ignore
      (chip ~least:12 ~style:c.hint after_uploads
         (Say.resolve c.lang
            (Say.make ~ko:"· /detach 또는 Backspace 제거"
               ~en:"· /detach or Backspace to remove")))

(* The draft on [rows] rows of its own, scrolled so that the cursor's line is
   among them. *)
let draw_lines c ~top ~rows ~cursor (st : state) =
  let x = text_x c in
  let max_width = Int.max 1 (c.rect.w - 2) in
  let put y style text =
    ignore (Cell_grid.put_text ~clip:(row c y) c.grid ~x ~y ~style text)
  in
  if String.equal st.draft "" then begin
    put top c.hint
      (Grapheme.truncate_to_width ~max_width
         (Say.resolve c.lang
            (Say.make ~ko:"메시지를 입력하세요…" ~en:"Type a message…")));
    cursor_at c ~x ~y:top
  end
  else begin
    let lines = Array.of_list (String.split_on_char '\n' st.draft) in
    let cursor_line, cursor_byte = Composer_line.locate st.draft ~cursor in
    let first = Int.max 0 (cursor_line - rows + 1) in
    let unfocused line = Grapheme.truncate_to_width ~max_width line in
    let shown, cursor_column =
      if st.focused then
        Composer_line.pan ~max_width ~cursor_byte lines.(cursor_line)
      else (unfocused lines.(cursor_line), 0)
    in
    for index = first to Int.min (first + rows) (Array.length lines) - 1 do
      put (top + index - first) c.input
        (if Int.equal index cursor_line then shown else unfocused lines.(index))
    done;
    cursor_at c ~x:(x + cursor_column) ~y:(top + cursor_line - first)
  end

let draw ?(show_pending_tx = true) ?(terminal_focused = true) grid
    ~(rect : Rect.t) ~(theme : Theme.t) ~lang ~breakpoint (st : state) =
  match resolve_mode ~breakpoint st with
  | Auto_folded_pill -> Presenter.hidden_cursor
  | Collapsed_bar | Expanded_multiline when Rect.is_empty rect ->
      Presenter.hidden_cursor
  | (Collapsed_bar | Expanded_multiline) as mode ->
      let c = canvas grid ~rect ~theme ~lang ~terminal_focused ~focused:st.focused in
      Cell_grid.fill_rect ~clip:rect grid ~rect ~style:c.input ();
      if c.writing then
        Card.draw_left_rail ~bg:c.bg grid ~x:rect.x ~y:rect.y ~h:rect.h ~theme;
      let after = draw_target c st.target_keeper in
      let reserved = draw_badges c ~after (badges c ~show_pending_tx st) in
      let voice_rows = draw_voice c ~after st.voice in
      let cursor = Masc_tui_core.Text_util.clamp_utf8_cursor st.draft st.cursor in
      if rect.h = 1 && is_voice_active st.voice then Presenter.hidden_cursor
      else if rect.h = 1 || equal_mode mode Collapsed_bar then
        draw_one_line c ~x:after ~reserved ~cursor st
      else begin
        let below_name = rect.h - 1 - voice_rows in
        let tray = has_attachment_tray st && below_name >= 2 in
        if tray then draw_attachments c ~y:(rect.y + below_name) st;
        let rows = below_name - Bool.to_int tray in
        if rows <= 0 then Presenter.hidden_cursor
        else draw_lines c ~top:(rect.y + 1) ~rows ~cursor st
      end
