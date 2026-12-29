(** Narration for the Dashboard's live World view. The route requires an
    administrator session because it calls the host's default model order.
    Its only input is a question and the excerpts the reader saw. It looks
    up no Keeper, does not enter a conversation and has no tools. *)

val answer
  :  base_path:string
  -> string
  -> (Yojson.Safe.t, Server_refusal.t) result
(** An answer names its model and cites one or more positions in this
    request's evidence, numbered from one. A comparison fixes [focus] at
    the first memory and [compare_to] at the second and requires both.
    Invalid citations reject the candidate before another model is tried. *)
