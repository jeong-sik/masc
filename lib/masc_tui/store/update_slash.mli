(** Runs a slash command: typed in the composer, chosen in the palette, or
    asked for by a key that stands for one. *)

open Masc_tui_core
open Masc_tui_keymap

val execute : now:Clock.Mono.t -> Model.t -> Slash.parsed -> Model.t * Cmd.t list
(** Exhaustive over {!Slash.parsed}. A command this session may not run is
    refused with a toast. *)

val submit : now:Clock.Mono.t -> Model.t -> Slash.parsed -> Model.t * Cmd.t list
(** {!execute} for a command written in the composer: its text is cleared and
    the composer loses the focus first. *)

val submit_text : now:Clock.Mono.t -> Model.t -> string -> Model.t * Cmd.t list
(** {!submit} for text that is still to be parsed. Text that is no command
    stays in the composer, with a toast that says what is wrong with it. *)
