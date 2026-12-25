(** The whole patchbay read once: groups, patches, templates, unresolved Keepers, shut guest paths, and Goal throughput. *)

type unresolved_status =
  | Unresolved_missing_group
  | Unresolved_invalid_reference
  | Unresolved_unreadable_group
[@@deriving enumerate]

val unresolved_status_name : unresolved_status -> string

type unresolved_keeper_view = {
  keeper_name : string;
  raw_group : string;
  status : unresolved_status;
  unresolved_detail : string option;
}

type shut_guest_path_reason =
  | Shut_not_wired
  | Shut_turned_off
  | Shut_not_vouched
  | Shut_writer_filtered
[@@deriving enumerate]

val shut_guest_path_reason_name : shut_guest_path_reason -> string

type shut_guest_path_view = {
  shut_keeper_name : string;
  shut_reason : shut_guest_path_reason;
  shut_patch_id : string option;
}

type goal_throughput_view = {
  active_goal_count : int;
  patched_group_count : int;
  idle_voice_count : int;
  busy_voice_count : int;
  active_cable_count : int;
  linked_goal_ids : string list;
}

type passage_record_view = {
  passage_read_error : string option;
  passage_oldest_at : float option;
  passage_unreadable_lines : int option;
  passage_unread_queues : string list;
}

type snapshot_view = {
  groups : Graphql_patchbay_groups.group_view list;
  refused_groups : Graphql_refused_files.refused_file_view list;
  unresolved_keepers : unresolved_keeper_view list;
  patches : Graphql_patch_view.patch_view list;
  refused_patches : Graphql_refused_files.refused_file_view list;
  shut_guest_paths : shut_guest_path_view list;
  templates : Graphql_patch_view.template_view list;
  refused_templates : Graphql_refused_files.refused_file_view list;
  available_tools : Patchbay_offered_jacks.tool_port_view list;
  available_addons : Patchbay_offered_jacks.addon_port_view list;
  refused_addons : Graphql_refused_files.refused_file_view list;
  out_jacks : Patchbay_offered_jacks.out_jack_view list;
  goal_throughput : goal_throughput_view;
  goal_producer : Patchbay_goal_producer.stopped option;
  configured_keeper_names : string list;
  outside_text_readable : bool;
  outside_text_problems : string list;
      (** What stops an approval rule or a tool cable from doing its work. *)
  walk_tool_names : string list;
  walk_memory_names : string list;
  walk_host_keeper_names : string list;
  ai_cover_available : bool;
  passage_record : passage_record_view;
}

val load_snapshot : config:Workspace_utils.config -> access:Lane_addon_sources.access -> reader:Keeper_access.caller -> guest_keepers:string list -> snapshot_view
