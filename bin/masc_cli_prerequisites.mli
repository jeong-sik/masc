(** Execute only the operator-selected native action. Child prompts and output
    stay on the terminal; stdout carries the action receipt. *)
val cmd : int Cmdliner.Cmd.t
(** The root of the workspace is resolved on demand. Only a
    dependency that uses one asks: presentation-tools and searxng do not go on
    without it, and whisper takes the shipped settings when there is none.
    Installing an official client or a sandbox happens before there is one. *)

val run_terminal : string list -> (unit, unit) result
(** Run an explicitly selected child with stdin and both outputs on the terminal. *)
