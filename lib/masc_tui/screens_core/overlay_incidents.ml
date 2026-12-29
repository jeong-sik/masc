open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module Drawer = Incident_drawer

type pen = {
  grid : Cell_grid.t;
  model : Model.t;
  theme : Theme.t;
  bg : Color.t;
}

let say { model; _ } ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en)

let put { grid; _ } ~clip ~x ~style text =
  ignore (Cell_grid.put_text ~clip grid ~x ~y:clip.Rect.y ~style text : int)

(* On the one row of [rect]. *)
let put_line pen ~(rect : Rect.t) ~style text =
  put pen ~clip:rect ~x:rect.x ~style
    (Grapheme.truncate_to_width ~max_width:rect.w text)

let historical { theme; _ } ~bg =
  Typography.status ~bg ~bold:true theme Theme.Status_historical

(* {1 The words of an incident} *)

let source_label pen = function
  | Health.Source_keeper name -> "Keeper:" ^ name
  | Health.Source_runtime id -> say pen ~ko:("런타임:" ^ id) ~en:("Runtime:" ^ id)
  | Health.Source_sandbox name ->
      say pen ~ko:("샌드박스:" ^ name) ~en:("Sandbox:" ^ name)
  | Health.Source_client_http -> say pen ~ko:"클라이언트 HTTP" ~en:"Client HTTP"
  | Health.Source_stream -> say pen ~ko:"SSE 스트림" ~en:"SSE Stream"

let status_glyph = function
  | Health.Resolved | Health.Superseded -> Glyph.Historical_incident
  | Health.Retried -> Glyph.Recovered
  | Health.Dismissed -> Glyph.Live_idle

let origin pen (incident : Health.incident) =
  Printf.sprintf "%s [%s] %s · "
    (Glyph.to_utf8 (status_glyph incident.status))
    (Say.resolve pen.model.lang (Drawer.status_label incident.status))
    (source_label pen incident.source)

let summary pen (incident : Health.incident) =
  Say.resolve pen.model.lang incident.summary

let age { model; _ } (incident : Health.incident) =
  let at_unix = incident.occurred_at_unix in
  match
    Format_val.format_relative_age ~now_unix:model.freshness.last_wall_unix ~at_unix
  with
  | Some age -> age
  | None ->
      Option.value ~default:""
        (Render_util.format_hhmm_with_offset ~tz_offset_sec:model.tz_offset_sec at_unix)

(* {1 The card} *)

let badge pen ~zoomed : Card.badge =
  let incidents = pen.model.incidents in
  if incidents.clear_confirm_armed then
    {
      glyph = Some Glyph.Warning_triangle;
      text = say pen ~ko:"[c/D] 재입력 시 전체 삭제" ~en:"[c/D] again to clear";
      tone = Some Theme.Status_critical;
    }
  else
    let text, tone =
      if zoomed && incidents.show_raw_json then
        (say pen ~ko:"[Space] 원문 트리 ON" ~en:"[Space] Raw tree ON", Theme.Status_active)
      else if zoomed then
        (say pen ~ko:"[Space] 원문 트리" ~en:"[Space] Raw tree", Theme.Status_historical)
      else
        let active = Incidents.active_count incidents in
        let dismissed =
          if incidents.show_dismissed then
            say pen ~ko:" · 숨김 포함" ~en:" · +dismissed"
          else ""
        in
        ( say pen
            ~ko:(Printf.sprintf "활성 %d%s" active dismissed)
            ~en:(Printf.sprintf "%d active%s" active dismissed)
        , Theme.Status_historical )
    in
    { glyph = Some Glyph.Historical_incident; text; tone = Some tone }

let card_spec pen =
  let zoomed_on =
    if pen.model.incidents.zoomed then Incidents.selected_entry pen.model.incidents
    else None
  in
  let title, hotkey =
    match zoomed_on with
    | Some incident ->
        ( say pen
            ~ko:(Printf.sprintf "장애 상세 #%d" incident.id)
            ~en:(Printf.sprintf "Incident Detail #%d" incident.id)
        , say pen ~ko:"[Space] JSON · [o] 이동 · [Esc]"
            ~en:"[Space] JSON · [o] Jump · [Esc]" )
    | None ->
        ( say pen ~ko:"장애 · 진단 이력" ~en:"Incident & Diagnostics Ledger"
        , say pen ~ko:"[Enter/z] 상세 · [d] 숨김 · [Esc]"
            ~en:"[Enter/z] Expand · [d] Dismiss · [Esc]" )
  in
  {
    (Card.default_spec ~title:(Glyph.to_utf8 Glyph.Historical_incident ^ " " ^ title)) with
    badge = Some (badge pen ~zoomed:(Option.is_some zoomed_on));
    hotkey = Some hotkey;
    focused = pen.model.terminal_focused;
    elevated = true;
  }

let draw_filter ({ model; theme; _ } as pen) ~(bar : Rect.t) =
  let incidents = model.incidents in
  let query = String.trim incidents.filter_query in
  let text, style =
    if model.nav.filter_focused then
      let max_q = Int.max 0 (Int.min (Int.max 8 (bar.w / 2)) (bar.w - 5)) in
      ( Printf.sprintf " / %s▏ "
          (Render_util.query_tail ~max_w:max_q incidents.filter_query)
      , Typography.anchor ~bg:(Color.of_rgb theme.selection_bg) theme )
    else if not (String.equal query "") then
      let count_s =
        Printf.sprintf " (%d) " (List.length (Incidents.visible_entries incidents))
      in
      let max_q =
        Int.max 0
          (Int.min (Int.max 8 (bar.w / 2))
             (bar.w - 3 - Grapheme.display_width count_s))
      in
      ( Printf.sprintf " / %s%s" (Render_util.query_tail ~max_w:max_q query) count_s
      , Typography.accent ~bg:(Color.of_rgb theme.surface_1) ~bold:true theme )
    else
      (say pen ~ko:"[/] 필터" ~en:"[/] Filter", Typography.whisper ~bg:pen.bg theme)
  in
  put pen ~clip:bar ~style
    ~x:(Int.max bar.x (Rect.right bar - Grapheme.display_width text))
    (Grapheme.truncate_to_width ~max_width:bar.w text)

(* {1 The list} *)

let draw_incident ({ grid; theme; _ } as pen) ~pad_x ~(row : Rect.t) ~selected
    incident =
  let bg =
    Color.of_rgb (if selected then theme.selection_bg else theme.surface_2)
  in
  let plain = Typography.primary ~bg theme in
  let strong = historical pen ~bg in
  Cell_grid.fill_rect ~clip:row grid ~rect:row ~style:plain ();
  if selected then
    Cell_grid.put_glyph ~clip:row grid ~x:row.x ~y:row.y ~style:strong
      Glyph.Left_rail;
  let x = row.x + Int.max 2 pad_x in
  let summary_x =
    x + Cell_grid.put_text ~clip:row grid ~x ~y:row.y ~style:strong (origin pen incident)
  in
  let age = age pen incident in
  let age_x = Rect.right row - pad_x - Grapheme.display_width age in
  let room = age_x - summary_x - 1 in
  if room > 2 then
    put pen ~clip:row ~x:summary_x
      ~style:(if selected then Typography.anchor ~bg theme else plain)
      (Grapheme.truncate_to_width ~max_width:room (summary pen incident));
  if age_x > summary_x then
    put pen ~clip:row ~x:age_x ~style:(Typography.whisper ~bg theme) age

let draw_list pen ~pad_x ~(rect : Rect.t) =
  let incidents = pen.model.incidents in
  let entries = Incidents.visible_entries incidents in
  let total = List.length entries in
  let selected = Text_util.clamp_index total incidents.selected_index in
  let start, _ =
    Table.compute_viewport ~total_rows:total ~viewport_rows:rect.h
      ~scroll:incidents.scroll_offset ~selected:(Some selected)
  in
  List.drop start entries |> List.take rect.h
  |> List.iteri (fun i incident ->
         draw_incident pen ~pad_x incident
           ~row:(Rect.make ~x:rect.x ~y:(rect.y + i) ~w:rect.w ~h:1)
           ~selected:(Int.equal (start + i) selected))

(* {1 One incident} *)

let draw_detail ({ grid; theme; bg; _ } as pen) ~scroll ~heading
    (detail : Drawer.detail) =
  if not (Rect.is_empty detail.heading) then
    put_line pen ~rect:detail.heading ~style:(historical pen ~bg) heading;
  match detail.words with
  | Drawer.Tree { lead; lines } ->
      if not (Rect.is_empty detail.lead_line) then
        Option.iter
          (put_line pen ~rect:detail.lead_line ~style:(Typography.structure ~bg theme))
          lead;
      ignore (Json_tree.draw grid ~rect:detail.text ~theme ~scroll lines : int)
  | Drawer.Prose words ->
      ignore
        (Markdown.draw grid ~rect:detail.text ~theme
           ~osc8:Presenter.default_capabilities.osc8_hyperlinks ~scroll words
          : int)

let draw_log ({ model; theme; bg; _ } as pen) ~(row : Rect.t)
    (log : Wire_infra.system_log_entry) =
  let level, tone = Timeline_text.level_badge log.level in
  let column ~x ~style text =
    x + 1 + Cell_grid.put_text ~clip:row pen.grid ~x ~y:row.y ~style text
  in
  let x =
    column ~x:row.x ~style:(Typography.whisper ~bg theme)
      (Timeline_text.time_of_day ~tz_offset_sec:model.tz_offset_sec log.ts)
  in
  let x =
    column ~x ~style:(Typography.status ~bg ~bold:true theme tone)
      ("[" ^ level ^ "]")
  in
  let message =
    Text_util.sanitize_single_line (Timeline_text.message (Infra_store.Entry_log log))
  in
  put pen ~clip:row ~x ~style:(Typography.primary ~bg theme)
    (Grapheme.truncate_to_width
       ~max_width:(Int.max 0 (Rect.right row - x))
       (log.module_name ^ ": " ^ message))

let draw_logs ({ theme; bg; _ } as pen) ~(rect : Rect.t) ~scroll logs =
  if not (Rect.is_empty rect) then
    match logs with
    | [] ->
        put_line pen ~rect ~style:(Typography.whisper ~bg theme)
          (say pen ~ko:"일치하는 최근 로그 없음" ~en:"No matching tail logs")
    | _ :: _ ->
        let last_start = Int.max 0 (List.length logs - rect.h) in
        List.drop (Int.min last_start scroll) logs
        |> List.take rect.h
        |> List.iteri (fun i log ->
               draw_log pen log
                 ~row:(Rect.make ~x:rect.x ~y:(rect.y + i) ~w:rect.w ~h:1))

let render_incidents_drawer grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  let pen = { grid; model; theme; bg = Color.of_rgb theme.surface_2 } in
  let card = Drawer.card rect in
  if not (Rect.is_empty card) then
    let inner = Card.draw ~cache grid ~rect:card ~theme (card_spec pen) in
    if not (Rect.is_empty inner) then begin
      let { Drawer.bar; body; pad_x } = Drawer.inside inner in
      let scroll = model.incidents.detail_scroll_offset in
      let rule ?label ?pad_x (rect : Rect.t) =
        Card.draw_hairline ?pad_x ?label ~bg:pen.bg grid ~rect ~y:rect.y ~theme
      in
      match Drawer.view inner model with
      | Drawer.Nothing ->
          draw_filter pen ~bar;
          let line = Card.pad_inner ~pad_x (snd (Rect.split_v body ~top_h:1)) in
          if not (Rect.is_empty line) then
            put_line pen ~rect:line ~style:(Typography.whisper ~bg:pen.bg theme)
              (Glyph.to_utf8 Glyph.Live_healthy
              ^ say pen ~ko:" 기록된 과거 장애 이력이 없습니다."
                  ~en:" No historical incidents recorded.")
      | Drawer.Browse { list; rule = under_list; incident; detail } ->
          draw_filter pen ~bar;
          draw_list pen ~pad_x ~rect:list;
          rule ~pad_x under_list;
          draw_detail pen ~scroll detail
            ~heading:(origin pen incident ^ summary pen incident)
      | Drawer.Whole { incident; detail; rule = over_logs; logs; related } ->
          let detail_end = Drawer.detail_end ~theme detail in
          draw_detail pen ~scroll:(Int.min detail_end scroll) detail
            ~heading:
              (Printf.sprintf "%s%s · %s" (origin pen incident)
                 (summary pen incident)
                 (Drawer.occurred_at incident));
          rule over_logs ~label:(say pen ~ko:"연관 로그" ~en:"Related Logs");
          draw_logs pen ~rect:logs ~scroll:(Int.max 0 (scroll - detail_end)) related
      | Drawer.Raw { rect; lines } ->
          ignore (Json_tree.draw grid ~rect ~theme ~scroll lines : int)
    end
