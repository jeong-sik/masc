(** The units one question carries, read from a commit log's tail at a
    width (RFC librarian-call-only-proposes §7.1 step 3, §7.6). An ask reads
    them to make its question. An operator's [Skip_item] reads the head item
    alone the same way, so it passes what that question would carry (§12.4).

    It reads the turn log and the unit content, and nothing else. *)

(** The units read, split at the first that holds items: the head (§7.6). *)
type range =
  { before : Librarian_unread.span list (** Units with no items, before the head. *)
  ; head : Librarian_unread.span
  ; after : Librarian_unread.span list
  }

(** The empty-prefix decision shared by the ask and line skip. *)
type no_head =
  (Keeper_turn_log.mark, Agent_core.Checkpoint_objects.digest) Librarian_delivery_laws.stop

type units_error =
  | No_head of
      { stop : no_head
      ; conversation : Librarian_delivery_laws.conversation
      (** Of the units before [stop]: a history clear can be one of them. *)
      }
  (** No unit before where reading stopped holds an item. *)
  | Turn_log_fault of Librarian_unit.input_fault
  | Turn_log_unread of { detail : string }
  (** The turn log could not be read, or it changed while it was read. *)

(** The units from [tail], when one holds an item. A width of units stops
    after that many units with items, and a width of items after the first.
    Reading that stopped at a line it cannot pass gives the units before
    that line. *)
val units
  :  turns_path:string
  -> width:Librarian_width.width
  -> Librarian_log.line
  -> (range, units_error) result

(** A specific unreadable row and the tail needed to get past it. *)
type line

type refusal =
  | Wrong_line
  | Writer_blocked
  | Read_failed

(** Check the operator's offset and the tail consulted by every append.
    A row that blocks that writer must be repaired before reading can go on. *)
val probe_line
  :  turns_path:string
  -> offset:int
  -> Librarian_log.line
  -> (line, refusal) result

(** Check the log identity, the length needed for the tail decision and
    the exact bytes at both row boundaries before recording a skip. *)
val confirm_line
  :  line
  -> (Librarian_log.hole * Librarian_read_result.reach, refusal) result

(** What one question is made of. *)
type contents =
  { units : Librarian_read_unit.t list
  ; reach : Librarian_read_result.reach
  ; trace : string (** The last unit's trace. *)
  ; offered : Librarian_width.offered
  }

type contents_error =
  | Content_unreadable of { span : Librarian_unread.span }
  (** A bundle the unit [span] names is there and does not read now. *)
  | Content_unread of { detail : string }
  (** A byte file or the external store could not be read, or it changed
      while it was read. *)

(** Only the head is cut by a width of items. A content error through
    the head stops the question. A later error ends it just before that
    unit, which stays unread. Only complete later units contribute to
    the reach, the trace and the offered width. *)
val contents
  :  Librarian_unit_content.stores
  -> width:Librarian_width.width
  -> range
  -> (contents, contents_error) result
