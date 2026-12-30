(** The Keeper in the memory pane and the actions reported for that Keeper. *)
open Masc_tui_protocol

val selected_keeper : Model.t -> string option
(** The selected Keeper, only while the named selection still agrees with the roster. *)

val target : Model.t -> string option
(** World, a conflict row and an ambiguous or missing selection have no target. *)

val writer : keeper:string -> Knowledge_state.t -> Wire_memory_diff.keeper_writer_status option
(** The Keeper's own report, or its unique row in the world report when a
    Keeper report has not yet arrived. A stale or mismatched report is unknown. *)

val actions : keeper:string -> Knowledge_state.t -> string list option
(** [Some []] means no act is offered. [None] means there is no current report. *)
