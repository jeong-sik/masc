(** Keeper groups on the patchbay: the group shown, the checks a save makes, and the save, delete and assignment. *)

type group_goal_check =
  | Group_goals_exist
  | Group_goals_missing of string list
  | Group_goals_unverifiable of Goal_store.unavailable

val check_group_goals : config:Workspace_utils.config -> string list -> group_goal_check
(** RFC keeper-group-is-a-config-file-that-names-its-goals D4, for every write
    that stores a group's [goals]. [Group_goals_missing] lists the ids the Goal
    store does not hold. [Group_goals_unverifiable] says the store could not be
    read, so nothing can show the ids exist. A list that names no goal reads
    nothing. *)

val unknown_group_identities : string list -> string list
(** RFC a-production-template-brings-qualified-desks-and-typed-checks D2, for
    every write that stores a group's [[requires].identity]: the trimmed,
    non-blank ids no [config/identity/<id>.toml] declares, sorted and each once.
    [[]] means every id is declared. *)

val unknown_group_identities_message : string list -> string
(** The refusal a write gives for {!unknown_group_identities}. *)

type member_status =
  | Member_idle
  | Member_busy
  | Member_stopped
[@@deriving enumerate]

val member_status_name : member_status -> string

type group_member_view = {
  member_name : string;
  member_status : member_status;
}

type group_view = {
  group_id : Patchbay_first_class.slug;
  group_name : string;
  group_description : string;
  group_instructions : string;
  group_goals : string list;
  group_required_identities : string list;
  group_checks : Keeper_group_check.t list;
  members : group_member_view list;
  group_out_jacks : Patchbay_offered_jacks.out_jack_view list;
}

type group_has_members_view = {
  conflict_group_id : string;
  conflict_members : string list;
}

type save_group_outcome =
  | Save_group_ok of group_view
  | Save_group_validation_failure of string
  | Save_group_created_sync_failed of string

type delete_group_outcome =
  | Delete_group_ok of string
  | Delete_group_not_found of string
  | Delete_group_has_members of group_has_members_view
  | Delete_group_validation_failure of string

type set_group_success_view = {
  assigned_keeper_name : string;
  assigned_group_id : string option;
}

type set_group_outcome =
  | Set_group_ok of set_group_success_view
  | Set_group_not_found of string
  | Set_group_profile_not_found of string
  | Set_group_validation_failure of string

val project_group : base_path:string -> member_names:String.t list -> Keeper_group_config.t -> group_view

type check_input = {
  check_name : string;
  check_runner : string option;
  check_harness_sha256 : string option;
  check_timeout_sec : int option;
  check_argv : string list;
  check_steps : string list;
}

val check_input_arg : check_input option Gql_field_error.Schema.Arg.arg_typ

val save_keeper_group : config:Workspace_utils.config -> create_only:bool -> id:string -> name:string -> description:string -> instructions:string -> goals:string list -> required_identities:string list option -> checks:check_input list option -> save_group_outcome

val delete_keeper_group : config:Workspace_utils.config -> id:string -> delete_group_outcome

val set_keeper_group : config:Workspace_utils.config -> keeper_name:string -> group_id:string option -> set_group_outcome
