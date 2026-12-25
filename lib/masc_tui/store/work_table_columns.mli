(** Columns of the Work tables that scroll without a row selected.

    How many rows such a table shows depends on its columns
    ({!Masc_tui_ui.Table.data_rows}), and that is where its scroll ends. *)

val candle_events : Masc_tui_ui.Table.column list

val past_decisions : Masc_tui_ui.Table.column list
(** What the operator or the Gate decided before, while nothing waits. *)
