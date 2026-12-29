(** The World Memory text that a Keeper's Librarian is given with its question. *)

val max_bytes : int
(** Bound including the untrusted-data notice, header and resource summary. *)

val read
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> (string option, World_memory_db.error) result
(** The [Canonical] shared facts that this reader gets, framed as untrusted
    notes, and how many index entries it gets. The header's revision is the
    newest of these alone. [Ok None] when there are none. *)
