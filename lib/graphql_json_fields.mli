(** Reads one typed field of a JSON object, and says which field was not what it should be. *)

val assoc_member : 'a -> [< `Assoc of ('a * 'b) list | `Bool of 'c | `Float of 'd | `Int of 'e | `Intlit of 'f | `List of 'g | `Null | `String of 'h ] -> 'b option

val req_string : string -> [< `Assoc of (string * [< `Assoc of 'a | `Bool of 'b | `Float of 'c | `Int of 'd | `Intlit of 'e | `List of 'f | `Null | `String of 'g ]) list | `Bool of 'h | `Float of 'i | `Int of 'j | `Intlit of 'k | `List of 'l | `Null | `String of 'm ] -> ('g, string) result

val opt_string : string -> [< `Assoc of (string * [< `Assoc of 'a | `Bool of 'b | `Float of 'c | `Int of 'd | `Intlit of 'e | `List of 'f | `Null | `String of 'g ]) list | `Bool of 'h | `Float of 'i | `Int of 'j | `Intlit of 'k | `List of 'l | `Null | `String of 'm ] -> ('g option, string) result

val req_int : string -> [< `Assoc of (string * [< `Assoc of 'a | `Bool of 'b | `Float of 'c | `Int of 'd | `Intlit of 'e | `List of 'f | `Null | `String of 'g ]) list | `Bool of 'h | `Float of 'i | `Int of 'j | `Intlit of 'k | `List of 'l | `Null | `String of 'm ] -> ('d, string) result

val req_float : string -> [< `Assoc of (string * [< `Assoc of 'a | `Bool of 'b | `Float of float | `Int of int | `Intlit of 'c | `List of 'd | `Null | `String of 'e ]) list | `Bool of 'f | `Float of 'g | `Int of 'h | `Intlit of 'i | `List of 'j | `Null | `String of 'k ] -> (float, string) result

val opt_float : string -> [< `Assoc of (string * [< `Assoc of 'a | `Bool of 'b | `Float of float | `Int of int | `Intlit of 'c | `List of 'd | `Null | `String of 'e ]) list | `Bool of 'f | `Float of 'g | `Int of 'h | `Intlit of 'i | `List of 'j | `Null | `String of 'k ] -> (float option, string) result

val req_bool : string -> [< `Assoc of (string * [< `Assoc of 'a | `Bool of 'b | `Float of 'c | `Int of 'd | `Intlit of 'e | `List of 'f | `Null | `String of 'g ]) list | `Bool of 'h | `Float of 'i | `Int of 'j | `Intlit of 'k | `List of 'l | `Null | `String of 'm ] -> ('b, string) result

val opt_bool : string -> [< `Assoc of (string * [< `Assoc of 'a | `Bool of 'b | `Float of 'c | `Int of 'd | `Intlit of 'e | `List of 'f | `Null | `String of 'g ]) list | `Bool of 'h | `Float of 'i | `Int of 'j | `Intlit of 'k | `List of 'l | `Null | `String of 'm ] -> ('b option, string) result

val req_list : string -> [< `Assoc of (string * [< `Assoc of 'a | `Bool of 'b | `Float of 'c | `Int of 'd | `Intlit of 'e | `List of 'f | `Null | `String of 'g ]) list | `Bool of 'h | `Float of 'i | `Int of 'j | `Intlit of 'k | `List of 'l | `Null | `String of 'm ] -> ('f, string) result
