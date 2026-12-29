(** Storage-only identities of a patch's Slack mention lists. The patch
    store writes them in the same atomic file as the editable TOML.
    A reader unaware of this header sees an ordinary TOML comment. *)

val encode
  :  previous:Patchbay_signal.cable list
  -> cables:Patchbay_signal.cable list
  -> string
  -> string
(** [encode ~previous ~cables toml] keeps the identity on each unchanged
    route. Supply no previous cables if the patch or its authority changed,
    or if its enabled state changed. *)

val restore
  :  string
  -> Patchbay_signal.cable list
  -> (Patchbay_signal.cable list, string) result
(** Restore metadata from a stored file only. Legacy documents do not have
    a header. A present header must identify every mention cable exactly
    once and no others. *)
