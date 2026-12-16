open Fs_compat_internal

type cleanup_directory = Owned_tree_cleanup.directory =
  { path : string; device : int; inode : int; owner_uid : int; permissions : int }
let remove_owned_tree = Owned_tree_cleanup.remove

module Atomic_orphan_size_class = Atomic_orphan_size_class

(** Global fs — WORM Atomic (write-once at startup, read from any domain).
    Using Atomic.t is required for OCaml 5 multi-domain safety:
    Executor_pool workers run on a separate domain and read this value. *)
let global_fs : Eio.Fs.dir_ty Eio.Path.t option Atomic.t = Atomic.make None

(** Set the global Eio filesystem. Call once at server startup.
    @param fs The Eio fs from [Eio.Stdenv.fs env] *)
let set_fs fs = Atomic.set global_fs (Some fs)

(** Clear the global fs (testing/shutdown only — not called in production).
    Safe because test runners and shutdown are single-fiber sequential. *)
let clear_fs () = Atomic.set global_fs None

let get_fs_opt () = Atomic.get global_fs

(** Check if Eio fs is available *)
let has_fs () = Option.is_some (Atomic.get global_fs)

type execution_context = Execution_context.t =
  | Eio_fiber
  | Non_eio

let execution_context = Execution_context.current

(** Normalize [Eio.Io] to [Sys_error] so callers only need one catch.
    Eio operations raise [Eio.Io _] on permission errors, missing files, etc.
    Stdlib I/O already raises [Sys_error], so wrapping only the Eio branch
    keeps the exception contract uniform. *)
let with_io ~path f =
  try f () with
  | Eio.Io _ as e ->
    raise (Sys_error (Printf.sprintf "%s: %s" path (Printexc.to_string e)))
;;

(* #9921: defense-in-depth write-boundary guard.

   [Env_config_core.base_path_prod_guard] stops test-time writes when path
   resolution points under HOME.  Any code that caches a stale [base_path ()]
   result or builds a HOME-relative path directly hits this gate before the
   write lands on the production ledger.

   The prod ledger observed 106 test-pattern rows
   ([hot-voter-*], [flipper], [same-voter], [judge]) written pre-#9920.
   This guard prevents regression if any new code path slips past the
   resolution guard.

   Active only for test executables (basename starts with [test_]).
   Escape hatch [MASC_TEST_ALLOW_HOME_BASE_PATH=1] matches
   [base_path_prod_guard] for the rare test that legitimately writes
   under HOME.  Reads remain unguarded — this is about preventing
   silent corruption, not restricting observability. *)
exception Test_isolation_breach of string

let test_exec_home_guard ~op path =
  let basename =
    Stdlib.Sys.executable_name |> Stdlib.Filename.basename |> String.lowercase_ascii
  in
  let is_test_exec =
    String.length basename >= 5 && String.starts_with basename ~prefix:"test_"
  in
  if not is_test_exec
  then ()
  else (
    let allow =
      match Sys.getenv_opt "MASC_TEST_ALLOW_HOME_BASE_PATH" with
      | Some v ->
        let v = String.lowercase_ascii (String.trim v) in
        String.equal v "1" || String.equal v "true" || String.equal v "yes"
      | None -> false
    in
    if allow
    then ()
    else (
      match Sys.getenv_opt "HOME" with
      | None | Some "" -> ()
      | Some home ->
        let home_norm =
          let trimmed = String.trim home in
          let len = String.length trimmed in
          if len > 1 && Char.equal trimmed.[len - 1] '/'
          then String.sub trimmed 0 (len - 1)
          else trimmed
        in
        let home_len = String.length home_norm in
        if
          home_len > 0
          && String.length path >= home_len
          && String.starts_with path ~prefix:home_norm
        then
          raise
            (Test_isolation_breach
               (Printf.sprintf
                  "#9921 %s blocked under HOME=%S (path=%S) in test executable %S. \
                   The test did not adopt its own workspace — fix the test setup or set \
                   MASC_TEST_ALLOW_HOME_BASE_PATH=1."
                  op
                  home_norm
                  path
                  (Stdlib.Filename.basename Stdlib.Sys.executable_name)))))
;;

(* [global_fs] is process-wide, so it is also [Some] on a system thread that
   Eio started. The fiber check comes first: on such a thread [f] would write
   its systhread suspend trace and run any work before its first effect, then
   fail on the missing handler, and [fallback] would run that work again. *)
let with_fs_or_fallback ~path ~fallback f =
  match Atomic.get global_fs, Execution_context.current () with
  | Some fs, Execution_context.Eio_fiber -> with_io ~path (fun () -> f fs)
  | Some _, Execution_context.Non_eio | None, (Execution_context.Eio_fiber | Execution_context.Non_eio) ->
    fallback ()
;;

let read_channel_and_close ~before_read (path : string) ic : string =
  Stdlib.Fun.protect
    ~finally:(fun () -> Stdlib.close_in_noerr ic)
    (fun () ->
       let len = Stdlib.in_channel_length ic in
       before_read ();
       (* A file that shrinks between the length and the read is an I/O failure
          like any other: [load_file_opt] documents [Sys_error] for them. *)
       try Stdlib.really_input_string ic len with
       | End_of_file -> raise (Sys_error (path ^ ": file shrank while it was being read")))
;;

let load_file_unix (path : string) : string =
  read_channel_and_close ~before_read:ignore path (Stdlib.open_in path)
;;

(* The Eio path below creates with 0o644. [Stdlib.open_out] creates with
   0o666 masked by the process umask, so the same [save_file] call produced a
   different mode depending on which branch ran — and which branch runs is
   whether an Eio fs happens to be installed, not anything about the file
   (#29358). The mode is named here so both branches agree. *)
let save_file_mode = 0o644

(* Writes [content] through [fd] and closes it. The channel buffers up to 64
   KiB, so the tail of every smaller write reaches the kernel only at the
   flush; a flush or close error (ENOSPC, EDQUOT, EIO) must reach the caller.
   [close_out_noerr] alone swallowed it, and the atomic writers then fsynced
   and renamed a truncated temp file over a good one. The descriptor is
   closed on every path. *)
let write_all_and_close (fd : Unix.file_descr) (content : string) : unit =
  let oc = Unix.out_channel_of_descr fd in
  match
    Stdlib.output_string oc content;
    Stdlib.flush oc
  with
  | () -> Stdlib.close_out oc
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Stdlib.close_out_noerr oc;
    Printexc.raise_with_backtrace exn backtrace
;;

(* [save_file] documents [Sys_error] for every I/O failure, and callers such
   as [Planning_eio.persist_current_task] match only that. An open failure
   (EISDIR on a directory, ENOTDIR on a file parent, EACCES) came back as
   [Unix.Unix_error] and escaped them (task-3741). The open error is raised as
   [Sys_error] in the [Stdlib.open_out] message shape ["<path>: <reason>"]. *)
let save_file_unix (path : string) (content : string) : unit =
  let fd =
    match
      Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC; Unix.O_CLOEXEC ] save_file_mode
    with
    | fd -> fd
    | exception Unix.Unix_error (err, _fn, _arg) ->
      let backtrace = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace
        (Sys_error (Printf.sprintf "%s: %s" path (Unix.error_message err)))
        backtrace
  in
  write_all_and_close fd content
;;

(* per-path Stdlib.Mutex registry; each append writes through the
   path's cached [Fd_cache] descriptor.

   Background: prior [Append_fd_cache] LRU cached an [out_channel]
   per path and reused it across calls. Cache lookup was mutex-
   protected, but the OCaml-runtime [out_channel] buffer state is
   not domain-safe — two domains writing through the same cached
   channel corrupted records mid-line (observed 2026-05-17:
   utf-8 multibyte tears across trajectories/, keepers/*/reaction-
   ledger/, plus "}{"-concat in agent-core-events/ — total 243 live
   malformed lines).

   [append_lines] and [append_jsonl] share this registry and cache.
   Per-path granularity lets appends to different files run concurrently. *)
type append_path_mutex_entry =
  { mutex : Stdlib.Mutex.t
  ; mutable active_waiters_and_holders : int
  }

let append_path_mutex_registry : (string, append_path_mutex_entry) Hashtbl.t =
  Hashtbl.create 32
let append_path_mutex_registry_mu = Stdlib.Mutex.create ()

(* Canonicalize the nearest existing ancestor directory via [Unix.realpath] and
   reattach any not-yet-created directory segments plus the leaf basename.
   Never call [Unix.realpath] directly on the target file path: at lock
   acquisition time the target file may not exist yet, and leaf symlinks must
   keep their directory-entry identity while symlinked parent directories
   converge to one mutex key. *)
let canonical_append_mutex_path path =
  let rec strip_trailing_slashes s =
    let len = String.length s in
    if len > 1 && Char.equal s.[len - 1] '/'
    then strip_trailing_slashes (String.sub s 0 (len - 1))
    else s
  in
  let trimmed = strip_trailing_slashes path in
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
;;

let acquire_append_path_entry key =
  Stdlib.Mutex.protect append_path_mutex_registry_mu (fun () ->
    match Hashtbl.find_opt append_path_mutex_registry key with
    | Some entry ->
      entry.active_waiters_and_holders <- entry.active_waiters_and_holders + 1;
      entry
    | None ->
      let entry =
        { mutex = Stdlib.Mutex.create ()
        ; active_waiters_and_holders = 1
        }
      in
      Hashtbl.add append_path_mutex_registry key entry;
      entry)
;;

let release_append_path_entry key entry =
  Stdlib.Mutex.protect append_path_mutex_registry_mu (fun () ->
    entry.active_waiters_and_holders <- entry.active_waiters_and_holders - 1;
    if entry.active_waiters_and_holders <= 0
    then Hashtbl.remove append_path_mutex_registry key)
;;

type append_path_mutex_key = string

let capture_append_path_mutex_key = canonical_append_mutex_path

let append_path_mutex_key_path key = key

let with_captured_append_path_mutex key f =
  let entry = acquire_append_path_entry key in
  Fun.protect
    ~finally:(fun () -> release_append_path_entry key entry)
    (fun () -> Stdlib.Mutex.protect entry.mutex f)
;;

let with_append_path_mutex path f =
  with_captured_append_path_mutex (capture_append_path_mutex_key path) f
;;

let try_with_append_path_mutex path f =
  let key = canonical_append_mutex_path path in
  let entry = acquire_append_path_entry key in
  Fun.protect
    ~finally:(fun () -> release_append_path_entry key entry)
    (fun () ->
       if not (Stdlib.Mutex.try_lock entry.mutex)
       then None
       else Some (Fun.protect ~finally:(fun () -> Stdlib.Mutex.unlock entry.mutex) f))
;;

let evict_inactive_cached_writer_for_path path =
  let canonical = canonical_append_mutex_path path in
  Fd_cache.invalidate canonical;
  if not (String.equal canonical path) then Fd_cache.invalidate path
;;

let append_path_mutex_count_for_testing () =
  Stdlib.Mutex.protect append_path_mutex_registry_mu (fun () ->
    Hashtbl.length append_path_mutex_registry)
;;

let canonical_append_mutex_path_for_testing = canonical_append_mutex_path

type append_io_error =
  { errno : Unix.error option
  ; detail : string
  }

exception Append_io_error of append_io_error

let () =
  Printexc.register_printer (function
    | Append_io_error { detail; _ } ->
      Some (Printf.sprintf "Fs_compat.Append_io_error(%S)" detail)
    | _ -> None)
;;

(* No byte of a failed append reaches the file later: the cached descriptor
   holds no buffer that a later append or a close could write out (#52980).
   [Fd_append_whole.run] removes the bytes a partial write added when the
   file is exactly as long as this call alone would have left it, and
   says so when it removed nothing.
   New lines are kept separate from unfinished bytes left by an earlier
   writer (#52974).
   The path is resolved once, and that one text is the lock's key and the
   cached writer's name. [Unix.realpath] keeps the runtime lock for the whole
   call on OCaml 5.5.2, so a second resolution held every other thread of
   this domain for as long again. *)
let append_lines_unix_result ~with_writer ~append ~io path content =
  let canonical = capture_append_path_mutex_key path in
  let write target =
    match append ~io target content with
    | Ok () -> Ok ()
    | Error
        (Fd_append_whole.Write_failed
          { write_failure = Fd_write_all.Operation_failed { exception_; backtrace; _ }
          ; rollback = _
          }) ->
      Printexc.raise_with_backtrace exception_ backtrace
    | Error
        ((Fd_append_whole.End_unreadable { error; _ }
         | Fd_append_whole.Write_failed
             { write_failure = Fd_write_all.Unix_error { error; _ }; rollback = _ })
         as failure) ->
      Error { errno = Some error; detail = canonical ^ ": " ^ Fd_append_whole.failure_to_string failure }
    | Error (Fd_append_whole.Write_failed { write_failure = Fd_write_all.No_progress _; _ } as failure) ->
      Error { errno = None; detail = canonical ^ ": " ^ Fd_append_whole.failure_to_string failure }
  in
  with_captured_append_path_mutex canonical (fun () ->
    match with_writer canonical write with
    | Ok result -> result
    | Error error ->
      Error { errno = Some error; detail = canonical ^ ": " ^ Unix.error_message error })
;;

let append_lines_unix_with ~with_writer ~append ~io path lines =
  match append_lines_unix_result ~with_writer ~append ~io path lines with
  | Ok () -> ()
  | Error error -> raise (Append_io_error error)
;;

let append_lines_unix_with_io ~io =
  append_lines_unix_with ~with_writer:Fd_cache.with_writer ~append:Fd_append_whole.run ~io
let append_lines_unix = append_lines_unix_with_io ~io:Fd_append_whole.unix_io
let append_lines_unix_with_io_for_testing = append_lines_unix_with_io

let append_lines_locked_unix ~write path lines =
  (* A POSIX lock belongs to the process. An idle cached writer for this
     inode could be evicted by another path and silently release a reader's
     lock. No descriptor for this append outlives its canonical path mutex. *)
  let with_writer path operation =
    match Fd_append_whole.open_target path with
    | exception Unix.Unix_error (errno,_,_) -> Error errno
    | target ->
        let fd = Fd_append_whole.descriptor target in
        match operation target with
        | result ->
            (match Unix.close fd with
             | () -> Ok result
             | exception Unix.Unix_error (errno,_,_) ->
                 (match result with Error _ -> Ok result | Ok () -> Error errno))
        | exception exn ->
            let backtrace = Printexc.get_raw_backtrace () in
            (try Unix.close fd with Unix.Unix_error _ -> ());
            Printexc.raise_with_backtrace exn backtrace in
  let rec lock_from_start fd command =
    try
      ignore (Unix.lseek fd 0 Unix.SEEK_SET);
      Unix.lockf fd command 0
    with
    | Unix.Unix_error (Unix.EINTR,_,_) -> lock_from_start fd command
    | Unix.Unix_error (errno,fn,_) ->
        raise (Append_io_error {errno=Some errno;detail=fn ^ " " ^ path ^ ": " ^ Unix.error_message errno}) in
  let append ~io target content = match target with
    | Fd_append_whole.Stream _ ->
        raise (Append_io_error {errno=Some Unix.EINVAL;detail="locked JSONL append requires a regular file: " ^ path})
    | Fd_append_whole.Regular_file fd ->
        (* POSIX lockf measures its range from the descriptor's current
           position, which the completed append or rollback changed. *)
        lock_from_start fd Unix.F_LOCK;
        Fun.protect ~finally:(fun () -> lock_from_start fd Unix.F_ULOCK)
          (fun () -> Fd_append_whole.run ~io target content) in
  let io = {Fd_append_whole.unix_io with write} in
  append_lines_unix_with ~with_writer ~append ~io path lines

let mkdir_p_unix (path : string) : unit =
  let require_directory p =
    match Unix.stat p with
    | { Unix.st_kind = Unix.S_DIR; _ } -> ()
    | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      raise (Unix.Unix_error (Unix.ENOTDIR, "mkdir", p))
  in
  let rec ensure_dir (p : string) : unit =
    if String.equal p "" || String.equal p "." || String.equal p "/"
    then ()
    else (
      match Unix.stat p with
      | { Unix.st_kind = Unix.S_DIR; _ } -> ()
      | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
        raise (Unix.Unix_error (Unix.ENOTDIR, "mkdir", p))
      | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        let parent = Stdlib.Filename.dirname p in
        if not (String.equal parent p) then ensure_dir parent;
        (try Unix.mkdir p 0o755 with
         | Unix.Unix_error (Unix.EEXIST, _, _) -> require_directory p)
      | exception Unix.Unix_error (Unix.ENOTDIR, _, _) ->
        raise (Unix.Unix_error (Unix.ENOTDIR, "mkdir", p)))
  in
  ensure_dir path
;;

(* Whole-file reads, writes and appends of regular files block in the
   kernel for as long as the disk takes, and eio_posix runs them on the
   calling fiber: a regular file never reports "not ready", so [readv] and
   [writev] are issued inline. On the live server a 2 MB [save_file] held
   the main domain 120-130 ms and a large [load_file] 40-50 ms per call
   (2026-09-06 fiber trace, labels [with_open_out] and [with_open_in]; RFC
   main-domain-scheduler-latency §8.8). Inside an Eio fiber the three
   primitives therefore run their Unix implementation on a system thread;
   outside Eio they run it inline, as before. *)
(* The label reaches the runtime-events ring as the fiber's suspend reason
   ([Systhread_host.run] suspends the caller under it, whichever domain runs
   the thread), and a trace reads a long run as "resumed from X, suspended on Y". With the file
   named, X and Y identify the code: a run between
   [fs-compat-append-file chat.jsonl] and [fs-compat-load-file memory.json]
   needs no further instrumentation to place. The basename alone keeps the
   label short and is unique enough among the stores a keeper touches. *)
let labelled operation path = operation ^ " " ^ Filename.basename path

let on_systhread ~label f =
  let result = Fs_compat_internal.Systhread_host.run ~label f in
  Eio.Fiber.check ();
  result
;;

(** Load entire file contents as string.
    Read on a system thread inside Eio, inline otherwise.
    @raises Sys_error on all I/O failures. *)
let load_file (path : string) : string =
  with_fs_or_fallback
    ~path
    ~fallback:(fun () -> load_file_unix path)
    (fun _fs ->
       on_systhread
         ~label:(labelled "fs-compat-load-file" path)
         (fun () -> load_file_unix path))
;;

let plain_read_under_mutex ~label path read =
  let work () = with_append_path_mutex path read in
  match execution_context () with
  | Non_eio -> work ()
  | Eio_fiber -> on_systhread ~label:(labelled label path) work
;;

let load_file_locked_with ~before_read path =
  plain_read_under_mutex ~label:"fs-compat-load-file-locked" path (fun () ->
    let input = Stdlib.open_in path in
    read_channel_and_close
      ~before_read:(fun () -> before_read (Unix.descr_of_in_channel input))
      path input)
;;

let load_lines_rev_locked_with ~before_read path =
  plain_read_under_mutex ~label:"fs-compat-load-lines-locked" path (fun () ->
    let input = Stdlib.open_in_bin path in
    Fun.protect ~finally:(fun () -> Stdlib.close_in_noerr input) (fun () ->
      before_read (Unix.descr_of_in_channel input);
      let rec loop reversed =
        match input_line input with
        | line -> loop (line :: reversed)
        | exception End_of_file -> reversed
      in
      loop []))
;;

let load_file_locked path = load_file_locked_with ~before_read:ignore path
let load_lines_rev_locked path = load_lines_rev_locked_with ~before_read:ignore path

module Locked_read_for_testing = struct
  let load_file = load_file_locked_with
  let load_lines_rev = load_lines_rev_locked_with
  let path_mutex_available path =
    Option.is_some (try_with_append_path_mutex path (fun () -> ()))
end

(* The write behind [save_file] and the atomic writers: the path guard on
   the fiber, the open, write and close wherever the caller runs it. The
   atomic writers run it inside their own blocking job. *)
let save_file_blocking (path : string) (content : string) : unit =
  test_exec_home_guard ~op:"save_file" path;
  save_file_unix path content
;;

(** Save string to file (overwrite).
    Written on a system thread inside Eio, inline otherwise.
    @raises Sys_error on all I/O failures. *)
let save_file (path : string) (content : string) : unit =
  test_exec_home_guard ~op:"save_file" path;
  with_fs_or_fallback
    ~path
    ~fallback:(fun () -> save_file_unix path content)
    (fun _fs ->
       on_systhread
         ~label:(labelled "fs-compat-save-file" path)
         (fun () -> save_file_unix path content))
;;

let save_file_atomic path content =
  Atomic_replace.save_file_atomic ~save_file:save_file_blocking path content
;;

let sync_file_and_parent_strict = Atomic_replace.sync_file_and_parent_strict

let save_file_atomic_rename_only path content =
  Atomic_replace.save_file_atomic_rename_only ~save_file:save_file_blocking path content
;;

type atomic_replace_failure_stage =
  Atomic_replace.atomic_replace_failure_stage =
  | Before_rename
  | After_rename

type atomic_replace_failure =
  Atomic_replace.atomic_replace_failure =
  { path : string
  ; stage : atomic_replace_failure_stage
  ; exception_ : exn
  ; backtrace : Printexc.raw_backtrace
  }

let atomic_replace_failure_to_string =
  Atomic_replace.atomic_replace_failure_to_string
;;

let save_file_atomic_staged path content =
  Atomic_replace.save_file_atomic_staged ~save_file:save_file_blocking path content
;;

let save_file_atomic_rename_only_staged path content =
  Atomic_replace.save_file_atomic_rename_only_staged ~save_file:save_file_blocking path content
;;

let save_file_atomic_strict_staged path content =
  Atomic_replace.save_file_atomic_strict_staged ~save_file:save_file_blocking path content
;;

let write_file_atomic_strict_staged_blocking path ~write =
  Atomic_replace.write_file_atomic_strict_staged_blocking path ~write
;;

let write_file_atomic_strict_staged path ~write =
  Atomic_replace.write_file_atomic_strict_staged path ~write
;;

let save_file_atomic_strict path content =
  Atomic_replace.save_file_atomic_strict ~save_file:save_file_blocking path content
;;

module Atomic_replace_for_testing = struct
  let save_file_atomic_strict_staged ?sync_file ~sync_parent path content =
    Atomic_replace.For_testing.save_file_atomic_strict_staged
      ?sync_file
      ~sync_parent
      ~save_file:save_file_blocking
      path
      content
  ;;

  let write_file_atomic_strict_staged ?sync_file ~sync_parent path ~write =
    Atomic_replace.For_testing.write_file_atomic_strict_staged
      ?sync_file
      ~sync_parent
      path
      ~write
  ;;
end
