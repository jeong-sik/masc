(** The bytes a private JSONL file must hold, kept as the pieces they arrived
    in. Reading a file gives one piece; appending a row adds one piece and
    leaves every earlier piece as the same physical string. Nothing here joins
    pieces into one string, so a writer cannot copy the whole file back into
    memory to describe one appended row.

    Pieces are kept in a balanced tree keyed by the file offset where each one
    starts. Every piece is non-empty and the pieces cover [[0, length)] in
    order. [Fs_compat] exposes this module as [Private_jsonl_content]. *)

type t

val of_read : string -> t
(** [of_read bytes] holds [bytes] as one piece without copying it. The empty
    string gives the empty content. *)

val append : t -> string -> t
(** [append t piece] adds [piece] after the last byte of [t] in O(log pieces).
    Earlier pieces stay the same physical strings. An empty [piece] returns
    [t]. *)

val length : t -> int
(** Total bytes across all pieces. *)

val equal : t -> t -> bool
(** [true] when both hold the same bytes, wherever either was split into
    pieces. Physically equal values are equal without reading a byte. Other
    values are compared eight bytes at a time across piece boundaries. *)

val fold_pieces : t -> init:'a -> f:('a -> offset:int -> string -> 'a) -> 'a
(** Visit the pieces in file order. [offset] is where the piece starts in the
    file. Every piece passed to [f] is non-empty. *)

val blit : t -> src_offset:int -> Bytes.t -> dst_offset:int -> len:int -> unit
(** [blit t ~src_offset dst ~dst_offset ~len] copies file bytes
    [[src_offset, src_offset + len)] into [dst] at [dst_offset]. The range may
    cross piece boundaries; finding its first piece is O(log pieces). Raises
    [Invalid_argument] when [len] is negative or either range falls outside
    [t] or [dst], as [Bytes.blit_string] does. *)
