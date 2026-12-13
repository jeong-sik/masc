(** Field checks shared by checkpoint heads, segments and bundle headers.
    Keep the original JSON associations so duplicate keys remain observable. *)

type t = (string * Yojson.Safe.t) list

val exact : what:string -> string list -> t -> (unit, string) result
(** Require each expected name exactly once, in any order. *)

val string : what:string -> t -> string -> (string, string) result
val integer : what:string -> t -> string -> (int, string) result
val list : what:string -> t -> string -> (Yojson.Safe.t list, string) result

val digest_of_hex : string -> (string, string) result
(** Accept exactly 64 lowercase hexadecimal characters. *)
