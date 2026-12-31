(** What a caller may send. One definition gives the JSON schema that the
    caller sees and the value that the worker reads. *)

type 'a t

val schema : 'a t -> Yojson.Safe.t

val read : 'a t -> string -> Yojson.Safe.t -> ('a, string) result
(** The string names the value in the refusal. *)

val told : string -> 'a t -> 'a t
(** With these words about it in its schema, in place of those that it had. *)

val marked : string * Yojson.Safe.t -> 'a t -> 'a t
(** With this member in its schema, for whoever passes the value on. It takes
    the place of one of the same name. Nothing is checked by it. *)

val text : string t
(** Not blank, and UTF-8. *)

val blank_at_an_end : string -> bool
(** The text begins or ends with a blank. *)

val at_most : int -> string t
(** A {!text} of at most this many characters. *)

val any_text : string t
(** UTF-8, and perhaps empty. *)

val one_of : (string * 'a) list -> 'a t
(** One of these words, and what it stands for. A repeated word appears
    once in the schema and keeps its first meaning. *)

val checked : ('a -> ('b, string) result) -> 'a t -> 'b t
(** Reads further than a schema can say. The refusal continues a sentence that
    begins with the name of the value. *)

val whole : least:int -> most:int -> int t

val largest : int
(** The largest whole number that JavaScript keeps exactly. *)

val count : int t
(** From 0 to {!largest}. *)

val number : float t
(** Finite. *)

val flag : bool t

val anything : Yojson.Safe.t t
(** Any JSON, for whoever reads it further. *)

val many : ?least:int -> ?most:int -> 'a t -> 'a list t
(** Both bounds are inclusive. Check the list size before reading an item. A
    refusal names the first item that is wrong by its place, counted from 1. *)

val nothing_in_it : unit t
(** An empty array. *)

(** {1 Objects} *)

type 'a fields

val nothing : unit fields
val need : string -> 'a t -> 'a fields
val may : string -> 'a t -> 'a option fields
val ( let+ ) : 'a fields -> ('a -> 'b) -> 'b fields
val ( and+ ) : 'a fields -> 'b fields -> ('a * 'b) fields

val that : ('a -> ('b, string) result) -> 'a fields -> 'b fields
(** Reads further than one field at a time can. *)

val as_sent : 'a fields -> ('a * (string * Yojson.Safe.t) list) fields
(** The value with every field that was sent, unchanged. *)

val closed : 'a fields -> 'a t
(** An object with these fields and no other. *)

val by_name : 'a t -> (string * 'a) list t
(** An object whose fields have the names that the caller gives them. *)

val by_kind : (string * 'a fields) list -> 'a t
(** An object whose ["kind"] says which of these fields it has. *)
