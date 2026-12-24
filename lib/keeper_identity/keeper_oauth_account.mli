(** Which of a Keeper's logins at one service a credential belongs to.

    A Keeper can sign in to one service as more than one account: a work and
    a personal Google account, both on Google Calendar. Each login keeps its
    tokens, its tool list and its client record apart from the others, so a
    second login never overwrites the first.

    The name is the operator's. It becomes part of where a login's state is
    kept, so it is held to characters that are safe in a path component and,
    upper-cased, in an environment variable name.

    {!default} is the first account, and the only one there was before a
    Keeper could hold several. Its places are the declaration's own,
    unchanged, so a login made before accounts existed is the default
    account's login with nothing moved. *)

type t = private string

val default : t
(** Spelled [default]. *)

val of_string : string -> (t, string) result
(** 1 to 24 characters of [a-z], [0-9] and [-], starting with a letter or a
    digit. [Error] says what is wrong in words an operator can act on. *)

val to_string : t -> string
val equal : t -> t -> bool
val is_default : t -> bool

val env_name : t -> declared:string -> string
(** The secret projection entry this account's value goes under, given the
    one the declaration names. The default account's is [declared]; any
    other is [declared ^ "__" ^ NAME], [NAME] upper-cased with [-] as [_].
    The name has no [_] of its own, so two names never meet in one entry. *)

val container_path : t -> declared:string -> string
(** The file this account's value goes in, given the one the declaration
    names. The default account's is [declared]; any other is
    [declared ^ "." ^ name], in the same directory. *)

val within : t -> dir:string -> string
(** The directory this account's per-provider files go in, given the one a
    Keeper's files go in. The default account's is [dir] itself; any other is
    its subdirectory [dir/name]. A name has no [.], so the subdirectory never
    meets a [<provider>.json] beside it. *)

val entries : string -> (string list, string) result
(** The names in a directory. [Ok []] when it is not there, which is nothing
    filed yet. An [Error] when it is there and cannot be listed, is not a
    directory, or cannot be reached (a parent that denies the search). The
    reason names no path, because it reaches a dashboard. *)

val presence : string -> (bool, string) result
(** Whether anything is at a path. [Ok false] is only a missing entry: a file
    behind a directory that denies the search is an [Error], not "nothing
    filed". *)

val filed : dir:string -> file:string -> (t list, string) result
(** The accounts with [file] in their {!within} directory of [dir]: {!default}
    first when [dir/file] is there, then the others by name. An entry of [dir]
    that is not an account name is not one masc wrote, and is not listed. A
    [file] that cannot be checked is listed, so that its reader says why
    rather than the account going missing. An [Error] when [dir] cannot be
    listed, as {!entries} says. *)
