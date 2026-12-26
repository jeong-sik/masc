open Eio.Std

(* [posix_spawn executable argv env (cwd, own_group) descriptors] is the pid
   of a child whose descriptor [n] is the one paired with it. [own_group]
   makes the child the leader of a process group of its own. Raises
   [Unix.Unix_error]. *)
external posix_spawn
  :  string
  -> string array
  -> string array
  -> (string option * bool)
  -> (int * Unix.file_descr) list
  -> int
  = "masc_posix_spawn"

external exited_without_reaping : int -> bool = "masc_process_exited_without_reaping"

type group_phase = Running | Terminating of Monotonic_deadline.t | Killed | Reaping

type group_owner = {
  sleep : float -> unit;
  grace_seconds : float;
  waitpid : int -> int * Unix.process_status;
  mutable phase : group_phase;
}

type t =
  { pid : int
  ; started : string option
  ; exit_status : (Unix.process_status, exn) result Promise.t
  ; reaper_failure : exn Promise.t
  ; lock : Stdlib.Mutex.t
  ; group : group_owner option
  }

(* [lock] orders signalling against reaping: once the child is reaped its pid
   may be reused, so [signal] checks [exit_status] under the lock. *)
let locked t f =
  Stdlib.Mutex.lock t.lock;
  Fun.protect ~finally:(fun () -> Stdlib.Mutex.unlock t.lock) f
;;

(* Darwin answers EPERM both for a member that refuses the signal and for a
   group whose members are all on their way out. *)
let signal_group t signal =
  match Unix.kill (-t.pid) signal with
  | () -> Ok ()
  | exception Unix.Unix_error (Unix.ESRCH, _, _) -> Ok ()
  | exception (Unix.Unix_error (Unix.EPERM, _, _) as exn) ->
    Error (exn, Printexc.get_raw_backtrace ())
;;

let kill_group t signal =
  match signal_group t signal with
  | Ok () -> ()
  | Error (exn, bt) ->
    if not (Process_group_members.group_has_no_live_member t.pid)
    then Printexc.raise_with_backtrace exn bt
;;

let signal t signal =
  locked t (fun () ->
    if not (Promise.is_resolved t.exit_status) then
      match t.group with
      | None -> Unix.kill t.pid signal
      | Some { phase = Reaping; _ } -> ()
      | Some ({ phase = Running | Terminating _ | Killed; _ } as owner) ->
        kill_group t signal;
        if signal = Sys.sigkill then owner.phase <- Killed
        else if signal = Sys.sigterm then
          match owner.phase with
          | Running -> owner.phase <- Terminating
              (Monotonic_deadline.after ~seconds:owner.grace_seconds)
          | Terminating _ | Killed | Reaping -> ());
  (* A termination request must wake a daemon waiting for SIGCHLD even
     when the leader ignores TERM. The deadline belongs to the owner. *)
  Eio.Condition.broadcast Eio_unix.Process.sigchld
;;

(* Read from the kernel, so it is true from the moment the child exits, before
   the reaper's fiber has had a turn. [Reaping] gives the PID back, so from
   there on the phase answers. A child whose state cannot be read counts as
   running. *)
let has_exited t =
  locked t (fun () ->
    Promise.is_resolved t.exit_status
    ||
    match t.group with
    | Some { phase = Reaping; _ } -> true
    | Some { phase = Running | Terminating _ | Killed; _ } | None ->
      (try exited_without_reaping t.pid with
       | Unix.Unix_error _ -> false))
;;

let reap t set_exit_status =
  let rec waitpid_nohang () =
    try Unix.waitpid [ WNOHANG ] t.pid with
    | Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_nohang ()
  in
  Eio.Condition.loop_no_mutex Eio_unix.Process.sigchld (fun () ->
    locked t (fun () ->
      if Promise.is_resolved t.exit_status then Some ()
      else
        match waitpid_nohang () with
        | 0, _ -> None
        | reaped, status ->
          assert (reaped = t.pid);
          Promise.resolve_ok set_exit_status status;
          Some ()))
;;

(* How often a TERM grace looks again at its group. A grandchild's exit
   sends this process no SIGCHLD, so the end of the group is seen only by
   looking. *)
let group_exit_poll_seconds = 0.05

(* The TERM grace is for members still running a handler. Once the leader
   has exited -- unreaped, so its PID and group id stay this owner's -- and no
   member is alive, nobody is left to wait for and nobody can fork a new
   member. A group whose membership cannot be read counts as present, so its
   grace runs out. *)
let group_has_let_go t =
  exited_without_reaping t.pid
  && not (Posix_spawn_detached.group_id_has_members t.pid)
;;

type final_wait =
  | Reaped of Unix.process_status
  | Wait_failed of exn * Printexc.raw_backtrace
  | Left_unreaped of exn * Printexc.raw_backtrace
  | Reaped_elsewhere

(* WNOWAIT holds the leader's PID until the last group signal. No numeric
   PGID escapes this owner. Normal completion kills remaining foreground
   descendants before reaping immediately; detached work uses another API. *)
let rec reap_group t owner set_exit_status =
  let next = Eio.Condition.loop_no_mutex Eio_unix.Process.sigchld (fun () ->
    locked t (fun () ->
      if Promise.is_resolved t.exit_status then Some `Done
      else if owner.phase = Reaping then Some `Await
      else
        let delay = match owner.phase with
          | Terminating deadline -> Monotonic_deadline.remaining_seconds deadline
          | Running | Killed | Reaping -> 0. in
        let let_go = delay > 0. && group_has_let_go t in
        if delay > 0. && not let_go then
          Some (`Sleep (Float.min delay group_exit_poll_seconds))
        else (
          (match owner.phase with
           | Terminating _ ->
             (* A group that has let go has nobody to kill. Asking would only
                make Darwin answer EPERM and this read the members again. *)
             if not let_go then kill_group t Sys.sigkill;
             owner.phase <- Killed
           | Running | Killed | Reaping -> ());
          if not (exited_without_reaping t.pid) then None
          else (
            (* [Killed] records an already successful whole-group SIGKILL, or
               a group that had no member left to kill.
               Repeating it after exit can fail on Darwin's zombie-only group.
               Normal completion still kills descendants before PID release. *)
            match owner.phase with
            | Killed | Reaping -> Some (`Reap (Ok ()))
            | Running | Terminating _ ->
              let killed = signal_group t Sys.sigkill in
              if Result.is_ok killed then owner.phase <- Killed;
              Some (`Reap killed))))) in
  match next with
  | `Done -> ()
  | `Await -> ignore (Promise.await_exn t.exit_status : Unix.process_status)
  | `Sleep seconds -> owner.sleep seconds; reap_group t owner set_exit_status
  | `Reap killed ->
    (* WNOWAIT retains the PID through the final group signal. Finish with a
       blocking wait in a system thread: a WNOHANG zero must neither crash the
       caller nor wait for a second SIGCHLD that may never arrive. *)
    Eio.Cancel.protect (fun () ->
      let taken () = Promise.is_resolved t.exit_status || owner.phase = Reaping in
      let rec wait () =
        try owner.waitpid t.pid with
        | Unix.Unix_error (Unix.EINTR, _, _) -> wait () in
      (* What an EPERM meant is read here too: the kernel looks at every
         process of the machine to name a group's members, 0.3 ms with 2,000
         of them, and almost every command that ends on Darwin asks. A member
         that did refuse leaves the leader unreaped, so its group can still be
         signalled. Another owner may have reaped it since, and the group then
         read is not this one. *)
      let finish () =
        match killed with
        | Error (exn, bt)
          when (not (Process_group_members.group_has_no_live_member t.pid))
               && not (locked t taken) ->
          Left_unreaped (exn, bt)
        | Ok () | Error _ ->
          let claimed = locked t (fun () ->
            if taken () then false else (owner.phase <- Reaping; true)) in
          if not claimed then Reaped_elsewhere
          else
            match wait () with
            | reaped, status ->
              assert (reaped = t.pid);
              Reaped status
            | exception exn -> Wait_failed (exn, Printexc.get_raw_backtrace ())
      in
      let outcome = ref Reaped_elsewhere in
      let settle () =
        (outcome :=
           match Systhread_host.run ~label:__FUNCTION__ finish with
           | outcome -> outcome
           | exception exn -> Left_unreaped (exn, Printexc.get_raw_backtrace ()));
        match !outcome with
        | Reaped status -> locked t (fun () -> Promise.resolve_ok set_exit_status status)
        | Wait_failed (exn, _) ->
          (* Preserve the failure for a concurrent cleanup waiter as well. *)
          locked t (fun () -> Promise.resolve_error set_exit_status exn)
        | Left_unreaped _ | Reaped_elsewhere -> ()
      in
      (* A diagnostic writer may propagate cancellation, but cannot skip the
         actual wait or leave cleanup awaiting an unresolved promise. *)
      Fun.protect ~finally:settle (fun () ->
        Exec_tap.record_lifecycle ~pid:t.pid ~stage:Waitpid_started ());
      match !outcome with
      | Wait_failed (exn, bt) | Left_unreaped (exn, bt) ->
        Printexc.raise_with_backtrace exn bt
      | Reaped_elsewhere ->
        ignore (Promise.await_exn t.exit_status : Unix.process_status)
      | Reaped _ ->
        Exec_tap.record_lifecycle ~pid:t.pid ~stage:Waitpid_returned ();
        Exec_tap.record_lifecycle ~pid:t.pid ~stage:Exit_published ())
;;

let reap_owned t set_exit_status =
  match t.group with
  | None -> reap t set_exit_status
  | Some owner -> reap_group t owner set_exit_status
;;

(* A protected caller may already be awaiting this handle when its switch is
   cancelled. The switch cannot run release hooks until that caller finishes,
   so the reaper must settle its original child before leaving cancellation. *)
let stop_owned t set_exit_status =
  signal t (match t.group with None -> Sys.sigkill | Some _ -> Sys.sigterm);
  if not (Promise.is_resolved t.exit_status) then reap_owned t set_exit_status
;;

exception Stop_without_grace

let rec ends_without_grace = function
  | Stop_without_grace -> true
  | Eio.Cancel.Cancelled inner | Stdlib.Fun.Finally_raised inner -> ends_without_grace inner
  | Eio.Exn.Multiple [] -> false
  | Eio.Exn.Multiple members ->
    List.for_all (fun (member, _backtrace) -> ends_without_grace member) members
  | _ -> false
;;

(* The work that owned this child is abandoned, so nothing is left to give a
   TERM handler time for. SIGKILL marks the group [Killed], and the reap that
   follows has no deadline to wait out. *)
let stop_now t set_exit_status =
  signal t Sys.sigkill;
  if not (Promise.is_resolved t.exit_status) then reap_owned t set_exit_status
;;

module Process_impl = struct
  type nonrec t = t
  type tag = [ `Generic | `Unix ]

  let pid t = t.pid

  let await t =
    let observed = Fiber.first
        (fun () -> Promise.await t.exit_status)
        (fun () -> Error (Promise.await t.reaper_failure)) in
    (* A release hook may subsequently finish the original reap after a
       pre-reap failure. Prefer that physical result once it exists. Keep
       errors as data inside [first], whose exception combiner could otherwise
       replace a concurrently completed exit with the old reaper failure. *)
    let status = match Promise.peek t.exit_status with
      | Some status -> status
      | None -> observed in
    match status with
    | Ok (Unix.WEXITED code) -> `Exited code
    | Ok (Unix.WSIGNALED signal) -> `Signaled signal
    | Ok (Unix.WSTOPPED _) -> assert false
    | Error exn -> raise exn
  ;;

  let signal = signal
end

type (_, _, _) Eio.Resource.pi +=
  | Original_start : ('t, 't -> string option, [> `Process ]) Eio.Resource.pi
  | Has_exited : ('t, 't -> bool, [> `Process ]) Eio.Resource.pi

let original_start (Eio.Resource.T (proc, handler)) =
  match Eio.Resource.get_opt handler Original_start with
  | Some read -> read proc
  | None -> None
;;

let process =
  let handler = Eio.Resource.handler
      (Eio.Resource.H (Original_start, (fun t -> t.started)) ::
       Eio.Resource.H (Has_exited, has_exited) ::
       Eio.Resource.bindings (Eio.Process.Pi.process (module Process_impl))) in
  fun proc -> Eio.Resource.T (proc, handler)
;;

(* The blocking mode eio's fork action would set in the child is set here on
   the parent's descriptor: a dup2'd descriptor shares its open file
   description, so the child-side fcntl changed the same flags. *)
let apply_blocking (fd : Unix.file_descr) (mode : Eio_unix.Private.Fork_action.blocking) =
  match mode with
  | `Blocking -> Unix.clear_nonblock fd
  | `Nonblocking -> Unix.set_nonblock fd
  | `Preserve_blocking -> ()
;;

let has_exited (Eio.Resource.T (proc, handler)) =
  match Eio.Resource.get_opt handler Has_exited with
  | Some read -> read proc
  | None -> false
;;

module Impl = struct
  module T = struct
    type t = unit -> group_owner option

    let spawn_unix make_group ~sw ?cwd ~env ~fds ~executable args =
      let group = make_group () in
      let cwd = Option.map
          (fun path ->
             (* Preserve the filesystem refusal before libc can collapse a
                missing cwd into the executable's ENOENT. Close the probe
                immediately; a caller's switch may outlive many commands. *)
             Eio.Path.with_open_dir path (fun _ -> Eio.Path.native_exn path))
          cwd in
      Switch.check sw;
      (* [reap] below waits on [Eio_unix.Process.sigchld]. The handler that
         broadcasts it has to be there here, the point a child can first
         exit. *)
      Posix_spawn_detached.ensure_sigchld_handler ();
      let exit_status, set_exit_status = Promise.create () in
      let reaper_failure, report_reaper_failure = Promise.create () in
      let child_fds = List.map (fun (child_fd, _, _) -> child_fd) fds in
      let modes = List.map (fun (_, _, mode) -> mode) fds in
      (* The system call runs on a thread of the system-thread host, not on the
         caller's thread. It holds its thread for 1.2-1.4 ms on an idle machine
         and for 7-20 ms on a loaded one (179 ms at worst in a 45 s trace of
         the live server, 2026-11-11), and a main-domain fiber that made it
         inline kept every other fiber of that domain from running meanwhile.

         There is no reaper for this child yet, including if it already
         exited, so the same thread reads the start time right after the call:
         the caller's fiber is suspended until both are done, and nothing can
         release the PID in between. Never reconstruct it from a PID after
         [spawn] returns.

         The switch can finish while the caller waits. The hook below then
         stops the child at once and raises, as [Switch.on_release] does on a
         finished switch. *)
      let pid, started =
        Eio_unix.Fd.use_exn_list "posix_spawn" (List.map (fun (_, fd, _) -> fd) fds)
        @@ fun unix_fds ->
        List.iter2 apply_blocking unix_fds modes;
        let argv = Array.of_list args in
        let own_group = Option.is_some group in
        let descriptors = List.combine child_fds unix_fds in
        Eio.Private.Trace.with_span "spawn" (fun () ->
          Systhread_host.run ~label:"posix-spawn" (fun () ->
            let pid = posix_spawn executable argv env (cwd, own_group) descriptors in
            pid, Posix_spawn_detached.process_start pid))
      in
      let t = { pid; started; exit_status; reaper_failure; lock = Stdlib.Mutex.create (); group } in
      let hook =
        Switch.on_release_cancellable sw (fun () -> stop_owned t set_exit_status)
      in
      Exec_tap.record_lifecycle ~pid ~stage:(Spawned args) ();
      Fiber.fork_daemon ~sw (fun () ->
        let run () = match reap_owned t set_exit_status with
          | () -> ()
          | exception (Eio.Cancel.Cancelled _ as exn) ->
            let bt = Printexc.get_raw_backtrace () in
            Eio.Cancel.protect (fun () ->
              if ends_without_grace exn then stop_now t set_exit_status
              else stop_owned t set_exit_status);
            Printexc.raise_with_backtrace exn bt in
        match run () with
        | () -> Switch.remove_hook hook; `Stop_daemon
        | exception exn ->
          let bt = Printexc.get_raw_backtrace () in
          (* An unsuccessful stop/reap must wake protected waiters too. This
             is not physical exit: keep the original owner and release hook
             so cleanup still runs rather than trusting a failed promise. *)
          if not (Promise.is_resolved exit_status) then
            Promise.resolve report_reaper_failure exn
          else Switch.remove_hook hook;
          Printexc.raise_with_backtrace exn bt);
      process t
    ;;
  end

  include Eio_unix.Process.Make_mgr (T)

  (* The program [Eio_unix.Process] would start for [name], and its answer when
     there is none. *)
  let find_program name =
    let existing path = if Sys.file_exists path then Some path else None in
    let found =
      if Filename.is_implicit name
      then
        Sys.getenv_opt "PATH"
        |> Option.value ~default:"/bin:/usr/bin"
        |> String.split_on_char ':'
        |> List.find_map (fun dir -> existing (Filename.concat dir name))
      else existing name
    in
    match found with
    | Some path -> path
    | None -> raise (Eio.Process.err (Eio.Process.Executable_not_found name))
  ;;

  (* [Eio_unix.Process] looks for the program on the caller's thread: one
     [stat] for each directory of PATH up to the one that has it. *)
  let spawn t ~sw ?cwd ?stdin ?stdout ?stderr ?env ?executable args =
    let executable =
      match executable, args with
      | None, name :: _ ->
        Some (Systhread_host.run ~label:"process-find-program" (fun () -> find_program name))
      | Some _, _ | None, [] -> executable
    in
    spawn t ~sw ?cwd ?stdin ?stdout ?stderr ?env ?executable args
  ;;
end

let mgr : Eio_unix.Process.mgr_ty Eio.Resource.t =
  let handler = Eio_unix.Process.Pi.mgr_unix (module Impl) in
  Eio.Resource.T ((fun () -> None), handler)
;;

let foreground_mgr_with_waitpid ~clock ~grace_seconds ~waitpid =
  let handler = Eio_unix.Process.Pi.mgr_unix (module Impl) in
  Eio.Resource.T
    ((fun () -> Some { sleep = Eio.Time.sleep clock; grace_seconds; waitpid; phase = Running }), handler)
;;

let foreground_mgr ~clock ~grace_seconds =
  foreground_mgr_with_waitpid ~clock ~grace_seconds
    ~waitpid:(Unix.waitpid [])
;;

module For_testing = struct
  let foreground_mgr = foreground_mgr_with_waitpid
end
