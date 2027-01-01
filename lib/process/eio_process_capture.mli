(** Eio foreground capture effects, independent of runtime initialization and
    caller error/timeout policy. Pipe draining, child cleanup and capture EOF
    have one owner shared by single commands, redirects and pipelines. *)

val child_exit_grace_seconds : float
(** Existing TERM grace shared with the foreground process-group manager. Also
    how long a run whose children have all exited by its deadline has left to
    be read. *)

(** How far one run has come. *)
type phase =
  | Spawning
  | Launching of unit Eio.Promise.t
      (** A launch was asked for and has not answered here. The child may
          already run, or have ended. The promise resolves once the phase says
          what came of the launch. *)
  | Running of { all_exited : unit -> bool; await_exit : unit -> unit }
      (** Every child is started. [all_exited] asks the kernel, so it can be
          true while their output and exit statuses are still unread.
          [await_exit] waits for all their statuses without consuming them. *)

val running : _ Eio.Process.t list -> phase

val before_exit : phase -> (unit -> 'a) -> 'a option
(** Wait for permission to send input to a started process. Return [None]
    if it has already exited or exits during the wait. The wait must be
    cancellable and its resources scoped independently of its result.
    The actual write and any effects must come after [Some]. *)

val timeout_origin : phase -> Timeout_origin.t

val launch : ?phase_ref:phase ref -> launched:('proc -> phase) -> (unit -> 'proc) -> 'proc
(** [launch ~phase_ref ~launched spawn] is [spawn ()]. The phase is [Launching]
    until it answers and [launched proc] from then on. A launch that raises
    leaves it [Spawning]. *)

val launch_alone :
  ?phase_ref:phase ref -> (unit -> 'a Eio.Process.t) -> 'a Eio.Process.t
(** {!launch} for a run of one child, which is [running] once launched. *)

val unix_status_of_eio_status : Eio.Process.exit_status -> Unix.process_status

val is_downstream_pipe_closed : exn -> bool

val invoke_output_chunk_callback : (string -> unit) -> string -> unit
(** Callback failures are logged; cancellation is re-raised. *)

val reap_proc_with_clock :
  sw:Eio.Switch.t -> float Eio.Time.clock_ty Eio.Resource.t ->
  _ Eio.Process.t -> unit
(** TERM then bounded grace and KILL. When the owning switch is cancelled,
    its reap daemon, or its release hook if the daemon failed, owns the final
    reap. *)

val finalize_spawned_proc :
  sw:Eio.Switch.t -> clock:float Eio.Time.clock_ty Eio.Resource.t ->
  _ Eio.Process.t -> Eio.Process.exit_status option ref ->
  sinks:(string * [> Eio.Resource.close_ty] Eio.Resource.t) list ->
  sources:(string * [> Eio.Flow.source_ty | Eio.Resource.close_ty] Eio.Resource.t) list ->
  unit
(** Close parent stdin first. A completed child only needs flow closure;
    ordinary failure reaps it; cancelled-switch cleanup sends TERM and waits,
    within the grace, for the switch's reap daemon to settle the child before
    closing output flows. *)

val drain_to_eof :
  ?file_capture:Process_output_capture.t * Process_output_capture.stream ->
  ?on_chunk:(string -> unit) ->
  [> Eio.Flow.source_ty | Eio.Resource.close_ty] Eio.Resource.t ->
  Exec_buffer.t -> unit
(** Drain to EOF even beyond preview retention, preserving raw capture and
    invoking callbacks before adding each chunk to the preview. Mark capture
    complete only at EOF, then close the reader. *)

val child_input :
  sw:Eio.Switch.t -> Eio.Flow.source_ty Eio.Resource.t option ->
  Eio.Flow.source_ty Eio.Resource.t
(** The flow a child reads as stdin: the given source, or with none an input
    already at its end. Eio's own default is this process's stdin, so a pipe
    or file the server holds there would reach every child it runs (#46850). *)

val with_stdio :
  phase_ref:phase ref -> sw:Eio.Switch.t ->
  Eio_unix.Process.mgr_ty Eio.Resource.t -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  ?env:string array -> clock:float Eio.Time.clock_ty Eio.Resource.t ->
  on_stderr_chunk:(string -> unit) -> on_stdout_tail:(string -> unit) ->
  string list ->
  (input:Eio.Flow.source_ty Eio.Resource.t ->
   output:Eio.Flow.sink_ty Eio.Resource.t -> 'a) ->
  'a * Unix.process_status
(** Spawn through the foreground group owner and borrow stdout/stdin to the
    callback while draining stderr. On return, close stdin, drain the remaining
    stdout, then await the actual status. Stream callbacks receive exact chunks
    and their exceptions propagate. An inner I/O scope invokes
    {!finalize_spawned_proc} before returning or propagating an exception;
    [sw] owns the process and must enclose the whole call. The phase changes to
    [Running] immediately after spawn so callback errors cannot be classified
    as pre-child refusals. No internal timeout or captured preview is added. *)

type pipe =
  sw:Eio.Switch.t ->
  Eio_unix.Process.mgr_ty Eio.Resource.t ->
  [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Resource.t
  * [ Eio.Flow.sink_ty | Eio.Resource.close_ty ] Eio.Resource.t
(** Allocator for the command's initial pipes, called before
    requesting a child. Defaults to [Eio.Process.pipe]. *)

val spawn_and_drain_stdout :
  ?pipe:pipe -> ?phase_ref:phase ref -> sw:Eio.Switch.t ->
  Eio_unix.Process.mgr_ty Eio.Resource.t -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  ?env:string array -> ?stdin_source:Eio.Flow.source_ty Eio.Resource.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t -> string list ->
  Exec_buffer.t -> Unix.process_status

val spawn_and_drain_both :
  ?pipe:pipe -> ?phase_ref:phase ref -> ?output_capture:Process_output_capture.t ->
  sw:Eio.Switch.t -> Eio_unix.Process.mgr_ty Eio.Resource.t ->
  cwd:Eio.Fs.dir_ty Eio.Path.t -> ?env:string array ->
  ?stdin_source:Eio.Flow.source_ty Eio.Resource.t -> clock:float Eio.Time.clock_ty Eio.Resource.t ->
  string list -> ?on_stdout_chunk:(string -> unit) ->
  ?on_stderr_chunk:(string -> unit) -> Exec_buffer.t -> Exec_buffer.t ->
  Unix.process_status
(** Both streams have one draining fiber each. Optional callbacks use the
    same EOF/capture/cleanup path as ordinary execution. Await follows EOF. *)

type first_line =
  | Expected_line
  | Other_line of string
      (** The stream began with this text instead, trimmed and cut to one
          short line. *)
  | No_line  (** The stream ended before any text. *)

val read_first_line :
  [> Eio.Flow.source_ty] Eio.Resource.t -> expected:string -> first_line
(** Read [expected] and its newline off the front of the stream and nothing
    after them. After [Other_line] the read position is unspecified. *)

val spawn_and_drain_both_with_stdin_held_open :
  ?pipe:pipe -> ?phase_ref:phase ref -> sw:Eio.Switch.t ->
  Eio_unix.Process.mgr_ty Eio.Resource.t -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  ?env:string array -> stdin_content:string ->
  clock:float Eio.Time.clock_ty Eio.Resource.t -> string list ->
  ?on_stdout_chunk:(string -> unit) -> ?on_stderr_chunk:(string -> unit) ->
  Exec_buffer.t -> Exec_buffer.t -> Unix.process_status
(** Keep stdin open after writing the request, for protocols where EOF is
    cancellation. Cleanup closes stdin before granting child TERM grace. *)
