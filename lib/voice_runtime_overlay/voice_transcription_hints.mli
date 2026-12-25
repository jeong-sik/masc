(** What a caller already knows about a recording: the languages spoken in it
    and the names that may be said.

    A transcriber that takes them can write a name the way it was given rather
    than the way it sounded. Which transcribers take them is
    {!Voice_runtime_overlay.hint_use}. *)

type t

val none : t

val is_none : t -> bool

val make : languages:string list -> names:string list -> (t, string) result
(** A language is a two-letter ISO 639-1 code in lower case. A name is one
    line without [<] or [>]: OpenAI refuses the whole request for either, so
    the name is refused here, before a recording is sent. [Error] is a
    sentence for the caller. *)

val languages : t -> string list
val names : t -> string list

val to_query : t -> (string * string list) list
(** The query of a request that carries these hints beside the recording,
    which is the request's body. *)

val of_query : (string * string list) list -> (t, string) result
(** The hints a query carries, checked as {!make} checks them. Other
    parameters are not hints and are left alone. *)
