(** The public Board threads behind one complete proposal. A comment is
    evidence only after the Board confirms it belongs to that public post.
    Two different posts can still share a producing turn, linked
    conversation, file or source URL. Only digests of recorded identities
    are stored. No source text is compared or URL fetched. *)
type t

val trace :
  find:(string -> Keeper_memory_os_types.fact option) -> string list -> t option
(** Trace every cited fact through its premises in the exact snapshot shown
    to the Librarian. [None] if any origin is unknown, personal, missing,
    cyclic, an unconfirmed Board reference or a transcript without an external
    source identity. The Board's evidence read checks source availability. *)

val disjoint : t -> t -> bool
(** True when both proposals have complete records and share no recorded
    origin. The comparison covers direct links on cited posts and comments.
    It does not follow a chain through uncited posts. Older post-only proofs
    still round-trip but cannot establish independence for a new promotion. *)

val union : t list -> t list -> t list
(** Preserve each complete proposal as a unit, deduplicating replays. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
