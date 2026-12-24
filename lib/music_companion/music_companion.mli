(** The installed music programs. [scripts/install-alphatex.sh] puts each
    version in a folder that is named by its revision, and links
    [masc-alphatex] on [PATH] into the one in use. *)

(** Why the folder in use cannot be told. *)
type unread =
  | Not_on_path
  | Unresolved of string
  | Not_revisioned of string

val bundle : unit -> (string, unread) result
(** The folder that [masc-alphatex] on [PATH] links into. *)

val node : unit -> string option
(** The Node program on [PATH]. *)

type place = { node : string; bundle : string }

val holding : string -> (place, string) result
(** The folder in use with the Node program, when the folder holds this file.
    [Error] says what is missing. *)
