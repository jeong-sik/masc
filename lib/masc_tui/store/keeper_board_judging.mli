(** The rows under the "Board judging" heading of a Keeper's work tab. The tab
    draws them and its scroll limit counts them. *)

open Masc_tui_core
open Masc_tui_protocol

type row =
  | Nothing_waiting
  | Waiting of Wire_board_attention.board_attention_waiting
  | Judgment_failed of Wire_board_attention.board_attention_failed
  | Held of Wire_board_attention.board_attention_held
  | Ledger_unread of Wire_board_attention.board_attention_read_error
  | Reading
  | Read_failed of Observed.failure

val rows : Wire_board_attention.board_attention_status Observed.t -> row list
