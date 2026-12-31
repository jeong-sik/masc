(** Which container engine of this computer turns documents into pages, text
    and exported files. *)

type runtime =
  | Docker
  | Apple_container  (** One small VM for each conversion, on an Apple silicon Mac. *)

val toml_key : string
val store_name : string
val to_string : runtime -> string

val parse : string -> (runtime, string) result
(** A name that is neither engine is an error, not the default. *)

val runtime : unit -> (runtime, string) result
(** Read at each use. [Error] names the key. *)
