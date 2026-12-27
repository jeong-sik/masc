open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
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

let card_spec (model : Model.t) ~threads ~wide ~has_keys : Card.spec =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  let title = say ~ko:"월드 Pulse · 인기 토론" ~en:"World Pulse · Hot Threads" in
  let count = Render_util.int_s (List.length threads) in
  let badge =
    if Observed.is_value model.knowledge.board then
      Some
        {
          Card.glyph = Some Glyph.Live_healthy;
          text = say ~ko:("인기순 · " ^ count) ~en:("Hot · " ^ count);
          tone = Some Theme.Status_active;
        }
    else None
  in
  let hotkey =
    if not has_keys then None
    else if wide then
      Some (say ~ko:"[Enter] 스레드 · [3] 지식" ~en:"[Enter] Thread · [3] Knowledge")
    else Some (say ~ko:"[3] 지식" ~en:"[3] Knowledge")
  in
  {
    (Card.default_spec ~title) with
    badge;
    hotkey;
    footer_hint =
      Option.map (Say.resolve model.lang)
        (Render_util.unread_board_note model.knowledge.board);
    focused = has_keys;
  }

let notice (model : Model.t) ~threads =
  let marked = Pulse_card.marked model in
  match model.knowledge.board with
  | Observed.Loading _ ->
      Some
        (Pulse_card.Quiet
           (marked Glyph.Transport_reconnecting ~ko:"신호 스레드 불러오는 중..."
              ~en:"Loading signal threads..."))
  | Observed.Failed failure ->
      Some
        (Pulse_card.Broken
           (match Observed.refusal_notice failure with
           | Some notice -> Say.resolve model.lang notice
           | None ->
               let reason = Chat_secrets.scrub_secrets_in_text failure.reason in
               marked Glyph.Live_failing ~ko:reason ~en:reason))
  | Observed.Absent | Observed.Unreported ->
      Some
        (Pulse_card.Quiet
           (marked Glyph.Live_idle ~ko:"Board 글 대기 중" ~en:"Awaiting Board posts"))
  | Observed.Value _ ->
      if List.is_empty threads then
        Some
          (Pulse_card.Quiet
             (marked Glyph.Live_idle ~ko:"활성 신호 스레드 없음"
                ~en:"No active signal threads"))
      else None

(* ---------- One thread ---------- *)

(* What stands at the right end: how many comments, and since when. Either can
   be empty. *)
type tail = { replies : string; age : string }

let tail_of (model : Model.t) (post : Wire_board.board_post) =
  let changed_at =
    match post.updated_at_unix with
    | Some at when at > post.created_at_unix -> at
    | Some _ | None -> post.created_at_unix
  in
  {
    replies =
      (if post.comment_count > 0 then Render_util.int_s post.comment_count ^ "c" else "");
    age =
      Option.value ~default:""
        (Format_val.format_relative_age ~now_unix:model.freshness.last_wall_unix
           ~at_unix:changed_at);
  }

let separator_of { replies; age } =
  if String.equal replies "" || String.equal age "" then "" else Typography.sep_dot

let tail_width tail =
  Grapheme.display_width (tail.replies ^ separator_of tail ^ tail.age)

(* Against the right end of [clip]. A part that would start at [after] or
   before it is left out, the comments first. *)
let draw_tail grid ~(clip : Rect.t) ~theme ~bg ~after tail =
  let put x style text =
    x
    + Cell_grid.put_text ~clip grid ~x ~y:clip.y ~style text
  in
  let age_x = Rect.right clip - Grapheme.display_width tail.age in
  let replies_x = Rect.right clip - tail_width tail in
  if age_x > after then ignore (put age_x (Typography.whisper ~bg theme) tail.age);
  if replies_x > after then
    let x = put replies_x (Typography.structure ~bg theme) tail.replies in
    ignore (put x (Typography.whisper ~bg ~italic:false theme) (separator_of tail))

(* The hearth, and how many posts the thread carries on from. Returns where
   the title starts. *)
let draw_origin grid ~(clip : Rect.t) ~(theme : Theme.t) ~bg (post : Wire_board.board_post) =
  let put x style text = Cell_grid.put_text ~clip grid ~x ~y:clip.y ~style text in
  let x = clip.x in
  let x =
    match post.hearth with
    | Some hearth when not (String.equal (String.trim hearth) "") ->
        let pill = Typography.structure ~bg:(Color.of_rgb theme.surface_2) ~bold:true theme in
        x + put x pill (" #" ^ Grapheme.truncate_to_width ~max_width:10 hearth ^ " ") + 1
    | Some _ | None -> x
  in
  match post.line with
  | Some { length; _ } ->
      x
      + put x (Typography.accent ~bg ~bold:true theme)
          ("[x" ^ Render_util.int_s length ^ "] ")
  | None -> x

(* Least width at which a title still says something. *)
let least_title_w = 4

let draw_title grid ~clip ~x ~w ~style title =
  if w >= least_title_w then Pulse_card.put grid ~clip ~x ~w ~style title

(* One row: the title, then the tail. *)
let draw_thread_line grid ~(clip : Rect.t) ~theme ~(row : Pulse_card.row) ~bright ~tail
    (post : Wire_board.board_post) =
  let bg = row.bg in
  let title_x = draw_origin grid ~clip ~theme ~bg post in
  let tail_x = Rect.right clip - tail_width tail in
  draw_title grid ~clip ~x:title_x ~w:(tail_x - title_x - 1)
    ~style:(if bright then Typography.anchor ~bg theme else Typography.primary ~bg theme)
    post.title;
  if tail_x > title_x then draw_tail grid ~clip ~theme ~bg ~after:title_x tail

let author_w = 20

(* Under the title: who wrote it, how it begins, and the tail. *)
let draw_excerpt grid ~(clip : Rect.t) ~(theme : Theme.t) ~tail
    (post : Wire_board.board_post) =
  let put x style text = x + Cell_grid.put_text ~clip grid ~x ~y:clip.y ~style text in
  let upright = Typography.whisper ~italic:false theme in
  draw_tail grid ~clip ~theme ~bg:(Color.of_rgb theme.surface_1) ~after:(clip.x + 8) tail;
  let limit = Int.max clip.x (Rect.right clip - tail_width tail - 2) in
  let x = clip.x + 1 in
  let x =
    put x (Typography.structure theme)
      (Grapheme.truncate_to_width
         ~max_width:(Int.min author_w (Int.max 0 (limit - x)))
         ("@" ^ post.author))
  in
  let w = limit - x - Grapheme.display_width Typography.sep_dot in
  if w > 6 then
    match one_line_excerpt_bounded ~max_width:w post.body with
    | "" -> ()
    | excerpt ->
        let x = put x upright Typography.sep_dot in
        Pulse_card.put grid ~clip ~x ~w ~style:(Typography.whisper theme) excerpt

(* ---------- The list ---------- *)

let draw_threads grid ~inner ~(content : Rect.t) ~theme ~(model : Model.t) ~threads ~has_keys
    =
  let total = List.length threads in
  let chosen = Text_util.clamp_index total model.knowledge.pulse_thread_index in
  (* With room, a thread takes two rows and a line under them. *)
  let with_excerpts = content.h >= 8 && content.w >= 48 in
  let room = Int.max 1 (if with_excerpts then content.h / 3 else content.h) in
  let first = Pulse_card.first_shown ~total ~room ~chosen in
  let bottom = Rect.bottom content in
  let line_at y = Rect.make ~x:content.x ~y ~w:content.w ~h:1 in
  let rec draw_from y index = function
    | post :: rest when y < bottom ->
        let row =
          Pulse_card.row grid ~inner ~theme ~y ~chosen:(Int.equal index chosen) ~has_keys
        in
        let tail = tail_of model post in
        let clip = line_at y in
        if with_excerpts && y + 1 < bottom then begin
          let bg = row.bg in
          let title_x = draw_origin grid ~clip ~theme ~bg post in
          draw_title grid ~clip ~x:title_x ~w:(Rect.right clip - title_x)
            ~style:(Typography.anchor ~bg theme) post.title;
          draw_excerpt grid ~clip:(line_at (y + 1)) ~theme ~tail post;
          let ruled = (not (List.is_empty rest)) && y + 4 <= bottom in
          if ruled then
            Card.draw_hairline ~pad_x:(content.x - inner.x) grid ~rect:inner ~y:(y + 2) ~theme;
          draw_from (if ruled then y + 3 else y + 2) (index + 1) rest
        end
        else begin
          draw_thread_line grid ~clip ~theme ~row ~bright:(row.focused || index = 0) ~tail post;
          draw_from (y + 1) (index + 1) rest
        end
    | _ :: _ | [] -> ()
  in
  draw_from content.y first (List.drop first threads)

let render_world_pulse_panel grid ~cache ~(rect : Rect.t) ~theme ~(model : Model.t) ~bp =
  if not (Rect.is_empty rect) then begin
    let has_keys = Pulse_card.has_keys model Model.Pulse_world in
    let threads = Knowledge_board_store.hottest_signal_threads model.knowledge in
    let inner =
      Card.draw ~cache grid ~rect ~theme
        (card_spec model ~threads ~wide:(rect.w >= 74) ~has_keys)
    in
    let content = Card.pad_inner ~pad_x:(Layout.card_pad_x_for_width bp inner.w) inner in
    if not (Rect.is_empty content) then
      match notice model ~threads with
      | Some notice -> Pulse_card.put_notice grid ~area:content ~theme notice
      | None -> draw_threads grid ~inner ~content ~theme ~model ~threads ~has_keys
  end
