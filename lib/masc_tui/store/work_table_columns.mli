(** Columns of the Work tables.

    How many rows such a table shows depends on its columns
    ({!Masc_tui_ui.Table.data_rows}): that is when it slides under a selection
    and where its scroll ends. *)

open Masc_tui_ui

val goals : Table.column list

val tasks : by_time_in_state:bool -> Table.column list
(** With the time since the state began when the rows are ordered by it. *)

val schedules : Table.column list

val harness : Table.column list

val candle_balances : Table.column list

val candle_events : Table.column list

val past_decisions : Table.column list
(** What the operator or the Gate decided before, while nothing waits. *)
