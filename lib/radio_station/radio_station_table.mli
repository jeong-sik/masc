(** Reading the tables of a station's settings. An error names the table and
    the key it is about. *)

type table = { place : string; fields : (string * Otoml.t) list }
(** [place] is what an error calls it. *)

val whole_file : string
(** The place of the outermost table. *)

val error : ('a, unit, string, ('b, string) result) format4 -> 'a

val table : string -> Otoml.t -> (table, string) result
(** The table at a place. *)

val of_json : Yojson.Safe.t -> (Otoml.t, string) result
(** What a page asks for, so that one reader does for a file and for a page.
    Refused: a [null], which a file cannot have, and a key that is there twice. *)

val only : string list -> table -> (unit, string) result
(** Refuses a key that is not in the list. *)

val find : table -> string -> Otoml.t option

val inside : table -> string -> (table, string) result
(** The table under a key. One that is left out has nothing in it. *)

(** {1 What a value is} *)

val text_of : Otoml.t -> string option
val whole_of : Otoml.t -> int option
val number_of : Otoml.t -> float option
(** A whole number, too. *)

val flag_of : Otoml.t -> bool option

(** {1 The value under a key}
    [read] takes a text as the station keeps it, or says what it must be. *)

val whole : ?least:int -> most:int -> default:int -> table -> string -> (int, string) result
val flag : ?default:bool -> table -> string -> (bool, string) result
val read_text : string -> (string -> ('a, string) result) -> Otoml.t -> ('a, string) result
val required : (string -> ('a, string) result) -> table -> string -> ('a, string) result
val given : (string -> ('a, string) result) -> table -> string -> ('a option, string) result
val given_or : 'a -> (string -> ('a, string) result) -> table -> string -> ('a, string) result

val filled : (string -> ('a, string) result) -> table -> string -> ('a option, string) result
(** {!given}, where an empty text counts as left out. *)

val filled_or : 'a -> (string -> ('a, string) result) -> table -> string -> ('a, string) result

val items : table -> string -> (Otoml.t list, string) result
(** A list. One that is left out is empty. *)

val texts : (string -> ('a, string) result) -> table -> string -> ('a list, string) result

val entries :
  (string -> ('a, string) result) -> (string -> Otoml.t -> ('b, string) result) -> table -> (('a * 'b) list, string) result
(** Every entry of a table whose keys are names. *)
