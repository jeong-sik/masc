(** The copy of config/runtime.toml embedded in this masc build.

    Some settings keep their default in that file instead of in code, and read
    it last: after the process environment and the workspace's own
    runtime.toml. A fresh workspace starts from the same file, so a workspace
    made before such a key existed gets the value a fresh one writes down. *)

val file : string
(** The embedded file's name, [runtime.toml]. A workspace's own file has the
    same name. *)

val document : unit -> (Otoml.t, string) result
(** This build's file, parsed on first use and kept. [Error] names why the
    build cannot supply it: the file is not embedded, or it does not parse. A
    reader that takes a whole table rather than one value starts here. *)

val string : string -> string
(** [string key] is the string at the dotted [key], such as
    ["otel.endpoint"]. Raises {!Env_config_core.Config_error} when this
    build's file does not parse, names no such key, or holds another type
    there: the build itself is broken, and nothing at runtime can supply the
    value. *)

val bool : string -> bool
(** As {!string}, for a boolean. *)

val int : string -> int
(** As {!string}, for an integer. *)

val float : string -> float
(** As {!string}, for a float. *)
