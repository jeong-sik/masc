
module Nat :
 sig
 end

type scope =
| Binding
| Provider
| Model

type source =
| Override
| Capability
| Override_clamped_by_capability
| Provider_override
| Binding_override
| Provider_override_clamped_by_capability
| Binding_override_clamped_by_capability

val declared : int option -> int option -> int option -> (scope * int) option

val origin : scope -> bool -> source

val positive : int option -> int option

val effective : (scope * int) option -> int option -> (int * source) option

val requested : int -> int option -> int * int

val tighter : ('a1 -> int) -> 'a1 -> 'a1 -> 'a1

val admits_spare : int -> int option -> bool

type 'a compaction =
| No_compaction_observed
| Compacted
| Compaction_unknown of 'a

val combine_compaction : 'a1 compaction -> 'a1 compaction -> 'a1 compaction

val refresh_required : 'a1 compaction -> bool
