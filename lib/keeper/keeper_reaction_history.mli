(** A Keeper's retained reaction ledger and its recent activity window.
    Each file retains an append cursor and counts. Only the requested tail
    of the whole store keeps decoded events. *)

type t

type incident =
  { day : string
  ; row_in_day : int
  ; reason : Keeper_reaction_ledger_wire.row_quarantine_reason
  }
(** One-based nonblank row across a UTC day's segments, oldest first.
    The position survives appends and segment rotation. It identifies a
    location in the retained ledger, not the cause or resolution of damage. *)

type reading =
  { rows : int
  ; quarantined : int
  ; counts : (string * int) list
  ; incidents : incident list
  ; recent :
      (Keeper_reaction_ledger_wire.current_row,
       Keeper_reaction_ledger_wire.row_quarantine_reason) result list
  }

val read :
  Dated_jsonl.t -> keeper_name:string -> limit:int -> previous:t option ->
  (t, Dated_jsonl.read_error) result
(** The immutable previous reading may be shared by concurrent readers.
    A failed scan never publishes part of a new reading. The tail limit
    has no effect on the retained quarantine count or on the incident IDs.
    A nonblank unterminated row, confirmed on a settled re-read, is counted
    as malformed until completed. It never advances the cached cursor. *)

val reading : t -> reading
