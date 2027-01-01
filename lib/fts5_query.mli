(** What a search asks of a SQLite FTS5 table.

    A table with the trigram tokenizer finds a word of three characters or more.
    For memory queries, terms below the trigram minimum and terms
    whose indexed occurrences cross an ASCII word boundary use verified
    frequencies and the same scoring formula as indexed terms. *)

val phrase : string -> string
(** The text as one FTS5 string, whatever characters it holds. *)

type words = private
  { indexed : string list
  ; counted : string list  (** Terms counted against the original text. *)
  ; forms : string list Set_util.StringMap.t
  }

val words : string list -> words option
(** [None] when there is no word. *)

val matching : words -> string option
(** Bound MATCH expression covering the indexed terms. *)

module Vocabulary : sig
  val replace : Sqlite3.db -> string Seq.t -> (unit, string) result
  (** Populate SQLite's Porter index with distinct alphabetic tokens
      within the caller's transaction, using exactly its documents. *)

  val related : Sqlite3.db -> string -> (string list, string) result
  (** Other whole words with the same English stem. *)

  val needed : words -> bool
end

type plan = private
  { literal : words
  ; related : words option
  }

val for_corpus :
  words -> related:(string -> (string list, 'error) result) ->
  probe:(string -> (String_util.Memory_term.occurrences, 'error) result) ->
  (plan, 'error) result
(** Rank the actual query independently from English stem relatives.
    The latter share a document frequency per query term. Even when the
    only literal occurrence belongs to the excluded author, the second
    ranking can surface a different author's evidence. *)

val ordered :
  key:('a -> 'key) -> compare:('a -> 'a -> int) -> 'a list -> 'a list -> 'a list
(** Sort each ranking separately. Each literal hit keeps its own score
    and position. Append only additional identities, before any limit. *)

val occurrences : words -> term:string -> string -> int
(** Count aligned starts for the specified ranking. The original query
    remains the sole input to literal evidence. *)

val probe_field :
  term:string -> String_util.Memory_term.occurrences ->
  string -> String_util.Memory_term.occurrences
(** Accumulate the term's indexed occurrences using the same case folding
    as the scorer. This does not broaden literal evidence. *)

val counted_terms : words -> (string * int) list
(** The counted terms and multiplicities used by both scoring paths, in
    their accumulation order. ASCII case variants share one count. *)

val scored_documents : table:string -> select:string -> words -> string * Sqlite3.Data.t list
(** One statement and its bindings. Supply static SQL for [table] and
    [select] (SELECT through the last column, qualifying rowid). Each
    document appears once in unspecified order with a final bm25 score or
    NULL. When there are no trigram hits, short terms or possible stem
    matches it returns no rows.
    Search terms are bound separately. *)

val full_text_score : Sqlite3.stmt -> int -> (float option, string) result
(** A column that holds a bm25 score, or NULL for a row the expression did not
    match. *)

type lengths

val lengths : string array -> lengths
(** Length factors for one searchable field per row. Compute once if any
    query needs short terms. We count Unicode trigrams in each field.
    For malformed UTF-8 or embedded NUL, the string decoder's length and
    a SQLite tokenizer's physical token count may differ. *)

type posting = { ordinal : int; frequency : int }

val add_counted_scores :
  words -> lengths:lengths -> postings:(string -> posting array) -> float option array -> unit
(** Extend the FTS5 scores in place. One cell per document, [None] for
    no full-text hit. [postings] supplies one positive frequency per matching
    ordinal in the same corpus as [lengths]. Score by FTS5 BM25 using the
    corpus before result exclusions. If no document has any trigrams, all
    lengths are equal and the frequency factor uses neutral length. *)

type 'a scan
val scan : plan -> 'a scan
val observe : 'a scan -> full_text:float option -> columns:string list -> (unit -> 'a) -> unit
(** Supply one row of the search corpus, including non-matches when
    counted terms or related forms are present. Supply the searchable columns separately:
    neither occurrences nor trigrams bridge a column boundary. The callback
    extracts a match while the SQLite statement still points at the row. *)

val scored :
  'a scan -> make:('a -> score:float -> 'b) ->
  key:('b -> 'key) -> compare:('b -> 'b -> int) -> 'b list
(** Finish both rankings with the weights from {!add_counted_scores} and
    return them in the order of {!ordered}. *)
