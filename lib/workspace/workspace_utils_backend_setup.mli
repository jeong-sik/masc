type storage_backend =
  | Memory of Backend.Memory.t
  | FileSystem of Backend.FileSystem.t

type config = {
  base_path : string;
  workspace_path : string;
  lock_expiry_minutes : int;
  backend_config : Backend_types.config;
  backend : storage_backend;
}

val domain_local_pg_backend_diagnostics_json : unit -> Yojson.Safe.t
val parse_gitdir_to_main_root : string -> string option
val find_git_root : string -> string option
val normalize_base_path : string -> string
val running_under_test_executable : unit -> bool
val resolve_masc_base_path : string -> string
val resolve_server_default_base_path : string -> string
val is_temp_scratch_dir : string -> bool
(** [is_temp_scratch_dir p] is true when [p] is (or is under) a scratch/temp
    directory such as the OS temp dir, [/tmp], [/var/tmp] or [/dev/shm]. *)

val resolved_base_escapes_temp_request : string -> string -> bool
(** [resolved_base_escapes_temp_request requested resolved] is true when
    [requested] is a scratch/temp directory but [resolved] is not — i.e. a
    temp-dir base request resolved outside temp. task-351 guard: such a
    resolution must never be honoured, or a test harness can rewrite a live
    workspace (2026-08-25 04:38:30Z incident). *)

type base_path_source =
  | Explicit of string
      (** A [--base] or [--base-path] value that the adopted workspace must
          not replace. *)
  | Ambient of string
      (** A path the adopted workspace or the recorded default may replace,
          such as the current working directory. *)

val runtime_base_path : base_path_source -> string
(** Resolve the workspace path used for runtime state. Linked worktrees share
    the main checkout's state. A temporary request stays under a temporary
    root, which may be a different directory. *)

val sanitize_namespace_segment : string -> string
(** A bounded filesystem path segment for a logical name.

    A name that is already a safe, short, lowercase segment maps to itself. Any
    other name carries the first 64 bits of its SHA-256 digest. This separates
    the known folding collisions such as ["a.b"], ["a/b"] and ["a b"] and
    makes accidental collisions unlikely; it is not a mathematical injectivity
    guarantee. Length is at most {!namespace_segment_max_length} + 17
    (#24342, #24343). *)

val namespace_segment_max_length : int
(** Longest canonical segment kept verbatim. Beyond it the segment is the
    truncated fold plus a digest, which stays inside a filesystem component. *)

val backend_config_for : string -> Backend_types.config
val memory_backend_fallback : Backend_types.config -> storage_backend
val create_backend : Backend_types.config -> (storage_backend, Backend_types.error) result

val with_scratch_config :
  ?temp_dir:string -> fs:Eio.Fs.dir_ty Eio.Path.t -> (config -> 'a) -> 'a
(** Allocate a fresh directory below [temp_dir] (the OS temporary directory
    by default) and give the callback a filesystem config rooted exactly there.
    This never adopts a workspace, looks up the default, resolves a Git root
    or caches a backend. Close any dependent switches inside the callback.
    Cleanup runs on return, exception or Eio cancellation. If a different
    directory now occupies the path, cleanup refuses to remove it.
    Code that takes an implicit workspace still uses the process selection. *)

val reset_default_config_cache : unit -> unit
(** Detach cached stores, including any builds in progress. Their existing
    callers may still finish. Intended for tests that relocate state. *)

val default_config : string -> config
(** Resolve the current ambient workspace. Fibers using the same filesystem
    capability and store directory spelling share the backend and its write
    locks. Outside Eio the filesystem is probed as for an uncached request.
    The caller's [workspace_path] survives a change of the adopted root.
    Use {!with_scratch_config} for temporary writers and benchmarks. *)

val default_config_uncached :
  ?on_backend_ready:(storage_backend -> unit) -> string -> config
