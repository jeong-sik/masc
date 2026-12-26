module StringMap = Map.Make (String)
module StringSet = Set.Make (String)
module Patch_store = Patchbay_patch_store
module Offered_jacks = Patchbay_offered_jacks

type unresolved_status =
  | Unresolved_missing_group
  | Unresolved_invalid_reference
  | Unresolved_unreadable_group
[@@deriving enumerate]

let unresolved_status_name = function
  | Unresolved_missing_group -> "MISSING_GROUP"
  | Unresolved_invalid_reference -> "INVALID_REFERENCE"
  | Unresolved_unreadable_group -> "UNREADABLE_GROUP"

type unresolved_keeper_view = {
  keeper_name : string;
  raw_group : string;
  status : unresolved_status;
  unresolved_detail : string option;
}

(* Why a guest's message opens no turn of the Keeper
   ({!Patchbay_connector_gate.connector_path_shut}). *)
type shut_guest_path_reason =
  | Shut_not_wired
  | Shut_turned_off
  | Shut_not_vouched
  | Shut_writer_filtered
[@@deriving enumerate]

let shut_guest_path_reason_name = function
  | Shut_not_wired -> "NOT_WIRED"
  | Shut_turned_off -> "TURNED_OFF"
  | Shut_not_vouched -> "NOT_VOUCHED"
  | Shut_writer_filtered -> "WRITER_FILTERED"

(* A Keeper that someone let Slack guests in to and that answers none of them
   now. *)
type shut_guest_path_view = {
  shut_keeper_name : string;
  shut_reason : shut_guest_path_reason;
  shut_patch_id : string option;
}

type goal_throughput_view = {
  linked_goal_ids : string list;
}

(* What this answer read of the passage record. *)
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
  available_tools : Offered_jacks.tool_port_view list;
  available_addons : Offered_jacks.addon_port_view list;
  out_jacks : Offered_jacks.out_jack_view list;
  goal_throughput : goal_throughput_view;
  configured_keeper_names : string list;
  outside_text_readable : bool;
  outside_text_problems : string list;
  walk_tool_names : string list;
  walk_memory_names : string list;
  walk_host_keeper_names : string list;
  ai_cover_available : bool;
  passage_record : passage_record_view;
}

let collect_filter_goal_ids acc = function
  | Patchbay_signal.Filter_any
  | Patchbay_signal.Filter_writers _ | Patchbay_signal.Filter_channels _
  | Patchbay_signal.Filter_effects _
  | Patchbay_signal.Filter_verdict _
  | Patchbay_signal.Filter_tool_name _
  | Patchbay_signal.Filter_has_ref _ ->
      acc
  | Patchbay_signal.Filter_goal_id goal_id -> StringSet.add goal_id acc

let rec collect_gate_goal_ids acc = function
  | Patchbay_signal.Gate_const _
  | Patchbay_signal.Gate_group_has_idle _
  | Patchbay_signal.Gate_approval_clear ->
      acc
  | Patchbay_signal.Gate_goal_phase_is { goal_id; phase = _ } ->
      StringSet.add goal_id acc
  | Patchbay_signal.Gate_all conds ->
      List.fold_left collect_gate_goal_ids acc conds
  | Patchbay_signal.Gate_not inner -> collect_gate_goal_ids acc inner

let shut_guest_path_of ~patches keeper_name =
  let view shut_reason shut_patch_id =
    { shut_keeper_name = keeper_name; shut_reason; shut_patch_id }
  in
  Patchbay_connector_gate.connector_path_shut ~keeper_name patches
  |> Option.map (function
       | Patchbay_connector_gate.Connector_path_not_wired -> view Shut_not_wired None
       | Connector_path_unread -> view Shut_not_vouched None
       | Connector_path_off { patch_id } -> view Shut_turned_off (Some patch_id)
       | Connector_path_not_vouched { patch_id; reason } ->
           let reason =
             if reason = Patchbay_passage.Writer_filtered then Shut_writer_filtered
             else Shut_not_vouched
           in
           view reason (Some patch_id))

let load_snapshot ~(config : Workspace_utils.config)
    ~(reader : Lane_addon_visibility.reader) ~guest_keepers : snapshot_view =
  let access = reader.access in
  let base_path = config.base_path in
  let config_root = Patch_store.config_root_of config in
  (* The add-ons, Keepers, groups, goals, sub-boards, schedules and Fusion
     policy the offered jacks are named from, read once for the whole
     snapshot. *)
  let offer = Offered_jacks.load ~config ~reader in
  let installed = offer.installed in
  let passages = Graphql_cable_passages.load_passages ~config in
  let group_scan = offer.group_scan in
  let group_table = Hashtbl.create (max 4 (List.length group_scan.groups)) in
  List.iter (fun (gid, res) -> Hashtbl.replace group_table gid res) group_scan.groups;
  let valid_groups = offer.groups in
  let refused_groups = Offered_jacks.refused_groups ~config_root group_scan in
  let keeper_snapshot = offer.keeper_profiles in
  let configured_keepers = offer.configured_keepers in
  let members_by_group, unresolved_rev =
    List.fold_left
      (fun (by_group, unresolved) keeper_name ->
        match
          Keeper_types_profile.snapshot_keeper_declaration keeper_snapshot
            keeper_name
        with
        | Error _ -> (by_group, unresolved)
        | Ok decl -> (
            match
              Keeper_group_config.resolve_membership ~groups:group_table
                ~raw_group:decl.declared_group
            with
            | Keeper_group_config.No_group -> (by_group, unresolved)
            | Keeper_group_config.Member group ->
                let gid_str = Patchbay_first_class.slug_to_string group.id in
                let next =
                  StringMap.update gid_str
                    (function
                      | None -> Some [ keeper_name ]
                      | Some prev -> Some (keeper_name :: prev))
                    by_group
                in
                (next, unresolved)
            | Keeper_group_config.Missing_group gid ->
                let row =
                  {
                    keeper_name;
                    raw_group = Patchbay_first_class.slug_to_string gid;
                    status = Unresolved_missing_group;
                    unresolved_detail = None;
                  }
                in
                (by_group, row :: unresolved)
            | Keeper_group_config.Invalid_group_reference raw ->
                let row =
                  {
                    keeper_name;
                    raw_group = raw;
                    status = Unresolved_invalid_reference;
                    unresolved_detail = None;
                  }
                in
                (by_group, row :: unresolved)
            | Keeper_group_config.Unreadable_group (gid, err) ->
                let row =
                  {
                    keeper_name;
                    raw_group = Patchbay_first_class.slug_to_string gid;
                    status = Unresolved_unreadable_group;
                    unresolved_detail =
                      Some (Keeper_group_config.read_error_to_string err);
                  }
                in
                (by_group, row :: unresolved)))
      (StringMap.empty, []) configured_keepers
  in
  let groups =
    List.map
      (fun (group : Keeper_group_config.t) ->
        let gid_str = Patchbay_first_class.slug_to_string group.id in
        let member_names =
          Option.value ~default:[] (StringMap.find_opt gid_str members_by_group)
        in
        Graphql_patchbay_groups.project_group ~base_path ~member_names group)
      valid_groups
  in
  let unresolved_keepers =
    List.sort
      (fun (a : unresolved_keeper_view) (b : unresolved_keeper_view) ->
        String.compare a.keeper_name b.keeper_name)
      unresolved_rev
  in
  let scan, rules = Patchbay_toml.scan_with_rules ~config_root in
  let patch_docs = scan.active_patches in
  let refused_patches = List.map Graphql_refused_files.refused_file_of_patch scan.refused_patches in
  let patches =
    List.map
      (Graphql_patch_view.project_patch ~installed ~all_patches:patch_docs ~passages
         ~loop_of:(Graphql_patch_view.loops_among ~config patch_docs))
      patch_docs
  in
  let patch_goal_ids =
    List.fold_left
      (fun gids (doc : Patchbay_toml.patch_doc) ->
        if not doc.enabled then gids
        else
          let gids =
            List.fold_left
              (fun acc (_, spec) ->
                match spec with
                | `Fusion_seat (_ : Patchbay_signal.fusion_seat) -> acc
                | `Gate cond -> collect_gate_goal_ids acc cond
                | `Switch branches ->
                    List.fold_left
                      (fun inner (_, filter) ->
                        collect_filter_goal_ids inner filter)
                      acc branches)
              gids doc.utilities
          in
          List.fold_left
            (fun acc (cable : Patchbay_signal.cable) ->
              let acc = collect_filter_goal_ids acc cable.filter in
              match cable.gate with
              | None -> acc
              | Some cond -> collect_gate_goal_ids acc cond)
            gids doc.cables)
      StringSet.empty patch_docs
  in
  let linked_goal_ids =
    List.fold_left
      (fun gids (g : Graphql_patchbay_groups.group_view) ->
        List.fold_left (fun acc gid -> StringSet.add gid acc) gids g.Graphql_patchbay_groups.group_goals)
      patch_goal_ids groups
  in
  let goal_throughput = { linked_goal_ids = StringSet.elements linked_goal_ids } in
  let fusion_templates, fusion_refusals = Patchbay_templates.fusion
      ~reserved:(List.map (fun (template : Graphql_patch_view.template_view) -> template.Graphql_patch_view.template_id) Graphql_patch_view.shipped_template_views)
      offer.fusion_policy in
  {
    groups;
    refused_groups =
      List.map
        (Graphql_refused_files.sanitize_refused ~base_path ~config_root ~access ~dir_label:"groups")
        refused_groups;
    unresolved_keepers;
    patches;
    refused_patches =
      List.map
        (Graphql_refused_files.sanitize_refused ~base_path ~config_root ~access ~dir_label:"patches")
        refused_patches;
    shut_guest_paths =
      (* A Keeper's guests stay on record after its file is gone, and there is
         no path to open for it. *)
      List.filter (fun keeper -> List.mem keeper configured_keepers) guest_keepers
      |> List.filter_map (shut_guest_path_of ~patches:patch_docs);
    templates =
      Graphql_patch_view.shipped_template_views
      @ List.map
          (fun patch ->
            Graphql_patch_view.project_template { Patchbay_templates.patch; groups = []; card = None })
          fusion_templates;
    refused_templates = Graphql_patch_view.shipped_template_refusals @ List.map Graphql_refused_files.refused_file_of_patch fusion_refusals;
    available_tools = offer.tools;
    available_addons = offer.addons;
    out_jacks = offer.out_jacks;
    goal_throughput;
    configured_keeper_names = configured_keepers;
    outside_text_readable =
      (match rules with
       | Outside_text_laws.Rules_read _ -> true
       | Outside_text_laws.Rules_unread -> false);
    outside_text_problems =
      (match rules with
       | Outside_text_laws.Rules_read rows when Graphql_refused_files.is_operator_access access ->
           Patch_store.outside_text_problems ~base_path rows
       | Outside_text_laws.Rules_read _ | Outside_text_laws.Rules_unread -> [])
      @
      (if Graphql_refused_files.is_operator_access access
       then List.concat_map (Patch_store.tool_cable_problems ~base_path) patch_docs
       else []);
    walk_tool_names = Patchbay_walks.all_tool_names;
    walk_memory_names = Patchbay_walks.all_memory_names;
    walk_host_keeper_names =
      (* Only an operator saves a patch that declares a walk, so only the
         operator's editor is told which Keepers a walk may borrow. *)
      (if Graphql_refused_files.is_operator_access access
       then List.filter Patch_store.is_operator_keeper configured_keepers
       else []);
    ai_cover_available =
      Graphql_refused_files.is_operator_access access
      &&
      (try (Graphql_lane_covers.active_lane_cover_generator ()).Graphql_lane_covers.is_available () with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | _ -> false);
    passage_record =
      (let sanitize = Graphql_refused_files.sanitize_host_paths ~base_path ~config_root ~access in
       match passages.Graphql_cable_passages.passage_reading with
       | Error detail ->
           {
             passage_read_error = Some (sanitize detail);
             passage_oldest_at = None;
             passage_unreadable_lines = None;
             passage_unread_queues = [];
           }
       | Ok reading ->
           {
             passage_read_error =
               (match passages.Graphql_cable_passages.rows_waiting with
               | Ok _ -> None
               | Error detail -> Some (sanitize detail));
             passage_oldest_at = reading.oldest_at;
             passage_unreadable_lines = Some reading.unreadable_lines;
             passage_unread_queues = StringSet.elements passages.Graphql_cable_passages.queues_unread;
           });
  }
