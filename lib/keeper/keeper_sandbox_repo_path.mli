(** Path-only facts for keeper sandbox repositories.

    This module does not create directories, run git, repair repos, or decide
    Execute policy. It only classifies already-resolved filesystem paths against
    the keeper sandbox layout. *)

val normalize_path : string -> string

val playground_root_no_create :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> string

val execution_location_json :
  remote_workspace_root:string option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  cwd:string ->
  Yojson.Safe.t
(** Keeper-visible structured cwd contract for Execute responses. The JSON
    tells the agent
    whether the effective cwd is inside the keeper playground
    ([playground_root], [playground_subpath], [repo_root], [repo_subpath])
    or outside it ([outside_playground]). [relative_cwd] is relative to
    [playground_root] for playground scopes and [null] when the cwd is outside
    the playground. [repo_name] and [repo_root] are included for [repo_root]
    and [repo_subpath] scopes and omitted when the cwd is not inside a
    repository. Docker host-only absolute paths are projected into the
    mounted sandbox namespace or returned as [null]; paths of a tree the
    endpoint owns use the namespace the command runs in: the SSH endpoint's
    or the microVM guest's Keeper root. [remote_workspace_root] comes from
    the actual dispatch target; [None] on SSH or microVM means unresolved and
    yields null paths rather than invented host coordinates. A cwd outside
    the Keeper's tree also yields null paths, and [reason] names the lane's
    refusal ({!Keeper_remote_path.jail_refusal_to_string}). Relative argv
    paths resolve against the effective cwd. *)
