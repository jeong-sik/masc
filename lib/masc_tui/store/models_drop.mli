(** How a drop in context is said, before a change is saved and once it is. *)

open Masc_tui_core

type tense =
  | Will
  | Did

val fall : tense -> is_many:bool -> Say.t
(** [줄어듭니다] or [줄었습니다]. Only English tells one from many. *)

val is_told : from:int -> to_:int -> bool
(** Two sizes a person reads the same words for are no drop. *)

val sizes : from:int -> to_:int -> Say.t
(** [400k에서 262k로]. *)

val says : tense -> who:Say.t -> from:int option -> int -> Say.t
(** Whose context drops to how much. [from] is [None] when they come from different
    sizes. *)
