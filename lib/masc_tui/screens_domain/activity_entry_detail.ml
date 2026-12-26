open Masc_tui_core
open Masc_tui_ui
open Masc_tui_store
module H = Domain_helpers

type heading = {
  card : string;
  title : string;
  at : string;
  about : string list;
  tone : Theme.status_token;
}

let heading ~tz_offset_sec entry =
  match entry with
  | Infra_store.Entry_log e ->
      let level, tone = Timeline_text.level_badge e.level in
      {
        card = "LOG #" ^ Int.to_string e.seq;
        title = Printf.sprintf "[LOG/%s] %s/%s" level e.source e.module_name;
        at = H.format_local_datetime ~tz_offset_sec e.ts;
        about =
          Timeline_text.keeper_handle entry
          :: Option.to_list (Option.map (Printf.sprintf "turn #%d") e.turn_id)
          @ Option.to_list e.category;
        tone;
      }
  | Infra_store.Entry_event ev ->
      let kind = Infra_store.activity_kind_label ev.kind in
      {
        card = "EVT · " ^ kind;
        title = Printf.sprintf "[EVT/%s] observer SSE" kind;
        at = H.format_unix_at (H.format_local_datetime ~tz_offset_sec) ev.at_unix;
        about =
          [
            Timeline_text.keeper_handle entry;
            Masc_tui_protocol.Wire_observer.observer_stream_path;
          ];
        tone = H.event_tone ~usual:Theme.Status_ai ev.kind;
      }

let draw_row ~grid ~theme ~lang ~tone ~(line : Rect.t) row =
  let text ?(indent = 0) style words =
    ignore
      (H.put_clipped ~grid ~clip:line ~x:(line.x + indent) ~y:line.y
         ~max_w:(Int.max 0 (line.w - indent))
         ~style words)
  in
  match row with
  | Timeline_text.Message words ->
      Card.draw_left_rail ~tone grid ~x:line.x ~y:line.y ~h:1 ~theme;
      text ~indent:2 (H.text_style ~theme ()) words
  | Timeline_text.Detail words -> text ~indent:2 (H.secondary_style ~theme ()) words
  | Timeline_text.Field (key, value) ->
      let indent = if line.w >= 24 then 2 else 0 in
      H.put_kv ~grid ~clip:line ~x:(line.x + indent) ~y:line.y
        ~max_w:(line.w - indent) ~theme ~key_w:9 ~key:(Say.resolve lang key) value
  | Timeline_text.Blank -> ()
  | Timeline_text.Section label ->
      H.draw_divider ~grid ~rect:line ~y:line.y ~theme
        ~label:(Say.resolve lang label) ()
  | Timeline_text.Attribute attribute ->
      ignore (Json_tree.draw grid ~rect:line ~theme [ attribute ])
  | Timeline_text.Folded n ->
      text
        (H.accent_style ~theme ())
        (Say.resolve lang
           (Say.make
              ~ko:(Printf.sprintf "▸ … +%d줄 더 있음 — [Space] 펼치기" n)
              ~en:(Printf.sprintf "▸ … +%d more lines — [Space] expand" n)))

let draw_entry ~(model : Model.t) ~grid ~theme ~bp ~(inner : Rect.t) heading entry =
  let band, body = Activity_log_layout.detail_parts ~bp inner in
  Card.draw_section_band grid ~pad_x:(H.pad_x ~bp inner) ~rect:band ~theme
    ~left_title:heading.title ~right_meta:heading.at
    ?subtitle:
      (if band.h >= 2 then Some (String.concat " · " heading.about) else None)
    ();
  if not (Rect.is_empty body) then
    let rows =
      Timeline_text.rows ~width:body.w ~fold:model.nav.detail_payload_fold entry
    in
    let skip =
      Text_util.clamp_index
        (List.length rows - body.h + 1)
        model.infra.detail_scroll_offset
    in
    List.iteri
      (fun i row ->
        let line = Rect.make ~x:body.x ~y:(body.y + i) ~w:body.w ~h:1 in
        draw_row ~grid ~theme ~lang:model.lang ~tone:heading.tone ~line row)
      (List.take body.h (List.drop skip rows))

let draw ~(model : Model.t) ~cache ~grid ~rect ~theme ~bp entry =
  let lang = model.lang in
  let shown =
    Option.map
      (fun entry -> (heading ~tz_offset_sec:model.tz_offset_sec entry, entry))
      entry
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec
         ?subtitle:(Option.map (fun (heading, _) -> heading.card) shown)
         ~focused:(Pane_focus.detail_pane_focused ~detail_index:1 model)
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[Space] 속성 접기/펼치기 · [y] 복사"
                 ~en:"[Space] Fold Attrs · [y] Copy"))
         (Say.resolve lang
            (Say.make ~ko:"구조화 K/V 상세" ~en:"Structured K/V Detail")))
  in
  if not (Rect.is_empty inner) then
    match shown with
    | Some (heading, entry) ->
        draw_entry ~model ~grid ~theme ~bp ~inner heading entry
    | None ->
        H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp inner) ~theme
          (Say.resolve lang
             (Say.make ~ko:"로그·이벤트 항목을 선택하면 상세 속성이 표시됩니다"
                ~en:"Select a log or event entry to inspect structured fields"))
