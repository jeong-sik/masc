module Patch_store = Patchbay_patch_store
module Offered_jacks = Patchbay_offered_jacks

(* Which wiring law a save broke. A refusal of the laws also carries what it is
   about, so the schema's enum lists the laws here, in the order the laws
   declare their refusals: those of walks and connector paths, then those of
   tool cables. [walk_law_of_refusal] names one for every refusal the laws
   have. *)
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

let law_of_walk_refusal : Patchbay_walks.refusal -> walk_law = function
  | Patch_walk_laws.Duplicate_walk _ -> Law_duplicate_walk
  | Patch_walk_laws.Host_not_operator _ -> Law_host_not_operator
  | Patch_walk_laws.Digest_sends_outside _ -> Law_digest_sends_outside
  | Patch_walk_laws.Digest_answer_elsewhere _ -> Law_digest_answer_elsewhere
  | Patch_walk_laws.Review_missing _ -> Law_review_missing
  | Patch_walk_laws.Reviewer_has_review _ -> Law_reviewer_has_review
  | Patch_walk_laws.Reviewer_sends_outside _ -> Law_reviewer_sends_outside
  | Patch_walk_laws.Reviewer_wired _ -> Law_reviewer_wired
  | Patch_walk_laws.Unknown_walk _ -> Law_unknown_walk
  | Patch_walk_laws.Connector_message_elsewhere _ -> Law_connector_message_elsewhere
  | Patch_walk_laws.Connector_turn_other_input _ -> Law_connector_turn_other_input
  | Patch_walk_laws.Connector_answer_elsewhere _ -> Law_connector_answer_elsewhere
  | Patch_walk_laws.Connector_reply_other_input _ -> Law_connector_reply_other_input
  | Patch_walk_laws.Connector_reviewer_elsewhere _ -> Law_connector_reviewer_elsewhere
  | Patch_walk_laws.Connector_message_twice _ -> Law_connector_message_twice
  | Patch_walk_laws.Connector_answer_twice _ -> Law_connector_answer_twice
  | Patch_walk_laws.Connector_path_unpaired _ -> Law_connector_path_unpaired

let law_of_tool_cable_refusal : Patchbay_tool_cables.refusal -> walk_law = function
  | Tool_cable_laws.Tool_input_elsewhere _ -> Law_tool_input_elsewhere
  | Tool_cable_laws.Tool_run_other_input _ -> Law_tool_run_other_input
  | Tool_cable_laws.Tool_input_unjudged _ -> Law_tool_input_unjudged
  | Tool_cable_laws.Tool_judge_unknown _ -> Law_tool_judge_unknown
  | Tool_cable_laws.Tool_input_twice _ -> Law_tool_input_twice

let walk_law_of_refusal : Patchbay_wiring.refusal -> walk_law = function
  | Patchbay_wiring.Walk_law refusal -> law_of_walk_refusal refusal
  | Patchbay_wiring.Tool_cable_law refusal -> law_of_tool_cable_refusal refusal

let walk_law_name = function
  | Law_duplicate_walk -> "DUPLICATE_WALK"
  | Law_host_not_operator -> "HOST_NOT_OPERATOR"
  | Law_digest_sends_outside -> "DIGEST_SENDS_OUTSIDE"
  | Law_digest_answer_elsewhere -> "DIGEST_ANSWER_ELSEWHERE"
  | Law_review_missing -> "REVIEW_MISSING"
  | Law_reviewer_has_review -> "REVIEWER_HAS_REVIEW"
  | Law_reviewer_sends_outside -> "REVIEWER_SENDS_OUTSIDE"
  | Law_reviewer_wired -> "REVIEWER_WIRED"
  | Law_unknown_walk -> "UNKNOWN_WALK"
  | Law_connector_message_elsewhere -> "CONNECTOR_MESSAGE_ELSEWHERE"
  | Law_connector_turn_other_input -> "CONNECTOR_TURN_OTHER_INPUT"
  | Law_connector_answer_elsewhere -> "CONNECTOR_ANSWER_ELSEWHERE"
  | Law_connector_reply_other_input -> "CONNECTOR_REPLY_OTHER_INPUT"
  | Law_connector_reviewer_elsewhere -> "CONNECTOR_REVIEWER_ELSEWHERE"
  | Law_connector_message_twice -> "CONNECTOR_MESSAGE_TWICE"
  | Law_connector_answer_twice -> "CONNECTOR_ANSWER_TWICE"
  | Law_connector_path_unpaired -> "CONNECTOR_PATH_UNPAIRED"
  | Law_tool_input_elsewhere -> "TOOL_INPUT_ELSEWHERE"
  | Law_tool_run_other_input -> "TOOL_RUN_OTHER_INPUT"
  | Law_tool_input_unjudged -> "TOOL_INPUT_UNJUDGED"
  | Law_tool_judge_unknown -> "TOOL_JUDGE_UNKNOWN"
  | Law_tool_input_twice -> "TOOL_INPUT_TWICE"

(* One refusal as a client reads it: the law, and the walk or the Keeper it
   is about. A refusal names one of the two. *)
type walk_refusal_view = {
  law : walk_law;
  refused_walk : string option;
  refused_keeper : string option;
}

let walk_refusal_view (refusal : Patchbay_wiring.refusal) =
  let law = walk_law_of_refusal refusal in
  let about_keeper keeper =
    { law; refused_walk = None; refused_keeper = Some keeper }
  in
  match refusal with
  | Patchbay_wiring.Tool_cable_law refusal ->
      about_keeper (Patchbay_tool_cables.refused_keeper refusal).keeper
  | Patchbay_wiring.Walk_law refusal -> (
      match Patchbay_walks.refused refusal with
      | Patchbay_walks.Refused_walk ((_ : string), walk) ->
          {
            law;
            refused_walk = Some (Patchbay_first_class.slug_to_string walk);
            refused_keeper = None;
          }
      | Patchbay_walks.Refused_connector_cable
          { Patchbay_walks.connector_keeper; patch_id = (_ : string) } ->
          about_keeper connector_keeper)

(* [*_storage_failure] is the server's disk: the patches directory, its lock
   or a patch file could not be read or written. [*_validation_failure] is the
   request: the id or the TOML the caller sent. [*_revision_conflict] is a
   patch that is not at the revision the caller read; the schema answers it as
   a validation failure. [Save_patch_walk_law_failure]
   is the request too: the patch is enabled and breaks the wiring laws, and
   each refusal says which law and for which walk or Keeper. *)
type save_patch_outcome =
  | Save_patch_ok of Graphql_patch_view.patch_view
  | Save_patch_validation_failure of string
  | Save_patch_walk_law_failure of Patchbay_wiring.refusal list
  | Save_patch_authority_denied of string
  | Save_patch_already_exists of string
  | Save_patch_revision_conflict of string
  | Save_patch_storage_failure of Patch_store.storage_failure

type delete_patch_outcome =
  | Delete_patch_ok of string
  | Delete_patch_not_found of string
  | Delete_patch_authority_denied of string
  | Delete_patch_validation_failure of string
  | Delete_patch_revision_conflict of string
  | Delete_patch_storage_failure of Patch_store.storage_failure

let save_refusal : save_patch_outcome -> Patchbay_patch_audit.refusal option = function
  | Save_patch_ok (_ : Graphql_patch_view.patch_view) -> None
  | Save_patch_validation_failure (_ : string)
  | Save_patch_walk_law_failure (_ : Patchbay_wiring.refusal list) ->
      Some Patchbay_patch_audit.Invalid
  | Save_patch_authority_denied (_ : string) -> Some Patchbay_patch_audit.Not_allowed
  | Save_patch_already_exists (_ : string) -> Some Patchbay_patch_audit.Already_exists
  | Save_patch_revision_conflict (_ : string) ->
      Some Patchbay_patch_audit.Changed_since_read
  | Save_patch_storage_failure (_ : Patch_store.storage_failure) ->
      Some Patchbay_patch_audit.Storage_failed

let delete_refusal : delete_patch_outcome -> Patchbay_patch_audit.refusal option = function
  | Delete_patch_ok (_ : string) -> None
  | Delete_patch_not_found (_ : string) -> Some Patchbay_patch_audit.Not_stored
  | Delete_patch_authority_denied (_ : string) -> Some Patchbay_patch_audit.Not_allowed
  | Delete_patch_validation_failure (_ : string) -> Some Patchbay_patch_audit.Invalid
  | Delete_patch_revision_conflict (_ : string) ->
      Some Patchbay_patch_audit.Changed_since_read
  | Delete_patch_storage_failure (_ : Patch_store.storage_failure) ->
      Some Patchbay_patch_audit.Storage_failed

(* Each call reads the declaration directory again: a mutation answers from
   the declarations as they are when it runs. *)
let installed_addons_of_config ~reader (config : Workspace_utils.config) =
  Offered_jacks.installed_addons
    (Offered_jacks.visible_declarations ~reader
       (Offered_jacks.load_addon_config ~base_path:config.base_path
          ~config_root:(Patch_store.config_root_of config))
         .declarations)

(* ------------------------------------------------------------------------- *)
(* Mutation handlers                                                         *)
(* ------------------------------------------------------------------------- *)

let save_patch ~(config : Workspace_utils.config)
    ~(caller : Patchbay_toml.caller) ~(reader : Lane_addon_visibility.reader)
    ~replaces ~id ~toml : save_patch_outcome =
  match Patch_store.save ~config ~caller ~replaces ~id ~toml with
  | Patch_store.Save_validation_failure reason
  | Patch_store.Save_jack_refused reason ->
      Save_patch_validation_failure reason
  | Patch_store.Save_walk_law_failure refusals ->
      Save_patch_walk_law_failure refusals
  | Patch_store.Save_authority_denied reason ->
      Save_patch_authority_denied reason
  | Patch_store.Save_already_exists patch_id ->
      Save_patch_already_exists patch_id
  | Patch_store.Save_revision_conflict patch_id ->
      Save_patch_revision_conflict
        (Printf.sprintf
           "Patch '%s' changed or is no longer available. Copy your edits, \
            discard the draft and reload Rack before applying them again."
           patch_id)
  | Patch_store.Save_storage_failure failure ->
      Save_patch_storage_failure failure
  | Patch_store.Saved normalized ->
      let active_patches, _ =
        Graphql_refused_files.scan_patches_dir ~config_root:(Patch_store.config_root_of config)
      in
      let all_patches =
        if
          List.exists
            (fun (p : Patchbay_toml.patch_doc) ->
              String.equal p.id normalized.id)
            active_patches
        then active_patches
        else normalized :: active_patches
      in
      let view =
        Graphql_patch_view.project_patch
          ~installed:(installed_addons_of_config ~reader config)
          ~all_patches
          ~passages:(Graphql_cable_passages.load_passages ~config)
          ~loop_of:(Graphql_patch_view.loops_among ~config all_patches)
          normalized
      in
      Save_patch_ok view

(* Catalog entries populate the dock's selectable suggestions. Goals and
   schedules are read only for the card that asks for one ({!dock_patch}). *)
let dock_catalog ~(config : Workspace_utils.config) ~visible ~installed :
    Patchbay_dock.catalog =
  let rings = Offered_jacks.rings_outside_patch ~installed in
  let base_path = config.base_path in
  let config_root = Patch_store.config_root_of config in
  let group_scan = Keeper_group_config.scan_dir ~config_root in
  {
    addons =
      List.map
        (fun (addon : Offered_jacks.addon_port_view) ->
          {
            Patchbay_drop_board.run_id = addon.run_id;
            installation_id = addon.installation_id;
            outputs = addon.outputs;
            actions = addon.input_actions;
            supports_refresh =
              List.exists
                (fun (jack : Patchbay_first_class.in_jack) ->
                  Patchbay_first_class.equal_in_port jack.port
                    Patchbay_first_class.In_addon_refresh)
                addon.addon_in_jacks;
          })
        (Offered_jacks.addon_port_views ~rings visible);
    keepers =
      (Keeper_types_profile.snapshot_configured_keeper_names
         (Keeper_types_profile.read_keeper_profile_snapshot ~base_path)
       :> string list);
    groups =
      List.filter_map
        (fun (group_id, read) ->
          match read with
          | Ok (_ : Keeper_group_config.t) -> Some group_id
          | Error (_ : Keeper_group_config.read_error) -> None)
        group_scan.groups;
    goals = [];
    sub_boards = [];
    schedules = [];
    tools =
      List.map
        (fun (tool : Offered_jacks.tool_port_view) -> tool.tool_name)
        (Offered_jacks.load_available_tools ~rings ~addon_names:(Offered_jacks.visible_addon_tools visible));
  }

type dock_ground = {
  dock_draft : Patchbay_toml.patch_doc;
  dock_others : Patchbay_toml.patch_doc list;
  dock_is_admin : bool;
  dock_catalog : Patchbay_dock.catalog;
  dock_installed : Patchbay_jack_rings.installed_addon list;
}

(* The draft with the authority a save of it by [caller] would store. The
   screen writes no owner into its document, so the draft of an owned patch
   parses as a shared one; settled against the stored patch it is the
   owner's again. A draft the caller may not save, or a reader who saves
   nothing ([None]), keeps the stored patch's authority. *)
let settled_draft ~caller ~existing (draft : Patchbay_toml.patch_doc) =
  let stored_authority () =
    match existing with
    | Some (stored : Patchbay_toml.patch_doc) ->
        { draft with Patchbay_toml.authority = stored.authority }
    | None -> draft
  in
  match caller with
  | None -> stored_authority ()
  | Some caller -> (
      match
        Patchbay_toml.authorize_write
          ~receiver:Patchbay_keeper_delivery.keeper_receiver ~caller ~existing
          ~candidate:draft
      with
      | Ok (settled : Patchbay_toml.patch_doc) ->
          { draft with Patchbay_toml.authority = settled.authority }
      | Error (_ : Patchbay_toml.auth_error) -> stored_authority ())

(* The editor's unsaved document as a patch, with the authority a save by
   [caller] would store, and the stored patches other than the one it would
   replace. *)
let draft_among_stored ~config_root ~caller (draft : Graphql_patchbay_dock.draft) :
    (Patchbay_toml.patch_doc * Patchbay_toml.patch_doc list, string) result =
  match Patchbay_toml.validate_patch_id draft.patch_id with
  | Error reason -> Error reason
  | Ok id -> (
      match Patchbay_toml.parse_toml ~id draft.toml with
      | Error err -> Error (Patchbay_toml.parse_error_to_string err)
      | Ok doc ->
          let stored, _ = Graphql_refused_files.scan_patches_dir ~config_root in
          let same, others =
            List.partition
              (fun (peer : Patchbay_toml.patch_doc) -> String.equal peer.id id)
              stored
          in
          let existing =
            match same with
            | stored :: (_ : Patchbay_toml.patch_doc list) -> Some stored
            | [] -> None
          in
          Ok (settled_draft ~caller ~existing doc, others))

(* What a drop or a drag stands on: the draft as a patch, the stored patches
   other than it, and what the caller may bind. *)
let dock_ground ~(config : Workspace_utils.config)
    ~(reader : Lane_addon_visibility.reader) ~(caller : Patchbay_toml.caller)
    (draft : Graphql_patchbay_dock.draft) : (dock_ground, string) result =
  Result.map
    (fun (dock_draft, dock_others) ->
      let visible =
        Offered_jacks.visible_declarations ~reader
          (Offered_jacks.load_addon_config ~base_path:config.base_path
             ~config_root:(Patch_store.config_root_of config))
            .declarations
      in
      let dock_installed = Offered_jacks.installed_addons visible in
      {
        dock_draft;
        dock_others;
        dock_is_admin =
          (match caller with
           | Patchbay_toml.Operator _ -> true
           | Patchbay_toml.Person _ | Patchbay_toml.Service -> false);
        dock_catalog =
          dock_catalog ~config ~visible ~installed:dock_installed;
        dock_installed;
      })
    (draft_among_stored ~config_root:(Patch_store.config_root_of config) ~caller:(Some caller)
       draft)

(* The draft as the screen draws a patch: its cards on their stages and its
   cables routed between them. Nothing is stored. *)
let view_draft ~(config : Workspace_utils.config)
    ~(reader : Lane_addon_visibility.reader) ~caller
    (draft : Graphql_patchbay_dock.draft) : (Graphql_patch_view.patch_view, string) result =
  let config_root = Patch_store.config_root_of config in
  Result.map
    (fun (doc, others) ->
      Graphql_patch_view.project_patch
        ~installed:(installed_addons_of_config ~reader config)
        ~all_patches:(doc :: others)
        ~passages:(Graphql_cable_passages.load_passages ~config)
        ~loop_of:(Graphql_patch_view.loops_among ~config (doc :: others))
        doc)
    (draft_among_stored ~config_root ~caller draft)

(* The draft with [occupant] in the seat [seat] names, drawn like
   {!view_draft} draws a draft. Both are module addresses. Nothing is
   stored. *)
let reseat_draft ~(config : Workspace_utils.config)
    ~(reader : Lane_addon_visibility.reader) ~caller ~seat ~occupant
    (draft : Graphql_patchbay_dock.draft) : (Graphql_patch_view.patch_view, string) result =
  let open Result.Syntax in
  let config_root = Patch_store.config_root_of config in
  let* seat = Patchbay_first_class.parse_module_addr seat in
  let* occupant = Patchbay_first_class.parse_module_addr occupant in
  let* doc, others = draft_among_stored ~config_root ~caller draft in
  let* reseated =
    Result.map_error Patchbay_reseat.refusal_to_string
      (Patchbay_reseat.reseat ~seat ~occupant doc)
  in
  Ok
    (Graphql_patch_view.project_patch
       ~installed:(installed_addons_of_config ~reader config)
       ~all_patches:(reseated :: others)
       ~passages:(Graphql_cable_passages.load_passages ~config)
       ~loop_of:(Graphql_patch_view.loops_among ~config (reseated :: others))
       reseated)

let enabled_patches (patches : Patchbay_toml.patch_doc list) =
  List.filter (fun (patch : Patchbay_toml.patch_doc) -> patch.enabled) patches

let dock_patch ~(config : Workspace_utils.config)
    ~(reader : Lane_addon_visibility.reader) ~(caller : Patchbay_toml.caller)
    (drop : Graphql_patchbay_dock.drop) :
    (Graphql_patch_view.patch_view Graphql_patchbay_dock.drop_outcome, Gql_field_error.t)
    result =
  match dock_ground ~config ~reader ~caller drop.draft with
  | Error reason -> Ok (Graphql_patchbay_dock.Invalid_draft reason)
  | Ok ground -> (
      let open Result.Syntax in
      let+ catalog =
        let open Patchbay_drop_board in
        let unread what detail =
          Log.Misc.warn "graphql patchbayDock: %s" detail;
          Gql_field_error.Failed (what ^ " could not be read")
        in
        match drop.subject with
        | Drag_module_template Tpl_schedule ->
            let+ schedules =
              Offered_jacks.patchbay_schedules config ~reader:reader.keeper_caller
              |> Result.map_error (unread "the schedules")
            in
            { ground.dock_catalog with schedules }
        | Drag_module_template Tpl_goal ->
            let+ goals =
              Goal_store.list_goals_result config ()
              |> Result.map_error (fun error ->
                unread "the Goals" (Goal_store.unavailable_to_string error))
            in
            { ground.dock_catalog with
              goals = List.map (fun (goal : Goal_store.goal) -> goal.id) goals }
        | Drag_module_template
            (Tpl_keeper | Tpl_group | Tpl_fusion | Tpl_board
            | Tpl_addon | Tpl_tool | Tpl_utility_gate | Tpl_utility_switch)
        | Drag_module_bound _ | Drag_cable_from_jack _ | Drag_cable_from_card _ ->
            Ok ground.dock_catalog
      in
      match
        Patchbay_dock.dock ~is_admin:ground.dock_is_admin
          ~catalog
          ~peers:(enabled_patches ground.dock_others)
          ~subject:drop.subject ~target:drop.target ~answers:drop.answers
          ground.dock_draft
      with
      | Error reason -> Graphql_patchbay_dock.Invalid_draft reason
      | Ok (Patchbay_dock.Refused reason) ->
          Graphql_patchbay_dock.Refused reason
      | Ok (Patchbay_dock.Needs_answers { questions; rejected }) ->
          Graphql_patchbay_dock.Needs_answers { questions; rejected }
      | Ok (Patchbay_dock.Docked { doc; focus }) ->
          Graphql_patchbay_dock.Docked
            {
              patch =
                Graphql_patch_view.project_patch ~installed:ground.dock_installed
                  ~all_patches:(doc :: ground.dock_others)
                  ~passages:(Graphql_cable_passages.load_passages ~config)
                  ~loop_of:(Graphql_patch_view.loops_among ~config (doc :: ground.dock_others))
                  doc;
              focus;
            })

let dock_targets ~(config : Workspace_utils.config)
    ~(reader : Lane_addon_visibility.reader) ~(caller : Patchbay_toml.caller)
    (drag : Graphql_patchbay_dock.drag) : Graphql_patchbay_dock.drag_outcome =
  match dock_ground ~config ~reader ~caller drag.dragged_over with
  | Error reason -> Graphql_patchbay_dock.Targets_invalid_draft reason
  | Ok ground ->
      Graphql_patchbay_dock.Targets_checked
        (Patchbay_dock.check_targets ~is_admin:ground.dock_is_admin
           ~catalog:ground.dock_catalog
           ~peers:(enabled_patches ground.dock_others)
           ~subject:drag.dragged ~targets:drag.targets ground.dock_draft)

let delete_patch ~(config : Workspace_utils.config)
    ~(caller : Patchbay_toml.caller) ~id ~expected_revision : delete_patch_outcome =
  match Patch_store.delete ~config ~caller ~id ~expected_revision with
  | Patch_store.Deleted patch_id -> Delete_patch_ok patch_id
  | Patch_store.Delete_not_found patch_id -> Delete_patch_not_found patch_id
  | Patch_store.Delete_revision_conflict patch_id ->
      Delete_patch_revision_conflict
        (Printf.sprintf "Patch '%s' changed. Reload it and review the changes before deleting."
           patch_id)
  | Patch_store.Delete_authority_denied reason ->
      Delete_patch_authority_denied reason
  | Patch_store.Delete_validation_failure reason ->
      Delete_patch_validation_failure reason
  | Patch_store.Delete_storage_failure failure ->
      Delete_patch_storage_failure failure
