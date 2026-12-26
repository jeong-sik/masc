(** Columns of the Runtime tables that slide under a selection.

    How many rows such a table shows depends on its columns
    ({!Masc_tui_ui.Table.data_rows}). *)

open Masc_tui_ui

val addon_instances : Table.column list

val addon_packages : Table.column list

val browser_clients : Table.column list

val browser_tabs : Table.column list

val connectors : Table.column list

val connector_bindings : Table.column list

val mcp_clients : Table.column list

val keeper_spend : Table.column list
