(** Arrays built from lists that may be long, such as a conversation history. *)

val of_list : 'a list -> 'a array
(** The array [Array.of_list] returns, without the minor collection that
    [Array.of_list] forces on every domain when the list has more than 256
    items and its first item was allocated recently. For a short list the two
    cost the same. *)
