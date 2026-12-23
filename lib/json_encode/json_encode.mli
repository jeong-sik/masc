(** JSON values for optional fields and lists of strings.

    [None] is [`Null]. The result types are open, so the same function
    serves [Yojson.Safe.t] and [Yojson.Basic.t]. *)

val option : ('a -> ([> `Null ] as 'json)) -> 'a option -> 'json
val string_opt : string option -> [> `Null | `String of string ]
val int_opt : int option -> [> `Int of int | `Null ]
val float_opt : float option -> [> `Float of float | `Null ]
val bool_opt : bool option -> [> `Bool of bool | `Null ]
val string_list : string list -> [> `List of [> `String of string ] list ]
