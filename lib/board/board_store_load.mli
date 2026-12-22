(** Persistence loaders. Posts and comments serve quiescent startup; votes
    and reactions also serve explicit reload under their persistence/state
    interval. All four refuse model replacement while deletion work is
    pending. Counts include accepted duplicate physical rows. *)
val load_persisted_posts : Board_types.store -> (int, string * exn) result
val load_persisted_comments : Board_types.store -> (int, string * exn) result
val load_persisted_votes : Board_types.store -> (int, string * exn) result
(** Owns persistence and publishes the vote model under the state lock.
    A complete source replaces the ledger and recalculates counts; valid
    orphan votes remain stored. Partial rows are display-only; the counts then
    follow the rows that could be read. Neither load nor a normal write settles
    unknown effects or unfinished publication. *)
val load_persisted_reactions : Board_types.store -> (int, string * exn) result

(** Rebuild current reply counts and timestamp high-water marks after loading
    comments, before votes. Quiescent startup only; emits the existing log. *)
val recalculate_reply_counts : Board_types.store -> unit

val reobserve_posts : Board_types.store -> (unit, Board_types.board_error) result
(** Re-read the posts file when it is due, by the rule of {!reobserve}.
    Persistence is taken only for that read: a store with nothing due answers
    [Ok ()], and an unknown earlier write answers [Error] from the store's
    fields, not read clear. A complete read replaces the posts model,
    re-derives reply and vote counts and becomes the new write observation.
    [Ok ()] when no reobservation was due or the source is readable again;
    [Error] names the cause and the needed action. The caller must not hold
    persistence. *)

val reobserve :
  Board_types.store -> (Board_paths.persisted_file * Board_types.board_error) list
(** Reobserve a refused deletion-marker read first. Its read must establish
    an empty marker before the dependent sources can be read again. A
    recorded decision, refused write or unknown write keeps its recovery
    authority. Reobserve due sources in startup order: posts, comments,
    votes, reactions, sub-board policy.

    A refused source is due in one of three cases ({!Board_source_file}):
    - the directory entries do not hold its cause
      ({!Board_source_file.May_end_unchanged}): at every call. Another
      writer's lock, an observation another writer made stale (#55449), and a
      read that failed for a reason that ends by itself: no descriptor or
      lock left, an I/O error, an entry that went away between two steps, an
      exception that carries no errno (#55546);
    - no read made the refusal (a write, a guard or a check did): at the next
      call;
    - a read made it for a cause the entries hold, and the directory no longer
      says of the source's file, of its lock file or of their directory what
      it said when that read began (#55465).

    The third case costs one [lstat] of each of the three, without a lock;
    the others and a store with no refused source cost a look at the store's
    fields. A read takes the three entries before anything else and its
    refusal carries them whatever the read then met, so a cause that lasts
    while they stay — a torn last line, a lock file with the wrong mode, a
    file the process may not open, a changed workspace directory — is met by
    one read and not by every call. The first read of a file creates its lock
    file, so a source that read refused is read once more.

    What the entries do not show: an access control list or a file flag on
    the source's directory, which move only that directory's change time
    (left out, because every file written there moves it), and a base path
    that was given through a symbolic link, when the link is pointed
    elsewhere and back (the entries are taken through the resolved path). A
    source refused for one of these stays refused until one of the three
    entries changes or the server restarts.

    A complete read replaces that source's model as at startup and becomes its
    new write observation; a comments read that is not complete merges its
    rows and re-derives no counts. Persistence is taken only for a read, and
    once it is held the source is asked again from its fields, so a call that
    waited behind another call's read does not read a second time, unless
    that read left the source refused for a cause of the first case: then
    each waiting call tries once.

    Returns the sources that were read and are still not readable, each with
    its cause. Posts are also returned while a write of unknown outcome needs
    a restart. While a Board deletion is pending no source is read again: a
    source of the first case is returned with that cause, as before #55465,
    and a source of the other two is left as it is, without an [lstat] and
    without an entry in the list, and asked again once the deletion is over.
    A source of the first case takes persistence at every call while its
    cause lasts.
    A refused source that is not due is not in the list. The caller must hold
    neither persistence nor the state lock. *)
