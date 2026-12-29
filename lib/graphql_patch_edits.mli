(** What the patch editor asks for: a draft shown, docked or reseated, and a patch saved or deleted, with the wiring laws a save broke. *)

type walk_law =
  | Law_duplicate_walk
  | Law_host_not_operator
  | Law_digest_sends_outside
  | Law_digest_answer_elsewhere
  | Law_review_missing
  | Law_reviewer_has_review
  | Law_reviewer_sends_outside
  | Law_reviewer_wired
  | Law_unknown_walk
  | Law_connector_message_elsewhere
  | Law_connector_turn_other_input
  | Law_connector_answer_elsewhere
  | Law_connector_reply_other_input
  | Law_connector_reviewer_elsewhere
  | Law_connector_message_twice
  | Law_connector_answer_twice
  | Law_connector_path_unpaired
  | Law_tool_input_elsewhere
  | Law_tool_run_other_input
  | Law_tool_input_unjudged
  | Law_tool_judge_unknown
  | Law_tool_input_twice
[@@deriving enumerate]

val walk_law_name : walk_law -> string

type walk_refusal_view = {
  law : walk_law;
  refused_walk : string option;
  refused_keeper : string option;
}

val walk_refusal_view : Patchbay_wiring.refusal -> walk_refusal_view

type save_patch_outcome =
  | Save_patch_ok of Graphql_patch_view.patch_view
  | Save_patch_validation_failure of string
  | Save_patch_walk_law_failure of Patchbay_wiring.refusal list
  | Save_patch_authority_denied of string
  | Save_patch_already_exists of string
  | Save_patch_revision_conflict of string
      (** Carries the sentence the editor reads. *)
  | Save_patch_storage_failure of Patchbay_patch_store.storage_failure

type delete_patch_outcome =
  | Delete_patch_ok of string
  | Delete_patch_not_found of string
  | Delete_patch_authority_denied of string
  | Delete_patch_validation_failure of string
  | Delete_patch_revision_conflict of string
      (** Carries the sentence the editor reads. *)
  | Delete_patch_storage_failure of Patchbay_patch_store.storage_failure

(** What the audit row of the mutation says, for {!Patchbay_patch_audit.change}. *)

val save_refusal : save_patch_outcome -> Patchbay_patch_audit.refusal option
val delete_refusal : delete_patch_outcome -> Patchbay_patch_audit.refusal option

val save_patch : config:Workspace_utils.config -> caller:Patchbay_toml.caller -> reader:Lane_addon_visibility.reader -> replaces:Patchbay_patch_store.replaces -> id:string -> toml:string -> save_patch_outcome

val view_draft : config:Workspace_utils.config -> reader:Lane_addon_visibility.reader -> caller:Patchbay_toml.caller option -> Graphql_patchbay_dock.draft -> (Graphql_patch_view.patch_view, string) result

val reseat_draft : config:Workspace_utils.config -> reader:Lane_addon_visibility.reader -> caller:Patchbay_toml.caller option -> seat:string -> occupant:string -> Graphql_patchbay_dock.draft -> (Graphql_patch_view.patch_view, string) result

val dock_patch : config:Workspace_utils.config -> reader:Lane_addon_visibility.reader -> caller:Patchbay_toml.caller -> Graphql_patchbay_dock.drop -> (Graphql_patch_view.patch_view Graphql_patchbay_dock.drop_outcome, Gql_field_error.t) result

val dock_targets : config:Workspace_utils.config -> reader:Lane_addon_visibility.reader -> caller:Patchbay_toml.caller -> Graphql_patchbay_dock.drag -> Graphql_patchbay_dock.drag_outcome

val delete_patch : config:Workspace_utils.config -> caller:Patchbay_toml.caller -> id:string -> expected_revision:Agent_core_sha256.t option -> delete_patch_outcome
