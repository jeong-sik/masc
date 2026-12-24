(** What a verification shows inside a Goal or a Task: its evidence, what was rejected, and a read that failed. *)

open Masc_tui_core
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

val build_rejection_diff_rows :
  model:Model.t ->
  Wire_verification.verification_request ->
  Diff.numbered list
(** Build a structured rejection diff comparing expected contract/required
    artifacts against observed evidence and verifier critique. *)

val verification_notice : Model.t -> Say.t option
(** The first notice of [Work_store.verification_read_notices], if any.
    Exported for [Work_inbox_view]. *)

val draw_evidence_checklist : ?scroll:int -> Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> Masc_tui_protocol.Wire_verification.verification_request -> unit
