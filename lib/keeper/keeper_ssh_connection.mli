(** The SSH connections to one machine: opened once and used by many commands
    (RFC an-ssh-connection-is-opened-once-and-used-again, §3).

    A connection is one [ssh -M] child of the server. It runs the shim's
    [--probe] and then [cat] on the machine, so the shim's answer says that
    the login, the host key and the shim are all good, and the end of its
    input ends it, also when the server is killed. Every command is an
    [ssh -S] of its own over that connection, with its own input, output and
    exit code. An [ssh -S] that cannot use the connection ends; it never opens
    another one behind the server's back.

    {!Keeper_ssh_connection_plan} decides when to open, use and let go. This
    module starts and ends the processes. A value is used on the domain that
    created it, and raises [Invalid_argument] on another one. *)

type machine =
  { ssh : control:string list -> string list
    (** The [ssh] command line up to and including the login. [control] goes
        before any option of the same name, because ssh keeps the first. *)
  ; open_command : string
    (** For the machine's shell: prints the shim's [--probe] answer as its
        first line, then runs until its input ends. *)
  ; identity_file : string
  ; known_hosts_file : string
  }

type limits =
  { opens_within_sec : float  (** From starting [ssh -M] to the shim's answer. *)
  ; serves_for_sec : float  (** How long an open connection takes new commands. *)
  ; answers_within_sec : float
    (** How long an open connection may leave one command without its ready
        line, or a command whose input has ended without its end. A machine
        that stops answering loses the connection sooner, by ssh's own
        [ServerAliveInterval]. This is for a shell or a shim that hangs. *)
  }

val limits : opens_within_sec:float -> answers_within_sec:float -> limits
(** The third as the RFC sets it: 30 minutes (D1). *)

(** Why a connection is over. *)
type cause =
  | Host_failure of string  (** This host could not start its [ssh -M], or lost it. *)
  | No_answer  (** No line from the shim within [opens_within_sec]. *)
  | Not_a_shim of string  (** The machine's first line, which is not a shim's answer. *)
  | Ssh_exited of Unix.process_status
      (** [ssh -M] ended by itself: the login failed, or the connection broke. *)
  | Let_go of Keeper_ssh_connection_plan.let_go
  | Cut_off  (** {!cut}, or the server is stopping. *)

type ended =
  { cause : cause
  ; said : string  (** What [ssh -M] wrote to its stderr. *)
  }

val ended_to_string : ended -> string
(** Why, for a person, and then what [ssh -M] said. *)

type change =
  | Opened of Exec_ssh_protocol.probe
  | Not_opened of ended
  | Ended of
      { ended : ended
      ; open_sec : float
      ; commands : int  (** The commands that were on it then. *)
      }

type t

val create :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  env:string array ->
  on_change:(change -> unit) ->
  limits:limits ->
  machine ->
  t
(** Opens nothing yet. [sw] owns every [ssh], so it has to be the server's own
    switch: a connection outlives the turn whose command opened it, and a
    command that is given up is ended after its caller has gone. [env] is
    every [ssh]'s. [on_change] reports changes. It must not call {!cut},
    which can wait for the reporting fiber. An exception out of it is logged. *)

type lease
(** A use of an open connection. *)

type no_lease =
  | Files_unreadable of string  (** The key file or the host key file. *)
  | No_connection of ended
      (** It could not be opened, or was over before it could be used. *)

val no_lease_to_string : no_lease -> string

type pool_open =
  | Command
  | Preflight of unit Eio.Promise.t
      (** The dispatch owns this hold across the probe and its check commands.
          It resolves the promise on the first payload channel or on abandon. *)

val borrow : ?pool_open:pool_open -> sw:Eio.Switch.t -> t -> (lease, no_lease) result
(** The open connection, or the next one once it has opened, until [sw]
    finishes. Reads both files first, so a replaced key counts from the next
    command on. Commands that come while a connection opens wait for that
    one and share how it ends; nothing is tried again. A caller that stops
    waiting does not stop the opening. Once [sw] releases the lease, {!run}
    returns [Not_ready] without starting a process. A command that already
    started holds its own use of the connection.

    When opening a connection for a Firecracker pool command, ask the
    worker to keep the probed guest until the first command is ready or
    the borrower leaves. A standalone health probe makes no such request. *)

val probe_for_dispatch :
  lease -> until:unit Eio.Promise.t -> on_ended:(unit -> unit) ->
  (Exec_ssh_protocol.probe, no_lease) result
(** A pool preflight on an already open master needs a fresh guest answer.
    Open a probe channel over this lease and hold it until the same dispatch
    takes over or leaves. [on_ended] returns its probe slot after SSH exits. *)

val first_answer : lease -> Exec_ssh_protocol.probe option
(** What the shim answered, when {!borrow} waited for the connection to open.
    [None] when it was open already: that answer is as old as the connection. *)

(** Why a command never said it was ready for its request. *)
type unready =
  | Ready_line_late  (** The time for it ran out first. *)
  | Other_first_line of string
      (** Its stdout began with this line instead. *)
  | Ended_before_ready of Unix.process_status option
      (** Its stdout ended first. [None] when its exit was not read. *)
  | Failed_before_ready of string
      (** Starting it, or reading what it wrote, failed as the text says. *)
  | Ended_before_input of Unix.process_status option
      (** The ready channel exited while awaiting permission to send.
          [None] if draining its final diagnostics timed out. *)
  | Withdrawn of string
      (** It was ready, and the caller had nothing to send any more. *)

type request =
  { text : string
  ; timeout_sec : float  (** How long the command may take from then on. *)
  }

(** [connection] says why the connection is over when its end ended the
    [ssh -S], which itself never says why. *)
type outcome =
  | Not_ready of
      { cause : unready
      ; stderr : string
      ; connection : ended option
      }  (** No byte of the request was written. *)
  | Exited of
      { status : Unix.process_status
      ; stdout : string
      ; stderr : string
      ; connection : ended option
      }
  | Timed_out of
      { stdout : string
      ; stderr : string
      }  (** Its [timeout_sec] ran out. The request may have been written. *)
  | Broken of
      { reason : string
      ; stdout : string
      ; stderr : string
      }  (** The request was written and this host lost the [ssh -S]. *)

val refused : outcome -> bool
(** The connection was up and could not run the command: the machine refused
    the session, or the socket is gone. Nothing was sent. *)

val run :
  ?admit:(unit -> (unit, string) result) ->
  lease ->
  command:string ->
  ready_line:string ->
  ready_within_sec:float ->
  request:(unit -> (request, string) result) ->
  on_request_write:(unit -> unit) ->
  on_stdout_chunk:(string -> unit) ->
  on_stderr_chunk:(string -> unit) ->
  on_ended:(unit -> unit) ->
  outcome
(** Run [command], for the machine's shell, which has to print [ready_line]
    first. Optional [admit] waits for a shared command slot after that line
    and is cancelled when the channel exits. [request] runs after admission
    and can use the time that remains. An [Error] ends the command unsent. The text
    is written once [on_request_write] has returned, and the input then stays
    open until the command has ended.

    Every callback but [on_ended] runs in the caller's fiber, and none is left
    running. No more output is read while one runs. An exception out of a
    chunk callback is logged, unless it is a cancellation.

    Cancelling the caller, and either time limit, close the input and leave
    the rest to the server: it drops what the command still prints, for at
    most [answers_within_sec]. A caller that goes before [on_request_write]
    has returned has sent nothing.

    The machine keeps a session busy until the [ssh -S] is gone, or a moment
    longer. [on_ended] is called once then, which can be after this returned.
    It runs in the caller's fiber or in one of the server's, so it must not
    wait for the caller or call {!cut}. An exception out of it is logged. *)

val cut : t -> unit
(** End the connections with every command on them, and open none again.
    Returns when every [ssh -M] is gone. *)
