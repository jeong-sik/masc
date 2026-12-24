val of_string : string -> (string, string) result
(** Accept a non-empty UTF-8 absolute path (or [~] / [~/...] expanded against
    process [HOME]) without NUL bytes or surrounding whitespace. Preserve
    its exact spelling: an official client's credential store may use the home
    path text as part of its Keychain identity. *)

val of_string_under : home:string option -> string -> (string, string) result
(** Same as {!of_string}, expanding [~] / [~/...] only against the caller's
    explicit [home] instead of ambient process [HOME]. *)

val expand_tilde_under : home:string option -> string -> string
(** [~] and a leading [~/] read as [home]. Any other text, and any text when
    [home] is no absolute path, stays as it is. *)

val of_inherited : string -> (string, string) result
(** Resolve a relative inherited CLI home against this process's cwd. Unlike
    configured [account-home], CLI environment variables may be relative. No
    lexical or symlink canonicalization changes the selected path spelling. *)
