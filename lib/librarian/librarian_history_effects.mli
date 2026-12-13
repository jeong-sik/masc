(** Check direct-write evidence before reducing a commit to ordinary IDs.
    The first withdrawal must match the requested retraction or replacement.
    Additional removals require lost support. Other causes have no direct
    write to cross-check and are accepted by this predicate. *)
val consistent : Librarian_log.commit -> bool
