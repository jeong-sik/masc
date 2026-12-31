(** A file that holds one secret of the server, at the path a key of
    runtime.toml names. *)

val read : base_path:string -> toml_key:string -> string -> (string, string) result
(** The secret in the file at this path, without the white space around it.
    The path is absolute, outside the config root and outside [.masc/secrets],
    whose files are projected into Docker Keepers. The file belongs to the
    server's user, in a folder only that user can write, and only its owner can
    read it. An [Error] names [toml_key] and what is wrong, neither the content
    nor where the file is. *)
