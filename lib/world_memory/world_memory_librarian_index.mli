(** The World Memory text that a Keeper's Librarian is given with its question. *)

type t = private
  { text : string
  ; question_line : string
  }
(** A reader-scoped snapshot and the complete JSON line carrying it in the
    question. The same line is used for the question identity and the text. *)

val max_bytes : int
(** Bound on [question_line], including the label, JSON escaping, untrusted
    notice, header, omission count, resource summary and final newline. *)

val of_visible : World_memory_snapshot.visible -> t option
(** The readable canonical facts and resource counts. [None] when both are
    absent. Only the preview is bounded. The reader's World is unchanged. *)

val read
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> (t option, World_memory_db.error) result
(** The [Canonical] shared facts that this reader gets, framed as untrusted
    notes, and how many index entries it gets. The header's revision is the
    newest of these alone. [Ok None] when there are none. *)
