(** Lexical membership and ordering for Keeper memory queries. *)

type coverage = Complete | Index_unavailable

type reason

val reason_to_string : reason -> string
(** The stored name of the evidence for one returned hit. *)

val covers_all_terms : reason -> bool
(** Only a literal match of the full phrase or all terms establishes
    coverage. A related word from the index cannot establish it. *)

type 'a t =
  { hits : ('a * reason) list
  ; coverage : coverage
  }

val combine : coverage -> coverage -> coverage
val items : 'a t -> 'a list

val select :
  ?file_path_of:('a -> string option) ->
  rank:(unit -> ((int * float) list, Keeper_memory_search_index.error) result) ->
  claim_of:('a -> string) -> query:string -> 'a list -> 'a t
(** The index returns positions in rank order. A literal match describes a
    hit but never moves it ahead of a better-ranked claim. An exact path
    or basename addresses the file directly. A term naming a file can
    also retrieve an otherwise unranked row. A fallback scan uses store
    order and reports [Index_unavailable] when the index failed. *)

val search :
  ?file_path_of:('a -> string option) ->
  claim_of:('a -> string) -> query:string -> 'a list -> 'a t
(** Same selection with a transient index over the supplied claims. *)
