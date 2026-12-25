(** Puts a turn's record in the Keeper's store and tells its readers.

    {!Keeper_turn_record} says what a turn's record holds.

    Every record is told to {!Keeper_memory_health_input}: the Librarian gap
    reads the newest one. The record of an autonomous turn also emits
    [keeper_chat_appended], so that an open dashboard transcript reads its
    history again without a page reload. A direct turn's own append to the chat
    store has already said so. *)

val write : config:Workspace.config -> Turn_record.t -> unit
(** A failure is logged and does not fail the turn. The next turn reads its
    accepted start from this store (RFC librarian-lifecycle §4.10 rule 2), so
    a lost record can make that turn start from an older point. *)
