(** Lexical membership and ordering for Keeper memory queries. *)

type coverage = Complete | Index_unavailable

type 'a t =
  { whole : 'a list
  ; all_terms : 'a list
  ; fragments : 'a list
  ; coverage : coverage
  }

val combine : coverage -> coverage -> coverage
val items : 'a t -> 'a list

val select :
  ?file_path_of:('a -> string option) ->
  rank:(unit -> ((int * float) list, Keeper_memory_search_index.error) result) ->
  claim_of:('a -> string) -> query:string -> 'a list -> 'a t
(** Whole-query hits keep store order. Within the remaining lexical hits,
    those containing every literal term precede partial hits. An exact file
    path or basename can supply a term. The order in each group is the index
    order, or store order after an index failure. A fallback scan cannot
    certify Unicode matches or ranking and returns [Index_unavailable]. *)

val search :
  ?file_path_of:('a -> string option) ->
  claim_of:('a -> string) -> query:string -> 'a list -> 'a t
(** Same selection with a transient index over the supplied claims. *)
