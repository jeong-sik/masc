open Masc_tui_core
open Masc_tui_protocol

module String_map = Map.Make (String)
module String_set = Set.Make (String)
module Connector_names_map = Map.Make (struct
  type t = string * Wire_connectors.connector_name_scope
  let compare = Stdlib.compare
end)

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

type preset_restore =
  | Restore_asked
  | Restore_sent
  | Restore_failed of string
  | Restore_unknown of string
  | Restore_done of Wire_presets.preset_restore_report

(* The picture the screen route last answered for a machine view (#49804).
   The stream announces frames; the picture is read after each announcement. *)
type machine_screen =
  | Screen_waiting
  | Screen_shown of Masc_tui_term.Png_decode.rgba_image
  | Screen_failed of string

(* One screen read runs at a time. A frame announced while it runs asks for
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

(* Model.next_modal_submission_id allocates strictly positive numbers. *)
let action_refresh_id = 0

type action_progress = Awaiting_receipt of int option | Acknowledged | Uncertain_result

type pending_action = {
  worker : string;
  request : string;
  input : Agent_core_sha256.t;
  progress : action_progress;
}

type action_intent =
  | Submit_action
  | Check_action of { worker : string; request : string }
  | Report_checked_action of { worker : string; request : string }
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
  setup_login_auth_url : External_url.t option;
  setup_login_device_code : string option;
  setup_login_stream_lost : bool;
  setup_login_pending_input : int option;
  setup_login_cancelling : bool;
  setup_login_input_ready : bool;
  setup_login_output_lines : string list;
  setup_login_attempt : int;
      (* The number of the latest login start this TUI sent. A login stream's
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
  models : Models_store.t;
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

let without_logs = function
  | Logs `Current -> Installations
  | Logs `History -> History
  | (Installations | History | Browser | Catalog) as view -> view

let equal_tools_subview a b =
  match a, b with
  | Tools_usage_calls, Tools_usage_calls
  | Tools_catalog_tree, Tools_catalog_tree
  | Tools_keeper_skills, Tools_keeper_skills
  | Tools_quality_gate, Tools_quality_gate
  | Tools_prompts_presets, Tools_prompts_presets ->
      true
  | ( Tools_usage_calls
    , ( Tools_catalog_tree
      | Tools_keeper_skills
      | Tools_quality_gate
      | Tools_prompts_presets ) )
  | ( Tools_catalog_tree
    , ( Tools_usage_calls
      | Tools_keeper_skills
      | Tools_quality_gate
      | Tools_prompts_presets ) )
  | ( Tools_keeper_skills
    , ( Tools_usage_calls
      | Tools_catalog_tree
      | Tools_quality_gate
      | Tools_prompts_presets ) )
  | ( Tools_quality_gate
    , ( Tools_usage_calls
      | Tools_catalog_tree
      | Tools_keeper_skills
      | Tools_prompts_presets ) )
  | ( Tools_prompts_presets
    , ( Tools_usage_calls
      | Tools_catalog_tree
      | Tools_keeper_skills
      | Tools_quality_gate ) ) ->
      false

let equal_prompts_presets_section a b =
  match (a, b) with
  | Sec_prompts, Sec_prompts
  | Sec_presets, Sec_presets
  | Sec_async_requests, Sec_async_requests ->
      true
  | Sec_prompts, (Sec_presets | Sec_async_requests)
  | Sec_presets, (Sec_prompts | Sec_async_requests)
  | Sec_async_requests, (Sec_prompts | Sec_presets) ->
      false

let empty =
  {
    active_tab = Nav.Runtime_models;
    usage_windows = Observed.unreported;
    keeper_costs = Observed.unreported;
    efficiency = Observed.unreported;
    models_metrics = Observed.unreported;
    runtime_metrics = Observed.unreported;
    runtime_resolved = Observed.unreported;
    reliability_scorecard = Observed.unreported;
    setup_inventory = Observed.unreported;
    setup_login = None;
    setup_login_auth_url = None;
    setup_login_device_code = None;
    setup_login_stream_lost = false;
    setup_login_pending_input = None;
    setup_login_cancelling = false;
    setup_login_input_ready = false;
    setup_login_output_lines = [];
    setup_login_attempt = 0;
    exact_lane_runs = Observed.unreported;
    exact_run_detail = Observed.absent;
    patchbay_runs = Observed.unreported;
    addon_declaration_doc = Observed.absent;
    pending_addon_decl_path = None;
    addon_last_action_receipt = Observed.absent;
    addon_slice = Observed.absent;
    study_session = Study_session.empty;
    addon_pending_actions = [];
    addon_action_visit = None;
    addon_operator_preview = None;
    browser_scene = Observed.absent;
    browser_screenshot = Observed.absent;
    browser_last_receipt = Observed.absent;
    models = Models_store.empty;
    tool_usage = Tool_usage.empty;
    tools_dashboard = Tool_dashboard.empty;
    tool_quality = Observed.unreported;
    tool_quality_absent = false;
    gate_tool_events = Observed.unreported;
    gate_tool_events_absent = false;
    keeper_waiting_inventory = Observed.absent;
    keeper_waiting_inventory_absent_keepers = String_set.empty;
    keeper_board_attention_status = String_map.empty;
    mcp_tools_list = Observed.unreported;
    mcp_call_result = Observed.absent;
    mcp_call_form = None;
    mcp_next_rpc_id = 1;
    skills = Observed.unreported;
    skill_editor_sources = Observed.unreported;
    skill_editor_sources_absent = false;
    skill_editor_sources_auth_denied = false;
    skill_editor_loaded = Observed.absent;
    skill_editor_preview = Observed.absent;
    last_skill_write = None;
    skill_selected_index = 0;
    skill_scroll_offset = 0;
    async_requests = Observed.unreported;
    async_requests_absent = false;
    async_requests_auth_denied = false;
    prompts_catalog = Observed.unreported;
    prompts_absent = false;
    presets_listing = Observed.unreported;
    presets_absent = false;
    presets_auth_denied = false;
    pending_preset_select = None;
    preset_detail = Observed.absent;
    preset_restore = None;
    pp_customized_only = true;
    pp_section = Sec_prompts;
    pp_selected_index = 0;
    pp_scroll_offset = 0;
    tools_subview = Tools_usage_calls;
    tools_surface_keeper_idx = 0;
    tools_catalog_selected_index = 0;
    tools_catalog_scroll_offset = 0;
    connectors = Observed.unreported;
    connector_generation = 0;
    connector_names = Connector_names_map.empty;
    browser_lane = Observed.unreported;
    browser_tabs = String_map.empty;
    pending_tab_reads = String_map.empty;
    next_tab_read = 0;
    lane_addons = Observed.unreported;
    machine_view = None;
    next_machine_view_id = 0;
    lane_addon_asks = Observed.unreported;
    addon_view = Installations;
    current_cursor = None;
    history_cursor = None;
    addon_history = Observed.unreported;
    addon_detail = None;
    addon_package_catalog = Observed.unreported;
    addon_catalog_selected_index = 0;
    addon_catalog_scroll_offset = 0;
    addon_package_preview = Observed.absent;
    mcp_clients = Observed.unreported;
    keeper_companies = String_map.empty;
    selected_index = 0;
    scroll_offset = 0;
    connector_selected_index = 0;
    connector_scroll_offset = 0;
    connector_binding_selected_index = 0;
    connector_binding_scroll_offset = 0;
    mcp_client_selected_index = 0;
    mcp_client_scroll_offset = 0;
    addon_selected_index = 0;
    addon_scroll_offset = 0;
    browser_client_selected_index = 0;
    browser_client_scroll_offset = 0;
    browser_tab_selected_index = 0;
    browser_tab_scroll_offset = 0;
    browser_right_focus = `Clients;
    detail_scroll_offset = 0;
    filter_query = "";
  }
let set_tools_subview tools_subview t =
  {
    t with
    tools_subview;
    scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let set_prompts_presets_section pp_section t =
  {
    t with
    pp_section;
    pp_selected_index = 0;
    pp_scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let set_tab active_tab t =
  {
    t with
    active_tab;
    addon_view = Installations;
    current_cursor = None;
    history_cursor = None;
    addon_detail = None;
    pending_addon_decl_path = None;
    selected_index = 0;
    scroll_offset = 0;
    connector_selected_index = 0;
    connector_scroll_offset = 0;
    connector_binding_selected_index = 0;
    connector_binding_scroll_offset = 0;
    mcp_client_selected_index = 0;
    mcp_client_scroll_offset = 0;
    tools_catalog_selected_index = 0;
    tools_catalog_scroll_offset = 0;
    skill_selected_index = 0;
    skill_scroll_offset = 0;
    pp_selected_index = 0;
    pp_scroll_offset = 0;
    addon_selected_index = 0;
    addon_scroll_offset = 0;
    browser_client_selected_index = 0;
    browser_client_scroll_offset = 0;
    browser_tab_selected_index = 0;
    browser_tab_scroll_offset = 0;
    browser_right_focus = `Clients;
    detail_scroll_offset = 0;
  }

let reset_detail_scroll t = { t with detail_scroll_offset = 0 }
