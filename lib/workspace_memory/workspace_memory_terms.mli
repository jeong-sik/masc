(** Literal evidence for the shared reader. The query is the only source
    of disclosed words. No facts, facets or hidden rows supply text. *)

val max_query_bytes : int
val max_words : int

val for_index : string -> string
(** Use one ASCII space per Unicode White_Space character for lookup.
    Check byte limits on the original input. *)

type t = private { expression : string; words : string list; shortened : bool }

val world : string -> t
(** The bounded World query, in first-occurrence order. *)

val curator : string -> t
(** The Curator ranks the whole expression. Only its explanation is
    subject to the byte and distinct word limits. *)

val search_fields : query:string -> t -> (string * Yojson.Safe.t) list
(** The expression used to split words, when different from the supplied
    text and within the shared disclosure bounds. Shortened queries have
    no word-level evidence. *)

val recorded_world : query:string -> (string * Yojson.Safe.t) list -> t option
(** Read the query as searched. A separate expression must be derived
    from the recorded input. No document is re-read. *)

type evidence = Omitted | Matched of string list

val partial : t -> text:string -> evidence
(** For a partial hit only, return the literal words this text contains.
    A shortened query yields [Omitted]. A tokenizer-only hit can have zero
    literal matches. *)

val fields : evidence -> (string * Yojson.Safe.t) list
(** Emit [matched_terms] only when evidence was available. *)

val positions : t -> evidence list -> int list option
(** Positions with complete coverage on an unshortened result page. *)

val position_fields : int list option -> (string * Yojson.Safe.t) list

val recorded_positions :
  total:int -> shown:int -> complete:int option -> (string * Yojson.Safe.t) list ->
  int list option option
(** [None] rejects a malformed or impossible page. [Some None] means this
    record had no positions. Counts include hits beyond the page. *)

val recorded :
  t -> partial:bool -> (string * Yojson.Safe.t) list -> evidence option
(** Read recorded evidence for one hit. Absent evidence is [Some Omitted].
    A present list must be a proper subsequence of an unshortened query on
    a partial hit. Malformed evidence rejects the capture. The current
    index cannot vouch for the old text or facets. *)
