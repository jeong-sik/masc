(** Readers for a Gemini payload whose errors say where it went wrong, such as
    ["gemini.candidates[0].finishReason:not_string(got int)"].

    A reader takes the value and the [path] it was found at. *)

type fields = (string * Yojson.Safe.t) list
type 'a reader = path:string -> Yojson.Safe.t -> ('a, string) result

val text : string reader

(** Text that is not blank. *)
val filled_text : string reader

val boolean : bool reader
val object_ : fields reader
val list : Yojson.Safe.t list reader

(** Preserve signed readings until the cumulative counters are combined. *)
val integer : int reader

(** A count that a negative number leaves at zero. *)
val clamped_count : int reader

(** A count that a negative number makes unreadable. *)
val natural : int reader

(** [optional read ~path key fields] is [None] when the object at [path] has no
    [key], or has [null] there. *)
val optional : 'a reader -> path:string -> string -> fields -> ('a option, string) result

val required : 'a reader -> path:string -> string -> fields -> ('a, string) result

(** Refuses an object with a member outside [keys]. *)
val only : string list -> path:string -> fields -> (unit, string) result
