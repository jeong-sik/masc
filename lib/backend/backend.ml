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

  (* Sample elapsed time on a monotonic clock. Cancellation before entry
     gives a wait observation and no hold observation. Neither observer runs
     under the stripe mutex. *)
  let with_observed_mutex ~op ~key t f =
    let mutex = stripe_for_key t key in
    let waiting = Monotonic_deadline.start () in
    let acquired = ref None in
    Fun.protect
      ~finally:(fun () ->
        let wait, hold =
          match !acquired with
          | None -> Monotonic_deadline.elapsed_seconds waiting, None
          | Some (wait, held) -> wait, Some held
        in
        notify_mutex_observer ~kind:"acquire" !mutex_acquire_observer ~op ~seconds:wait;
        Option.iter (fun seconds ->
          notify_mutex_observer ~kind:"held" !mutex_held_observer ~op ~seconds) hold)
      (fun () ->
        Eio.Mutex.use_rw ~protect:true mutex (fun () ->
          let wait = Monotonic_deadline.elapsed_seconds waiting in
          let holding = Monotonic_deadline.start () in
          Fun.protect ~finally:(fun () ->
            acquired := Some (wait, Monotonic_deadline.elapsed_seconds holding)) f))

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
  module View = Backend_file_view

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
            (match Key.component_error seg with
             | Some detail -> Error (InvalidKey detail)
             | None -> check_segments rest)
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

  type identity = { dev : int64; ino : int64 }

  let native_identity (stat : Unix.stats) =
    { dev = Int64.of_int stat.st_dev; ino = Int64.of_int stat.st_ino }

  let open_identity flow =
    let stat = Eio.File.stat flow in
    { dev = stat.dev; ino = stat.ino }

  (* The descriptor stays open through publication. Its identity is
     immutable, but each name must be checked again at the point of use. *)
  let write_payload ~capture_version flow content =
    let module Write = Fs_compat_internal.Blocking_write in
    match Write.write_string_and_stat ~label:"backend-save-payload" flow content with
    | Ok (Some stat) ->
        let version =
          if capture_version then Some (File_version_cache.version_of_stats stat)
          else None
        in
        native_identity stat, version
    | Ok None -> open_identity flow, None
    | Error Open_file_posix_descriptor_unavailable ->
        Eio.Flow.copy_string content flow;
        open_identity flow, None
    | Error (Open_file_operation_failed { exception_; backtrace; _ }) ->
        Printexc.raise_with_backtrace exception_ backtrace

  (* Below this a close costs less than handing it to a thread does. *)
  let close_offload_min_bytes = 256 * 1024

  (* Closing a file just written makes the system settle the pages it holds:
     1.4 ms of CPU for 6.5 MB on an M3 Max. Eio closes on the calling domain,
     so a large payload is closed here instead, on a system thread. The
     descriptor has left Eio by then, so a cancellation must not come between
     the two steps. *)
  let close_written flow content =
    if String.length content >= close_offload_min_bytes then
      Option.iter (fun descriptor ->
        Eio.Cancel.protect (fun () ->
          Eio_unix.Fd.remove descriptor
          |> Option.iter (fun fd ->
            Systhread_host.run ~label:"backend-close-payload" (fun () -> Unix.close fd))))
        (Eio_unix.Resource.fd_opt flow)

  let not_a_file = IOError "expected a regular file"

  let read_native_payload fd (stat : Unix.stats) =
    if stat.st_kind <> Unix.S_REG then Error not_a_file
    else match Fd_read_exact.read fd ~length:stat.st_size with
      | Some content -> Ok (native_identity stat, content)
      | None -> Error (IOError "short read of backend payload")

  let read_payload flow =
    match Eio_unix.Resource.fd_opt flow with
    | None ->
        let identity = open_identity flow in
        let content = Eio.Buf_read.parse_exn ~max_size:Sys.max_string_length
            Eio.Buf_read.take_all flow in
        Ok (identity, content)
    | Some fd ->
        run_blocking_file_op (fun () ->
          Eio_unix.Fd.use_exn "backend-read-payload" fd (fun unix_fd ->
            read_native_payload unix_fd (Unix.fstat unix_fd)))

  let is_legacy_file path =
    let stat = Eio.Path.stat ~follow:false path in
    stat.kind = `Regular_file && stat.nlink = 1L

  (* A legacy payload can share the name of a coordination file. Never
     expose it while a local owner is using either of the two identities. *)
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

  (* Ordinary readers need no stripe mutex. Each publication leaves
     previously opened descriptors on the previous, complete payload. *)
  let get t key =
    let* path = key_to_path ~access:Read t key in
    let read () =
      Eio.Path.with_open_in path (fun flow ->
        let* _, content = read_payload flow in
        Ok content)
    in
    try
      match View.lookup ~root:t.fs ~key path with
      | Legacy_sidecar -> read_sidecar path read
      | Visible -> read ()
      | Absent -> Error (NotFound key)
      | Not_a_file -> Error not_a_file
      | Reserved -> Error (InvalidKey "Reserved storage key")
    with
    | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) ->
        Error (NotFound key)
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
        Error (IOError (Printexc.to_string exn))

  type publication = Replace | Create

  let checked_leaf name =
    match Fs_compat_internal.Capability_leaf.of_string name with
    | Some leaf -> leaf
    | None -> invalid_arg "invalid backend leaf"

  let still_names_file held path =
    match Eio.Path.stat ~follow:false path with
    | actual ->
        actual.kind = `Regular_file && actual.dev = held.dev && actual.ino = held.ino
        && actual.nlink = 1L
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> false

  let remove_stage flow path =
    Eio.Cancel.protect (fun () ->
      try if still_names_file (open_identity flow) path then Eio.Path.unlink path with
      | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> ()
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Log.Backend.warn "backend: cannot remove stage: %s" (Printexc.to_string exn))

  module Stage_lock = Fs_compat_internal.Stage_flock

  let claim_stage flow stage =
    match Eio_unix.Resource.fd_opt flow with
    | None -> true
    | Some descriptor ->
      Eio_unix.Fd.use_exn "backend-stage-claim" descriptor (fun fd ->
        match Stage_lock.lock_exclusive_fd fd ~path:stage with
        | () -> true
        | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> false)

  let recover_stage parent stage =
    Eio.Path.with_open_in Eio.Path.(parent / ".") (fun directory ->
      match Eio_unix.Resource.fd_opt directory with
      | None -> false
      | Some descriptor ->
        Systhread_host.run ~label:"backend-reclaim-stage" (fun () ->
          Eio_unix.Fd.use_exn "backend-reclaim-stage" descriptor (fun directory ->
            Stage_lock.reclaim_sibling ~directory ~leaf:(checked_leaf stage))))

  let recover_legacy_sibling parent leaf =
    let stage = leaf ^ Key.staging_suffix in
    match Eio.Path.kind ~follow:false Eio.Path.(parent / stage) with
    | `Not_found -> Ok ()
    | `Regular_file ->
      (* Old names can alias writable keys. On a folding volume a payload
         rename could replace the locked inode just before unlink. Only
         attempt legacy cleanup when the alternate spelling is absent.
         New stages never need this probe because [..] cannot be a key. *)
      let alternate = leaf ^ String.uppercase_ascii Key.staging_suffix in
      if Eio.Path.kind ~follow:false Eio.Path.(parent / alternate) = `Not_found
      then ignore (recover_stage parent stage);
      Ok ()
    | _ -> Error (IOError "reserved staging path is not a regular file")
    | exception exn
      when System_error_class.errno_of_exn exn =
        Some (System_error_class.errno_of_unix_error Unix.ENAMETOOLONG) -> Ok ()

  (* Writers own their stage from the first byte through publication. A
     contender can acquire the lock between exclusive open and claim. Never
     start a payload on that unlinked inode. A retry reuses the value, never
     the transform. As with publish, the final identity check excludes
     cooperating writers, not a foreign rename inside the unlink syscall. *)
  let publish ?input ~mode ~capture_version ~key ~parent ~leaf value =
    let path = Eio.Path.(parent / leaf) in
    let commit stage tmp version =
      match mode with
      | Replace ->
          Eio.Path.rename tmp path;
          Ok version
      | Create ->
          match Fs_compat_internal.Atomic_write.publish_staged_sibling_exclusive
                  ~parent ~staging:(checked_leaf stage) ~target:(checked_leaf leaf) with
          | () -> Ok version
          | exception Unix.Unix_error (Unix.EEXIST, _, _) -> Error (AlreadyExists key)
    in
    let rec attempt slot =
      let stage = Key.staging_leaf leaf ~slot in
      let tmp = Eio.Path.(parent / stage) in
      let opened = ref false in
      let write_claimed flow =
        (* Keep the descriptor open through publication or cleanup. A moved
           file cannot give its inode to the new occupant of the name. *)
        let committed = ref false in
        Fun.protect ~finally:(fun () -> if not !committed then remove_stage flow tmp)
          (fun () ->
            let stage_identity, version = write_payload ~capture_version flow value in
            Eio.Fiber.check ();
            if not (still_names_file stage_identity tmp) then
              Error (IOError "backend stage changed during write")
            else if Option.fold ~none:false
                ~some:(fun held -> not (still_names_file held path)) input then
              Error (IOError "backend value changed during transform")
            else
              let* version = commit stage tmp version in
              committed := true;
              Ok version)
      in
      let write flow =
        opened := true;
        if not (claim_stage flow stage) then `Busy
        else if (Eio.File.stat flow).nlink = 0L then `Retry
        else (
          let result = write_claimed flow in
          close_written flow value;
          `Done result)
      in
      match Eio.Path.with_open_out ~create:(`Exclusive 0o600) tmp write with
      | `Done result -> result
      | `Busy -> attempt (slot + 1)
      | `Retry -> attempt slot
      | exception Eio.Io (Eio.Fs.E (Eio.Fs.Already_exists _), _) when not !opened ->
          (match Eio.Path.kind ~follow:false tmp with
           | `Not_found -> attempt slot
           | `Regular_file ->
               if recover_stage parent stage then attempt slot else attempt (slot + 1)
           | _ -> Error (IOError "reserved staging path is not a regular file"))
    in
    (* Only non-versioned writers used the legacy <key>.tmp-atomic sibling.
       Never write there again. On case-insensitive stores a valid payload
       alias could replace that sibling between identity check and rename. *)
    let* () = if capture_version then Ok () else recover_legacy_sibling parent leaf in
    attempt 0

  let open_parent ~sw parent =
    match Eio.Path.open_dir ~sw parent with
    | directory -> directory
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) ->
        Eio.Path.mkdirs ~exists_ok:true ~perm:0o700 parent;
        Eio.Path.open_dir ~sw parent

  let with_destination ~access ~mode t key f =
    let* path = key_to_path ~access t key in
    try
      (* A positive lookup avoids setup. Only the no-replace operation
         can turn a negative lookup into a successful creation. *)
      if mode = Create && Eio.Path.kind ~follow:false path <> `Not_found
      then Error (AlreadyExists key)
      else match Eio.Path.split path with
      | None -> Error (InvalidKey "missing storage leaf")
      | Some (parent, leaf) ->
          Eio.Switch.run (fun sw ->
            let parent = open_parent ~sw parent in
            if View.may_write ~root:t.fs ~key Eio.Path.(parent / leaf) then
              f ~parent ~leaf
            else Error (InvalidKey "Reserved storage key"))
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> Error (IOError (Printexc.to_string exn))

  let set_payload ~mode ~capture_version t key value =
    let op = match mode with Create -> "set_if_not_exists" | Replace -> "set" in
    with_observed_mutex ~op ~key t (fun () ->
      with_destination ~access:Write ~mode t key (fun ~parent ~leaf ->
        publish ~mode ~capture_version ~key ~parent ~leaf value))

  let set t key value =
    let* _ = set_payload ~mode:Replace ~capture_version:false t key value in
    Ok ()

  let set_with_file_version t key value =
    set_payload ~mode:Replace ~capture_version:true t key value

  let set_if_not_exists t key value =
    let* _ = set_payload ~mode:Create ~capture_version:false t key value in
    Ok true

  (** Delete key *)
  let delete t key =
    with_observed_mutex ~op:"delete" ~key t (fun () ->
      let* path = key_to_path t key in
      try
        if View.may_write ~root:t.fs ~key path then (
          Eio.Path.unlink path;
          Ok ())
        else Error (InvalidKey "Reserved storage key")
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

  let with_view read =
    try read () with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> Error (IOError (Printexc.to_string exn))

  let list_keys t ~prefix =
    let* () = validate_prefix prefix in
    with_view (fun () -> Ok (View.list ~root:t.fs ~prefix))

  let exists t key =
    match key_to_path ~access:Read t key with
    | Error _ -> false
    | Ok path ->
        (try
           match View.lookup ~root:t.fs ~key path with
           | Visible -> true
           | Legacy_sidecar -> is_legacy_file path
           | Reserved | Absent | Not_a_file -> false
         with
         | Eio.Cancel.Cancelled _ as e -> raise e
         | _ -> false)

  (** {2 Lock Operations} *)

  type lock_info = {
    owner: string;
    acquired_at: float;
    expires_at: float;
    writer_tenure: Backend_writer_tenure.t option;
  }

  let writer_tenure_field = "writer_tenure"

  let lock_info_to_json info =
    let writer_tenure =
      match info.writer_tenure with
      | Some tenure -> [ (writer_tenure_field, Backend_writer_tenure.to_json tenure) ]
      | None -> []
    in
    Yojson.Safe.to_string (`Assoc ([
      ("owner", `String info.owner);
      ("acquired_at", `Float info.acquired_at);
      ("expires_at", `Float info.expires_at);
    ] @ writer_tenure))

  let lock_info_of_json json =
    match Yojson.Safe.from_string json with
    | `Assoc fields ->
        let timestamp key =
          match String_assoc.unique key fields with
          | Some (`Float value) -> Some value
          | Some (`Int value) -> Some (float_of_int value)
          | Some (`Intlit value | `String value) -> float_of_string_opt value
          | Some _ | None -> None
        in
        (match String_assoc.unique "owner" fields, timestamp "acquired_at", timestamp "expires_at" with
         | Some (`String owner), Some acquired_at, Some expires_at
           when Float.is_finite acquired_at && Float.is_finite expires_at ->
             (* A tenure that cannot be read is no reason to drop the record:
                a dropped record blocks nobody, and its writer may live. *)
             let writer_tenure =
               Option.bind (String_assoc.unique writer_tenure_field fields)
                 Backend_writer_tenure.of_json
             in
             Some { owner; acquired_at; expires_at; writer_tenure }
         | _ -> None)
    | _ -> None
    | exception Yojson.Json_error _ -> None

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
      one fence path and take one mutex. The descriptor owns the OS lock.
      Opening and closing another descriptor cannot release that lock. The
      kernel releases it on the last close, including after a holder exits.

      A lease's TTL decides when an idle lease may be taken over, except that
      the record of a server that has ended waits for nothing
      ({!Backend_writer_tenure}). The fence keeps the decision and its write
      together. *)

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
    let path = Filename.concat root relative in
    let* fence =
      if not (String.contains key ':') then Ok (path ^ Key.fence_suffix)
      else
        try
          run_blocking_file_op (fun () ->
            let resolved = Storage_lock_path.canonical path in
            match Key.classify_native ~root resolved with
            | Lease -> Ok (resolved ^ Key.fence_suffix)
            | Payload | Sidecar | Fence | Staging ->
                Error (InvalidKey "A nested lease must stay in its lease directory"))
        with
        | Unix.Unix_error _ as exn -> Error (IOError (Printexc.to_string exn))
    in
    Ok (Eio.Path.(t.fs / relative), fence)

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

  type lease_record = Missing | Malformed | Recorded of lock_info

  let decode_lease_record json =
    match lock_info_of_json json with
    | Some info -> Recorded info
    | None -> Malformed

  let read_lease_record t lock_key =
    match get t lock_key with
    | Ok json -> Ok (decode_lease_record json)
    | Error (NotFound _) -> Ok Missing
    | Error ((AlreadyExists _ | IOError _ | InvalidKey _) as e) -> Error e

  (* Expiry permits another acquisition. Until then, a recorded owner
     can still renew or publish under the fence, unless the server that wrote
     the record has ended: then nobody is left to do either. *)
  let blocks_acquisition ~now = function
    | Recorded info ->
        info.expires_at >= now
        && not (Backend_writer_tenure.writer_has_ended info.writer_tenure)
    | Missing | Malformed -> false

  type lease_counts = { held : int; expired : int; malformed : int }

  let observe_leases t ~now =
    if not (Float.is_finite now) then invalid_arg "observe_leases: non-finite observation time";
    let count counts payload =
      let* counts = counts in
      let* _, content = payload in
      match decode_lease_record content with
      | Missing -> Ok counts
      | Malformed -> Ok { counts with malformed = counts.malformed + 1 }
      | Recorded _ as record when blocks_acquisition ~now record ->
          Ok { counts with held = counts.held + 1 }
      | Recorded _ -> Ok { counts with expired = counts.expired + 1 }
    in
    let native counts fd stat = count counts (read_native_payload fd stat) in
    let portable counts flow = count counts (read_payload flow) in
    with_view (fun () ->
      View.fold_leases ~root:t.fs ~init:(Ok { held = 0; expired = 0; malformed = 0 })
        ~native ~portable)

  let acquire_lock_in_fence t ~key ~owner ~ttl_seconds =
    let lock_key = Key.lease key in
    let* current = read_lease_record t lock_key in
    let now = Time_compat.now () in
    if blocks_acquisition ~now current then Ok false
    else
      let* () =
        set t lock_key
          (lock_info_to_json
             { owner; acquired_at = now;
               expires_at = now +. float_of_int ttl_seconds;
               writer_tenure = Backend_writer_tenure.current () })
      in
      (match current with
       | Recorded left when left.expires_at >= now ->
           Log.Backend.info
             "lock %s taken over from %s: a server that has ended left it behind"
             key left.owner
       | Recorded _ | Missing | Malformed -> ());
      Ok true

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
      | Missing -> Ok true
      | Recorded info when String.equal info.owner owner ->
          Ok (Result.is_ok (delete t lock_key))
      | Recorded _ | Malformed -> Ok false)

  let renew_lease t ~lock_key info ~ttl_seconds =
    set t lock_key
      (lock_info_to_json
         { info with expires_at = Time_compat.now () +. float_of_int ttl_seconds })

  let extend_lock t ~key ~owner ~ttl_seconds =
    let lock_key = Key.lease key in
    with_lease_fence t ~key (fun () ->
      let* current = read_lease_record t lock_key in
      match current with
      | Recorded info when String.equal info.owner owner ->
          let* () = renew_lease t ~lock_key info ~ttl_seconds in
          Ok true
      | Recorded _ | Missing | Malformed -> Ok false)

  type lease_lost = { holder : string option }

  let commit_under_lease t ~key ~owner ~ttl_seconds publish =
    let lock_key = Key.lease key in
    with_lease_fence t ~key (fun () ->
      let* record = read_lease_record t lock_key in
      (Atomic.get after_lease_owner_read_hook) ~key;
      match record with
      | Recorded info when String.equal info.owner owner ->
          let* () = renew_lease t ~lock_key info ~ttl_seconds in
          Ok (Ok (publish ()))
      | Recorded info -> Ok (Error { holder = Some info.owner })
      | Missing | Malformed -> Ok (Error { holder = None }))

  (* Never create or truncate the input to a transform. The sidecar
     serializes cooperating updates across processes. Publish only after
     the transform and the entire write have succeeded. *)
  let atomic_update t key ~f =
    with_destination ~access:Atomic_update ~mode:Replace t key (fun ~parent ~leaf ->
      let path = Eio.Path.(parent / leaf) in
      let native = Eio.Path.native_exn path in
      let root = Eio.Path.native_exn t.fs in
      let* canonical =
        run_blocking_file_op (fun () ->
          let canonical = File_lock_eio.canonical_table_key native in
          match Key.classify_native ~root canonical with
          | Payload -> Ok canonical
          | Lease | Sidecar | Staging | Fence ->
              Error (InvalidKey "Atomic update requires a payload key"))
      in
      File_lock_eio.with_lock_canonical_observed ?clock:t.clock
        ~caller:"backend_eio" canonical (fun () ->
          let apply ?input mode previous =
            let next = f previous in
            let* _ = publish ?input ~mode ~capture_version:false ~key ~parent ~leaf next in
            Ok next
          in
          match Eio.Path.kind ~follow:false path with
          | `Not_found ->
              (* A concurrent creator can win while the transform runs.
                 The transform need not be replayable. *)
              apply Create None
          | `Regular_file ->
              (* Keep the original read/write access check. [Never] opens
                 without creating or truncating the file. *)
              Eio.Path.with_open_out ~create:`Never path (fun flow ->
                let* input, previous = read_payload flow in
                if still_names_file input path then apply ~input Replace (Some previous)
                else Error (IOError "backend value changed during read"))
          | _ -> Error (InvalidKey "update requires a regular file")))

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
