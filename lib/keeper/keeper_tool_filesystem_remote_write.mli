(** Write and Edit for a tree the endpoint owns ([Endpoint_owned]): the bytes
    travel through [masc-exec-shim] over the remote lane instead of a host
    filesystem capability. Same path jail, modes, patch and evidence as the
    host handler, and no publication-recovery journal (the replace is
    [mktemp] + [mv] on the endpoint).

    A name in the keeper's own tree is an internal write and takes no Gate
    decision. One whose directory leads out of the tree through a link is
    refused, and so is one that is no plain file. A link at the name itself is
    replaced by an overwrite; an append and a patch go to the file it leads to,
    and are refused when that file is outside the tree. A path the tree refuses
    may be under one of the endpoint's declared roots ([allowed_paths], #38593);
    the caller says through {!declared_root_writes} which Gate decides such a
    path. *)

type authorize_declared_root =
  endpoint:Exec_ssh_endpoint.t
  -> requested_target:string
  -> mode:Keeper_tool_write_mode.t
  -> content_source:Keeper_write_content.t
  -> content:string
  -> patch:Keeper_tool_patch.operation option
  -> (Keeper_gate.decision, unit) result

type declared_root_writes =
  | Authorize_declared_roots of authorize_declared_root
      (** A path under a declared root is written only when this decision
          allows it. It is asked right before the write, with the bytes that
          would be written ([content]; for a patch, the patched file), the
          endpoint path as [requested_target], and the configuration of the
          OpenSSH endpoint the write runs on -- the same one whose
          [allowed_paths] declared the root. [Deferred] answers with the
          deferred receipt and writes nothing. Only an OpenSSH endpoint
          declares roots; a guest endpoint's refused path stays refused. *)
  | Replay_declared_root of
      { endpoint_matches : Exec_ssh_endpoint.t -> bool
      ; patch_source_matches :
          endpoint:Exec_ssh_endpoint.t
          -> requested_target:string
          -> patch:Keeper_tool_patch.operation
          -> bool
      ; authorize : authorize_declared_root
      }
      (** Execute only the approved declared-root effect. The Keeper-tree
          route cannot satisfy a replay. Check the declaration before
          preflight, and the approved Patch operands before opening the file.
          An approval mismatch at the final write is [Error ()]. *)

val handle :
  declared_root_writes:declared_root_writes ->
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** Settle the endpoint of this call through
    {!Keeper_tool_call_endpoint.write_route} and run {!handle_with_endpoint}
    on it. An endpoint the call may not name is a [Policy_rejection], and an
    unreachable one a [Dependency_unavailable] failure. *)

val handle_with_endpoint :
  declared_root_writes:declared_root_writes ->
  named:string option ->
  endpoint:Keeper_sandbox_remote.t ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** [named] is the endpoint the call named, when it named one: that endpoint
    holds its own copy of the Keeper's tree, so such a write carries no file
    target. OpenSSH success responses name the captured endpoint path, including an
    unchanged patch. Other transports retain their bookkeeping-path response.
    Internal leases, audit records and Gate decisions retain their resolved
    target independently of this success-response projection. *)

val withdrawn : path:string -> Keeper_tool_execution.t
(** What a write answers in either lane when its client withdrew it while it
    waited for the file. Nothing was written. *)

type content_mode =
  | Replace_whole
  | Replace_source of { source : Agent_core_sha256.t }
      (** Replace the file a patch was made from, whose bytes had this digest.
          Reading it followed a link at the path, so in the Keeper's folder this
          follows it too. When that file is gone or holds other bytes, the
          payload writes nothing and exits {!patch_source_changed_exit}: the file
          or the link changed after the read, or the read lost its end. No other
          payload of this module changes a file of that directory between this
          look and the rename: each holds a lock on the directory. *)
  | Append_tail

val write_argv : mode:content_mode -> root:string -> remote_path:string -> string list
(** The [sh -c] payload that writes stdin to [remote_path] in the Keeper's
    folder [root]: an atomic replace, or an append in place. On the endpoint it
    exits {!declared_root_escape_exit}, writing nothing and naming the reason
    on stderr, when the target is no plain file or the directory it writes in is
    not physically under [root]. [root] is compared as given: when a link leads
    from it elsewhere, nothing is under it. A symbolic link at the target is
    replaced by [Replace_whole] and followed by the other two. An append to a
    file with a second hard link is made in a copy that takes the target's
    name, so the other name keeps its bytes. When the file loses its name in the
    folder before the payload has counted its links, the append writes nothing
    and exits {!declared_root_changed_exit}. A new file is checked and renamed
    as {!declared_root_write_argv} does it, with the same exits. An append in
    place that stops on the way exits {!append_in_place_failed_exit}: a part of
    the text may be in the file. *)

val declared_root_write_argv :
  mode:content_mode -> endpoint_path:string -> roots:string list -> string list
(** The payload for a path under the endpoint's declared [roots]. On the
    endpoint it resolves the directory it writes in and exits
    {!declared_root_escape_exit}, writing nothing and naming the reason on
    stderr, unless that directory is physically under one of [roots] and the
    target is a plain file or a new name. It exits
    {!declared_root_unresolved_exit} when no root, or a directory on the way,
    can be resolved. The roots are resolved when it runs: a root that is itself
    a link is followed, except a root below /tmp, where anyone can leave a link
    in the folder's place. Every mode renames a new file over the target, Append
    after copying the current bytes into it, so none writes into an inode the
    target shares through a hard link. The new file's name is checked before its
    bytes are written and again right before the rename. When something else has
    taken it, or the name Append had opened, the payload exits
    {!declared_root_changed_exit}. The rename is the last step, so a payload that
    fails by itself leaves the target as it was. An exit over 128 is a command of
    it that was killed, and proves nothing. *)

val declared_root_escape_exit : int
val declared_root_unresolved_exit : int
val declared_root_changed_exit : int
val append_in_place_failed_exit : int
val patch_source_changed_exit : int

val confined_is_keeper_playground :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Keeper_alerting_path.confined_path ->
  bool
(** Whether the root of a confined path is the Keeper's own playground. *)
