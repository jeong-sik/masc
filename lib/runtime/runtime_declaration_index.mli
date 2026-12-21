(** An ordered declaration list and its lookup table are published as a
    single immutable value. Repeated keys are kept in declaration order. *)
type 'a t

val make : key:('a -> string) -> 'a list -> 'a t
val rows : 'a t -> 'a list
val find : 'a t -> string -> 'a option
(** First declaration, with exact string equality. *)

val matching : 'a t -> string -> 'a list
(** All rows with this key, in the same order as {!rows}. *)

val first_per_scope
  :  scope:('a -> Runtime_quota_window.scope)
  -> select:('a -> 'b option)
  -> 'a list
  -> 'b list
(** Visit rows in order. A rejection leaves the scope available to the
    next row. Once a row is selected no sibling is inspected by [select]. *)
