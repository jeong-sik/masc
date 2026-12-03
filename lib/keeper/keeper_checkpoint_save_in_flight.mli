(** Canonical checkpoint files a save is writing now.

    A save writes its objects before the head that names them, so for a
    moment the store holds objects no head names yet. The periodic object
    sweep ({!Keeper_checkpoint_object_sweep}) skips a session while one of
    its files is being saved, so it never removes those objects. *)

(** [with_save ~canonical_path f] runs [f] with [canonical_path] marked as
    being saved. A path whose session root does not resolve is not marked,
    as no sweep finds its session under a resolved root either. *)
val with_save : canonical_path:string -> (unit -> 'a) -> 'a

(** True while a save is writing a canonical file of [session_id]. *)
val session_has_save : session_id:string -> bool
