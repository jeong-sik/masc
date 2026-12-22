open Workspace_utils_backend_setup

(* The workspace's state root, [<base>/.masc]. *)
let masc_dir config = Common.masc_dir_from_base_path ~base_path:config.base_path

type expected_workspace_error =
  | Invalid_workspace_precondition
  | Workspace_precondition_failed

let read_precondition_admission_header = "x-masc-workspace-read", "matched-v1"

(* The same admission check is used by HTTP operator writes and the TUI's
   task cancellation. Compare canonical roots against the config captured
   by the receiving request, before any durable operation is dispatched. *)
let validate_expected_workspace ~config args =
  match args with
  | `Assoc fields ->
    (match List.filter (fun (key, _) -> String.equal key "expected_workspace") fields with
     | [] -> Ok args
     | [_, `Assoc expected] when List.length expected = 2 ->
       (match List.assoc_opt "base_path" expected, List.assoc_opt "masc_root" expected with
        | Some (`String base), Some (`String root)
          when base <> "" && root <> ""
               && not (Filename.is_relative base) && not (Filename.is_relative root) ->
          let matches =
            try String.equal base (Unix.realpath config.base_path)
                && String.equal root (Unix.realpath (masc_dir config))
            with Unix.Unix_error _ -> false
          in
          if matches then Ok (`Assoc (List.remove_assoc "expected_workspace" fields))
          else Error Workspace_precondition_failed
        | _ -> Error Invalid_workspace_precondition)
     | _ -> Error Invalid_workspace_precondition)
  | _ -> Error Invalid_workspace_precondition

(* The sentence a refusal of [validate_expected_workspace] shows, on every
   surface that reports it. *)
let expected_workspace_error_message = function
  | Invalid_workspace_precondition -> "invalid expected_workspace precondition"
  | Workspace_precondition_failed -> "workspace precondition failed"

let agents_dirname = "agents"
let agents_dir config = Filename.concat (masc_dir config) agents_dirname
(* Segment names for the task store, exposed so a reader holding only a
   masc_dir string composes the same path this accessor does. *)
let tasks_dirname = "tasks"
let backlog_filename = "backlog.json"
let tasks_dir config = Filename.concat (masc_dir config) tasks_dirname
let messages_dirname = "messages"
let messages_dir config = Filename.concat (masc_dir config) messages_dirname
let state_filename = "state.json"
let state_path config = Filename.concat (masc_dir config) state_filename

(* A committed message is filed as
   "<seq>_<agent>_<request-id>" ^ [committed_message_suffix], the sequence
   zero-padded to nine digits by the one site that writes it
   ([Workspace_broadcast.message_file]).

   The sequence is the order readers page through, so the reader that sorts by
   it and the bootstrap that resumes it read the name the same way. Only a
   name that ends with [committed_message_suffix] and opens with a positive
   decimal sequence is a committed message. The backend's atomic write stages
   the row under a reserved sibling name outside the message grammar.

   Leading digits are read whatever their width, because a number is what the
   field means: a parser that demanded exactly nine digits would skip every
   message the day the width changed. *)
let committed_message_suffix = "_broadcast.json"

let message_seq_of_filename name =
  if not (Filename.check_suffix name committed_message_suffix) then None
  else
    match String.index_opt name '_' with
    | None -> None
    | Some at ->
      let leader = String.sub name 0 at in
      if String.equal leader "" || not (String.for_all Char.Ascii.is_digit leader)
      then None
      else (
        match int_of_string_opt leader with
        | Some seq when seq > 0 -> Some seq
        | Some _ | None -> None)
let backlog_path config = Filename.concat (tasks_dir config) backlog_filename
let archive_filename = "tasks-archive.json"
let archive_path config = Filename.concat (masc_dir config) archive_filename

(* Keeper OUTPUT directory (server-written state + sidecars). The
   trailing segment is [Common.keepers_runtime_dirname] — the single literal,
   shared with [Common.keepers_runtime_dir_of_base] — so the input/output
   relocation flips one constant, not a call-site sweep. Callers holding only a
   base_path, and workspace-internal / accountability modules that cannot depend
   on Workspace without a cycle, use the Common variant instead. *)
let keepers_runtime_dir config =
  Filename.concat (masc_dir config) Common.keepers_runtime_dirname

(* The workspace's state root as [Dated_jsonl.Store] takes it. Made here so
   a caller with a config does not spell the directory itself. *)
let dated_store_root config = Dated_jsonl.Store.root_of_base_path ~base_path:config.base_path

(** Shared in-memory pubsub for FileSystem and Memory backends.
    All supported backends now share the same in-memory pubsub. *)
let shared_pubsub = Backend_types.Pubsub_mem.create ()

(** Adapt Backend get (returns Ok string | Error NotFound) to
    the (string option, error) result shape used by all callers. *)
let backend_get config ~key =
  let result = match config.backend with
    | Memory t -> Backend.Memory.get t key
    | FileSystem t -> Backend.FileSystem.get t key
  in
  (match result with
   | Ok v -> Ok (Some v)
   | Error (Backend_types.NotFound _) -> Ok None
   | Error (Backend_types.AlreadyExists _ | Backend_types.IOError _
           | Backend_types.InvalidKey _) as err -> err)

let backend_set config ~key ~value =
  match config.backend with
  | Memory t -> Backend.Memory.set t key value
  | FileSystem t -> Backend.FileSystem.set t key value

(** Adapt Backend delete (returns Ok unit | Error NotFound) to
    the (bool, error) result shape. *)
let backend_delete config ~key =
  let result = match config.backend with
    | Memory t -> Backend.Memory.delete t key
    | FileSystem t -> Backend.FileSystem.delete t key
  in
  (match result with
   | Ok () -> Ok true
   | Error (Backend_types.NotFound _) -> Ok false
   | Error (Backend_types.AlreadyExists _ | Backend_types.IOError _
           | Backend_types.InvalidKey _) as err -> err)

let backend_exists config ~key =
  match config.backend with
  | Memory t -> Backend.Memory.exists t key
  | FileSystem t -> Backend.FileSystem.exists t key

let backend_list_keys config ~prefix =
  match config.backend with
  | Memory t -> Backend.Memory.list_keys t ~prefix
  | FileSystem t -> Backend.FileSystem.list_keys t ~prefix

(** get_all: Memory uses native Hashtbl fold, FileSystem uses list_keys + get. *)
let backend_acquire_lock config ~key ~ttl_seconds ~owner =
  match config.backend with
  | Memory _ -> Ok true  (* In-memory is single-process *)
  | FileSystem t -> Backend.FileSystem.acquire_lock t ~key ~owner ~ttl_seconds

let backend_try_acquire_lock config ~key ~ttl_seconds ~owner =
  match config.backend with
  | Memory _ -> Ok true
  | FileSystem t -> Backend.FileSystem.try_acquire_lock t ~key ~owner ~ttl_seconds

let backend_release_lock config ~key ~owner =
  match config.backend with
  | Memory _ -> Ok true
  | FileSystem t -> Backend.FileSystem.release_lock t ~key ~owner

let backend_commit_under_lease config ~key ~ttl_seconds ~owner publish =
  match config.backend with
  | Memory _ -> Ok (Ok (publish ()))
  | FileSystem t ->
      Backend.FileSystem.commit_under_lease t ~key ~owner ~ttl_seconds publish

let backend_publish config ~channel ~message =
  match config.backend with
  | Memory _ | FileSystem _ ->
      Backend_types.Pubsub_mem.publish (shared_pubsub) ~channel ~message

let backend_subscribe config ~channel ~callback =
  match config.backend with
  | Memory _ | FileSystem _ ->
      Backend_types.Pubsub_mem.subscribe (shared_pubsub) ~channel ~callback

let backend_name config =
  match config.backend with
  | Memory _ -> "memory"
  | FileSystem _ -> "filesystem"

let backend_supports_local_dir = function
  | FileSystem _ -> true
  | Memory _ -> false

let backend_cleanup_pubsub config ~days ~max_messages =
  let _ = config, days, max_messages in
  Ok 0

(* ============================================ *)
(* Key/path conversion                          *)
(* ============================================ *)

(** Generate a short hash prefix for project isolation.
    Uses first 8 chars of MD5 hash of base_path.
    This ensures different test directories get different keys. *)
let project_prefix config =
  let hash = Digest.string config.base_path |> Digest.to_hex in
  String.sub hash 0 8

(** Convert absolute path to backend key.
    For distributed backends: includes project hash prefix for isolation.
    Example: /tmp/test-abc/.masc/state.json -> "a1b2c3d4:state.json"
    For filesystem: returns relative path without prefix. *)
let key_of_path_from_root config ~root path =
  let prefix = root ^ "/" in
  if String.starts_with path ~prefix then
    let rel =
      String.sub path (String.length prefix) (String.length path - String.length prefix)
    in
    let key = String.map (fun c -> if c = '/' then ':' else c) rel in
    match config.backend with
    | Memory _ -> Some (project_prefix config ^ ":" ^ key)
    | FileSystem _ -> Some key
  else
    None

(* Key mapping is always relative to the .masc root so workspace paths
   are preserved in the backend key (e.g., workspace:state.json). *)
let key_of_path config path = key_of_path_from_root config ~root:(masc_dir config) path

let strip_prefix prefix s =
  if String.length s >= String.length prefix then
    String.sub s (String.length prefix) (String.length s - String.length prefix)
  else
    s

let list_dir_result config path =
  match key_of_path config path with
  | Some key_prefix when not (backend_supports_local_dir config.backend) ->
      let prefix = key_prefix ^ ":" in
      backend_list_keys config ~prefix
      |> Result.map_error Backend_types.show_error
      |> Result.map (List.map (fun key ->
           String.map (function ':' -> '/' | c -> c) (strip_prefix prefix key)))
  | Some _ | None ->
      (* Preserve directory order for callers choosing the first entry.
         [Sys.readdir] erases errno. Only a confirmed absence at observation
         time makes an unsuccessful enumeration an empty listing. *)
      match Sys.readdir path with
      | names -> Ok (Array.to_list names)
      | exception Sys_error detail ->
          match Workspace_document_presence.local_presence path with
          | Absent -> Ok []
          | Present | Unavailable _ -> Error detail

let list_dir config path =
  match list_dir_result config path with
  | Ok entries -> entries
  | Error detail ->
      (* Preserve the legacy name-only reader's behaviour on a directory
         whose enumeration failed. Only the observed reader reports all gaps. *)
      if (backend_supports_local_dir config.backend || Option.is_none (key_of_path config path))
         && Fs_compat.is_directory path then raise (Sys_error detail)
      else []

(* ============================================ *)
(* Initialization check                         *)
(* ============================================ *)

(* Server-level filesystem cache for is_initialized — avoids 2 syscalls per
   request. Memory backends have independent state even at the same path and
   perform an inexpensive key lookup instead of using this cache. A generation
   counter ensures an Eio fiber suspended on [Fs_compat] never overwrites a
   concurrent [invalidate_initialized_cache] call with a pre-invalidation read. *)
type init_cache_entry = {
  cache_key : string;
  cached_result : bool;
  cached_at : float;
}

type init_cache_state = {
  generation : int;
  entry : init_cache_entry option;
}

let initialized_cache : init_cache_state Atomic.t =
  Atomic.make { generation = 0; entry = None }
let initialized_cache_ttl = 1.0  (* seconds *)

let init_cache_key config = config.base_path

(** Check the selected backend; only filesystem checks use the TTL cache. *)
let is_initialized config =
  match config.backend with
  | Memory _ ->
      let state_key =
        match key_of_path config (state_path config) with
        | Some k -> k
        | None -> "state.json"
      in
      backend_exists config ~key:state_key
  | FileSystem _ ->
      let now = Time_compat.now () in
      let cache_key = init_cache_key config in
      let prev = Atomic.get initialized_cache in
      match prev.entry with
      | Some entry
        when entry.cache_key = cache_key
             && now -. entry.cached_at < initialized_cache_ttl ->
          entry.cached_result
      | Some _ | None ->
          let result =
            Fs_compat.is_directory (masc_dir config) &&
            Fs_compat.file_exists (state_path config)
          in
          let next =
            { generation = prev.generation
            ; entry = Some { cache_key; cached_result = result; cached_at = now }
            }
          in
          ignore (Atomic.compare_and_set initialized_cache prev next);
          result

(** Invalidate the is_initialized cache. Call this when workspace state
    changes (e.g., after init, reset, or cleanup operations). *)
let rec invalidate_initialized_cache () =
  let prev = Atomic.get initialized_cache in
  let next = { generation = prev.generation + 1; entry = None } in
  if not (Atomic.compare_and_set initialized_cache prev next) then
    invalidate_initialized_cache ()

let workspace_state_write_gen = Atomic.make 0
let workspace_state_write_generation () = Atomic.get workspace_state_write_gen
let note_workspace_state_written () =
  ignore (Atomic.fetch_and_add workspace_state_write_gen 1)

(* ============================================ *)
(* Validation helpers                           *)
