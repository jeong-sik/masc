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
    key_index: (string, unit) Hashtbl.t;
    key_index_mu: Mutex.t;
    (** Domain-safe mutex for [key_index].
        Uses [Stdlib.Mutex] (not [Eio.Mutex]) so that
        Executor_pool workers on non-Eio domains can safely
        read/write the shared hashtable. *)
    mutable key_index_promise: unit Eio.Promise.or_exn option;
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
    (try Eio.Path.mkdirs ~exists_ok:true ~perm:0o755 path
     with Eio.Cancel.Cancelled _ as e -> raise e
        | e ->
            Log.legacy_traceln ~level:Log.Warn ~module_name:"Backend"
              (Printf.sprintf "[WARN] mkdirs base failed: %s"
                 (Printexc.to_string e)));
    {
      config;
      fs = path;
      mutexes = Array.init num_stripes (fun _ -> Eio.Mutex.create ());
      key_index = Hashtbl.create 256;
      key_index_mu = Mutex.create ();
      key_index_promise = None;
      clock;
    }

  (** {2 Domain-safe key_index helpers}

      All access to [t.key_index] MUST go through these helpers so that
      Executor_pool workers (which lack Eio context) can safely touch
      the shared hashtable.  Uses [Stdlib.Mutex] + [Fun.protect]. *)

  let ki_replace t k v =
    Mutex.protect t.key_index_mu (fun () -> Hashtbl.replace t.key_index k v)

  let ki_remove t k =
    Mutex.protect t.key_index_mu (fun () -> Hashtbl.remove t.key_index k)

  let ki_length t =
    Mutex.protect t.key_index_mu (fun () -> Hashtbl.length t.key_index)

  let ki_iter t f =
    let entries =
      Mutex.protect t.key_index_mu (fun () ->
        Hashtbl.fold (fun k v acc -> (k, v) :: acc) t.key_index [])
    in
    List.iter (fun (k, v) -> f k v) entries

  let ki_replace_bulk t entries =
    Mutex.protect t.key_index_mu (fun () ->
      List.iter (fun (k, v) -> Hashtbl.replace t.key_index k v) entries)

  (** {2 Key Validation} *)

  let atomic_tmp_suffix = ".tmp-atomic"

  let is_atomic_tmp_key key = String.ends_with ~suffix:atomic_tmp_suffix key

  let is_sidecar_lock_key key =
    String.ends_with ~suffix:File_lock_eio.lock_suffix key

  let validate_key key =
    if String.length key = 0 then
      Error (InvalidKey "Empty key not allowed")
    else if String.contains key '\x00' then
      Error (InvalidKey "NUL byte not allowed")
    else if is_atomic_tmp_key key then
      Error (InvalidKey "Reserved atomic temp key suffix")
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
        | [] -> Ok key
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

  let key_to_path t key =
    let* safe_key = validate_key key in
    let path_part = String.map (function ':' -> '/' | c -> c) safe_key in
    Ok Eio.Path.(t.fs / path_part)

  (** Run a blocking file operation in a system thread.
      FileSystem backend requires Eio context — no fallback. *)
  let run_blocking_file_op f =
    Eio_unix.run_in_systhread ~label:"backend-blocking-io" f

  (* Canonicalize the nearest existing ancestor directory and reattach any
     not-yet-created segments plus the leaf basename. Never call [realpath]
     on the target file itself: at lock acquisition time the file may not
     exist yet, and a symlinked parent directory must converge to one key. *)
  let canonicalize_parent_and_leaf path_str =
    let rec strip_trailing_slashes s =
      let len = String.length s in
      if len > 1 && Char.equal s.[len - 1] '/'
      then strip_trailing_slashes (String.sub s 0 (len - 1))
      else s
    in
    let trimmed = strip_trailing_slashes path_str in
    if String.equal trimmed "" || String.equal trimmed "/"
    then trimmed
    else (
      let rec resolve_dir dir suffix =
        match Unix.realpath dir with
        | real_dir -> List.fold_left Filename.concat real_dir suffix
        | exception Unix.Unix_error _ ->
          let parent = Filename.dirname dir in
          if String.equal parent dir
          then List.fold_left Filename.concat dir suffix
          else resolve_dir parent (Filename.basename dir :: suffix)
      in
      if String.equal trimmed "." || String.equal trimmed ".."
      then resolve_dir trimmed []
      else
        Filename.concat
          (resolve_dir (Filename.dirname trimmed) [])
          (Filename.basename trimmed))

  let release_sidecar_lock_fd lock_fd =
    (try Unix.lockf lock_fd Unix.F_ULOCK 0 with Unix.Unix_error _ -> ());
    (try Unix.close lock_fd with Unix.Unix_error _ -> ())

  (* Acquire a non-blocking [F_TLOCK] on the [.lock] sidecar without dispatching
     to [run_in_systhread] while holding the in-process mutex (avoiding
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
      try Unix.openfile lock_path open_flags 0o644 with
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
      run_blocking_file_op (fun () -> canonicalize_parent_and_leaf path_str)
    in
    let lock_path = File_lock_eio.lock_file_path canonical_path in
    let rec open_data_no_eintr () =
      try
        Unix.openfile canonical_path
          [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] 0o644
      with
      | Unix.Unix_error (Unix.EINTR, _, _) -> open_data_no_eintr ()
    in
    File_lock_eio.with_mutex canonical_path (fun () ->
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
        (try Eio.Path.mkdirs ~exists_ok:true ~perm:0o755 parent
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
     run_in_systhread joins the job before returning; no descriptor, rename
     or temporary-file cleanup can race an abandoned payload writer. *)
  let write_payload ~capture_version flow content =
    match Eio_unix.Resource.fd_opt flow with
    | None -> Eio.Flow.copy_string content flow; None
    | Some fd ->
      Eio_unix.run_in_systhread ~label:"backend-save-payload" (fun () ->
        Eio_unix.Fd.use_exn "backend-save-payload" fd (fun unix_fd ->
          write_all_substring unix_fd content 0 (String.length content);
          if capture_version then
            (try Some (File_version_cache.version_of_stats (Unix.fstat unix_fd))
             with Unix.Unix_error _ -> None)
          else None))

  let save_payload path content =
    Eio.Path.with_open_out ~create:(`Or_truncate 0o644) path (fun flow ->
      ignore (write_payload ~capture_version:false flow content))

  let next_replacement = Atomic.make 0

  (** Get value by key.

      Reads run lock-free: writers in this module go through a sibling
      [.tmp-atomic] file and [Eio.Path.rename] into place (see [set] and
      [set_if_not_exists] below). Because POSIX rename is atomic, a
      concurrent reader either observes the old inode or the new one —
      never a partial/truncated payload. Holding [t.mutex] here would only
      serialise readers against unrelated writers without buying any extra
      atomicity, and would queue dashboard reads behind every keeper's
      write cycle. *)
  let get t key =
    let* path = key_to_path t key in
    try Ok (Eio.Path.load path)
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
      let path_part =
        String.map (function ':' -> '/' | c -> c) safe_key
      in
      let path = Eio.Path.(t.fs / path_part) in
      let rec replace () =
        (* Separate backend instances may write the same key. The version
           receipt must identify a file only this writer supplied bytes to. *)
        let tmp, create =
          if capture_version then
            let name = Printf.sprintf ".%d-%d%s" (Unix.getpid ())
                (Atomic.fetch_and_add next_replacement 1) atomic_tmp_suffix in
            Filename.concat (Filename.dirname path_part) name, `Exclusive 0o644
          else path_part ^ atomic_tmp_suffix, `Or_truncate 0o644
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
        ki_replace t key ();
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
        ki_remove t key;
        Ok ()
      with
      | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) ->
          Error (NotFound key)
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
          Error (IOError (Printexc.to_string exn))
    )

  (** List keys with prefix *)


  let rec collect_keys_under ~requested_prefix ~logical_prefix path acc =
    match Eio.Path.kind ~follow:true path with
    | `Directory ->
        Eio.Path.read_dir path
        |> List.fold_left
             (fun acc name ->
               let child_prefix =
                 if logical_prefix = "" then name else logical_prefix ^ ":" ^ name
               in
               collect_keys_under ~requested_prefix ~logical_prefix:child_prefix
                 Eio.Path.(path / name) acc)
             acc
    | `Regular_file ->
        if (not (is_atomic_tmp_key logical_prefix))
           && (not (is_sidecar_lock_key logical_prefix))
           && (requested_prefix = ""
               || String.starts_with ~prefix:requested_prefix logical_prefix)
        then
          logical_prefix :: acc
        else
          acc
    | _ -> acc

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
      let* _ = validate_key key in
      Ok ()

  let prefix_scan_root t ~prefix =
    let* () = validate_prefix prefix in
    let segments = String.split_on_char ':' prefix in
    let complete_segments =
      if prefix <> "" && String.ends_with ~suffix:":" prefix then
        List.filter (fun segment -> segment <> "") segments
      else
        match List.rev segments with
        | [] | [ _ ] -> []
        | _partial :: parents_rev -> List.rev parents_rev
    in
    let path =
      List.fold_left (fun path segment -> Eio.Path.(path / segment)) t.fs
        complete_segments
    in
    let logical_prefix = String.concat ":" complete_segments in
    Ok (path, logical_prefix)

  let list_keys_by_prefix_scan t ~prefix =
    let* scan_root, logical_prefix = prefix_scan_root t ~prefix in
    try
      let keys =
        collect_keys_under ~requested_prefix:prefix ~logical_prefix
          scan_root []
      in
      ki_replace_bulk t (List.map (fun key -> (key, ())) keys);
      Ok (List.sort_uniq String.compare keys)
    with
    | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Ok []
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> Error (IOError (Printexc.to_string exn))

  (** Outcome of [ensure_key_index]. Callers that read the in-memory
      index after [ensure_key_index] must distinguish [`Ready] from
      [`Timed_out]/[`Failed _] — only [`Ready] guarantees the index
      reflects on-disk state. *)
  type ensure_index_outcome =
    [ `Ready
    | `Timed_out
    | `Failed of string ]

  (* How long a domain waits for another domain's population of the key
     index before giving up on it. The value is the one this wait has
     always had; no measurement of a population's duration is recorded. *)
  let key_index_population_wait_s = 30.0

  let ensure_key_index t : ensure_index_outcome =
    (* Domain-safe check-and-populate.  Stdlib.Mutex serializes the
       check of key_index length + key_index_promise so that two
       Executor_pool domains cannot both start a population traverse.
       The mutex is released BEFORE Eio.Promise.await (which needs Eio
       fiber context and would deadlock under a held Stdlib.Mutex). *)
    let action =
      Mutex.protect t.key_index_mu (fun () ->
        (* Direct Hashtbl access — already inside key_index_mu lock.
           ki_length would deadlock (non-reentrant mutex). *)
        if Hashtbl.length t.key_index > 0 then `Done
        else match t.key_index_promise with
          | Some p -> `Wait p
          | None ->
            let p, r = Eio.Promise.create () in
            t.key_index_promise <- Some p;
            `Populate r)
    in
    match action with
    | `Done -> `Ready
    | `Wait p ->
      let result =
        match t.clock with
        | Some clock -> (
            match
              Watched_work.run
                (fun () -> `Ok (Eio.Promise.await p))
                ~watcher:(fun () ->
                  Eio.Time.sleep clock key_index_population_wait_s;
                  `Timeout)
            with
            | `Ok r -> `Outcome r
            | `Timeout -> `Wait_timed_out)
        | None -> `Outcome (Eio.Promise.await p)
      in
      (match result with
       | `Outcome (Ok ()) -> `Ready
       | `Outcome (Error (Eio.Cancel.Cancelled _ as exn)) -> raise exn
       | `Outcome (Error exn) ->
           let detail = Printexc.to_string exn in
           Log.Backend.debug "key_index populate wait failed: %s" detail;
           `Failed detail
       | `Wait_timed_out ->
           Log.Backend.warn
             "key_index populate wait timed out after %gs"
             key_index_population_wait_s;
           `Timed_out)
    | `Populate r ->
      (try
         let keys =
           collect_keys_under ~requested_prefix:"" ~logical_prefix:"" t.fs []
         in
         ki_replace_bulk t (List.map (fun k -> (k, ())) keys);
         let len = ki_length t in
         if len > 0 then
           Log.Backend.info "key_index populated: %d keys" len;
         Eio.Promise.resolve_ok r ();
         `Ready
       with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
         Mutex.protect t.key_index_mu (fun () ->
           t.key_index_promise <- None);
         Eio.Promise.resolve_error r exn;
         match exn with
         | Eio.Cancel.Cancelled _ -> raise exn
         | _ ->
           let detail = Printexc.to_string exn in
           Log.Backend.warn "key_index population failed: %s" detail;
           `Failed detail)

  (** Check if key exists (in-memory index first, filesystem fallback) *)
  let exists t key =
    (* Verify the real filesystem even on index hits so raw rm_rf/reset
       cannot leave stale positives in the in-memory key index. *)
    match key_to_path t key with
    | Error _ -> false
    | Ok path ->
        (try
           match Eio.Path.kind ~follow:true path with
           | `Regular_file ->
               ki_replace t key ();
               true
           | _ ->
               ki_remove t key;
               false
         with Eio.Cancel.Cancelled _ as e -> raise e
            | _ ->
           ki_remove t key;
           false)

  let list_keys t ~prefix =
    if prefix = "" then begin
      match ensure_key_index t with
      | `Ready ->
        let result = ref [] in
        ki_iter t (fun k () -> result := k :: !result);
        Ok (List.sort_uniq String.compare !result)
      | `Timed_out | `Failed _ ->
        (* Fall through to a synchronous filesystem scan rather than
           returning an empty/stale index view.  list_keys_by_prefix_scan
           also primes the in-memory index via ki_replace_bulk, so the
           next call avoids paying the scan cost again. *)
        list_keys_by_prefix_scan t ~prefix:""
    end else
      list_keys_by_prefix_scan t ~prefix

  (** Set if not exists (atomic) *)
  let set_if_not_exists t key value =
    with_observed_mutex ~op:"set_if_not_exists" ~key t (fun () ->
      let* safe_key = validate_key key in
      let path_part =
        String.map (function ':' -> '/' | c -> c) safe_key
      in
      let path = Eio.Path.(t.fs / path_part) in
      let tmp_path =
        Eio.Path.(t.fs / (path_part ^ atomic_tmp_suffix))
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
          ki_replace t key ();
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
    let lock_key = "locks:" ^ key in
    let* lock_path = key_to_path t lock_key in
    let* safe_key = validate_key lock_key in
    let* root = physical_root t in
    let relative = String.map (function ':' -> '/' | c -> c) safe_key in
    Ok (lock_path, Filename.concat root relative ^ ".fence")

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
    let lock_key = "locks:" ^ key in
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
    let lock_key = "locks:" ^ key in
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
    let lock_key = "locks:" ^ key in
    with_lease_fence t ~key (fun () ->
      let* current = read_lease_record t lock_key in
      match Option.bind current lock_info_of_json with
      | Some info when String.equal info.owner owner ->
          let* () = renew_lease t ~lock_key info ~ttl_seconds in
          Ok true
      | Some _ | None -> Ok false)

  type lease_lost = { holder : string option }

  let commit_under_lease t ~key ~owner ~ttl_seconds publish =
    let lock_key = "locks:" ^ key in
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

  (** Atomically increment a counter stored in a file.
      Uses Unix.lockf with non-blocking retry for cross-process synchronization.
      Returns the NEW value after increment.

      This is safe for multiple processes accessing the same file.
      Uses F_TLOCK (try lock) to avoid blocking Eio's event loop.
  *)
  let atomic_increment t key =
    let* path = key_to_path t key in
    try
      (* Ensure parent directory exists *)
      (match Eio.Path.split path with
       | Some (parent, _) ->
           (try Eio.Path.mkdirs ~exists_ok:true ~perm:0o755 parent
            with Eio.Cancel.Cancelled _ as e -> raise e
               | e ->
                   Log.legacy_traceln ~level:Log.Warn ~module_name:"Backend"
                     (Printf.sprintf "[WARN] mkdirs failed: %s"
                        (Printexc.to_string e)))
       | None -> ());

      let path_str = Eio.Path.native_exn path in
      with_locked_rw_fd ?clock:t.clock path_str @@ fun fd ->
      let _ = Unix.lseek fd 0 Unix.SEEK_SET in
      let buf = Bytes.create 32 in
      let n = Unix.read fd buf 0 32 in
      let current =
        if n = 0 then 0
        else
          Safe_ops.int_of_string_with_default ~default:0
            (String.trim (Bytes.sub_string buf 0 n))
      in
      let new_value = current + 1 in
      let new_str = string_of_int new_value in
      let _ = Unix.lseek fd 0 Unix.SEEK_SET in
      Unix.ftruncate fd 0;
      write_all_substring fd new_str 0 (String.length new_str);
      Ok new_value
    with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
      Error (IOError (Printf.sprintf "atomic_increment failed: %s" (Printexc.to_string exn)))

  (** Atomically get the current counter value without incrementing.
      Serializes through the per-path in-process mutex and, when present,
      the sidecar [.lock] file so concurrent [ftruncate] + [write] cycles
      in [atomic_increment] never expose a transient 0-byte read, and closing
      the read descriptor never drops a writer's POSIX record lock. *)
  let atomic_get t key =
    let* path = key_to_path t key in
    try
      let path_str = Eio.Path.native_exn path in
      let canonical_path =
        run_blocking_file_op (fun () -> canonicalize_parent_and_leaf path_str)
      in
      let lock_path = File_lock_eio.lock_file_path canonical_path in
      let read_counter_file () =
        let rec open_ro_no_eintr () =
          try
            Unix.openfile canonical_path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0o644
          with
          | Unix.Unix_error (Unix.EINTR, _, _) -> open_ro_no_eintr ()
        in
        let rec read_no_eintr fd buf ofs len =
          try Unix.read fd buf ofs len with
          | Unix.Unix_error (Unix.EINTR, _, _) -> read_no_eintr fd buf ofs len
        in
        try
          let fd = open_ro_no_eintr () in
          Fun.protect
            ~finally:(fun () ->
              try Unix.close fd with Unix.Unix_error _ -> ())
            (fun () ->
              let buf = Bytes.create 32 in
              let n = read_no_eintr fd buf 0 32 in
              if n = 0 then Ok 0
              else
                Ok
                  (Safe_ops.int_of_string_with_default ~default:0
                     (String.trim (Bytes.sub_string buf 0 n))))
        with
        | Unix.Unix_error (err, _, _) when err = Unix.ENOENT -> Ok 0
      in
      File_lock_eio.with_mutex canonical_path (fun () ->
        match
          acquire_sidecar_lock_fd ?clock:t.clock ~lock_path
            ~open_flags:[ Unix.O_WRONLY; Unix.O_CLOEXEC ] ()
        with
        | lock_fd ->
          Fun.protect
            ~finally:(fun () -> release_sidecar_lock_fd lock_fd)
            read_counter_file
        | exception Unix.Unix_error (err, _, _) when err = Unix.ENOENT ->
          read_counter_file ())
    with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
      Error (IOError (Printf.sprintf "atomic_get failed: %s" (Printexc.to_string exn)))

  (** Atomically update a file with a transform function.
      The transform receives [Some content] if file exists, [None] if not.
      Returns [Ok new_content] on success.

      This is safe for multiple processes accessing the same file.
      Uses F_TLOCK (try lock) to avoid blocking Eio's event loop.
  *)
  let atomic_update t key ~f =
    let* path = key_to_path t key in
    try
      (* Ensure parent directory exists *)
      (match Eio.Path.split path with
       | Some (parent, _) ->
           (try Eio.Path.mkdirs ~exists_ok:true ~perm:0o755 parent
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
