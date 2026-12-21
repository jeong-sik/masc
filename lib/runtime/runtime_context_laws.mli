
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
