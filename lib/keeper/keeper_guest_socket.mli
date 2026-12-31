(** The host end of a microVM guest agent connection: one connection carries
    one request.

    {!run} connects to the guest via its runtime's Unix socket,
    waits for the agent's hello, asks
    [accept] whether this agent may run the request, then sends one
    request-kind byte and the request frame and reads chunks until the exit
    chunk.

    No request bytes are written before a hello is accepted. A connection made before
    the agent listens may end at once or stay silent (one stayed silent for 12
    minutes on 2026-11-03), so a
    connection that ends or gives no hello within {!hello_wait_sec} is closed
    and a new one is made, until the connect budget runs out. Giving up on a
    connection before the request was written cannot have started anything.
    An agent whose first chunk cannot be read, or is not a hello, is not
    retried: it is there and speaks something else.

    Each connection lives in its own switch, so a failed attempt holds no
    descriptor past itself. The outcome keeps a local process's output bound
    (the head and the tail, {!Common.max_process_capture_head_bytes} and
    {!Common.max_process_capture_tail_bytes}); the chunk callbacks get every
    byte.

    Closing the connection is the cancel: the agent closes the shim's stdin
    and the shim stops its payload. A budget that runs out closes it. *)

type connection =
  | Published_socket  (** The guest agent speaks first, the default. *)
  | Firecracker_vsock
      (** Negotiate the guest port on this boot's Firecracker Unix socket
          before reading the same agent hello. *)

val connection_name : connection -> string
(** Discriminates the socket protocols in endpoint identities. *)

type expected =
  { uid : int
  ; gid : int
  }
(** The Keeper uid and gid the agent must have dropped to. *)

type refusal =
  | Other_source of
      { server : Source_identity.t option  (** {!Source_identity.current} *)
      ; agent : Source_identity.t option  (** what the agent's hello named *)
      ; agent_relay : int  (** the agent's relay version, for the message *)
      }
      (** The agent's shim was not built from this server's source, or either
          side names no source (RFC host-and-shim-share-one-build-identity).
          Replacing the guest helps only once the mounted shim is this
          source's; the boot checks that before it replaces anything. *)
  | Root_writable
  | Other_owner of
      { uid : int
      ; gid : int
      }
  | New_privileges_allowed

val refusal : expected:expected -> Exec_ssh_protocol.Relay.hello -> refusal option
(** Why this host does not use an agent that sent this hello, or [None]. The
    facts are checked in a fixed order: source identity (exact equality with
    {!Source_identity.current}), read-only root, owner, [no_new_privs]. *)

val refusal_to_string : refusal -> string

type request =
  | Run of { frame : string }  (** a request frame, {!Exec_ssh_protocol.encode_request} *)
  | Probe  (** the shim's [--probe] answer *)

type not_sent =
  | Unreachable of
      { attempts : int
      ; last : string  (** what the last attempt saw *)
      }  (** no accepted hello within the connect budget *)
  | Refused of refusal
  | Incompatible of string
      (** an agent answered with a first chunk this host cannot read, or one
          that is not a hello *)
  | Bad_budget of
      { connect_budget_sec : float
      ; budget_sec : float
      }  (** a caller passed a budget that is not finite and positive *)

type outcome =
  | Not_sent of not_sent  (** nothing was written to the agent *)
  | Exited of
      { code : int  (** the shim's exit code *)
      ; stdout : string
      ; stderr : string
      }
  | Timed_out of
      { stdout : string
      ; stderr : string
      }  (** the budget ran out after the request started going out *)
  | Broken of
      { reason : string
      ; stdout : string
      ; stderr : string
      }
      (** the request started going out and the stream ended or broke
          before an exit chunk, or the exit chunk reports the shim ended on a
          signal *)

val hello_wait_sec : float
(** How long one connection waits for its hello. *)

val run :
  net:[> 'tag Eio.Net.ty ] Eio.Net.t ->
  clock:_ Eio.Time.clock ->
  ?connection:connection ->
  ?on_request_write:(unit -> unit) ->
  ?on_stdout_chunk:(string -> unit) ->
  ?on_stderr_chunk:(string -> unit) ->
  accept:(Exec_ssh_protocol.Relay.hello -> refusal option) ->
  socket:string ->
  connect_budget_sec:float ->
  budget_sec:float ->
  request ->
  outcome
(** [budget_sec] bounds the whole call; [connect_budget_sec] bounds the part
    before a hello is accepted. A budget that is not finite and positive ends
    the call as [Bad_budget] with no attempt: a caller's mistake, never read
    as an agent that is missing. [on_request_write] runs just before
    writing the request kind after an accepted hello. A Firecracker port
    negotiation never invokes this callback. The chunk callbacks get the
    shim's stdout and stderr bytes as they arrive; the outcome keeps them
    bounded as above. [accept] is {!refusal} with the Keeper's [expected] ids
    in production. *)

type stdio_error =
  | Invalid_request of string
      (** The supplied frame is not one complete V3 Interactive request with
          no initial payload. No connection is opened. *)
  | Not_connected of not_sent
  | Ended_before_exit
  | Work_disk_unsaved of string
      (** The guest's reason. The program may have run to its end, and what it
          wrote may be lost. *)
  | Invalid_chunk of Exec_ssh_protocol.Relay.decode_error
  | Unexpected_hello
  | Read_failed of string
  | Write_failed of string
  | Shutdown_failed of string
  | Budget_spent
      (** The whole-call budget expired after [on_request_write] began.
          The request may have been partially or fully sent. Before that
          boundary expiry is [Not_connected (Unreachable _)]. *)

val stdio_error_to_string : stdio_error -> string
(** Diagnostic rendering only; callers classify the constructors. *)

type 'e stdio_failure =
  | Dispatch_declined of 'e
  | Transport_failed of stdio_error

val with_stdio :
  net:[> 'tag Eio.Net.ty ] Eio.Net.t ->
  clock:_ Eio.Time.clock ->
  ?connection:connection ->
  expected:expected ->
  socket:string ->
  connect_budget_sec:float ->
  budget_sec:float ->
  frame:string ->
  on_dispatch:(unit -> (unit, 'e) result) ->
  on_request_write:(unit -> unit) ->
  on_stderr_chunk:(string -> unit) ->
  on_stdout_tail:(string -> unit) ->
  (input:Eio.Flow.source_ty Eio.Resource.t ->
   output:Eio.Flow.sink_ty Eio.Resource.t -> 'a) ->
  ('a * Exec_ssh_protocol.Relay.exit_status, 'e stdio_failure) result
(** Own a duplex connection to a v2 guest relay. Validate [frame] before any
    connection, and validate the actual hello with {!refusal} and [expected]
    before [on_dispatch]. Only after that callback accepts does
    [on_request_write] run, immediately before attempting the [I] or [V] and
    frame bytes. An attempted write can be partial; no subsequent failure
    proves it was unsent. Connections are retried only before an accepted
    hello, never after dispatch or request writing begins.

    One decoder reads the socket. The callback borrows unchanged stdout as
    [input] and raw payload stdin as [output]; stderr goes to its callback.
    Stdout backpressure is bounded by relay chunk size, with no preview
    truncation. The callback must serialize writes and finish every user of
    both flows before returning.

    On normal return, cancel the shim's stdin by half-closing the published
    socket or sending a zero-length Firecracker input block. Drain remaining
    stdout through [on_stdout_tail] and stderr through [on_stderr_chunk] until an actual
    [Exit] chunk, then close the connection. The return value and the actual
    shim exit are separate facts. EOF without [Exit] is incomplete transport.

    The existing whole-call budget includes connection, callback and drain.
    Cancellation or callback failure closes this exact connection and
    propagates the original exception; this host owns no guest PID or process
    handle. Stream callback failures propagate as well. The producer retains
    any MCP result inside the callback before channel close. *)
