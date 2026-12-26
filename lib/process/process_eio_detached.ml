(** Detached background spawn primitives for Execute process tasks.

    Extracted from [process_eio.ml] during godfile decomposition.
    Spawns a child in a session of its own, with tree-kill lifecycle.

    @since God file decomposition *)

let close_quietly fd =
  try Unix.close fd with
  | Unix.Unix_error _ -> ()

type detached_devnull_handle = {
  devnull_pid : int;
  devnull_pgid : int;
  devnull_started_at : float;
}

(* Where the child's stdout and stderr go. Its stdin reads /dev/null either
   way. *)
type quiet_output =
  | Discard
  | Write_to of Unix.file_descr

external open_directory : string -> Unix.file_descr = "masc_open_process_directory"

external posix_spawn_session
  :  string
  -> string array
  -> string array
  -> Unix.file_descr option
  -> (int * Unix.file_descr) list
  -> int
  = "masc_posix_spawnp_session"

(* posix_spawn(2) and not fork(2): OCaml refuses fork(2) for the rest of a
   process that has started a domain, and the TUI, which starts its server
   here, runs its network in one. *)
let spawn_detached_quiet ~label ~argv ~env ~cwd ~output =
  match argv with
  | [] -> Error (label ^ ": empty argv")
  | bin :: _ ->
      let opened = ref [] in
      let opens fd =
        opened := fd :: !opened;
        fd
      in
      (match
         Fun.protect
           ~finally:(fun () -> List.iter close_quietly !opened)
           (fun () ->
             let devnull =
               opens (Unix.openfile "/dev/null" [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0)
             in
             let cwd =
               if String.equal cwd "" then None else Some (opens (open_directory cwd))
             in
             let out = match output with Discard -> devnull | Write_to fd -> fd in
             posix_spawn_session bin (Array.of_list argv) env cwd
               [ 0, devnull; 1, out; 2, out ])
       with
       | pid ->
           Ok
             {
               devnull_pid = pid;
               devnull_pgid = pid;
               (* NDT-OK: detached process lifecycle telemetry records wall-clock
                  start time; command behavior remains process-boundary driven. *)
               devnull_started_at = Unix.gettimeofday ();
             }
       | exception Unix.Unix_error (err, fn, arg) ->
           Error
             (Printf.sprintf "%s %s: %s (%s %s)"
                label bin (Unix.error_message err) fn arg))

let spawn_detached_devnull ~argv ~env ~cwd =
  spawn_detached_quiet ~label:"spawn_detached_devnull" ~argv ~env ~cwd
    ~output:Discard

let spawn_detached_writing_to ~argv ~env ~cwd ~output =
  spawn_detached_quiet ~label:"spawn_detached_writing_to" ~argv ~env ~cwd
    ~output:(Write_to output)

let is_pgid_alive ~pgid =
  if pgid <= 1 then false
  else
    try
      Unix.kill (-pgid) 0;
      true
    with
    | Unix.Unix_error (Unix.ESRCH, _, _) -> false
    | Unix.Unix_error (Unix.EPERM, _, _) ->
        (* EPERM means the process exists but we can't signal it —
           conservative "alive" answer. *)
        true
    | _ -> false (* cancel-guard-ok: Unix.kill performs no Eio operation *)

let sleep_step step =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber ->
      (try Eio_unix.sleep step with
       | Effect.Unhandled _ ->
         (* Mock/non-Unix schedulers can yield but cannot sleep on a Unix
            timer. The caller still checks a monotonic deadline. *)
         Eio.Fiber.yield ())
  | Eio_guard.Non_eio ->
      (* With no descriptors and a positive timeout, a signal (EINTR) is
         the only way [select] fails; the next turn checks the group again. *)
      (try ignore (Unix.select [] [] [] step) with
       | Unix.Unix_error (Unix.EINTR, _, _) -> ())

let tree_kill ~pgid ~signal ~grace_sec =
  (* kill(2) reads 0 as the caller's own group and -1 as every process the
     caller may signal; negative values target arbitrary PIDs. *)
  if pgid <= 1 then ()
  else begin
    let safe_kill s =
      try Unix.kill (-pgid) s
      with
      | Unix.Unix_error (Unix.ESRCH, _, _) -> ()
      | Unix.Unix_error (Unix.EPERM, _, _) ->
          (* macOS can return EPERM after all processes in the group
             have exited but the session object lingers. Treat as
             "already gone". *)
          ()
    in
    safe_kill signal;
    if grace_sec > 0.0 then begin
      let deadline = Monotonic_deadline.after ~seconds:grace_sec in
      let step = min 0.1 (grace_sec /. 10.0) in
      let rec wait_loop () =
        if not (is_pgid_alive ~pgid) then ()
        else if Monotonic_deadline.passed deadline then
          safe_kill Sys.sigkill
        else begin
          sleep_step step;
          wait_loop ()
        end
      in
      match wait_loop () with
      | () -> ()
      | exception (Eio.Cancel.Cancelled _ as cancelled) ->
        let bt = Printexc.get_raw_backtrace () in
        (* A cancelled shutdown cannot wait out the grace period, but must
           still stop a group that ignored the initial signal. *)
        safe_kill Sys.sigkill;
        Printexc.raise_with_backtrace cancelled bt
    end
  end
