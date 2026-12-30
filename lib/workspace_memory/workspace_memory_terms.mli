(** Literal evidence for the shared reader. The query is the only source
    of disclosed words. No facts, facets or hidden rows supply text. *)

val max_query_bytes : int
val max_words : int

type t = private { words : string list; shortened : bool }

val world : string -> t
(** The bounded World query, in first-occurrence order. *)

val curator : string -> t
(** Read the Curator's existing whitespace-separated words for disclosure
    only. Outside the same bounds, give no explanation. This does not change
    what the Curator ranks. *)

type evidence = Omitted | Matched of string list

val partial : t -> text:string -> evidence
(** For a partial hit only, return the literal words this text contains.
    A shortened query yields [Omitted]. A tokenizer-only hit can have zero
    literal matches. *)

val fields : evidence -> (string * Yojson.Safe.t) list
(** Emit [matched_terms] only when evidence was available. *)

val recorded :
  t -> partial:bool -> (string * Yojson.Safe.t) list -> evidence option
(** Read recorded evidence for one hit. Absent evidence is [Some Omitted].
    A present list must be a proper subsequence of an unshortened query on
    a partial hit. Malformed evidence rejects the capture. The current
    index cannot vouch for the old text or facets. *)
