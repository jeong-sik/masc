(** What the reads of the Models screen share: values of a closed set, and the
    models a service offers. Each names the field a wrong value came from. *)

open Wire_models

val closed : ('a * string) list -> string -> string -> ('a, string) result
(** [closed table path token]. *)

val optional : ('a -> ('b, string) result) -> 'a option -> ('b option, string) result

val each :
  string -> (string -> 'a -> ('b, string) result) -> 'a list -> ('b list, string) result
(** Every item is read under its place in the list, as in [offers[2]]. *)

val effort : string -> string -> (effort, string) result
val billing : string -> string -> (billing, string) result
val offer : string -> Model_settings_graphql_t.offer -> (offer, string) result
