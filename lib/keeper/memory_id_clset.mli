(** Per-memory-id counters that survive commit-log folding.

    {!Keeper_memory_id_history} counts what one [memory_id] has been through
    by reading the commit log. Compaction ([Librarian_archive]) folds old
    commits into one [Left] row per fact that is still gone, so a fact that
    was added, retracted and added again leaves no row, and its insert and
    retraction counts drop to zero after the fold.

    This value keeps them. It is a causal-length set: each id carries
    monotone counters (inserts, retractions and other removals), and the
    id's causal length is their sum, which is odd while the id is held and
    even after it left. Every counter only grows, so the merge of two copies
    is the pointwise maximum (a grow-only counter join): commutative,
    associative and idempotent.

    {b Coverage.} [through_seq] is the last commit sequence counted.
    [lower_bound] is set when the counters were seeded from history that had
    already been folded without them (an archive written before this value
    existed): such history kept removals but no inserts, so every count is a
    lower bound. *)

type counter =
  { inserted : int (** Commits whose added facts include this id. *)
  ; retracted : int (** Removals of this id by an explicit retraction. *)
  ; removed_otherwise : int (** Removals of this id for any other reason. *)
  ; last_retracted_at : float option (** Commit time of the latest retraction. *)
  }

type removal_kind =
  | Retraction
  | Other_removal

type t = private
  { through_seq : int
  ; lower_bound : bool
  ; by_id : counter Map.Make(String).t
  }

val empty : t
val zero : counter
val equal : t -> t -> bool

val has_exact_coverage : t -> through_seq:int -> bool
val mark_lower_bound : t -> t

(** The counters of one id; {!zero} for an id never seen. *)
val find : t -> string -> counter

(** [inserted + retracted + removed_otherwise], saturated at [Int.max_int]. *)
val causal_length : counter -> int

(** Whether the counters say the id is held: an odd causal length. Only
    meaningful when [lower_bound] is false. *)
val present : counter -> bool

(** Count one committed sequence. An id listed more than once in [added]
    counts one insert, as {!Keeper_memory_id_history} counts commits. *)
val record_commit
  :  t
  -> seq:int
  -> at:float
  -> added:string list
  -> removed:(string * removal_kind) list
  -> t

(** Count removals recorded without a sequence (legacy folded [Left] rows)
    and mark the result a lower bound. *)
val seed_from_removals : t -> (string * removal_kind * float) list -> t

val join : t -> t -> t

(** Archive rows. One header row carries [through_seq] and [lower_bound];
    one row per id carries its counters. A v2 header binds the cardinality
    and digest of the complete map. Legacy headers can supply lower bounds. *)
val header_json : t -> Yojson.Safe.t

val rows_json : t -> Yojson.Safe.t list

type row =
  | Header of t
  | Checked_header of t * int * string
  | Id_row of t

(** [None] for JSON that is not one of this value's rows. *)
val row_of_json : Yojson.Safe.t -> row option

type scan
val start : scan
val accept : scan -> row -> scan

val legacy_frontier : scan -> int option
(** Original complete-prefix declaration of a single v1 header. Only use
    after [finish] succeeds. Its presence cannot certify the ID counts. *)

(** Rows without a header are usable only when independently reproduced
    by the unsequenced sidecar. Reject inconsistent or repeated headers. *)
val finish : scan -> seed:(unit -> t) -> (t option, unit) result
