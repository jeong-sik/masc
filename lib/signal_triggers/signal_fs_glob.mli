(** The glob of an [fs_watch] watch, as {!Signal_fs.glob} reads it, and
    the parts {!Signal_fs.scan} follows. *)

type token
(** One step of a name's pattern. *)

type part =
  | Recursive  (** [**]: the directory and every directory under it. *)
  | Exact of string  (** Text without [*], [?] or [[]: that name exactly. *)
  | Pattern of token array  (** A shell pattern for one name, as [fnmatch] reads it. *)

type t = private part list
(** Never two [Recursive] in a row: they stand for what one does. Only
    {!of_string} makes one. *)

type error = Empty | Holds_nul | Not_utf8 | Absolute | Parent_traversal | No_part | Names_directories | Name_too_long

val of_string : string -> (t, error) result
(** {!Signal_fs.glob}. *)

val separator : char
(** What separates the parts of a glob and of a path: [/]. *)

val uchars : string -> Uchar.t array option
(** A name's characters, or [None] when it is not UTF-8. *)

val matches : token array -> Uchar.t array -> bool
(** Whether a pattern matches a whole name. *)
