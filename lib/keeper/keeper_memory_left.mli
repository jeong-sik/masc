(** The facts that left a Keeper's Memory, as [keeper_memory_search] shows
    them for [source=absorbed], [source=dropped] and [source=all]
    (RFC librarian-call-only-proposes §11.5).

    Every reading scans the Keeper's commit log ({!Librarian_archive}). A
    fact the log last saw leaving is here; a fact added again after it left,
    or one current Memory holds, is not. The log starts at the cut, so a fact
    removed before it is not here either. Nothing here writes. *)

(** How another fact took a fact's place. *)
type how =
  | Merged (** An answer merged it into another fact. *)
  | Revised (** An answer revised it into another fact. *)
  | Superseded (** A write superseded it with another claim. *)

(** A fact another fact now says ([source=absorbed]). *)
type absorbed =
  { left : Librarian_archive.left
  ; how : how
  ; named_into : string
  (** Immediate successor from this removal, before following its chain.
      Internal to the read. Only [into] is reported to search clients. *)
  ; into : string
  (** Where the fact went. The memory id its removal names, followed while
      that fact left for another fact too. The walk stops at a current fact,
      at a fact that left with nothing in its place or that the log never
      removed, and before a fact it already passed. *)
  ; into_current : bool (** [into] is a fact current Memory holds. *)
  }

(** Why a fact left with nothing in its place. *)
type why =
  | Dropped of { reason : string } (** An answer dropped it. *)
  | Retracted of
      { by : Librarian_effects.actor
      ; reason : string
      }
  | Support_lost of { missing : string list }
  (** A derived fact whose premises left. [missing] names them. *)
  | Molted of { reason : string }
  (** Proactively shed into compacted cold archive at a structural lifecycle
      boundary. *)

(** A fact that left with nothing in its place ([source=dropped]). *)
type dropped =
  { left : Librarian_archive.left
  ; why : why
  }

type t =
  { absorbed : absorbed list
  ; dropped : dropped list
  (** Both in the order of the lines that removed them. *)
  ; unreadable : int
  (** Commit log lines that do not decode. What they removed is not known,
      so an absence here is not proof when this is not 0. *)
  }

(** [current] is what the snapshot holds now. A missing log is a log with no
    line. The error is the scan's, already a sentence. *)
val read
  :  keepers_dir:string
  -> keeper_id:string
  -> current:Keeper_memory_os_types.fact list
  -> (t, string) result

(** The live row used during this very lookup, together with coverage
    of the folded and detailed sequences. *)
val read_with_journal
  :  keepers_dir:string
  -> keeper_id:string
  -> current:Keeper_memory_os_types.fact list
  -> (t * Librarian_archive.journal, string) result

(** Resolve successor chains using only the removals whose journal
    is known to the ledger. *)
val read_for_ledger
  :  keepers_dir:string
  -> keeper_id:string
  -> current:Keeper_memory_os_types.fact list
  -> (t * Librarian_archive.journal, string) result

val single_replacement : Librarian_effects.t -> memory_id:string -> string option
(** One ordinary claim left by revision or supersession, and only it
    led to the newly added ordinary claim. No merge, re-observation,
    personal row or chain traversal. The caller must still establish
    which commit and current snapshot these effects belong to. *)

val absorbed_to_json : absorbed -> Yojson.Safe.t
val dropped_to_json : dropped -> Yojson.Safe.t
