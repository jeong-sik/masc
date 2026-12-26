(** The command line the server starts a Keeper's process with. It is no command
    of a person's: [masc --help] does not list it. *)

type t =
  { base_path : string
  ; keeper_name : string
  }

val to_argv : executable:string -> t -> string list
val of_argv : string array -> t option
