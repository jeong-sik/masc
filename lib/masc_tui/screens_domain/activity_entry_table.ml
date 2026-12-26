open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store
module H = Domain_helpers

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
      let level, tone = Timeline_text.level_badge e.level in
      {
        id = "log:" ^ Int.to_string e.seq;
        at = Timeline_text.time_of_day ~tz_offset_sec e.ts;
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
        at = H.format_unix_at (Timeline_text.time_of_day ~tz_offset_sec) ev.at_unix;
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
       ~selected ~focused ~columns:Infra_table_columns.timeline
       ~total_rows:(Array.length entries)
       (fun idx -> row ~tz_offset_sec:model.tz_offset_sec ~theme idx entries.(idx)))
