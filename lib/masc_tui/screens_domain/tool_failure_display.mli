(** The failure classes of one measurement, shared by the Runtime and
    Sandbox inspectors. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

type t

val of_sandbox : Wire_infra.tool_measurement -> t
val of_series : Wire_tool_series.summary -> t
val rows : compact:bool -> t -> (string * int * Theme.status_token) list
val chart : title:Say.t -> t -> Chart.Spec.t
