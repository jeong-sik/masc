open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store
module Page = Queue_drawer_page

let bg (theme : Theme.t) = Color.of_rgb theme.surface_2

let style_of_tone (theme : Theme.t) tone =
  let bg = bg theme in
  match tone with
  | Page.Heading -> Typography.anchor ~bg theme
  | Page.Body -> Typography.primary ~bg theme
  | Page.Label -> Typography.structure ~bg theme
  | Page.Quiet -> Typography.whisper ~bg theme
  | Page.Accent -> Typography.accent ~bg ~bold:true theme
  | Page.Status status -> Typography.status ~bg ~bold:true theme status

let put grid ~(rect : Rect.t) ~style text =
  ignore
    (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:rect.y ~style
       (Grapheme.truncate_to_width ~max_width:rect.w text))

let draw_turn grid ~(rect : Rect.t) ~theme ~title ~keys =
  let keys_w = Grapheme.display_width keys in
  let title_w = Int.max 8 (rect.w - keys_w - 2) in
  put grid ~rect ~style:(style_of_tone theme Page.Heading)
    (Grapheme.truncate_to_width ~max_width:title_w title);
  if rect.w > keys_w + 10 then
    put grid
      ~rect:(Rect.make ~x:(Rect.right rect - keys_w) ~y:rect.y ~w:keys_w ~h:1)
      ~style:(style_of_tone theme Page.Accent) keys

let draw_row grid ~(rect : Rect.t) ~theme ~(model : Model.t) = function
  | Page.Blank -> ()
  | Page.Text (tone, text) -> put grid ~rect ~style:(style_of_tone theme tone) text
  | Page.Schedule schedule ->
      let tone, text = Queue_drawer_schedules.line schedule in
      put grid ~rect ~style:(style_of_tone theme tone) text
  | Page.Activity activity ->
      Composer.activity_runs ~theme ~bg:(bg theme) ~lang:model.lang
        ~animate:(not (Chat_live_phase.reduce_motion model))
        activity
      |> Composer.draw_activity_runs grid ~rect
  | Page.Turn { title; keys } -> draw_turn grid ~rect ~theme ~title ~keys
  | Page.Chart { spec; _ } ->
      ignore
        (Chart.draw grid ~rect ~theme ~caps:Presenter.default_capabilities
           ~lang:model.lang spec)
  | Page.Fills samples ->
      ignore
        (Chart.draw_sparkline_run ~clip:rect grid ~x:rect.x ~y:rect.y
           ~width:(Int.min rect.w (Array.length samples))
           ~theme ~bg:(bg theme) ~unicode:true ~gradient:Chart.Gradient.Thermal samples)

(* A chart that does not fit whole is left out; its rows stay blank. *)
let draw_rows grid ~(body : Rect.t) ~theme ~(model : Model.t) rows =
  let last = Queue_drawer.max_scroll body rows in
  let offset = Int.min last (Int.max 0 model.nav.queue_scroll_offset) in
  let rec draw y = function
    | row :: below when y < Rect.bottom body ->
        let h = Page.height row in
        if y >= body.y && y + h <= Rect.bottom body then
          draw_row grid ~rect:(Rect.make ~x:body.x ~y ~w:body.w ~h) ~theme ~model row;
        draw (y + h) below
    | [] | _ :: _ -> ()
  in
  draw (body.y - offset) rows

let tab_name = function
  | Nav.Drawer_queue -> Say.make ~ko:"작업 · 대기열" ~en:"Work & Queue"
  | Nav.Drawer_context -> Say.make ~ko:"컨텍스트 · 캐시" ~en:"Context Window & Cache"
  | Nav.Drawer_schedules -> Say.make ~ko:"예약" ~en:"Schedules"

let draw_tabs grid ~(rect : Rect.t) ~pad_x ~theme ~lang ~active_tab =
  let put x style text = x + Cell_grid.put_text ~clip:rect grid ~x ~y:rect.y ~style text in
  let draw x tab =
    let name = Say.resolve lang (tab_name tab) in
    let after =
      if Nav.equal_queue_context_tab tab active_tab then
        let x = put x (style_of_tone theme Page.Accent) (Glyph.to_utf8 Glyph.Left_rail ^ " ") in
        put x (Typography.anchor ~bg:(bg theme) ~underline:true theme) name
      else put x (style_of_tone theme Page.Label) name
    in
    after + 3
  in
  ignore (List.fold_left draw (rect.x + pad_x) Nav.all_queue_context_tabs : int)

let card_spec (model : Model.t) =
  let keeper = Render_util.display_target_keeper_of_model model in
  let title =
    Say.make
      ~ko:(Printf.sprintf "@%s 대기열 · 컨텍스트 · 예약" keeper)
      ~en:(Printf.sprintf "@%s Queue, Context & Schedules" keeper)
  in
  let keys =
    if Option.is_some (Queue_drawer_work.run_next model) then
      Say.make ~ko:"[n] 맨 앞으로 · [↑↓] 스크롤 · [ / ]·Tab 탭 · [Esc] 닫기"
        ~en:"[n] Prioritize · [↑↓] Scroll · [ / ]·Tab Tabs · [Esc] Close"
    else
      Say.make ~ko:"[↑↓] 스크롤 · [ / ]·Tab 탭 · [Esc] 닫기"
        ~en:"[↑↓] Scroll · [ / ]·Tab Tabs · [Esc] Close"
  in
  {
    (Card.default_spec ~title:(Say.resolve model.lang title)) with
    hotkey = Some (Say.resolve model.lang keys);
    focused = true;
    elevated = true;
  }

let render_queue_context_drawer grid ~cache ~rect ~theme ~(model : Model.t) ~active_tab =
  let inner = Card.draw ~cache grid ~rect:(Page.card rect) ~theme (card_spec model) in
  if not (Rect.is_empty inner) then begin
    let { Page.tabs; body; pad_x } = Page.inside inner in
    draw_tabs grid ~rect:tabs ~pad_x ~theme ~lang:model.lang ~active_tab;
    if inner.h >= 2 then
      Card.draw_hairline ~pad_x ~bg:(bg theme) grid ~rect:inner ~y:(inner.y + 1) ~theme;
    if not (Rect.is_empty body) then
      draw_rows grid ~body ~theme ~model (Queue_drawer.rows model active_tab)
  end
