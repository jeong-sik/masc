(** The environment an official client is spawned with, as ["NAME=value"]
    entries.

    Official-client subprocesses never inherit the server's raw environment:
    only the exact OS/runtime base keys in {!base_allowlist} (plus any
    explicit per-driver allowlist keys) are projected from the host
    environment. *)

val base_allowlist : string list
(** Exact-match OS/runtime base environment keys safe to inherit into an
    official-client child process. Contains process basics, locale, terminal
    display, XDG directories, and TLS CA bundles; contains no provider
    credentials, server tokens, proxy URLs, SSH agent sockets, dynamic-linker
    hooks, or runtime code-injection variables. *)

val is_base_allowed : string -> bool
(** [is_base_allowed name] is [true] iff [name] is in {!base_allowlist}. *)

val project_allowlist
  :  ?extra_allow:string list
  -> ?strip:string list
  -> ?strip_prefixes:string list
  -> ?overrides:(string * string) list
  -> string array
  -> string array
(** Project a host [Unix.environment]-shaped array onto the closed allowlist
    ({!base_allowlist} union [extra_allow]), dropping malformed entries
    without ['='] or with an empty key, dropping any key listed in [strip] or
    matching a prefix in [strip_prefixes] (after trimming and ignoring blank
    names), and finally binding [overrides] so those entries replace any
    inherited binding of the same name. *)

val set : (string * string) list -> string array -> string array
(** [set entries environment] is [environment] with each name of [entries]
    holding its value. An entry of [environment] with one of those names is
    dropped, so the child reads the value given here and never the one it
    would have inherited. *)

val non_empty : string -> string array -> string option
(** The value the environment gives a name, or [None] when it has none or an
    empty one. *)
