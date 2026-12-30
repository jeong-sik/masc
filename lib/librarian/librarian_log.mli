(** A line of a Keeper's commit log, [<keeper>.memory-log.jsonl]
    (RFC librarian-call-only-proposes §8.1).

    A change to Memory is committed when its line is on disk. The snapshot is
    rewritten from the line. The last line alone is enough to start again: it
    carries where reading stands and the working state, so every commit
    repeats them.

    The causes here are the ones a direct write, an operator's adoption, an
    answer and the reader's skip make. A skip names what it passed with a
    {!hole}; the holes of the width layer and of the operator's skips are
    added with the layer that makes them. *)

module Digest := Agent_core.Checkpoint_objects

(** How far into one unit of the turn log reading got. *)
type within =
  | Whole
  | Item of Librarian_unit.item_name
  (** A content read ends at this item. Also decodes old partial
      commits, which did not identify the unit's partition. *)
  | Bound_item of Librarian_unit.item_name * Digest.digest
  (** Through this item, bound to the ordered store ranges and slices
      that located it. A new partial commit keeps this evidence even
      when another write merely carries its position forward. *)

(** The last thing that was read. *)
type position =
  | Before_first
  | Through of
      { line : int (** Byte offset of the unit's line in the turn log. *)
      ; within : within
      }

(** What a [Skip] commit passed without a question answering it. *)
type hole =
  | Content_missing of Librarian_unit.missing_at list
  (** The range held no item that could be read, and these parts of its
      units were not there. *)
  | Unknown_span of
      { before : Keeper_turn_log.mark (** Where the stores ended before the reset. *)
      ; after : Keeper_turn_log.mark (** Where they ended after it. *)
      }
  (** An [Unannounced] reset with no unit holding an item before it. What lay
      between the two marks is not known. *)
  | Item_exceeds_window of Librarian_unit.missing_at list
  (** The head item fit no slot the lane declares, even alone: each one
      refused the item alone for the input's size (§7.4). These parts of its
      unit were not there. *)
  | Turn_log_replaced of
      { from : Keeper_turn_log.Log_id.t (** The turn log the line before names. *)
      ; to_ : Keeper_turn_log.Log_id.t (** The one the file names now. *)
      }
  (** An operator's [Restart_reading] (§12.4): the file is another turn
      log, and it is read from its first line. What the old one held past
      where reading stood is not read. *)
  | Position_lost of
      { offset : int (** The offset the line before names. *)
      ; length : int (** The file's length when reading restarted. *)
      }
  (** An operator's [Restart_reading]: the same turn log, and the stored
      position is lost, including when the partition of a partly read
      unit changed. Reading starts over from the first line. *)
  | Line_unreadable of
      { offset : int (** Byte offset of the line in the turn log. *)
      ; sha : Digest.digest
      (** Of the line's bytes without its line break. *)
      }
  (** An operator's [Skip_line] (§12.4): a line of the turn log that does
      not decode or is out of order, with no unit holding an item before
      it. Reading goes on past the line, and what the line said is not
      read. *)
  | Operator_skipped of
      { by : string (** Who asked for the skip. *)
      ; missing : Librarian_unit.missing_at list
      (** Parts of the passed unit that were not there. *)
      }
  (** An operator's [Skip_item] (§12.4): the head item, or the rest of a
      unit whose content does not read. Its words are not read. *)

(** What a [Read] question showed besides its units. *)
type shown =
  | With_memory (** Memory and the working state. *)
  | Item_alone of alone_working_state
  (** Nothing: its units were the head item alone (§7.4). *)

(** What the answer to a question of one item alone did with the working
    state it was not shown. *)
and alone_working_state =
  | Untouched (** It left it as it was. *)
  | Not_valid_alone
  (** It replaced it, and the commit kept it: an answer that did not see
      the working state cannot replace it. *)

type cause =
  | Direct of
      { by : Librarian_effects.actor
      ; trace : string
      (** The trace the write arrived on. The snapshot the commit leaves names
          it, so the snapshot can be written again from the line alone. *)
      ; write : Librarian_direct.write
      }
  | Adopt of
      { by : string (** The operator's name. *)
      ; observed : Digest.digest (** The snapshot bytes the operator named. *)
      }
  | Read of
      { question : Librarian_question_id.t
      ; shown : shown
      ; slot : string (** The id of the slot that answered. *)
      ; trace : string
      (** The trace the last unit read names. The new facts carry it as
          their origin and the snapshot the commit leaves names it. *)
      ; missing : Librarian_unit.missing_at list
      (** What the question could not show of the units it read. *)
      }
  | Make_room of
      { question : Librarian_question_id.t
      ; slot : string (** The id of the slot that answered. *)
      ; trace : string
      (** The trace of the item read alone just before. A fact the answer
          merges or revises into carries it as its origin, and the snapshot
          the commit leaves names it. *)
      }
  (** An answer to the question that showed Memory and the working state and
      no unit, asked right after an item was read alone (§7.4). It does not
      move reading, so the line's [covers_through] is where that item ended.
      Only an answer that changes the snapshot or the working state is
      committed. *)
  | Skip of { hole : hole }
  | Molt_and_synthesize of
      { question : Librarian_question_id.t
      ; slot : string
      ; trace : string
      ; trigger : Librarian_lifecycle.molt_trigger
      }
  (** Proactive declarative consolidation, cross-category synthesis, and
      archival molting triggered at a structural lifecycle boundary. *)
  | Checkpoint of
      { compacted_lines : int
      ; archived_entries : int
      ; formation_segment : Digest.digest option
      }
  (** Finite-storage log compaction baseline: historical removals were flushed
      to the cold archive sidecar and the live commit log now starts here. *)

(** Read-side source identity for a committed change, shared by HTTP and MCP. *)
val memory_source : cause -> Keeper_memory_os_current_types.source

type commit =
  { seq : int
  ; at : float
  ; basis : Digest.digest (** The snapshot before the commit. *)
  ; after : Digest.digest (** The snapshot after it. [basis] when no byte changes. *)
  ; revision : int (** The snapshot's revision after the commit. *)
  ; cause : cause
  ; effects : Librarian_effects.t
  ; turn_log : Keeper_turn_log.Log_id.t
  ; turn_log_offset : int
  (** Byte offset of the first unread line in that turn log. A reader starts
      there without scanning. *)
  ; covers_through : position
  ; covered : Keeper_turn_log.mark
  (** Where the stores ended at [covers_through]. A Keeper request starts
      from it also when the turn log cannot be read. *)
  ; working_state : string option
  }

type line =
  | Started of
      { at : float
      ; turn_log : Keeper_turn_log.Log_id.t
      ; snapshot : Digest.digest
      ; revision : int
      ; turn_log_offset : int
      ; covered : Keeper_turn_log.mark
      }
  (** Nothing of that turn log has been read. *)
  | Committed of commit

val stated_working_state : string option -> string option
(** The summary left for the next reader. [Set ""] records an explicit
    clear on the commit. Like an absent value it leaves no text to send.
    The stored value itself remains unchanged for journal replay. *)

(** The snapshot a line says the file holds after it: [snapshot] of a
    [Started], [after] of a [Committed]. *)
val snapshot_after : line -> Digest.digest
