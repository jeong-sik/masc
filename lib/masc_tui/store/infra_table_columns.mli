(** Columns of the Infra tables that slide under a selection.

    How many rows such a table shows depends on its columns
    ({!Masc_tui_ui.Table.data_rows}). *)

open Masc_tui_ui

val timeline : Table.column list
(** The server logs and the events of the Activity & Logs tab. *)

val sandboxes : Infra_store.sandbox_row list -> Table.column list
(** Without the columns none of the rows has anything to say in. *)

val sandboxes_col_gap : Masc_tui_core.Rect.t -> int
