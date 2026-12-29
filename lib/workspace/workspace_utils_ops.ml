open Masc_domain
open Workspace_utils_backend_setup
open Workspace_utils_paths_backend
open Result.Syntax


let validate_agent_name name =
  let+ _ = Validation.Id_shape.validate name in
  name

(* ============================================ *)
(* Sanitization helpers                         *)
(* ============================================ *)

let safe_filename = Common.safe_filename

(* ============================================ *)
(* Result-returning validators                  *)
(* ============================================ *)

let validate_agent_name_r name : (string, masc_error) result =
  (* Delegate to Validation module, convert error type *)
  Validation.Id_shape.validate name
  |> Result.map (fun _ -> name)
  |> Result.map_error (fun msg -> Agent (Agent_error.InvalidName msg))

let validate_task_id_r id : (string, masc_error) result =
  (* Delegate to Validation module, convert error type *)
  Validation.Task_id.validate id
  |> Result.map (fun _ -> id)
  |> Result.map_error (fun msg -> Task (Task_error.InvalidId msg))

(* ============================================ *)
(* Ensure initialized                           *)
(* ============================================ *)

(* Typed marker for the not-initialized case.

   Before: [ensure_initialized] raised [Invalid_argument "MASC not
   initialized. Use masc_init first."], and four downstream catch
   sites recovered the case via [Printexc.to_string +
   contains_casefold ... "masc not initialized"]. That was a
   string/substring classifier in cross-module
   form — a prose string round-tripped through the exception slot
   to carry semantic information.

   Registering a printer keeps existing telemetry/log paths that
   format the exception via [Printexc.to_string] unchanged. *)
exception Not_initialized

let () =
  Printexc.register_printer (function
    | Not_initialized -> Some "MASC not initialized."
    | _ -> None)

let ensure_initialized config =
  if not (is_initialized config) then raise Not_initialized

(* ============================================ *)
(* File I/O helpers                             *)
(* ============================================ *)

let mkdir_p path =
  Fs_compat.mkdir_p path

let read_json_local path =
  (* Treat blank/empty files as an empty object, consistent with
     [read_json] below. A blank JSON is a legitimate state for
     placeholders or newly-created agent metadata files, and does not
     warrant a WARN log line. *)
  match Safe_ops.read_file_safe path with
  | Error msg ->
    Log.Misc.warn "[read_json_local] %s" msg;
    `Assoc []
  | Ok content ->
    let trimmed = String.trim content in
    if trimmed = "" then `Assoc []
    else match Safe_ops.parse_json_safe ~context:path trimmed with
      | Ok json -> json
      | Error msg ->
        Log.Misc.warn "[read_json_local] %s" msg;
        `Assoc []

let read_json_local_result path =
  Safe_ops.read_json_file_safe path

type read_json_error =
  | Json_read_exn of exn
  | Json_read_error of string

let parse_json_content_result ~context content =
  let trimmed = String.trim content in
  if trimmed = "" then Ok (`Assoc [])
  else Safe_ops.parse_json_off_fiber ~context trimmed

let read_agent_json_file_opt path =
  try
    match Fs_compat.load_regular_file_opt path with
    | Ok None -> Ok None
    | Ok (Some content) ->
        parse_json_content_result ~context:path content
        |> Result.map Option.some
        |> Result.map_error (fun msg -> Json_read_error msg)
    | Error (Fs_compat.Regular_file_unix_error { error; function_name; argument }) ->
        Error (Json_read_exn (Unix.Unix_error (error, function_name, argument)))
    | Error (Fs_compat.Regular_file_unreadable detail) ->
        Error (Json_read_error detail)
    | Error (Fs_compat.Not_a_regular_file _ as error) ->
        let detail = Fs_compat.regular_file_read_error_to_string error in
        Error (Json_read_error (Printf.sprintf "%s: %s" path detail))
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn -> Error (Json_read_exn exn)

type encoded_json = string

let json_string_width text ~pos ~len =
  let stop = pos + len in
  let rec ascii_prefix current =
    if current >= stop then current - pos
    else if Char.Ascii.is_valid text.[current] then ascii_prefix (current + 1)
    else
      (* ASCII bytes each occupy one scalar. Let Format retain its Unicode
         and invalid-sequence semantics for the rest of the substring. *)
      current - pos
      + Format.utf_8_scalar_width text ~pos:current ~len:(stop - current)
  in
  ascii_prefix pos

let encode_json_pretty json =
  let json = Safe_ops.sanitize_json_utf8 json in
  Format.asprintf "%a"
    (fun formatter value ->
      let output = Format.pp_get_formatter_out_functions formatter () in
      Format.pp_set_formatter_out_functions formatter
        { output with out_width = json_string_width };
      Yojson.Safe.pretty_print formatter value)
    json

let encode_repaired_json_compact json =
  match Yojson.Safe.to_string json with
  | text -> Ok text
  | exception Yojson.Json_error message -> Error message

let encode_json_compact_with_value json =
  let repaired = Safe_ops.sanitize_json_utf8 json in
  Result.map (fun encoded -> encoded, repaired) (encode_repaired_json_compact repaired)

let readable_json ~read json =
  let written = Safe_ops.sanitize_json_utf8 json in
  if written == json then Ok json
  else
    match read written with
    | Ok _ -> Ok written
    | Error detail -> Error ("not written, its reader would refuse it: " ^ detail)

let write_encoded_json_local path (content : encoded_json) =
  try
    mkdir_p (Filename.dirname path);
    Fs_compat.save_file_atomic path content
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)

let write_json_local path json = write_encoded_json_local path (encode_json_pretty json)

let read_json config path =
  match key_of_path config path with
  | Some key -> begin
      match config.backend with
      | FileSystem _ when Sys.file_exists path -> read_json_local path
      | Memory _ | FileSystem _ ->
      match backend_get config ~key with
      | Ok (Some content) ->
          (let trimmed = String.trim content in
           if trimmed = "" then `Assoc []
           else match Safe_ops.parse_json_safe ~context:"read_json" trimmed with
           | Ok json -> json
           | Error msg ->
             Log.Misc.warn "[read_json] %s" msg;
             `Assoc [])
      | Ok None -> `Assoc []
      | Error e ->
        Log.Misc.warn "[read_json] backend_get failed for %s: %s" key (Backend_types.show_error e);
        `Assoc []
    end
  | None -> read_json_local path

(* A missing key or file is [Ok None], never an empty object, so a caller
   decoding the value cannot mistake absence for a document that violates its
   schema (#29562). A blank file is present and says nothing: an [Error], not
   absence. Each caller decides what [Ok None] means for its own store. *)
type json_doc_error =
  | Json_doc_unreadable of string
  | Json_doc_unparsable of string
  | Json_doc_blank

let json_doc_error_to_string = function
  | Json_doc_unreadable detail -> "unreadable: " ^ detail
  | Json_doc_unparsable detail -> "unparsable: " ^ detail
  | Json_doc_blank -> "blank document"

let parse_json_doc ~context content =
  let trimmed = String.trim content in
  if String.equal trimmed "" then Error Json_doc_blank
  else
    Safe_ops.parse_json_off_fiber ~context trimmed
    |> Result.map Option.some
    |> Result.map_error (fun detail -> Json_doc_unparsable detail)

(* [Sys.file_exists] and some readers collapse inaccessible names and
   missing targets. Only an absent directory entry is a missing document.
   A Memory key never borrows the local mirror's presence. *)
let confirm_document_absence config path =
  match config.backend with
  | Memory _ when Option.is_some (key_of_path config path) -> Ok None
  | Memory _ | FileSystem _ ->
      match Workspace_document_presence.local_presence path with
      | Absent -> Ok None
      | Present -> Error "document entry present but content unavailable"
      | Unavailable detail -> Error detail

let read_json_doc config path =
  let raw = match config.backend, key_of_path config path with
    | Memory _, Some key ->
        backend_get config ~key
        |> Result.map_error (fun error ->
            Printf.sprintf "backend_get failed for %s: %s" key (Backend_types.show_error error))
    | FileSystem _, _ | Memory _, None -> Workspace_document_presence.local_contents path in
  match raw with
  | Error detail -> Error (Json_doc_unreadable detail)
  | Ok None -> Ok None
  | Ok (Some content) -> parse_json_doc ~context:path content

let read_text config path =
  match key_of_path config path with
  | Some key ->
      backend_get config ~key
      |> Result.fold
           ~ok:(function
             | Some content ->
               Safe_ops.repair_utf8_text ~surface:"workspace_text" ~path content
             | None -> "")
           ~error:(fun e ->
             Log.Misc.warn "[read_text] backend_get failed for %s: %s" key (Backend_types.show_error e);
             "")
  | None ->
      if Fs_compat.file_exists path then
        Fs_compat.load_file path
        |> Safe_ops.repair_utf8_text ~surface:"workspace_text" ~path
      else ""

let should_dual_write_local (config : config) =
  match config.backend with
  | FileSystem _ -> false
  | Memory _ -> true

type write_json_commit = { mirror_error : string option }

let backend_set_error key error =
  Printf.sprintf "backend_set failed for %s: %s" key (Backend_types.show_error error)

let write_encoded_json_commit_result config path (content : encoded_json) =
  match key_of_path config path with
  | Some key ->
      (match backend_set config ~key ~value:content with
       | Error error -> Error (backend_set_error key error)
       | Ok () ->
         let mirror_error =
           if should_dual_write_local config
           then
             match write_encoded_json_local path content with
             | Ok () -> None
             | Error message ->
               Some
                 (Printf.sprintf
                    "local mirror write failed for %s: %s"
                    path
                    message)
           else None
         in
         Ok { mirror_error })
  | None ->
      write_encoded_json_local path content
      |> Result.map_error (fun msg ->
           Printf.sprintf "local write failed for %s: %s" path msg)
      |> Result.map (fun () -> { mirror_error = None })

let write_encoded_json_commit_with_file_version config path (content : encoded_json) =
  match config.backend, key_of_path config path with
  | FileSystem fs, Some key ->
    Backend.FileSystem.set_with_file_version fs key content
    |> Result.map_error (backend_set_error key)
    |> Result.map (fun version -> { mirror_error = None }, version)
  | Memory _, _ | FileSystem _, None ->
    write_encoded_json_commit_result config path content
    |> Result.map (fun commit -> commit, None)

let write_json_commit_result config path json =
  write_encoded_json_commit_result config path (encode_json_pretty json)

let write_encoded_json_result config path content =
  match write_encoded_json_commit_result config path content with
  | Error message -> Error message
  | Ok { mirror_error = None } -> Ok ()
  | Ok { mirror_error = Some message } -> Error message

let write_json_result config path json =
  write_encoded_json_result config path (encode_json_pretty json)

let write_json config path json =
  match write_json_result config path json with
  | Ok () -> ()
  | Error msg ->
      Log.Misc.warn "write_json failed for %s: %s"
        (match key_of_path config path with
         | Some key -> key
         | None -> path)
        msg

let write_text_local path content =
  try
    mkdir_p (Filename.dirname path);
    Fs_compat.save_file_atomic_strict path content
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e -> Error (Printexc.to_string e)

let write_text config path content =
  match key_of_path config path with
  | Some key ->
      backend_set config ~key ~value:content
      |> Result.iter_error (fun e ->
           Log.Misc.warn "write_text backend_set failed for %s: %s" key
             (Backend_types.show_error e));
      if should_dual_write_local config then
        (* Keep a plaintext mirror for non-filesystem backends so local fallback reads stay fresh. *)
        write_text_local path content
        |> Result.iter_error (fun msg ->
             Log.Misc.warn "write_text: local mirror write failed for %s: %s" path msg)
  | None ->
      write_text_local path content
      |> Result.iter_error (fun msg ->
           Log.Misc.warn "write_text: local write failed for %s: %s" path msg)

let delete_path config path =
  match key_of_path config path with
  | Some key ->
      backend_delete config ~key
      |> Result.fold
           ~ok:(fun _ ->
             if should_dual_write_local config then try Sys.remove path with Sys_error _ -> ())
           ~error:(fun e ->
             Log.Misc.error "delete_path: backend_delete failed for %s: %s" key
               (Backend_types.show_error e))
  | None -> if Sys.file_exists path then Sys.remove path

let path_exists config path =
  match key_of_path config path with
  | Some key ->
      (match config.backend with
       | FileSystem _ -> Sys.file_exists path || backend_exists config ~key
       | Memory _ -> backend_exists config ~key)
  | None -> Sys.file_exists path

let read_json_opt config path =
  match key_of_path config path with
  | Some key -> (
      backend_get config ~key
      |> Result.fold
           ~ok:(function
             | Some content ->
                 let trimmed = String.trim content in
                 if trimmed = "" then None
                 else
                   Safe_ops.parse_json_safe ~context:"read_json_opt" trimmed
                   |> Result.fold
                        ~ok:(fun json -> Some json)
                        ~error:(fun msg ->
                          Log.Misc.warn "[read_json_opt] %s" msg;
                          None)
             | None -> None)
           ~error:(fun e ->
             Log.Misc.warn "[read_json_opt] backend_get failed for %s: %s" key (Backend_types.show_error e);
             None))
  | None ->
      if Sys.file_exists path then Some (read_json_local path)
      else None

let is_fd_pressure_exn exn =
  match System_error_class.classify_exn exn with
  | System_error_class.Fd_exhaustion -> true
  | System_error_class.Disk_exhaustion
  | System_error_class.Permission_denied
  | System_error_class.Connection_refused
  | System_error_class.Timeout
  | System_error_class.Other _ -> false
;;

type read_agent_error =
  | Agent_fd_pressure of exn
  | Agent_read_error of string

let read_agent_json_from_backend config key =
  let* content_opt =
    backend_get config ~key
    |> Result.map_error (fun e ->
         Json_read_error
           (Printf.sprintf
              "[read_agent] backend_get failed for %s: %s"
              key
              (Backend_types.show_error e)))
  in
  match content_opt with
  | Some content ->
      parse_json_content_result ~context:"read_agent" content
      |> Result.map Option.some
      |> Result.map_error (fun msg -> Json_read_error msg)
  | None -> Ok None

let read_agent_json_result config path =
  (* For a physical listing the directory entry is the authority. Converting
     a failed read to a backend key can turn a literal colon into a slash
     and silently substitute a different agent. *)
  match config.backend with
  | FileSystem _ -> read_agent_json_file_opt path
  | Memory _ ->
      match key_of_path config path with
      | Some key -> read_agent_json_from_backend config key
      | None -> read_agent_json_file_opt path

let read_agent_if_present config path =
  let* document =
    read_agent_json_result config path
    |> Result.map_error (function
         | Json_read_exn exn when is_fd_pressure_exn exn -> Agent_fd_pressure exn
         | Json_read_exn exn -> Agent_read_error (Printexc.to_string exn)
         | Json_read_error msg -> Agent_read_error msg)
  in
  match document with
  | None ->
      confirm_document_absence config path
      |> Result.map_error (fun detail -> Agent_read_error detail)
  | Some json ->
      Masc_domain.agent_of_yojson json
      |> Result.map Option.some
      |> Result.map_error (fun msg -> Agent_read_error msg)

let read_agent_result config path =
  let* agent = read_agent_if_present config path in
  match agent with
  | Some agent -> Ok agent
  | None -> Error (Agent_read_error (Printf.sprintf "File not found: %s" path))

let read_agent config path =
  read_agent_result config path
  |> Result.map_error (function
       | Agent_fd_pressure exn ->
           let detail = Printexc.to_string exn in
           "fd_pressure_io: " ^ detail
       | Agent_read_error msg -> msg)

(* ============================================ *)
(* File locking                                 *)
(* ============================================ *)

let sleep_lock_retry ?clock delay =
  match clock with
  | Some clock -> Eio.Time.sleep clock delay
  | None -> Time_compat.sleep delay

(* A lease names one acquisition, not one process. [node_id] is shared by
   every fiber of a MASC process, so with it as the owner an expired lease
   taken over by another fiber of the same process still looked like ours:
   the original holder would pass an owner check, commit over the newer
   holder's work and delete the newer holder's lock on release. The
   acquisition token keeps [node_id] as its prefix for operators reading lock
   files, and adds the pid and a process-wide sequence so no two acquisitions
   share an owner. *)
type held_lease =
  { lease_scope : string
  ; lease_key : string
  ; lease_turn : Workspace_lease_line.turn
  ; lease_owner : string
  ; lease_ttl_seconds : int
  }

(* Lock keys are relative to a backend's base path, so two workspaces share
   the key [tasks:.backlog]. A lease is looked up by the backend it lives in
   as well as by key; otherwise a write to one workspace nested inside
   another's lock would pick the inner workspace's lease. The backend is
   named by its physical root, the same root its lease fence is named from:
   two configs that spell one directory differently (a link, [..]) find one
   another's leases, and a root that cannot be resolved is an error rather
   than a fallback to the raw spelling. *)
let lease_scope config =
  match config.backend with
  | FileSystem t ->
      Result.map_error Backend_types.show_error (Backend.FileSystem.physical_root t)
  | Memory _ -> Ok config.backend_config.base_path

let fresh_lease config key ~scope =
  let turn = Workspace_lease_line.new_turn () in
  { lease_scope = scope
  ; lease_key = key
  ; lease_turn = turn
  ; lease_owner =
      (* DET-OK: the pid only distinguishes owner tokens of processes that
         share a node_id; no decision reads it. *)
      Printf.sprintf "%s#%d.%d" config.backend_config.node_id (Unix.getpid ())
        (Workspace_lease_line.turn_number turn)
  ; lease_ttl_seconds = config.lock_expiry_minutes * 60
  }

(* The leases the current fiber holds, innermost first. Fiber-local rather
   than threaded through every [with_file_lock] callback: the writer that
   publishes under it ([Workspace_backlog.write_backlog_result]) runs on the
   fiber that acquired, and a binding follows [Eio.Fiber.fork] (the
   [Eio_context] precedent). A raw systhread has no Eio context, binds
   nothing, and also never waits on the domain pool — the wait this binding
   exists to fence. *)
let held_leases_key : held_lease list Eio.Fiber.key = Eio.Fiber.create_key ()

let current_held_leases () =
  match Eio_guard.execution_context () with
  | Eio_guard.Non_eio -> []
  | Eio_guard.Eio_fiber ->
    (match Eio.Fiber.get held_leases_key with
     | Some leases -> leases
     | None -> [])

let with_held_lease lease f =
  match Eio_guard.execution_context () with
  | Eio_guard.Non_eio -> f ()
  | Eio_guard.Eio_fiber ->
    Eio.Fiber.with_binding held_leases_key (lease :: current_held_leases ()) f

type lease_failure =
  | Lease_refused of System_error.lock_refusal
  | Lease_root_unresolved of string

(* A cancelled attempt has not taken the lease, as
   [Workspace_lease_acquisition] requires: once the backend holds the lease's
   fence it checks for cancellation one last time, and then masks it until
   the attempt has answered ([File_lock_eio.with_durable_lock_observed]). *)
let lease_attempt config lease () =
  match
    backend_acquire_lock config ~key:lease.lease_key
      ~ttl_seconds:lease.lease_ttl_seconds ~owner:lease.lease_owner
  with
  | Ok true -> true
  | Ok false | Error _ -> false

(* The fibers of this process that acquire one lease stand in one line
   ([Workspace_lease_line]). The line is named by the lease's own identity,
   the backend's physical root and the key. A name with a NUL byte is the
   name of no path, so [with_named_file_lock_r] never gives it to a lock
   file. *)
let lease_line_name ~scope ~key = String.concat "\000" [ "workspace-lease"; scope; key ]

(* Returns when the lifetime the lease was acquired with has passed. A commit
   under the lease renews it in the backend and not here, so a holder that
   outlives this ends its turn while its lease may still be good; the next
   fiber then polls, as any other caller does. The backend compares
   wall-clock times and this sleeps a length of time, so a wall clock set
   forward ends the backend's lease first; a fiber behind a holder that is
   still at work makes no attempt until this returns. *)
let lease_ended clock lease () =
  Eio.Time.sleep clock (float_of_int lease.lease_ttl_seconds)

let with_lease config lease f =
  Common.protect ~module_name:"workspace_utils" ~finally_label:"finalizer"
    ~finally:(fun () ->
      let release () =
        backend_release_lock config ~key:lease.lease_key ~owner:lease.lease_owner
        |> Result.iter_error (fun e ->
             let msg =
               match e with
               | Backend_types.NotFound s | IOError s | InvalidKey s
               | AlreadyExists s -> s
             in
             Log.Workspace.warn "lock release failed for %s: %s" lease.lease_key
               msg) in
      match Eio_guard.execution_context () with
      | Eio_guard.Eio_fiber -> Eio.Cancel.protect release
      | Eio_guard.Non_eio -> release ())
    (fun () -> with_held_lease lease f)

(* Runs [work] under the lease of [key]. An Eio fiber given a clock takes its
   turn ([Workspace_lease_acquisition.in_turn]): the lifetime of a lease is
   slept on the clock, beside the work. Any other caller polls. *)
let with_lease_acquisition ?clock config key work =
  match lease_scope config with
  | Error detail -> Error (Lease_root_unresolved detail)
  | Ok scope ->
    let lease = fresh_lease config key ~scope in
    let attempt = lease_attempt config lease in
    let work () = with_lease config lease (fun () -> work lease) in
    (match Eio_guard.execution_context (), clock with
     | Eio_guard.Eio_fiber, Some clock ->
       Workspace_lease_acquisition.in_turn
         ~sleep:(Eio.Time.sleep clock)
         ~lease_ended:(lease_ended clock lease)
         ~name:(lease_line_name ~scope ~key)
         ~holding:(List.map (fun held -> held.lease_turn) (current_held_leases ()))
         lease.lease_turn attempt work
     | Eio_guard.Eio_fiber, None | Eio_guard.Non_eio, _ ->
       Result.map work
         (Workspace_lease_acquisition.poll ~sleep:(sleep_lock_retry ?clock) attempt))
    |> Result.map_error (fun refusal ->
      (* #9645: surface refused lock requests as a fleet-wide metric.  Hook
         is wired by [lib/workspace.ml] at startup. *)
      (Atomic.get Workspace_hooks.distributed_lock_acquire_failed_fn) ~key refusal;
      Lease_refused refusal)

let with_distributed_lock ?clock config key f =
  match with_lease_acquisition ?clock config key (fun _lease -> f ()) with
  | Ok value -> value
  | Error failure ->
    let detail =
      match failure with
      | Lease_refused refusal -> System_error.lock_refusal_to_string refusal
      | Lease_root_unresolved detail -> detail
    in
    invalid_arg
      (Printf.sprintf "Failed to acquire distributed lock for key: %s (%s)" key detail)

let with_distributed_lock_r ?clock config key f : ('a, masc_error) result =
  with_lease_acquisition ?clock config key (fun lease ->
    f ~lock_name:(lease_line_name ~scope:lease.lease_scope ~key:lease.lease_key))
  |> Result.map_error (function
    | Lease_refused refusal -> System (System_error.LockContention { key; refusal })
    | Lease_root_unresolved detail ->
      System
        (System_error.IoError (Printf.sprintf "distributed lock %s: %s" key detail)))

type lease_commit_refusal =
  | Lease_lost of { key : string; holder : string option }
  | Lease_unverifiable of { key : string; detail : string }

let lease_commit_refusal_to_string = function
  | Lease_lost { key; holder = Some holder } ->
      Printf.sprintf "lock %s is now held by %s" key holder
  | Lease_lost { key; holder = None } ->
      Printf.sprintf "lock %s is no longer held" key
  | Lease_unverifiable { key; detail } ->
      Printf.sprintf "lock %s could not be checked: %s" key detail

let commit_under_held_lease config path publish =
  match key_of_path config path, config.backend with
  | None, _ | Some _, Memory _ -> Ok (publish ())
  | Some key, FileSystem _ -> (
      let held =
        List.filter
          (fun lease -> String.equal lease.lease_key key)
          (current_held_leases ())
      in
      let held_here =
        match held with
        | [] -> Ok None
        | _ :: _ ->
            Result.map
              (fun scope ->
                List.find_opt
                  (fun lease -> String.equal lease.lease_scope scope)
                  held)
              (lease_scope config)
      in
      match held_here with
      | Error detail -> Error (Lease_unverifiable { key; detail })
      | Ok None -> Ok (publish ())
      | Ok (Some lease) -> (
          match
            backend_commit_under_lease config ~key
              ~ttl_seconds:lease.lease_ttl_seconds ~owner:lease.lease_owner
              publish
          with
          | Ok (Ok published) -> Ok published
          | Ok (Error { Backend.FileSystem.holder }) ->
              Error (Lease_lost { key; holder })
          | Error error ->
              Error
                (Lease_unverifiable
                   { key; detail = Backend_types.show_error error })))

let with_file_lock_impl ?clock config path f =
  match key_of_path config path with
  | None ->
      (* Fix 2: Use cooperative Eio.Mutex instead of blocking Unix.lockf.
         Single-process assumption (MASC runs as one process). *)
      File_lock_eio.with_lock path f
  | Some key -> (
      match config.backend with
      | Memory _ ->
          (* Memory backend is single-process but still multi-fiber.
             Serialize same-path updates cooperatively to avoid read-modify-write
             races in append/readback helpers. *)
          File_lock_eio.with_mutex path f
      | FileSystem _ ->
          with_distributed_lock ?clock config key f)

let with_file_lock config path f =
  with_file_lock_impl ?clock:(Eio_context.get_clock_opt ()) config path f

(* Each branch hands [f] the name its lock is known by in this process: the
   canonical path a path lock or mutex is keyed by, or the name a lease's
   turns are taken under. *)
let with_named_file_lock_r_impl ?clock config path f : ('a, masc_error) result =
  match key_of_path config path with
  | None ->
      (* Fix 2: Cooperative lock — same as with_file_lock *)
      let lock_name = File_lock_eio.canonical_table_key path in
      File_lock_eio.with_lock_canonical lock_name (fun () -> Ok (f ~lock_name))
  | Some key -> (
      match config.backend with
      | Memory _ ->
          let lock_name = File_lock_eio.canonical_table_key path in
          File_lock_eio.with_mutex_canonical lock_name (fun () -> Ok (f ~lock_name))
      | FileSystem _ ->
          with_distributed_lock_r ?clock config key f)

let with_named_file_lock_r config path f : ('a, masc_error) result =
  with_named_file_lock_r_impl ?clock:(Eio_context.get_clock_opt ()) config path f

let with_file_lock_r config path f : ('a, masc_error) result =
  with_named_file_lock_r config path (fun ~lock_name:_ -> f ())

type 'a try_file_lock = Lock_acquired of 'a | Lock_contended | Lock_unavailable of string

let try_with_file_lock config path f =
  match key_of_path config path with
  | None -> Lock_unavailable "file lock path is outside the workspace backend"
  | Some key ->
    (match config.backend with
     | Memory _ ->
       (match File_lock_eio.try_with_mutex path f with
        | Some result -> Lock_acquired result | None -> Lock_contended)
     | FileSystem _ ->
       (match Eio_guard.execution_context () with
        | Eio_guard.Non_eio -> Lock_unavailable "a filesystem lease requires an Eio fiber for fencing"
        | Eio_guard.Eio_fiber ->
          (match lease_scope config with
           | Error detail -> Lock_unavailable detail
           | Ok scope ->
             let lease = fresh_lease config key ~scope in
             let attempt_once ~while_held =
               match backend_try_acquire_lock config ~key ~ttl_seconds:lease.lease_ttl_seconds
                       ~owner:lease.lease_owner with
               | Ok true -> Lock_acquired (while_held (fun () -> with_lease config lease f))
               | Ok false -> Lock_contended
               | Error error -> Lock_unavailable (Backend_types.show_error error)
             in
             (match Eio_context.get_clock_opt () with
              | None -> attempt_once ~while_held:(fun work -> work ())
              | Some clock ->
                (* One attempt takes a turn in the line of
                   [with_lease_acquisition] only if nobody has one. Taking
                   the lease beside the line would take it ahead of the
                   fibers that wait there, and its release would wake none
                   of them. *)
                (match
                   Workspace_lease_line.try_with_turn
                     ~name:(lease_line_name ~scope ~key)
                     lease.lease_turn
                     (fun ~give_back ->
                        attempt_once
                          ~while_held:
                            (Workspace_lease_acquisition.while_lease_lasts
                               ~lease_ended:(lease_ended clock lease)
                               ~give_back))
                 with
                 | Some attempted -> attempted
                 | None -> Lock_contended)))))

(* ============================================ *)
(* Event logging                                *)
(* ============================================ *)

exception Event_log_append_failed of
    { path : string
    ; error : Fs_compat.private_jsonl_append_error
    ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
    }

let () =
  Printexc.register_printer (function
    | Event_log_append_failed { path; error; cleanup_failure } ->
      Some
        (Printf.sprintf "task event append to %s failed: %s%s" path
           (Fs_compat.private_jsonl_append_error_to_string error)
           (match cleanup_failure with
            | None -> ""
            | Some failure ->
              "; cleanup: " ^ Fs_compat.private_jsonl_operation_failure_to_string failure))
    | _ -> None)

let log_event_at config ~at event_json =
  (* Two gmtime calls used to pick the month and the day, so a midnight
     between them filed the last day of one month under the next one's
     directory. [Jsonl_writer] runs one call behind both (#27143). *)
  let dated = Dated_jsonl.Store.dated_path (task_ledger config) ~ts:at in
  let path = dated.Dated_jsonl.Store.path in
  (* A server that died inside an append leaves bytes after the last newline;
     this append cuts them under the file's lock, so the new row never joins
     onto them. *)
  match
    Fs_compat.append_private_jsonl_durable_locked_result
      path (Yojson.Safe.to_string event_json ^ "\n")
  with
  | Fs_compat.Private_file_succeeded () -> ()
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { cleanup_failure; _ } ->
    (* The row is durable; raising would invite a caller to write it twice. *)
    Log.Misc.warn "task event append to %s committed; descriptor cleanup failed: %s"
      path (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
  | Fs_compat.Private_file_failed error ->
    raise (Event_log_append_failed { path; error; cleanup_failure = None })
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    raise
      (Event_log_append_failed { path; error; cleanup_failure = Some cleanup_failure })

let log_event config event_json = log_event_at config ~at:(Time_compat.now ()) event_json

let log_verification_event config (history : Patchbay_task_input.verification_history) =
  let path = (Dated_jsonl.Store.dated_path (task_ledger config)
                ~ts:history.recorded_at).path in
  let entry = history.entry in
  let event_type = Safe_ops.json_string_opt "type" entry in
  let verification_id = Safe_ops.json_string_opt "verification_id" entry in
  let open Workspace_task_loop_event in
  let task_key = if event_type = Some verdict_type then Key.verdict_task else Key.transition_task in
  let task = Safe_ops.json_string_opt task_key entry in
  let find_event line =
    match Yojson.Safe.from_string line with
    | row when Safe_ops.json_string_opt Key.event_type row = event_type
               && Safe_ops.json_string_opt "verification_id" row = verification_id
               && Safe_ops.json_string_opt task_key row = task -> Some row
    | _ -> None
    | exception Yojson.Json_error _ -> None
  in
  let decide (snapshot : unit Fs_compat.private_jsonl_rows_from_cursor) =
    match List.find_map find_event (String.split_on_char '\n' snapshot.rows) with
    | Some previous when previous = entry -> None, Ok ()
    | Some _ -> None, Error "conflicting Task history for this verification"
    | None -> Some (Yojson.Safe.to_string entry ^ "\n"), Ok ()
  in
  match
    Fs_compat.update_private_jsonl_after_cursor_durable_locked_result
      ~confirm_existing:true path ~after:(fun _ -> None) decide
  with
  | Fs_compat.Private_file_succeeded result -> result
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
    Log.Misc.warn "verification history %s descriptor cleanup failed: %s"
      path (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
    value
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
    Error (Fs_compat.durable_append_error_to_string error)
  | exception ((Unix.Unix_error _ | Sys_error _) as error) ->
    Error (Printexc.to_string error)
