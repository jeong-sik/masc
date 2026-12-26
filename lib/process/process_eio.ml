(** Async process execution helpers for Eio

    - argv-only APIs (no shell)
    - Global proc_mgr/clock initialized once from main_eio.ml

    This module is used by tool handlers where we want:
    - Non-blocking execution (Eio fibers)
    - Injection safety (no `sh -c`)
    - Consistent output capture (stdout; status APIs also surface stderr on failures)
*)

(** ── Global state (initialized once from main_eio.ml) ──────────── *)

type runtime = {
  proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  cwd_default : Eio.Fs.dir_ty Eio.Path.t;
}

(** [Atomic.t] rather than a plain [ref] because subprocess spawns from
    Executor_pool workers (distinct OCaml 5 domains) read this state;
    without a memory barrier a worker domain can observe [None] even
    after [init] has published the runtime on the main domain. *)
let runtime_state : runtime option Atomic.t = Atomic.make None

(** Origin at which an [Eio.Time.with_timeout_exn] budget was exhausted:
    [Timeout_origin.Spawn] or [Timeout_origin.Command]. *)

(** Observability hook: invoked when an Eio process call hits its
    [timeout_sec] budget.  Default no-op so the lower [masc_process]
    layer carries no [Otel_metric_store] dependency.  Wired from [lib/workspace.ml]
    at module load to emit [masc_process_timeout_total].

    Cardinality: callers should pass [program = Filename.basename argv0]
    (~10-20 distinct programs fleet-wide); [timeout_sec] is the per-call
    budget (a few discrete values: 15.0, 60.0, ...); [origin] is
    [Spawn] or [Command] — total label cardinality is bounded
    by [program × bucket × origin]. *)
let process_timeout_observer_fn :
    (program:string -> timeout_sec:float -> origin:Timeout_origin.t -> unit) Atomic.t =
  Atomic.make (fun ~program:_ ~timeout_sec:_ ~origin:_ -> ())

let argv_program = function
  | [] -> "<empty>"
  | prog :: _ -> Filename.basename prog

let observe_process_timeout argv ~timeout_sec ~origin =
  try
    (Atomic.get process_timeout_observer_fn)
      ~program:(argv_program argv) ~timeout_sec ~origin
  with
  | Eio.Cancel.Cancelled _ as e ->
    (* The observer is called from the process fiber; swallowing [Cancelled]
       would report an observer failure and let the fiber continue past a
       cancellation it was told to honour. *)
    Printexc.raise_with_backtrace e (Printexc.get_raw_backtrace ())
  | exn ->
    Log.Misc.warn "[Process_eio] timeout observer failed: %s"
      (Printexc.to_string exn)

(* Every explicit-timeout branch writes this line, then reports the timeout to
   the observer. *)
let note_explicit_timeout argv ~timeout_sec ~origin ~label =
  Log.Misc.warn "[Process_eio] Timeout after %.2fs (%s): %s" timeout_sec
    (Timeout_origin.to_label origin) label;
  observe_process_timeout argv ~timeout_sec ~origin

(* The line every argv failure branch writes before it builds its error output. *)
let log_argv_error ~label exn =
  Log.Misc.error "[Process_eio] argv error: %s — %s" label (Printexc.to_string exn)

type spawn_guard = { run : 'a. (unit -> 'a) -> 'a }

type fallback_policy = Allow_unix_fallback | Eio_only

let default_spawn_guard = { run = (fun f -> f ()) }
let spawn_guard : spawn_guard Atomic.t = Atomic.make default_spawn_guard
let set_spawn_guard guard = Atomic.set spawn_guard guard
let reset_spawn_guard_for_testing () = Atomic.set spawn_guard default_spawn_guard
let with_spawn_guard f = (Atomic.get spawn_guard).run f

let init ~cwd_default ~proc_mgr ~clock =
  Atomic.set runtime_state (Some { proc_mgr; clock; cwd_default })

let is_initialized () = Option.is_some (Atomic.get runtime_state)

let reset_for_testing () =
  Atomic.set runtime_state None;
  reset_spawn_guard_for_testing ()

(* Bounded capture for one subprocess stream.

   A subprocess can emit arbitrarily many bytes, and before this the drainers
   copied all of them into an unbounded buffer: a single `rg` over a tree of
   single-line multi-MB JSON retained 590MB in one call.
   [Common.max_tool_result_wire_bytes] does not stop it — that constant is the
   inline-vs-blob threshold, not a ceiling on what the runtime accepts.

   Retention is capped head+tail; the drainer still reads to EOF so the exit
   status and the stream tail (where failures report) stay exact, making peak
   memory O(head + tail) instead of O(output). Elided bytes are reported by
   [Exec_buffer.render]'s truncation marker, never dropped silently. *)
let create_capture = Process_preview.create

type captured_stdout = Process_preview.t =
  | Untruncated_stdout of string
  | Truncated_stdout of string

let captured_stdout = Process_preview.of_buffer
let stdout_preview = Process_preview.text

exception Explicit_process_timeout of float

let validate_timeout_sec = function
  | None -> None
  | Some timeout_sec
    when Float.is_finite timeout_sec && Float.compare timeout_sec 0.0 > 0 ->
    Some timeout_sec
  | Some timeout_sec ->
    invalid_arg
      (Printf.sprintf
         "Process_eio: explicit timeout_sec must be finite and greater than zero (got %g)"
         timeout_sec)

(* Start one budget after admission. Eio setup can fail synchronously
   before its clock fiber gets to run. Carry the same deadline into Unix
   while retaining the original duration for reports. *)
type budget = { seconds : float; deadline : Monotonic_deadline.t }

let start_budget =
  Option.map (fun seconds -> { seconds; deadline = Monotonic_deadline.after ~seconds })
;;

(* The timer runs only at scheduling points. A synchronous allocator can
   return after the deadline before the next scheduling point. *)
let check_budget = function
  | Some { seconds; deadline } when Monotonic_deadline.passed deadline ->
    raise (Explicit_process_timeout seconds)
  | Some _ | None -> ()
;;

(* A child whose output was drained and whose exit was read as the timeout
   passed is a finished run, not a timeout: [Eio.Time.with_timeout_exn]
   keeps whichever arm finished first and would have reported the run as
   timed out with its output in hand. The run's result stands whenever it
   has one; the timeout ends only a run that has not finished.

   A run whose children have all exited has finished too, read or not. The
   event loop runs a due timer before it looks at any descriptor. When this
   whole process was held up past the deadline, by a collector pause or a host
   that gave it no CPU, the timer is seen first although the children ended
   long ago and their output is in the pipes. So the deadline asks [finished]
   before it ends the run, and a finished run gets the grace to be read. The
   grace is bounded because a descendant that left the process group can hold
   a pipe open. A run still unread when it ends is a timeout. *)
let with_explicit_timeout_exn clock budget ~finished f =
  match budget with
  | None -> f ()
  | Some { seconds; deadline } ->
    let remaining = Monotonic_deadline.remaining_seconds deadline in
    if remaining <= 0. then raise (Explicit_process_timeout seconds);
    (match
       Watched_work.run
         (fun () -> `Finished (f ()))
         ~watcher:(fun () ->
           Eio.Time.sleep clock remaining;
           if finished () then Eio.Time.sleep clock Eio_process_capture.child_exit_grace_seconds;
           `Expired)
     with
     | `Finished result -> result
     | `Expired -> raise (Explicit_process_timeout seconds))

let missing_manager = "Process_eio.get_proc_mgr: init not called"

let get_proc_mgr () =
  match Atomic.get runtime_state with
  | Some runtime -> Ok runtime.proc_mgr
  | None -> Error missing_manager

let get_clock () =
  match Atomic.get runtime_state with
  | Some runtime -> Ok runtime.clock
  | None -> Error "Process_eio.get_clock: init not called"

(* The guard may wait for admission. Read the manager, clock and directory
   together once admitted, then carry that same directory into Unix setup. *)
let with_runtime f =
  with_spawn_guard (fun () -> f (Atomic.get runtime_state))
;;

let effective_cwd default_cwd = function
  | None -> default_cwd
  | Some dir -> Eio.Path.(default_cwd / dir)

(** ── Unix fallback for tests (when Eio not initialized) ──────────── *)

let default_env = function
  | Some env -> env
  | None -> Unix.environment ()

(* timeout(1)'s convention. Everything that used to write this literal, here
   and in the three modules that had started reading it, goes through the two
   names below. *)
let timeout_exit_code = 124
let timed_out_status = Unix.WEXITED timeout_exit_code

type completion =
  | Child_status of Unix.process_status
  | Deadline_expired of Timeout_origin.t
  | Runner_failed

let status_of_completion = function
  | Child_status status -> status
  | Deadline_expired _ -> timed_out_status
  | Runner_failed -> Unix.WEXITED 127
;;

type exit_reason =
  | Completed of int
  | Timed_out
  | Signaled of int
  | Stopped of int

let exit_reason_of_status = function
  | Unix.WEXITED code when code = timeout_exit_code -> Timed_out
  | Unix.WEXITED code -> Completed code
  | Unix.WSIGNALED signal -> Signaled signal
  | Unix.WSTOPPED signal -> Stopped signal
;;

let should_retry_unix_fallback = function
  | Unix.Unix_error (code, "bind", _) ->
      (match System_error_class.errno_of_unix_error code with
       | System_error_class.(Eaddrinuse | Eaddrnotavail | Eacces | Eperm) -> true
       | System_error_class.(
           Emfile | Enfile | Enospc | Enoent | Econnrefused | Etimedout | Epipe
           | Other_errno _) -> false)
  | _ -> false

(* Only this allocator, before any stage or redirect, can request fallback.
   The timeout phase still says Spawn while a launch is in flight. It cannot
   establish that submitting the same command again would be safe. *)
exception Initial_pipe_unavailable of exn

let pipe_for_policy budget policy : Eio_process_capture.pipe =
  fun ~sw pm ->
    check_budget budget;
    match Eio.Process.pipe ~sw pm with
    | ends -> check_budget budget; ends
    | exception exn when should_retry_unix_fallback exn ->
      check_budget budget;
      match policy with
      | Allow_unix_fallback -> raise (Initial_pipe_unavailable exn)
      | Eio_only -> raise exn
;;

let log_pipe_fallback ~label exn =
  Log.Misc.warn
    "[Process_eio] initial pipe unavailable, using Unix fallback: %s — %s"
    label (Printexc.to_string exn)
;;

(* Everything the two spawn paths can raise before a child process exists,
   read from the sources rather than guessed:

   Eio path ([Eio.Process.spawn], eio 1.3):
   - [Eio_unix.Process.get_executable] (lib_eio/unix/process.ml:58-66) raises
     [Invalid_argument] for an empty argv and
     [Eio.Io (Process.E (Executable_not_found argv0))] when PATH has no file.
   - [Low_level.pipe] on both backends is [Unix.pipe] (posix low_level.ml:497,
     linux low_level.ml:544) and the fork stub raises [uerror "fork"]
     (eio_posix_stubs.c:416, eio_stubs.c:199): both are [Unix.Unix_error].
   - Fork actions (fchdir, dup2, execve) run in the child after fork and
     report "<action>: <strerror(errno)>" over a pipe
     (lib_eio/unix/fork_action.c, [eio_unix_fork_error]); the parent raises
     [Failure] with that text (posix low_level.ml:585, linux
     low_level.ml:628). The errno is already text there, so
     [Child_setup_failed] carries the text as data and nothing here parses it.
   - A requested cwd is opened before the fork ([spawn_unix], posix
     process.ml:35-40 via [Err.run], linux eio_linux.ml:229-233 via
     [with_dir]); [ENOENT] and [EACCES]/[EPERM] arrive as
     [Eio.Io (Fs.E (Not_found | Permission_denied))] and any other errno as
     [Eio.Io (Exn.X (Eio_unix.Unix_error ...))] (posix err.ml:16-25, linux
     err.ml:10-17). The [Fmt.invalid_arg "cwd is not an OS directory!"] there
     cannot fire: every cwd this module passes derives from [Eio.Stdenv.fs].
   [Eio.Process.Child_error] is raised by [run]/[parse_out] after the child
   exits, never by [spawn].
   Nothing of this module's own runs a [failwith] inside that window: between
   the [try] and the change to [Running] in [Eio_process_capture.spawn_and_drain_both]
   the only calls are [Eio.Process.pipe] twice and [Eio.Process.spawn], so a
   [Failure] seen while [Spawning] is eio's child report and nothing else.

   Unix fallback ([Unix_foreground_process], shared posix_spawn stubs):
   - with [posix_spawnp] (macOS, glibc) every failure is
     [Unix_error (errno, "posix_spawnp", executable)];
     [ENOENT] is the program not found, anything else ([EACCES], [E2BIG],
     [ENOEXEC], [ENOMEM], ...) is [Spawn_failed] with that errno.
   - stdin, stdout and captured stderr are pipes. A [Unix_error] creating
     them before the first spawn is [Spawn_failed] too.
   Without [posix_spawn] the fallback's child exits 127 (spawn.c:91); no
   target of this repo builds that way. *)
type cwd_error =
  | Native_cwd_error of Unix.error
  | Eio_cwd_error of Eio.Exn.err

type spawn_refusal =
  | Empty_argv
  | Executable_not_found of string
  | Spawn_failed of
      { executable : string
      ; error : Unix.error
      }
  | Child_setup_failed of
      { executable : string
      ; detail : string
      }
  | Cwd_unavailable of
      { cwd : string
      ; error : cwd_error
      }
  | Send_buffer_refused of
      { executable : string
      ; requested_bytes : int
      ; error : Unix.error
      }

let spawn_refusal_to_string = function
  | Empty_argv -> "argv is empty"
  | Executable_not_found program ->
      Printf.sprintf "executable %S not found on PATH" program
  | Spawn_failed { executable; error } ->
      Printf.sprintf "spawn of %S failed: %s" executable (Unix.error_message error)
  | Child_setup_failed { executable; detail } ->
      Printf.sprintf "child for %S could not start: %s" executable detail
  | Cwd_unavailable { cwd; error } ->
      Printf.sprintf "cwd %s could not be opened: %s" cwd
        (match error with
         | Native_cwd_error error -> Unix.error_message error
         | Eio_cwd_error error -> Format.asprintf "%a" Eio.Exn.pp_err error)
  | Send_buffer_refused { executable; requested_bytes; error } ->
      Printf.sprintf
        "the host refused a %d-byte socket send buffer for %S: %s (raise the host's \
         socket buffer limit, kern.ipc.maxsockbuf on macOS)"
        requested_bytes executable (Unix.error_message error)

type spawn_outlook =
  | Same_input_fails_again
  | Resources_may_free
  | Cause_unknown

(* Whether spawning the same argv, env and cwd again can succeed without
   anyone changing them. Only a shortage the system releases on its own
   (descriptors, memory, process slots, an interrupted call) can clear; every
   other errno names something about the request or the host that stays as
   it is until an operator changes it (#28072). Listed without a wildcard so
   a new [Unix.error] constructor has to be answered here. *)
let unix_error_spawn_outlook : Unix.error -> spawn_outlook = function
  | Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.ENOMEM | Unix.EMFILE | Unix.ENFILE
  | Unix.EINTR | Unix.ENOSPC | Unix.ENOBUFS | Unix.EBUSY | Unix.EDEADLK
  | Unix.ENOLCK | Unix.ETIMEDOUT | Unix.EINPROGRESS | Unix.EALREADY ->
    Resources_may_free
  | Unix.E2BIG | Unix.EACCES | Unix.EBADF | Unix.ECHILD | Unix.EDOM
  | Unix.EEXIST | Unix.EFAULT | Unix.EFBIG | Unix.EINVAL | Unix.EIO
  | Unix.EISDIR | Unix.EMLINK | Unix.ENAMETOOLONG | Unix.ENODEV | Unix.ENOENT
  | Unix.ENOEXEC | Unix.ENOSYS | Unix.ENOTDIR | Unix.ENOTEMPTY | Unix.ENOTTY
  | Unix.ENXIO | Unix.EPERM | Unix.EPIPE | Unix.ERANGE | Unix.EROFS
  | Unix.ESPIPE | Unix.ESRCH | Unix.EXDEV | Unix.ENOTSOCK | Unix.EDESTADDRREQ
  | Unix.EMSGSIZE | Unix.EPROTOTYPE | Unix.ENOPROTOOPT | Unix.EPROTONOSUPPORT
  | Unix.ESOCKTNOSUPPORT | Unix.EOPNOTSUPP | Unix.EPFNOSUPPORT
  | Unix.EAFNOSUPPORT | Unix.EADDRINUSE | Unix.EADDRNOTAVAIL | Unix.ENETDOWN
  | Unix.ENETUNREACH | Unix.ENETRESET | Unix.ECONNABORTED | Unix.ECONNRESET
  | Unix.EISCONN | Unix.ENOTCONN | Unix.ESHUTDOWN | Unix.ETOOMANYREFS
  | Unix.ECONNREFUSED | Unix.EHOSTDOWN | Unix.EHOSTUNREACH | Unix.ELOOP
  | Unix.EOVERFLOW ->
    Same_input_fails_again
  (* An errno OCaml has no name for: nothing says it clears, so the same
     request is not sent again on its own. *)
  | Unix.EUNKNOWNERR (_ : int) -> Same_input_fails_again

(* A child's setup failure (fchdir, dup2, execve) reaches the parent only as
   eio's "<action>: <strerror>" text, so its errno is not known here: execve
   fails for E2BIG or ENOEXEC, which a retry repeats, and equally for ENOMEM,
   EAGAIN, ENFILE or ETXTBSY (the binary being replaced), which pass. The text
   is not parsed, so the outlook says the cause is unknown. *)
let spawn_refusal_outlook = function
  | Empty_argv | Executable_not_found _ | Cwd_unavailable _ | Send_buffer_refused _ ->
    Same_input_fails_again
  | Child_setup_failed _ -> Cause_unknown
  | Spawn_failed { executable = _; error } -> unix_error_spawn_outlook error

(* [Eio.Process.spawn] for a child the caller keeps talking to. Only this one
   call is inside the handler, so each exception below has the single source
   the table above [cwd_error] gives it: a [Failure] here is the child's own
   setup report, a [Unix_error] is a pipe eio made or the fork, an
   [Eio.Fs.E] is the cwd open with an errno eio names, and an
   [Eio_unix.Unix_error] is the cwd open with any other errno ([ENOTDIR],
   [ELOOP], [EMFILE], ...), carried as [Spawn_failed] like the foreground path
   does. Anything else, cancellation included, is not a refusal and
   propagates. *)
let spawn_child ~sw mgr ?cwd ?stdin ?stdout ?stderr ?env argv =
  match argv with
  | [] -> Error Empty_argv
  | executable :: _ ->
    (match Eio.Process.spawn ~sw mgr ?cwd ?stdin ?stdout ?stderr ?env argv with
     | child -> Ok child
     | exception Eio.Io (Eio.Process.E (Eio.Process.Executable_not_found program), _) ->
       Error (Executable_not_found program)
     | exception Failure detail -> Error (Child_setup_failed { executable; detail })
     | exception Unix.Unix_error (error, _, _) -> Error (Spawn_failed { executable; error })
     | exception Eio.Io (Eio.Exn.X (Eio_unix.Unix_error (error, _, _)), _) ->
       Error (Spawn_failed { executable; error })
     | exception Eio.Io (Eio.Fs.E error, _) ->
       Error
         (Cwd_unavailable
            { cwd =
                (match cwd with
                 | Some path -> Format.asprintf "%a" Eio.Path.pp path
                 | None -> "<inherited>")
            ; error = Eio_cwd_error (Eio.Fs.E error)
            }))

(* [Eio.Process.pipe] is [Unix.pipe] on both backends (see the table above
   [cwd_error]); a descriptor or memory shortage there refuses the spawn as
   much as one in the fork does, so it is a [Spawn_failed] with its errno. *)
let child_pipe ~sw mgr ~executable =
  match Eio.Process.pipe ~sw mgr with
  | ends -> Ok ends
  | exception Unix.Unix_error (error, _, _) -> Error (Spawn_failed { executable; error })
  | exception Eio.Io (Eio.Exn.X (Eio_unix.Unix_error (error, _, _)), _) ->
    Error (Spawn_failed { executable; error })

(* macOS takes at most 512 bytes per write into a pipe whose writer is
   non-blocking (measured 2026-12-14 on Darwin 27.2: the same pipe takes
   64 KiB from a blocking writer), and eio makes both ends of every pipe
   non-blocking (eio_posix low_level.ml [pipe]). A 550 KB MCP [tools/list]
   answer then went out in about 1,078 writes, each waiting for the client
   to read and for this domain to resume the writing fiber; under load that
   chain reached the client's 30 s MCP timeout (#59455). A stream socket
   takes as much as its writer's SO_SNDBUF whatever its blocking mode (the
   reader's SO_RCVBUF does not change that for AF_UNIX: measured on macOS,
   and Linux checks only the sender), so stdin and stdout are socket pairs
   whose writing end is sized to take such an answer in one write on macOS.
   Linux caps the request at twice net.core.wmem_max (about 416 KiB with the
   default), so a larger line takes a few writes there, still far fewer
   than through its 64 KiB pipe. *)
let stream_send_buffer_bytes = 1 lsl 20

(* One socket pair carrying one direction: [writer] sends, [reader]
   receives. [socketpair(2)] can fail with EACCES besides the descriptor and
   memory errnos; eio raises that one as [Fs.Permission_denied]
   (eio_posix err.ml [wrap]); each refuses the spawn as a [Spawn_failed]
   with its errno, like a pipe that cannot be made, and is a shortage the
   system can release. [setsockopt] failing is a host limit below the
   request (ENOBUFS when macOS kern.ipc.maxsockbuf is lower; Linux caps the
   value instead), which no retry releases, so it is [Send_buffer_refused]. *)
let child_stream ~sw ~executable =
  let refused error = Error (Spawn_failed { executable; error }) in
  let sized writer =
    Eio_unix.Fd.use_exn "setsockopt" (Eio_unix.Resource.fd writer) (fun fd ->
      Unix.setsockopt_int fd Unix.SO_SNDBUF stream_send_buffer_bytes)
  in
  match Eio_unix.Net.socketpair_stream ~sw () with
  | exception Unix.Unix_error (error, _, _) -> refused error
  | exception Eio.Io (Eio.Exn.X (Eio_unix.Unix_error (error, _, _)), _) -> refused error
  | exception
      Eio.Io (Eio.Fs.E (Eio.Fs.Permission_denied (Eio_unix.Unix_error (error, _, _))), _) ->
    refused error
  | writer, reader ->
    (match sized writer with
     | () -> Ok (writer, reader)
     | exception Unix.Unix_error (error, _, _) ->
       Error
         (Send_buffer_refused
            { executable; requested_bytes = stream_send_buffer_bytes; error }))

type stdin_writer = [ Eio.Flow.sink_ty | Eio.Resource.close_ty ] Eio.Resource.t

let line_end = Cstruct.of_string "\n"

(* One [Eio.Flow.write] per line. [Eio.Flow.copy_string] reads its string
   through a 4 KiB buffer ([Eio.Flow.Pi.simple_copy]), and eio_posix yields
   to every runnable fiber before each write (low_level.ml
   [do_nonblocking]), so a 550 KB line waited behind the rest of the domain
   about 135 times. [write] hands the whole line to one writev and loops
   only over what the send buffer could not take. *)
let write_line (stdin : stdin_writer) line =
  Eio.Flow.write stdin [ Cstruct.of_string line; line_end ]

let close_stdin (stdin : stdin_writer) = Eio.Flow.close stdin

type 'tag streaming_child =
  { process : 'tag Eio.Process.ty Eio.Resource.t
  ; to_stdin : stdin_writer
  ; from_stdout : [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Resource.t
  ; from_stderr : [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Resource.t
  }

(* The two socket pairs, the stderr pipe and the spawn are one refusal
   boundary: an end that cannot be made refuses the child exactly like a
   fork that cannot run. The child's ends are closed here once it holds its
   copies; the parent's ends belong to [sw], which also closes every end
   made before a refusal. stderr stays a pipe: it carries diagnostics a
   daemon fiber drains, never a protocol answer. *)
let spawn_streaming_child ~sw mgr ?cwd ?env argv =
  match argv with
  | [] -> Error Empty_argv
  | executable :: _ ->
    let open Result.Syntax in
    let* stdin_w, stdin_r = child_stream ~sw ~executable in
    let* stdout_w, stdout_r = child_stream ~sw ~executable in
    let* stderr_r, stderr_w = child_pipe ~sw mgr ~executable in
    let* process =
      spawn_child ~sw mgr ?cwd ~stdin:stdin_r ~stdout:stdout_w ~stderr:stderr_w ?env argv
    in
    Eio.Flow.close stdin_r;
    Eio.Flow.close stdout_w;
    Eio.Flow.close stderr_w;
    Ok
      { process
      ; to_stdin = (stdin_w :> stdin_writer)
      ; from_stdout =
          (stdout_r :> [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Resource.t)
      ; from_stderr = stderr_r
      }

(* Spawn ends when the process manager returns its handle. This boundary
   classifies setup refusals and timeouts, never permission to retry. *)
let in_spawn_phase phase_ref =
  match !phase_ref with
  | Eio_process_capture.Spawning | Eio_process_capture.Launching _ -> true
  | Eio_process_capture.Running _ -> false

(* A launch in progress cannot be cancelled, so ending the run there waits for
   its answer anyway. Asking after the answer therefore costs no time, and the
   child may have run to its end while this process stood still. *)
let rec finished phase_ref () =
  match !phase_ref with
  | Eio_process_capture.Spawning -> false
  | Eio_process_capture.Launching answered ->
    Eio.Promise.await answered;
    finished phase_ref ()
  | Eio_process_capture.Running { all_exited } -> all_exited ()

type stdio_refusal =
  | Runtime_unavailable of string
  | Spawn_refused of spawn_refusal

type stdio_context = runtime

let capture_stdio_context () =
  match Atomic.get runtime_state with
  | Some runtime -> Ok runtime
  | None -> Error "Process_eio.capture_stdio_context: init not called"

let stdio_context_clock (context : stdio_context) = context.clock

let with_stdio ?context ?env ?cwd ~on_stderr_chunk ~on_stdout_tail argv callback =
  match argv with
  | [] -> Error (Spawn_refused Empty_argv)
  | executable :: _ ->
    (match Fs_compat.execution_context () with
     | Fs_compat.Non_eio ->
       Error (Runtime_unavailable "Process_eio.with_stdio requires an initialized Eio runtime")
     | Fs_compat.Eio_fiber ->
       let captured = match context with
         | Some context -> Ok context
         | None -> capture_stdio_context ()
       in
       match captured with
       | Error detail -> Error (Runtime_unavailable detail)
       | Ok runtime ->
       Exec_tap.record ~kind:Exec_tap.Process_eio_run_argv_with_stdin_and_status
         ~argv ?env ?cwd ();
       with_spawn_guard (fun () ->
         let cwd = effective_cwd runtime.cwd_default cwd in
         let phase_ref = ref Eio_process_capture.Spawning in
         try
           Ok (Eio.Switch.run (fun sw ->
             Eio_process_capture.with_stdio ~phase_ref ~sw runtime.proc_mgr
               ~cwd ?env ~clock:runtime.clock ~on_stderr_chunk ~on_stdout_tail
               argv callback))
         with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | Eio.Io (Eio.Process.E (Eio.Process.Executable_not_found program), _)
             when in_spawn_phase phase_ref ->
           Error (Spawn_refused (Executable_not_found program))
         | Failure detail when in_spawn_phase phase_ref ->
           Error (Spawn_refused (Child_setup_failed { executable; detail }))
         | Unix.Unix_error (error, _, _) when in_spawn_phase phase_ref ->
           Error (Spawn_refused (Spawn_failed { executable; error }))
         | Eio.Io (Eio.Fs.E error, _) when in_spawn_phase phase_ref ->
           Error (Spawn_refused (Cwd_unavailable
             { cwd = Format.asprintf "%a" Eio.Path.pp cwd
             ; error = Eio_cwd_error (Eio.Fs.E error) }))
         | Eio.Io (Eio.Exn.X (Eio_unix.Unix_error (error, _, _)), _)
             when in_spawn_phase phase_ref ->
           Error (Spawn_refused (Spawn_failed { executable; error }))))

let empty_argv_exn = Invalid_argument "Process_eio: argv is empty"

let fallback_cwd ~runtime ~budget cwd =
  match runtime with
  | None -> Ok cwd
  | Some runtime ->
    (* Resolving an Eio directory is still cancellable preparation. The
       remaining deadline follows it into the synchronous Unix runner. *)
    with_explicit_timeout_exn runtime.clock budget ~finished:(fun () -> false) @@ fun () ->
    let path = effective_cwd runtime.cwd_default cwd in
    let resolved =
      match Eio.Path.with_open_dir path (fun _ -> Eio.Path.native_exn path) with
      | native -> Ok (Some native)
      | exception (Eio.Io (error, _) as exn) ->
        Error
          ( Cwd_unavailable
              { cwd = Format.asprintf "%a" Eio.Path.pp path; error = Eio_cwd_error error }
          , exn )
    in
    check_budget budget;
    resolved
;;

let output_for_status = Process_eio_stderr.output_for_status
let process_error_output = Process_eio_stderr.process_error_output
let reason_of_exn_for_output = Process_eio_stderr.reason_of_exn_for_output

(* A deadline is reported separately from the streams. Keep the diagnostic
   for a silent run, without replacing any captured bytes. *)
let timeout_text ~label ~timeout_sec ~partial_stdout =
  process_error_output ~label ~partial_stdout
    ~reason:(Printf.sprintf "timeout after %.2fs" timeout_sec) ()
;;

let timeout_stderr ~label ~timeout_sec ~stdout ~stderr =
  if stdout = "" && stderr = "" then
    timeout_text ~label ~timeout_sec ~partial_stdout:""
  else stderr
;;

let child_exit_grace_seconds = Eio_process_capture.child_exit_grace_seconds

type output_destination =
  | Captured
  | Written_to of {
      path : string;
      append : bool;
    }

type input_origin =
  | Plumbed
  | From_string of string
  | Read_from of { path : string }

(* [Plumbed] / [Captured] mean the stage takes the pipeline's own plumbing:
   the pipe from the stage before it (for the first stage, an input already
   at its end), the pipe to the stage after it, the stderr this runtime
   collects. A file replaces that plumbing for one stream,
   which is how a shell reads `a > f | b` -- b's stdin is still the link, and
   it simply reaches EOF with nothing in it. *)
type pipeline_stage = {
  argv : string list;
  env : string array option;
  cwd : string option;
  stdin : input_origin;
  stdout : output_destination;
  stderr : output_destination;
}

let plumbed_stage ~argv ~env ~cwd =
  { argv; env; cwd; stdin = Plumbed; stdout = Captured; stderr = Captured }
;;

(* Opening a stage's file happens deep inside the spawn loop, where a Result
   cannot be threaded out without restructuring the pipe choreography around
   it. The exception is caught at the entry point and becomes the Error the
   caller sees; it never escapes this module. *)
exception Pipeline_redirect_failed of string

let pipeline_status statuses =
  List.fold_left
    (fun acc status ->
      match status with
      | Unix.WEXITED 0 -> acc
      | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> status)
    (Unix.WEXITED 0)
    statuses

(* Translate once at the runner boundary. File redirects require Eio.
   A literal, including an empty one, always overrides the preceding pipe. *)
let unix_stage ~runtime ~budget ~env ~cwd ~input = function
  | [] -> Error (Empty_argv, empty_argv_exn)
  | program :: arguments ->
    let open Result.Syntax in
    let+ cwd = fallback_cwd ~runtime ~budget cwd in
    { Unix_process_capture.program; arguments; env = default_env env; cwd; input }
;;

let run_unix_stages ~timeout_stderr ~budget ~capture_stderr ~first ~rest =
  let deadline = Option.map (fun budget -> budget.deadline) budget in
  let module Capture = Unix_process_capture in
  let argv = first.Capture.program :: first.arguments in
  let label = String.concat " " (List.map Filename.quote argv) in
  let failed exn stderr =
    log_argv_error ~label exn;
    Ok (Runner_failed, Untruncated_stdout "",
        process_error_output ~label ~reason:(reason_of_exn_for_output exn) ~stderr ())
  in
  match Capture.run ~deadline ~capture_stderr ~first ~rest with
  | Error (Capture.Not_started (Unix_foreground_process.Directory_unavailable { cwd; error })) ->
    Error
      ( Cwd_unavailable { cwd; error = Native_cwd_error error }
      , Unix.Unix_error (error, "open process cwd", cwd) )
  | Error (Not_started (Unix.Unix_error (error, _, _) as exn)) ->
    let executable = first.program in
    if error = Unix.ENOENT then Error (Executable_not_found executable, exn)
    else Error (Spawn_failed { executable; error }, exn)
  | Error (Not_started exn) -> failed exn ""
  | Error (After_start { during_spawn = None; cause; stderr }) -> failed cause stderr
  | Error (After_start { during_spawn = Some program; cause; stderr }) ->
    let label = Filename.quote program in
    log_argv_error ~label cause;
    let reason = Printf.sprintf "cannot start %s: %s" label (reason_of_exn_for_output cause) in
    Ok (Runner_failed, Untruncated_stdout "", process_error_output ~label ~reason ~stderr ())
  | Ok { completion; stdout; stderr } ->
    let stdout = captured_stdout stdout in
    match completion with
    | Finished statuses -> Ok (Child_status (pipeline_status statuses), stdout, stderr)
    | Timed_out origin ->
      let stderr =
        match budget with
        | None -> stderr
        | Some { seconds = timeout_sec; _ } ->
          observe_process_timeout argv ~timeout_sec ~origin;
          timeout_stderr ~label ~timeout_sec ~stdout:(stdout_preview stdout) ~stderr
      in
      Ok (Deadline_expired origin, stdout, stderr)
;;

let expired_before_launch ~timeout_stderr argv ~timeout_sec =
  let label = String.concat " " (List.map Filename.quote argv) in
  note_explicit_timeout argv ~timeout_sec ~origin:Timeout_origin.Spawn ~label;
  Deadline_expired Timeout_origin.Spawn, Untruncated_stdout "",
  timeout_stderr ~label ~timeout_sec ~stdout:"" ~stderr:""
;;

let run_unix_argv ~runtime ~budget ~capture_stderr ?env ?cwd ?stdin_content argv =
  match unix_stage ~runtime ~budget ~env ~cwd ~input:stdin_content argv with
  | Ok first -> run_unix_stages ~timeout_stderr ~budget ~capture_stderr ~first ~rest:[]
  | Error _ as refusal -> refusal
  | exception Explicit_process_timeout timeout_sec ->
    Ok (expired_before_launch ~timeout_stderr argv ~timeout_sec)
;;

let argv_error_output ~phase_ref ~label exn =
  (* A reader may close a pipe deliberately after receiving enough bytes.
     Keep the failure shape and lower only its logging severity. *)
  let reason =
    if not (in_spawn_phase phase_ref) && Eio_process_capture.is_downstream_pipe_closed exn then (
      Log.Misc.debug "[Process_eio] argv pipe closed by reader: %s — %s"
        label (Printexc.to_string exn);
      "pipe closed by reader")
    else (
      log_argv_error ~label exn;
      reason_of_exn_for_output exn)
  in
  process_error_output ~label ~reason ()
;;

let refusal_output ~label (refusal, exn) =
  let reason =
    match refusal with
    | Empty_argv -> "empty argv"
    | Executable_not_found _ | Spawn_failed _ | Child_setup_failed _ | Cwd_unavailable _
    | Send_buffer_refused _ -> reason_of_exn_for_output exn
  in
  process_error_output ~label ~reason ()
;;

let run_stdout ?timeout_sec ?env ?stdin_content argv =
  let timeout_sec = validate_timeout_sec timeout_sec in
  let kind =
    match stdin_content with
    | None -> Exec_tap.Process_eio_run_argv
    | Some _ -> Exec_tap.Process_eio_run_argv_with_stdin
  in
  Exec_tap.record ~kind ~argv ?env ();
  with_runtime @@ fun runtime ->
  let budget = start_budget timeout_sec in
  let fallback () =
    let result = run_unix_argv ~runtime ~budget ~capture_stderr:false ?env ?stdin_content argv in
    match result, budget with
    | Ok (Deadline_expired _, stdout, _), Some { seconds; _ } ->
      let label = String.concat " " (List.map Filename.quote argv) in
      timeout_text ~label ~timeout_sec:seconds
        ~partial_stdout:(stdout_preview stdout)
    | Ok (((Child_status _ | Runner_failed) as completion), stdout, stderr), _
    | Ok ((Deadline_expired _ as completion), stdout, stderr), None ->
      output_for_status ~status:(status_of_completion completion)
        ~stdout:(stdout_preview stdout) ~stderr
    | Error (refusal, exn), _ ->
      let label = String.concat " " (List.map Filename.quote argv) in
      log_argv_error ~label exn;
      refusal_output ~label (refusal, exn)
  in
  match runtime with
  | None -> fallback ()
  | Some { proc_mgr; clock; cwd_default } ->
    let buf = create_capture () in
    let label = String.concat " " (List.map Filename.quote argv) in
    let stdin_source = Option.map Eio.Flow.string_source stdin_content in
    let phase_ref = ref Eio_process_capture.Spawning in
    try
      Eio.Switch.run @@ fun sw ->
      with_explicit_timeout_exn clock budget ~finished:(finished phase_ref) @@ fun () ->
      let status =
        Eio_process_capture.spawn_and_drain_stdout ~pipe:(pipe_for_policy budget Allow_unix_fallback)
          ~phase_ref ~sw proc_mgr ~cwd:cwd_default ?env ?stdin_source ~clock argv buf
      in
      output_for_status ~status ~stdout:(Exec_buffer.render buf) ~stderr:""
    with
    | Explicit_process_timeout timeout_sec ->
      note_explicit_timeout argv ~timeout_sec ~origin:(Eio_process_capture.timeout_origin !phase_ref) ~label;
      timeout_text ~label ~timeout_sec ~partial_stdout:(Exec_buffer.render buf)
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Initial_pipe_unavailable cause ->
      log_pipe_fallback ~label cause;
      fallback ()
    | exn -> argv_error_output ~phase_ref ~label exn
;;

let run_argv ?timeout_sec ?env argv = run_stdout ?timeout_sec ?env argv

let run_argv_with_stdin ?timeout_sec ?env ~stdin_content argv =
  run_stdout ?timeout_sec ?env ~stdin_content argv
;;

let notify_buffered callback bytes =
  match callback with
  | Some f when not (String.equal bytes "") ->
    Eio_process_capture.invoke_output_chunk_callback f bytes
  | Some _ | None -> ()
;;

(* A split run preserves both the capture extent and any refusal before
   launch. Only the public tuple adapters fold refusals into status 127. *)
let run_split ?timeout_sec ?env ?cwd ?stdin_content
    ?(fallback_policy = Allow_unix_fallback)
    ?output_capture ?on_stdout_chunk ?on_stderr_chunk argv =
  let timeout_sec = validate_timeout_sec timeout_sec in
  let kind =
    match stdin_content with
    | None -> Exec_tap.Process_eio_run_argv_with_status
    | Some _ -> Exec_tap.Process_eio_run_argv_with_stdin_and_status
  in
  Exec_tap.record ~kind ~argv ?env ?cwd ();
  with_runtime @@ fun runtime ->
  let budget = start_budget timeout_sec in
  let label = String.concat " " (List.map Filename.quote argv) in
  let fallback () =
    let unavailable message =
      Option.iter (fun capture -> Process_output_capture.unavailable capture ~message)
        output_capture
    in
    match fallback_policy with
    | Eio_only ->
      let message = "Eio process runtime required" in
      unavailable message;
      Ok (Runner_failed, Untruncated_stdout "", message)
    | Allow_unix_fallback ->
      unavailable "Unix fallback provides retained output without authoritative pipe EOF";
      let outcome =
        run_unix_argv ~capture_stderr:true
          ~runtime ~budget ?env ?cwd ?stdin_content argv
      in
      (match outcome with
       | Ok (_, stdout, stderr) ->
         notify_buffered on_stdout_chunk (stdout_preview stdout);
         notify_buffered on_stderr_chunk stderr
       | Error _ ->
         (* No child wrote stderr. The boundary projecting the refusal
            chooses the one diagnostic returned and streamed to its caller. *)
         ());
      outcome
  in
  match runtime, argv with
  | None, _ -> fallback ()
  | Some _, [] -> Error (Empty_argv, empty_argv_exn)
  | Some { proc_mgr; clock; cwd_default }, executable :: _ ->
    let cwd = effective_cwd cwd_default cwd in
    let stdout_buf = create_capture () and stderr_buf = create_capture () in
    let stdin_source = Option.map Eio.Flow.string_source stdin_content in
    let phase_ref = ref Eio_process_capture.Spawning in
    try
      Eio.Switch.run @@ fun sw ->
      let status =
        with_explicit_timeout_exn clock budget ~finished:(finished phase_ref) @@ fun () ->
        Eio_process_capture.spawn_and_drain_both ~pipe:(pipe_for_policy budget fallback_policy)
          ~phase_ref ~sw proc_mgr ~cwd ?env ?stdin_source ~clock ?output_capture
          ?on_stdout_chunk ?on_stderr_chunk argv stdout_buf stderr_buf
      in
      Ok (Child_status status, captured_stdout stdout_buf, Exec_buffer.render stderr_buf)
    with
    | Explicit_process_timeout timeout_sec ->
      note_explicit_timeout argv ~timeout_sec ~origin:(Eio_process_capture.timeout_origin !phase_ref) ~label;
      let stdout = captured_stdout stdout_buf and stderr = Exec_buffer.render stderr_buf in
      let stderr =
        timeout_stderr ~label ~timeout_sec ~stdout:(stdout_preview stdout) ~stderr
      in
      Ok (Deadline_expired (Eio_process_capture.timeout_origin !phase_ref), stdout, stderr)
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Initial_pipe_unavailable cause ->
      log_pipe_fallback ~label cause;
      fallback ()
    | Eio.Io (Eio.Process.E (Eio.Process.Executable_not_found program), _) as exn
      when in_spawn_phase phase_ref ->
      Error (Executable_not_found program, exn)
    | Failure detail as exn when in_spawn_phase phase_ref ->
      Error (Child_setup_failed { executable; detail }, exn)
    | (Unix.Unix_error (error, _, _)
      | Eio.Io (Eio.Exn.X (Eio_unix.Unix_error (error, _, _)), _)) as exn
      when in_spawn_phase phase_ref ->
      Error (Spawn_failed { executable; error }, exn)
    | Eio.Io (Eio.Fs.E error, _) as exn when in_spawn_phase phase_ref ->
      Error
        ( Cwd_unavailable
            { cwd = Format.asprintf "%a" Eio.Path.pp cwd
            ; error = Eio_cwd_error (Eio.Fs.E error) }
        , exn )
    | exn -> Ok (Runner_failed, Untruncated_stdout "", argv_error_output ~phase_ref ~label exn)
;;

let with_status (completion, stdout, stderr) =
  status_of_completion completion, stdout, stderr
;;

let observed_tuple ?on_stderr_chunk argv = function
  | Ok outcome -> outcome
  | Error ((_, exn) as refusal) ->
    let label = String.concat " " (List.map Filename.quote argv) in
    log_argv_error ~label exn;
    let stderr = refusal_output ~label refusal in
    notify_buffered on_stderr_chunk stderr;
    Runner_failed, Untruncated_stdout "", stderr
;;

let split_tuple ?on_stderr_chunk argv result =
  observed_tuple ?on_stderr_chunk argv result |> with_status
;;

let split_preview (status, stdout, stderr) = status, stdout_preview stdout, stderr

let run_argv_with_status_split_captured_stdout ?timeout_sec ?env ?cwd argv =
  run_split ?timeout_sec ?env ?cwd argv |> split_tuple argv
;;

let run_argv_with_status_split ?timeout_sec ?env ?cwd argv =
  run_argv_with_status_split_captured_stdout ?timeout_sec ?env ?cwd argv |> split_preview
;;

let run_argv_observed ?timeout_sec ?env ?cwd ?stdin_content ?fallback_policy
    ?output_capture ?on_stdout_chunk ?on_stderr_chunk argv =
  match run_split ?timeout_sec ?env ?cwd ?stdin_content ?fallback_policy
          ?output_capture ?on_stdout_chunk ?on_stderr_chunk argv with
  | Ok outcome -> Ok (split_preview outcome)
  | Error (refusal, _) -> Error refusal
;;

let run_argv_with_status_split_or_refusal ?timeout_sec ?env ?cwd argv =
  Result.map with_status (run_argv_observed ?timeout_sec ?env ?cwd argv)
;;

let run_argv_with_completion ?timeout_sec ?env ?cwd ?stdin_content ?fallback_policy
    ?output_capture ?on_stdout_chunk ?on_stderr_chunk argv =
  run_split ?timeout_sec ?env ?cwd ?stdin_content ?fallback_policy
    ?output_capture ?on_stdout_chunk ?on_stderr_chunk argv
  |> observed_tuple ?on_stderr_chunk argv |> split_preview
;;

let run_argv_with_stdin_and_status_split ?timeout_sec ?env ?cwd ?fallback_policy
    ?output_capture ?on_stdout_chunk ?on_stderr_chunk ~stdin_content argv =
  run_argv_with_completion ?timeout_sec ?env ?cwd ~stdin_content ?fallback_policy
    ?output_capture ?on_stdout_chunk ?on_stderr_chunk argv
  |> with_status
;;

let run_argv_with_status_split_streaming ?timeout_sec ?env ?cwd ?fallback_policy
    ?output_capture ~on_stdout_chunk ~on_stderr_chunk argv =
  run_argv_with_completion ?timeout_sec ?env ?cwd ?fallback_policy ?output_capture
    ~on_stdout_chunk ~on_stderr_chunk argv
  |> with_status
;;

(* What a held-open run that raised reports. Cancellation is the caller's to
   re-raise. *)
let held_open_failure argv ~label ~phase_ref ~stdout_buf ~stderr_buf = function
  | Explicit_process_timeout timeout_sec ->
    note_explicit_timeout argv ~timeout_sec ~origin:(Eio_process_capture.timeout_origin !phase_ref) ~label;
    let stdout = Exec_buffer.render stdout_buf in
    let stderr = Exec_buffer.render stderr_buf in
    let stderr = timeout_stderr ~label ~timeout_sec ~stdout ~stderr in
    timed_out_status, stdout, stderr
  | exn when not (in_spawn_phase phase_ref) && Eio_process_capture.is_downstream_pipe_closed exn ->
    Log.Misc.debug "[Process_eio] held-open stdin pipe closed by reader: %s — %s"
      label (Printexc.to_string exn);
    ( Unix.WEXITED 127
    , Exec_buffer.render stdout_buf
    , process_error_output ~label ~reason:"pipe closed by reader" () )
  | exn ->
    Log.Misc.error "[Process_eio] held-open stdin argv error: %s — %s"
      label (Printexc.to_string exn);
    ( Unix.WEXITED 127
    , Exec_buffer.render stdout_buf
    , process_error_output ~label ~reason:(reason_of_exn_for_output exn) () )
;;

let run_argv_with_stdin_held_open_and_status_split
    ?timeout_sec
    ?env
    ?cwd
    ?on_stdout_chunk
    ?on_stderr_chunk
    ~(stdin_content : string)
    (argv : string list) : Unix.process_status * string * string =
  let timeout_sec = validate_timeout_sec timeout_sec in
  Exec_tap.record ~kind:Exec_tap.Process_eio_run_argv_with_stdin_and_status
    ~argv ?env ();
  with_runtime (function
    | None ->
      ( Unix.WEXITED 127
      , ""
      , "Process_eio.run_argv_with_stdin_held_open_and_status_split: initialized Eio runtime required" )
    | Some { proc_mgr = pm; clock = clk; cwd_default = default_cwd } ->
      let effective_cwd =
        effective_cwd default_cwd cwd
      in
      let stdout_buf = create_capture () in
      let stderr_buf = create_capture () in
      let label = String.concat " " (List.map Filename.quote argv) in
      let phase_ref = ref Eio_process_capture.Spawning in
      try
        Eio.Switch.run (fun sw ->
          let unix_status =
            let budget = start_budget timeout_sec in
            with_explicit_timeout_exn clk budget ~finished:(finished phase_ref) (fun () ->
              Eio_process_capture.spawn_and_drain_both_with_stdin_held_open
                ~pipe:(pipe_for_policy budget Eio_only) ~phase_ref ~sw pm ~cwd:effective_cwd ?env ~stdin_content
                ~clock:clk argv ?on_stdout_chunk ?on_stderr_chunk stdout_buf
                stderr_buf)
          in
          unix_status, Exec_buffer.render stdout_buf, Exec_buffer.render stderr_buf)
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> held_open_failure argv ~label ~phase_ref ~stdout_buf ~stderr_buf exn)

type unready =
  | Ready_line_late
  | Other_first_line of string
  | Ended_before_ready of Unix.process_status option
  | Failed_before_ready of string

type after_ready =
  | Request_withheld of
      { cause : unready
      ; stderr : string
      }
  | Request_written of Unix.process_status * string * string

(* The two waits run one after the other in one fiber, and the request is
   written only between them. So a wait that ended without the ready line has
   written nothing, whichever way it ended. *)
let run_argv_with_stdin_after_ready ?env ?on_stdout_chunk ?on_stderr_chunk ~ready_line
    ~ready_within_sec ~timeout_sec ~on_request_write ~stdin_content argv =
  let timeout_sec = validate_timeout_sec (Some timeout_sec) in
  Exec_tap.record ~kind:Exec_tap.Process_eio_run_argv_with_stdin_and_status ~argv ?env ();
  with_runtime (function
    | None ->
      Request_withheld
        { cause = Failed_before_ready "initialized Eio runtime required"; stderr = "" }
    | Some { proc_mgr; clock; cwd_default } ->
      let stdout_buf = create_capture () and stderr_buf = create_capture () in
      let label = String.concat " " (List.map Filename.quote argv) in
      let phase_ref = ref Eio_process_capture.Spawning in
      let request_written = ref false in
      try
        Eio.Switch.run @@ fun sw ->
        let connecting = start_budget (Some ready_within_sec) in
        Eio_process_capture.with_held_child ~pipe:(pipe_for_policy connecting Eio_only)
          ~phase_ref ~sw proc_mgr ~cwd:cwd_default ?env ~clock argv ?on_stdout_chunk
          ?on_stderr_chunk stdout_buf stderr_buf
        @@ fun child ->
        let ready =
          with_explicit_timeout_exn clock connecting ~finished:(finished phase_ref) @@ fun () ->
          match child.first_line ~expected:ready_line with
          | Eio_process_capture.Expected_line -> Ok ()
          | Other_line line -> Error (Other_first_line line)
          | No_line -> Error (Ended_before_ready (Some (child.await_exit ())))
        in
        match ready with
        | Error cause -> Request_withheld { cause; stderr = Exec_buffer.render stderr_buf }
        | Ok () ->
          (* A failed first write can still have delivered a prefix. *)
          request_written := true;
          on_request_write ();
          let status =
            with_explicit_timeout_exn clock (start_budget timeout_sec)
              ~finished:(finished phase_ref)
            @@ fun () -> child.exchange ~stdin_content
          in
          Request_written (status, Exec_buffer.render stdout_buf, Exec_buffer.render stderr_buf)
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn when !request_written ->
        let status, stdout, stderr =
          held_open_failure argv ~label ~phase_ref ~stdout_buf ~stderr_buf exn
        in
        Request_written (status, stdout, stderr)
      | Explicit_process_timeout timeout_sec ->
        note_explicit_timeout argv ~timeout_sec
          ~origin:(Eio_process_capture.timeout_origin !phase_ref) ~label;
        Request_withheld { cause = Ready_line_late; stderr = Exec_buffer.render stderr_buf }
      | exn ->
        log_argv_error ~label exn;
        Request_withheld
          { cause = Failed_before_ready (reason_of_exn_for_output exn)
          ; stderr = Exec_buffer.render stderr_buf
          })
;;

let run_argv_with_stdin_and_status
    ?timeout_sec
    ?env
    ?cwd
    ~(stdin_content : string)
    (argv : string list) : Unix.process_status * string =
  let status, stdout, stderr =
    run_argv_with_stdin_and_status_split ?timeout_sec ?env ?cwd ~stdin_content
      argv
  in
  (status, output_for_status ~status ~stdout ~stderr)

(* A file redirect is opened before the spawn, the way a shell does it, so a
   path that cannot be opened stops the command instead of letting it run with
   the stream attached somewhere else. *)
let open_sink ~sw ~budget ~fs ~path ~append =
  check_budget budget;
  try
    Ok
      (if append
       then Eio.Path.open_out ~sw ~append:true ~create:(`If_missing 0o644) Eio.Path.(fs / path)
       else Eio.Path.open_out ~sw ~create:(`Or_truncate 0o644) Eio.Path.(fs / path))
  with
  | Eio.Io _ as exn -> Error (Printf.sprintf "cannot open %s for writing: %s" path (Printexc.to_string exn))
  | Sys_error message -> Error (Printf.sprintf "cannot open %s for writing: %s" path message)
;;

let open_source ~sw ~budget ~fs path =
  check_budget budget;
  try Ok (Eio.Path.open_in ~sw Eio.Path.(fs / path)) with
  | Eio.Io _ as exn -> Error (Printf.sprintf "cannot open %s for reading: %s" path (Printexc.to_string exn))
  | Sys_error message -> Error (Printf.sprintf "cannot open %s for reading: %s" path message)
;;

(* One output stream's plumbing: either a pipe this process drains, or the
   file the child writes into directly. The read end is [None] in the second
   case, which is what tells the caller there is nothing to drain. *)
type closable_sink = [ Eio.Flow.sink_ty | Eio.Resource.close_ty ] Eio.Resource.t
type closable_source = [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Resource.t

type output_plumbing = {
  child_flow : closable_sink;
  reader : closable_source option;
}

let output_plumbing ~sw ~fs ~budget pm destination =
  match destination with
  | Captured ->
    let reader, writer = pipe_for_policy budget Eio_only ~sw pm in
    Ok
      { child_flow = (writer :> closable_sink)
      ; reader = Some (reader :> closable_source)
      }
  | Written_to { path; append } ->
    Result.map
      (fun sink -> { child_flow = (sink :> closable_sink); reader = None })
      (open_sink ~sw ~budget ~fs ~path ~append)
;;

let drain_output output buffer () =
  Option.iter (fun reader -> Eio_process_capture.drain_to_eof reader buffer) output.reader
;;

let run_argv_with_redirects_observed ?timeout_sec ?env ?cwd ~stdin ~stdout ~stderr
      (argv : string list) : (completion * string * string, string) result =
  let timeout_sec = validate_timeout_sec timeout_sec in
  Exec_tap.record ~kind:Exec_tap.Process_eio_run_argv_with_status ~argv ?env ?cwd ();
  with_runtime (function
    | None -> Error missing_manager
    | Some { proc_mgr = pm; clock = clk; cwd_default = fs } ->
      let effective_cwd = effective_cwd fs cwd in
      let label = String.concat " " (List.map Filename.quote argv) in
      let phase_ref = ref Eio_process_capture.Spawning in
      let stdout_buf = create_capture () and stderr_buf = create_capture () in
      (try
         Eio.Switch.run (fun sw ->
           let budget = start_budget timeout_sec in
           with_explicit_timeout_exn clk budget ~finished:(finished phase_ref) @@ fun () ->
           let open Result.Syntax in
           let* stdin_source =
             match stdin with
             | Plumbed -> Ok None
             | From_string content ->
               Ok (Some (Eio.Flow.string_source content :> Eio.Flow.source_ty Eio.Resource.t))
             | Read_from { path } ->
               Result.map
                 (fun source -> Some (source :> Eio.Flow.source_ty Eio.Resource.t))
                 (open_source ~sw ~budget ~fs path)
           in
           let* out = output_plumbing ~sw ~fs ~budget pm stdout in
           let* err = output_plumbing ~sw ~fs ~budget pm stderr in
           check_budget budget;
           let unix_status =
             let proc =
               Eio_process_capture.launch_alone ~phase_ref (fun () ->
                 Eio.Process.spawn ~sw
                   (Posix_spawn_process_mgr.foreground_mgr ~clock:clk
                      ~grace_seconds:child_exit_grace_seconds) ~cwd:effective_cwd ?env
                   ~stdin:(Eio_process_capture.child_input ~sw stdin_source)
                   ~stdout:out.child_flow
                   ~stderr:err.child_flow
                   argv)
             in
             (* The child owns its ends now; keeping them open here would hold
                a pipe from ever reaching EOF. *)
             Eio.Flow.close out.child_flow;
             Eio.Flow.close err.child_flow;
             let status = ref None in
             Fun.protect
               ~finally:(fun () ->
                 Eio_process_capture.finalize_spawned_proc ~sw ~clock:clk proc status ~sinks:[]
                   ~sources:
                     (List.filter_map
                        (fun (name, plumbing) ->
                           Option.map (fun reader -> name, reader) plumbing.reader)
                        [ "stdout", out; "stderr", err ]))
               (fun () ->
                  Eio.Fiber.both (drain_output out stdout_buf) (drain_output err stderr_buf);
                  let s = Eio.Process.await proc in
                  status := Some s;
                  s)
             |> Eio_process_capture.unix_status_of_eio_status
           in
           Ok (Child_status unix_status, Exec_buffer.render stdout_buf, Exec_buffer.render stderr_buf))
       with
       | Explicit_process_timeout timeout_sec ->
         note_explicit_timeout argv ~timeout_sec ~origin:(Eio_process_capture.timeout_origin !phase_ref) ~label;
         let stdout = Exec_buffer.render stdout_buf in
         let stderr =
           match stderr with
           | Written_to _ -> ""
           | Captured ->
             timeout_stderr ~label ~timeout_sec ~stdout ~stderr:(Exec_buffer.render stderr_buf)
         in
         Ok (Deadline_expired (Eio_process_capture.timeout_origin !phase_ref), stdout, stderr)
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn -> Error (Printf.sprintf "%s: %s" label (Printexc.to_string exn))))
;;

let run_argv_with_redirects ?timeout_sec ?env ?cwd ~stdin ~stdout ~stderr argv =
  run_argv_with_redirects_observed ?timeout_sec ?env ?cwd ~stdin ~stdout ~stderr argv
  |> Result.map with_status
;;

let run_pipeline_observed ?timeout_sec ?(report_silent_timeout = true)
    ?on_stdout_chunk ?on_stderr_chunk
    ~(first : pipeline_stage) rest : (completion * string * string, string) result =
  let timeout_stderr =
    if report_silent_timeout then timeout_stderr
    else fun ~label:_ ~timeout_sec:_ ~stdout:_ ~stderr -> stderr
  in
  let stages = first :: rest in
  let timeout_sec = validate_timeout_sec timeout_sec in
  with_runtime @@ fun runtime ->
  let budget = start_budget timeout_sec in
  let without_eio () =
    let prepare { argv; env; cwd; stdin; stdout; stderr } continue =
      let next input =
        match unix_stage ~runtime ~budget ~env ~cwd ~input argv with
        | Ok stage -> continue stage
        | Error _ as refusal -> Ok (observed_tuple argv refusal |> split_preview)
        | exception Explicit_process_timeout timeout_sec ->
          Ok (expired_before_launch ~timeout_stderr first.argv ~timeout_sec |> split_preview)
      in
      match stdin, stdout, stderr with
      | Plumbed, Captured, Captured -> next None
      | From_string data, Captured, Captured -> next (Some data)
      | Read_from _, _, _ | _, Written_to _, _ | _, _, Written_to _ ->
        Error "a pipeline stage names a file, which needs the Eio runtime"
    in
    let run initial =
      let rec prepare_rest acc = function
        | [] ->
          let outcome = run_unix_stages ~timeout_stderr ~budget ~capture_stderr:true ~first:initial
            ~rest:(List.rev acc) in
          Ok (observed_tuple first.argv outcome |> split_preview)
        | stage :: remaining ->
          prepare stage (fun next -> prepare_rest (next :: acc) remaining)
      in
      prepare_rest [] rest
    in
    let open Result.Syntax in
    let+ ((_, stdout, stderr) as result) = prepare first run in
    notify_buffered on_stdout_chunk stdout;
    notify_buffered on_stderr_chunk stderr;
    result
  in
  match runtime with
  | None -> without_eio ()
  | Some { proc_mgr = pm; clock = clk; cwd_default = default_cwd } ->
    let label =
      stages
      |> List.map (fun stage ->
        String.concat " " (List.map Filename.quote stage.argv))
      |> String.concat " | "
    in
    let stdout_buf = create_capture () in
    let stage_count = List.length stages in
    let stderr_buffers = Array.init stage_count (fun _ -> create_capture ()) in
    let stderr_contents () =
      Array.to_list stderr_buffers
      |> List.map Exec_buffer.render
      |> String.concat ""
    in
    let phase_ref = ref Eio_process_capture.Spawning in
    (try
       Eio.Switch.run (fun sw ->
         (* Keep ownership on the outer switch. The deadline cancels
            setup and drains, leaving reapers alive for a partial launch. *)
         let launched = ref [] in
         try
           with_explicit_timeout_exn clk budget ~finished:(finished phase_ref) @@ fun () ->
           let allocate = pipe_for_policy budget Allow_unix_fallback in
           let final_stdout_r, final_stdout_w = allocate ~sw pm in
           let pipe _ = allocate ~sw pm in
           (* Each stage uses the adjacent links and its own diagnostic
              stream. Index these once before any process is started. *)
           let links = Array.init (stage_count - 1) pipe in
           let stderr_pairs = Array.init stage_count pipe in
           let manager =
             Posix_spawn_process_mgr.foreground_mgr ~clock:clk
               ~grace_seconds:child_exit_grace_seconds
           in
           (* A file named by a stage replaces the plumbing it would
              otherwise take. The pipe is still created and still
              closed below, so the drain choreography does not change:
              an unused read end simply reaches EOF empty. *)
           let opened_files = ref [] in
           let sink_flow ~fallback = function
             | Captured -> (fallback :> closable_sink)
             | Written_to { path; append } ->
               (match open_sink ~sw ~budget ~fs:default_cwd ~path ~append with
                | Ok sink ->
                  let sink = (sink :> closable_sink) in
                  opened_files := sink :: !opened_files;
                  sink
                | Error message -> raise (Pipeline_redirect_failed message))
           in
           let source_flow ~fallback = function
             | Plumbed -> fallback
             | From_string content ->
               Some
                 (Eio.Flow.string_source content
                  :> Eio.Flow.source_ty Eio.Resource.t)
             | Read_from { path } ->
               (match open_source ~sw ~budget ~fs:default_cwd path with
                | Ok source ->
                  Some (source :> Eio.Flow.source_ty Eio.Resource.t)
                | Error message -> raise (Pipeline_redirect_failed message))
           in
           stages
           |> List.iteri (fun idx stage ->
               check_budget budget;
               Exec_tap.record ~kind:Exec_tap.Process_eio_run_argv_with_status
                 ~argv:stage.argv ?env:stage.env ?cwd:stage.cwd ();
               let stdin =
                 source_flow
                   ~fallback:
                     (if idx = 0
                      then None
                      else
                        Some
                          (fst links.(idx - 1)
                           :> Eio.Flow.source_ty Eio.Resource.t))
                   stage.stdin
               in
               let stdout =
                 sink_flow
                   ~fallback:
                     (if idx = Array.length links
                      then final_stdout_w
                      else snd links.(idx))
                   stage.stdout
               in
               let stderr =
                 sink_flow ~fallback:(snd stderr_pairs.(idx)) stage.stderr
               in
               check_budget budget;
               ignore
                 (Eio_process_capture.launch
                    ~phase_ref
                    ~launched:(fun proc ->
                      launched := proc :: !launched;
                      (* A pipeline short of a stage has not finished,
                         whatever its first stages did. *)
                      if idx = stage_count - 1
                      then Eio_process_capture.running !launched
                      else Eio_process_capture.Spawning)
                    (fun () ->
                       Eio.Process.spawn
                         ~sw
                         manager
                         ~cwd:(effective_cwd default_cwd stage.cwd)
                         ?env:stage.env
                         ~stdin:(Eio_process_capture.child_input ~sw stdin)
                         ~stdout
                         ~stderr
                         stage.argv)
                  : _ Eio.Process.t));
           List.iter Eio.Flow.close !opened_files;
           Eio.Flow.close final_stdout_w;
           Array.iter
             (fun (r, w) ->
               Eio.Flow.close r;
               Eio.Flow.close w)
             links;
           Array.iter
             (fun (_r, w) -> Eio.Flow.close w)
             stderr_pairs;
           let drain_final_stdout () =
             Eio_process_capture.drain_to_eof ?on_chunk:on_stdout_chunk
               final_stdout_r stdout_buf
           in
           let drain_stderr idx (r, _w) () =
             Eio_process_capture.drain_to_eof ?on_chunk:on_stderr_chunk
               r stderr_buffers.(idx)
           in
           let await_all () =
             List.rev_map (fun proc ->
               Eio.Process.await proc |> Eio_process_capture.unix_status_of_eio_status)
               !launched
           in
           let drain_all () =
             let drains = Array.mapi drain_stderr stderr_pairs |> Array.to_list in
             Eio.Fiber.all (drain_final_stdout :: drains)
           in
           let statuses, () = Eio.Fiber.pair await_all drain_all in
           Ok
             ( Child_status (pipeline_status statuses)
             , Exec_buffer.render stdout_buf
             , stderr_contents () )
         with Explicit_process_timeout _ as exn ->
           Eio.Fiber.List.iter (Eio_process_capture.reap_proc_with_clock ~sw clk) !launched;
           raise exn)
     with
     | Pipeline_redirect_failed message -> Error message
     | Explicit_process_timeout timeout_sec ->
         note_explicit_timeout
           first.argv
           ~timeout_sec ~origin:(Eio_process_capture.timeout_origin !phase_ref) ~label;
         let stdout = Exec_buffer.render stdout_buf in
         let stderr =
           if List.exists (fun stage ->
             match stage.stderr with Captured -> true | Written_to _ -> false) stages
           then timeout_stderr ~label ~timeout_sec ~stdout ~stderr:(stderr_contents ())
           else ""
         in
         Ok (Deadline_expired (Eio_process_capture.timeout_origin !phase_ref), stdout, stderr)
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | Initial_pipe_unavailable cause ->
         log_pipe_fallback ~label cause;
         without_eio ()
     | exn ->
         Log.Misc.error "[Process_eio] pipeline error: %s — %s" label
           (Printexc.to_string exn);
         Ok
           ( Runner_failed,
             "",
             process_error_output ~label ~reason:(reason_of_exn_for_output exn) () ))
;;

let run_argv_pipeline_with_status_split ?timeout_sec
    ?on_stdout_chunk ?on_stderr_chunk stages =
  match stages with
  | [] ->
    ignore (validate_timeout_sec timeout_sec);
    Ok (Unix.WEXITED 0, "", "")
  | first :: rest ->
    run_pipeline_observed ?timeout_sec ?on_stdout_chunk ?on_stderr_chunk ~first rest
    |> Result.map with_status
;;

let run_argv_with_status ?timeout_sec ?env ?cwd
    (argv : string list) : Unix.process_status * string =
  let status, stdout, stderr =
    run_argv_with_status_split ?timeout_sec ?env ?cwd argv
  in
  (status, output_for_status ~status ~stdout ~stderr)

include Process_eio_detached
