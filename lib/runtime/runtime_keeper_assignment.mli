(** Changes which route a Keeper is assigned to, and takes a removed Keeper out of runtime.toml. *)

val keeper_endpoint_removal_to_string :
  Runtime_config_projection.keeper_endpoint_removal -> string

val commit_keeper_assignment :
  ?egress_allow:string list ->
  Runtime_config_projection.keeper_assignment_transaction ->
  runtime_id:string option ->
  (Runtime_config_projection.keeper_assignment_write, string) result
(** Compose the assignment and optional egress allowlist into one source
    commit. [runtime_id=Some name] puts the Keeper on the order the file calls
    [name]; a change to a name no order has is refused. [runtime_id=None]
    clears the assignment; omitted [egress_allow] preserves the allowlist. The
    receipt describes the final source revision.
    [Assignment_unchanged] means neither setting changed the source bytes. *)

val restore_keeper_assignment_transaction :
  Runtime_config_projection.keeper_assignment_transaction -> (Runtime_config_projection.keeper_assignment_write, string) result
(** Restore the exact [runtime.toml] source bytes captured when the
    transaction began. The caller must still be inside the transaction
    callback, so no other admitted runtime writer can interleave. *)

val commit_keeper_removal :
  own_endpoint:string option ->
  release_endpoint:
    (Exec_ssh_endpoint.t -> remaining:Exec_ssh_endpoint.t list -> (unit, string) result) ->
  Runtime_config_projection.keeper_assignment_transaction -> (Runtime_config_projection.keeper_removal, string) result
(** Remove this exact Keeper's runtime assignment and egress override in one
    source commit, preserving other Keepers' settings. [own_endpoint] is the
    SSH endpoint the Keeper's declaration names and no other Keeper's does;
    its registry table goes in the same commit when the registry declares it
    [private_home = true] under the only name for its account, and stays
    otherwise. [None] leaves the registry as it is. That no other Keeper
    names the endpoint is the caller's claim and is not checked here: the
    registry does not hold declarations.

    [release_endpoint] is called with an entry that is about to leave and
    the entries that stay, before the commit and inside the caller's lock.
    It is where the caller lets go of what only that entry used. The text
    without the entry is validated first, so a text the commit would refuse
    costs nothing. On [Error] the entry stays and the rest of the removal
    goes on: an entry never leaves the registry with its release undone, and
    a release that cannot be done does not hold the Keeper's removal back.
    It is not called when no entry leaves. *)

val observe_keeper_assignment :
  ?runtime_config_path:string ->
  keeper_name:string ->
  unit ->
  (Runtime_config_projection.keeper_assignment_revision Runtime_config_projection.config_lock_receipt, string) result

module Assignment_for_testing : sig
  val commit_with_replace_file :
    replace_file:
      (string ->
       string ->
       (unit, Fs_compat.atomic_replace_failure) result) ->
    Runtime_config_projection.keeper_assignment_transaction ->
    runtime_id:string option ->
    (Runtime_config_projection.keeper_assignment_write, string) result

  val restore_with_replace_file :
    replace_file:
      (string ->
       string ->
       (unit, Fs_compat.atomic_replace_failure) result) ->
    Runtime_config_projection.keeper_assignment_transaction ->
    (Runtime_config_projection.keeper_assignment_write, string) result
end
