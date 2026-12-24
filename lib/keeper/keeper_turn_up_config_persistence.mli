(** Declarative TOML persistence for Keeper configuration.

    Runtime metadata deliberately scrubs TOML-owned policy fields. This module
    makes the tool contract durable by creating a complete manifest for a new
    Keeper, patching supplied fields and required person-Keeper tool defaults
    on an existing one, or committing a complete authored declaration without
    reconstructing it. *)

type outcome =
  { path : string
  ; created : bool
  ; revision : revision
  }

and revision =
  | Missing
  | Sha256 of string

type config_revision =
  { manifest : revision
  ; runtime_assignment : Runtime_config_projection.keeper_assignment_revision
  }

type conflict =
  { expected : config_revision
  ; observed : config_revision
  }

type warning =
  | Runtime_config_parent_sync_unconfirmed of string
  | Lock_release_unconfirmed of string
  | Runtime_config_lock_release_unconfirmed of string
  | Group_config_lock_release_unconfirmed of string

type 'a receipt =
  { value : 'a
  ; warnings : warning list
  }

type reconciliation_observation =
  | Observed_revision of revision
  | Unreadable_manifest of string

type reconciliation =
  { path : string
  ; detail : string
  ; observed : reconciliation_observation
  }

type runtime_reconciliation =
  { path : string option
  ; detail : string
  }

type composite_reconciliation =
  { manifest : reconciliation option
  ; runtime_assignment : runtime_reconciliation option
  }

type error =
  | Io_error of string
  | Revision_conflict of conflict
  | Group_refused of Keeper_group_config.stored_group_error
      (** The group the write stores names no group file that reads
          ([Keeper_group_config.resolve_stored_group]). It is checked under
          the group config lock, after the revision check and before any
          write, so nothing was written. *)
  | Reconciliation_required of reconciliation
  | Composite_reconciliation_required of composite_reconciliation
  | Publication_exception of
      { path : string
      ; detail : string
      }

type 'a publication =
  | Commit of 'a
  | Commit_then_publish of warning list * (unit -> 'a)
  | Rollback of 'a

type declaration_error =
  | Invalid_keeper_name of string
  | Invalid_declaration of Keeper_types_profile.keeper_toml_load_error
  | Configuration_error of error

val declaration_error_to_string : declaration_error -> string

val revision_to_yojson : revision -> Yojson.Safe.t

val config_revision_to_yojson : config_revision -> Yojson.Safe.t

val config_revision_of_yojson : Yojson.Safe.t -> (config_revision, string) result

val error_to_string : error -> string

val warning_to_yojson : warning -> Yojson.Safe.t

val warnings_of_runtime_assignment_write :
  Runtime_config_projection.keeper_assignment_write -> warning list

val current_config_revision :
  config:Workspace.config -> keeper_name:string -> (config_revision, string) result

val with_current_config_revision :
  config:Workspace.config ->
  keeper_name:string ->
  (config_revision -> 'a) ->
  ('a receipt, string) result

val current_config_revision_at_base_path :
  base_path:string -> keeper_name:string -> (config_revision, string) result
(** The same read as {!current_config_revision} for a caller that has a base
    path and no workspace state: it takes the manifest lock, reads the
    declaration revision and observes the Runtime assignment. *)

val persist_with_publication :
  expected_revision:config_revision ->
  config:Workspace.config ->
  parsed:Keeper_turn_up_args.parsed_args ->
  meta:Keeper_meta_contract.keeper_meta ->
  publish:(Runtime_config_projection.keeper_assignment_transaction -> outcome -> 'a publication) ->
  unit ->
  ('a receipt, error) result
(** The callback participates only in the runtime assignment transaction.
    Owner metadata, checkpoints and lane changes follow {!commit_configuration}
    after the durable configuration pair has committed. *)

val commit_configuration :
  expected_revision:config_revision ->
  config:Workspace.config ->
  parsed:Keeper_turn_up_args.parsed_args ->
  meta:Keeper_meta_contract.keeper_meta ->
  publish:(outcome -> config_revision -> 'a) ->
  unit ->
  ('a receipt, error) result
(** Commit the declaration and runtime assignment as one recoverable pair.
    The callback runs after recovery authority is durably cleared, while the
    same configuration locks still prevent another edit overtaking publication.
    A later actor failure must report this committed revision without rolling
    back concurrent actor-owned state.

    The commit holds the group config lock, then the manifest lock, then the
    runtime config lock ([Keeper_group_config.with_group_config_lock]). Under
    them it resolves one manifest patch for both the group check and
    the write. [Store] names a group, [Clear] removes the key, and [Keep]
    inherits the profile group only when creating a file. On update [Keep]
    preserves the field without checking a new group
    ([Group_membership_laws.keeper_up_edit]). A stored group that names no
    group file is refused as [Group_refused]. The callback must not take the
    group config lock. *)

val commit_declaration :
  expected_revision:config_revision ->
  config:Workspace.config ->
  keeper_name:string ->
  content:string ->
  publish:(outcome -> config_revision -> 'a) ->
  unit ->
  ('a receipt, declaration_error) result
(** Create or replace the complete declaration at the receiver's resolved
    Keeper path, preserving [content] byte for byte. Validate its schema,
    instructions, filename/name agreement and group before staging any write.
    A [keeper.group] the content declares has to name a group file that
    exists and reads ([Keeper_group_config.resolve_stored_group]) when checked
    under the group config lock. One that does not is refused as
    [Configuration_error (Group_refused _)].
    This validation does not establish receiver asset or runtime readiness.

    Compare both the manifest and Runtime source/assignment revisions under
    the group config lock and the manifest-then-Runtime locks, with the
    before-image journal. Leave
    Runtime source bytes and assignments unchanged. As with
    {!commit_configuration}, [publish] runs only after recovery authority is
    durably cleared, with the group config lock, the manifest lock and the
    runtime config lock still held; it must not take any of them, since none
    is re-entrant. A later publication failure cannot roll configuration
    back.

    This operation does not resume a paused Keeper, materialize a new Owner,
    restart a lane, or settle an admitted request. Callers retain those owners
    and distinguish durable configuration from runtime application. This is
    one Keeper declaration commit, not an atomic fleet import. *)

val commit_declaration_at_base_path :
  expected_revision:config_revision ->
  base_path:string ->
  keeper_name:string ->
  content:string ->
  publish:(outcome -> config_revision -> 'a) ->
  unit ->
  ('a receipt, declaration_error) result
(** {!commit_declaration} for a caller that has a base path and no workspace
    state. Same body, same locks and same before-image journal: only the value the path is resolved from differs, because the
    multi-account account server builds no [Workspace.config] and must not
    dress one up. The [Workspace.config] entry point stays for callers that
    already hold a workspace. *)

val persist :
  expected_revision:config_revision ->
  config:Workspace.config ->
  parsed:Keeper_turn_up_args.parsed_args ->
  meta:Keeper_meta_contract.keeper_meta ->
  unit ->
  (outcome receipt, error) result

module For_testing : sig
  val persist_with_faults :
    ?write_manifest:(string -> (unit, Fs_compat.atomic_replace_failure) result) ->
    on_restore:(unit -> unit) ->
    expected_revision:config_revision ->
    config:Workspace.config ->
    parsed:Keeper_turn_up_args.parsed_args ->
    meta:Keeper_meta_contract.keeper_meta ->
    publish:(Runtime_config_projection.keeper_assignment_transaction -> outcome -> 'a publication) ->
    unit ->
    ('a receipt, error) result

  val persist_with_release_failure :
    release_failure:File_lock_eio.durable_lock_error ->
    expected_revision:config_revision ->
    config:Workspace.config ->
    parsed:Keeper_turn_up_args.parsed_args ->
    meta:Keeper_meta_contract.keeper_meta ->
    unit ->
    (outcome receipt, error) result

  val persist_with_rollback_parent_sync_failure :
    expected_revision:config_revision ->
    config:Workspace.config ->
    parsed:Keeper_turn_up_args.parsed_args ->
    meta:Keeper_meta_contract.keeper_meta ->
    unit ->
    (unit receipt, error) result


  val persist_with_post_write_revision_failure :
    expected_revision:config_revision ->
    config:Workspace.config ->
    parsed:Keeper_turn_up_args.parsed_args ->
    meta:Keeper_meta_contract.keeper_meta ->
    unit ->
    (outcome receipt, error) result

  val persist_with_runtime_restore_replace_file :
    replace_file:
      (string ->
       string ->
       (unit, Fs_compat.atomic_replace_failure) result) ->
    expected_revision:config_revision ->
    config:Workspace.config ->
    parsed:Keeper_turn_up_args.parsed_args ->
    meta:Keeper_meta_contract.keeper_meta ->
    publish:
      (Runtime_config_projection.keeper_assignment_transaction -> outcome -> 'a publication) ->
    unit ->
    ('a receipt, error) result
end
