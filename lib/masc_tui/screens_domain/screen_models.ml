open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
open Screen_models_line
module T = Screen_models_text
module Paint = Screen_models_paint

type look = {
  theme : Theme.t;
  lang : Say.lang;
  clock : Models_words.clock;
  is_focused : bool;
}

(* {1 The words at the top and at the bottom} *)

let sentence_gap = 2

(* A sentence stays whole on a line when it fits one, and goes on below when it
   does not. *)
let flowed ~width sentences =
  let width_of line =
    List.fold_left
      (fun w (_, words) -> w + sentence_gap + Grapheme.display_width words)
      (-sentence_gap) line
  in
  let lines, last =
    List.concat_map
      (fun (ink, words) -> List.map (fun words -> (ink, words)) (T.wrap ~width words))
      sentences
    |> List.fold_left
         (fun (lines, line) part ->
           let longer = line @ [ part ] in
           if line = [] || width_of longer <= width then (lines, longer)
           else (lines @ [ line ], [ part ]))
         ([], [])
  in
  if last = [] then lines else lines @ [ last ]

(* What is left of a line for its words. *)
let words_width width = width - margin - 2

let sentence_ink ({ urgent; _ } : Models_sentence.t) : T.ink = if urgent then Resting else Plain

(* On more than one line, what needs a person comes before the rest. *)
let headline look ~width settings =
  let flow sentences =
    flowed ~width:(words_width width)
      (List.map
         (fun (s : Models_sentence.t) -> (sentence_ink s, Say.resolve look.lang s.says))
         sentences)
  in
  let sentences = Models_headline.everybody settings in
  let lines =
    match sentences, flow sentences with
    | first :: rest, _ :: _ :: _ ->
        let urgent, others =
          List.partition (fun (s : Models_sentence.t) -> s.urgent) rest
        in
        flow ((first :: urgent) @ others)
    | _, lines -> lines
  in
  List.map
    (fun line ->
      T.line
        (T.gap margin
        :: List.concat_map (fun (ink, words) -> [ T.text ink words; T.gap sentence_gap ]) line))
    lines

let key_gap = 3

(* The keys with what they do, over as many lines as they need. *)
let key_rows look ~width hints =
  let width_of (key, says) = Grapheme.display_width key + 1 + Grapheme.display_width says in
  let rows, last, _ =
    List.fold_left
      (fun (rows, row, used) (key, says) ->
        let hint = (key, Say.resolve look.lang says) in
        let longer = used + key_gap + width_of hint in
        if row = [] then (rows, [ hint ], width_of hint)
        else if longer > width then (rows @ [ row ], [ hint ], width_of hint)
        else (rows, row @ [ hint ], longer))
      ([], [], 0) hints
  in
  if last = [] then rows else rows @ [ last ]

let key_line row =
  T.line
    (T.gap margin
    :: List.concat_map
         (fun (key, says) ->
           [ T.text Title key; T.gap 1; T.text Soft says; T.gap key_gap ])
         row)

let notice_lines look ~width sentences =
  List.concat_map
    (fun (s : Models_sentence.t) ->
      let ink = sentence_ink s in
      List.map
        (fun words -> (ink, words))
        (T.wrap ~width:(words_width width) (Say.resolve look.lang s.says)))
    sentences

let words_line (ink, words) = T.line [ T.gap margin; T.text ink words ]

let shortened ~width (ink, words) =
  (ink, T.with_ellipsis ~width:(words_width width) words)

(* {1 The two shapes of the lower part} *)

let above_keys ~airy = if airy then 3 else 2
let key_lines = 2

(* The keys of the line the person is on, and under them those of the whole
   screen. When the first ones take more than a line, the others go on behind
   them. *)
let keys look ~width ({ here; anywhere } : Models_keys.hints) =
  let rows = key_rows look ~width in
  let all =
    match rows here with
    | [] -> [] :: rows anywhere
    | [ row ] -> row :: rows anywhere
    | _ :: _ :: _ -> rows (here @ anywhere)
  in
  List.map key_line (List.take key_lines all)

(* What the last change did takes more of the list while it is said, up to this
   many lines. *)
let most_notice = 8

(* Of the line the person is on: what the last change did, or else what the line
   has no room for. What is left of the room stands between the list and the words,
   and when the screen is [parted] there is always some. *)
let strip look ~width ~airy ~parted (settings : Wire_models.t) (store : Models_store.t) =
  let notice =
    notice_lines look ~width (Models_notice.of_store ~clock:look.clock store)
    |> T.cut_off most_notice (shortened ~width)
    |> List.map words_line
  in
  let room = Int.max (above_keys ~airy) (List.length notice) in
  let about =
    let ink, says =
      match store.place.row with
      | Some row -> (T.Soft, Models_about.line ~clock:look.clock settings row)
      (* There is nothing to choose before the first account, and a key that needs a
         choice has said this already. *)
      | None when settings.services = [] || Option.is_some store.told -> (T.Resting, [])
      | None -> (T.Resting, [ Models_words.choose_again ])
    in
    List.map (Say.resolve look.lang) says
    |> T.whole_sentences (room - List.length notice) ~width:(words_width width)
    |> List.map (fun words -> words_line (ink, words))
  in
  let words = notice @ about in
  let left = room - List.length words + (if parted then 1 else 0) in
  List.init left (fun _ -> T.line [])
  @ words
  @ keys look ~width:(words_width width) (Models_keys.hints store)

let least_list = 4
let least_items = 4

let paint_sheet grid ~(rect : Rect.t) look (view : view) (store : Models_store.t) panel =
  let { Screen_models_window.head; items; cursor; foot } =
    Screen_models_sheet.window { view with width = rect.w - 1 } store panel
  in
  let refused =
    notice_lines look ~width:rect.w (Models_notice.in_panel view.settings store)
    |> List.map words_line
  in
  let hints = key_rows look ~width:(words_width rect.w) (Models_keys.hints store).here in
  let keys = List.map key_line (List.take key_lines hints) in
  let most = Int.max 1 (rect.h - least_list) in
  (* The keys stay when there is no room for everything that is said. *)
  let said =
    most - List.length head - List.length keys - Int.min 1 (List.length items)
  in
  let foot = List.take (Int.max 0 said) (refused @ foot) @ keys in
  let fixed = List.length head + List.length foot in
  let usual = Int.max (rect.h * 2 / 3) (rect.h - 16) in
  let room = Int.min (most - fixed) (Int.max least_items (usual - fixed)) in
  let shown =
    if items = [] then 0 else Int.max 1 (Int.min (List.length items) room)
  in
  let height = Int.min most (fixed + shown) in
  let sheet = Rect.make ~x:rect.x ~y:(Rect.bottom rect - height) ~w:rect.w ~h:height in
  let theme = look.theme in
  let bg = theme.surface_1 in
  Paint.fill grid sheet ~theme ~bg;
  Paint.lines grid ~rect:sheet ~theme ~bg head;
  let list = Rect.make ~x:sheet.x ~y:(sheet.y + List.length head) ~w:sheet.w ~h:shown in
  Paint.list grid ~rect:list ~theme ~bg ~is_focused:look.is_focused ~near:cursor
    ~chosen:cursor items;
  Paint.lines grid
    ~rect:(Rect.make ~x:sheet.x ~y:(Rect.bottom list) ~w:sheet.w ~h:(height - (Rect.bottom list - sheet.y)))
    ~theme ~bg foot;
  height

(* {1 The screen} *)

let two_columns = 160
let airy_height = 34

(* A lower screen needs each of its lines for the list. *)
let parted_height = 28
let column_gap = 3

(* The parts one under the other. *)
let paint_column grid ~rect look ~is_focused (store : Models_store.t) parts =
  let is_at at (line : line) =
    match line.row, at with
    | Some row, Some at -> Models_rows.equal row at
    | (Some _ | None), (Some _ | None) -> false
  in
  let is_near = is_at (Models_store.near store) in
  let blank = { row = None; text = T.line [] } in
  let lines, part =
    List.fold_left
      (fun (above, part) lines ->
        let above = if above = [] || lines = [] then above else above @ [ blank ] in
        (above @ lines, if List.exists is_near lines then List.length above else part))
      ([], 0) parts
  in
  Paint.list grid ~part ~rect ~theme:look.theme ~bg:look.theme.surface_0 ~is_focused
    ~near:(List.find_index is_near lines)
    ~chosen:(List.find_index (is_at store.place.row) lines)
    (List.map (fun (line : line) -> line.text) lines)

let paint_lists grid ~(rect : Rect.t) look ~is_focused view (store : Models_store.t) =
  let paint rect parts = paint_column grid ~rect look ~is_focused store parts in
  if rect.w < two_columns then
    let view = { view with width = rect.w - 1 } in
    paint rect
      [
        Screen_models_orders.lines view; Screen_models_accounts.lines view;
        Screen_models_jobs.lines view;
      ]
  else
    let half = (rect.w - column_gap) / 2 in
    let view = { view with width = half - 1 } in
    let left = Rect.make ~x:rect.x ~y:rect.y ~w:half ~h:rect.h in
    let right = Rect.make ~x:(Rect.right rect - half) ~y:rect.y ~w:half ~h:rect.h in
    paint left [ Screen_models_orders.lines view ];
    paint right [ Screen_models_accounts.lines view; Screen_models_jobs.lines view ]

let words_alone grid ~(rect : Rect.t) look says =
  let theme = look.theme in
  let line (ink, says) =
    match T.wrap ~width:(words_width rect.w) (Say.resolve look.lang says) with
    | [] -> [ T.line [] ]
    | lines -> List.map (fun words -> T.line [ T.gap margin; T.text ink words ]) lines
  in
  Paint.lines grid ~rect:(Rect.inset ~top:1 rect) ~theme ~bg:theme.surface_0
    (List.concat_map line says)

let halted settings =
  match Models_headline.halted settings with
  | [] -> []
  | _ :: _ as why ->
      List.map (fun (it : Models_sentence.t) -> (sentence_ink it, it.says)) why
      @ [ (T.Plain, Say.literal "") ]

(* Before the first account. *)
let no_account =
  [
    (T.Title, Say.make ~ko:"아직 연결한 모델 계정이 없습니다" ~en:"No model account is connected yet");
    (T.Plain, Say.literal "");
    ( T.Plain
    , Say.make
        ~ko:
          "Claude Code나 Codex 같은 구독, 또는 API 키를 하나 연결하면 Keeper가 답할 수 있습니다."
        ~en:
          "Connect a subscription such as Claude Code or Codex, or an API key, and your \
           Keepers can answer." );
    (T.Plain, Say.literal "");
    ( T.Accent
    , Say.make ~ko:"a를 눌러 모델 계정을 연결하세요." ~en:"Press a to connect a model account." );
  ]

let draw_settings grid ~(rect : Rect.t) look (settings : Wire_models.t) (store : Models_store.t)
    =
  let theme = look.theme in
  let airy = rect.h >= airy_height in
  let has_accounts = settings.services <> [] in
  let view =
    {
      settings;
      folds = store.place.folds;
      refused = Models_notice.beside store;
      clock = look.clock;
      lang = look.lang;
      width = rect.w - 1;
      airy;
    }
  in
  let head = if has_accounts then headline look ~width:rect.w settings else [] in
  let head = if airy && has_accounts then head @ [ T.line [] ] else head in
  let head_h = List.length head in
  Paint.lines grid ~rect:(Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:head_h) ~theme
    ~bg:theme.surface_0 head;
  let below = Rect.inset ~top:head_h rect in
  let panel = Option.map snd (Models_store.over store) in
  let lower =
    match panel with
    | Some panel -> paint_sheet grid ~rect:below look view store panel
    | None ->
        let parted = rect.h >= parted_height in
        let lines = strip look ~width:rect.w ~airy ~parted settings store in
        let height = Int.min below.h (List.length lines) in
        let strip = Rect.make ~x:rect.x ~y:(Rect.bottom rect - height) ~w:rect.w ~h:height in
        Paint.fill grid strip ~theme ~bg:theme.surface_1;
        Paint.lines grid ~rect:strip ~theme ~bg:theme.surface_1 lines;
        height
  in
  let list = Rect.make ~x:rect.x ~y:below.y ~w:rect.w ~h:(below.h - lower) in
  if has_accounts then
    paint_lists grid ~rect:list look
      ~is_focused:(look.is_focused && Option.is_none panel)
      view store
  else words_alone grid ~rect:list look (halted settings @ no_account)

let draw grid ~rect look (store : Models_store.t) =
  if not (Rect.is_empty rect) then begin
    Paint.fill grid rect ~theme:look.theme ~bg:look.theme.surface_0;
    match store.settings with
    | Value { data = settings; _ } -> draw_settings grid ~rect look settings store
    | Loading _ | Unreported ->
        words_alone grid ~rect look
          [
            ( Faint
            , Say.make ~ko:"모델 설정을 읽는 중입니다." ~en:"Reading the model settings." );
          ]
    | Absent ->
        words_alone grid ~rect look
          [
            ( Resting
            , Say.make ~ko:"모델 설정을 읽지 못했습니다." ~en:"Could not read the model settings." );
          ]
    | Failed { reason; _ } ->
        words_alone grid ~rect look
          [
            ( Resting
            , Say.make ~ko:"모델 설정을 읽지 못했습니다." ~en:"Could not read the model settings." );
            (Soft, Say.literal reason);
            (Plain, Say.literal "");
            (Accent, Say.make ~ko:"r 을 눌러 다시 읽으세요." ~en:"Press r to read again.");
          ]
  end
