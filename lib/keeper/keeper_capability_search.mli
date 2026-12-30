(** Structured lexical search over one already-authorized Keeper capability
    catalog. SQLite FTS5 owns tokenization and BM25 ranking; this module adds
    no stop-word, substring, regular-expression, or intent heuristics. *)

type 'a document =
  { payload : 'a
  ; name : string
  ; description : string
  ; invocation_name : string option
  }

type 'a hit =
  { document : 'a document
  ; bm25 : float
  }

type error =
  | Empty_query
  | Index_unavailable of string
  | Invalid_query of string

type query = Literal of string | Fts5 of string
(** [Literal] finds a document that holds any whitespace-separated word of the
    text, and scores the whole text as one more term. SQLite owns the
    tokenization of each word, so a hyphenated name stays one phrase.
    Exact names take priority in literal results. Punctuation and operators
    are text. [Fts5] explicitly selects the advanced
    expression grammar. Invalid expressions are rejected without a literal
    fallback. *)

val search : query:query -> 'a document list -> ('a hit list, error) result
(** Every match, best first. How many of them to show is the caller's. *)
val error_to_yojson : error -> Yojson.Safe.t
