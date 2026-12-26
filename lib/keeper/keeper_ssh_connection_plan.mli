(** Which SSH connection to one machine a command uses, and when a connection
    is let go of (RFC an-ssh-connection-is-opened-once-and-used-again, §3).

    A plan holds at most one connection that takes new commands, and the ones
    let go of that still carry a command. Nothing here starts a process, reads
    a file or looks at a clock. The owner ({!Keeper_ssh_connection}) reports
    what happened, keeps the plan that comes back and ends the connections it
    is told to end.

    ['c] is the owner's connection. Two are the same one when they are
    physically equal. *)

type files
(** The contents of the key file and of the host key file, as digests. *)

val files : identity:string -> known_hosts:string -> files
(** From the contents of the two files. *)

(** Why a connection takes no more commands. The commands it carries go on. *)
type let_go =
  | Files_changed  (** The key or host key file no longer holds what it was opened with. *)
  | Files_unreadable
  | Served_long_enough
  | Silent  (** It is up, and one command's end of it said nothing for too long. *)
  | Session_refused
      (** It is up, and could not run one more command: the machine refused
          the session, or the socket is gone. A login shell that a signal
          killed looks the same. *)

type 'c held = private
  { connection : 'c
  ; files : files  (** What the two files held just before it was opened. *)
  ; users : int  (** Who waits for it, may use it or runs a command on it. *)
  }

type 'c draining = private
  { leaving : 'c
  ; still_used_by : int  (** At least one. *)
  ; why : let_go
  }

type 'c accepting =
  | Nothing
  | Opening of 'c held
  | Open of 'c held

type 'c t = private
  | Serving of
      { accepting : 'c accepting
      ; draining : 'c draining list
      }
  | Cut  (** No command gets a connection any more. *)

val none : 'c t
(** A machine nothing was sent to yet. *)

val cut : 'c t
(** The plan once the owner ends every connection, whoever uses it. *)

type 'c after =
  { plan : 'c t
  ; finish : ('c * let_go) list
      (** Let go of, and nobody uses them: end them now. Each connection is
          named once. *)
  }

(** What a command does next. With a connection it counts as one of its users
    until {!leave}. *)
type 'c use =
  | Use of 'c  (** It is open. *)
  | Wait of 'c  (** Someone is opening it. Then {!want_after_opening}. *)
  | Start of 'c  (** Open this one, which nobody has started. Then as for [Wait]. *)
  | Cut_off

val want : 'c t -> files -> fresh:(unit -> 'c) -> 'c after * 'c use
(** A command asks, with what the two files hold now. An open connection those
    files did not open is let go of. [fresh] makes the value a [Start] names. *)

val want_after_opening :
  'c t -> 'c -> files -> fresh:(unit -> 'c) -> ('c after * 'c use) option
(** {!want} for a command that waited for this connection: it stops being one
    of its users and asks again. [None] when the connection has ended since,
    so a machine that hangs up on every login is not dialled in a loop. *)

val join : 'c t -> 'c -> 'c t
(** One more user of a connection whose user is asking. *)

val leave : 'c t -> 'c -> 'c after
(** One user less. A connection that takes new commands stays without users. *)

val opened : 'c t -> 'c -> 'c t

val release : 'c t -> 'c -> let_go -> 'c after
(** Let go of an open connection. One that is still opening is not touched: no
    command has used it, and whether it opens decides about it. *)

val files_unreadable : 'c t -> 'c after
(** A command could not read one of the two files: {!release} whatever
    connection takes new commands. *)

val ended : 'c t -> 'c -> 'c t
(** The connection is over, however it ended or if it never opened. *)
