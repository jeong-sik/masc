open Masc_tui_core
open Masc_tui_protocol

type choice =
  | Theme of Theme.preset
  | Language of Say.lang
  | Board_sort of Wire_board.board_sort

val choose : now:Clock.Mono.t -> choice -> Model.t -> Model.t * Cmd.t list
(** Apply a local preview. An administrator's change also goes to the server. *)
