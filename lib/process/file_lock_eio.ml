(** File_lock_eio — Cooperative per-key locking via Cross_context_mutex and descriptor locks.

    Two-layer locking for local filesystem paths:
    1. {!Cross_context_mutex} — serializes Eio fibers, system threads and
       Domains without blocking the Eio scheduler
    2. Storage_file_lock.try_lock — preserves cross-process safety

    Layer 1 resolves most contention inside the process. The file lock is
    acquired non-blocking after it; if another process holds it, we yield
    and retry.

    A keyed workspace lease (Some key in workspace_utils_ops.ml) has a line of
    its own for the fibers of this process ([Workspace_lease_line]). Each
    attempt at the lease takes the lease's own fence file through both
    layers. *)

module SMap = Set_util.StringMap

exception Flock_timeout of { caller : string; path : string; attempts : int }

type durable_lock_phase =
  | Open_lock_file
  | Acquire_process_lock
  | Release_process_lock

type unix_failure =
  { error : Unix.error
  ; operation : string
  ; argument : string
  }

type durable_lock_error =
  { lock_path : string
  ; phase : durable_lock_phase
  ; cause : unix_failure
  ; cleanup_failure : unix_failure option
  }

let durable_lock_phase_to_string = function
  | Open_lock_file -> "open_lock_file"
  | Acquire_process_lock -> "acquire_process_lock"
  | Release_process_lock -> "release_process_lock"

let durable_lock_error_to_string error =
  let failure_to_string failure =
    Printf.sprintf "%s(%s): %s"
      failure.operation
      failure.argument
      (Unix.error_message failure.error)
  in
  Printf.sprintf "lock_path=%s phase=%s cause=%s%s"
    error.lock_path
    (durable_lock_phase_to_string error.phase)
    (failure_to_string error.cause)
    (match error.cleanup_failure with
     | None -> ""
     | Some failure -> " cleanup=" ^ failure_to_string failure)

(* The root library installs metrics here so [masc_process] has no
   dependency on the metric store. See the interface for delivery timing. *)
let on_lock_attempt_fn :
    (caller:string -> retries:int -> elapsed_s:float -> outcome:string -> unit)
      Atomic.t =
  Atomic.make (fun ~caller:_ ~retries:_ ~elapsed_s:_ ~outcome:_ -> ())

(* Scoped operations record the observation as soon as admission is
   decided, but invoke the consumer only after both locks have gone.
   A telemetry callback cannot change the checked inode before the body
   runs, or replace the outcome of an already completed transaction. *)
let with_lock_observation f =
  let pending = ref None in
  let record ~caller ~retries ~elapsed_s ~outcome =
    let hook = Atomic.get on_lock_attempt_fn in
    pending := Some (fun () -> hook ~caller ~retries ~elapsed_s ~outcome)
  in
  let deliver () =
    match !pending with
    | None -> ()
    | Some hook ->
        (* The caller's cancellation propagates through [Fun.protect].
           A cancellation raised by the isolated hook belongs to that
           observer and must leave the original result or exception intact. *)
        let report () =
          try hook () with
          | Eio.Cancel.Cancelled _ -> ()
          | _ -> ()
        in
        match Eio_guard.execution_context () with
        | Eio_guard.Non_eio -> report ()
        | Eio_guard.Eio_fiber -> Eio.Cancel.protect report
  in
  Fun.protect ~finally:deliver (fun () -> f record)

(** Observability hook fired on every CAS retry inside [atomic_update*].
    The lock table is a single shared [Atomic.t]; under high fiber
    contention (many fibers concurrently calling [prune_stale_entries]
    / [get_entry] for different paths) the retry rate is the precise
    contention signal but was previously invisible.

    Default no-op; [masc_process] cannot depend on [Otel_metric_store]
    (sub-library boundary), so emission is wired from the [masc]
    root via this Atomic ref (mirrors [on_lock_attempt_fn] pattern). *)
let on_cas_retry_fn : (unit -> unit) Atomic.t =
  Atomic.make (fun () -> ())

let observe_cas_retry () =
  try (Atomic.get on_cas_retry_fn) ()
  with Eio.Cancel.Cancelled _ as e -> raise e | _ -> ()

let rec atomic_update atomic f =
  let old_val = Atomic.get atomic in
  let new_val = f old_val in
  if Atomic.compare_and_set atomic old_val new_val then ()
  else begin
    observe_cas_retry ();
    atomic_update atomic f
  end

let rec atomic_update_with_result atomic f =
  let old_val = Atomic.get atomic in
  let new_val, result = f old_val in
  if Atomic.compare_and_set atomic old_val new_val then result
  else begin
    observe_cas_retry ();
    atomic_update_with_result atomic f
  end

type lock_entry = {
  lock : Cross_context_mutex.t;
  active : int;   (** Number of fibers/threads currently holding or waiting on this mutex *)
}

type table_state = {
  version : int;
  entries : lock_entry SMap.t;
}

let table : table_state Atomic.t = Atomic.make { version = 0; entries = SMap.empty }

(* Bump the published version whenever the map shape or active count changes so
   a structural A -> B -> A cycle cannot satisfy a stale CAS with the old snapshot. *)
let publish_entries state entries =
  if entries == state.entries then state
  else { version = state.version + 1; entries }

(* Canonicalize the nearest existing ancestor directory and reattach any
   not-yet-created segments plus the leaf basename. Never call [realpath]
   on the target file itself so nonexistent paths do not fail and symlinked
   parent directories share one entry; leaf symlinks intentionally lock their
   own logical path (<leaf>.lock) rather than dereferencing the link target. *)
let canonical_table_key = Storage_lock_path.canonical

(** Reserve the lock entry for an already-canonicalized [path] via a pure CAS
    increment of [active]. *)
let get_entry_canonical path =
  let lock =
    atomic_update_with_result table (fun state ->
      match SMap.find_opt path state.entries with
      | Some entry ->
        let updated = { entry with active = entry.active + 1 } in
        let entries = SMap.add path updated state.entries in
        (publish_entries state entries, updated.lock)
      | None ->
        let entry =
          { lock = Cross_context_mutex.create ()
          ; active = 1
          }
        in
        let entries = SMap.add path entry state.entries in
        (publish_entries state entries, entry.lock))
  in
  (path, lock)

(** Reserve the lock entry for [raw_path] via a pure CAS increment of [active]. *)
let get_entry raw_path =
  get_entry_canonical (canonical_table_key raw_path)

(** Release a reservation on [path], evicting the entry when [active] reaches 0. *)
let release_entry path =
  atomic_update table (fun state ->
    match SMap.find_opt path state.entries with
    | None -> state
    | Some entry ->
      let entries =
        if entry.active <= 1
        then SMap.remove path state.entries
        else SMap.add path { entry with active = entry.active - 1 } state.entries
      in
      publish_entries state entries)

let run_blocking_lock_op f = Eio_guard.run_in_systhread ~label:"file-lock-op" f

(* Keep contention pacing shared with the existing lock retry helpers. *)
let retry_sleep_sec = 0.01
let wait_after_contention () = Eio_unix.sleep retry_sleep_sec

let rec openfile_no_eintr path mode perm =
  try Unix.openfile path mode perm with
  | Unix.Unix_error (Unix.EINTR, _, _) -> openfile_no_eintr path mode perm

let try_exclusive fd = Storage_file_lock.try_lock fd Exclusive

let default_attempts = 200

(* Account for every actual attempt. Never wait after the last failure.
   The caller may reopen a changed directory entry using the remaining
   budget. A failed admission has no surviving descriptor. A fiber gives the
   open and the first attempt to a system thread as one job, and each later
   attempt as another. *)
let acquire_retrying ~record ~lock_path ~open_file ~attempts ~pause ~current ~caller =
  let timeout ~source elapsed_s =
    record ~caller ~retries:attempts ~elapsed_s ~outcome:"timeout";
    raise (Flock_timeout { caller = source; path = lock_path; attempts })
  in
  let try_lock fd =
    if not (try_exclusive fd) then `Held
    else if current fd then `Current
    else `Stale_inode
  in
  let close_and_reraise fd exn =
    let bt = Printexc.get_raw_backtrace () in
    (try Unix.close fd with Unix.Unix_error _ -> ());
    Printexc.raise_with_backtrace exn bt
  in
  let rec open_next remaining spent =
    let fd, started, first =
      run_blocking_lock_op (fun () ->
        let fd = open_file () in
        let started = Monotonic_deadline.start () in
        match try_lock fd with
        | first -> fd, started, first
        | exception exn -> close_and_reraise fd exn)
    in
    let elapsed () = spent +. Monotonic_deadline.elapsed_seconds started in
    let rec settle left = function
      | `Current ->
          record ~caller ~retries:(attempts - left)
            ~elapsed_s:(elapsed ()) ~outcome:"acquired";
          `Current
      | `Stale_inode -> `Reopen (left - 1, elapsed ())
      | `Held ->
          if left <= 1 then timeout ~source:caller (elapsed ())
          else (
            pause ();
            settle (left - 1) (run_blocking_lock_op (fun () -> try_lock fd)))
    in
    match settle remaining first with
    | `Current -> fd
    | `Reopen (left, spent) ->
        Unix.close fd;
        if left = 0 then timeout ~source:(caller ^ ".stale_inode") spent;
        open_next left spent
    | exception exn -> close_and_reraise fd exn
  in
  open_next attempts 0.

let pause_before_retry clock () =
  match clock with
  | Some c -> Eio.Time.sleep c retry_sleep_sec
  | None ->
      match Eio_guard.execution_context () with
      | Eio_guard.Non_eio -> Unix.sleepf retry_sleep_sec
      | Eio_guard.Eio_fiber ->
          (try wait_after_contention () with Effect.Unhandled _ -> Eio.Fiber.yield ())

let check_cancellation () =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
  | Eio_guard.Non_eio -> ()

let release_flock_fd fd =
  (try Storage_file_lock.unlock fd with Unix.Unix_error _ -> ());
  Unix.close fd

let locked_fd_is_current ~lock_path fd =
  try
    let fd_stat = Unix.fstat fd in
    let path_stat = Unix.lstat lock_path in
    if path_stat.Unix.st_kind = Unix.S_LNK then
      raise (Unix.Unix_error (Unix.ELOOP, "lstat", lock_path))
    else if path_stat.Unix.st_kind <> Unix.S_REG || fd_stat.Unix.st_kind <> Unix.S_REG then
      raise (Unix.Unix_error (Unix.EINVAL, "lstat", lock_path))
    else
      fd_stat.Unix.st_dev = path_stat.Unix.st_dev
      && fd_stat.Unix.st_ino = path_stat.Unix.st_ino
      && fd_stat.Unix.st_nlink > 0
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> false

(* A FIFO at a sidecar path has no obligation to acquire a reader.
   Reach the descriptor checks even when the directory entry changes
   between the caller's observation and open. *)
let sidecar_flags = [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ]

let acquire_flock_fd ?clock ~record ~caller lock_path =
  check_cancellation ();
  let open_file () =
    let dir = Filename.dirname lock_path in
    if not (Sys.file_exists dir) then
      (try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    openfile_no_eintr lock_path sidecar_flags 0o600
  in
  acquire_retrying ~record ~lock_path ~open_file
    ~attempts:default_attempts ~pause:(pause_before_retry clock)
    ~current:(locked_fd_is_current ~lock_path) ~caller

(* [canonical_table_key] for a caller about to lock files: it asks the file
   system where the parent directory is, so a fiber gives it to a system
   thread. *)
let resolved_table_key path = run_blocking_lock_op (fun () -> canonical_table_key path)

let with_mutex_canonical canonical f =
  let key, lock = get_entry_canonical canonical in
  Common.protect ~module_name:"file_lock_eio" ~finally_label:"release_entry"
    ~finally:(fun () -> release_entry key)
    (fun () -> Cross_context_mutex.with_lock lock f)

(** Run [f] while holding only the cross-context per-path mutex.
    Use this for in-memory backends that need single-process fiber
    serialization but do not have a real filesystem artifact to flock. *)
let with_mutex path f =
  with_mutex_canonical (canonical_table_key path) f

let try_with_mutex path f =
  let key, lock = get_entry path in
  Common.protect ~module_name:"file_lock_eio" ~finally_label:"release_entry"
    ~finally:(fun () -> release_entry key)
    (fun () -> Cross_context_mutex.try_with_lock lock (fun () ->
      match Eio_guard.execution_context () with
      | Eio_guard.Eio_fiber -> Eio.Cancel.protect f
      | Eio_guard.Non_eio -> f ()))

let lock_suffix = Fs_compat.lock_suffix
let lock_file_path = Storage_lock_path.sidecar

let with_lock_canonical_observed ?clock ~caller canonical f =
  with_lock_observation @@ fun record ->
  with_mutex_canonical canonical (fun () ->
    let lock_path = lock_file_path canonical in
    let fd = acquire_flock_fd ?clock ~record ~caller lock_path in
    Fun.protect ~finally:(fun () -> release_flock_fd fd) (fun () ->
      check_cancellation ();
      f ()))

let with_lock_canonical ?clock canonical f =
  with_lock_canonical_observed ?clock ~caller:"File_lock_eio" canonical f

let with_lock ?clock path f =
  with_lock_canonical ?clock (resolved_table_key path) f

let unix_failure (error, operation, argument) =
  { error; operation; argument }

let close_fd_result fd =
  try
    Unix.close fd;
    Ok ()
  with
  | Unix.Unix_error (error, operation, argument) ->
    Error (unix_failure (error, operation, argument))

let release_durable_fd_result fd =
  let unlock =
    try
      Storage_file_lock.unlock fd;
      Ok ()
    with
    | Unix.Unix_error (error, operation, argument) ->
      Error (unix_failure (error, operation, argument))
  in
  let close = close_fd_result fd in
  match unlock, close with
  | Ok (), Ok () -> Ok ()
  | Error cause, Ok ()
  | Ok (), Error cause -> Error (cause, None)
  | Error cause, Error cleanup_failure -> Error (cause, Some cleanup_failure)

let protect_cleanup execution_context f =
  match execution_context with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect f
  | Eio_guard.Non_eio -> f ()

let close_fd_after_exception ~lock_path execution_context fd =
  match protect_cleanup execution_context (fun () -> close_fd_result fd) with
  | Ok () -> ()
  | Error failure ->
    Log.Misc.error
      "file_lock_eio: fd cleanup failed lock_path=%s operation=%s argument=%s error=%s"
      lock_path failure.operation failure.argument
      (Unix.error_message failure.error)

let release_fd_after_exception ~lock_path execution_context fd =
  match
    protect_cleanup execution_context (fun () -> release_durable_fd_result fd)
  with
  | Ok () -> ()
  | Error (failure, cleanup_failure) ->
    Log.Misc.error
      "file_lock_eio: lock cleanup failed lock_path=%s operation=%s argument=%s error=%s%s"
      lock_path failure.operation failure.argument
      (Unix.error_message failure.error)
      (match cleanup_failure with
       | None -> ""
       | Some cleanup ->
         Printf.sprintf " cleanup_operation=%s cleanup_argument=%s cleanup_error=%s"
           cleanup.operation cleanup.argument
           (Unix.error_message cleanup.error))

let durable_lock_error ?cleanup_failure ~lock_path ~phase cause =
  { lock_path; phase; cause; cleanup_failure }

let open_durable_lock_file ~execution_context lock_path =
  let opened_fd = Atomic.make None in
  let result =
    try
      Ok
        (let fd =
           openfile_no_eintr lock_path sidecar_flags 0o600
         in
         Atomic.set opened_fd (Some fd);
         fd)
    with
    | Unix.Unix_error (error, operation, argument) ->
      Error (unix_failure (error, operation, argument))
    | exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      Option.iter
        (close_fd_after_exception ~lock_path execution_context)
        (Atomic.exchange opened_fd None);
      Printexc.raise_with_backtrace exn backtrace
  in
  Atomic.set opened_fd None;
  result

let try_process_lock fd ~process_lock_held =
  try
    let acquired = try_exclusive fd in
    if acquired then Atomic.set process_lock_held true;
    Ok acquired
  with
  | Unix.Unix_error (error, operation, argument) ->
    Error (unix_failure (error, operation, argument))

let verify_locked_fd_matches_path ~lock_path fd =
  try
    let fd_stat = Unix.fstat fd in
    let path_stat = Unix.lstat lock_path in
    if path_stat.Unix.st_kind = Unix.S_LNK
    then Error (unix_failure (Unix.ELOOP, "lstat", lock_path))
    else if path_stat.Unix.st_kind <> Unix.S_REG
            || fd_stat.Unix.st_kind <> Unix.S_REG
    then Error (unix_failure (Unix.EINVAL, "lstat", lock_path))
    else if fd_stat.Unix.st_dev = path_stat.Unix.st_dev
            && fd_stat.Unix.st_ino = path_stat.Unix.st_ino
            && fd_stat.Unix.st_nlink > 0
    then Ok `Current
    else Ok `Stale_inode
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok `Stale_inode
  | Unix.Unix_error (error, operation, argument) ->
    Error (unix_failure (error, operation, argument))
;;

(* What one attempt at an open lock file found. *)
type durable_attempt =
  | Held
  | Locked of [ `Current | `Stale_inode ]

let acquire_durable_flock ~record ~execution_context lock_path =
  let rec acquire_current_inode retries spent =
    let process_lock_held = Atomic.make false in
    (* Verify the locked descriptor still matches the current directory
       entry at [lock_path]. If another process unlinked the stale lock
       file after our open and before our lock, release this unlinked
       inode and re-open so mutual exclusion converges on one inode. *)
    let verify fd =
      Result.map (fun found -> Locked found) (verify_locked_fd_matches_path ~lock_path fd)
    in
    let attempt fd =
      Result.bind (try_process_lock fd ~process_lock_held) (function
        | true -> verify fd
        | false -> Ok Held)
    in
    let first_attempt fd =
      match execution_context with
      | Eio_guard.Eio_fiber -> attempt fd
      | Eio_guard.Non_eio ->
        (match Storage_file_lock.lock fd Exclusive with
         | () ->
           Atomic.set process_lock_held true;
           verify fd
         | exception Unix.Unix_error (error, operation, argument) ->
           Error (unix_failure (error, operation, argument)))
    in
    let give_back_after_exception execution_context fd =
      if Atomic.get process_lock_held
      then release_fd_after_exception ~lock_path execution_context fd
      else close_fd_after_exception ~lock_path execution_context fd
    in
    (* A free lock takes four calls into the kernel. A fiber gives them to a
       system thread as one job, where no Eio operation may run: the cleanup
       inside it is the one for a caller outside Eio. *)
    let opened =
      run_blocking_lock_op (fun () ->
        open_durable_lock_file ~execution_context:Eio_guard.Non_eio lock_path
        |> Result.map (fun fd ->
          let started_at = Monotonic_deadline.start () in
          match first_attempt fd with
          | found -> fd, started_at, found
          | exception exn ->
            let backtrace = Printexc.get_raw_backtrace () in
            give_back_after_exception Eio_guard.Non_eio fd;
            Printexc.raise_with_backtrace exn backtrace))
    in
    match opened with
    | Error cause ->
      Error (durable_lock_error ~lock_path ~phase:Open_lock_file cause)
    | Ok (fd, started_at, found) ->
      let rec settle retries = function
        | Ok Held ->
          (* Record locks expose no readiness source to Eio. Pace unbounded
             cancellable retries with [retry_sleep_sec] on Eio Unix (falling
             back to [Fiber.yield] on non-Unix mock schedulers) so cross-process
             contention never spins a domain at 100% CPU while imposing no attempt
             cap or wall-clock timeout. *)
          pause_before_retry None ();
          settle (retries + 1) (run_blocking_lock_op (fun () -> attempt fd))
        | Ok (Locked found) ->
          (* The job does not hear a cancellation that came while it ran. *)
          check_cancellation ();
          retries, Ok found
        | Error cause ->
          if Atomic.get process_lock_held then check_cancellation ();
          retries, Error cause
      in
      let retries, settled =
        match settle retries found with
        | settled -> settled
        | exception exn ->
          let backtrace = Printexc.get_raw_backtrace () in
          give_back_after_exception execution_context fd;
          Printexc.raise_with_backtrace exn backtrace
      in
      (match settled with
       | Ok `Current ->
         (match execution_context with
          | Eio_guard.Eio_fiber ->
              record ~caller:"File_lock_eio.durable" ~retries
                ~elapsed_s:(spent +. Monotonic_deadline.elapsed_seconds started_at)
                ~outcome:"acquired"
          | Eio_guard.Non_eio -> ());
         Ok fd
       | Ok `Stale_inode ->
         let spent = spent +. Monotonic_deadline.elapsed_seconds started_at in
         release_fd_after_exception ~lock_path execution_context fd;
         check_cancellation ();
         acquire_current_inode (retries + 1) spent
       | Error cause ->
         let cleanup_failure =
           protect_cleanup execution_context (fun () ->
             if Atomic.get process_lock_held
             then
               (match release_durable_fd_result fd with
                | Ok () -> None
                | Error (failure, _) -> Some failure)
             else
               (match close_fd_result fd with
                | Ok () -> None
                | Error failure -> Some failure))
         in
         Error
           (durable_lock_error
              ?cleanup_failure
              ~lock_path
              ~phase:Acquire_process_lock
              cause))
  in
  acquire_current_inode 0 0.

type 'a durable_lock_observation =
  | Lock_not_acquired of durable_lock_error
  | Body_completed of
      { value : 'a
      ; release_error : durable_lock_error option
      }

let release_durable_lock_result ~lock_path fd =
  match release_durable_fd_result fd with
  | Ok () -> Ok ()
  | Error (cause, cleanup_failure) ->
    Error
      (durable_lock_error
         ?cleanup_failure
         ~lock_path
         ~phase:Release_process_lock
         cause)
;;

(* Run [f] holding the process lock on [fd], then release it. *)
let run_admitted ~release_fd ~lock_path execution_context fd f =
  let admitted () =
    let body =
      match f () with
      | value -> `Returned value
      | exception exn -> `Raised (exn, Printexc.get_raw_backtrace ()) (* Exception is stashed as `Raised and re-raised with its backtrace on both consuming arms; release failure never replaces it. *)
    in
    let release = release_fd fd in
    match body, release with
    | `Returned value, Ok () ->
      Body_completed { value; release_error = None }
    | `Returned value, Error error ->
      Body_completed
        { value
        ; release_error = Some error
        }
    | `Raised (exn, backtrace), Ok () ->
      Printexc.raise_with_backtrace exn backtrace
    | `Raised (exn, backtrace), Error error ->
      let release_failure = error.cause in
      Log.Misc.error
        "file_lock_eio: release failed during body exception lock_path=%s operation=%s argument=%s error=%s%s"
        lock_path release_failure.operation release_failure.argument
        (Unix.error_message release_failure.error)
        (match error.cleanup_failure with
         | None -> ""
         | Some cleanup ->
           Printf.sprintf
             " cleanup_operation=%s cleanup_argument=%s cleanup_error=%s"
             cleanup.operation cleanup.argument
             (Unix.error_message cleanup.error));
      Printexc.raise_with_backtrace exn backtrace
  in
  protect_cleanup execution_context admitted

let with_durable_lock_observed_with ~release_fd ~lock_path f =
  with_lock_observation @@ fun record ->
  with_mutex_canonical (resolved_table_key lock_path) (fun () ->
    let execution_context = Eio_guard.execution_context () in
    match acquire_durable_flock ~record ~execution_context lock_path with
    | Error error -> Lock_not_acquired error
    | Ok fd -> run_admitted ~release_fd ~lock_path execution_context fd f)

type 'a durable_lock_attempt =
  | Lock_held_elsewhere
  | Lock_attempted of 'a durable_lock_observation

let try_with_durable_lock_observed ~lock_path f =
  let key, lock = get_entry lock_path in
  Common.protect ~module_name:"file_lock_eio" ~finally_label:"release_entry"
    ~finally:(fun () -> release_entry key)
    (fun () ->
      match Cross_context_mutex.try_with_lock lock (fun () ->
        let execution_context = Eio_guard.execution_context () in
        let rec try_current_inode attempts_left =
          match open_durable_lock_file ~execution_context lock_path with
          | Error cause ->
            Lock_attempted (Lock_not_acquired
              (durable_lock_error ~lock_path ~phase:Open_lock_file cause))
          | Ok fd ->
            let process_lock_held = Atomic.make false in
            let attempt =
              match try_process_lock fd ~process_lock_held with
              | attempt -> attempt
              | exception exn ->
                let backtrace = Printexc.get_raw_backtrace () in
                if Atomic.get process_lock_held
                then release_fd_after_exception ~lock_path execution_context fd
                else close_fd_after_exception ~lock_path execution_context fd;
                Printexc.raise_with_backtrace exn backtrace
            in
            match attempt with
            | Ok true ->
              (match verify_locked_fd_matches_path ~lock_path fd with
               | Ok `Current ->
                 Lock_attempted (run_admitted
                   ~release_fd:(release_durable_lock_result ~lock_path) ~lock_path execution_context fd f)
               | Ok `Stale_inode ->
                 release_fd_after_exception ~lock_path execution_context fd;
                 if attempts_left <= 0
                 then Lock_held_elsewhere
                 else try_current_inode (attempts_left - 1)
               | Error cause ->
                 let cleanup_failure =
                   match protect_cleanup execution_context (fun () -> release_durable_fd_result fd) with
                   | Ok () -> None
                   | Error (failure, _) -> Some failure
                 in
                 Lock_attempted (Lock_not_acquired
                   (durable_lock_error ?cleanup_failure ~lock_path ~phase:Acquire_process_lock cause)))
            | Ok false ->
              close_fd_after_exception ~lock_path execution_context fd;
              Lock_held_elsewhere
            | Error cause ->
              let cleanup_failure =
                match protect_cleanup execution_context (fun () -> close_fd_result fd) with
                | Ok () -> None
                | Error failure -> Some failure
              in
              Lock_attempted (Lock_not_acquired
                (durable_lock_error ?cleanup_failure ~lock_path ~phase:Acquire_process_lock cause))
        in
        try_current_inode 8)
      with
      | Some attempt -> attempt
      | None -> Lock_held_elsewhere)

let with_durable_lock_observed ~lock_path f =
  with_durable_lock_observed_with
    ~release_fd:(release_durable_lock_result ~lock_path)
    ~lock_path
    f
;;

let with_durable_lock ~lock_path f =
  match with_durable_lock_observed ~lock_path f with
  | Lock_not_acquired error -> Error error
  | Body_completed { value; release_error = None } -> Ok value
  | Body_completed { release_error = Some error; _ } -> Error error
;;

type stale_lock_cleanup =
  | Stale_lock_removed
  | Stale_lock_kept_target_present
  | Stale_lock_kept_held
  | Stale_lock_already_absent
  | Stale_lock_cleanup_failed of string

external try_lock_fd_exclusive_all_raw : Unix.file_descr -> bool
  = "masc_try_lock_fd_exclusive_all"
external unlock_fd_all_raw : Unix.file_descr -> unit
  = "masc_unlock_fd_all"

let unlink_if_unheld ~lock_path ~target_absent =
  if not (target_absent ())
  then Stale_lock_kept_target_present
  else (
    Storage_lock_path.with_sidecar_mutexes ~try_with:try_with_mutex
      ~busy:Stale_lock_kept_held lock_path (fun () ->
        if not (target_absent ())
        then Stale_lock_kept_target_present
        else (
          match Unix.lstat lock_path with
          | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Stale_lock_already_absent
          | exception Unix.Unix_error (error, operation, argument) ->
            Stale_lock_cleanup_failed
              (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))
          | lstat_before when lstat_before.Unix.st_kind <> Unix.S_REG ->
            Stale_lock_cleanup_failed "lock path is not a regular file"
          | lstat_before ->
            (match
               openfile_no_eintr lock_path [ Unix.O_WRONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0
             with
             | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Stale_lock_already_absent
             | exception Unix.Unix_error (error, operation, argument) ->
               Stale_lock_cleanup_failed
                 (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))
             | fd ->
               let os_lock_held = ref false in
               Fun.protect
                 ~finally:(fun () ->
                   if !os_lock_held
                   then (try unlock_fd_all_raw fd with Unix.Unix_error _ -> ());
                   try Unix.close fd with Unix.Unix_error _ -> ())
                 (fun () ->
                    match Unix.fstat fd with
                    | exception Unix.Unix_error (error, operation, argument) ->
                      Stale_lock_cleanup_failed
                        (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))
                    | fstat_open
                      when fstat_open.Unix.st_kind <> Unix.S_REG
                           || fstat_open.Unix.st_dev <> lstat_before.Unix.st_dev
                           || fstat_open.Unix.st_ino <> lstat_before.Unix.st_ino ->
                      Stale_lock_cleanup_failed "lock file identity changed before lock check"
                    | _ ->
                      (* Acquire an OS lock that excludes BOTH BSD [flock(2)] (used by
                         liveness/stage locks) AND POSIX [fcntl]/[lockf(3)] holders
                         across macOS/BSD and Linux without self-conflicting on BSD
                         unified vnode lock tables. *)
                      (match try_lock_fd_exclusive_all_raw fd with
                       | exception Unix.Unix_error (error, operation, argument) ->
                         Stale_lock_cleanup_failed
                           (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))
                       | false -> Stale_lock_kept_held
                       | true ->
                         os_lock_held := true;
                         if not (target_absent ())
                         then Stale_lock_kept_target_present
                         else (
                           match Unix.lstat lock_path with
                           | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
                             Stale_lock_already_absent
                           | exception Unix.Unix_error (error, operation, argument) ->
                             Stale_lock_cleanup_failed
                               (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))
                           | lstat_after
                             when lstat_after.Unix.st_kind <> Unix.S_REG
                                  || lstat_after.Unix.st_dev <> lstat_before.Unix.st_dev
                                  || lstat_after.Unix.st_ino <> lstat_before.Unix.st_ino ->
                             Stale_lock_cleanup_failed "lock file identity changed before unlink"
                           | _ ->
                             (match Unix.unlink lock_path with
                              | () -> Stale_lock_removed
                              | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
                                Stale_lock_already_absent
                              | exception Unix.Unix_error (error, operation, argument) ->
                                Stale_lock_cleanup_failed
                                  (Printf.sprintf
                                     "%s(%s): %s"
                                     operation
                                     argument
                                     (Unix.error_message error))))))))))
;;

module For_testing = struct
  let holders_and_waiters ~lock_path =
    let key = canonical_table_key lock_path in
    match SMap.find_opt key (Atomic.get table).entries with
    | None -> 0
    | Some entry -> entry.active

  let with_durable_lock_observed_with_release_failure
      ~release_failure
      ~lock_path
      f =
    let release_fd fd =
      match release_durable_lock_result ~lock_path fd with
      | Error error -> Error error
      | Ok () -> Error release_failure
    in
    with_durable_lock_observed_with ~release_fd ~lock_path f
  ;;
end

external try_open_liveness_raw : string -> Unix.file_descr option
  = "masc_try_open_liveness_lock"

let acquire_liveness_lock ~sw ~lock_path =
  Eio.Cancel.protect (fun () ->
    Eio.Switch.check sw;
    let acquired =
      try Ok (run_blocking_lock_op (fun () -> try_open_liveness_raw lock_path)) with
      | Unix.Unix_error (error, operation, argument) ->
        Error (durable_lock_error ~lock_path ~phase:Open_lock_file
          (unix_failure (error, operation, argument))) in
    match acquired with
    | Error error -> Error error
    | Ok None -> Error (durable_lock_error ~lock_path ~phase:Acquire_process_lock
        (unix_failure (Unix.EAGAIN, "flock", lock_path)))
    | Ok (Some fd) ->
      let descriptor = Atomic.make (Some fd) in
      let release () =
        match Atomic.exchange descriptor None with
        | None -> ()
        | Some fd ->
          (match close_fd_result fd with
           | Ok () -> ()
           | Error cause -> Log.Misc.error "liveness lock release failed: %s"
               (durable_lock_error_to_string
                 (durable_lock_error ~lock_path ~phase:Release_process_lock cause))) in
      match Eio.Switch.on_release sw release with
      | () -> Ok ()
      | exception exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        release ();
        Printexc.raise_with_backtrace exn backtrace)

type 'a liveness_claim = Held_elsewhere | Claimed of 'a

let try_with_liveness_lock ~lock_path f =
  let opened =
    try
      (try Unix.close (Unix.openfile lock_path
         [Unix.O_CLOEXEC; Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY] 0o600)
       with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      Ok ()
    with Unix.Unix_error (error, fn, arg) ->
      Error (durable_lock_error ~lock_path ~phase:Open_lock_file (unix_failure (error,fn,arg)))
  in
  match opened with
  | Error _ as error -> error
  | Ok () -> (match Eio_guard.execution_context () with
    | Eio_guard.Non_eio ->
        let attempt = try Ok (try_open_liveness_raw lock_path) with
          | Unix.Unix_error (error, fn, arg) ->
              Error (durable_lock_error ~lock_path ~phase:Open_lock_file (unix_failure (error,fn,arg))) in
        (match attempt with
         | Error _ as error -> error
         | Ok None -> Ok Held_elsewhere
         | Ok (Some fd) ->
             Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Ok (Claimed (f ()))))
    | Eio_guard.Eio_fiber -> Eio.Switch.run (fun sw ->
      match acquire_liveness_lock ~sw ~lock_path with
      | Error error when error.phase = Acquire_process_lock
            && (error.cause.error = Unix.EAGAIN || error.cause.error = Unix.EWOULDBLOCK) ->
          Ok Held_elsewhere
      | Error _ as error -> error
      | Ok () -> Ok (Claimed (f ()))))
