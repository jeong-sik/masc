(** Where the walk hook asks
    ([docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md] §4.3).

    A desk listens on a Unix socket in a private directory. Each Codex thread
    that carries a walk is opened here as a session, under the thread's id,
    with the function that answers its questions. The desk keeps what each
    session was asked and what it answered, in memory, until the session is
    closed. A question that names no open session is refused and counted.

    One desk serves every such thread of the server, so the hook's command
    line is the same for all of them ({!hook_command}). *)

type t

(** One question the desk answered. *)
type asked =
  { question : Codex_walk_hook.question
  ; reply : Codex_walk_hook.reply
  }

val start : sw:Eio.Switch.t -> directory:string -> (t, string) result
(** Binds the socket in [directory] and answers until [sw] ends, when the
    socket's file is removed too. [directory] is the caller's: an existing
    directory by an absolute path, owned by this process's user with mode
    0700, short enough for a socket path, and holding nothing where the
    socket goes. [Error] names what is wrong with it. A socket already there
    is left alone, whoever made it: the desk removes only the one it bound.
    Called inside an Eio event loop. Raises when [sw] has already ended.

    The desk accepts in a fiber of [sw]. An accept that fails fails [sw]: a
    desk that no longer answers is not left standing. *)

val socket : t -> string

val hook_command : t -> program:string -> string
(** The command line for Codex: the hook executable [program] asking this
    desk's socket ({!Codex_walk_hook.command}). *)

val open_session
  :  t
  -> session_id:string
  -> answer:(Codex_walk_hook.question -> Codex_walk_hook.reply)
  -> (unit, string) result
(** From now on a question that names [session_id] gets [answer]'s reply.
    [answer] runs under the desk's lock, so it must not wait for anything.
    [Error] when the session is already open. *)

val asked : t -> session_id:string -> asked list
(** What the open session was asked so far, oldest first; empty for a session
    that is not open. *)

val close_session : t -> session_id:string -> asked list
(** Closes the session and returns what it was asked, oldest first. A
    question that names it afterwards is refused like one for any session
    that is not open. *)

val strays : t -> int
(** How many questions named no open session. Each was refused. *)

val unread : t -> int
(** How many connections sent something that is not a question. Each was
    answered with a refusal. *)
