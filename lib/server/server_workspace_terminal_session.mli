(** A single, non-resumable operator connection. No request bytes reach
    the guest until the selected PTY has acknowledged startup. *)

type stop = Finished | Disconnected | Denied | Changed | Protocol | Stalled | Time_limit | Unavailable
type event = Ready | Written | Output of string | Ping | Closed of stop
type incoming = Control of string | Input of string | Pong | Disconnect

val max_frame : int
(** A guest input record carries a uint16 byte count. *)

type serve =
  input:Eio.Flow.source_ty Eio.Resource.t ->
  output:Eio.Flow.sink_ty Eio.Resource.t -> unit

val connect :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  allowed:(Server_workspace_pool.terminal_target -> bool) ->
  assigned:(Server_workspace_pool.terminal_target -> bool) ->
  launch:(Server_workspace_pool.terminal_target -> serve -> stop) ->
  send:(event -> unit) ->
  (incoming -> unit)
(** The returned receiver and [send] run on the socket's domain. [allowed]
    checks the current authority before I/O. [assigned] checks the declaration
    again at the guest handshake and on each keepalive. [launch] binds a
    running VM or refuses. Its scope owns the child until [serve] exits or
    is cancelled. A disconnect cancels that scope, including pending startup.
    Only one input record and one unacknowledged output may be in flight. *)
