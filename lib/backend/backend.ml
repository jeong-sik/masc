(** Backend: OCaml 5.x Eio-native storage backend

    Direct-style async I/O using Eio:
    - Eio.Path for file operations
    - Eio.Mutex for concurrency control

    Values are stored and read as given.
*)

(** {1 Types} *)

(* Types are shared with Backend_memory via Backend_types
   to avoid circular dependency. Re-exported here for API compatibility. *)
include Backend_types

open Result.Syntax

(** {1 FileSystem Backend (Eio)} *)

module FileSystem = struct
  (** Number of striped locks for write serialisation.
      64 stripes means up to 64 concurrent writers on disjoint keys,
      reducing lock contention from O(K) keeper serialisation to
      O(K/64) average wait. *)
  let num_stripes = 64

  type t = {
    config: config;
    fs: Eio.Fs.dir_ty Eio.Path.t;
    mutexes: Eio.Mutex.t array;
    clock: float Eio.Time.clock_ty Eio.Resource.t option;
  }

  let stripe_for_key t key =
    t.mutexes.(Hashtbl.hash key mod Array.length t.mutexes)

  (** {2 Mutex contention observers}

      Hooks for write-mutex contention metrics.  Default is a no-op
      so [masc_backend] does not depend on [Otel_metric_store] at link time;
      the main library wires Otel_metric_store histograms via
      [set_mutex_observers] at startup.

      Observers run *outside* the critical section to avoid nested
      locking against [Otel_metric_store]'s internal Stdlib.Mutex. *)

  let mutex_acquire_observer
    : (op:string -> seconds:float -> unit) ref =
    ref (fun ~op:_ ~seconds:_ -> ())

  let mutex_held_observer
    : (op:string -> seconds:float -> unit) ref =
    ref (fun ~op:_ ~seconds:_ -> ())

  let set_mutex_observers ~acquire ~held =
    mutex_acquire_observer := acquire;
    mutex_held_observer := held

  let notify_mutex_observer ~kind observer ~op ~seconds =
    try observer ~op ~seconds
    with
    | Eio.Cancel.Cancelled _ as e ->
      Printexc.raise_with_backtrace e (Printexc.get_raw_backtrace ())
    | exn ->
      Log.legacy_traceln ~level:Log.Debug ~module_name:"Backend"
        (Printf.sprintf
           "[DEBUG] backend mutex %s observer failed for op=%s: %s"
           kind op (Printexc.to_string exn))

  (** Wrap a write critical section with acquire/held observers.

      Acquire latency is measured as [now - call_start]; held latency
      as [now - mutex_acquired].  Observers run after the lock is
      released, so they cannot extend the critical section even if
      the underlying Otel_metric_store implementation contends on its own
      mutex. *)
  let with_observed_mutex ~op ~key t f =
    let mutex = stripe_for_key t key in
    let started = Time_compat.now () in
    let acquired = ref false in
    let acquire_seconds = ref 0.0 in
    let held_seconds = ref 0.0 in
    Fun.protect
      ~finally:(fun () ->
        if not !acquired then acquire_seconds := Time_compat.now () -. started;
        notify_mutex_observer ~kind:"acquire" !mutex_acquire_observer
          ~op ~seconds:!acquire_seconds;
        notify_mutex_observer ~kind:"held" !mutex_held_observer
          ~op ~seconds:!held_seconds)
      (fun () ->
        Eio.Mutex.use_rw ~protect:true mutex (fun () ->
          let acquired_at = Time_compat.now () in
          acquired := true;
          acquire_seconds := acquired_at -. started;
          Fun.protect
            ~finally:(fun () ->
              held_seconds := Time_compat.now () -. acquired_at)
            f))

  (** Create a new FileSystem backend *)
  let create ~fs ?clock config =
    let path = Eio.Path.(fs / config.base_path) in
    (* Ensure base directory exists *)
    (try Eio.Path.mkdirs ~exists_ok:true ~perm:0o700 path
     with Eio.Cancel.Cancelled _ as e -> raise e
        | e ->
            Log.legacy_traceln ~level:Log.Warn ~module_name:"Backend"
              (Printf.sprintf "[WARN] mkdirs base failed: %s"
                 (Printexc.to_string e)));
    {
      config;
      fs = path;
      mutexes = Array.init num_stripes (fun _ -> Eio.Mutex.create ());
      clock;
    }

  (** {2 Key Validation} *)

  module Key = Backend_file_key

  type access = Prefix | Read | Write | Atomic_update

  let validate access key =
    if String.length key = 0 then
      Error (InvalidKey "Empty key not allowed")
    else if String.contains key '\x00' then
      Error (InvalidKey "NUL byte not allowed")
    else if String.contains key '/' then
      Error (InvalidKey "Slash not allowed (use ':' as separator)")
    else if key.[0] = ':' then
      Error (InvalidKey "Key cannot start with ':'")
    else if String.ends_with ~suffix:":" key then
      Error (InvalidKey "Key cannot end with ':'")
    else
      (* Check segments *)
      let segments = String.split_on_char ':' key in
      let rec check_segments = function
        | [] ->
            (match Key.classify key, access with
             | Staging, _ -> Error (InvalidKey "Reserved atomic temp key suffix")
             | (Sidecar | Fence), (Write | Atomic_update) | Fence, Read ->
                 Error (InvalidKey "Reserved storage key")
             | Lease, Atomic_update ->
                 (* The sidecar for [locks:job] would collide with a lease
                    record named [job.lock]. Lease mutations use fences. *)
                 Error (InvalidKey "Atomic update cannot create a sidecar in the lease namespace")
             | Payload, _ | Lease, (Prefix | Read | Write)
             | Sidecar, (Prefix | Read) | Fence, Prefix -> Ok key)
        | seg :: rest ->
            if seg = "" then
              Error (InvalidKey "Consecutive colons not allowed")
            else if seg = "." || seg = ".." then
              Error (InvalidKey "Path traversal detected")
            else if String.starts_with seg ~prefix:".." then
              Error (InvalidKey "Path traversal detected")
            else
              (* Blocklist: reject only dangerous characters, allow UTF-8 *)
              let has_dangerous = String.exists (fun c ->
                let code = Char.code c in
                code = 0 || code < 32 ||       (* null/control chars *)
                c = '/' || c = '\\' ||         (* path separators *)
                c = ':' ||                     (* key separator *)
                c = '*' || c = '?' ||          (* wildcards *)
                c = '"' || c = '\'' ||         (* quotes *)
                c = '<' || c = '>' || c = '|'  (* shell metacharacters *)
              ) seg in
              if has_dangerous then
                Error (InvalidKey (Printf.sprintf "Invalid character in key segment '%s'" seg))
              else
                check_segments rest
      in
      check_segments segments

  let validate_key = validate Write

  let key_to_path ?(access = Write) t key =
    let* key = validate access key in
    Ok Eio.Path.(t.fs / Key.relative_path key)

  (** Run a blocking file operation on a system thread of the host domain;
      a caller outside Eio runs it inline. *)
  let run_blocking_file_op f =
    Systhread_host.run ~label:"backend-blocking-io" f

  let release_sidecar_lock_fd lock_fd =
    (try Unix.lockf lock_fd Unix.F_ULOCK 0 with Unix.Unix_error _ -> ());
    (try Unix.close lock_fd with Unix.Unix_error _ -> ())

  (* Acquire a non-blocking [F_TLOCK] on the [.lock] sidecar without dispatching
     to [Systhread_host.run] while holding the in-process mutex (avoiding
     systhread-pool starvation). Contention waits cooperatively via Eio clock. *)
  let acquire_sidecar_lock_fd ?clock ~lock_path ~open_flags () =
    let max_attempts = 100 in
    let rec try_tlock fd =
      try
        Unix.lockf fd Unix.F_TLOCK 0;
        true
      with
      | Unix.Unix_error (Unix.EINTR, _, _) -> try_tlock fd
      | Unix.Unix_error ((Unix.EAGAIN | Unix.EACCES), _, _) -> false
    in
    let rec acquire_loop fd started_at attempts_left =
      if attempts_left <= 0 then (
        let elapsed_s = max 0.0 (Time_compat.now () -. started_at) in
        (try
           (Atomic.get File_lock_eio.on_lock_attempt_fn)
             ~caller:"backend_eio"
             ~retries:max_attempts
             ~elapsed_s
             ~outcome:"timeout"
         with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | _ -> ());
        raise
          (File_lock_eio.Flock_timeout
             { caller = "backend_eio"; path = lock_path; attempts = max_attempts }))
      else if try_tlock fd then (
        Eio.Fiber.check ();
        let elapsed_s = max 0.0 (Time_compat.now () -. started_at) in
        (try
           (Atomic.get File_lock_eio.on_lock_attempt_fn)
             ~caller:"backend_eio"
             ~retries:(max_attempts - attempts_left)
             ~elapsed_s
             ~outcome:"acquired"
         with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | _ -> ());
        fd)
      else (
        (match clock with
         | Some c -> Eio.Time.sleep c 0.01
         | None -> File_lock_eio.wait_after_contention ());
        acquire_loop fd started_at (attempts_left - 1))
    in
    let rec open_no_eintr () =
      try Unix.openfile lock_path open_flags 0o600 with
      | Unix.Unix_error (Unix.EINTR, _, _) -> open_no_eintr ()
    in
    let fd = open_no_eintr () in
    let started_at = Time_compat.now () in
    try acquire_loop fd started_at max_attempts with
    | exn ->
      let bt = Printexc.get_raw_backtrace () in
      release_sidecar_lock_fd fd;
      Printexc.raise_with_backtrace exn bt

  let with_locked_rw_fd ?clock path_str f =
    let canonical_path =
      run_blocking_file_op (fun () -> File_lock_eio.canonical_table_key path_str)
    in
    let lock_path = File_lock_eio.lock_file_path canonical_path in
    let rec open_data_no_eintr () =
      try
        Unix.openfile canonical_path
          [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] 0o600
      with
      | Unix.Unix_error (Unix.EINTR, _, _) -> open_data_no_eintr ()
    in
    File_lock_eio.with_mutex_canonical canonical_path (fun () ->
      let lock_fd =
        acquire_sidecar_lock_fd ?clock ~lock_path
          ~open_flags:[ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_CLOEXEC ] ()
      in
      Fun.protect
        ~finally:(fun () -> release_sidecar_lock_fd lock_fd)
        (fun () ->
          let data_fd = open_data_no_eintr () in
          Fun.protect
            ~finally:(fun () ->
              try Unix.close data_fd with Unix.Unix_error _ -> ())
            (fun () -> f data_fd)))

  (** Write all bytes to fd, retrying on partial writes and EINTR.
      Raises [Unix.Unix_error] if a zero-length write occurs (disk full). *)
  let write_all_substring fd s ofs len =
    let rec loop ofs remaining =
      if remaining > 0 then
        match Unix.write_substring fd s ofs remaining with
        | 0 ->
            raise (Unix.Unix_error (Unix.EIO, "write_all_substring", "zero-length write"))
        | written -> loop (ofs + written) (remaining - written)
        | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop ofs remaining
    in
    loop ofs len

  (** {2 Core Operations} *)

  let _ensure_parent_dir ?(log_errors = false) path =
    match Eio.Path.split path with
    | Some (parent, _) ->
        (try Eio.Path.mkdirs ~exists_ok:true ~perm:0o700 parent
         with Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
              if log_errors then
                Log.legacy_traceln ~level:Log.Warn ~module_name:"Backend"
                  (Printf.sprintf "[WARN] mkdirs failed: %s"
                     (Printexc.to_string exn))
              else
                raise exn)
    | None -> ()

  (* eio_posix issues regular-file writev on the calling scheduler thread.
     Keep path resolution and lifetime under the original capability/switch,
     but pin its descriptor while the blocking payload write runs elsewhere.
     Systhread_host.run joins the job before returning; no descriptor, rename
     or temporary-file cleanup can race an abandoned payload writer. *)
  let write_payload ~capture_version flow content =
    match Eio_unix.Resource.fd_opt flow with
    | None -> Eio.Flow.copy_string content flow; None
    | Some fd ->
      Systhread_host.run ~label:"backend-save-payload" (fun () ->
        Eio_unix.Fd.use_exn "backend-save-payload" fd (fun unix_fd ->
          write_all_substring unix_fd content 0 (String.length content);
          if capture_version then
            (try Some (File_version_cache.version_of_stats (Unix.fstat unix_fd))
             with Unix.Unix_error _ -> None)
          else None))

  let save_payload path content =
    Eio.Path.with_open_out ~create:(`Or_truncate 0o600) path (fun flow ->
      ignore (write_payload ~capture_version:false flow content))

  let next_replacement = Atomic.make 0

  let is_legacy_file path =
    let stat = Eio.Path.stat ~follow:false path in
    stat.kind = `Regular_file && stat.nlink = 1L

  (* A legacy payload can have the name used by a sidecar. Opening and
     closing a busy lock file could release our process's fcntl lock. Take
     both possible mutex names in each registry, without waiting on a
     caller that may itself already own the target. *)
  let read_sidecar path read =
    match Eio.Path.native path with
    | None -> Error (IOError "cannot establish sidecar ownership")
    | Some native ->
        let load_legacy () =
          if is_legacy_file path then read ()
          else Error (InvalidKey "Cannot establish a single owner for this sidecar")
        in
        Eio.Fiber.check ();
        let result =
          Storage_lock_path.with_sidecar_mutexes ~try_with:File_lock_eio.try_with_mutex
            ~busy:(Error (IOError "storage sidecar in use")) native load_legacy
        in
        (* File_lock_eio defers cancellation through descriptor close. *)
        Eio.Fiber.check ();
        result

  (** Get value by key.

      Ordinary payload reads run lock-free. Writers in this module go through a sibling
      [.tmp-atomic] file and [Eio.Path.rename] into place (see [set] and
      [set_if_not_exists] below). Because POSIX rename is atomic, a
      concurrent reader either observes the old inode or the new one —
      never a partial/truncated payload. Holding [t.mutex] here would only
      serialise readers against unrelated writers without buying any extra
      atomicity, and would queue dashboard reads behind every keeper's
      write cycle. *)
  let get t key =
    let* path = key_to_path ~access:Read t key in
    let read () = Ok (Eio.Path.load path) in
    try
      match Key.classify key with
      | Sidecar -> read_sidecar path read
      | Payload | Lease -> read ()
      | Fence | Staging -> Error (InvalidKey "Reserved storage key")
    with
    | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) ->
        Error (NotFound key)
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
        Error (IOError (Printexc.to_string exn))

  (** Set value.

      Writes go through a sibling [.tmp-atomic] file and are then
      [Eio.Path.rename]d into place. Without this indirection a reader
      that opens the target file while [Eio.Path.save ~Or_truncate] is
      still streaming bytes observes a truncated payload — that was the
      source of the [JSON parse error: Unexpected end of input] storm
      on [backlog.json] (62 occurrences in one hour, 2026-04-18) that
      dropped the stale-claims GC into its read-failure skip branch
      and blocked claim lifecycle transitions.

      The mutex inside [t] already serialises writers against each
      other; this change adds atomicity against concurrent readers. *)
  let set_payload ~capture_version t key value =
    with_observed_mutex ~op:"set" ~key t (fun () ->
      let* safe_key = validate_key key in
      let path_part = Key.relative_path safe_key in
      let path = Eio.Path.(t.fs / path_part) in
      let rec replace () =
        (* Separate backend instances may write the same key. The version
           receipt must identify a file only this writer supplied bytes to. *)
        let tmp, create =
          if capture_version then
            let name = Printf.sprintf ".%d-%d%s" (Unix.getpid ())
                (Atomic.fetch_and_add next_replacement 1) Key.staging_suffix in
            Filename.concat (Filename.dirname path_part) name, `Exclusive 0o600
          else path_part ^ Key.staging_suffix, `Or_truncate 0o600
        in
        let tmp_path = Eio.Path.(t.fs / tmp) in
        let opened = ref false in
        match
          let version = Eio.Path.with_open_out ~create tmp_path (fun flow ->
            opened := true;
            write_payload ~capture_version flow value) in
          Eio.Path.rename tmp_path path;
          version
        with
        | version -> version
        | exception Eio.Io (Eio.Fs.E (Eio.Fs.Already_exists _), _)
          when capture_version && not !opened -> replace ()
        | exception exn ->
          let bt = Printexc.get_raw_backtrace () in
          if !opened then
            Eio.Cancel.protect (fun () ->
              try Eio.Path.unlink tmp_path with
              | Eio.Cancel.Cancelled _ as e -> raise e
              | cleanup -> Log.Backend.warn "backend atomic write: unlink tmp failed: %s"
                             (Printexc.to_string cleanup));
          Printexc.raise_with_backtrace exn bt
      in
      try
        _ensure_parent_dir ~log_errors:true path;
        let version = replace () in
        Ok version
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Error (IOError (Printexc.to_string exn)))

  let set t key value =
    Stdlib.Result.map (fun _ -> ()) (set_payload ~capture_version:false t key value)

  let set_with_file_version t key value = set_payload ~capture_version:true t key value

  (** Delete key *)
  let delete t key =
    with_observed_mutex ~op:"delete" ~key t (fun () ->
      let* path = key_to_path t key in
      try
        Eio.Path.unlink path;
        Ok ()
      with
      | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) ->
          Error (NotFound key)
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
          Error (IOError (Printexc.to_string exn))
    )

  let validate_prefix prefix =
    if prefix = "" then
      Ok ()
    else
      let len = String.length prefix in
      let key =
        if prefix.[len - 1] = ':' then
          String.sub prefix 0 (len - 1)
        else
          prefix
      in
      let* _ = validate Prefix key in
      Ok ()

  (* The final partial segment selects children of the scan root. Do this
     before inspecting each entry so an unrelated subtree costs no stats. *)
  let prefix_scan_root t prefix =
    match String.rindex_opt prefix ':' with
    | None -> t.fs, "", prefix
    | Some separator ->
        let parent = String.sub prefix 0 separator in
        let stem = String.sub prefix 0 (separator + 1) in
        let last = String.sub prefix (separator + 1) (String.length prefix - separator - 1) in
        let relative = Key.relative_path parent in
        Eio.Path.(t.fs / relative), stem, last

  let rec collect_keys ~stem ~last dir acc =
    match Directory_entries.read dir with
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) ->
        (* A directory disappeared after [kind]. Keep its siblings. *)
        acc
    | entries ->
        List.fold_left
          (fun acc (name, kind) ->
            if not (String.starts_with ~prefix:last name) then acc
            else
              let observed =
                match kind with
                | Directory_entries.Regular -> `Regular_file
                | Directory -> `Directory
                | Inspect -> Eio.Path.kind ~follow:true Eio.Path.(dir / name)
              in
              match observed with
              | `Regular_file ->
                  let key = stem ^ name in
                  (match Key.classify key with
                   | Payload | Lease -> key :: acc
                   | Staging | Sidecar | Fence -> acc)
              | `Directory ->
                  collect_keys ~stem:(stem ^ name ^ ":") ~last:"" Eio.Path.(dir / name) acc
              | _ -> acc)
          acc entries

  (* Neither a partial scan nor a successful write tells us the complete
     set of keys. Other handles and atomic updates may also change the store.
     Both empty and nonempty prefixes use the current directory entries. *)
  let list_keys t ~prefix =
    let* () = validate_prefix prefix in
    let root, stem, last = prefix_scan_root t prefix in
    try
      match Eio.Path.kind ~follow:true root with
      | `Directory ->
          Ok (List.sort_uniq String.compare (collect_keys ~stem ~last root []))
      | _ -> Ok []
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> Error (IOError (Printexc.to_string exn))

  let exists t key =
    match key_to_path ~access:Read t key with
    | Error _ -> false
    | Ok path ->
        (try
           match Key.classify key with
           | Payload | Lease -> Eio.Path.kind ~follow:true path = `Regular_file
           | Sidecar -> is_legacy_file path
           | Fence | Staging -> false
         with
         | Eio.Cancel.Cancelled _ as e -> raise e
         | _ -> false)

  (** Set if not exists (atomic) *)
  let set_if_not_exists t key value =
    with_observed_mutex ~op:"set_if_not_exists" ~key t (fun () ->
      let* safe_key = validate_key key in
      let path_part = Key.relative_path safe_key in
      let path = Eio.Path.(t.fs / path_part) in
      let tmp_path =
        Eio.Path.(t.fs / (path_part ^ Key.staging_suffix))
      in
      let cleanup_tmp () =
        try Eio.Path.unlink tmp_path
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn ->
            Log.Backend.warn
              "backend atomic set_if_not_exists: unlink tmp failed: %s"
              (Printexc.to_string exn)
      in
      let publish_new () =
        try
          _ensure_parent_dir ~log_errors:true path;
          save_payload tmp_path value;
          Eio.Path.rename tmp_path path;
          Ok true
        with
        | Eio.Cancel.Cancelled _ as exn ->
            cleanup_tmp ();
            raise exn
        | Eio.Io (Eio.Fs.E (Eio.Fs.Already_exists _), _) ->
            cleanup_tmp ();
            Error (AlreadyExists key)
        | exn ->
            cleanup_tmp ();
            Error (IOError (Printexc.to_string exn))
      in
      try
        (* Check if exists first *)
        match Eio.Path.kind ~follow:true path with
        | `Regular_file -> Error (AlreadyExists key)
        | _ -> publish_new ()
      with
      | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> publish_new ()
      | Eio.Io (Eio.Fs.E (Eio.Fs.Already_exists _), _) ->
          Error (AlreadyExists key)
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
          Error (IOError (Printexc.to_string exn))
    )

  (** {2 Lock Operations} *)

  type lock_info = {
    owner: string;
    acquired_at: float;
    expires_at: float;
  }

  let lock_info_to_json info =
    Yojson.Safe.to_string (`Assoc [
      ("owner", `String info.owner);
      ("acquired_at", `Float info.acquired_at);
      ("expires_at", `Float info.expires_at);
    ])

  let lock_info_of_json json =
    let trimmed = String.trim json in
    if trimmed = "" then
      None
    else
    try
      let j = Yojson.Safe.from_string trimmed in
      let parse_float = function
        | `Float f -> Some f
        | `Int i -> Some (float_of_int i)
        | `Intlit s -> float_of_string_opt s
        | `String s -> float_of_string_opt s
        | _ -> None
      in
      match
        (Json_util.get_string j "owner",
         parse_float (Yojson.Safe.Util.member "acquired_at" j),
         parse_float (Yojson.Safe.Util.member "expires_at" j))
      with
      | Some owner, Some acquired_at, Some expires_at ->
          Some { owner; acquired_at; expires_at }
      | _ -> None
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | e ->
      Log.Misc.error "parse_lock_info failed: %s" (Printexc.to_string e);
      None

  (** {2 Lease fence}

      Every change to a lease record ([acquire_lock], [release_lock],
      [extend_lock]) and every publication made under a lease
      ([commit_under_lease]) runs inside one fence per lock key, so a lease
      record changes hands at most once between an owner check and the write
      that depended on it.

      The fence is {!File_lock_eio.with_durable_lock_observed} on a file named
      from the backend's physical root ({!physical_root}), not from the base
      path as written. That lock is a process-wide mutex keyed by the path
      string, then an fcntl lock on the file. Two backend values that reach
      one directory through a link, [..] or another spelling therefore name
      one fence path, take one mutex, and never hold two fcntl locks on one
      file from this process. That matters because fcntl locks belong to the
      process: closing either of two descriptors on the same file drops the
      lock the other still relies on.

      The operating system releases the fcntl lock when a process dies, so a
      crashed holder does not wedge the fence. A lease's TTL still decides
      when an idle lease may be taken over; the fence only makes each
      decision and the write that follows it one indivisible step. *)

  (* The directory this backend stores under, resolved by the filesystem:
     [realpath] of the base directory. Two backend values created for a link
     to a directory, for [/a/../b], or for another spelling of one directory
     get the same root. A root that cannot be resolved is an error; nothing
     falls back to the base path as written, since a raw spelling would give
     one directory two fences. *)
  let physical_root t =
    match
      run_blocking_file_op (fun () -> Unix.realpath (Eio.Path.native_exn t.fs))
    with
    | root -> Ok root
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn ->
        Error
          (IOError
             (Printf.sprintf "backend root %s cannot be resolved: %s"
                t.config.base_path (Printexc.to_string exn)))

  (* Test seam: runs inside the fence of [commit_under_lease], after the
     owner is read and before the lease is renewed and the publication runs.
     Production never sets it. *)
  let after_lease_owner_read_hook : (key:string -> unit) Atomic.t =
    Atomic.make (fun ~key:_ -> ())

  (* The lease record's storage path, and its fence file under the physical
     root. The fence sits beside the record, so the directory the record
     needs is the one the fence needs. *)
  let lease_fence_paths t ~key =
    let* safe_key = validate_key (Key.lease key) in
    let* root = physical_root t in
    let relative = Key.relative_path safe_key in
    Ok (Eio.Path.(t.fs / relative), Filename.concat root relative ^ Key.fence_suffix)

  let lease_fence_path t ~key =
    let* _, fence_path = lease_fence_paths t ~key in
    Ok fence_path

  let with_lease_fence t ~key f =
    let* lock_path, fence_path = lease_fence_paths t ~key in
    _ensure_parent_dir ~log_errors:true lock_path;
    match File_lock_eio.with_durable_lock_observed ~lock_path:fence_path f with
    | File_lock_eio.Lock_not_acquired error ->
        Error
          (IOError
             (Printf.sprintf "lease fence %s unavailable: %s" fence_path
                (File_lock_eio.durable_lock_error_to_string error)))
    | File_lock_eio.Body_completed { value; release_error = None } -> value
    | File_lock_eio.Body_completed { value; release_error = Some error } ->
        (* The fenced step already ran; its result stands. Release tries
           the unlock and the close each regardless of the other, and the
           failure is logged rather than hidden. *)
        Log.Misc.error "lease fence %s release failed: %s" fence_path
          (File_lock_eio.durable_lock_error_to_string error);
        value

  (* The current record, or [None] when no lease file exists. *)
  let read_lease_record t lock_key =
    match get t lock_key with
    | Ok json -> Ok (Some json)
    | Error (NotFound _) -> Ok None
    | Error
        ((AlreadyExists _ | IOError _ | InvalidKey _) as e) -> Error e

  let acquire_lock_in_fence t ~key ~owner ~ttl_seconds =
    let lock_key = Key.lease key in
      let now = Time_compat.now () in
      let take () =
        let* () =
          set t lock_key
            (lock_info_to_json
               { owner; acquired_at = now;
                 expires_at = now +. float_of_int ttl_seconds })
        in
        Ok true
      in
      let* current = read_lease_record t lock_key in
      match current with
      | None -> take ()
      | Some json -> (
          match lock_info_of_json json with
          | Some existing when existing.expires_at >= now -> Ok false
          | Some _ ->
              (* Expired: take it over. *)
              take ()
          | None ->
              (* Invalid lock metadata, overwrite to recover *)
              take ())

  let acquire_lock t ~key ~owner ~ttl_seconds =
    with_lease_fence t ~key (fun () -> acquire_lock_in_fence t ~key ~owner ~ttl_seconds)

  let try_acquire_lock t ~key ~owner ~ttl_seconds =
    let* lock_path, fence_path = lease_fence_paths t ~key in
    _ensure_parent_dir ~log_errors:true lock_path;
    match File_lock_eio.try_with_durable_lock_observed ~lock_path:fence_path
      (fun () -> acquire_lock_in_fence t ~key ~owner ~ttl_seconds) with
    | File_lock_eio.Lock_held_elsewhere -> Ok false
    | Lock_attempted (Lock_not_acquired error) ->
      Error (IOError (Printf.sprintf "lease fence %s unavailable: %s" fence_path
        (File_lock_eio.durable_lock_error_to_string error)))
    | Lock_attempted (Body_completed {value; release_error=None}) -> value
    | Lock_attempted (Body_completed {value; release_error=Some error}) ->
      Log.Misc.error "lease fence %s release failed: %s" fence_path
        (File_lock_eio.durable_lock_error_to_string error);
      value

  let release_lock t ~key ~owner =
    let lock_key = Key.lease key in
    with_lease_fence t ~key (fun () ->
      let* current = read_lease_record t lock_key in
      match current with
      | None -> Ok true  (* Already released *)
      | Some json -> (
          match lock_info_of_json json with
          | Some info when String.equal info.owner owner ->
              Ok (Result.is_ok (delete t lock_key))
          | Some _ | None -> Ok false  (* Not owner or invalid *)))

  let renew_lease t ~lock_key info ~ttl_seconds =
    set t lock_key
      (lock_info_to_json
         { info with expires_at = Time_compat.now () +. float_of_int ttl_seconds })

  let extend_lock t ~key ~owner ~ttl_seconds =
    let lock_key = Key.lease key in
    with_lease_fence t ~key (fun () ->
      let* current = read_lease_record t lock_key in
      match Option.bind current lock_info_of_json with
      | Some info when String.equal info.owner owner ->
          let* () = renew_lease t ~lock_key info ~ttl_seconds in
          Ok true
      | Some _ | None -> Ok false)

  type lease_lost = { holder : string option }

  let commit_under_lease t ~key ~owner ~ttl_seconds publish =
    let lock_key = Key.lease key in
    with_lease_fence t ~key (fun () ->
      let* current = read_lease_record t lock_key in
      let record = Option.bind current lock_info_of_json in
      (Atomic.get after_lease_owner_read_hook) ~key;
      match record with
      | Some info when String.equal info.owner owner ->
          let* () = renew_lease t ~lock_key info ~ttl_seconds in
          Ok (Ok (publish ()))
      | Some info -> Ok (Error { holder = Some info.owner })
      | None -> Ok (Error { holder = None }))

  (** {2 Atomic Operations (Cross-Process Safe)} *)

  (** Atomically update a file with a transform function.
      The transform receives [Some content] if file exists, [None] if not.
      Returns [Ok new_content] on success.

      This is safe for multiple processes accessing the same file.
      Uses F_TLOCK (try lock) to avoid blocking Eio's event loop.
  *)
  let atomic_update t key ~f =
    let* path = key_to_path ~access:Atomic_update t key in
    try
      (* Ensure parent directory exists *)
      (match Eio.Path.split path with
       | Some (parent, _) ->
           (try Eio.Path.mkdirs ~exists_ok:true ~perm:0o700 parent
            with Eio.Cancel.Cancelled _ as e -> raise e
               | e ->
                   Log.legacy_traceln ~level:Log.Warn ~module_name:"Backend"
                     (Printf.sprintf "[WARN] mkdirs failed: %s"
                        (Printexc.to_string e)))
       | None -> ());

      let path_str = Eio.Path.native_exn path in
      with_locked_rw_fd ?clock:t.clock path_str @@ fun fd ->
      let _ = Unix.lseek fd 0 Unix.SEEK_SET in
      let stat = Unix.fstat fd in
      let size = stat.Unix.st_size in
      let current =
        if size = 0 then None
        else begin
          let buf = Bytes.create size in
          let n = Unix.read fd buf 0 size in
          if n = 0 then None
          else Some (Bytes.sub_string buf 0 n)
        end
      in
      let new_content = f current in
      let _ = Unix.lseek fd 0 Unix.SEEK_SET in
      Unix.ftruncate fd 0;
      write_all_substring fd new_content 0 (String.length new_content);
      Ok new_content
    with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
      Error (IOError (Printf.sprintf "atomic_update failed: %s" (Printexc.to_string exn)))

  (** {2 Health Check} *)

  let health_check t =
    let test_key = "_health_check_" ^ t.config.node_id in
    let test_value = string_of_float (Time_compat.now ()) in
    let* () = set t test_key test_value in
    match delete t test_key with
    | Ok () -> Ok { latency_ms = 0.0; is_healthy = true }
    | Error _ -> Ok { latency_ms = 0.0; is_healthy = false }

end

(** {1 Memory Backend (for testing)} *)

module Memory = Backend_memory
