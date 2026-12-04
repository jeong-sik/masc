(** Lexical membership and ordering for Keeper memory queries. *)

type coverage = Complete | Index_unavailable

type 'a t =
  { whole : 'a list
  ; fragments : 'a list
  ; coverage : coverage
  }

val combine : coverage -> coverage -> coverage
val items : 'a t -> 'a list

val select :
  ?file_path_of:('a -> string option) ->
  rank:(unit -> ((int * float) list, Keeper_memory_search_index.error) result) ->
  claim_of:('a -> string) -> query:string -> 'a list -> 'a t
(** Whole-query hits keep store order. Ranked fragments follow, admitting
    exact file locators as well as lexical hits. On index failure a literal
    scan keeps matches on any term, in store order. This scan cannot certify
    the index's Unicode matches or ranking and returns [Index_unavailable]. *)

val search :
  ?file_path_of:('a -> string option) ->
  claim_of:('a -> string) -> query:string -> 'a list -> 'a t
(** Same selection with a transient index over the supplied claims. *)
