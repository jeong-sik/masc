(** Verification of a checkout, independent of a task's review outcome. *)
val show :
  lang:Masc_tui_core.Say.lang ->
  line:([ `Normal | `Warn | `Title | `Ok ] -> string -> unit) ->
  Masc_tui_protocol.Wire_verification.Rocq.t -> unit
