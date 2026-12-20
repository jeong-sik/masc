(** The Read tool of [Keeper_tool_filesystem_runtime] for a file in the keeper
    tree or under a root that a remote endpoint declares.

    [read_file_default_max_bytes], [read_file_min_max_bytes] and
    [read_file_max_max_bytes] bound the byte budget of one read, and
    [read_window_fetch_bytes] gives how many bytes a line window fetches.
    [read_line_window_of_args] parses [offset] and [limit] into a line window
    and returns the guidance text when either is out of range.
    [resolve_read_file_cwd] resolves the [cwd] argument and refuses a file or a
    missing directory; for a missing one, [available_cwd_hint] lists the
    checkouts that would have worked. [resolve_read_file_target] turns a path
    into a [read_file_target]: a name in the keeper tree, or a path under a
    declared endpoint root. [check_read_file_target] applies the host
    containment check to the first kind.
    [read_sandbox_raw_prefix] reads the first bytes of a file through the
    sandbox backend. Where a read reaches is settled by
    {!Keeper_tool_call_endpoint.plan_read}. A file outside both the tree and
    the selected roots is refused before SSH preflight.
    [handle_read_file] runs one Read for a read authority and returns its tool
    outcome. [handle_read_file_with_outcome] and
    [handle_read_file_with_authority] fix that argument.
    [fits_ceiling] is asked of the serialized result of a candidate page, with
    every field the caller receives. The page returned holds the most whole
    lines for which it answers true; when no whole-line page passes, it is the
    page at the byte budget, as before. See
    {!Keeper_tool_read_window.slice_read_window_fitting}. The caller names the
    ceiling of the reader the result crosses.
    [Keeper_tool_filesystem_runtime] includes this module. *)
open Keeper_meta_contract
open Keeper_tool_read_window

val read_file_default_max_bytes : int

val read_window_fetch_bytes :
  max_bytes:int -> read_line_window -> int

val read_line_window_of_args :
  Yojson.Safe.t -> (read_line_window, string) result

val include_source_of_args : Yojson.Safe.t -> (bool, string) result
(** An explicit request for the relative path and digest of the complete file
    read from the Keeper's own tree. Ordinary reads only fetch their window. *)

val keeper_source_required : string

val string_opt_nonempty : string -> Yojson.Safe.t -> string option

val resolve_read_file_cwd :
  config:Workspace.config ->
  meta:keeper_meta ->
  cwd:string option ->
  (string, Keeper_alerting_path.path_refusal) result

(* A Read that did not return content says whose it is to fix: a path, limit
   or file the caller named is a [Policy_rejection]; a backend or host I/O
   failure is a [Runtime_failure]. *)
type read_file_attempt =
  | Read_succeeded of
      { payload : Yojson.Safe.t
      ; returned_lines : int
      }
  | Read_refused of
      { failure_class : Tool_result.tool_failure_class
      ; payload : string
      }

val read_sandbox_raw_prefix :
  ?read_authority:Keeper_sandbox_remote_lane.read_authority ->
  ?turn_sandbox_factory:Keeper_sandbox_factory.t ->
  config:Workspace.config -> meta:keeper_meta ->
  path:string -> ?cwd:string -> max_bytes:int -> unit ->
  (string, Keeper_sandbox_read_backend.read_error) result

val handle_read_file_with_outcome :
  fits_ceiling:(string -> bool) ->
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  config:Workspace.config ->
  meta:keeper_meta ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t

val handle_read_file_with_authority :
  fits_ceiling:(string -> bool) ->
  read_authority:Keeper_sandbox_remote_lane.read_authority ->
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  config:Workspace.config -> meta:keeper_meta ->
  args:Yojson.Safe.t -> Keeper_tool_execution.t
