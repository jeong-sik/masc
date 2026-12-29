(** Counts a month of the cost ledger and the Keeper tool-call ledger.

    The process keeps every month it has read, so a read takes only the rows
    added since the one before it. A ledger file is known by its inode: the
    current file of a day is renamed when it is full, and its rows are not
    counted again under the new name. A file that is gone or got shorter makes
    its day, and only that day, count from zero.

    [<masc_root>/keeper-efficiency/YYYY-MM.json] is for the next process. It is
    written when enough rows were counted that reading them again would take
    noticeable time, not on every read, so a restart may read a few MB of rows
    again. The ledgers are the authority: a file that is missing or does not
    decode is counted again from them. *)

val saved_dirname : string
(** The directory below [<base>/.masc] that holds the saved months. *)

val read :
  masc_root:string
  -> month:string
  -> ((string * Keeper_efficiency_day.t) list * Keeper_efficiency_day.month, string) result
(** The days of [month] (["YYYY-MM"]) that have a ledger file, as
    (["YYYY-MM-DD"], count), oldest first, plus their settlement index.
    A missing ledger has no days.

    Reads take turns, whatever the month. A call from an Eio fiber waits for
    its turn as a fiber; a call from outside Eio blocks its thread. What a
    stopped or failed read had counted by then is kept for the next one. *)
