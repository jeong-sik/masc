(** What the Runtime destination has read, and where the operator stands in each of its tabs. *)

open Masc_tui_core
open Masc_tui_protocol

module String_map : Map.S with type key = string

module String_set : Set.S with type elt = string

module Connector_names_map : Map.S with type key = string * Wire_connectors.connector_name_scope

type tools_subview =
  | Tools_usage_calls
  | Tools_catalog_tree
  | Tools_keeper_skills
  | Tools_quality_gate
  | Tools_prompts_presets

type prompts_presets_section =
  | Sec_prompts
  | Sec_presets
  | Sec_async_requests

(** What the detail of a preset says of restoring it, beside what it holds. *)
type preset_restore =
  | Restore_asked  (** One more [a] in the detail restores it. *)
  | Restore_sent  (** No other restore goes out before its answer comes. *)
  | Restore_failed of string  (** It was not restored, and why. *)
  | Restore_unknown of string
      (** Nothing says whether it was restored, and what came in place of an
          answer. *)
  | Restore_done of Wire_presets.preset_restore_report

(** The picture the screen route last answered for a machine view (#49804).
    The stream announces frames; the picture is read after each announcement. *)
type machine_screen =
  | Screen_waiting
  | Screen_shown of Masc_tui_term.Png_decode.rgba_image
  | Screen_failed of string

(** One screen read runs at a time. A frame announced while it runs asks for
    one more read when it returns, so the last announcement is always read. *)
type machine_screen_read =
  | Screen_idle
  | Screen_reading of { again : bool }

type machine_view = {
  subscription : Wire_machine_stream.subscription;
  instance_id : string;
  publication : Wire_machine_stream.publication option;
  screen : machine_screen;
  screen_read : machine_screen_read;
}

type addon_view = Installations | History | Catalog | Browser | Logs of [ `Current | `History ]

type addon_cursor = {
  row_key : [ `Declaration of string | `Worker of string | `Record of string | `Issue of string ];
  screen_row : int;
}

type addon_detail =
  | Impact of Wire_addon_impact.target * Wire_addon_impact.t Observed.t
  | Journal of Wire_addon_impact.log_target * Wire_addon_impact.logs Observed.t

type skill_write = {
  submission_id : int;
  status : Wire_skills.skill_write_status;
}

val action_refresh_id : int
(** A read from the rack refresh. It may settle a failed lookup's notice,
    but can never submit, resume or close an editor. *)

type action_progress = Awaiting_receipt of int option | Acknowledged | Uncertain_result
(** Only the original POST can rule out admission by returning a refusal.
    Its submission number is discarded when a recovery POST is sent. *)

type pending_action = {
  worker : string;
  request : string;
  input : Agent_core_sha256.t;
  progress : action_progress;
}

type action_intent =
  | Submit_action
  | Check_action of { worker : string; request : string }
      (** A manual status read has no continuation. A definitive receipt
          for this tracked address may answer it before its own GET. *)
  | Report_checked_action of { worker : string; request : string }
      (** After a failed foreground read, the POST or a later receipt may
          still report the result. Waiting for this address alone cannot
          start a submission. A new action or status request supersedes it. *)
  | Repeat_action of {
      previous : pending_action;
      expected_incarnation : string;
      action : Yojson.Safe.t;
      from_form : bool;
    }

type t = {
  active_tab : Nav.runtime_tab;
  usage_windows : Wire_account_usage.provider_usage_windows Observed.t;
  keeper_costs : Wire_keeper_costs.keeper_costs_window Observed.t;
  efficiency : Wire_keeper_efficiency.efficiency_month Observed.t;
  models_metrics : Wire_model_metrics.models_metrics_snapshot Observed.t;
  runtime_metrics : Wire_runtime_metrics.runtime_metrics_snapshot Observed.t;
  runtime_resolved : Wire_runtime_resolved.runtime_resolved_snapshot Observed.t;
  reliability_scorecard : Wire_reliability_scorecard.scorecard Observed.t;
  setup_inventory : Wire_setup_inventory.setup_inventory Observed.t;
  setup_login : Wire_setup_login.setup_login_receipt option;
      (** The latest receipt of the login that this person started or polled. *)
  setup_login_auth_url : External_url.t option;
  setup_login_device_code : string option;
  setup_login_stream_lost : bool;
  setup_login_pending_input : int option;
  setup_login_cancelling : bool;
  setup_login_input_ready : bool;
  setup_login_output_lines : string list;
  setup_login_attempt : int;
      (** The number of the latest login start this TUI sent. A login stream's
         receipts, output and input acks count only while they carry it, so a
         stream the user left behind cannot rewrite the login now shown. *)
  exact_lane_runs : Wire_lane_runs.exact_lane_run list Observed.t;
  exact_run_detail : (string * Wire_lane_runs.exact_lane_run_detail) Observed.t;
  patchbay_runs : Wire_patchbay_runs.snapshot Observed.t;
  addon_declaration_doc :
    (string * Wire_lane_addons.addon_declaration_document) Observed.t;
  pending_addon_decl_path : (string * int) option;
  addon_last_action_receipt : Wire_lane_addons.addon_action_receipt Observed.t;
  addon_slice : Wire_lane_addons.addon_slice_snapshot Observed.t;
  study_session : Study_session.t;
  addon_pending_actions : pending_action list;
  addon_action_visit : (int * action_intent) option;
  addon_operator_preview : (string * string * string) option;
  browser_scene : Wire_browser_lane.browser_scene_snapshot Observed.t;
  browser_screenshot : Wire_browser_lane.browser_screenshot_meta Observed.t;
  browser_last_receipt : Wire_browser_lane.browser_op_receipt Observed.t;
  models : Models_store.t;  (** The Models screen. *)
  tool_usage : Tool_usage.t;
  tools_dashboard : Tool_dashboard.t;
  tool_quality : Wire_tool_quality.tool_quality_snapshot Observed.t;
  tool_quality_absent : bool;
  gate_tool_events : Wire_gate.gate_tool_events_snapshot Observed.t;
  gate_tool_events_absent : bool;
  keeper_waiting_inventory :
    (string * Wire_keeper_waiting.keeper_waiting_inventory) Observed.t;
  keeper_waiting_inventory_absent_keepers : String_set.t;
  keeper_board_attention_status :
    Wire_board_attention.board_attention_status Observed.t String_map.t;
      (** Per-Keeper Board-attention status read, keyed by Keeper name so one
          Keeper's value or failure never hides or impersonates another's. *)
  mcp_tools_list : Wire_mcp_tools.mcp_tool_schema_entry list Observed.t;
  mcp_call_result : Wire_mcp_tools.mcp_tool_call_result Observed.t;
  mcp_call_form : (int * Nav.inline_action_kind) option;
  mcp_next_rpc_id : int;
  skills : Wire_skills.skills_snapshot Observed.t;
  skill_editor_sources : string list Observed.t;
  skill_editor_sources_absent : bool;
  skill_editor_sources_auth_denied : bool;
  skill_editor_loaded : (string * Wire_skills.skill_editor_loaded) Observed.t;
  skill_editor_preview : Wire_skills.skill_editor_preview Observed.t;
  last_skill_write : skill_write option;
  skill_selected_index : int;
  skill_scroll_offset : int;
  async_requests : Wire_async_requests.async_requests_snapshot Observed.t;
  async_requests_absent : bool;
  async_requests_auth_denied : bool;
  prompts_catalog : Wire_prompts.prompts_catalog Observed.t;
  prompts_absent : bool;
  presets_listing : Wire_presets.presets_listing Observed.t;
  presets_absent : bool;
  presets_auth_denied : bool;
  pending_preset_select : string option;
  preset_detail : (string * Wire_presets.preset_detail) Observed.t;
  preset_restore : (string * preset_restore) option;
    (** The preset the last restore was of. After a step nothing is asked unless
        {!Pane_focus.asks_to_restore_preset} holds. *)
  pp_customized_only : bool;
  pp_section : prompts_presets_section;
  pp_selected_index : int;
  pp_scroll_offset : int;
  tools_subview : tools_subview;
  tools_surface_keeper_idx : int;
  tools_catalog_selected_index : int;
  tools_catalog_scroll_offset : int;
  connectors : Wire_connectors.connector_row list Observed.t;
  connector_generation : int;
  connector_names : Wire_connectors.connector_names_page Observed.t Connector_names_map.t;
  browser_lane : Wire_browser_lane.browser_lane_status Observed.t;
  browser_tabs : Wire_browser_lane.browser_tabs_response Observed.t String_map.t;
  pending_tab_reads : int String_map.t;
  next_tab_read : int;
  lane_addons : Wire_lane_addons.lane_addons_snapshot Observed.t;
  machine_view : machine_view option;
  next_machine_view_id : int;
  lane_addon_asks : Wire_lane_addons.lane_addon_ask_row list Observed.t;
  addon_view : addon_view;
  current_cursor : addon_cursor option;
  history_cursor : addon_cursor option;
  addon_history : Wire_lane_addons.addon_instance list Observed.t;
  addon_detail : addon_detail option;
  addon_package_catalog : Wire_lane_addon_packages.addon_package_catalog Observed.t;
  addon_catalog_selected_index : int;
  addon_catalog_scroll_offset : int;
  addon_package_preview :
    (string * Wire_lane_addon_packages.addon_package_preview) Observed.t;
  mcp_clients : Wire_mcp_clients.mcp_clients_snapshot Observed.t;
  keeper_companies : string String_map.t;
  selected_index : int;
  scroll_offset : int;
  connector_selected_index : int;
  connector_scroll_offset : int;
  connector_binding_selected_index : int;
      (** Row in the selected connector's binding list. *)
  connector_binding_scroll_offset : int;
  mcp_client_selected_index : int;
  mcp_client_scroll_offset : int;
  addon_selected_index : int;
  addon_scroll_offset : int;
  browser_client_selected_index : int;
  browser_client_scroll_offset : int;
  browser_tab_selected_index : int;
  browser_tab_scroll_offset : int;
  browser_right_focus : [ `Clients | `Tabs ];
  detail_scroll_offset : int;
  filter_query : string;
}

val without_logs : addon_view -> addon_view

val equal_tools_subview : tools_subview -> tools_subview -> bool

val set_tools_subview : tools_subview -> t -> t

val empty : t

val set_tab : Nav.runtime_tab -> t -> t

val reset_detail_scroll : t -> t

val equal_prompts_presets_section :
  prompts_presets_section -> prompts_presets_section -> bool

val set_prompts_presets_section : prompts_presets_section -> t -> t
