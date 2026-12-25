(** Enter in the composer. *)

open Masc_tui_core

val submit :
  now:Clock.Mono.t -> mode:Drafts.delivery_mode -> Model.t -> Model.t * Cmd.t list
(** Takes the highlighted popup choice, runs the slash command, switches to the
    Keeper a bare [@name] names, or sends the draft. A Keeper that is not busy
    is sent the message directly, whatever [mode] says; a busy one queues it,
    or is cut when [mode] is [Mode_steer] and there is a turn this client may
    cut. *)
