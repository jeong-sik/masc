(** Lexical ranking of memory texts for [keeper_memory_search].

    Transient ranking builds a private in-memory SQLite FTS5 table over the
    supplied texts, asks it for every text holding any whitespace-separated term of
    the query, and drops the table. SQLite supplies trigram candidates and
    BM25 scores. {!String_util.Memory_term} defines the lexical boundaries.
    For indexed ASCII alphabetic words, SQLite's Porter tokenizer
    retrieves additional hits after the literal ranking. A literal
    hit keeps its original score and position. Evidence never includes a word solely
    because its stem matched. Per-Keeper cached
    ranking checks the supplied facts against the stored content digest.

    The table is built and queried as one job on the process domain pool when
    one is installed ({!Domain_pool_ref.submit_cpu_or_inline}), so the
    caller's domain keeps running its other fibers meanwhile.

    A term shorter than three UTF-8 characters cannot match FTS5 trigrams. The
    transient index finds its rows once per index and keeps them for later
    queries (RFC curator-ranks-each-short-term-once);
    the persistent index compares it with the Keeper's rows on each query.
    Both require ASCII alphanumeric endpoints to line up at every length.
    [RC] matches [RC는] and [RC-12], [cat] skips [concatenate] and [task-1]
    skips [task-10]. Korean terms remain searchable before a suffix.
    For a trigram term with interior occurrences in this corpus, count only
    aligned starts and recompute its document frequency before filtering or
    applying a limit. A hit uses its actual occurrence count and the
    document's trigram length in the same BM25 calculation as FTS5.
    Lengths assume UTF-8 without embedded NUL. Malformed input can have
    a different token count in the underlying SQLite version.
    Repeated query terms retain their multiplicity. Corpus statistics use
    the same input table as the trigrams, before owner or selected-source
    exclusions. *)

type error = Index_unavailable of string

val error_to_string : error -> string

module Query_key : sig
  type t

  val of_text : string -> t
  (** Equal keys give the same ranking on the same rows with the same
      exclusions and depth. Conservatively fold only ASCII case. *)

  val compare : t -> t -> int
end

val rank : query:string -> string list -> ((int * float) list, error) result
(** [rank ~query texts] is the positions in [texts] of the texts holding any
    term of [query], followed by additional stem matches. Each list has
    its own BM25 scores (lower is better within a list, ties keep input
    order). A query with no term ranks nothing. *)

val rank_by : query:string -> claim_of:('a -> string) -> 'a list -> ((int * float) list, error) result
(** Rank immutable rows as {!rank} would rank their claims. For a nonempty
    query and rows, [claim_of] runs in the same CPU job as SQLite indexing. *)

val rank_many : queries:string list -> string list -> ((int * float) list list, error) result
(** Rank several queries against one transient FTS5 table, in query order.
    The table is built once and closed before this function returns. An empty
    query has an empty result; an index error fails the whole batch. *)

type batch_stats =
  { index_builds : int
  ; indexed_rows : int
  ; queries_executed : int
    (** Ranked expressions, including repeated rankings after a frame cut. *)
  ; eligibility_lookups : int
    (** Additional unscored index lookups for the lifetime of an overflow. *)
  }

val no_work : batch_stats
(** No table, ranking or eligibility lookup. *)

val rank_many_excluding_owners
  :  queries:(string * string) list
  -> texts:(string * string) list
  -> max_results:int
  -> (((int * float) list list * batch_stats), error) result
(** [(keeper_id, claim)] in both lists. The owner filter applies before the
    result bound, so a Keeper with many matching facts cannot crowd another
    Keeper out of the requested neighbor count.
    [max_results = 0] and empty/blank queries build no index. The stats report
    actual table construction and insertion, including the no-work case. *)

type neighbor_query = { owner : string; text : string; limit : int }
(** One plain-text search against other owners, with its own result depth.
    Zero selects nothing. A negative limit refuses the batch. *)

module Remainder : sig
  type t
  val empty : t
  val union : t -> t -> t
  val has_more : selected:int -> t -> bool
end
(** Whether any undisplayed match stays eligible as a selection grows.
    Valid as long as every returned hit remains eligible. No source
    identity, score or text is retained. *)

type page = private { hits : (int * float) list; remainder : Remainder.t }

val with_neighbor_pages
  :  texts:(string * string) list
  -> subject_position:(int -> int option)
  -> (rank:(selected:int
            -> init:'acc
            -> visit:('acc -> 'key -> page -> 'acc)
            -> ('key * neighbor_query) list
            -> ('acc, error) result)
      -> 'a)
  -> 'a * batch_stats
(** As {!with_excluding_owners}, additionally tracking matches after each
    page's limit. Stats count ranked expressions. A trigram-only page
    can need a separate unscored lookup if its first unshown hit can
    become a subject before any shown hit. A zero limit and an empty
    query carry no observation. *)

val with_excluding_owners
  :  texts:(string * string) list
  -> subject_position:(int -> int option)
  -> (rank:(selected:int
            -> init:'acc
            -> visit:('acc -> 'key -> (int * float) list -> 'acc)
            -> ('key * neighbor_query) list
            -> ('acc, error) result)
      -> 'a)
  -> 'a * batch_stats
(** One transient table over [texts] for several rankings. [subject_position]
    maps an input ordinal to its zero-based position in the candidate batch,
    or [None] for an outside source. [f ~rank] may call
    [rank ~selected ~init ~visit queries] any number of times. Each query
    excludes both the owner and the first [selected] subjects before its
    own limit, keeping the same BM25 corpus across frame cuts. Fold its hits into the
    accumulator with [visit acc key hits] before searching the next query.
    Empty searches also visit their key. [visit] must be pure and safe on a
    worker domain. A subsequent failure discards the accumulator.
    The table is built once, on the first
    [rank] with work, and closed when [f] returns or raises. The stats count
    that build and every query any [rank] ran. Each build and each [rank] is
    one job on the process domain pool when the caller is an Eio fiber, and
    the jobs never overlap; [f] itself runs in the caller's thread. *)

(** {1 Persistent Per-Keeper SQLite WAL FTS5 Index}

    Each Keeper owns [<keepers_dir>/<keeper_id>.memory_fts.db] in SQLite WAL
    mode, accessed strictly off the main Eio domain via
    {!Domain_pool_ref.submit_io_or_inline}. Concurrent readers never block
    writers or sibling Keepers, and unchanged snapshots skip rebuilding. *)

type persistent_hit =
  { memory_id : string
  ; claim : string
  ; category : string
  ; score : float
  }

val db_suffix : string
val db_path : keepers_dir:string -> keeper_id:string -> string

(** Synchronize the persistent per-Keeper SQLite WAL FTS5 index with the
    ordinary facts of [snapshot]; personal facts are never indexed.
    Skips rebuild when the stored [(revision, content_sha256)] already matches.
    Returns the number of indexed facts. *)
val sync_snapshot
  :  keepers_dir:string
  -> keeper_id:string
  -> Keeper_memory_os_current_types.t
  -> (int, error) result

(** Query the persistent per-Keeper SQLite WAL FTS5 index directly off-domain.
    Returns matching facts in the same order as {!rank}. *)
val search_persistent
  :  keepers_dir:string
  -> keeper_id:string
  -> query:string
  -> limit:int
  -> (persistent_hit list, error) result

(** Sync-if-needed and rank [facts] against the persistent per-Keeper SQLite
    WAL FTS5 index, returning [(ordinal, score)] pairs aligned to [facts].
    If the derived on-disk index cannot answer, rank the same supplied claims
    with the transient FTS5 index. Return an error if both rankings fail. *)
val rank_persistent_for_facts
  :  keepers_dir:string
  -> keeper_id:string
  -> query:string
  -> Keeper_memory_os_types.fact list
  -> ((int * float) list, error) result
