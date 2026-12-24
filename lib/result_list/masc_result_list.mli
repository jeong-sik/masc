(** Traversal of a list by a fallible operation. *)

val map : ('a -> ('b, 'e) result) -> 'a list -> ('b list, 'e) result
(** Call the operation once per item from left to right. Return the first
    error immediately without visiting the suffix. Preserve order on
    success and propagate exceptions from the operation unchanged. *)

val mapi : (int -> 'a -> ('b, 'e) result) -> 'a list -> ('b list, 'e) result
(** Like [map], passing the zero-based index before each item. *)

val iter : ('a -> ('b, 'e) result) -> 'a list -> (unit, 'e) result
(** Like [map] for validation and other operations whose successful
    values can be discarded. No output list is built. *)
