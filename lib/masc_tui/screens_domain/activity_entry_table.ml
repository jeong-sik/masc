open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store
module H = Domain_helpers

let columns : Table.column list =
  let column id ~ko ~en ~priority ~min_width ?max_width weight : Table.column =
    {
      id;
      header = Say.make ~ko ~en;
      priority;
      min_width;
      max_width;
      weight;
      align = Table.Left;
    }
  in
  [
    column "time" ~ko:"시각" ~en:"Time" ~priority:2 ~min_width:8 ~max_width:8 1;
    column "src" ~ko:"출처" ~en:"SRC" ~priority:1 ~min_width:4 ~max_width:5 1;
    column "lvl" ~ko:"종류" ~en:"Lvl" ~priority:1 ~min_width:4 ~max_width:5 1;
    column "comp" ~ko:"컴포넌트" ~en:"Comp" ~priority:3 ~min_width:8 ~max_width:14 1;
    column "keeper" ~ko:"Keeper" ~en:"Keeper" ~priority:1 ~min_width:14
      ~max_width:22 2;
    column "summary" ~ko:"요약" ~en:"Summary" ~priority:0 ~min_width:16 4;
  ]

let badge text tone = Table.Badge { glyph = None; text; tone }

let keeper_text = function
  | Some name when not (String.equal (String.trim name) "") -> name
  | Some _ | None -> Glyph.to_utf8 Glyph.Missing_absent

type words = {
  id : string;
  at : string;
  source : Table.cell_content;
  kind : Table.cell_content;
  component : string;
  keeper : string option;
}

let words ~tz_offset_sec idx = function
  | Infra_store.Entry_log e ->
      let level, tone = H.log_level_badge e.level in
      {
        id = "log:" ^ Int.to_string e.seq;
        at = H.format_local_hhmmss ~tz_offset_sec e.ts;
        source = badge "LOG" Theme.Status_historical;
        kind = badge level tone;
        component =
          (if String.equal (String.trim e.module_name) "" then e.source
           else e.module_name);
        keeper = e.keeper;
      }
  | Infra_store.Entry_event ev ->
      {
        id = "evt:" ^ Int.to_string idx;
        at = H.format_unix_at (H.format_local_hhmmss ~tz_offset_sec) ev.at_unix;
        source = badge "EVT" Theme.Status_ai;
        kind =
          badge
            (Infra_store.activity_kind_label ev.kind)
            (H.event_tone ~usual:Theme.Status_active ev.kind);
        component = "observer";
        keeper = ev.keeper;
      }

let row ~tz_offset_sec ~(theme : Theme.t) idx entry : Table.row =
  let words = words ~tz_offset_sec idx entry in
  let colored rgb = Table.text_cell ~fg:(Color.of_rgb rgb) in
  {
    id = words.id;
    cells =
      [
        ( "time"
        , Table.text_cell ~fg:(Color.of_rgb theme.text_muted) ~attrs:Attr.italic
            words.at );
        ("src", words.source);
        ("lvl", words.kind);
        ("comp", colored theme.text_secondary words.component);
        ("keeper", colored theme.accent (keeper_text words.keeper));
        ( "summary"
        , Table.text_cell (H.sanitize_single_line (Timeline_text.message entry)) );
      ];
  }

let draw ~(model : Model.t) ~grid ~rect ~theme ~bp ~focused ~selected entries =
  ignore
    (Table.draw_virtual grid ~rect ~theme ~caps:H.default_caps ~lang:model.lang
       ~col_gap:(Layout.table_col_gap bp) ~scroll:model.infra.scroll_offset
       ~selected ~focused ~columns ~total_rows:(Array.length entries)
       (fun idx -> row ~tz_offset_sec:model.tz_offset_sec ~theme idx entries.(idx)))
