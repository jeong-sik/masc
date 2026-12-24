(** The lines of a harness verdict and of a verification. *)

open Masc_tui_protocol

val harness_verdict_detail_lines : width:int -> Model.t -> Detail_text.styled_line list

val verification_dive_tab_lines :
  width:int -> Model.t -> Wire_verification.verification_request -> Detail_text.styled_line list
