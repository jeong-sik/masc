(** The [masc-exec-shim] guest agent.

    The first process of a Keeper VM. It runs one request per connection
    over an Apple published socket or a Firecracker vsock.

    {!start} runs as root: it makes the socket's directory (root's, mode
    0700), binds and listens, re-mounts [/] read-only, and drops to the
    Keeper's uid and gid with [no_new_privs] set and dumpable cleared. A step
    that fails stops the agent; it never serves with a step undone.

    {!serve} accepts connections and forks one relay for each. {!relay}
    writes a hello, reads one request-kind byte, and runs the shim at the path
    the agent was started from. Bytes from the connection go to the shim's
    stdin; the shim's stdout and stderr go back as chunks as they arrive.
    An exit chunk follows only a completely delivered stream and the actual
    reaped child status. *)

type owner =
  { uid : int
  ; gid : int
  }

val parse_owner : string -> (owner, string) result
(** ["UID:GID"], two decimal numbers. Refuses anything else, and refuses uid
    0 and gid 0: the agent exists to stop serving as root. *)

type start_error =
  | Not_root of { euid : int }
  | Socket_path_relative of string
  | Socket_directory_failed of { directory : string; detail : string }
    (** the directory exists already or could not be made root's 0700 *)
  | Socket_directory_off_root of { directory : string }
    (** the directory sits on another filesystem than [/]; the
        [--publish-socket] relay reaches only sockets on the container's
        root filesystem *)
  | Listen_failed of { socket : string; detail : string }
  | Remount_failed of string
  | Root_writable
  | Root_check_failed of string
  | Policy_unavailable of string
  | Drop_failed of string

val start_error_to_string : start_error -> string

val start : socket:string -> owner:owner -> (Unix.file_descr, start_error) result
(** The listening socket, close-on-exec, once every step has held. Refuses
    with [Not_root] before touching anything when the effective uid is not 0. *)

val mark_inherited_descriptors_close_on_exec : unit -> unit
(** Marks every descriptor above 2 close-on-exec, so nothing the VM runtime
    left open in the first process reaches a relay's shim or payload.
    {!main} does it first. Raises [Unix.Unix_error]. *)

val hello : unit -> Exec_ssh_protocol.Relay.hello
(** Read from the kernel when called: whether [/] is mounted read-only, the
    effective uid and gid, and [no_new_privs]. *)

val relay :
  conn:Unix.file_descr ->
  program:string ->
  env:string array ->
  work_disk:string option ->
  host_signal_number:(int -> int) ->
  unit
(** Serves one connection and returns once the shim child is reaped. Runs
    [program] for [Run], [Interactive_run] or [Vsock_interactive_run],
    and [program --probe] for [Probe], with [env] and the caller's working directory.

    A connection that ends before the kind byte, or sends an unknown one,
    gets the hello and nothing else. For [Run]/[Probe], when the host ends
    its sending side the bytes it sent before still reach the shim and then
    the shim's stdin closes. For [Interactive_run], send-half-close instead
    discards pending input and closes shim stdin immediately, even under
    input backpressure. For [Vsock_interactive_run] the first zero-length
    input block cancels stdin, and a socket close means disconnection.
    Both cancellation paths preserve output delivery. The shim reads its
    stdin closing as cancellation. When the host goes away (a failed write
    or a reset), its queued bytes are dropped, the shim's stdin closes, and
    the shim's output is still read to the end and dropped, so the shim never
    blocks on a full pipe. Output queues and the final drain stay bounded
    and nonblocking. Once the shim is reaped, the shared cleanup grace also
    bounds undrained pipes or an unread host socket. An incomplete stream
    shuts down the connection without an [Exit] chunk; a truncated stream
    cannot claim completion. The caller owns closing [conn] after return.
    [host_signal_number] turns an OCaml signal code into the guest OS number
    the exit chunk carries.

    With [work_disk], a folder of the disk that keeps the Keeper's files, a
    command's exit chunk follows only once everything written to that disk is
    on it. A disk that cannot be saved ends the stream with [Unsaved] and its
    reason, and one that cannot be opened does so without running anything.
    [Save] saves the disk and runs nothing.

    SIGPIPE must be ignored ({!main} does it), or a host that goes away kills
    the relay instead of reaching those branches. *)

val serve :
  listener:Unix.file_descr ->
  program:string ->
  host_signal_number:(int -> int) ->
  'a
(** Accepts forever, one forked {!relay} per connection with this process's
    environment. Reaps every child, including orphans re-parented to it as the
    VM's first process. Exits [1] when [accept] fails for a reason other than
    an interrupted or aborted connection. *)

val main :
  host_signal_number:(int -> int) ->
  argv0:string ->
  socket:string ->
  owner:string ->
  'a
(** [masc-exec-shim --serve SOCKET UID:GID]. Ignores SIGPIPE, marks inherited
    descriptors close-on-exec, then {!start} and {!serve}. [argv0] must be
    absolute: it is the shim the relays run, so a shim reinstalled at that
    path serves the next request. Prints the reason and exits [1] when the
    owner, the path or {!start} is refused. *)

val main_vsock :
  host_signal_number:(int -> int) ->
  argv0:string ->
  owner:string ->
  'a
(** [masc-exec-shim --serve-vsock UID:GID]. The guest root must be
    read-only from boot. Binds {!Exec_ssh_protocol.Relay.vsock_port}
    before dropping privileges. Only connections from the host CID
    reach the command relay. A provisioned [/run/masc/policy.env] also
    binds the IPv4 loopback listener before the drop. After the drop,
    each TCP worker forwards to host CID 2 on the same policy port.
    A Firecracker VM can be stopped at any moment without a shutdown, so
    each {!relay} saves the work disk before it reports a command's end.
    Invalid provision files and failed binds abort startup. *)
