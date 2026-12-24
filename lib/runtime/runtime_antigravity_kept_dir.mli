(** The [--gemini-dir] that the hosts of one Antigravity Keeper use one after
    another.

    agy looks for a conversation only in the folder it was started with, in
    [antigravity-cli/conversations] and [antigravity-cli/brain]. In another
    folder [session/resume] and [session/load] both refuse it (agy 1.6.3,
    2026-12-24). A conversation also names the files in [brain] by their
    absolute path, so the folder keeps its path.

    Those two folders are the conversations. Everything else belongs to one
    host: the settings, the MCP address and the copy of the login that MASC
    writes, and the caches and logs agy makes again when they are gone. *)

type t
(** One host's use of the folder. *)

val dir : t -> string

val brain : string -> string
(** [brain gemini_dir] is where agy keeps what a conversation refers to by
    path. agy 1.6.3 puts an MCP result over 10,240 bytes there, in
    [<conversation>/.system_generated/steps/<n>/output.txt], and shows the
    model the path in its place. *)

val take : string -> t
(** [take dir] gives the folder to a new host. What MASC wrote for an earlier
    host is removed, and [antigravity-cli] is there. [dir] is an existing
    folder of the current user. Raises [Sys_error] or [Unix.Unix_error].

    The host before it has been closed, but its child can outlive the wait for
    its end. agy reads its MCP address once, at its start, so that child keeps
    its own. *)

val leave : t -> (string list -> 'a) -> 'a
(** [leave t remove] calls [remove] once with the paths that go with this
    host: everything in the folder but the conversations. The list is empty
    when another host has taken the folder since, and when this host has left
    it before. No host takes the folder while [remove] runs. *)

val sweep : string -> (string * string) list
(** [sweep dir] removes what the host of a server that was killed left in
    [dir], the copy of the login among it: everything but the conversations.
    Returns each path that could not be removed and why; the others are gone.
    Does nothing while a host of this server has the folder. *)
