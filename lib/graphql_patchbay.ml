module Schema = Graphql.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)
module StringSet = Set.Make (String)

module PairKey = struct
  type t = string * string

  let compare (a1, a2) (b1, b2) =
    let cmp = String.compare a1 b1 in
    if cmp <> 0 then cmp else String.compare a2 b2
end

module PairMap = Map.Make (PairKey)

(* ------------------------------------------------------------------------- *)
(* Payload-free enum projections                                             *)
(*                                                                           *)
(* graphql 0.14.0 compares enum values with physical equality (==), so every *)
(* type given to Schema.enum MUST contain only 0-argument constructors.      *)
(* ------------------------------------------------------------------------- *)

type member_status =
  | Member_idle
  | Member_busy
[@@deriving enumerate]

let member_status_name = function
  | Member_idle -> "IDLE"
  | Member_busy -> "BUSY"

type unresolved_status =
  | Unresolved_missing_group
  | Unresolved_invalid_reference
  | Unresolved_unreadable_group
[@@deriving enumerate]

let unresolved_status_name = function
  | Unresolved_missing_group -> "MISSING_GROUP"
  | Unresolved_invalid_reference -> "INVALID_REFERENCE"
  | Unresolved_unreadable_group -> "UNREADABLE_GROUP"

type utility_kind =
  | Utility_join
  | Utility_gate
  | Utility_switch
  | Utility_fusion_input | Utility_fusion_panel | Utility_fusion_judge
  | Utility_fusion_final | Utility_fusion_output
[@@deriving enumerate]

let utility_kind_name = function
  | Utility_join -> "JOIN"
  | Utility_gate -> "GATE"
  | Utility_switch -> "SWITCH"
  | Utility_fusion_input -> "FUSION_INPUT"
  | Utility_fusion_panel -> "FUSION_PANEL"
  | Utility_fusion_judge -> "FUSION_JUDGE"
  | Utility_fusion_final -> "FUSION_FINAL"
  | Utility_fusion_output -> "FUSION_OUTPUT"

type wake_mode =
  | Wake_steer
  | Wake_now
  | Wake_at_tick
  | Wake_carry
[@@deriving enumerate]

let wake_mode_of = function
  | Patchbay_first_class.Wake_steer -> Wake_steer
  | Patchbay_first_class.Wake_now -> Wake_now
  | Patchbay_first_class.Wake_at_tick -> Wake_at_tick
  | Patchbay_first_class.Wake_carry -> Wake_carry

let wake_mode_name = function
  | Wake_steer -> "STEER"
  | Wake_now -> "NOW"
  | Wake_at_tick -> "AT_TICK"
  | Wake_carry -> "CARRY"

type lane_archetype =
  | Lane_goal
  | Lane_pipeline
  | Lane_watch
  | Lane_solo
[@@deriving enumerate]

let lane_archetype_of = function
  | Patchbay_toml.Archetype_goal -> Lane_goal
  | Patchbay_toml.Archetype_pipeline -> Lane_pipeline
  | Patchbay_toml.Archetype_watch -> Lane_watch
  | Patchbay_toml.Archetype_solo -> Lane_solo

let lane_archetype_name = function
  | Lane_goal -> "GOAL"
  | Lane_pipeline -> "PIPELINE"
  | Lane_watch -> "WATCH"
  | Lane_solo -> "SOLO"

type tool_category =
  | Toolcat_plan
  | Toolcat_operator
  | Toolcat_runtime
  | Toolcat_run
  | Toolcat_agent
  | Toolcat_task
  | Toolcat_state
  | Toolcat_control
  | Toolcat_timeline
  | Toolcat_schedule
  | Toolcat_code
  | Toolcat_misc
  | Toolcat_wiki
  | Toolcat_external
  | Toolcat_inline
  | Toolcat_keeper_task
  | Toolcat_goal
  | Toolcat_board
  | Toolcat_keeper
  | Toolcat_mcp
  | Toolcat_tool
[@@deriving enumerate]

let tool_category_name = function
  | Toolcat_plan -> "PLAN"
  | Toolcat_operator -> "OPERATOR"
  | Toolcat_runtime -> "RUNTIME"
  | Toolcat_run -> "RUN"
  | Toolcat_agent -> "AGENT"
  | Toolcat_task -> "TASK"
  | Toolcat_state -> "STATE"
  | Toolcat_control -> "CONTROL"
  | Toolcat_timeline -> "TIMELINE"
  | Toolcat_schedule -> "SCHEDULE"
  | Toolcat_code -> "CODE"
  | Toolcat_misc -> "MISC"
  | Toolcat_wiki -> "WIKI"
  | Toolcat_external -> "EXTERNAL"
  | Toolcat_inline -> "INLINE"
  | Toolcat_keeper_task -> "KEEPER_TASK"
  | Toolcat_goal -> "GOAL"
  | Toolcat_board -> "BOARD"
  | Toolcat_keeper -> "KEEPER"
  | Toolcat_mcp -> "MCP"
  | Toolcat_tool -> "TOOL"

(* ------------------------------------------------------------------------- *)
(* Internal projection records                                               *)
(* ------------------------------------------------------------------------- *)

type group_member_view = {
  member_name : string;
  member_status : member_status;
}

type inbox_item_view = {
  item_id : string;
  event_id : string;
  source : string;
  subject_key : string;
  fact : string;
  wake : wake_mode;
  exclude_actor : string option;
  cable_id : string;
  inbox_patch_id : string;
}

type out_jack_view = {
  jack : Patchbay_first_class.out_jack;
  produced : bool;
}

type group_view = {
  group_id : string;
  group_name : string;
  group_description : string;
  group_instructions : string;
  group_goals : string list;
  members : group_member_view list;
  inbox_depth : int;
  inbox_items : inbox_item_view list;
  group_out_jacks : out_jack_view list;
}

type refused_file_view = {
  id_or_file : string;
  reason : Patchbay_toml.refused_reason;
  detail : string;
}

type unresolved_keeper_view = {
  keeper_name : string;
  raw_group : string;
  status : unresolved_status;
  unresolved_detail : string option;
}

type switch_branch_view = {
  branch : string;
  branch_filter : string;
}

type join_progress_view = {
  join_subject_key : string;
  arrived : int;
  total : int;
  arrived_slots : string list;
}

type utility_view = {
  utility_id : string;
  utility_kind : utility_kind;
  fusion_preset : string option;
  fusion_member : string option;
  slots : string list;
  utility_gate : string option;
  branches : switch_branch_view list;
  join_progress : join_progress_view list;
  utility_out_jacks : out_jack_view list;
}

type cable_view = {
  cable_view_id : string;
  from_jack : Patchbay_first_class.out_jack;
  from_jack_produced : bool;
  to_jack : Patchbay_first_class.in_jack;
  cable_wake : wake_mode;
  when_filter : string;
  cable_exclude_actor : bool;
  cable_gate : string option;
  last_digest : string option;
  last_subject_key : string option;
  last_fired_at : float option;
}

type insert_view = {
  insert_id : string;
  target_scope : string;
  point : string;
  handler_addon : string option;
  insert_gate : string option;
}

type cable_geometry =
  | Geometry_forward
  | Geometry_intra_bay
  | Geometry_feedback
[@@deriving enumerate]

let cable_geometry_name = function
  | Geometry_forward -> "FORWARD"
  | Geometry_intra_bay -> "INTRA_BAY"
  | Geometry_feedback -> "FEEDBACK"

type bay_pin_view = {
  pin_id : string;
  pin_title : string;
  pin_modules : string list;
}

type placed_module_view = {
  address : string;
  module_kind : Graphql_patchbay_jack_parts.module_kind;
  slot_index : int;
}

type stage_bay_view = {
  bay_index : int;
  bay_id : string;
  bay_title : string;
  pinned : bool;
  bay_modules : placed_module_view list;
}

type routed_cable_view = {
  routed_cable_id : string;
  geometry : cable_geometry;
  from_bay : int;
  from_slot : int;
  to_bay : int;
  to_slot : int;
}

type rack_layout_view = {
  stage_bays : stage_bay_view list;
  routed_cables : routed_cable_view list;
}

type patch_view = {
  patch_id : string;
  patch_name : string;
  patch_description : string;
  patch_enabled : bool;
  operator_authority : bool;
  toml : string;
  utilities : utility_view list;
  cables : cable_view list;
  inserts : insert_view list;
  archetype : lane_archetype option;
  cover : string option;
  mounted : string list;
  bays : bay_pin_view list;
  layout : (rack_layout_view, string) result;
}

type template_view = {
  template_id : string;
  template_patch : patch_view;
}

type tool_port_view = {
  tool_name : string;
  category : tool_category;
  tool_out_ports : string list;
  tool_out_jacks : out_jack_view list;
}

type addon_port_view = {
  run_id : string;
  installation_id : string;
  addon_enabled : bool;
  addon_title : string;
  addon_description : string option;
  (** The package manifest's [interface.presentation] description, the same
      text the package catalog lists. [None] when the package writes none. *)
  outputs : string list;
  actions : string list;
  input_actions : string list;
  (** The actions used by both individual input jacks and card docking. *)
  addon_in_ports : string list;
  addon_out_ports : string list;
  addon_out_jacks : out_jack_view list;
}

type goal_throughput_view = {
  active_goal_count : int;
  patched_group_count : int;
  idle_voice_count : int;
  busy_voice_count : int;
  queued_inbox_count : int;
  stalled_digest_count : int;
  active_cable_count : int;
  linked_goal_ids : string list;
}

(* graphql compares enum values with (==); [emit_refusal] has only constant
   constructors. *)
let engine_refusal_name : Patchbay_runtime.emit_refusal -> string = function
  | Patchbay_runtime.Routing_inputs_unavailable -> "ROUTING_INPUTS_UNAVAILABLE"
  | Patchbay_runtime.Task_input_unavailable -> "TASK_INPUT_UNAVAILABLE"
  | Patchbay_runtime.Terminal_routes_unavailable -> "TERMINAL_ROUTES_UNAVAILABLE"
  | Patchbay_runtime.Addon_output_unavailable -> "ADDON_OUTPUT_UNAVAILABLE"
  | Patchbay_runtime.Webhook_input_unavailable -> "WEBHOOK_INPUT_UNAVAILABLE"
  | Patchbay_runtime.Keeper_recipient_unavailable -> "KEEPER_RECIPIENT_UNAVAILABLE"
  | Patchbay_runtime.State_lock_failed -> "STATE_LOCK_FAILED"
  | Patchbay_runtime.State_unreadable -> "STATE_UNREADABLE"
  | Patchbay_runtime.State_malformed -> "STATE_MALFORMED"
  | Patchbay_runtime.State_unsaved -> "STATE_UNSAVED"

type patchbay_state_load =
  | Patchbay_state_loaded
  | Patchbay_state_absent
  | Patchbay_state_unreadable of string
  | Patchbay_state_malformed of string

type code_source_state = Code_source_waiting | Code_source_unattestable
type code_source_view = {
  code_event_id : string; code_turn_ref : string; code_keeper_name : string;
  code_state : code_source_state; code_reasons : string list;
}

type snapshot_view = {
  groups : group_view list;
  refused_groups : refused_file_view list;
  unresolved_keepers : unresolved_keeper_view list;
  patches : patch_view list;
  refused_patches : refused_file_view list;
  templates : template_view list;
  refused_templates : refused_file_view list;
  available_tools : tool_port_view list;
  available_addons : addon_port_view list;
  refused_addons : refused_file_view list;
  out_jacks : out_jack_view list;
  goal_throughput : goal_throughput_view;
  state_load : patchbay_state_load;
  goal_producer : Patchbay_goal_producer.stopped option;
  code_sources : code_source_view list;
  delivery_state : Patchbay_engine.state option;
  configured_keeper_names : string list;
  ai_cover_available : bool;
}

type group_has_members_view = {
  conflict_group_id : string;
  conflict_members : string list;
}

type lane_cover_generator = {
  is_available : unit -> bool;
  generate :
    base_path:string -> prompt:string -> (string * string, string) result;
}

type generate_cover_success_view = {
  cover_url : string;
  runtime_id : string;
}

type generate_cover_outcome =
  | Generate_cover_ok of generate_cover_success_view
  | Generate_cover_unavailable of string
  | Generate_cover_validation_failure of string

(* The disk step a save or delete could not finish. *)
type storage_step =
  | Make_config_dir
  | Check_config_root
  | Take_patches_lock
  | Read_patch_file
  | Save_step of Patchbay_toml.storage_step
  | Remove_patch_file

(* [detail] is the system error. It names host paths, and Printexc writes a
   path with %S, so no substring rule finds every form of it: only the
   operator reads [detail]. *)
type storage_failure = {
  step : storage_step;
  patch_id : string;
  detail : string;
}

(* [*_storage_failure] is the server's disk: the patches directory, its lock
   or a patch file could not be read or written. [*_validation_failure] is the
   request: the id or the TOML the caller sent. *)
type save_patch_outcome =
  | Save_patch_ok of patch_view
  | Save_patch_validation_failure of string
  | Save_patch_authority_denied of string
  | Save_patch_already_exists of string
  | Save_patch_storage_failure of storage_failure

type delete_patch_outcome =
  | Delete_patch_ok of string
  | Delete_patch_not_found of string
  | Delete_patch_authority_denied of string
  | Delete_patch_validation_failure of string
  | Delete_patch_storage_failure of storage_failure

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

(* ------------------------------------------------------------------------- *)
(* Formatting helpers (matching Patchbay_toml canonical syntax)              *)
(* ------------------------------------------------------------------------- *)

let insert_scope_to_string = function
  | `All_keepers -> "all"
  | `Group gid -> "group:" ^ Patchbay_first_class.slug_to_string gid
  | `Keeper name -> "keeper:" ^ name

let insert_point_to_string = function
  | Patchbay_signal.Before_turn -> "before_turn"
  | Patchbay_signal.Before_transition -> "before_transition"
  | Patchbay_signal.Before_tool { tool_filter = None } -> "before_tool"
  | Patchbay_signal.Before_tool { tool_filter = Some tool } ->
      "before_tool:" ^ tool
  | Patchbay_signal.After_tool { tool_filter = None } -> "after_tool"
  | Patchbay_signal.After_tool { tool_filter = Some tool } ->
      "after_tool:" ^ tool

let addon_tool_ref_to_string (ref_ : Patchbay_signal.addon_tool_ref) =
  Printf.sprintf "%s/%s:%s" ref_.run_id ref_.installation_id ref_.tool_name

let group_read_error_reason = function
  | Keeper_group_config.Io_error _ -> Patchbay_toml.Refused_io_error
  | Keeper_group_config.Invalid_toml _ -> Patchbay_toml.Refused_invalid_toml
  | Keeper_group_config.Invalid_schema _ -> Patchbay_toml.Refused_invalid_schema

(* ------------------------------------------------------------------------- *)
(* Exhaustive Yojson.Safe.t readers (no open Yojson.Safe.Util)               *)
(* ------------------------------------------------------------------------- *)

let json_assoc_opt = function
  | `Assoc fields -> Some fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let json_string_opt = function
  | `String s -> Some s
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
      None

let json_bool_opt = function
  | `Bool b -> Some b
  | `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ ->
      None

let json_list_opt = function
  | `List items -> Some items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      None

let json_field key fields = List.assoc_opt key fields

(* ------------------------------------------------------------------------- *)
(* Config root, file loading, and engine state readers                       *)
(* ------------------------------------------------------------------------- *)

let config_root_of (config : Workspace_utils.config) =
  (Config_dir_resolver.resolve_for_base_path ~base_path:config.base_path)
    .config_root
    .path

let is_enoent_path path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) -> code = Unix.ENOENT
  | (_ : Unix.stats) -> false

let ensure_dir dir =
  match Fs_compat.mkdir_p dir with
  | () -> Ok ()
  | exception Unix.Unix_error (code, _, _) ->
      Error (Printf.sprintf "mkdir %s: %s" dir (Unix.error_message code))
  | exception Sys_error msg -> Error msg

let with_patches_lock ~config_root (f : unit -> 'a) : ('a, string) result =
  let lock_path =
    File_lock_eio.lock_file_path (Patchbay_toml.patches_dir ~config_root)
  in
  match File_lock_eio.with_durable_lock_observed ~lock_path f with
  | File_lock_eio.Lock_not_acquired err ->
      Error (File_lock_eio.durable_lock_error_to_string err)
  | File_lock_eio.Body_completed { value; release_error } ->
      (match release_error with
      | None -> ()
      | Some err ->
          Log.Keeper.warn
            "graphql_patchbay: patches lock release warning lock=%s: %s"
            lock_path (File_lock_eio.durable_lock_error_to_string err));
      Ok value

type regular_file_read =
  | File_absent
  | File_contents of string
  | File_read_error of string

let read_regular_file path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then File_absent
      else
        File_read_error
          (Printf.sprintf "stat %s: %s" path (Unix.error_message code))
  | st ->
      if st.Unix.st_kind <> Unix.S_REG then
        File_read_error (Printf.sprintf "%s is not a regular file" path)
      else (
        match Fs_compat.load_file path with
        | content -> File_contents content
        | exception Unix.Unix_error (code, _, _) ->
            if code = Unix.ENOENT then File_absent
            else
              File_read_error
                (Printf.sprintf "read %s: %s" path (Unix.error_message code))
        | exception Sys_error msg ->
            if is_enoent_path path then File_absent else File_read_error msg)

let state_file_path ~config_root =
  Filename.concat config_root "patchbay-state.json"

let load_engine_state ~config_root :
    Patchbay_engine.state * patchbay_state_load =
  let path = state_file_path ~config_root in
  match read_regular_file path with
  | File_absent -> (Patchbay_engine.empty_state, Patchbay_state_absent)
  | File_read_error detail ->
      (Patchbay_engine.empty_state, Patchbay_state_unreadable detail)
  | File_contents content -> (
      match
        Safe_ops.parse_json_safe ~context:"patchbay-state.json" content
      with
      (* Parser and decoder errors may quote stored receiver data. Only
         disclose the two numeric versions needed to plan an upgrade. *)
      | Error _ ->
          (Patchbay_engine.empty_state,
           Patchbay_state_malformed "patchbay-state.json is not valid JSON")
      | Ok json -> (
          match Patchbay_engine.state_of_yojson json with
          | Ok state -> (state, Patchbay_state_loaded)
          | Error _ ->
              let expected = Patchbay_engine.state_version in
              let detail =
                match Json_util.assoc_member_opt "version" json with
                | Some (`Int version) when version <> expected ->
                    Printf.sprintf "unsupported patchbay state version %d (this build reads %d)"
                      version expected
                | _ -> "patchbay-state.json does not match the Patchbay state schema"
              in
              (Patchbay_engine.empty_state, Patchbay_state_malformed detail)))


type state_index = {
  joins_by_utility : (string * string list) list PairMap.t;
  subjects_by_cable : string list PairMap.t;
  total_digest_count : int;
}

let index_engine_state (state : Patchbay_engine.state) : state_index =
  let empty =
    {
      joins_by_utility = PairMap.empty;
      subjects_by_cable = PairMap.empty;
      total_digest_count = 0;
    }
  in
  match json_assoc_opt (Patchbay_engine.state_to_yojson state) with
  | None -> empty
  | Some top ->
      let joins_by_utility =
        Patchbay_engine.active_joins state
        |> List.fold_left (fun acc (patch_id, utility_id, subject, slots) ->
            PairMap.update (patch_id, utility_id)
              (function None -> Some [subject, slots]
               | Some rows -> Some ((subject, slots) :: rows)) acc)
          PairMap.empty
        |> PairMap.map (List.sort (fun (a, _) (b, _) -> String.compare a b))
      in
      let digest_items =
        match
          Option.bind (json_field "sample_hold_digests" top) json_list_opt
        with
        | Some items -> items
        | None -> []
      in
      let subjects_by_cable, total_digest_count =
        List.fold_left
          (fun (acc, count) item ->
            match json_assoc_opt item with
            | None -> (acc, count)
            | Some fields -> (
                match
                  ( Option.bind (json_field "patch_id" fields) json_string_opt
                  , Option.bind (json_field "cable_id" fields) json_string_opt
                  , Option.bind (json_field "subject_key" fields)
                      json_string_opt )
                with
                | Some patch_id, Some cable_id, Some subject_key ->
                    let next =
                      PairMap.update (patch_id, cable_id)
                        (function
                          | None -> Some [ subject_key ]
                          | Some prev -> Some (subject_key :: prev))
                        acc
                    in
                    (next, count + 1)
                | ( Some _, Some _, None
                  | Some _, None, Some _
                  | Some _, None, None
                  | None, Some _, Some _
                  | None, Some _, None
                  | None, None, Some _
                  | None, None, None ) ->
                    (acc, count)))
          (PairMap.empty, 0) digest_items
      in
      let subjects_by_cable =
        PairMap.map (List.sort_uniq String.compare) subjects_by_cable
      in
      { joins_by_utility; subjects_by_cable; total_digest_count }

type patch_read_error =
  | Patch_io_error of string
  | Patch_parse_error of Patchbay_toml.parse_error

let load_patch_one ~config_root ~id :
    (Patchbay_toml.patch_doc option, patch_read_error) result =
  let path = Patchbay_toml.patch_file_path ~config_root ~id in
  match read_regular_file path with
  | File_absent -> Ok None
  | File_read_error msg -> Error (Patch_io_error msg)
  | File_contents content -> (
      match Patchbay_toml.parse_toml ~id content with
      | Ok doc -> Ok (Some doc)
      | Error err -> Error (Patch_parse_error err))

let refused_file_of_patch (r : Patchbay_toml.refused_patch) : refused_file_view
    =
  {
    id_or_file = r.id_or_file;
    reason = r.reason;
    detail = r.detail;
  }

let scan_patches_dir ~config_root :
    Patchbay_toml.patch_doc list * refused_file_view list =
  let scan = Patchbay_toml.scan_dir ~config_root in
  (scan.active_patches, List.map refused_file_of_patch scan.refused_patches)

(* ------------------------------------------------------------------------- *)
(* Projection builders                                                       *)
(* ------------------------------------------------------------------------- *)

let keeper_member_status ~base_path keeper_name : member_status =
  match Keeper_registry.get ~base_path keeper_name with
  | None -> Member_idle
  | Some (entry : Keeper_registry.registry_entry) -> (
      match
        (entry.current_turn_observation, Atomic.get entry.current_turn_switch)
      with
      | Some _, _ | _, Some _ -> Member_busy
      | None, None ->
          if Atomic.get entry.waiting_for_inference then Member_busy
          else Member_idle)

let project_inbox_item (item : Patchbay_engine.group_inbox_item) :
    inbox_item_view =
  {
    item_id = item.item_id;
    event_id = item.envelope.event_id;
    source = Patchbay_first_class.module_addr_to_string item.envelope.source;
    subject_key = item.envelope.subject_key;
    fact = Patchbay_signal.trigger_fact_to_string item.envelope.fact;
    wake = wake_mode_of item.wake;
    exclude_actor = item.exclude_actor;
    cable_id = item.cable_id;
    inbox_patch_id = item.patch_id;
  }

(* An offered jack is one a saved cable may name: each is built and checked by
   the grammar the save path uses, so a module or port that grammar refuses is
   not offered. [rings] is [Patchbay_jack_rings.can_ring] applied to the
   place the jack is in, the answer a cable from the same jack gives there.
   [utilities] are the utilities of the patch the jack is in, [[]] for a jack
   outside a patch. *)
let offered_out_jack_view ~utilities ~rings owner port =
  let jack_val = { Patchbay_first_class.owner; port } in
  match Patchbay_first_class.validate_out_jack ~utilities jack_val with
  | Ok () ->
      Some
        {
          jack = jack_val;
          produced = rings jack_val;
        }
  | Error _ -> None

(* How a jack outside any patch rings, for the add-ons in [installed]. *)
let rings_outside_patch ~installed =
  Patchbay_jack_rings.can_ring ~installed Patchbay_jack_rings.Outside_patch

let static_out_ports =
  [
    Patchbay_first_class.Out_turn_closed;
    Patchbay_first_class.Out_task_submitted;
    Patchbay_first_class.Out_task_created;
    Patchbay_first_class.Out_task_claimed;
    Patchbay_first_class.Out_task_started;
    Patchbay_first_class.Out_task_done;
    Patchbay_first_class.Out_task_cancelled;
    Patchbay_first_class.Out_verdict_approved;
    Patchbay_first_class.Out_verdict_rejected;

    Patchbay_first_class.Out_group_all_idle;
    Patchbay_first_class.Out_stalled;
    Patchbay_first_class.Out_goal_phase_changed;
    Patchbay_first_class.Out_goal_executing;
    Patchbay_first_class.Out_goal_verifying;
    Patchbay_first_class.Out_goal_awaiting_confirmation;
    Patchbay_first_class.Out_goal_completed;
    Patchbay_first_class.Out_goal_blocked;
    Patchbay_first_class.Out_goal_paused;
    Patchbay_first_class.Out_goal_dropped;
    Patchbay_first_class.Out_goal_criterion_reviewed;
    Patchbay_first_class.Out_fusion_settled;
    Patchbay_first_class.Out_fusion_degraded;
    Patchbay_first_class.Out_board_post_published;
    Patchbay_first_class.Out_board_comment_published;
    Patchbay_first_class.Out_board_upvoted;





    Patchbay_first_class.Out_tool_called;
    Patchbay_first_class.Out_tool_succeeded;
    Patchbay_first_class.Out_tool_failed;

    Patchbay_first_class.Out_utility_fire;
    Patchbay_first_class.Out_all;
  ]

let offered_out_jacks_of_owner ~rings owner =
  List.filter_map
    (offered_out_jack_view ~utilities:[] ~rings owner)
    static_out_ports

let project_group ~base_path ~state ~member_names
    (group : Keeper_group_config.t) : group_view =
  let members =
    member_names
    |> List.sort_uniq String.compare
    |> List.map (fun name ->
           {
             member_name = name;
             member_status = keeper_member_status ~base_path name;
           })
  in
  let inbox_items =
    Patchbay_engine.group_inbox state ~group_id:group.id
    |> List.map project_inbox_item
  in
  {
    group_id = Patchbay_first_class.slug_to_string group.id;
    group_name = group.name;
    group_description = group.description;
    group_instructions = group.instructions;
    group_goals = group.goals;
    members;
    inbox_depth = List.length inbox_items;
    inbox_items;
    group_out_jacks =
      (* A group's ports name no add-on, so no installation decides them. *)
      offered_out_jacks_of_owner
        ~rings:(rings_outside_patch ~installed:[])
        (Patchbay_first_class.Mod_group group.id);
  }

let last_digest_for_cable ~state ~(state_index : state_index) ~patch_id
    cable_id =
  match PairMap.find_opt (patch_id, cable_id) state_index.subjects_by_cable with
  | None -> None
  | Some subjects -> (
      match List.rev subjects with
      | [] -> None
      | subject_key :: _ ->
          Patchbay_engine.last_sample_hold_digest state ~patch_id ~cable_id
            ~subject_key)

(* Where each card of a patch stands and how each cable runs between cards.
   The layout engine places every cable end, so a cable whose end has no card
   is an error and not a cable drawn from nowhere. *)
let project_layout (doc : Patchbay_toml.patch_doc) :
    (rack_layout_view, string) result =
  let cables =
    List.map
      (fun (cable : Patchbay_signal.cable) : Patchbay_bay_layout.cable_edge ->
        { id = cable.id; from_jack = cable.from_jack; to_jack = cable.to_jack })
      doc.cables
  in
  match
    Patchbay_bay_layout.compute ~mounted:doc.mounted ~bays:doc.bays ~cables ()
  with
  | Error err -> Error (Patchbay_bay_layout.layout_error_to_string err)
  | Ok layout ->
      let placement_of addr =
        match
          List.find_opt
            (fun (placed : Patchbay_bay_layout.placed_module) ->
              Patchbay_first_class.equal_module_addr placed.addr addr)
            layout.placements
        with
        | Some placed -> Ok placed
        | None ->
            Error
              (Printf.sprintf "layout placed no card for %s"
                 (Patchbay_first_class.module_addr_to_string addr))
      in
      let stage_bays =
        List.map
          (fun (bay : Patchbay_bay_layout.stage_bay) ->
            let bay_modules =
              layout.placements
              |> List.filter
                   (fun (placed : Patchbay_bay_layout.placed_module) ->
                     Int.equal placed.bay_index bay.bay_index)
              |> List.sort
                   (fun
                     (a : Patchbay_bay_layout.placed_module)
                     (b : Patchbay_bay_layout.placed_module)
                   -> Int.compare a.slot_index b.slot_index)
              |> List.map
                   (fun (placed : Patchbay_bay_layout.placed_module) ->
                     {
                       address =
                         Patchbay_first_class.module_addr_to_string placed.addr;
                       module_kind =
                         Graphql_patchbay_jack_parts.module_kind_of_addr
                           placed.addr;
                       slot_index = placed.slot_index;
                     })
            in
            {
              bay_index = bay.bay_index;
              bay_id = bay.id;
              bay_title = bay.title;
              pinned =
                (match bay.origin with
                | Patchbay_bay_layout.Bay_pinned _ -> true
                | Patchbay_bay_layout.Bay_auto -> false);
              bay_modules;
            })
          layout.bays
      in
      let routed_cable (cable : Patchbay_bay_layout.routed_cable) =
        Result.bind (placement_of cable.from_jack.owner) (fun from_placed ->
            Result.map
              (fun (to_placed : Patchbay_bay_layout.placed_module) ->
                {
                  routed_cable_id = cable.cable_id;
                  geometry =
                    (match cable.geometry with
                    | Patchbay_bay_layout.Forward_span _ -> Geometry_forward
                    | Patchbay_bay_layout.Intra_bay_vertical _ ->
                        Geometry_intra_bay
                    | Patchbay_bay_layout.Feedback_return _ -> Geometry_feedback);
                  from_bay = from_placed.bay_index;
                  from_slot = from_placed.slot_index;
                  to_bay = to_placed.bay_index;
                  to_slot = to_placed.slot_index;
                })
              (placement_of cable.to_jack.target))
      in
      let rec route acc = function
        | [] -> Ok (List.rev acc)
        | cable :: rest ->
            Result.bind (routed_cable cable) (fun view ->
                route (view :: acc) rest)
      in
      Result.map
        (fun routed_cables -> { stage_bays; routed_cables })
        (route [] layout.cables)

let project_patch ~installed ~all_patches ~state ~(state_index : state_index)
    (doc : Patchbay_toml.patch_doc) : patch_view =
  (* What the cable grammar checks a utility jack against: each utility of
     this patch with its slots or branch names. *)
  let utility_pairs =
    List.map
      (fun (utility_slug, spec) ->
        (utility_slug, Patchbay_signal.utility_kind_of_spec spec))
      doc.utilities
  in
  (* One walk of this patch's cables answers every jack in it. An add-on
     action also completes when another running patch asks for it. *)
  let rings =
    Patchbay_jack_rings.can_ring ~installed
      (Patchbay_jack_rings.In_patch { patch = doc; others = all_patches })
  in
  let utility_out_jacks utility_slug ports =
    List.filter_map
      (offered_out_jack_view ~utilities:utility_pairs ~rings
         (Patchbay_first_class.Mod_utility utility_slug))
      ports
  in
  let utilities =
    List.map
      (fun (utility_slug, spec) ->
        let utility_id = Patchbay_first_class.slug_to_string utility_slug in
        let out_jacks =
          utility_out_jacks utility_slug
            (Patchbay_signal.utility_out_ports spec)
        in
        match spec with
        | `Fusion_seat seat ->
            let utility_kind, fusion_member = match seat.role with
              | Fusion_input -> Utility_fusion_input, None
              | Fusion_panel id -> Utility_fusion_panel, Some id
              | Fusion_first_judge id -> Utility_fusion_judge, Some id
              | Fusion_final_judge -> Utility_fusion_final, None
              | Fusion_output -> Utility_fusion_output, None in
            { utility_id; utility_kind;
              fusion_preset=Some (Patchbay_first_class.slug_to_string seat.preset); fusion_member;
              slots=[];utility_gate=None;branches=[];join_progress=[];utility_out_jacks=out_jacks }
        | `Join slots ->
            let progress_entries =
              match
                PairMap.find_opt (doc.id, utility_id)
                  state_index.joins_by_utility
              with
              | None -> []
              | Some rows ->
                  List.map
                    (fun (subject_key, arrived_slots) ->
                      let arrived_slots =
                        List.filter (fun slot -> List.exists (String.equal slot) slots) arrived_slots
                      in
                      {
                        join_subject_key = subject_key;
                        arrived = List.length arrived_slots;
                        total = List.length slots;
                        arrived_slots;
                      })
                    rows
            in
            {
              utility_id;
              utility_kind = Utility_join;
              fusion_preset = None; fusion_member = None;
              slots;
              utility_gate = None;
              branches = [];
              join_progress = progress_entries;
              utility_out_jacks = out_jacks;
            }
        | `Gate cond ->
            {
              utility_id;
              utility_kind = Utility_gate;
              fusion_preset = None; fusion_member = None;
              slots = [];
              utility_gate = Some (Patchbay_toml.gate_to_string cond);
              branches = [];
              join_progress = [];
              utility_out_jacks = out_jacks;
            }
        | `Switch branch_specs ->
            let branches =
              List.map
                (fun (branch, filter) ->
                  {
                    branch;
                    branch_filter = Patchbay_toml.filter_to_string filter;
                  })
                branch_specs
            in
            {
              utility_id;
              utility_kind = Utility_switch;
              fusion_preset = None; fusion_member = None;
              slots = [];
              utility_gate = None;
              branches;
              join_progress = [];
              utility_out_jacks = out_jacks;
            })
      doc.utilities
  in
  let cables =
    List.map
      (fun (cable : Patchbay_signal.cable) ->
        let last_digest, last_subject_key, last_fired_at =
          match
            Patchbay_engine.cable_activity_on_wiring state ~patch_id:doc.id
              ~cable
          with
          | Patchbay_engine.Activity_on_wiring { subject_key; digest; fired_at } ->
              (Some digest, Some subject_key, fired_at)
          (* The id was rewired: the Sample & Hold digest below was also
             written over the earlier jack pair. *)
          | Patchbay_engine.Activity_on_other_wiring -> (None, None, None)
          | Patchbay_engine.Activity_unrecorded ->
              ( last_digest_for_cable ~state ~state_index ~patch_id:doc.id
                  cable.id
              , None
              , None )
        in
        {
          cable_view_id = cable.id;
          from_jack = cable.from_jack;
          from_jack_produced = rings cable.from_jack;
          to_jack = cable.to_jack;
          cable_wake = wake_mode_of cable.wake;
          when_filter = Patchbay_toml.filter_to_string cable.filter;
          cable_exclude_actor = cable.exclude_actor;
          cable_gate = Option.map Patchbay_toml.gate_to_string cable.gate;
          last_digest;
          last_subject_key;
          last_fired_at;
        })
      doc.cables
  in
  let inserts =
    List.map
      (fun (ins : Patchbay_signal.insert_binding) ->
        {
          insert_id = ins.id;
          target_scope = insert_scope_to_string ins.target_scope;
          point = insert_point_to_string ins.point;
          handler_addon = Option.map addon_tool_ref_to_string ins.handler_addon;
          insert_gate = Option.map Patchbay_toml.gate_to_string ins.gate;
        })
      doc.inserts
  in
  {
    patch_id = doc.id;
    patch_name = doc.name;
    patch_description = doc.description;
    patch_enabled = doc.enabled;
    operator_authority = doc.operator_authority;
    toml = Patchbay_toml.to_toml_string doc;
    utilities;
    cables;
    inserts;
    archetype = Option.map lane_archetype_of doc.archetype;
    cover = doc.cover;
    mounted =
      List.map Patchbay_first_class.module_addr_to_string doc.mounted;
    bays =
      List.map
        (fun (bay : Patchbay_bay_layout.bay_pin) ->
          {
            pin_id = Patchbay_first_class.slug_to_string bay.id;
            pin_title = bay.title;
            pin_modules =
              List.map Patchbay_first_class.module_addr_to_string bay.modules;
          })
        doc.bays;
    layout = project_layout doc;
  }

(* A template is projected like a patch over an empty engine state, so its
   cables have no last fire and its joins no progress: pass history belongs to
   the engine state of a saved patch (RFC §7.9). *)
let project_template (doc : Patchbay_toml.patch_doc) : template_view =
  let state = Patchbay_engine.empty_state in
  {
    template_id = doc.id;
    template_patch =
      (* Templates are projected at module init, before any workspace is
         read, so no add-on is installed for them. A template seat names a
         role, not an installation. *)
      project_patch ~installed:[] ~all_patches:[ doc ] ~state
        ~state_index:(index_engine_state state) doc;
  }

(* The templates this binary ships, projected once at module init from the
   constant embedded tree, so concurrent OCaml 5 domains never race
   [Stdlib.Lazy.force]. Their refusals name embedded files, not host paths, so
   they need no sanitizing. *)
let shipped_template_views, shipped_template_refusals =
  let shipped = Patchbay_templates.shipped () in
  ( List.map project_template shipped.templates,
    List.map
      (fun refusal ->
        refused_file_of_patch (Patchbay_templates.to_refused_patch refusal))
      shipped.refused )

let category_of_module_tag = function
  | Tool_dispatch.Mod_plan -> Toolcat_plan
  | Tool_dispatch.Mod_operator -> Toolcat_operator
  | Tool_dispatch.Mod_local_runtime -> Toolcat_runtime
  | Tool_dispatch.Mod_run -> Toolcat_run
  | Tool_dispatch.Mod_agent -> Toolcat_agent
  | Tool_dispatch.Mod_task -> Toolcat_task
  | Tool_dispatch.Mod_state -> Toolcat_state
  | Tool_dispatch.Mod_control -> Toolcat_control
  | Tool_dispatch.Mod_agent_timeline -> Toolcat_timeline
  | Tool_dispatch.Mod_schedule -> Toolcat_schedule
  | Tool_dispatch.Mod_code_query -> Toolcat_code
  | Tool_dispatch.Mod_misc -> Toolcat_misc
  | Tool_dispatch.Mod_wiki -> Toolcat_wiki
  | Tool_dispatch.Mod_external -> Toolcat_external
  | Tool_dispatch.Mod_inline -> Toolcat_inline
  | Tool_dispatch.Mod_keeper_task -> Toolcat_keeper_task

let category_of_tool_name name =
  if Option.is_some (Tool_name.Task_name.of_string name) then Toolcat_task
  else if Option.is_some (Tool_name.Goal_name.of_string name) then Toolcat_goal
  else if Option.is_some (Tool_name.Board_name.of_string name) then Toolcat_board
  else if Option.is_some (Tool_name.Operator_name.of_string name) then
    Toolcat_operator
  else
    match Tool_dispatch.lookup_tag name with
    | Some tag -> category_of_module_tag tag
    | None -> (
        match Tool_catalog.keeper_column name with
        | Some _ -> Toolcat_keeper
        | None -> if Tool_catalog.is_public_mcp name then Toolcat_mcp else Toolcat_tool)

let offered_in_jack target port =
  let jack = { Patchbay_first_class.target; port } in
  match Patchbay_first_class.validate_in_jack jack with
  | Ok () -> Some (Patchbay_first_class.in_jack_to_string jack)
  | Error _ -> None

let load_available_tools ~rings ~addon_names : tool_port_view list =
  let names =
    List.fold_left
      (fun acc name ->
        if String.equal (String.trim name) "" then acc
        else StringSet.add name acc)
      StringSet.empty
      (Config.all_tool_names () @ Tool_dispatch.all_registered_names () @ addon_names)
    |> StringSet.elements
  in
  List.filter_map
    (fun tool_name ->
      let owner = Patchbay_first_class.Mod_tool tool_name in
      match
        List.filter_map (offered_out_jack_view ~utilities:[] ~rings owner)
          [
            Patchbay_first_class.Out_tool_called;
            Patchbay_first_class.Out_tool_succeeded;
            Patchbay_first_class.Out_tool_failed;
            Patchbay_first_class.Out_all;
          ]
      with
      | [] -> None
      | tool_out_jacks ->
          let tool_out_ports =
            List.map
              (fun (v : out_jack_view) ->
                Patchbay_first_class.out_jack_to_string v.jack)
              tool_out_jacks
          in
          Some
            {
              tool_name;
              category = category_of_tool_name tool_name;
              tool_out_ports;
              tool_out_jacks;
            })
    names

(* The declaration directory as the runtime reads it. A load with an
   [Unreadable] issue is incomplete ([Lane_addon_config.load]): an add-on it
   lacks may still be installed, so the snapshot names the issues
   ({!refused_addons}) instead of folding them into "not installed". *)
let load_addon_config ~base_path ~config_root =
  let packages = Config_dir_resolver.packages_dir ~base_path in
  let directory = Lane_addon_config.directory ~config_root in
  Lane_addon_config.load ~packages ~workspace:base_path ~directory

(* A package's names as a jack names them: blank ones dropped, each once,
   sorted. *)
let jack_names names =
  names
  |> List.filter (fun name -> not (String.equal (String.trim name) ""))
  |> List.sort_uniq String.compare

let is_dynamic_webhook_package (decl : Lane_addon_config.declaration) =
  Lane_webhook_config.is_dynamic_port_package decl.package.id

(* The outputs whose commits the runtime announces: the package's outputs,
   not its exact outputs ([Lane_addon_runtime] [notify_observation_committed]).
   For the dedicated [webhook] package, declared inbound webhook ports become
   first-class Patchbay output jacks. *)
let announced_outputs (decl : Lane_addon_config.declaration) =
  let webhook_outputs = Lane_webhook_config.inbound_output_ids decl.webhooks in
  if is_dynamic_webhook_package decl then jack_names webhook_outputs
  else jack_names (List.map fst decl.package.outputs @ webhook_outputs)

let declared_outputs (decl : Lane_addon_config.declaration) =
  jack_names
    (announced_outputs decl
    @ List.map
        (fun (eo : Lane_addon_types.exact_output) -> eo.name)
        decl.package.exact_outputs)

let declared_actions (decl : Lane_addon_config.declaration) =
  let webhook_actions = Lane_webhook_config.outbound_action_ids decl.webhooks in
  if is_dynamic_webhook_package decl then jack_names webhook_actions
  else
    jack_names (Option.to_list decl.package.action_tool @ decl.package.exported_tools @ webhook_actions)

(* The declarations the reader's access lets it read, narrowed once for a
   request. The add-ons the reader is told about and the ones that ring for
   it come from the same value. *)
type visible_declarations =
  | Visible of Lane_addon_config.declaration list

let visible_declarations ~(access : Lane_addon_sources.access) declarations =
  Visible (Lane_addon_runtime.filter_visible_declarations ~access declarations)

let visible_addon_tools (Visible declarations) =
  List.concat_map
    (fun (decl : Lane_addon_config.declaration) ->
      if decl.enabled then decl.package.exported_tools else [])
    declarations

(* The add-ons the server runs that the reader may see: an enabled visible
   declaration. A disabled one has no worker and refuses its actions, so its
   jacks do not ring. Narrowing to the reader keeps a draft from asking
   whether an add-on it cannot see is installed. [outputs] are its
   [announced_outputs]. A package action tool accepts actions directly. A
   plugin without that tool (or the dedicated [webhook] package) hands its
   declared webhook ports to the host. *)
let installed_addons (Visible declarations) :
    Patchbay_jack_rings.installed_addon list =
  declarations
  |> List.filter_map (fun (decl : Lane_addon_config.declaration) ->
         if decl.enabled then
           Some
             {
               Patchbay_jack_rings.run_id = decl.run_id;
               installation_id = decl.id;
               outputs = announced_outputs decl;
               actions =
                 if is_dynamic_webhook_package decl then
                   Patchbay_jack_rings.Webhook_actions
                     (Lane_webhook_config.outbound_action_ids decl.webhooks)
                 else
                   (match decl.package.action_tool with
                    | Some _ -> Patchbay_jack_rings.Package_actions
                    | None ->
                        Webhook_actions
                          (Lane_webhook_config.outbound_action_ids decl.webhooks));
             }
         else None)

(* Each call reads the declaration directory again: a mutation answers from
   the declarations as they are when it runs. *)
let installed_addons_of_config ~access (config : Workspace_utils.config) =
  installed_addons
    (visible_declarations ~access
       (load_addon_config ~base_path:config.base_path
          ~config_root:(config_root_of config))
         .declarations)

let addon_port_views ~rings (Visible declarations) : addon_port_view list =
  declarations
  |> List.map (fun (decl : Lane_addon_config.declaration) ->
         let outputs = declared_outputs decl in
         let actions = declared_actions decl in
         let owner =
           Patchbay_first_class.Mod_addon
             { run_id = decl.run_id; installation_id = decl.id }
         in
         let input_actions =
           if is_dynamic_webhook_package decl then actions
           else
             match decl.package.action_tool with
             | Some _ -> actions
             | None -> jack_names (Lane_webhook_config.outbound_action_ids decl.webhooks)
         in
         let refresh_port =
           if is_dynamic_webhook_package decl then []
           else [ Patchbay_first_class.In_addon_refresh ]
         in
         let addon_in_ports =
           List.filter_map (offered_in_jack owner)
             (refresh_port
             @ List.map
                 (fun action_id -> Patchbay_first_class.In_addon_act action_id)
                 input_actions)
         in
         let addon_out_jacks =
           List.filter_map
             (offered_out_jack_view ~utilities:[] ~rings owner)
             (List.map
                (fun output_id -> Patchbay_first_class.Out_addon_output output_id)
                outputs
             @ List.map
                 (fun action_id ->
                   Patchbay_first_class.Out_addon_action_completed action_id)
                 actions
             @ [ Patchbay_first_class.Out_all ])
         in
         let addon_out_ports =
           List.map
             (fun (v : out_jack_view) ->
               Patchbay_first_class.out_jack_to_string v.jack)
             addon_out_jacks
         in
         {
           run_id = decl.run_id;
           installation_id = decl.id;
           addon_enabled = decl.enabled;
           addon_title = decl.package.title;
           addon_description = decl.package.presentation.description;
           outputs;
           actions;
           input_actions;
           addon_in_ports;
           addon_out_ports;
           addon_out_jacks;
         })
  |> List.sort (fun (a : addon_port_view) (b : addon_port_view) ->
         let cmp = String.compare a.run_id b.run_id in
         if cmp <> 0 then cmp
         else String.compare a.installation_id b.installation_id)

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

let collect_filter_goal_ids acc = function
  | Patchbay_signal.Filter_any
  | Patchbay_signal.Filter_verdict _
  | Patchbay_signal.Filter_tool_name _
  | Patchbay_signal.Filter_has_ref _ ->
      acc
  | Patchbay_signal.Filter_goal_id goal_id -> StringSet.add goal_id acc

let add_group_addr ~valid_group_ids acc = function
  | Patchbay_first_class.Mod_group gid ->
      let id_str = Patchbay_first_class.slug_to_string gid in
      if StringSet.mem id_str valid_group_ids then StringSet.add id_str acc
      else acc
  | Patchbay_first_class.Mod_keeper _
  | Patchbay_first_class.Mod_goal _
  | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_fusion _
  | Patchbay_first_class.Mod_board _
  | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _
  | Patchbay_first_class.Mod_tool _
  | Patchbay_first_class.Mod_utility _ ->
      acc

let is_operator_access = function
  | Lane_addon_sources.Operator_configuration -> true
  | Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated -> false

let operator_fusion_policy ~base_path access =
  if is_operator_access access then Fusion_config_loader.load ~base_path
  else Ok Fusion_config.disabled

let fusion_profiles = function
  | Ok (policy : Fusion_policy.t) when policy.enabled ->
      policy.presets |> List.filter_map (fun p ->
        Result.to_option (Patchbay_fusion_wiring.profile_address (Fusion_policy.Validated_preset.preset p).name))
  | Ok _ | Error _ -> []

let replace_substring ~needle ~replacement text =
  let nlen = String.length needle in
  let tlen = String.length text in
  if nlen = 0 || tlen < nlen then text
  else
    let buf = Buffer.create tlen in
    let rec loop i =
      if i > tlen - nlen then
        Buffer.add_substring buf text i (tlen - i)
      else if String.equal (String.sub text i nlen) needle then (
        Buffer.add_string buf replacement;
        loop (i + nlen))
      else (
        Buffer.add_char buf text.[i];
        loop (i + 1))
    in
    loop 0;
    Buffer.contents buf

let sanitize_host_paths ~base_path ~config_root ~access text =
  if is_operator_access access then text
  else
    let real_of p = try [ Unix.realpath p ] with Unix.Unix_error _ -> [] in
    let roots =
      List.map (fun p -> (p, "<config_root>")) (config_root :: real_of config_root)
      @ List.map (fun p -> (p, "<workspace>")) (base_path :: real_of base_path)
      |> List.filter (fun (p, _) -> String.length p > 0)
      |> List.sort (fun (a, _) (b, _) ->
             Int.compare (String.length b) (String.length a))
    in
    List.fold_left
      (fun acc (needle, replacement) ->
        replace_substring ~needle ~replacement acc)
      text roots

let storage_step_to_string = function
  | Make_config_dir -> "could not create its configuration directory"
  | Check_config_root -> "could not read its configuration directory"
  | Take_patches_lock -> "could not lock the patches directory"
  | Read_patch_file -> "could not read the stored patch file"
  | Save_step Patchbay_toml.Read_patches_dir ->
      "could not read the patches directory"
  | Save_step Patchbay_toml.Make_patches_dir ->
      "could not create the patches directory"
  | Save_step Patchbay_toml.Write_patch_file -> "could not write the patch file"
  | Remove_patch_file -> "could not remove the patch file"

(* A Keeper's refusal over a stored patch that does not parse. The parse
   error quotes the file's values (a cover path, an address), which can name
   host paths, so the sentence holds only the patch id. The operator is not
   refused here and reads the parse error from Query.patchbay. *)
let unparsable_stored_patch_reason ~id ~action =
  Printf.sprintf
    "stored patch '%s' does not parse, so only the Operator may %s it" id
    action

(* The answer a writer reads. A writer who is not the operator reads a
   sentence built from the step and the patch id only. The detail goes to
   the operator and to the server log once. *)
let storage_failure_reason ~mutation ~(caller : Patchbay_toml.caller)
    ~(outcome : [ `Saved | `Deleted ]) (failure : storage_failure) =
  Log.Keeper.warn "graphql_patchbay: %s storage failure patch=%s step=%s: %s"
    mutation failure.patch_id
    (storage_step_to_string failure.step)
    failure.detail;
  let sentence =
    Printf.sprintf "the server %s, so patch '%s' was not %s"
      (storage_step_to_string failure.step)
      failure.patch_id
      (match outcome with `Saved -> "saved" | `Deleted -> "deleted")
  in
  match caller with
  | Patchbay_toml.Operator -> sentence ^ ": " ^ failure.detail
  | Patchbay_toml.Keeper _ -> sentence

let sanitize_refused ~base_path ~config_root ~access ~dir_label
    (item : refused_file_view) : refused_file_view =
  if is_operator_access access then item
  else
    let id_or_file =
      match item.reason with
      | Patchbay_toml.Refused_dir_error -> dir_label
      | Refused_invalid_filename
      | Refused_io_error
      | Refused_invalid_toml
      | Refused_invalid_schema
      | Refused_invalid_graph
      | Refused_duplicate_id ->
        sanitize_host_paths ~base_path ~config_root ~access item.id_or_file
    in
    {
      item with
      id_or_file;
      detail = sanitize_host_paths ~base_path ~config_root ~access item.detail;
    }

(* A load issue as a refused file. A reconciliation notice is not one: the
   load never makes it, and it names no file the load refused. *)
let addon_issue_reason :
    Lane_addon_config.issue_kind -> Patchbay_toml.refused_reason option =
  function
  | Lane_addon_config.Unreadable -> Some Patchbay_toml.Refused_io_error
  | Lane_addon_config.Invalid_declaration ->
      Some Patchbay_toml.Refused_invalid_schema
  | Lane_addon_config.Duplicate_id -> Some Patchbay_toml.Refused_duplicate_id
  | Lane_addon_config.Reconciliation_notice -> None

(* What the declaration load refused or could not read. The operator reads
   every issue. Another reader is not told about an invalid or duplicate
   file: which add-on it would have been cannot be checked against what the
   reader may see. It reads the read failures, the issues that leave the
   load incomplete and so change what [produced] means for every reader.
   Paths are sanitized as for the other refused files. *)
let refused_addons ~access (load : Lane_addon_config.snapshot) =
  load.issues
  |> List.filter (fun (issue : Lane_addon_config.issue) ->
         is_operator_access access
         ||
         match issue.kind with
         | Lane_addon_config.Unreadable -> true
         | Lane_addon_config.Invalid_declaration
         | Lane_addon_config.Duplicate_id
         | Lane_addon_config.Reconciliation_notice ->
             false)
  |> List.filter_map (fun (issue : Lane_addon_config.issue) ->
         Option.map
           (fun reason ->
             {
               id_or_file = Option.value issue.id ~default:issue.source_path;
               reason;
               detail = issue.message;
             })
           (addon_issue_reason issue.kind))

(* ------------------------------------------------------------------------- *)
(* Credit-aware live AI lane cover generator                                 *)
(* ------------------------------------------------------------------------- *)

let default_has_image_generator () =
  try Runtime_agent.image_generator_candidates () <> [] with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | _ -> false

let parse_cover_execution_outcome (exec : Keeper_tool_execution.t) :
    (string * string, string) result =
  let ( let* ) = Result.bind in
  match exec.disposition with
  | Tool_result.Completed _ ->
      let* json =
        Safe_ops.parse_json_safe ~context:"keeper_generate_image"
          exec.raw_output
      in
      let* fields =
        match json_assoc_opt json with
        | Some f -> Ok f
        | None -> Error "image generator returned non-object payload"
      in
      let* () =
        match Option.bind (json_field "ok" fields) json_bool_opt with
        | Some true -> Ok ()
        | Some false | None ->
            let detail =
              match Option.bind (json_field "detail" fields) json_string_opt with
              | Some s when not (String.equal (String.trim s) "") -> s
              | Some _ | None -> (
                  match
                    Option.bind (json_field "error" fields) json_string_opt
                  with
                  | Some s when not (String.equal (String.trim s) "") -> s
                  | Some _ | None -> "image_generation_failed")
            in
            Error detail
      in
      let* raw_att_id =
        match
          Option.bind (json_field "attachment_id" fields) json_string_opt
        with
        | Some s -> Ok s
        | None -> Error "image generator payload missing attachment_id"
      in
      (* Attachment_store.parse_id strips the "att_" prefix and returns the
         validated bare 64-hex sha256, whereas url_of_id expects the full
         "att_<64hex>" attachment id (see keeper_generate_image.ml:861). *)
      let* _sha256 = Attachment_store.parse_id raw_att_id in
      let cover_url = Attachment_store.url_of_id raw_att_id in
      let* () =
        if String.starts_with ~prefix:"/api/v1/attachments/att_" cover_url then
          Ok ()
        else Error "invalid generated attachment url"
      in
      let runtime_id =
        match Option.bind (json_field "runtime_id" fields) json_string_opt with
        | Some s when not (String.equal (String.trim s) "") -> s
        | Some _ | None -> "unknown"
      in
      Ok (cover_url, runtime_id)
  | Tool_result.Failed _ ->
      let detail =
        match
          Safe_ops.parse_json_safe ~context:"keeper_generate_image"
            exec.raw_output
        with
        | Ok (`Assoc fields) -> (
            match Option.bind (json_field "error" fields) json_string_opt with
            | Some code when not (String.equal (String.trim code) "") -> (
                match
                  Option.bind (json_field "detail" fields) json_string_opt
                with
                | Some msg when not (String.equal (String.trim msg) "") ->
                    code ^ ": " ^ msg
                | Some _ | None -> code)
            | Some _ | None -> exec.raw_output)
        | Ok
            ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
            | `List _ )
        | Error _ ->
            exec.raw_output
      in
      let trimmed = String.trim detail in
      Error
        (if String.equal trimmed "" then "image_generation_failed" else trimmed)
  | Tool_result.Deferred _ -> Error "image_generation_deferred"

let default_generate_lane_cover ~base_path ~prompt :
    (string * string, string) result =
  match (Eio_context.get_net_opt (), Eio_context.get_clock_opt ()) with
  | None, _ | _, None -> Error "no_image_generator_available"
  | Some net, Some clock -> (
      if not (default_has_image_generator ()) then
        Error "no_image_generator_available"
      else
        match Eio_guard.execution_context () with
        | Eio_guard.Non_eio -> Error "no_image_generator_available"
        | Eio_guard.Eio_fiber -> (
            try
              let exec =
                Eio.Switch.run @@ fun sw ->
                Keeper_generate_image.handle_with_outcome_for_owner ~base_path
                  ~sw ~clock ~net ~owner_name:"patchbay-cover"
                  ~args:
                    (`Assoc
                      [ ("prompt", `String prompt)
                      ; ("aspect_ratio", `String "4:3")
                      ; ("count", `Int 1)
                      ])
                  ()
              in
              parse_cover_execution_outcome exec
            with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn -> Error (Printexc.to_string exn)))

let default_lane_cover_generator : lane_cover_generator =
  {
    is_available = default_has_image_generator;
    generate = default_generate_lane_cover;
  }

let lane_cover_generator_override : lane_cover_generator option Atomic.t =
  Atomic.make None

let active_lane_cover_generator () =
  match Atomic.get lane_cover_generator_override with
  | Some gen -> gen
  | None -> default_lane_cover_generator

let with_lane_cover_generator_for_test (gen : lane_cover_generator) f =
  let prev = Atomic.exchange lane_cover_generator_override (Some gen) in
  Fun.protect
    ~finally:(fun () -> Atomic.set lane_cover_generator_override prev)
    f

let load_snapshot ~(config : Workspace_utils.config)
    ~(access : Lane_addon_sources.access) : snapshot_view =
  let base_path = config.base_path in
  let config_root = config_root_of config in
  let addon_load = load_addon_config ~base_path ~config_root in
  let visible = visible_declarations ~access addon_load.declarations in
  let installed = installed_addons visible in
  let rings = rings_outside_patch ~installed in
  let state, state_load = load_engine_state ~config_root in
  let goal_producer = Patchbay_goal_producer.stopped ~config in
  let state_index = index_engine_state state in
  let group_scan = Keeper_group_config.scan_dir ~config_root in
  let group_table = Hashtbl.create (max 4 (List.length group_scan.groups)) in
  let valid_groups, group_errors =
    List.fold_left
      (fun (oks, errs) (gid, res) ->
        Hashtbl.replace group_table gid res;
        match res with
        | Ok group -> (group :: oks, errs)
        | Error err ->
            let refused =
              {
                id_or_file = Patchbay_first_class.slug_to_string gid;
                reason = group_read_error_reason err;
                detail = Keeper_group_config.read_error_to_string err;
              }
            in
            (oks, refused :: errs))
      ([], []) group_scan.groups
  in
  let valid_groups = List.rev valid_groups in
  let refused_groups =
    (match group_scan.dir_error with
    | None -> []
    | Some detail ->
        [
          {
            id_or_file = Keeper_group_config.groups_dir ~config_root;
            reason = Patchbay_toml.Refused_dir_error;
            detail;
          };
        ])
    @ List.map
        (fun (filename, detail) ->
          { id_or_file = filename; reason = Patchbay_toml.Refused_invalid_filename; detail })
        group_scan.invalid_files
    @ List.rev group_errors
  in
  let keeper_snapshot =
    Keeper_types_profile.read_keeper_profile_snapshot ~base_path
  in
  let configured_keepers =
    Keeper_types_profile.snapshot_configured_keeper_names keeper_snapshot
  in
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
        project_group ~base_path ~state ~member_names group)
      valid_groups
  in
  let unresolved_keepers =
    List.sort
      (fun (a : unresolved_keeper_view) (b : unresolved_keeper_view) ->
        String.compare a.keeper_name b.keeper_name)
      unresolved_rev
  in
  let patch_docs, refused_patches = scan_patches_dir ~config_root in
  let patches =
    List.map
      (project_patch ~installed ~all_patches:patch_docs ~state ~state_index)
      patch_docs
  in
  let valid_group_ids =
    List.fold_left
      (fun acc (g : group_view) -> StringSet.add g.group_id acc)
      StringSet.empty groups
  in
  let patched_groups, active_cable_count, patch_goal_ids =
    List.fold_left
      (fun (pg, cables_n, gids) (doc : Patchbay_toml.patch_doc) ->
        if not doc.enabled then (pg, cables_n, gids)
        else
          let gids =
            List.fold_left
              (fun acc (_, spec) ->
                match spec with
                | `Join _ | `Fusion_seat _ -> acc
                | `Gate cond -> collect_gate_goal_ids acc cond
                | `Switch branches ->
                    List.fold_left
                      (fun inner (_, filter) ->
                        collect_filter_goal_ids inner filter)
                      acc branches)
              gids doc.utilities
          in
          let pg, cables_n, gids =
            List.fold_left
              (fun (pg_acc, n_acc, g_acc) (cable : Patchbay_signal.cable) ->
                let pg_acc =
                  add_group_addr ~valid_group_ids pg_acc cable.from_jack.owner
                in
                let pg_acc =
                  add_group_addr ~valid_group_ids pg_acc cable.to_jack.target
                in
                let g_acc = collect_filter_goal_ids g_acc cable.filter in
                let g_acc =
                  match cable.gate with
                  | None -> g_acc
                  | Some cond -> collect_gate_goal_ids g_acc cond
                in
                (pg_acc, n_acc + 1, g_acc))
              (pg, cables_n, gids) doc.cables
          in
          let gids =
            List.fold_left
              (fun acc (ins : Patchbay_signal.insert_binding) ->
                match ins.gate with
                | None -> acc
                | Some cond -> collect_gate_goal_ids acc cond)
              gids doc.inserts
          in
          (pg, cables_n, gids))
      (StringSet.empty, 0, StringSet.empty)
      patch_docs
  in
  let idle_voice_count, busy_voice_count, queued_inbox_count, linked_goal_ids =
    List.fold_left
      (fun (idle_n, busy_n, inbox_n, gids) (g : group_view) ->
        let idle_n, busy_n =
          List.fold_left
            (fun (i, b) (m : group_member_view) ->
              match m.member_status with
              | Member_idle -> (i + 1, b)
              | Member_busy -> (i, b + 1))
            (idle_n, busy_n) g.members
        in
        let gids =
          List.fold_left (fun acc gid -> StringSet.add gid acc) gids g.group_goals
        in
        (idle_n, busy_n, inbox_n + g.inbox_depth, gids))
      (0, 0, 0, patch_goal_ids) groups
  in
  let loaded_goals =
    match Goal_store.list_goals_result config () with
    | Error _ -> []
    | Ok goals -> goals
  in
  let active_goal_count =
    let rollup = Goal_store.compute_rollup loaded_goals in
    rollup.active_count
    + rollup.verifying_count
    + rollup.awaiting_confirmation_count
  in
  let goal_throughput =
    {
      active_goal_count;
      patched_group_count = StringSet.cardinal patched_groups;
      idle_voice_count;
      busy_voice_count;
      queued_inbox_count;
      stalled_digest_count = state_index.total_digest_count;
      active_cable_count;
      linked_goal_ids = StringSet.elements linked_goal_ids;
    }
  in
  let available_tools = load_available_tools ~rings ~addon_names:(visible_addon_tools visible) in
  let available_addons = addon_port_views ~rings visible in
  let fusion_policy = operator_fusion_policy ~base_path access in
  let fusion_templates, fusion_refusals = Patchbay_templates.fusion
      ~reserved:(List.map (fun (template : template_view) -> template.template_id) shipped_template_views)
      fusion_policy in
  let static_owners =
    [
      Patchbay_first_class.Mod_tasks;
      Patchbay_first_class.Mod_goal Patchbay_first_class.All_goals;
      Patchbay_first_class.Mod_verifier;
      Patchbay_first_class.Mod_board Patchbay_first_class.All_boards;


    ]
    @ List.map (fun slug -> Patchbay_first_class.Mod_fusion slug) (fusion_profiles fusion_policy)
    @ List.filter_map
        (fun name ->
          match Patchbay_first_class.parse_module_addr ("keeper:" ^ name) with
          | Ok addr -> Some addr
          | Error _ -> None)
        configured_keepers
    @ List.map
        (fun (g : Keeper_group_config.t) -> Patchbay_first_class.Mod_group g.id)
        valid_groups
    @ List.filter_map
        (fun (g : Goal_store.goal) ->
          match Patchbay_first_class.parse_module_addr ("goal:" ^ g.id) with
          | Ok addr -> Some addr
          | Error _ -> None)
        loaded_goals
  in
  let out_jacks =
    List.concat_map (offered_out_jacks_of_owner ~rings) static_owners
    @ List.concat_map (fun (t : tool_port_view) -> t.tool_out_jacks)
        available_tools
    @ List.concat_map (fun (a : addon_port_view) -> a.addon_out_jacks)
        available_addons
  in
  {
    groups;
    refused_groups =
      List.map
        (sanitize_refused ~base_path ~config_root ~access ~dir_label:"groups")
        refused_groups;
    unresolved_keepers;
    patches;
    refused_patches =
      List.map
        (sanitize_refused ~base_path ~config_root ~access ~dir_label:"patches")
        refused_patches;
    templates = shipped_template_views @ List.map project_template fusion_templates;
    refused_templates = shipped_template_refusals @ List.map refused_file_of_patch fusion_refusals;
    available_tools;
    available_addons;
    refused_addons =
      List.map
        (sanitize_refused ~base_path ~config_root ~access
           ~dir_label:"lane-addons")
        (refused_addons ~access addon_load);
    out_jacks;
    goal_throughput;
    state_load =
      (match state_load with
       | Patchbay_state_loaded | Patchbay_state_absent -> state_load
       | Patchbay_state_unreadable detail ->
           Patchbay_state_unreadable
             (sanitize_host_paths ~base_path ~config_root ~access detail)
       | Patchbay_state_malformed _ -> state_load);
    (* Only the operator may see receiver identities. Enumerate the pending
       deliveries only if selected, from the same read as the state field. *)
    delivery_state =
      (match state_load with
       | Patchbay_state_loaded when is_operator_access access -> Some state
       | Patchbay_state_loaded | Patchbay_state_absent
       | Patchbay_state_unreadable _ | Patchbay_state_malformed _ -> None);
    code_sources =
      (let sanitize = sanitize_host_paths ~base_path ~config_root ~access in
       Patchbay_engine.pending_code_sources state
       |> List.map (fun (row:Patchbay_engine.pending_code_source) ->
         let code_state,reasons = match row.source.status with
           | Patchbay_code_obligation.Waiting_on_source reasons -> Code_source_waiting,reasons
           | Unattestable reasons -> Code_source_unattestable,reasons in
         {code_event_id=row.source_event_id;code_turn_ref=row.source.descriptor.turn_ref;
          code_keeper_name=row.source.descriptor.keeper_name;code_state;
          code_reasons=List.map (function
            | Patchbay_code_obligation.Source_unreadable detail -> sanitize detail
            | Baseline_unattestable detail -> sanitize detail) reasons}));
    goal_producer =
      (let sanitize = sanitize_host_paths ~base_path ~config_root ~access in
       Option.map
         (function
           | Patchbay_goal_producer.Held (held : Patchbay_goal_producer.held)
             ->
               let reason : Patchbay_goal_producer.hold_reason =
                 match held.reason with
                 | Patchbay_goal_producer.Engine_refused_row row ->
                     Patchbay_goal_producer.Engine_refused_row
                       {
                         row with
                         error =
                           { row.error with detail = sanitize row.error.detail };
                       }
                 | Patchbay_goal_producer.Ledger_unreadable detail ->
                     Patchbay_goal_producer.Ledger_unreadable (sanitize detail)
                 | Patchbay_goal_producer.Pass_raised detail ->
                     Patchbay_goal_producer.Pass_raised (sanitize detail)
               in
               Patchbay_goal_producer.Held { held with reason }
           | Patchbay_goal_producer.Unreadable detail ->
               Patchbay_goal_producer.Unreadable (sanitize detail))
         goal_producer);
    configured_keeper_names = configured_keepers;
    ai_cover_available =
      is_operator_access access
      &&
      (try (active_lane_cover_generator ()).is_available () with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | _ -> false);
  }

let sanitize_prompt_fragment raw =
  let buf = Buffer.create (String.length raw) in
  let prev_space = ref true in
  String.iter
    (fun ch ->
      let code = Char.code ch in
      if code < 0x20 || code = 0x7f || ch = '`' || ch = '"' || ch = '\'' then (
        if not !prev_space then begin
          Buffer.add_char buf ' ';
          prev_space := true
        end)
      else if ch = ' ' then (
        if not !prev_space then begin
          Buffer.add_char buf ' ';
          prev_space := true
        end)
      else begin
        Buffer.add_char buf ch;
        prev_space := false
      end)
    raw;
  String.trim (Buffer.contents buf)

let archetype_motif_phrase = function
  | Some Lane_goal -> "concentric target goal campaign"
  | Some Lane_pipeline -> "modular multi-stage pipeline bus"
  | Some Lane_watch -> "precision radar telemetry watch"
  | Some Lane_solo -> "minimal solo craft workbench"
  | None -> "modular architectural workflow composition"

let build_lane_cover_prompt ~title ~archetype ~topic =
  let clean_title = sanitize_prompt_fragment title in
  let motif = archetype_motif_phrase archetype in
  let focus_clause =
    match topic with
    | None -> ""
    | Some t ->
        let clean_topic = sanitize_prompt_fragment t in
        if String.equal clean_topic "" then "" else "; focus: " ^ clean_topic
  in
  Printf.sprintf
    "Minimalist 4:3 isometric architectural product illustration in the style \
     of Dieter Rams, Braun, Teenage Engineering, and Swiss Bauhaus. Matte \
     mineral off-white and charcoal paper ground with soft studio ambient \
     shadow, one restrained vermilion or brass accent, bold silhouette legible \
     at thumbnail size. Subject motif: %s; theme: %s%s. Strictly zero text, no \
     letters, no words, no numbers, no labels, no logos, no watermarks."
    motif clean_title focus_clause

let generate_lane_cover ~(config : Workspace_utils.config) ~title ~archetype
    ~topic : generate_cover_outcome =
  let trimmed_title = String.trim title in
  if String.equal trimmed_title "" then
    Generate_cover_validation_failure "title must not be empty"
  else if String.length trimmed_title > 160 then
    Generate_cover_validation_failure "title must be at most 160 bytes"
  else
    let topic_res =
      match topic with
      | None -> Ok None
      | Some raw ->
          let t = String.trim raw in
          if String.length t > 64 then
            Error "topic must be at most 64 bytes"
          else if String.equal t "" then Ok None
          else Ok (Some t)
    in
    match topic_res with
    | Error msg -> Generate_cover_validation_failure msg
    | Ok valid_topic -> (
        let gen = active_lane_cover_generator () in
        let available =
          try gen.is_available () with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | _ -> false
        in
        if not available then
          Generate_cover_unavailable "no_image_generator_available"
        else
          let prompt =
            build_lane_cover_prompt ~title:trimmed_title ~archetype
              ~topic:valid_topic
          in
          let config_root = config_root_of config in
          let scrub reason =
            sanitize_host_paths ~base_path:config.base_path ~config_root
              ~access:Lane_addon_sources.Unauthenticated reason
          in
          match gen.generate ~base_path:config.base_path ~prompt with
          | Ok (cover_url, runtime_id) ->
              if
                String.starts_with ~prefix:"/api/v1/attachments/" cover_url
                && not (String.equal (String.trim runtime_id) "")
              then Generate_cover_ok { cover_url; runtime_id }
              else Generate_cover_unavailable "invalid generated attachment url"
          | Error reason -> Generate_cover_unavailable (scrub reason)
          | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
          | exception exn ->
              Generate_cover_unavailable (scrub (Printexc.to_string exn)))

(* ------------------------------------------------------------------------- *)
(* Mutation handlers                                                         *)
(* ------------------------------------------------------------------------- *)

let toml_declares_operator_cable toml =
  match Otoml.Parser.from_string_result toml with
  | Ok (Otoml.TomlTable pairs) -> (
      match List.assoc_opt "cables" pairs with
      | Some (Otoml.TomlArray items | Otoml.TomlTableArray items) ->
          List.exists
            (function
              | Otoml.TomlTable fields | Otoml.TomlInlineTable fields -> (
                  match List.assoc_opt "to" fields with
                  | Some (Otoml.TomlString raw) -> (
                      match Patchbay_first_class.parse_in_jack raw with
                      | Ok jack ->
                          Patchbay_first_class.requires_operator_authority_in_port jack.port
                      | Error _ -> false)
                  | Some
                      ( Otoml.TomlInteger _ | Otoml.TomlFloat _
                      | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
                      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
                      | Otoml.TomlLocalTime _ | Otoml.TomlArray _
                      | Otoml.TomlTable _ | Otoml.TomlInlineTable _
                      | Otoml.TomlTableArray _ )
                  | None ->
                      false)
              | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
              | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
              | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
              | Otoml.TomlLocalTime _ | Otoml.TomlArray _
              | Otoml.TomlTableArray _ ->
                  false)
            items
      | Some
          ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
          | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
          | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
          | Otoml.TomlLocalTime _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ )
      | None ->
          false)
  | Ok
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
      | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
      | Otoml.TomlTableArray _ )
  | Error _ ->
      false

(* [create_only] is the save of a patch the editor started itself. It is
   refused when a file already holds the id, read inside the lock that the
   write takes: the id may have been taken since the editor last listed the
   patches, and a file that does not parse is not in that list at all. *)
let check_enabled_fusion_wiring ~base_path (patch : Patchbay_toml.patch_doc) =
  let open Result.Syntax in
  let presets = Patchbay_fusion_wiring.presets ~utilities:patch.utilities in
  if not patch.enabled || List.is_empty presets then Ok ()
  else
    let* policy = Fusion_config_loader.load ~base_path in
    let check preset =
      let name = Patchbay_first_class.slug_to_string preset in
      match Patchbay_fusion_wiring.resolve_profile ~policy preset with
      | Error _ as error -> error
      | Ok declared ->
          match Patchbay_fusion_wiring.of_patch ~utilities:patch.utilities ~cables:patch.cables ~preset with
          | None -> Error ("Fusion seat declaration disappeared: " ^ name)
          | Some graph ->
              Fusion_seat_graph.validate_preset declared graph
              |> Result.map (fun _ -> ())
              |> Result.map_error (fun error -> "Fusion preset " ^ name ^ ": " ^
                   Fusion_seat_graph.error_to_string error) in
    List.fold_left (fun result preset -> Result.bind result (fun () -> check preset)) (Ok ()) presets

let save_patch ~(config : Workspace_utils.config)
    ~(caller : Patchbay_toml.caller) ~(access : Lane_addon_sources.access)
    ~create_only ~id ~toml : save_patch_outcome =
  let config_root = config_root_of config in
  match Patchbay_toml.validate_patch_id id with
  | Error reason -> Save_patch_validation_failure reason
  | Ok valid_id -> (
      let storage step detail =
        { step; patch_id = valid_id; detail }
      in
      match ensure_dir config_root with
      | Error detail -> Save_patch_storage_failure (storage Make_config_dir detail)
      | Ok () -> (
          let write_res =
            with_patches_lock ~config_root (fun () ->
                let existing_res =
                  match load_patch_one ~config_root ~id:valid_id with
                  | Ok None -> Ok None
                  | Ok (Some existing) ->
                      if create_only then Error `Already_exists
                      else Ok (Some existing)
                  | Error (Patch_io_error detail) ->
                      Error (`Storage (storage Read_patch_file detail))
                  | Error (Patch_parse_error _) -> (
                      if create_only then Error `Already_exists
                      else
                        match caller with
                        | Patchbay_toml.Operator -> Ok None
                        | Patchbay_toml.Keeper _ ->
                            Error
                              (`Authority
                                (unparsable_stored_patch_reason ~id:valid_id
                                   ~action:"overwrite")))
                in
                match existing_res with
                | Error `Already_exists ->
                    Error (Save_patch_already_exists valid_id)
                | Error (`Storage failure) ->
                    Error (Save_patch_storage_failure failure)
                | Error (`Authority reason) ->
                    Error (Save_patch_authority_denied reason)
                | Ok existing -> (
                    match Patchbay_toml.parse_toml ~id:valid_id toml with
                    | Error (Patchbay_toml.Invalid_schema _ as err) -> (
                        match caller with
                        | Patchbay_toml.Keeper _ when toml_declares_operator_cable toml
                          ->
                            Error
                              (Save_patch_authority_denied
                                 (Patchbay_toml.auth_error_to_string
                                    (Patchbay_toml.Operator_authority_required
                                       "wiring in.act:<action_id> or \
                                        in.deliberate cables requires Operator \
                                        (CanAdmin)")))
                        | Patchbay_toml.Keeper _ | Patchbay_toml.Operator ->
                            Error
                              (Save_patch_validation_failure
                                 (Patchbay_toml.parse_error_to_string err)))
                    | Error
                        (( Patchbay_toml.Invalid_toml _
                         | Patchbay_toml.Invalid_graph _ ) as err) ->
                        Error
                          (Save_patch_validation_failure
                             (Patchbay_toml.parse_error_to_string err))
                    | Ok candidate -> (
                        match
                          Patchbay_toml.authorize_write ~caller ~existing
                            ~candidate
                        with
                        | Error auth_err ->
                            Error
                              (Save_patch_authority_denied
                                 (Patchbay_toml.auth_error_to_string auth_err))
                        | Ok () -> (
                            let checked = check_enabled_fusion_wiring ~base_path:config.base_path candidate
                              |> Result.map_error (fun detail -> Patchbay_toml.Save_rejected detail) in
                            match Result.bind checked (fun () ->
                              Patchbay_toml.save_atomic ~config_root ~caller
                                ~existing candidate)
                            with
                            | Error (Patchbay_toml.Save_rejected reason) ->
                                Error (Save_patch_validation_failure reason)
                            | Error (Patchbay_toml.Save_unproduced_cables errs) ->
                                Error
                                  (Save_patch_validation_failure
                                     (errs
                                     |> List.map
                                          Patchbay_toml.unproduced_cable_to_string
                                     |> String.concat "; "))
                            | Error
                                (Patchbay_toml.Save_storage_failed { step; detail })
                              ->
                                Error
                                  (Save_patch_storage_failure
                                     (storage (Save_step step) detail))
                            | Ok () -> Ok candidate))))
          in
          match write_res with
          | Error lock_err ->
              Save_patch_storage_failure (storage Take_patches_lock lock_err)
          | Ok (Error outcome) -> outcome
          | Ok (Ok candidate) ->
              let normalized =
                {
                  candidate with
                  Patchbay_toml.id = valid_id;
                  name = String.trim candidate.name;
                }
              in
              let state, _ = load_engine_state ~config_root in
              let state_index = index_engine_state state in
              let active_patches, _ = scan_patches_dir ~config_root in
              let all_patches =
                if
                  List.exists
                    (fun (p : Patchbay_toml.patch_doc) ->
                      String.equal p.id valid_id)
                    active_patches
                then active_patches
                else normalized :: active_patches
              in
              let view =
                project_patch
                  ~installed:(installed_addons_of_config ~access config)
                  ~all_patches ~state ~state_index normalized
              in
              Save_patch_ok view))

(* Catalog entries populate the dock's selectable suggestions. *)
let dock_catalog ~(config : Workspace_utils.config) ~access ~visible ~installed :
    Patchbay_dock.catalog =
  let rings = rings_outside_patch ~installed in
  let base_path = config.base_path in
  let config_root = config_root_of config in
  let group_scan = Keeper_group_config.scan_dir ~config_root in
  {
    addons =
      List.map
        (fun (addon : addon_port_view) ->
          {
            Patchbay_sticky_dock.run_id = addon.run_id;
            installation_id = addon.installation_id;
            outputs = addon.outputs;
            actions = addon.input_actions;
            supports_refresh =
              List.exists (String.ends_with ~suffix:".in.refresh") addon.addon_in_ports;
          })
        (addon_port_views ~rings visible);
    keepers =
      Keeper_types_profile.snapshot_configured_keeper_names
        (Keeper_types_profile.read_keeper_profile_snapshot ~base_path);
    groups =
      List.filter_map
        (fun (group_id, read) ->
          match read with
          | Ok (_ : Keeper_group_config.t) -> Some group_id
          | Error (_ : Keeper_group_config.read_error) -> None)
        group_scan.groups;
    goals =
      (match Goal_store.list_goals_result config () with
       | Ok goals -> List.map (fun (goal : Goal_store.goal) -> goal.id) goals
       | Error _ -> []);
    fusions = fusion_profiles (operator_fusion_policy ~base_path access);
    sub_boards = [];
    schedules = [];
    tools =
      List.map
        (fun (tool : tool_port_view) -> tool.tool_name)
        (load_available_tools ~rings ~addon_names:(visible_addon_tools visible));
  }

type dock_ground = {
  dock_draft : Patchbay_toml.patch_doc;
  dock_others : Patchbay_toml.patch_doc list;
  dock_is_admin : bool;
  dock_catalog : Patchbay_dock.catalog;
  dock_installed : Patchbay_jack_rings.installed_addon list;
}

(* The editor's unsaved document as a patch, and the stored patches other
   than the one it would replace. *)
let draft_among_stored ~config_root (draft : Graphql_patchbay_dock.draft) :
    (Patchbay_toml.patch_doc * Patchbay_toml.patch_doc list, string) result =
  match Patchbay_toml.validate_patch_id draft.patch_id with
  | Error reason -> Error reason
  | Ok id -> (
      match Patchbay_toml.parse_toml ~id draft.toml with
      | Error err -> Error (Patchbay_toml.parse_error_to_string err)
      | Ok doc ->
          let stored, _ = scan_patches_dir ~config_root in
          Ok
            ( doc,
              List.filter
                (fun (peer : Patchbay_toml.patch_doc) ->
                  not (String.equal peer.id id))
                stored ))

(* What a drop or a drag stands on: the draft as a patch, the stored patches
   other than it, and what the caller may bind. *)
let dock_ground ~(config : Workspace_utils.config)
    ~(access : Lane_addon_sources.access) ~(caller : Patchbay_toml.caller)
    (draft : Graphql_patchbay_dock.draft) : (dock_ground, string) result =
  Result.map
    (fun (dock_draft, dock_others) ->
      let visible =
        visible_declarations ~access
          (load_addon_config ~base_path:config.base_path
             ~config_root:(config_root_of config))
            .declarations
      in
      let dock_installed = installed_addons visible in
      {
        dock_draft;
        dock_others;
        dock_is_admin =
          (match caller with
           | Patchbay_toml.Operator -> true
           | Patchbay_toml.Keeper _ -> false);
        dock_catalog =
          dock_catalog ~config ~access ~visible ~installed:dock_installed;
        dock_installed;
      })
    (draft_among_stored ~config_root:(config_root_of config) draft)

(* The draft as the screen draws a patch: its cards on their stages and its
   cables routed between them. Nothing is stored. *)
let view_draft ~(config : Workspace_utils.config)
    ~(access : Lane_addon_sources.access) (draft : Graphql_patchbay_dock.draft)
    : (patch_view, string) result =
  let config_root = config_root_of config in
  Result.map
    (fun (doc, others) ->
      let state, _ = load_engine_state ~config_root in
      project_patch
        ~installed:(installed_addons_of_config ~access config)
        ~all_patches:(doc :: others) ~state
        ~state_index:(index_engine_state state) doc)
    (draft_among_stored ~config_root draft)

(* The draft with [occupant] in the seat [seat] names, drawn like
   {!view_draft} draws a draft. Both are module addresses. Nothing is
   stored. *)
let reseat_draft ~(config : Workspace_utils.config)
    ~(access : Lane_addon_sources.access) ~seat ~occupant
    (draft : Graphql_patchbay_dock.draft) : (patch_view, string) result =
  let ( let* ) = Result.bind in
  let config_root = config_root_of config in
  let* seat = Patchbay_first_class.parse_module_addr seat in
  let* occupant = Patchbay_first_class.parse_module_addr occupant in
  let* doc, others = draft_among_stored ~config_root draft in
  let* reseated =
    Result.map_error Patchbay_reseat.refusal_to_string
      (Patchbay_reseat.reseat ~seat ~occupant doc)
  in
  let state, _ = load_engine_state ~config_root in
  Ok
    (project_patch
       ~installed:(installed_addons_of_config ~access config)
       ~all_patches:(reseated :: others) ~state
       ~state_index:(index_engine_state state) reseated)

let enabled_patches (patches : Patchbay_toml.patch_doc list) =
  List.filter (fun (patch : Patchbay_toml.patch_doc) -> patch.enabled) patches

let patchbay_schedules config ~reader =
  match Schedule_store.read_state_result config with
  | Error _ -> []
  | Ok state ->
      List.filter_map
        (fun (row : Schedule_domain.schedule_request) ->
          if Schedule_domain.is_terminal row.status then None
          else
            match Schedule_payload_projection.delivery_of_payload
                    (Schedule_domain.payload_to_yojson row.payload) with
            | Ok Schedule_supported_kinds.Keeper_wake_to_patchbay ->
                if Tool_schedule.schedule_readable_by ~config ~caller:reader row then
                  Some row.schedule_id
                else None
            | Ok (Schedule_supported_kinds.Keeper_wake_to_queue
                 | Schedule_supported_kinds.Keeper_wake_to_receipt)
            | Error _ -> None)
        state.schedules
      |> List.sort String.compare

let dock_patch ~(config : Workspace_utils.config)
    ~(access : Lane_addon_sources.access) ~(caller : Patchbay_toml.caller) ~reader
    (drop : Graphql_patchbay_dock.drop) :
    patch_view Graphql_patchbay_dock.drop_outcome =
  match dock_ground ~config ~access ~caller drop.draft with
  | Error reason -> Graphql_patchbay_dock.Invalid_draft reason
  | Ok ground -> (
      let catalog =
        let open Patchbay_sticky_dock in
        match drop.subject with
        | Drag_module_template Tpl_schedule ->
            {
              ground.dock_catalog with
              schedules = patchbay_schedules config ~reader;
            }
        | Drag_module_template
            (Tpl_keeper | Tpl_group | Tpl_goal | Tpl_fusion | Tpl_board
            | Tpl_addon | Tpl_tool | Tpl_utility_join
            | Tpl_utility_gate | Tpl_utility_switch)
        | Drag_module_bound _ | Drag_cable_from_jack _ | Drag_cable_from_card _ ->
            ground.dock_catalog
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
          let state, _ =
            load_engine_state ~config_root:(config_root_of config)
          in
          let state_index = index_engine_state state in
          Graphql_patchbay_dock.Docked
            {
              patch =
                project_patch ~installed:ground.dock_installed
                  ~all_patches:(doc :: ground.dock_others)
                  ~state ~state_index doc;
              focus;
            })

let dock_targets ~(config : Workspace_utils.config)
    ~(access : Lane_addon_sources.access) ~(caller : Patchbay_toml.caller)
    (drag : Graphql_patchbay_dock.drag) : Graphql_patchbay_dock.drag_outcome =
  match dock_ground ~config ~access ~caller drag.dragged_over with
  | Error reason -> Graphql_patchbay_dock.Targets_invalid_draft reason
  | Ok ground ->
      Graphql_patchbay_dock.Targets_checked
        (Patchbay_dock.check_targets ~is_admin:ground.dock_is_admin
           ~catalog:ground.dock_catalog
           ~peers:(enabled_patches ground.dock_others)
           ~subject:drag.dragged ~targets:drag.targets ground.dock_draft)

let unlink_patch_file ~config_root ~id : delete_patch_outcome =
  let path = Patchbay_toml.patch_file_path ~config_root ~id in
  match Unix.unlink path with
  | () -> Delete_patch_ok id
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then Delete_patch_not_found id
      else
        Delete_patch_storage_failure
          {
            step = Remove_patch_file;
            patch_id = id;
            detail =
              Printf.sprintf "unlink %s: %s" path (Unix.error_message code);
          }

let delete_patch ~(config : Workspace_utils.config)
    ~(caller : Patchbay_toml.caller) ~id : delete_patch_outcome =
  let config_root = config_root_of config in
  match Patchbay_toml.validate_patch_id id with
  | Error reason -> Delete_patch_validation_failure reason
  | Ok valid_id -> (
      let storage step detail =
        Delete_patch_storage_failure { step; patch_id = valid_id; detail }
      in
      match Unix.lstat config_root with
      | exception Unix.Unix_error (code, _, _) ->
          if code = Unix.ENOENT then Delete_patch_not_found valid_id
          else
            storage Check_config_root
              (Printf.sprintf "stat %s: %s" config_root
                 (Unix.error_message code))
      | st when st.Unix.st_kind <> Unix.S_DIR ->
          storage Check_config_root
            (Printf.sprintf "%s is not a directory" config_root)
      | (_ : Unix.stats) -> (
          match
            with_patches_lock ~config_root (fun () ->
                match load_patch_one ~config_root ~id:valid_id with
                | Ok None -> Delete_patch_not_found valid_id
                | Error (Patch_io_error detail) -> storage Read_patch_file detail
                | Error (Patch_parse_error _) -> (
                    match caller with
                    | Patchbay_toml.Operator ->
                        unlink_patch_file ~config_root ~id:valid_id
                    | Patchbay_toml.Keeper _ ->
                        Delete_patch_authority_denied
                          (unparsable_stored_patch_reason ~id:valid_id
                             ~action:"delete"))
                | Ok (Some existing) -> (
                    match Patchbay_toml.authorize_delete ~caller ~existing with
                    | Error auth_err ->
                        Delete_patch_authority_denied
                          (Patchbay_toml.auth_error_to_string auth_err)
                    | Ok () -> unlink_patch_file ~config_root ~id:valid_id))
          with
          | Error lock_err -> storage Take_patches_lock lock_err
          | Ok outcome -> outcome))

let keeper_references_for_group ~exact_slug ~base_path
    (gid : Patchbay_first_class.slug) =
  let target = Patchbay_first_class.slug_to_string gid in
  let snap = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  let names = Keeper_types_profile.snapshot_configured_keeper_names snap in
  let matches_group raw =
    if exact_slug then
      match Patchbay_first_class.validate_slug raw with
      | Ok parsed -> Patchbay_first_class.equal_slug parsed gid
      | Error _ -> false
    else String.equal (String.trim raw) target
  in
  List.fold_left
    (fun (refs_acc, unreadable_acc) keeper_name ->
      match Keeper_types_profile.snapshot_keeper_declaration snap keeper_name with
      | Error _ -> (refs_acc, keeper_name :: unreadable_acc)
      | Ok decl -> (
          match decl.declared_group with
          | Some raw when matches_group raw ->
              (keeper_name :: refs_acc, unreadable_acc)
          | Some _ | None -> (refs_acc, unreadable_acc)))
    ([], []) names
  |> fun (refs, unreadable) ->
  (List.sort_uniq String.compare refs, List.sort_uniq String.compare unreadable)

type group_goal_check =
  | Group_goals_exist
  | Group_goals_missing of string list
  | Group_goals_unverifiable of Goal_store.unavailable

(* RFC keeper-group-is-a-config-file-that-names-its-goals D4: a group save
   refuses a goal id the Goal store does not hold. A store that cannot be read
   refuses it too, because nothing then shows the ids exist. A save that names
   no goal reads nothing. Blank ids are left to [Keeper_group_config.save_atomic],
   which refuses them. *)
let check_group_goals ~(config : Workspace_utils.config) goals =
  let named =
    goals |> List.map String.trim
    |> List.filter (fun goal_id -> not (String.equal goal_id ""))
  in
  match named with
  | [] -> Group_goals_exist
  | _ :: _ -> (
      match Goal_store.load_goals_by_id_result config with
      | Error err -> Group_goals_unverifiable err
      | Ok goals_by_id -> (
          match
            named
            |> List.filter (fun goal_id ->
                   not (Goal_store.Goal_id_map.mem goal_id goals_by_id))
            |> List.sort_uniq String.compare
          with
          | [] -> Group_goals_exist
          | missing -> Group_goals_missing missing))

let save_keeper_group ~(config : Workspace_utils.config) ~create_only ~id ~name ~description
    ~instructions ~goals : save_group_outcome =
  let base_path = config.base_path in
  let config_root = config_root_of config in
  match Patchbay_first_class.validate_slug id with
  | Error reason -> Save_group_validation_failure reason
  | Ok valid_id -> (
      match check_group_goals ~config goals with
      | Group_goals_unverifiable err ->
          Save_group_validation_failure
            (Printf.sprintf "cannot verify [group].goals: %s"
               (Goal_store.unavailable_to_string err))
      | Group_goals_missing missing ->
          Save_group_validation_failure
            (Printf.sprintf "[group].goals names goal ids that do not exist: %s"
               (String.concat ", " missing))
      | Group_goals_exist -> (
          let group =
            {
              Keeper_group_config.id = valid_id;
              name;
              description;
              instructions;
              goals;
            }
          in
          let saved =
            if create_only then Keeper_group_config.create_atomic ~config_root group
            else
              Keeper_group_config.save_atomic ~config_root group
              |> Result.map_error (fun reason -> Keeper_group_config.Write_refused reason)
          in
          match saved with
          | Error (Keeper_group_config.Write_refused reason) ->
              Save_group_validation_failure reason
          | Error (Keeper_group_config.Created_sync_failed reason) ->
              Save_group_created_sync_failed reason
          | Ok () ->
              let normalized =
                {
                  group with
                  Keeper_group_config.name = String.trim name;
                  goals = List.map String.trim goals;
                }
              in
              let state, _ = load_engine_state ~config_root in
              let member_names, _ =
                keeper_references_for_group ~exact_slug:true ~base_path valid_id
              in
              Save_group_ok
                (project_group ~base_path ~state ~member_names normalized)))

let delete_keeper_group ~(config : Workspace_utils.config) ~id :
    delete_group_outcome =
  let base_path = config.base_path in
  let config_root = config_root_of config in
  match Patchbay_first_class.validate_slug id with
  | Error reason -> Delete_group_validation_failure reason
  | Ok valid_id -> (
      let referenced_by, unreadable =
        keeper_references_for_group ~exact_slug:false ~base_path valid_id
      in
      match (referenced_by, unreadable) with
      | [], _ :: _ ->
          Delete_group_validation_failure
            (Printf.sprintf
               "cannot verify whether unreadable keeper declarations reference \
                group '%s': %s"
               (Patchbay_first_class.slug_to_string valid_id)
               (String.concat ", " unreadable))
      | _ :: _, _ | [], [] -> (
          match
            Keeper_group_config.delete_group ~config_root ~referenced_by
              ~id:valid_id
          with
          | Ok () ->
              Delete_group_ok (Patchbay_first_class.slug_to_string valid_id)
          | Error (Keeper_group_config.Group_not_found gid) ->
              Delete_group_not_found (Patchbay_first_class.slug_to_string gid)
          | Error (Keeper_group_config.Group_has_members { id = gid; members })
            ->
              Delete_group_has_members
                {
                  conflict_group_id = Patchbay_first_class.slug_to_string gid;
                  conflict_members = members;
                }
          | Error (Keeper_group_config.Delete_io_error msg) ->
              Delete_group_validation_failure msg))

let set_keeper_group ~(config : Workspace_utils.config) ~keeper_name ~group_id :
    set_group_outcome =
  let base_path = config.base_path in
  let config_root = config_root_of config in
  match Keeper_id.Keeper_name.of_string keeper_name with
  | Error reason ->
      Set_group_validation_failure
        (Printf.sprintf "invalid keeper name %S: %s" keeper_name reason)
  | Ok valid_keeper -> (
      let valid_keeper_name = Keeper_id.Keeper_name.to_string valid_keeper in
      let keeper_path =
        Config_dir_resolver.keeper_toml_path_for_base_path ~base_path
          valid_keeper_name
      in
      let profile_check =
        match Unix.lstat keeper_path with
        | exception Unix.Unix_error (code, _, _) ->
            if code = Unix.ENOENT then Error `Not_found
            else
              Error
                (`Validation
                  (Printf.sprintf "cannot inspect keeper profile '%s': %s"
                     valid_keeper_name (Unix.error_message code)))
        | st ->
            if st.Unix.st_kind <> Unix.S_REG then
              Error
                (`Validation
                  (Printf.sprintf "keeper profile '%s' is not a regular file"
                     valid_keeper_name))
            else Ok ()
      in
      match profile_check with
      | Error `Not_found -> Set_group_profile_not_found valid_keeper_name
      | Error (`Validation reason) -> Set_group_validation_failure reason
      | Ok () -> (
          let edit_res =
            match group_id with
            | None -> Ok (("group", Keeper_toml_loader.Remove), None)
            | Some raw ->
                if String.equal (String.trim raw) "" then
                  Error
                    (`Validation
                      "groupId must not be blank; pass null to unassign")
                else (
                  match Keeper_group_config.resolve_stored_group ~config_root raw with
                  | Error (Keeper_group_config.No_group_file gid) ->
                      Error
                        (`Group_not_found (Patchbay_first_class.slug_to_string gid))
                  | Error
                      (( Keeper_group_config.Not_a_group_id _
                       | Keeper_group_config.Unreadable_group_file _ ) as error) ->
                      Error
                        (`Validation
                          (Keeper_group_config.stored_group_error_to_string error))
                  | Ok gid ->
                      let gid_str = Patchbay_first_class.slug_to_string gid in
                      Ok
                        ( ( "group"
                          , Keeper_toml_loader.Set
                              (Keeper_toml_loader.Toml_string gid_str) )
                        , Some gid_str ))
          in
          match edit_res with
          | Error (`Group_not_found missing_id) ->
              Set_group_not_found missing_id
          | Error (`Validation reason) -> Set_group_validation_failure reason
          | Ok (field_edit, resolved_group_id) -> (
              match
                Keeper_toml_loader.edit_keeper_toml_fields_strict_staged
                  ~path:keeper_path [ field_edit ]
              with
              | Ok () ->
                  Keeper_types_profile.invalidate_keeper_profile_snapshots ();
                  Patchbay_runtime.on_group_membership_changed ~config;
                  Set_group_ok
                    {
                      assigned_keeper_name = valid_keeper_name;
                      assigned_group_id = resolved_group_id;
                    }
              | Error failure ->
                  (match failure.stage with
                  | Fs_compat.After_rename ->
                      Keeper_types_profile.invalidate_keeper_profile_snapshots ();
                      Patchbay_runtime.on_group_membership_changed ~config
                  | Fs_compat.Before_rename -> ());
                  Set_group_validation_failure
                    (Fs_compat.atomic_replace_failure_to_string failure))))

(* ------------------------------------------------------------------------- *)
(* GraphQL schema wiring (invoked once at top level by Graphql_api)          *)
(* ------------------------------------------------------------------------- *)

(* A mutation stored or removed a patch or a Keeper group, so the open
   racks read the patchbay again. A group seat needs no call here: its write
   invalidates the Keeper declaration snapshots, which announces it. This
   runs on the resolver's fiber, after the write and outside the patches
   lock. A group that was published still invalidates the inventory if
   the subsequent directory sync fails. Refusals publish nothing. *)
let announce_stored () =
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

let make_fields (type ctx)
    ~(authorize_read :
       ctx -> (Workspace_utils.config * Lane_addon_sources.access, string) result)
    ~(authorize_patch_write :
       ctx ->
       ( Workspace_utils.config * Patchbay_toml.caller * Lane_addon_sources.access,
         string )
       result)
    ~(authorize_patch_delete :
       ctx -> (Workspace_utils.config * Patchbay_toml.caller, string) result)
    ~(authorize_group_write : ctx -> (Workspace_utils.config, string) result)
    ~(authorize_group_delete : ctx -> (Workspace_utils.config, string) result)
    ~(authorize_keeper_group_assign :
       ctx -> (Workspace_utils.config, string) result)
    ~(authorize_cover_generate :
       ctx -> (Workspace_utils.config, string) result)
    ~(authorize_dock :
       ctx ->
       ( Workspace_utils.config * Lane_addon_sources.access * Patchbay_toml.caller
         * Keeper_access.caller,
         string )
       result)
    ~(authorize_dock_targets :
       ctx ->
       ( Workspace_utils.config * Lane_addon_sources.access * Patchbay_toml.caller,
         string )
       result)
    ~(authorize_draft :
       ctx -> (Workspace_utils.config * Lane_addon_sources.access, string) result)
    ~(authorize_reseat :
       ctx -> (Workspace_utils.config * Lane_addon_sources.access, string) result)
    :
    (ctx, unit) Schema.field list * (ctx, unit) Schema.field list =
  let jack_parts : ctx Graphql_patchbay_jack_parts.types =
    Graphql_patchbay_jack_parts.make_types ()
  in
  let member_status_typ =
    Schema.enum "PatchbayMemberStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (member_status_name v) ~value:v)
           all_of_member_status)
  in
  let unresolved_status_typ =
    Schema.enum "PatchbayUnresolvedStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (unresolved_status_name v) ~value:v)
           all_of_unresolved_status)
  in
  let utility_kind_typ =
    Schema.enum "PatchbayUtilityKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (utility_kind_name v) ~value:v)
           all_of_utility_kind)
  in
  let wake_mode_typ =
    Schema.enum "PatchbayWakeMode"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (wake_mode_name v) ~value:v)
           all_of_wake_mode)
  in
  let lane_archetype_typ =
    Schema.enum "PatchbayLaneArchetype"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (lane_archetype_name v) ~value:v)
           all_of_lane_archetype)
  in
  let lane_archetype_arg_typ =
    Arg.enum "PatchbayLaneArchetype"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (lane_archetype_name v) ~value:v)
           all_of_lane_archetype)
  in
  let group_member_typ =
    Schema.obj "PatchbayGroupMember"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : group_member_view) -> m.member_name)
        ; Schema.field "status"
            ~typ:(Schema.non_null member_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (m : group_member_view) -> m.member_status)
        ]
  in
  let inbox_item_typ =
    Schema.obj "PatchbayInboxItem"
      ~fields:
        [ Schema.field "itemId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.item_id)
        ; Schema.field "eventId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.event_id)
        ; Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.source)
        ; Schema.field "subjectKey"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.subject_key)
        ; Schema.field "fact"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.fact)
        ; Schema.field "wake"
            ~typ:(Schema.non_null wake_mode_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.wake)
        ; Schema.field "excludeActor"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.exclude_actor)
        ; Schema.field "cableId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.cable_id)
        ; Schema.field "patchId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : inbox_item_view) -> i.inbox_patch_id)
        ]
  in
  let out_jack_typ =
    Schema.obj "PatchbayOutJack"
      ~fields:
        [ Schema.field "jack"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (j : out_jack_view) ->
              Patchbay_first_class.out_jack_to_string j.jack)
        ; Schema.field "produced"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (j : out_jack_view) -> j.produced)
        ; Schema.field "parts"
            ~typ:(Schema.non_null jack_parts.out_jack_parts_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (j : out_jack_view) -> j.jack)
        ]
  in
  let out_jack_list_typ =
    Schema.non_null (Schema.list (Schema.non_null out_jack_typ))
  in
  let group_typ =
    Schema.obj "PatchbayGroup"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.group_id)
        ; Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.group_name)
        ; Schema.field "description"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.group_description)
        ; Schema.field "instructions"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.group_instructions)
        ; Schema.field "goals"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.group_goals)
        ; Schema.field "members"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null group_member_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.members)
        ; Schema.field "inboxDepth"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.inbox_depth)
        ; Schema.field "inboxItems"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null inbox_item_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.inbox_items)
        ; Schema.field "outJacks"
            ~typ:out_jack_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g.group_out_jacks)
        ]
  in
  let refused_file_typ =
    Schema.obj "PatchbayRefusedFile"
      ~fields:
        [ Schema.field "idOrFile"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : refused_file_view) -> r.id_or_file)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : refused_file_view) ->
              Patchbay_toml.refused_reason_to_string r.reason)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : refused_file_view) -> r.detail)
        ]
  in
  let unresolved_keeper_typ =
    Schema.obj "PatchbayUnresolvedKeeper"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : unresolved_keeper_view) -> u.keeper_name)
        ; Schema.field "rawGroup"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : unresolved_keeper_view) -> u.raw_group)
        ; Schema.field "status"
            ~typ:(Schema.non_null unresolved_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (u : unresolved_keeper_view) -> u.status)
        ; Schema.field "detail"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (u : unresolved_keeper_view) -> u.unresolved_detail)
        ]
  in
  let switch_branch_typ =
    Schema.obj "PatchbaySwitchBranch"
      ~fields:
        [ Schema.field "branch"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : switch_branch_view) -> b.branch)
        ; Schema.field "whenFilter"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : switch_branch_view) -> b.branch_filter)
        ]
  in
  let join_progress_typ =
    Schema.obj "PatchbayJoinProgress"
      ~fields:
        [ Schema.field "subjectKey"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (j : join_progress_view) -> j.join_subject_key)
        ; Schema.field "arrived"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (j : join_progress_view) -> j.arrived)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (j : join_progress_view) -> j.total)
        ; Schema.field "arrivedSlots"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (j : join_progress_view) -> j.arrived_slots)
        ]
  in
  let utility_typ =
    Schema.obj "PatchbayUtility"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.utility_id)
        ; Schema.field "kind"
            ~typ:(Schema.non_null utility_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.utility_kind)
        ; Schema.field "fusionPreset" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.fusion_preset)
        ; Schema.field "fusionMember" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.fusion_member)
        ; Schema.field "slots"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.slots)
        ; Schema.field "gate"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.utility_gate)
        ; Schema.field "branches"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null switch_branch_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.branches)
        ; Schema.field "joinProgress"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null join_progress_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.join_progress)
        ; Schema.field "outJacks"
            ~typ:out_jack_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (u : utility_view) -> u.utility_out_jacks)
        ]
  in
  let cable_typ =
    Schema.obj "PatchbayCable"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.cable_view_id)
        ; Schema.field "fromJack"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) ->
              Patchbay_first_class.out_jack_to_string c.from_jack)
        ; Schema.field "fromJackProduced"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.from_jack_produced)
        ; Schema.field "toJack"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) ->
              Patchbay_first_class.in_jack_to_string c.to_jack)
        ; Schema.field "from"
            ~typ:(Schema.non_null jack_parts.out_jack_parts_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.from_jack)
        ; Schema.field "to"
            ~typ:(Schema.non_null jack_parts.in_jack_parts_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.to_jack)
        ; Schema.field "wake"
            ~typ:(Schema.non_null wake_mode_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.cable_wake)
        ; Schema.field "whenFilter"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.when_filter)
        ; Schema.field "excludeActor"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.cable_exclude_actor)
        ; Schema.field "gate"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.cable_gate)
        ; Schema.field "lastDigest"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.last_digest)
        ; Schema.field "lastSubjectKey"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.last_subject_key)
        ; Schema.field "lastFiredAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : cable_view) -> c.last_fired_at)
        ]
  in
  let insert_typ =
    Schema.obj "PatchbayInsert"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : insert_view) -> i.insert_id)
        ; Schema.field "targetScope"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : insert_view) -> i.target_scope)
        ; Schema.field "point"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (i : insert_view) -> i.point)
        ; Schema.field "handlerAddon"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (i : insert_view) -> i.handler_addon)
        ; Schema.field "gate"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (i : insert_view) -> i.insert_gate)
        ]
  in
  let string_list_typ =
    Schema.non_null (Schema.list (Schema.non_null Schema.string))
  in
  let bay_pin_typ =
    Schema.obj "PatchbayBayPin"
      ~fields:
        [ Schema.field "bayId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : bay_pin_view) -> b.pin_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : bay_pin_view) -> b.pin_title)
        ; Schema.field "modules"
            ~typ:string_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (b : bay_pin_view) -> b.pin_modules)
        ]
  in
  let module_kind_typ = jack_parts.module_kind_typ in
  let cable_geometry_typ =
    Schema.enum "PatchbayCableGeometry"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (cable_geometry_name v) ~value:v)
           all_of_cable_geometry)
  in
  let placed_module_typ =
    Schema.obj "PatchbayPlacedModule"
      ~fields:
        [ Schema.field "address"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : placed_module_view) -> m.address)
        ; Schema.field "kind"
            ~typ:(Schema.non_null module_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (m : placed_module_view) -> m.module_kind)
        ; Schema.field "slotIndex"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (m : placed_module_view) -> m.slot_index)
        ]
  in
  let stage_bay_typ =
    Schema.obj "PatchbayStageBay"
      ~fields:
        [ Schema.field "index"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : stage_bay_view) -> b.bay_index)
        ; Schema.field "bayId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : stage_bay_view) -> b.bay_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : stage_bay_view) -> b.bay_title)
        ; Schema.field "pinned"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (b : stage_bay_view) -> b.pinned)
        ; Schema.field "modules"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null placed_module_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (b : stage_bay_view) -> b.bay_modules)
        ]
  in
  let routed_cable_typ =
    Schema.obj "PatchbayRoutedCable"
      ~fields:
        [ Schema.field "cableId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : routed_cable_view) -> c.routed_cable_id)
        ; Schema.field "geometry"
            ~typ:(Schema.non_null cable_geometry_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : routed_cable_view) -> c.geometry)
        ; Schema.field "fromBay"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : routed_cable_view) -> c.from_bay)
        ; Schema.field "fromSlot"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : routed_cable_view) -> c.from_slot)
        ; Schema.field "toBay"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : routed_cable_view) -> c.to_bay)
        ; Schema.field "toSlot"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : routed_cable_view) -> c.to_slot)
        ]
  in
  let rack_layout_typ =
    Schema.obj "PatchbayRackLayout"
      ~fields:
        [ Schema.field "bays"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null stage_bay_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : rack_layout_view) -> l.stage_bays)
        ; Schema.field "cables"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null routed_cable_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : rack_layout_view) -> l.routed_cables)
        ]
  in
  let patch_typ =
    Schema.obj "PatchbayPatch"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.patch_id)
        ; Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.patch_name)
        ; Schema.field "description"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.patch_description)
        ; Schema.field "enabled"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.patch_enabled)
        ; Schema.field "operatorAuthority"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.operator_authority)
        ; Schema.field "toml"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.toml)
        ; Schema.field "utilities"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null utility_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.utilities)
        ; Schema.field "cables"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null cable_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.cables)
        ; Schema.field "inserts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null insert_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.inserts)
        ; Schema.field "archetype"
            ~typ:lane_archetype_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.archetype)
        ; Schema.field "cover"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.cover)
        ; Schema.field "mounted"
            ~typ:string_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.mounted)
        ; Schema.field "bays"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null bay_pin_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p.bays)
        ; Schema.io_field "layout"
            ~typ:rack_layout_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) ->
              Result.map Option.some p.layout)
        ]
  in
  let template_typ =
    Schema.obj "PatchbayTemplate"
      ~fields:
        [ Schema.field "templateId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : template_view) -> t.template_id)
        ; Schema.field "patch"
            ~typ:(Schema.non_null patch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (t : template_view) -> t.template_patch)
        ]
  in
  let tool_category_typ =
    Schema.enum "PatchbayToolCategory"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (tool_category_name v) ~value:v)
           all_of_tool_category)
  in
  let tool_port_typ =
    Schema.obj "PatchbayToolPort"
      ~fields:
        [ Schema.field "toolName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : tool_port_view) -> t.tool_name)
        ; Schema.field "category"
            ~typ:(Schema.non_null tool_category_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (t : tool_port_view) -> t.category)
        ; Schema.field "outPorts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (t : tool_port_view) -> t.tool_out_ports)
        ; Schema.field "outJacks"
            ~typ:out_jack_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (t : tool_port_view) -> t.tool_out_jacks)
        ]
  in
  let addon_port_typ =
    Schema.obj "PatchbayAddonPort"
      ~fields:
        [ Schema.field "runId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.run_id)
        ; Schema.field "installationId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.installation_id)
        ; Schema.field "enabled"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.addon_enabled)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.addon_title)
        ; Schema.field "description"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.addon_description)
        ; Schema.field "outputs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.outputs)
        ; Schema.field "actions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.actions)
        ; Schema.field "inPorts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.addon_in_ports)
        ; Schema.field "outPorts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.addon_out_ports)
        ; Schema.field "outJacks"
            ~typ:out_jack_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (a : addon_port_view) -> a.addon_out_jacks)
        ]
  in
  let goal_throughput_typ =
    Schema.obj "PatchbayGoalThroughput"
      ~fields:
        [ Schema.field "activeGoalCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : goal_throughput_view) -> t.active_goal_count)
        ; Schema.field "patchedGroupCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : goal_throughput_view) -> t.patched_group_count)
        ; Schema.field "idleVoiceCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : goal_throughput_view) -> t.idle_voice_count)
        ; Schema.field "busyVoiceCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : goal_throughput_view) -> t.busy_voice_count)
        ; Schema.field "queuedInboxCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : goal_throughput_view) -> t.queued_inbox_count)
        ; Schema.field "stalledDigestCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : goal_throughput_view) ->
              t.stalled_digest_count)
        ; Schema.field "activeCableCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : goal_throughput_view) -> t.active_cable_count)
        ; Schema.field "linkedGoalIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (t : goal_throughput_view) -> t.linked_goal_ids)
        ]
  in
  let patchbay_state_read_typ :
      (ctx, [ `PatchbayStateRead ]) Schema.abstract_typ =
    Schema.union "PatchbayStateRead"
  in
  let patchbay_state_absent_typ =
    Schema.obj "PatchbayStateAbsent"
      ~fields:
        [ Schema.field "absent"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let patchbay_state_as_absent =
    Schema.add_type patchbay_state_read_typ patchbay_state_absent_typ
  in
  let patchbay_state_loaded_typ =
    Schema.obj "PatchbayStateLoaded"
      ~fields:
        [ Schema.field "loaded"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let patchbay_state_as_loaded =
    Schema.add_type patchbay_state_read_typ patchbay_state_loaded_typ
  in
  let patchbay_state_malformed_typ =
    Schema.obj "PatchbayStateMalformed"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let patchbay_state_as_malformed =
    Schema.add_type patchbay_state_read_typ patchbay_state_malformed_typ
  in
  let patchbay_state_unreadable_typ =
    Schema.obj "PatchbayStateUnreadable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let patchbay_state_as_unreadable =
    Schema.add_type patchbay_state_read_typ patchbay_state_unreadable_typ
  in
  let patchbay_state_as_read = function
    | Patchbay_state_loaded -> patchbay_state_as_loaded ()
    | Patchbay_state_absent -> patchbay_state_as_absent ()
    | Patchbay_state_unreadable detail ->
        patchbay_state_as_unreadable detail
    | Patchbay_state_malformed detail ->
        patchbay_state_as_malformed detail
  in
  let engine_refusal_typ =
    Schema.enum "PatchbayEngineRefusal"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (engine_refusal_name v) ~value:v)
           Patchbay_runtime.all_of_emit_refusal)
  in
  let goal_producer_hold_typ :
      (ctx, [ `PatchbayGoalProducerHold ]) Schema.abstract_typ =
    Schema.union "PatchbayGoalProducerHold"
  in
  let goal_producer_refused_typ =
    Schema.obj "PatchbayGoalProducerRefused"
      ~fields:
        [ Schema.field "eventId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((row : Patchbay_goal_producer.refused_row), _) ->
              row.event_id)
        ; Schema.field "refusal"
            ~typ:(Schema.non_null engine_refusal_typ)
            ~args:Arg.[]
            ~resolve:(fun _ ((row : Patchbay_goal_producer.refused_row), _) ->
              row.error.refusal)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((row : Patchbay_goal_producer.refused_row), _) ->
              row.error.detail)
        ; Schema.field "since"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((_ : Patchbay_goal_producer.refused_row), since) ->
              since)
        ]
  in
  let goal_producer_as_refused =
    Schema.add_type goal_producer_hold_typ goal_producer_refused_typ
  in
  (* A stop that carries only why and since when. *)
  let goal_producer_failure_typ name =
    Schema.obj name
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((detail : string), (_ : float)) -> detail)
        ; Schema.field "since"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((_ : string), (since : float)) -> since)
        ]
  in
  let goal_producer_as_ledger_unreadable =
    Schema.add_type goal_producer_hold_typ
      (goal_producer_failure_typ "PatchbayGoalProducerLedgerUnreadable")
  in
  let goal_producer_as_pass_raised =
    Schema.add_type goal_producer_hold_typ
      (goal_producer_failure_typ "PatchbayGoalProducerPassRaised")
  in
  let goal_producer_unreadable_typ =
    Schema.obj "PatchbayGoalProducerFileUnreadable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let goal_producer_as_unreadable =
    Schema.add_type goal_producer_hold_typ goal_producer_unreadable_typ
  in
  let goal_producer_hold = function
    | Patchbay_goal_producer.Held { reason; since } -> (
        match reason with
        | Patchbay_goal_producer.Engine_refused_row row ->
            goal_producer_as_refused (row, since)
        | Patchbay_goal_producer.Ledger_unreadable detail ->
            goal_producer_as_ledger_unreadable (detail, since)
        | Patchbay_goal_producer.Pass_raised detail ->
            goal_producer_as_pass_raised (detail, since))
    | Patchbay_goal_producer.Unreadable detail ->
        goal_producer_as_unreadable detail
  in
  let code_source_state_typ = Schema.enum "PatchbayCodeSourceState"
      ~values:[Schema.enum_value "WAITING_ON_SOURCE" ~value:Code_source_waiting;
               Schema.enum_value "UNATTESTABLE" ~value:Code_source_unattestable] in
  let code_source_typ = Schema.obj "PatchbayCodeSourceHold" ~fields:[
      Schema.field "eventId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
        ~resolve:(fun _ (row:code_source_view) -> row.code_event_id);
      Schema.field "turnRef" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
        ~resolve:(fun _ (row:code_source_view) -> row.code_turn_ref);
      Schema.field "keeperName" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
        ~resolve:(fun _ (row:code_source_view) -> row.code_keeper_name);
      Schema.field "state" ~typ:(Schema.non_null code_source_state_typ) ~args:Arg.[]
        ~resolve:(fun _ (row:code_source_view) -> row.code_state);
      Schema.field "reasons" ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string))) ~args:Arg.[]
        ~resolve:(fun _ (row:code_source_view) -> row.code_reasons)] in
  let pending_delivery_typ = Graphql_patchbay_delivery.make_type () in
  let snapshot_typ =
    Schema.obj "PatchbaySnapshot"
      ~fields:
        [ Schema.field "groups"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null group_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.groups)
        ; Schema.field "refusedGroups"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null refused_file_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.refused_groups)
        ; Schema.field "unresolvedKeepers"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null unresolved_keeper_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.unresolved_keepers)
        ; Schema.field "patches"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null patch_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.patches)
        ; Schema.field "refusedPatches"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null refused_file_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.refused_patches)
        ; Schema.field "templates"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null template_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.templates)
        ; Schema.field "refusedTemplates"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null refused_file_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.refused_templates)
        ; Schema.field "availableTools"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null tool_port_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.available_tools)
        ; Schema.field "availableAddons"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null addon_port_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.available_addons)
        ; Schema.field "refusedAddons"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null refused_file_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.refused_addons)
        ; Schema.field "outJacks"
            ~typ:out_jack_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.out_jacks)
        ; Schema.field "goalThroughput"
            ~typ:(Schema.non_null goal_throughput_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.goal_throughput)
        ; Schema.field "state"
            ~typ:(Schema.non_null patchbay_state_read_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) ->
              patchbay_state_as_read s.state_load)
        ; Schema.field "goalProducerHold"
            ~typ:goal_producer_hold_typ
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) ->
              Option.map goal_producer_hold s.goal_producer)
        ; Schema.field "codeSourceHolds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null code_source_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s:snapshot_view) -> s.code_sources)
        ; Schema.field "pendingDeliveries"
            ~typ:(Schema.list (Schema.non_null pending_delivery_typ))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) ->
              Option.map Patchbay_engine.pending_deliveries s.delivery_state)
        ; Schema.field "configuredKeeperNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.configured_keeper_names)
        ; Schema.field "aiCoverAvailable"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.ai_cover_available)
        ]
  in
  (* Mutation union member object types *)
  let save_patch_success_typ =
    Schema.obj "SavePatchSuccess"
      ~fields:
        [ Schema.field "patch"
            ~typ:(Schema.non_null patch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : patch_view) -> p)
        ]
  in
  let patch_validation_failure_typ =
    Schema.obj "PatchValidationFailure"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let patch_authority_denied_typ =
    Schema.obj "PatchAuthorityDenied"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let save_patch_result_typ : (ctx, [ `SavePatchResult ]) Schema.abstract_typ =
    Schema.union "SavePatchResult"
  in
  let save_patch_as_success =
    Schema.add_type save_patch_result_typ save_patch_success_typ
  in
  let save_patch_as_validation_failure =
    Schema.add_type save_patch_result_typ patch_validation_failure_typ
  in
  let save_patch_as_authority_denied =
    Schema.add_type save_patch_result_typ patch_authority_denied_typ
  in
  let patch_already_exists_typ =
    Schema.obj "PatchAlreadyExists"
      ~doc:
        "A save with createOnly found a patch file that already holds the id. \
         Nothing was written."
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let save_patch_as_already_exists =
    Schema.add_type save_patch_result_typ patch_already_exists_typ
  in
  let patch_storage_failure_typ =
    Schema.obj "PatchStorageFailure"
      ~doc:
        "The server's disk failed at one step: creating or reading its \
         configuration directory, locking or reading the patches directory, \
         reading the stored patch file, creating the patches directory, \
         writing the patch file or removing it. The patch file is as it was; \
         a patches directory created before a failed write stays. Steps \
         before the TOML is parsed fail before the request is checked. Only \
         the operator reads the system error; other writers read the step \
         and the patch id."
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let save_patch_as_storage_failure =
    Schema.add_type save_patch_result_typ patch_storage_failure_typ
  in
  let delete_patch_success_typ =
    Schema.obj "DeletePatchSuccess"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let patch_not_found_typ =
    Schema.obj "PatchNotFound"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let delete_patch_result_typ :
      (ctx, [ `DeletePatchResult ]) Schema.abstract_typ =
    Schema.union "DeletePatchResult"
  in
  let delete_patch_as_success =
    Schema.add_type delete_patch_result_typ delete_patch_success_typ
  in
  let delete_patch_as_not_found =
    Schema.add_type delete_patch_result_typ patch_not_found_typ
  in
  let delete_patch_as_authority_denied =
    Schema.add_type delete_patch_result_typ patch_authority_denied_typ
  in
  let delete_patch_as_validation_failure =
    Schema.add_type delete_patch_result_typ patch_validation_failure_typ
  in
  let delete_patch_as_storage_failure =
    Schema.add_type delete_patch_result_typ patch_storage_failure_typ
  in
  let save_keeper_group_success_typ =
    Schema.obj "SaveKeeperGroupSuccess"
      ~fields:
        [ Schema.field "group"
            ~typ:(Schema.non_null group_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : group_view) -> g)
        ]
  in
  let keeper_group_validation_failure_typ =
    Schema.obj "KeeperGroupValidationFailure"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let save_keeper_group_result_typ :
      (ctx, [ `SaveKeeperGroupResult ]) Schema.abstract_typ =
    Schema.union "SaveKeeperGroupResult"
  in
  let save_group_as_success =
    Schema.add_type save_keeper_group_result_typ save_keeper_group_success_typ
  in
  let save_group_as_validation_failure =
    Schema.add_type save_keeper_group_result_typ
      keeper_group_validation_failure_typ
  in
  let delete_keeper_group_success_typ =
    Schema.obj "DeleteKeeperGroupSuccess"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let keeper_group_not_found_typ =
    Schema.obj "KeeperGroupNotFound"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let group_has_members_typ =
    Schema.obj "GroupHasMembers"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : group_has_members_view) -> c.conflict_group_id)
        ; Schema.field "members"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : group_has_members_view) -> c.conflict_members)
        ]
  in
  let delete_keeper_group_result_typ :
      (ctx, [ `DeleteKeeperGroupResult ]) Schema.abstract_typ =
    Schema.union "DeleteKeeperGroupResult"
  in
  let delete_group_as_success =
    Schema.add_type delete_keeper_group_result_typ
      delete_keeper_group_success_typ
  in
  let delete_group_as_not_found =
    Schema.add_type delete_keeper_group_result_typ keeper_group_not_found_typ
  in
  let delete_group_as_has_members =
    Schema.add_type delete_keeper_group_result_typ group_has_members_typ
  in
  let delete_group_as_validation_failure =
    Schema.add_type delete_keeper_group_result_typ
      keeper_group_validation_failure_typ
  in
  let set_keeper_group_success_typ =
    Schema.obj "SetKeeperGroupSuccess"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : set_group_success_view) ->
              v.assigned_keeper_name)
        ; Schema.field "groupId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (v : set_group_success_view) ->
              v.assigned_group_id)
        ]
  in
  let keeper_profile_not_found_typ =
    Schema.obj "KeeperProfileNotFound"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (keeper_name : string) -> keeper_name)
        ]
  in
  let set_keeper_group_result_typ :
      (ctx, [ `SetKeeperGroupResult ]) Schema.abstract_typ =
    Schema.union "SetKeeperGroupResult"
  in
  let set_group_as_success =
    Schema.add_type set_keeper_group_result_typ set_keeper_group_success_typ
  in
  let set_group_as_not_found =
    Schema.add_type set_keeper_group_result_typ keeper_group_not_found_typ
  in
  let set_group_as_profile_not_found =
    Schema.add_type set_keeper_group_result_typ keeper_profile_not_found_typ
  in
  let set_group_as_validation_failure =
    Schema.add_type set_keeper_group_result_typ
      keeper_group_validation_failure_typ
  in
  let generate_lane_cover_success_typ =
    Schema.obj "GenerateLaneCoverSuccess"
      ~fields:
        [ Schema.field "coverUrl"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : generate_cover_success_view) -> v.cover_url)
        ; Schema.field "runtimeId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : generate_cover_success_view) -> v.runtime_id)
        ]
  in
  let lane_cover_generator_unavailable_typ =
    Schema.obj "LaneCoverGeneratorUnavailable"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let lane_cover_validation_failure_typ =
    Schema.obj "LaneCoverValidationFailure"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let generate_lane_cover_result_typ :
      (ctx, [ `GenerateLaneCoverResult ]) Schema.abstract_typ =
    Schema.union "GenerateLaneCoverResult"
  in
  let generate_cover_as_success =
    Schema.add_type generate_lane_cover_result_typ
      generate_lane_cover_success_typ
  in
  let generate_cover_as_unavailable =
    Schema.add_type generate_lane_cover_result_typ
      lane_cover_generator_unavailable_typ
  in
  let generate_cover_as_validation_failure =
    Schema.add_type generate_lane_cover_result_typ
      lane_cover_validation_failure_typ
  in
  let query_field =
    Schema.io_field "patchbay"
      ~typ:(Schema.non_null snapshot_typ)
      ~args:Arg.[]
      ~resolve:(fun info () ->
        match authorize_read info.ctx with
        | Error msg -> Error msg
        | Ok (config, access) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   load_snapshot ~config ~access)))
  in
  let dock_fields =
    Graphql_patchbay_dock.make_fields ~patch_typ
      ~invalid_draft_typ:patch_validation_failure_typ
      ~dock:(fun ctx drop ->
        match authorize_dock ctx with
        | Error msg -> Error msg
        | Ok (config, access, caller, reader) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   dock_patch ~config ~access ~caller ~reader drop)))
      ~check_targets:(fun ctx drag ->
        match authorize_dock_targets ctx with
        | Error msg -> Error msg
        | Ok (config, access, caller) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   dock_targets ~config ~access ~caller drag)))
  in
  let draft_result_typ : (ctx, [ `PatchbayDraftResult ]) Schema.abstract_typ =
    Schema.union "PatchbayDraftResult"
  in
  let draft_view_typ : (ctx, patch_view option) Schema.typ =
    Schema.obj "PatchbayDraftView"
      ~doc:"The unsaved document as a patch. It is not stored."
      ~fields:
        [ Schema.field "patch"
            ~typ:(Schema.non_null patch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (patch : patch_view) -> patch)
        ]
  in
  let draft_as_view = Schema.add_type draft_result_typ draft_view_typ in
  let draft_as_validation_failure =
    Schema.add_type draft_result_typ patch_validation_failure_typ
  in
  let draft_field =
    Schema.io_field "patchbayDraft"
      ~doc:
        "The editor's unsaved patch document as a patch, with its cards on \
         their stages and its cables routed. Nothing is stored."
      ~typ:(Schema.non_null draft_result_typ)
      ~args:
        Arg.
          [ arg "patchId" ~typ:(non_null string)
          ; arg "toml" ~typ:(non_null string)
          ]
      ~resolve:(fun info () patch_id toml ->
        match authorize_draft info.ctx with
        | Error msg -> Error msg
        | Ok (config, access) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   match view_draft ~config ~access { patch_id; toml } with
                   | Ok patch -> draft_as_view patch
                   | Error reason -> draft_as_validation_failure reason)))
  in
  let reseat_field =
    Schema.io_field "patchbayReseat"
      ~doc:
        "The editor's unsaved patch document with another module in a seat it \
         names: every cable end, mounted entry, bay pin, gate and filter that \
         named the seat names the occupant. Both are module addresses, such \
         as keeper:coordinator. Nothing is stored."
      ~typ:(Schema.non_null draft_result_typ)
      ~args:
        Arg.
          [ arg "patchId" ~typ:(non_null string)
          ; arg "toml" ~typ:(non_null string)
          ; arg "seat" ~typ:(non_null string)
          ; arg "occupant" ~typ:(non_null string)
          ]
      ~resolve:(fun info () patch_id toml seat occupant ->
        match authorize_reseat info.ctx with
        | Error msg -> Error msg
        | Ok (config, access) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   match
                     reseat_draft ~config ~access ~seat ~occupant
                       { patch_id; toml }
                   with
                   | Ok patch -> draft_as_view patch
                   | Error reason -> draft_as_validation_failure reason)))
  in
  let mutation_fields =
    [ Schema.io_field "savePatch"
        ~typ:(Schema.non_null save_patch_result_typ)
        ~args:
          Arg.
            [ arg "id" ~typ:(non_null string)
            ; arg "toml" ~typ:(non_null string)
            ; arg "createOnly"
                ~doc:
                  "True for a patch that was never saved: the save is refused \
                   with PatchAlreadyExists when a patch file already holds \
                   the id, readable or not. Left out or false, the save \
                   replaces the patch with this id."
                ~typ:bool
            ]
        ~resolve:(fun info () id toml create_only ->
          match authorize_patch_write info.ctx with
          | Error msg -> Error msg
          | Ok (config, caller, access) ->
              let create_only = Option.value create_only ~default:false in
              let outcome =
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () ->
                    save_patch ~config ~caller ~access ~create_only ~id ~toml)
              in
              Ok
                (match outcome with
                | Save_patch_ok patch ->
                    announce_stored ();
                    save_patch_as_success patch
                | Save_patch_validation_failure reason ->
                    save_patch_as_validation_failure reason
                | Save_patch_authority_denied reason ->
                    save_patch_as_authority_denied reason
                | Save_patch_already_exists taken_id ->
                    save_patch_as_already_exists taken_id
                | Save_patch_storage_failure failure ->
                    save_patch_as_storage_failure
                      (storage_failure_reason ~mutation:"savePatch" ~caller
                         ~outcome:`Saved failure)))
    ; Schema.io_field "deletePatch"
        ~typ:(Schema.non_null delete_patch_result_typ)
        ~args:Arg.[ arg "id" ~typ:(non_null string) ]
        ~resolve:(fun info () id ->
          match authorize_patch_delete info.ctx with
          | Error msg -> Error msg
          | Ok (config, caller) ->
              let outcome =
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () -> delete_patch ~config ~caller ~id)
              in
              Ok
                (match outcome with
                | Delete_patch_ok deleted_id ->
                    announce_stored ();
                    delete_patch_as_success deleted_id
                | Delete_patch_not_found missing_id ->
                    delete_patch_as_not_found missing_id
                | Delete_patch_authority_denied reason ->
                    delete_patch_as_authority_denied reason
                | Delete_patch_validation_failure reason ->
                    delete_patch_as_validation_failure reason
                | Delete_patch_storage_failure failure ->
                    delete_patch_as_storage_failure
                      (storage_failure_reason ~mutation:"deletePatch" ~caller
                         ~outcome:`Deleted failure)))
    ; Schema.io_field "saveKeeperGroup"
        ~typ:(Schema.non_null save_keeper_group_result_typ)
        ~args:
          Arg.
            [ arg "id" ~typ:(non_null string)
            ; arg "name" ~typ:(non_null string)
            ; arg "description" ~typ:(non_null string)
            ; arg "instructions" ~typ:(non_null string)
            ; arg "goals" ~typ:(non_null (list (non_null string)))
            ; arg "createOnly" ~typ:bool
                ~doc:"Refuse to replace any existing group file. Omit or pass false to edit a group."
            ]
        ~resolve:(fun info () id name description instructions goals create_only ->
          match authorize_group_write info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              let outcome =
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () ->
                    save_keeper_group ~config ~create_only:(Option.value create_only ~default:false)
                      ~id ~name ~description
                      ~instructions ~goals)
              in
              (match outcome with
              | Save_group_ok group ->
                  announce_stored ();
                  Ok (save_group_as_success group)
              | Save_group_validation_failure reason ->
                  Ok (save_group_as_validation_failure reason)
              | Save_group_created_sync_failed reason ->
                  announce_stored ();
                  Log.Keeper.warn "group %s created, directory sync failed: %s" id reason;
                  Error "Group created but directory sync failed. Refresh the group list."))
    ; Schema.io_field "deleteKeeperGroup"
        ~typ:(Schema.non_null delete_keeper_group_result_typ)
        ~args:Arg.[ arg "id" ~typ:(non_null string) ]
        ~resolve:(fun info () id ->
          match authorize_group_delete info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              let outcome =
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () -> delete_keeper_group ~config ~id)
              in
              Ok
                (match outcome with
                | Delete_group_ok deleted_id ->
                    announce_stored ();
                    delete_group_as_success deleted_id
                | Delete_group_not_found missing_id ->
                    delete_group_as_not_found missing_id
                | Delete_group_has_members conflict ->
                    delete_group_as_has_members conflict
                | Delete_group_validation_failure reason ->
                    delete_group_as_validation_failure reason))
    ; Schema.io_field "setKeeperGroup"
        ~typ:(Schema.non_null set_keeper_group_result_typ)
        ~args:
          Arg.
            [ arg "keeperName" ~typ:(non_null string)
            ; arg "groupId" ~typ:string
            ]
        ~resolve:(fun info () keeper_name group_id ->
          match authorize_keeper_group_assign info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              let outcome =
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () ->
                    set_keeper_group ~config ~keeper_name ~group_id)
              in
              Ok
                (match outcome with
                | Set_group_ok view ->
                    (* The seat write invalidated the Keeper declaration
                       snapshots, and that invalidation announced it. *)
                    set_group_as_success view
                | Set_group_not_found missing_id ->
                    set_group_as_not_found missing_id
                | Set_group_profile_not_found missing_keeper ->
                    set_group_as_profile_not_found missing_keeper
                | Set_group_validation_failure reason ->
                    set_group_as_validation_failure reason))
    ; Schema.io_field "generateLaneCover"
        ~typ:(Schema.non_null generate_lane_cover_result_typ)
        ~args:
          Arg.
            [ arg "archetype" ~typ:lane_archetype_arg_typ
            ; arg "title" ~typ:(non_null string)
            ; arg "topic" ~typ:string
            ]
        ~resolve:(fun info () archetype title topic ->
          match authorize_cover_generate info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              (* Runs on the caller Eio fiber because Eio.Switch.run + net/clock
                 require an active Eio context; non-Eio callers return
                 LaneCoverGeneratorUnavailable gracefully. *)
              Ok
                (match generate_lane_cover ~config ~title ~archetype ~topic with
                | Generate_cover_ok view -> generate_cover_as_success view
                | Generate_cover_unavailable reason ->
                    generate_cover_as_unavailable reason
                | Generate_cover_validation_failure reason ->
                    generate_cover_as_validation_failure reason))
    ]
  in
  ((query_field :: dock_fields) @ [ draft_field; reseat_field ], mutation_fields)
