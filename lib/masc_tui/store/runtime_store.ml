open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_map = Map.Make (String)
module String_set = Set.Make (String)
module Connector_names_map = Map.Make (struct
  type t = string * Wire_runtime.connector_name_scope
  let compare = Stdlib.compare
end)

type fusion_draft = {
  keeper : string option;
  prompt : string;
  preset : string option;
  topology : Wire_runtime.fusion_topology option;
  web_tools : bool;
  submitting : bool;
}

type partitioned_accounts = {
  exhausted_and_credits : Wire_runtime.account_usage list;
  active_subscriptions : Wire_runtime.account_usage list;
  unreported : Wire_runtime.account_usage list;
}

type unusable_reason =
  | Unusable_missing_credential
  | Unusable_unconfigured
  | Unusable_credential_refused
  | Unusable_payment_refused
  | Unusable_exhausted_or_resting

type api_unreported_kind =
  | Api_local_runtime
  | Api_no_credential_required
  | Api_configured_unreported
  | Api_client_managed_unreported
  | Api_person_scoped
  | Api_spend_only

type account_usability =
  | Usable_credit
  | Usable_overage of { in_use : bool }
  | Usable_subscription
  | Usable_api_unreported of api_unreported_kind
  | Unusable of unusable_reason

type usability_partition = {
  usable_credits : Wire_runtime.account_usage list;
  usable_subscriptions : Wire_runtime.account_usage list;
  usable_api_ready : Wire_runtime.account_usage list;
  unusable : (Wire_runtime.account_usage * unusable_reason option) list;
}

type velocity_series_kind =
  | Velocity_tokens of (float * float * float) list
  | Velocity_calls_and_spend of (float * float * float option) list
  | Velocity_tool_calls_and_p95 of (float * float * float) list
  | Velocity_empty

type keeper_spend_row = {
  keeper : string;
  company : string;
  calls : int;
  turns : int;
  input_tokens : int;
  output_tokens : int;
  cache_paired_read_tokens : int option;
  cache_paired_input_tokens : int option;
  cache_hit_pct : float Observed.t;
  cost_usd : float;
  cost_complete : bool;
  cost_per_turn_usd : float option;
}

type company_spend_row = {
  company : string;
  keeper_count : int;
  calls : int;
  turns : int;
  cost_usd : float;
  cost_complete : bool;
}

type company_spend_group = {
  company : string;
  total_cost_usd : float;
  cost_complete : bool;
  members : keeper_spend_row list;
}

type tools_subview =
  | Tools_usage_calls
  | Tools_catalog_tree
  | Tools_keeper_skills
  | Tools_quality_gate
  | Tools_prompts_presets

type prompts_presets_section =
  | Sec_prompts
  | Sec_presets
  | Sec_params
  | Sec_async_requests

type tools_window =
  | Tools_win_24h
  | Tools_win_7d
  | Tools_win_14d

type tool_family_group = {
  family : string;
  tools : Wire_runtime.tool_catalog_entry list;
}

type tool_domain_group = {
  domain : string;
  families : tool_family_group list;
  total_calls : int;
}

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

(* A setup login the TUI started or polled, with whose login it is: its
   status, input and cancel go to the route that started it. *)
type setup_login = {
  login_owner : Wire_runtime.setup_login_owner;
  login_receipt : Wire_runtime.setup_login_receipt;
}

type t = {
  active_tab : Nav.runtime_tab;
  usage_windows : Wire_runtime.provider_usage_windows Observed.t;
  usage_history : Wire_runtime.provider_usage_history Observed.t;
  keeper_costs : Wire_runtime.keeper_costs_window Observed.t;
  efficiency : Wire_runtime.efficiency_month Observed.t;
  models_metrics : Wire_runtime.models_metrics_snapshot Observed.t;
  runtime_metrics : Wire_runtime.runtime_metrics_snapshot Observed.t;
  runtime_resolved : Wire_runtime.runtime_resolved_snapshot Observed.t;
  runtime_standings : Wire_runtime.runtime_standing String_map.t;
  runtime_standings_error : string option;
  runtime_config_raw : Wire_runtime.runtime_config_raw_meta Observed.t;
  setup_inventory : Wire_runtime.setup_inventory Observed.t;
  setup_login : setup_login option;
  setup_login_auth_url : string option;
  setup_login_device_code : string option;
  setup_login_input_ready : bool;
  setup_login_output_lines : string list;
  setup_login_attempt : int;
      (* The number of the latest login start this TUI sent. A login stream's
         receipts, output and input acks count only while they carry it, so a
         stream the user left behind cannot rewrite the login now shown. *)
  runtime_probe : Wire_runtime.runtime_probe_snapshot Observed.t;
  exact_lane_runs : Wire_runtime.exact_lane_run list Observed.t;
  lanes_inventory : Wire_runtime.lane_inventory_snapshot Observed.t;
  lanes_inventory_absent : bool;
  lanes_inventory_auth_denied : bool;
  standalone_lanes : Wire_runtime.standalone_lanes_snapshot Observed.t;
  standalone_lanes_absent : bool;
  standalone_lanes_auth_denied : bool;
  exact_run_detail : (string * Wire_runtime.exact_lane_run_detail) Observed.t;
  verification_runs : Wire_runtime.verifier_runs_snapshot Observed.t;
  goal_verification_runs : Wire_runtime.verifier_runs_snapshot Observed.t;
  runtime_raw_preview : Wire_runtime.runtime_raw_preview_result Observed.t;
  addon_declaration_doc :
    (string * Wire_runtime.addon_declaration_document) Observed.t;
  pending_addon_decl_path : string option;
  addon_last_action_receipt : Wire_runtime.addon_action_receipt Observed.t;
  addon_slice : Wire_runtime.addon_slice_snapshot Observed.t;
  addon_req_seq : int;
  browser_scene : (int * Wire_runtime.browser_scene_snapshot) Observed.t;
  browser_screenshot : (int * Wire_runtime.browser_screenshot_meta) Observed.t;
  browser_last_receipt : Wire_runtime.browser_op_receipt Observed.t;
  fusion_runs : Wire_runtime.fusion_run list Observed.t;
  fusion_replay : Wire_runtime.fusion_replay_status option;
  fusion_historical_evidence : Wire_runtime.fusion_historical_evidence list;
  fusion_detail : (string * Wire_runtime.fusion_run_detail) Observed.t;
  fusion_board_evidence : (string * Wire_runtime.fusion_evidence_post) Observed.t;
  fusion_config : Wire_runtime.fusion_config_options Observed.t;
  fusion_config_auth_denied : bool;
  fusion_launch_draft : fusion_draft;
  tool_series : Wire_runtime.tool_series Observed.t;
  tool_series_summary : Wire_runtime.tool_series_summary Observed.t;
  tool_detail_series : (string * Wire_runtime.tool_series_summary) Observed.t;
  tools_dashboard : Wire_runtime.tools_dashboard_snapshot Observed.t;
  tools_catalog : Wire_runtime.tool_summary list Observed.t;
  tool_quality : Wire_runtime.tool_quality_snapshot Observed.t;
  tool_quality_absent : bool;
  gate_tool_events : Wire_work.gate_tool_events_snapshot Observed.t;
  gate_tool_events_absent : bool;
  keeper_waiting_inventory :
    (string * Wire_runtime.keeper_waiting_inventory) Observed.t;
  keeper_waiting_inventory_absent_keepers : String_set.t;
  keeper_board_attention_status :
    Wire_runtime.board_attention_status Observed.t String_map.t;
  mcp_tools_list : Wire_runtime.mcp_tool_schema_entry list Observed.t;
  mcp_call_result : Wire_runtime.mcp_tool_call_result Observed.t;
  mcp_call_form : (int * Nav.inline_action_kind) option;
  mcp_next_rpc_id : int;
  skills : Wire_runtime.skills_snapshot Observed.t;
  skill_editor_sources : string list Observed.t;
  skill_editor_sources_absent : bool;
  skill_editor_sources_auth_denied : bool;
  skill_editor_tools : Wire_runtime.skill_authoring_tool list Observed.t;
  skill_editor_tools_absent : bool;
  skill_editor_tools_auth_denied : bool;
  skill_editor_loaded : (string * Wire_runtime.skill_editor_loaded) Observed.t;
  skill_editor_preview : Wire_runtime.skill_editor_preview Observed.t;
  skill_selected_index : int;
  skill_scroll_offset : int;
  async_requests : Wire_runtime.async_requests_snapshot Observed.t;
  async_requests_absent : bool;
  async_requests_auth_denied : bool;
  prompts_catalog : Wire_runtime.prompts_catalog Observed.t;
  prompts_absent : bool;
  presets_listing : Wire_runtime.presets_listing Observed.t;
  presets_absent : bool;
  presets_auth_denied : bool;
  pending_preset_select : string option;
  preset_detail : (string * Wire_runtime.preset_detail) Observed.t;
  runtime_params : Wire_runtime.runtime_params_snapshot Observed.t;
  runtime_params_absent : bool;
  pp_section : prompts_presets_section;
  pp_selected_index : int;
  pp_scroll_offset : int;
  tools_subview : tools_subview;
  tools_window : tools_window;
  tools_surface_keeper_idx : int;
  tools_catalog_selected_index : int;
  tools_catalog_scroll_offset : int;
  connectors : Wire_runtime.connector_row list Observed.t;
  connector_names : Wire_runtime.connector_names_page Observed.t Connector_names_map.t;
  browser_lane : Wire_runtime.browser_lane_status Observed.t;
  browser_tabs : Wire_runtime.browser_tabs_response Observed.t String_map.t;
  lane_addons : Wire_runtime.lane_addons_snapshot Observed.t;
  machine_view : machine_view option;
  next_machine_view_id : int;
  lane_addon_asks : Wire_runtime.lane_addon_ask_row list Observed.t;
  addon_catalog_mode : bool;
  addon_package_catalog : Wire_runtime.addon_package_catalog Observed.t;
  addon_catalog_selected_index : int;
  addon_catalog_scroll_offset : int;
  addon_package_preview :
    (string * Wire_runtime.addon_package_preview) Observed.t;
  mcp_clients : Wire_runtime.mcp_clients_snapshot Observed.t;
  keeper_companies : string String_map.t;
  show_outside_lane_probes : bool;
  show_unreported_accounts : bool;
  pending_lane_id : string option;
  selected_index : int;
  scroll_offset : int;
  quota_scroll_offset : int;
  fusion_selected_index : int;
  fusion_scroll_offset : int;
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
  | Sec_params, Sec_params
  | Sec_async_requests, Sec_async_requests ->
      true
  | Sec_prompts, (Sec_presets | Sec_params | Sec_async_requests)
  | Sec_presets, (Sec_prompts | Sec_params | Sec_async_requests)
  | Sec_params, (Sec_prompts | Sec_presets | Sec_async_requests)
  | Sec_async_requests, (Sec_prompts | Sec_presets | Sec_params) ->
      false

let equal_tools_window a b =
  match a, b with
  | Tools_win_24h, Tools_win_24h
  | Tools_win_7d, Tools_win_7d
  | Tools_win_14d, Tools_win_14d ->
      true
  | Tools_win_24h, (Tools_win_7d | Tools_win_14d)
  | Tools_win_7d, (Tools_win_24h | Tools_win_14d)
  | Tools_win_14d, (Tools_win_24h | Tools_win_7d) ->
      false

let tools_window_params = function
  | Tools_win_24h -> (`Hour, 24)
  | Tools_win_7d -> (`Day, 168)
  | Tools_win_14d -> (`Day, 336)

let tools_window_label = function
  | Tools_win_24h -> "24h"
  | Tools_win_7d -> "7d"
  | Tools_win_14d -> "14d"

let empty_fusion_draft =
  {
    keeper = None;
    prompt = "";
    preset = None;
    topology = None;
    web_tools = false;
    submitting = false;
  }

let empty =
  {
    active_tab = Nav.Runtime_quotas_credits;
    usage_windows = Observed.unreported;
    usage_history = Observed.unreported;
    keeper_costs = Observed.unreported;
    efficiency = Observed.unreported;
    models_metrics = Observed.unreported;
    runtime_metrics = Observed.unreported;
    runtime_resolved = Observed.unreported;
    runtime_standings = String_map.empty;
    runtime_standings_error = None;
    runtime_config_raw = Observed.unreported;
    setup_inventory = Observed.unreported;
    setup_login = None;
    setup_login_auth_url = None;
    setup_login_device_code = None;
    setup_login_input_ready = false;
    setup_login_output_lines = [];
    setup_login_attempt = 0;
    runtime_probe = Observed.unreported;
    exact_lane_runs = Observed.unreported;
    lanes_inventory = Observed.unreported;
    lanes_inventory_absent = false;
    lanes_inventory_auth_denied = false;
    standalone_lanes = Observed.unreported;
    standalone_lanes_absent = false;
    standalone_lanes_auth_denied = false;
    exact_run_detail = Observed.absent;
    verification_runs = Observed.unreported;
    goal_verification_runs = Observed.unreported;
    runtime_raw_preview = Observed.absent;
    addon_declaration_doc = Observed.absent;
    pending_addon_decl_path = None;
    addon_last_action_receipt = Observed.absent;
    addon_slice = Observed.absent;
    addon_req_seq = 1;
    browser_scene = Observed.absent;
    browser_screenshot = Observed.absent;
    browser_last_receipt = Observed.absent;
    fusion_runs = Observed.unreported;
    fusion_replay = None;
    fusion_historical_evidence = [];
    fusion_detail = Observed.absent;
    fusion_board_evidence = Observed.absent;
    fusion_config = Observed.unreported;
    fusion_config_auth_denied = false;
    fusion_launch_draft = empty_fusion_draft;
    tool_series = Observed.unreported;
    tool_series_summary = Observed.unreported;
    tool_detail_series = Observed.absent;
    tools_dashboard = Observed.unreported;
    tools_catalog = Observed.unreported;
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
    skill_editor_tools = Observed.unreported;
    skill_editor_tools_absent = false;
    skill_editor_tools_auth_denied = false;
    skill_editor_loaded = Observed.absent;
    skill_editor_preview = Observed.absent;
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
    runtime_params = Observed.unreported;
    runtime_params_absent = false;
    pp_section = Sec_prompts;
    pp_selected_index = 0;
    pp_scroll_offset = 0;
    tools_subview = Tools_usage_calls;
    tools_window = Tools_win_24h;
    tools_surface_keeper_idx = 0;
    tools_catalog_selected_index = 0;
    tools_catalog_scroll_offset = 0;
    connectors = Observed.unreported;
    connector_names = Connector_names_map.empty;
    browser_lane = Observed.unreported;
    browser_tabs = String_map.empty;
    lane_addons = Observed.unreported;
    machine_view = None;
    next_machine_view_id = 0;
    lane_addon_asks = Observed.unreported;
    addon_catalog_mode = false;
    addon_package_catalog = Observed.unreported;
    addon_catalog_selected_index = 0;
    addon_catalog_scroll_offset = 0;
    addon_package_preview = Observed.absent;
    mcp_clients = Observed.unreported;
    keeper_companies = String_map.empty;
    show_outside_lane_probes = false;
    show_unreported_accounts = false;
    pending_lane_id = None;
    selected_index = 0;
    scroll_offset = 0;
    quota_scroll_offset = 0;
    fusion_selected_index = 0;
    fusion_scroll_offset = 0;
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

let contains_ci = Store_scroll.contains_ci
let adjust_grouped_scroll = Store_scroll.adjust_grouped_scroll
let clamp_index = Store_scroll.clamp_index

let set_tools_subview tools_subview t =
  {
    t with
    tools_subview;
    scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let cycle_tools_subview t =
  let next =
    match t.tools_subview with
    | Tools_usage_calls -> Tools_catalog_tree
    | Tools_catalog_tree -> Tools_keeper_skills
    | Tools_keeper_skills -> Tools_quality_gate
    | Tools_quality_gate -> Tools_prompts_presets
    | Tools_prompts_presets -> Tools_usage_calls
  in
  set_tools_subview next t

let set_prompts_presets_section pp_section t =
  {
    t with
    pp_section;
    pp_selected_index = 0;
    pp_scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let cycle_prompts_presets_section ?(delta = 1) t =
  let next =
    if delta >= 0 then
      match t.pp_section with
      | Sec_prompts -> Sec_presets
      | Sec_presets -> Sec_params
      | Sec_params -> Sec_async_requests
      | Sec_async_requests -> Sec_prompts
    else
      match t.pp_section with
      | Sec_prompts -> Sec_async_requests
      | Sec_presets -> Sec_prompts
      | Sec_params -> Sec_presets
      | Sec_async_requests -> Sec_params
  in
  set_prompts_presets_section next t

let cycle_tools_window t =
  let tools_window =
    match t.tools_window with
    | Tools_win_24h -> Tools_win_7d
    | Tools_win_7d -> Tools_win_14d
    | Tools_win_14d -> Tools_win_24h
  in
  {
    t with
    tools_window;
    tool_series = Observed.invalidate t.tool_series;
    tool_series_summary = Observed.invalidate t.tool_series_summary;
    tool_detail_series = Observed.invalidate t.tool_detail_series;
    tool_quality = Observed.invalidate t.tool_quality;
    tool_quality_absent = false;
    gate_tool_events = Observed.invalidate t.gate_tool_events;
    gate_tool_events_absent = false;
    scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let selected_tools_surface_keeper ~keeper_names t =
  let sorted = List.sort String.compare keeper_names in
  let len = List.length sorted in
  if len <= 0 then None
  else List.nth_opt sorted (clamp_index len t.tools_surface_keeper_idx)

let step_tools_surface_keeper ~keeper_names ~delta t =
  let sorted = List.sort String.compare keeper_names in
  let len = List.length sorted in
  if len <= 0 then (t, None)
  else
    let next_idx = (t.tools_surface_keeper_idx + delta) mod len in
    let tools_surface_keeper_idx =
      if next_idx < 0 then next_idx + len else next_idx
    in
    let name = List.nth_opt sorted tools_surface_keeper_idx in
    let next =
      {
        t with
        tools_surface_keeper_idx;
        tools_dashboard = Observed.invalidate t.tools_dashboard;
        keeper_waiting_inventory =
          Observed.invalidate t.keeper_waiting_inventory;
        scroll_offset = 0;
        detail_scroll_offset = 0;
      }
    in
    (next, name)

let set_tab active_tab t =
  {
    t with
    active_tab;
    pending_addon_decl_path = None;
    selected_index = 0;
    scroll_offset = 0;
    quota_scroll_offset = 0;
    fusion_selected_index = 0;
    fusion_scroll_offset = 0;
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

let cycle_tab dir t =
  let next_tab =
    match dir with
    | Keymap.Next -> Nav.next_runtime_tab t.active_tab
    | Keymap.Prev -> Nav.prev_runtime_tab t.active_tab
  in
  set_tab next_tab t

let best_cache_hit_pct_of ~models_metrics ~runtime_metrics ~efficiency =
  let first_val xs =
    List.find_opt Observed.is_value xs
    |> Option.value ~default:Observed.unreported
  in
  let rt_pct =
    match Observed.to_option runtime_metrics with
    | Some (r : Wire_runtime.runtime_metrics_snapshot) -> r.fleet_cache_hit_pct
    | None -> Observed.unreported
  in
  let mdl_pct =
    match Observed.to_option models_metrics with
    | Some (m : Wire_runtime.models_metrics_snapshot) -> m.fleet_cache_hit_pct
    | None -> Observed.unreported
  in
  let eff_pct =
    match Observed.to_option efficiency with
    | Some (e : Wire_runtime.efficiency_month) -> e.fleet.fleet_cache_hit_pct
    | None -> Observed.unreported
  in
  first_val [ rt_pct; mdl_pct; eff_pct ]

let sync_efficiency_cache_pct t =
  let best =
    best_cache_hit_pct_of ~models_metrics:t.models_metrics
      ~runtime_metrics:t.runtime_metrics ~efficiency:t.efficiency
  in
  if not (Observed.is_value best) then t
  else
    let efficiency =
      Observed.map
        (fun (eff : Wire_runtime.efficiency_month) ->
          if Observed.is_value eff.fleet.fleet_cache_hit_pct then eff
          else
            {
              eff with
              fleet = { eff.fleet with fleet_cache_hit_pct = best };
            })
        t.efficiency
    in
    { t with efficiency }

let apply_usage_windows ~observed_at usage_windows t =
  {
    t with
    usage_windows =
      Observed.settle (Observed.answer ~observed_at usage_windows) t.usage_windows;
  }

let apply_usage_history ~observed_at usage_history t =
  {
    t with
    usage_history =
      Observed.settle (Observed.answer ~observed_at usage_history) t.usage_history;
  }

let apply_keeper_costs ~observed_at keeper_costs t =
  {
    t with
    keeper_costs =
      Observed.settle (Observed.answer ~observed_at keeper_costs) t.keeper_costs;
  }

let apply_efficiency ~observed_at efficiency t =
  {
    t with
    efficiency =
      Observed.settle (Observed.answer ~observed_at efficiency) t.efficiency;
  }
  |> sync_efficiency_cache_pct

let apply_models_metrics ~observed_at models_metrics t =
  {
    t with
    models_metrics =
      Observed.settle (Observed.answer ~observed_at models_metrics) t.models_metrics;
  }
  |> sync_efficiency_cache_pct

let apply_runtime_metrics ~observed_at runtime_metrics t =
  {
    t with
    runtime_metrics =
      Observed.settle (Observed.answer ~observed_at runtime_metrics) t.runtime_metrics;
  }
  |> sync_efficiency_cache_pct

let apply_runtime_resolved ~observed_at (snap : Wire_runtime.runtime_resolved_snapshot) t =
  let base =
    {
      t with
      runtime_resolved =
        Observed.settle (Observed.answer ~observed_at snap) t.runtime_resolved;
    }
  in
  match base.pending_lane_id with
  | None -> base
  | Some lane_id ->
      let rec find i = function
        | [] -> None
        | (l : Wire_runtime.failover_lane) :: rest ->
            if String.equal l.id lane_id then Some i else find (i + 1) rest
      in
      (match find 0 snap.lanes with
      | Some idx ->
          {
            base with
            pending_lane_id = None;
            filter_query = "";
            selected_index = idx;
            scroll_offset = Store_scroll.adjust_scroll ~scroll:base.scroll_offset idx;
            detail_scroll_offset = 0;
          }
      | None -> { base with pending_lane_id = None })

let apply_runtime_config_raw ~observed_at meta t =
  {
    t with
    runtime_config_raw =
      Observed.settle (Observed.answer ~observed_at meta) t.runtime_config_raw;
  }

let apply_setup_inventory ~observed_at inv t =
  {
    t with
    setup_inventory =
      Observed.settle (Observed.answer ~observed_at inv) t.setup_inventory;
  }

let is_terminal_setup_login_status status =
  Wire_runtime.is_terminal_setup_login_status
    (Wire_runtime.classify_setup_login_status status)

let setup_login_receipt t =
  Option.map (fun login -> login.login_receipt) t.setup_login

let setup_login_owner ~login_id t =
  match t.setup_login with
  | Some { login_owner; login_receipt }
    when String.equal login_receipt.login_id login_id ->
      Some login_owner
  | Some _ | None -> None

let apply_setup_login_receipt ~owner (receipt : Wire_runtime.setup_login_receipt)
    t =
  let same_session =
    match t.setup_login with
    | Some { login_owner; login_receipt = prev } ->
        Wire_runtime.equal_setup_login_owner login_owner owner
        && String.equal prev.login_id receipt.login_id
    | None -> false
  in
  let is_terminal = is_terminal_setup_login_status receipt.status in
  {
    t with
    setup_login = Some { login_owner = owner; login_receipt = receipt };
    setup_login_auth_url = if same_session then t.setup_login_auth_url else None;
    setup_login_device_code =
      if same_session then t.setup_login_device_code else None;
    setup_login_input_ready =
      if is_terminal || not same_session then false
      else t.setup_login_input_ready;
    setup_login_output_lines =
      if same_session then t.setup_login_output_lines else [];
  }

let begin_setup_login t =
  let attempt = t.setup_login_attempt + 1 in
  (attempt, { t with setup_login_attempt = attempt })

let is_current_setup_login_attempt ~attempt t = Int.equal attempt t.setup_login_attempt

let active_setup_login t =
  match t.setup_login with
  | Some { login_owner; login_receipt = r }
    when (not (is_terminal_setup_login_status r.status))
         && not (String.equal (String.trim r.login_id) "") ->
      Some (login_owner, r.login_id)
  | Some _ | None -> None

let active_setup_login_id t = Option.map snd (active_setup_login t)

let apply_setup_login_output ~text ~auth_url ~device_code t =
  let trimmed = String.trim text in
  let lines =
    if String.equal trimmed "" then t.setup_login_output_lines
    else
      let next = trimmed :: t.setup_login_output_lines in
      List.filteri (fun i _ -> i < 40) next
  in
  {
    t with
    setup_login_auth_url =
      (match (t.setup_login_auth_url, auth_url) with
      | Some _ as existing, (Some _ | None) -> existing
      | None, (Some _ as u) -> u
      | None, None -> None);
    setup_login_device_code =
      (match device_code with
      | Some _ as c -> c
      | None -> t.setup_login_device_code);
    setup_login_output_lines = lines;
  }

let mark_setup_login_input_ready ready t =
  { t with setup_login_input_ready = ready }

let apply_runtime_probe ~observed_at probe t =
  {
    t with
    runtime_probe =
      Observed.settle (Observed.answer ~observed_at probe) t.runtime_probe;
  }

let apply_exact_lane_runs ~observed_at runs t =
  {
    t with
    exact_lane_runs =
      Observed.settle (Observed.answer ~observed_at runs) t.exact_lane_runs;
  }

let apply_fusion_runs ~observed_at runs t =
  {
    t with
    fusion_runs =
      Observed.settle (Observed.answer ~observed_at runs) t.fusion_runs;
  }

let apply_tool_series ~observed_at series t =
  {
    t with
    tool_series =
      Observed.settle (Observed.answer ~observed_at series) t.tool_series;
  }

let apply_tool_series_summary ?(update_24h = true) ~observed_at
    (summary : Wire_runtime.tool_series_summary) t =
  {
    t with
    tool_series_summary =
      Observed.settle (Observed.answer ~observed_at summary) t.tool_series_summary;
    tool_series =
      if update_24h then
        Observed.settle (Observed.answer ~observed_at summary.series) t.tool_series
      else t.tool_series;
  }

let apply_live_tool_series_summary ~observed_at
    (summary : Wire_runtime.tool_series_summary) t =
  let _, current_hours = tools_window_params t.tools_window in
  {
    t with
    tool_series =
      Observed.settle (Observed.answer ~observed_at summary.series) t.tool_series;
    tool_series_summary =
      if Int.equal current_hours 24 then
        Observed.settle (Observed.answer ~observed_at summary) t.tool_series_summary
      else t.tool_series_summary;
  }

let apply_tool_detail_series ~observed_at ~tool summary t =
  {
    t with
    tool_detail_series =
      Observed.settle (Observed.answer ~observed_at (tool, summary)) t.tool_detail_series;
  }

let apply_tools_dashboard ~observed_at
    (snap : Wire_runtime.tools_dashboard_snapshot) t =
  let catalog =
    List.map
      (fun (e : Wire_runtime.tool_catalog_entry) : Wire_runtime.tool_summary ->
        {
          name = e.name;
          description = e.description;
          calls = e.calls_count;
          failure_rate_pct = e.failure_rate_pct;
        })
      snap.entries
  in
  {
    t with
    tools_dashboard =
      Observed.settle (Observed.answer ~observed_at snap) t.tools_dashboard;
    tools_catalog =
      Observed.settle (Observed.answer ~observed_at catalog) t.tools_catalog;
  }

let filtered_skill_surfaces t =
  match Observed.to_option t.skills with
  | None -> []
  | Some sk ->
      let q = String.trim t.filter_query in
      if String.equal q "" then sk.surfaces
      else
        List.filter
          (fun (sf : Wire_runtime.skill_surface_entry) ->
            contains_ci ~needle:q sf.reference
            || contains_ci ~needle:q sf.kind
            || Option.fold ~none:false ~some:(contains_ci ~needle:q) sf.summary)
          sk.surfaces

let selected_skill_surface t =
  let xs = filtered_skill_surfaces t in
  List.nth_opt xs (clamp_index (List.length xs) t.skill_selected_index)

let find_skill_surface ~reference t =
  let needle = String.trim reference in
  if String.equal needle "" then None
  else match Observed.to_option t.skills with
  | None -> None
  | Some sk -> (
      match
        List.find_opt
          (fun (sf : Wire_runtime.skill_surface_entry) ->
            String.equal sf.reference needle)
          sk.surfaces
      with
      | Some _ as exact -> exact
      | None ->
          List.find_opt
            (fun (sf : Wire_runtime.skill_surface_entry) ->
              contains_ci ~needle sf.reference)
            sk.surfaces)

let apply_skills ~observed_at snap t =
  let base =
    { t with skills = Observed.settle (Observed.answer ~observed_at snap) t.skills }
  in
  let len = List.length (filtered_skill_surfaces base) in
  let skill_selected_index = clamp_index len base.skill_selected_index in
  let skill_scroll_offset =
    Int.min skill_selected_index (Int.max 0 base.skill_scroll_offset)
  in
  { base with skill_selected_index; skill_scroll_offset }

let apply_skill_editor_sources ~observed_at sources t =
  {
    t with
    skill_editor_sources =
      Observed.settle (Observed.answer ~observed_at sources) t.skill_editor_sources;
    skill_editor_sources_absent = false;
    skill_editor_sources_auth_denied = false;
  }

let apply_skill_editor_tools ~observed_at tools t =
  {
    t with
    skill_editor_tools =
      Observed.settle (Observed.answer ~observed_at tools) t.skill_editor_tools;
    skill_editor_tools_absent = false;
    skill_editor_tools_auth_denied = false;
  }

let apply_skill_editor_loaded ~observed_at ~reference loaded t =
  {
    t with
    skill_editor_loaded =
      Observed.settle
        (Observed.answer ~observed_at (reference, loaded))
        t.skill_editor_loaded;
  }

let skill_editor_loaded_for ~reference t =
  match Observed.to_option t.skill_editor_loaded with
  | Some (r, loaded)
    when String.equal r reference || String.equal loaded.reference reference ->
      Some loaded
  | Some _ | None -> None

type skill_mutation_target =
  | Loaded_skill of Wire_runtime.skill_editor_loaded
  | Catalog_skill of Yojson.Safe.t

let skill_mutation_target ~reference t =
  if String.equal (String.trim reference) "" then None
  else
    let loaded =
      match Observed.to_option t.skill_editor_loaded with
      | Some (_, skill) when String.equal skill.reference reference -> Some skill
      | Some _ | None -> None
    in
    let entries =
      match Observed.to_option t.skills with
      | None -> []
      | Some snapshot ->
          List.filter (fun (entry : Wire_runtime.skill_surface_entry) ->
              String.equal entry.reference reference) snapshot.surfaces
    in
    match entries, loaded with
    | _ :: _ :: _, _ -> None
    | [ { reference_json = Some actual; _ } ], Some skill
      when not (Yojson.Safe.equal actual skill.reference_json) -> None
    | ([] | [ _ ]), Some skill -> Some (Loaded_skill skill)
    | [ { reference_json = Some actual; _ } ], None -> Some (Catalog_skill actual)
    | ([] | [ { reference_json = None; _ } ]), None -> None

let apply_skill_editor_preview ~observed_at preview t =
  {
    t with
    skill_editor_preview =
      Observed.settle (Observed.answer ~observed_at preview) t.skill_editor_preview;
  }

let filtered_prompts t =
  match Observed.to_option t.prompts_catalog with
  | None -> []
  | Some cat ->
      let q = String.trim t.filter_query in
      if String.equal q "" then cat.prompts
      else
        List.filter
          (fun (p : Wire_runtime.prompt_item) ->
            contains_ci ~needle:q p.key
            || contains_ci ~needle:q p.category
            || contains_ci ~needle:q p.description)
          cat.prompts

let selected_prompt_item t =
  let xs = filtered_prompts t in
  List.nth_opt xs (clamp_index (List.length xs) t.pp_selected_index)

let filtered_presets t =
  match Observed.to_option t.presets_listing with
  | None -> []
  | Some listing ->
      let q = String.trim t.filter_query in
      if String.equal q "" then listing.presets
      else
        List.filter
          (fun (p : Wire_runtime.preset_manifest) ->
            contains_ci ~needle:q p.name || contains_ci ~needle:q p.description)
          listing.presets

let selected_preset_manifest t =
  let xs = filtered_presets t in
  List.nth_opt xs (clamp_index (List.length xs) t.pp_selected_index)

let find_preset_index ~name xs =
  let rec loop i = function
    | [] -> None
    | (p : Wire_runtime.preset_manifest) :: rest ->
        if String.equal p.name name then Some i else loop (i + 1) rest
  in
  loop 0 xs

let select_preset_by_name name t =
  let xs = filtered_presets t in
  match find_preset_index ~name xs with
  | Some idx ->
      let changed =
        (not (equal_prompts_presets_section t.pp_section Sec_presets))
        || not (Int.equal idx t.pp_selected_index)
      in
      {
        t with
        pp_section = Sec_presets;
        pp_selected_index = idx;
        pp_scroll_offset = idx;
        pending_preset_select = None;
        detail_scroll_offset = (if changed then 0 else t.detail_scroll_offset);
        preset_detail =
          (match t.preset_detail with
          | Observed.Value { data = n, _; _ } when String.equal n name ->
              t.preset_detail
          | Observed.Value _
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              Observed.absent);
      }
  | None ->
      {
        t with
        pp_section = Sec_presets;
        pending_preset_select = Some name;
        preset_detail = Observed.absent;
      }

let filtered_runtime_params t =
  match Observed.to_option t.runtime_params with
  | None -> []
  | Some rp ->
      let q = String.trim t.filter_query in
      if String.equal q "" then rp.parameters
      else
        List.filter
          (fun (p : Wire_runtime.runtime_param_item) ->
            contains_ci ~needle:q p.key
            || Option.fold ~none:false ~some:(contains_ci ~needle:q)
                 p.description)
          rp.parameters

let selected_runtime_param t =
  let xs = filtered_runtime_params t in
  List.nth_opt xs (clamp_index (List.length xs) t.pp_selected_index)

let filtered_async_requests t =
  match Observed.to_option t.async_requests with
  | None -> []
  | Some snap ->
      let q = String.trim t.filter_query in
      if String.equal q "" then snap.requests
      else
        List.filter
          (fun (r : Wire_runtime.async_request_row) ->
            contains_ci ~needle:q r.request_id
            || contains_ci ~needle:q r.keeper_name
            || contains_ci ~needle:q r.status)
          snap.requests

let selected_async_request t =
  let xs = filtered_async_requests t in
  List.nth_opt xs (clamp_index (List.length xs) t.pp_selected_index)

let pp_section_len t =
  match t.pp_section with
  | Sec_prompts -> List.length (filtered_prompts t)
  | Sec_presets -> List.length (filtered_presets t)
  | Sec_params -> List.length (filtered_runtime_params t)
  | Sec_async_requests -> List.length (filtered_async_requests t)

let clamp_pp_selection t =
  let len = pp_section_len t in
  let pp_selected_index = clamp_index len t.pp_selected_index in
  let pp_scroll_offset =
    Int.min pp_selected_index (Int.max 0 t.pp_scroll_offset)
  in
  { t with pp_selected_index; pp_scroll_offset }

let apply_async_requests ~observed_at snap t =
  {
    t with
    async_requests = Observed.settle (Observed.answer ~observed_at snap) t.async_requests;
    async_requests_absent = false;
    async_requests_auth_denied = false;
  }
  |> clamp_pp_selection

let apply_prompts_catalog ~observed_at cat t =
  {
    t with
    prompts_catalog =
      Observed.settle (Observed.answer ~observed_at cat) t.prompts_catalog;
    prompts_absent = false;
  }
  |> clamp_pp_selection

let apply_presets_listing ~observed_at listing t =
  let base =
    {
      t with
      presets_listing =
        Observed.settle (Observed.answer ~observed_at listing) t.presets_listing;
      presets_absent = false;
      presets_auth_denied = false;
    }
  in
  match base.pending_preset_select with
  | Some name -> (
      match find_preset_index ~name (filtered_presets base) with
      | Some idx ->
          {
            base with
            pp_selected_index = idx;
            pp_scroll_offset = idx;
            pending_preset_select = None;
          }
      | None -> { base with pending_preset_select = None } |> clamp_pp_selection)
  | None -> clamp_pp_selection base

let apply_preset_detail ~observed_at ~name detail t =
  {
    t with
    preset_detail =
      Observed.settle (Observed.answer ~observed_at (name, detail)) t.preset_detail;
  }

let preset_detail_for ~name t =
  match Observed.to_option t.preset_detail with
  | Some (n, d) when String.equal n name -> Some d
  | Some _ | None -> None

let apply_runtime_params ~observed_at rp t =
  {
    t with
    runtime_params = Observed.settle (Observed.answer ~observed_at rp) t.runtime_params;
    runtime_params_absent = false;
  }
  |> clamp_pp_selection

let apply_browser_lane ~observed_at lane t =
  {
    t with
    browser_lane =
      Observed.settle (Observed.answer ~observed_at lane) t.browser_lane;
  }

let browser_tabs_for ~client_id t =
  match String_map.find_opt client_id t.browser_tabs with
  | Some obs -> obs
  | None -> Observed.absent

let mark_browser_tabs_loading ~read ~client_id t =
  {
    t with
    browser_tabs =
      (* The tab list is dropped while it is re-read, as before: the screen
         shows a spinner only for [Loading]. *)
      String_map.add client_id (Observed.reserve read Observed.unreported) t.browser_tabs;
  }

let mark_browser_tabs_failed ~at ~client_id ~reason ~retryable t =
  let held =
    match String_map.find_opt client_id t.browser_tabs with
    | Some tabs -> Observed.without_value tabs
    | None -> Observed.unreported
  in
  {
    t with
    browser_tabs =
      String_map.add client_id
        (Observed.settle (Observed.answer_failed (Observed.failure ~reason ~retryable ~at)) held)
        t.browser_tabs;
  }

let apply_lane_addons ~observed_at snap t =
  {
    t with
    lane_addons =
      Observed.settle (Observed.answer ~observed_at snap) t.lane_addons;
  }

let apply_lane_addon_asks ~observed_at asks t =
  {
    t with
    lane_addon_asks =
      Observed.settle (Observed.answer ~observed_at asks) t.lane_addon_asks;
  }

let lane_addon_asks_list t =
  match Observed.to_option t.lane_addon_asks with
  | Some rows -> rows
  | None -> []

let open_lane_addon_asks t =
  List.filter
    (fun (row : Wire_runtime.lane_addon_ask_row) ->
      match row.resolution with
      | Wire_work.Ask_open -> true
      | Wire_work.Ask_answered _ | Wire_work.Ask_withdrawn _ -> false)
    (lane_addon_asks_list t)

let apply_mcp_clients ~observed_at
    (snapshot : Wire_runtime.mcp_clients_snapshot) t =
  {
    t with
    mcp_clients =
      Observed.settle (Observed.answer ~observed_at snapshot) t.mcp_clients;
  }

let toggle_browser_right_focus t =
  let browser_right_focus =
    match t.browser_right_focus with
    | `Clients -> `Tabs
    | `Tabs -> `Clients
  in
  { t with browser_right_focus }

let active_and_outside_probes t =
  match
    Observed.to_option t.runtime_resolved, Observed.to_option t.runtime_probe
  with
  | Some resolved, Some probe ->
      Wire_runtime.partition_probe_by_active_lanes ~lanes:resolved.lanes probe
  | None, Some probe -> ([], probe.providers)
  | Some _, None | None, None -> ([], [])

let toggle_outside_lane_probes t =
  { t with show_outside_lane_probes = not t.show_outside_lane_probes }

let runtime_options t =
  match Observed.to_option t.runtime_resolved with
  | Some snap -> snap.runtimes
  | None -> []

(* A provider id hashes the connection, not the account, so the id does not
   say which login a runtime runs on; the email the setup inventory read for
   that provider does. The inventory also lists each provider's runtime ids,
   so one read answers both steps. Only a read login names an email: a
   runtime no provider lists, a provider with no row, or a login not read
   gives [None], never another provider's email. *)
let runtime_account_email t runtime_id =
  match Observed.to_option t.setup_inventory with
  | None -> None
  | Some inventory -> (
      match
        List.find_opt
          (fun (integration : Wire_runtime.setup_integration) ->
            List.exists (String.equal runtime_id) integration.configured_runtime_ids)
          inventory.integrations
      with
      | None -> None
      | Some integration -> (
          match
            List.find_opt
              (fun (row : Wire_runtime.setup_account_email) ->
                String.equal row.integration_id integration.id)
              inventory.account_emails
          with
          | Some { Wire_runtime.account = Wire_runtime.Account_read { email; _ }; _ } ->
              Some email
          | Some { Wire_runtime.account = Wire_runtime.Account_not_read _; _ }
          | None ->
              None))

let all_accounts t =
  match Observed.to_option t.usage_windows with
  | Some uw -> uw.accounts
  | None -> []

let account_display_name ?(lang = Say.Lang_ko) t acc =
  Wire_runtime.human_provider_label ~lang ~runtimes:(runtime_options t)
    ~all_accounts:(all_accounts t) acc

let max_subscription_pct (acc : Wire_runtime.account_usage) =
  match acc.state with
  | Wire_runtime.Account_reported windows ->
      List.fold_left
        (fun best (w : Wire_runtime.usage_window) ->
          let pct =
            match w.role, w.utilization with
            | ( Wire_runtime.Role_counts_other_use
              | Wire_runtime.Role_unclassified_limit ), _ ->
                -1.0
            | Wire_runtime.Role_gates_model_calls, Wire_runtime.Util_fraction f
              when Float.is_finite f ->
                f *. 100.0
            | Wire_runtime.Role_gates_model_calls, Wire_runtime.Util_percent p ->
                Float.of_int p
            | Wire_runtime.Role_gates_model_calls,
              ( Wire_runtime.Util_credit_unlimited
              | Wire_runtime.Util_credit_overage _ ) ->
                0.0
            | Wire_runtime.Role_gates_model_calls,
              ( Wire_runtime.Util_fraction _
              | Wire_runtime.Util_usd _
              | Wire_runtime.Util_credit_balance _
              | Wire_runtime.Util_credit_retracted ) ->
                -1.0
          in
          Float.max best pct)
        0.0 windows
  | Wire_runtime.Account_not_reported_since_start
  | Wire_runtime.Account_reported_no_windows _ ->
      0.0

let credit_remaining_ratio (acc : Wire_runtime.account_usage) =
  match acc.state with
  | Wire_runtime.Account_reported windows ->
      List.find_map
        (fun (w : Wire_runtime.usage_window) ->
          match w.utilization with
          | Wire_runtime.Util_credit_balance { total = Some tot; remaining; _ }
            when tot > 0.0 ->
              Some (remaining /. tot)
          | Wire_runtime.Util_credit_balance { total = None; remaining; _ } ->
              Some (if remaining <= 0.0 then 0.0 else 1.0)
          | Wire_runtime.Util_credit_balance { total = Some _; remaining; _ } ->
              Some (if remaining <= 0.0 then 0.0 else 1.0)
          | Wire_runtime.Util_usd { used; limit = Some lim } when lim > 0.0 ->
              Some (Float.max 0.0 ((lim -. used) /. lim))
          | Wire_runtime.Util_usd _
          | Wire_runtime.Util_fraction _
          | Wire_runtime.Util_percent _
          | Wire_runtime.Util_credit_unlimited
          | Wire_runtime.Util_credit_overage _
          | Wire_runtime.Util_credit_retracted ->
              None)
        windows
      |> Option.value ~default:1.0
  | Wire_runtime.Account_not_reported_since_start
  | Wire_runtime.Account_reported_no_windows _ ->
      1.0

let filtered_accounts t =
  let all = all_accounts t in
  let q = String.trim t.filter_query in
  if String.equal q "" then all
  else
    List.filter
      (fun (acc : Wire_runtime.account_usage) ->
        List.exists
          (fun (p : Wire_runtime.usage_provider_ref) ->
            contains_ci ~needle:q p.id || contains_ci ~needle:q p.display_name)
          acc.providers
        || contains_ci ~needle:q acc.scope
        || contains_ci ~needle:q acc.scope_id
        || contains_ci ~needle:q (account_display_name t acc)
        || contains_ci ~needle:q
             (Wire_runtime.credential_source_line acc.credential_source))
      all

let partition_accounts t =
  let accounts = filtered_accounts t in
  let credits = ref [] in
  let subs = ref [] in
  let unreported = ref [] in
  List.iter
    (fun (acc : Wire_runtime.account_usage) ->
      match acc.cost_state with
      | Format_val.Exhausted_zero
      | Format_val.Amount _
      | Format_val.Credit_amount _ ->
          credits := acc :: !credits
      | Format_val.Subscription_zero | Format_val.Overage _ ->
          subs := acc :: !subs
      | Format_val.Unreported -> unreported := acc :: !unreported)
    accounts;
  let sort_credits =
    List.stable_sort
      (fun (a : Wire_runtime.account_usage) (b : Wire_runtime.account_usage) ->
        let rank (x : Wire_runtime.account_usage) =
          match x.cost_state with
          | Format_val.Exhausted_zero -> 0
          | Format_val.Credit_amount _ | Format_val.Amount _ -> 1
          | Format_val.Overage _ | Format_val.Subscription_zero -> 2
          | Format_val.Unreported -> 3
        in
        let r = Int.compare (rank a) (rank b) in
        if r <> 0 then r
        else
          let cr =
            Float.compare (credit_remaining_ratio a) (credit_remaining_ratio b)
          in
          if cr <> 0 then cr
          else
            let amount_of = function
              | Format_val.Amount v -> Some v
              | Format_val.Credit_amount { remaining; _ } -> Some remaining
              | Format_val.Exhausted_zero | Format_val.Subscription_zero
              | Format_val.Overage _ | Format_val.Unreported ->
                  None
            in
            match (amount_of a.cost_state, amount_of b.cost_state) with
            | Some va, Some vb -> Float.compare va vb
            | Some _, None | None, Some _ | None, None ->
                String.compare a.scope b.scope)
      (List.rev !credits)
  in
  let sort_subs =
    List.stable_sort
      (fun (a : Wire_runtime.account_usage) (b : Wire_runtime.account_usage) ->
        let c =
          Float.compare (max_subscription_pct b) (max_subscription_pct a)
        in
        if c <> 0 then c else String.compare a.scope b.scope)
      (List.rev !subs)
  in
  let sort_unrep =
    List.stable_sort
      (fun (a : Wire_runtime.account_usage) (b : Wire_runtime.account_usage) ->
        String.compare (account_display_name t a) (account_display_name t b))
      (List.rev !unreported)
  in
  {
    exhausted_and_credits = sort_credits;
    active_subscriptions = sort_subs;
    unreported = sort_unrep;
  }

let valid_now_unix = function
  | Some now when Float.is_finite now && now > 0.0 -> Some now
  | Some _ | None -> None

let is_window_reset_elapsed ~now_unix (w : Wire_runtime.usage_window) =
  match (now_unix, w.resets_at_unix) with
  | Some now, Some r when Float.is_finite r && r > 0.0 ->
      Float.compare r now <= 0 && Float.compare w.observed_at_unix r < 0
  | Some _, Some _ | Some _, None | None, _ -> false

let is_window_spent_at ~now_unix (w : Wire_runtime.usage_window) =
  let raw_spent =
    match w.utilization with
    | Wire_runtime.Util_fraction f -> (not (Float.is_finite f)) || f >= 1.0
    | Wire_runtime.Util_percent p -> p >= 100
    | Wire_runtime.Util_usd { used; limit = Some lim } -> used >= lim
    | Wire_runtime.Util_usd { limit = None; _ } -> false
    | Wire_runtime.Util_credit_balance { remaining; _ } ->
        (not (Float.is_finite remaining)) || remaining <= 0.0
    | Wire_runtime.Util_credit_unlimited
    | Wire_runtime.Util_credit_overage _
    | Wire_runtime.Util_credit_retracted ->
        false
  in
  if not raw_spent then false else not (is_window_reset_elapsed ~now_unix w)

let gates_spent_at ~now_unix (acct : Wire_runtime.account_usage) =
  match acct.state with
  | Wire_runtime.Account_not_reported_since_start
  | Wire_runtime.Account_reported_no_windows _ ->
      false
  | Wire_runtime.Account_reported windows ->
      let is_spent (w : Wire_runtime.usage_window) =
        match w.utilization with
        | Wire_runtime.Util_fraction _ | Wire_runtime.Util_percent _ ->
            is_window_spent_at ~now_unix w
        | Wire_runtime.Util_usd _ | Wire_runtime.Util_credit_balance _
        | Wire_runtime.Util_credit_unlimited | Wire_runtime.Util_credit_overage _
        | Wire_runtime.Util_credit_retracted ->
            false
      in
      Wire_runtime.spent_gating_windows ~is_spent windows <> []

let subscription_gates_spent ~now_unix acct =
  gates_spent_at ~now_unix:(valid_now_unix (Some now_unix)) acct

let standing_block_reason ~now_unix (st : Wire_runtime.runtime_standing) =
  if Option.is_some st.credential_refused_at_unix then
    Some Unusable_credential_refused
  else
    let rest_active =
      match (st.quota_rest_cause, st.quota_rest_until_unix) with
      | None, _ -> false
      | Some _, None -> true
      | Some _, Some u -> (
          match now_unix with
          | None -> true
          | Some now -> Float.compare u now > 0)
    in
    if rest_active then
      match st.quota_rest_cause with
      | Some "payment_refused" -> Some Unusable_payment_refused
      | Some _ | None -> Some Unusable_exhausted_or_resting
    else if
      st.rate_limited
      &&
      match (now_unix, st.rate_limit_resets_at_unix) with
      | None, _ | Some _, None -> true
      | Some now, Some r -> Float.compare r now > 0
    then Some Unusable_exhausted_or_resting
    else None

let matching_runtimes_of t (acct : Wire_runtime.account_usage) =
  match Observed.to_option t.runtime_resolved with
  | None -> []
  | Some snap ->
      (* The account read lists the runtimes that use the account; the
         runtime document names no account (RFC operator-quota-under-accounts
         §4.2). *)
      List.filter
        (fun (r : Wire_runtime.runtime_option) -> List.mem r.id acct.runtime_ids)
        snap.runtimes

let credential_state_rank = function
  | Wire_runtime.Credential_configured -> 0
  | Wire_runtime.Credential_not_required -> 1
  | Wire_runtime.Credential_client_managed -> 2
  | Wire_runtime.Credential_person_scoped -> 3
  | Wire_runtime.Credential_missing -> 4
  | Wire_runtime.Credential_unconfigured -> 5

let resolve_account_credential_state (acct : Wire_runtime.account_usage)
    (matching_runtimes : Wire_runtime.runtime_option list) =
  match acct.credential_state with
  | Some _ as cs -> cs
  | None ->
      List.fold_left
        (fun best (r : Wire_runtime.runtime_option) ->
          match (best, r.credential_state) with
          | _, None -> best
          | None, Some cs -> Some cs
          | Some b, Some cs ->
              if credential_state_rank cs < credential_state_rank b then Some cs
              else best)
        None matching_runtimes

let account_usability ?now_unix t (acct : Wire_runtime.account_usage) =
  let now_unix = valid_now_unix now_unix in
  let matching_runtimes = matching_runtimes_of t acct in
  let cred_state = resolve_account_credential_state acct matching_runtimes in
  let is_local_scope =
    matching_runtimes <> []
    && List.for_all (fun (r : Wire_runtime.runtime_option) -> r.is_local)
         matching_runtimes
  in
  match cred_state with
  | Some Wire_runtime.Credential_missing ->
      Unusable Unusable_missing_credential
  | Some Wire_runtime.Credential_unconfigured ->
      Unusable Unusable_unconfigured
  | Some
      ( Wire_runtime.Credential_configured
      | Wire_runtime.Credential_not_required
      | Wire_runtime.Credential_client_managed
      | Wire_runtime.Credential_person_scoped )
  | None -> (
      let all_runtimes_blocked =
        if matching_runtimes = [] then None
        else
          let reasons =
            List.map
              (fun (r : Wire_runtime.runtime_option) ->
                match String_map.find_opt r.id t.runtime_standings with
                | None -> None
                | Some st -> standing_block_reason ~now_unix st)
              matching_runtimes
          in
          if List.for_all Option.is_some reasons then
            let unwrapped = List.filter_map Fun.id reasons in
            if List.mem Unusable_credential_refused unwrapped then
              Some Unusable_credential_refused
            else if List.mem Unusable_payment_refused unwrapped then
              Some Unusable_payment_refused
            else Some Unusable_exhausted_or_resting
          else None
      in
      match all_runtimes_blocked with
      | Some reason -> Unusable reason
      | None -> (
          match acct.cost_state with
          | Format_val.Exhausted_zero -> (
              match acct.state with
              | Wire_runtime.Account_reported ws ->
                  let has_reset_gating =
                    List.exists
                      (fun (w : Wire_runtime.usage_window) ->
                        match w.role with
                        | Wire_runtime.Role_gates_model_calls ->
                            is_window_reset_elapsed ~now_unix w
                        | Wire_runtime.Role_counts_other_use
                        | Wire_runtime.Role_unclassified_limit ->
                            false)
                      ws
                  in
                  let still_gating_spent =
                    List.exists
                      (fun (w : Wire_runtime.usage_window) ->
                        match w.role with
                        | Wire_runtime.Role_gates_model_calls ->
                            is_window_spent_at ~now_unix w
                        | Wire_runtime.Role_counts_other_use
                        | Wire_runtime.Role_unclassified_limit ->
                            false)
                      ws
                  in
                  if has_reset_gating && not still_gating_spent then
                    Usable_subscription
                  else Unusable Unusable_exhausted_or_resting
              | Wire_runtime.Account_not_reported_since_start
              | Wire_runtime.Account_reported_no_windows _ ->
                  Unusable Unusable_exhausted_or_resting)
          | Format_val.Credit_amount _ -> Usable_credit
          | Format_val.Amount _ ->
              let has_balance_or_cap =
                match acct.state with
                | Wire_runtime.Account_reported ws ->
                    List.exists
                      (fun (w : Wire_runtime.usage_window) ->
                        match w.utilization with
                        | Wire_runtime.Util_usd { limit = Some lim; _ } ->
                            Float.is_finite lim && lim > 0.0
                        | Wire_runtime.Util_credit_balance { remaining; _ } ->
                            Float.is_finite remaining && remaining > 0.0
                            && not (Wire_runtime.is_display_only_booster_credit w)
                        | Wire_runtime.Util_usd { limit = None; _ }
                        | Wire_runtime.Util_fraction _
                        | Wire_runtime.Util_percent _
                        | Wire_runtime.Util_credit_unlimited
                        | Wire_runtime.Util_credit_overage _
                        | Wire_runtime.Util_credit_retracted ->
                            false)
                      ws
                | Wire_runtime.Account_not_reported_since_start
                | Wire_runtime.Account_reported_no_windows _ ->
                    false
              in
              if has_balance_or_cap then Usable_credit
              else Usable_api_unreported Api_spend_only
          | Format_val.Overage { in_use } -> Usable_overage { in_use }
          | Format_val.Subscription_zero -> (
              match acct.state with
              | Wire_runtime.Account_reported ws ->
                  let has_bypass =
                    List.exists
                      (fun (w : Wire_runtime.usage_window) ->
                        match w.utilization with
                        | Wire_runtime.Util_credit_unlimited
                        | Wire_runtime.Util_credit_overage _ ->
                            true
                        | Wire_runtime.Util_credit_balance { remaining; _ } ->
                            Float.is_finite remaining && remaining > 0.0
                            && not (Wire_runtime.is_display_only_booster_credit w)
                        | Wire_runtime.Util_fraction _
                        | Wire_runtime.Util_percent _
                        | Wire_runtime.Util_usd _
                        | Wire_runtime.Util_credit_retracted ->
                            false)
                      ws
                  in
                  if gates_spent_at ~now_unix acct && not has_bypass then
                    Unusable Unusable_exhausted_or_resting
                  else Usable_subscription
              | Wire_runtime.Account_not_reported_since_start
              | Wire_runtime.Account_reported_no_windows _ ->
                  Usable_subscription)
          | Format_val.Unreported -> (
              if is_local_scope then Usable_api_unreported Api_local_runtime
              else
                match cred_state with
                | Some Wire_runtime.Credential_not_required ->
                    if matching_runtimes = [] then
                      Usable_api_unreported Api_local_runtime
                    else Usable_api_unreported Api_no_credential_required
                | Some Wire_runtime.Credential_configured ->
                    Usable_api_unreported Api_configured_unreported
                | Some Wire_runtime.Credential_client_managed ->
                    Usable_api_unreported Api_client_managed_unreported
                | Some Wire_runtime.Credential_person_scoped ->
                    Usable_api_unreported Api_person_scoped
                | Some
                    ( Wire_runtime.Credential_missing
                    | Wire_runtime.Credential_unconfigured )
                | None ->
                    Unusable Unusable_unconfigured)))

let is_account_usable ?now_unix t acct =
  match account_usability ?now_unix t acct with
  | Usable_credit | Usable_overage _ | Usable_subscription
  | Usable_api_unreported _ ->
      true
  | Unusable _ -> false

let soonest_reset_opt ~now_unix (acct : Wire_runtime.account_usage) =
  match acct.state with
  | Wire_runtime.Account_reported ws ->
      List.fold_left
        (fun best (w : Wire_runtime.usage_window) ->
          match w.resets_at_unix with
          | Some r when Float.is_finite r && r > 0.0 -> (
              let is_future =
                match now_unix with
                | None -> true
                | Some now -> Float.compare r now > 0
              in
              if not is_future then best
              else
                match best with
                | None -> Some r
                | Some b -> Some (Float.min b r))
          | Some _ | None -> best)
        None ws
  | Wire_runtime.Account_not_reported_since_start
  | Wire_runtime.Account_reported_no_windows _ ->
      None

let partition_accounts_by_usability ?now_unix t =
  let now_unix = valid_now_unix now_unix in
  let accounts = filtered_accounts t in
  let credits = ref [] in
  let subs = ref [] in
  let api_ready = ref [] in
  let unusable = ref [] in
  List.iter
    (fun (acc : Wire_runtime.account_usage) ->
      match account_usability ?now_unix t acc with
      | Usable_credit | Usable_overage _ -> credits := acc :: !credits
      | Usable_subscription -> subs := acc :: !subs
      | Usable_api_unreported _ -> api_ready := acc :: !api_ready
      | Unusable reason ->
          let explicit_reason =
            match reason with
            | Unusable_unconfigured
              when Option.is_none
                     (resolve_account_credential_state acc
                        (matching_runtimes_of t acc)) ->
                None
            | Unusable_missing_credential
            | Unusable_unconfigured
            | Unusable_credential_refused
            | Unusable_payment_refused
            | Unusable_exhausted_or_resting ->
                Some reason
          in
          unusable := (acc, explicit_reason) :: !unusable)
    accounts;
  let sort_credits =
    List.stable_sort
      (fun (a : Wire_runtime.account_usage) (b : Wire_runtime.account_usage) ->
        let rank (x : Wire_runtime.account_usage) =
          match x.cost_state with
          | Format_val.Credit_amount _ -> 0
          | Format_val.Amount _ -> 1
          | Format_val.Overage _ -> 2
          | Format_val.Subscription_zero | Format_val.Exhausted_zero
          | Format_val.Unreported ->
              3
        in
        let r = Int.compare (rank a) (rank b) in
        if r <> 0 then r
        else
          String.compare (account_display_name t a) (account_display_name t b))
      (List.rev !credits)
  in
  let sort_subs =
    List.stable_sort
      (fun (a : Wire_runtime.account_usage) (b : Wire_runtime.account_usage) ->
        let c =
          Float.compare (max_subscription_pct a) (max_subscription_pct b)
        in
        if c <> 0 then c
        else
          String.compare (account_display_name t a) (account_display_name t b))
      (List.rev !subs)
  in
  let sort_api_ready =
    (* Runtime metrics carry a runtime ID. A binding can change credentials
       within the metrics window, so those counts stay in Efficiency & Spend. *)
    List.stable_sort
      (fun (a : Wire_runtime.account_usage) (b : Wire_runtime.account_usage) ->
        String.compare (account_display_name t a) (account_display_name t b))
      (List.rev !api_ready)
  in
  let sort_unusable =
    List.stable_sort
      (fun (a, _) (b, _) ->
        match
          (soonest_reset_opt ~now_unix a, soonest_reset_opt ~now_unix b)
        with
        | Some ra, Some rb ->
            let c = Float.compare ra rb in
            if c <> 0 then c
            else
              String.compare (account_display_name t a)
                (account_display_name t b)
        | Some _, None -> -1
        | None, Some _ -> 1
        | None, None ->
            String.compare (account_display_name t a) (account_display_name t b))
      (List.rev !unusable)
  in
  {
    usable_credits = sort_credits;
    usable_subscriptions = sort_subs;
    usable_api_ready = sort_api_ready;
    unusable = sort_unusable;
  }

let account_credit_totals_map ~now_unix (acct : Wire_runtime.account_usage) =
  match acct.state with
  | Wire_runtime.Account_not_reported_since_start
  | Wire_runtime.Account_reported_no_windows _ ->
      String_map.empty
  | Wire_runtime.Account_reported ws ->
      let plan_spent =
        List.exists
          (fun (w : Wire_runtime.usage_window) ->
            match w.role with
            | Wire_runtime.Role_counts_other_use
            | Wire_runtime.Role_unclassified_limit ->
                false
            | Wire_runtime.Role_gates_model_calls -> (
                match w.utilization with
                | Wire_runtime.Util_fraction _ | Wire_runtime.Util_percent _ ->
                    is_window_spent_at ~now_unix w
                | Wire_runtime.Util_usd _
                | Wire_runtime.Util_credit_balance _
                | Wire_runtime.Util_credit_unlimited
                | Wire_runtime.Util_credit_overage _
                | Wire_runtime.Util_credit_retracted ->
                    false))
          ws
      in
      let key_cap_rem =
        List.fold_left
          (fun best (w : Wire_runtime.usage_window) ->
            match w.utilization with
            | Wire_runtime.Util_usd { used; limit = Some lim }
              when Float.is_finite lim && lim > 0.0 -> (
                let rem = Float.max 0.0 (lim -. used) in
                match best with
                | Some prev when Float.compare prev rem <= 0 -> best
                | Some _ | None -> Some rem)
            | Wire_runtime.Util_usd _
            | Wire_runtime.Util_credit_balance _
            | Wire_runtime.Util_fraction _
            | Wire_runtime.Util_percent _
            | Wire_runtime.Util_credit_unlimited
            | Wire_runtime.Util_credit_overage _
            | Wire_runtime.Util_credit_retracted ->
                best)
          None ws
      in
      let raw_map =
        List.fold_left
          (fun acc (w : Wire_runtime.usage_window) ->
            match w.utilization with
            | Wire_runtime.Util_credit_balance { currency; remaining; _ }
              when Float.is_finite remaining
                   && remaining > 0.0
                   && not (is_window_spent_at ~now_unix w)
                   && not
                        (plan_spent
                         && Wire_runtime.is_display_only_booster_credit w) ->
                let canon = Format_val.canonicalize_currency currency in
                let prev =
                  Option.value (String_map.find_opt canon acc) ~default:0.0
                in
                String_map.add canon (prev +. remaining) acc
            | Wire_runtime.Util_credit_balance _
            | Wire_runtime.Util_usd _
            | Wire_runtime.Util_fraction _
            | Wire_runtime.Util_percent _
            | Wire_runtime.Util_credit_unlimited
            | Wire_runtime.Util_credit_overage _
            | Wire_runtime.Util_credit_retracted ->
                acc)
          String_map.empty ws
      in
      (match (String_map.find_opt "USD" raw_map, key_cap_rem) with
       | Some usd_sum, Some cap_rem ->
           let eff = Float.min usd_sum cap_rem in
           if eff > 0.0 then String_map.add "USD" eff raw_map
           else String_map.remove "USD" raw_map
       | None, Some cap_rem when cap_rem > 0.0 ->
           String_map.add "USD" cap_rem raw_map
       | Some _, None | None, Some _ | None, None -> raw_map)

let format_currency_totals_map totals =
  String_map.bindings totals
  |> List.sort (fun (a, _) (b, _) ->
         match (String.equal a "USD", String.equal b "USD") with
         | true, false -> -1
         | false, true -> 1
         | _ -> String.compare a b)
  |> List.map (fun (currency, sum) ->
         Format_val.format_credit_amount ~currency sum)

let account_credit_balances_summary ?now_unix acct =
  let now_unix = valid_now_unix now_unix in
  account_credit_totals_map ~now_unix acct |> format_currency_totals_map

let summarize_credit_balances_of_partition ?now_unix (p : usability_partition) =
  let now_unix = valid_now_unix now_unix in
  let totals =
    List.fold_left
      (fun acc acct ->
        let acct_map = account_credit_totals_map ~now_unix acct in
        String_map.fold
          (fun cur v m ->
            let prev = Option.value (String_map.find_opt cur m) ~default:0.0 in
            String_map.add cur (prev +. v) m)
          acct_map acc)
      String_map.empty p.usable_credits
  in
  format_currency_totals_map totals

let summarize_credit_balances_by_currency ?now_unix t =
  let p = partition_accounts_by_usability ?now_unix t in
  summarize_credit_balances_of_partition ?now_unix p

let visible_credit_accounts ?now_unix t =
  let p = partition_accounts_by_usability ?now_unix t in
  let usable = p.usable_credits @ p.usable_subscriptions @ p.usable_api_ready in
  if t.show_unreported_accounts then usable @ List.map fst p.unusable
  else usable

let selected_credit_account ?now_unix t =
  let p = partition_accounts_by_usability ?now_unix t in
  let usable = p.usable_credits @ p.usable_subscriptions @ p.usable_api_ready in
  let usable_len = List.length usable in
  let total_len =
    usable_len
    +
    match p.unusable with
    | [] -> 0
    | xs -> if t.show_unreported_accounts then 1 + List.length xs else 1
  in
  if total_len <= 0 then None
  else
    let idx = Int.max 0 (Int.min (total_len - 1) t.selected_index) in
    if idx < usable_len then List.nth_opt usable idx
    else if idx = usable_len then None
    else if t.show_unreported_accounts then
      List.nth_opt (List.map fst p.unusable) (idx - usable_len - 1)
    else None

let is_unreported_toggle_row_selected ?now_unix t =
  let p = partition_accounts_by_usability ?now_unix t in
  p.unusable <> []
  &&
  let header_idx =
    List.length p.usable_credits
    + List.length p.usable_subscriptions
    + List.length p.usable_api_ready
  in
  Int.equal t.selected_index header_idx

let effective_cache_hit_pct t =
  best_cache_hit_pct_of ~models_metrics:t.models_metrics
    ~runtime_metrics:t.runtime_metrics ~efficiency:t.efficiency

type spend_24h_source =
  | Spend_provider_24h
  | Spend_keeper_turns_24h
  | Spend_unreported

type spend_24h_breakdown = {
  source : spend_24h_source;
  total_usd : float Observed.t;
  provider_usd : float Observed.t;
  keeper_attributed_usd : float Observed.t;
  system_unattributed_usd : float option;
}

type spend_table_window =
  | Spend_window_mtd of { month : string; days_covered : int }
  | Spend_window_month_complete of { month : string; days_covered : int }
  | Spend_window_24h of { window_minutes : int }
  | Spend_window_none

let provider_spend_24h_usd t =
  match Observed.to_option t.models_metrics with
  | Some m when Observed.is_value m.fleet_cost_usd -> m.fleet_cost_usd
  | Some _ | None -> (
      match Observed.to_option t.runtime_metrics with
      | Some r when Observed.is_value r.fleet_cost_usd -> r.fleet_cost_usd
      | Some _ | None -> Observed.unreported)

let keeper_attributed_spend_24h_usd t =
  match t.keeper_costs with
  | Observed.Value { data; observed_at; _ } ->
      let sum, seen =
        List.fold_left
          (fun (acc, any) (row : Wire_runtime.keeper_cost_row) ->
            match Observed.to_option row.total_cost_usd with
            | Some c when Float.is_finite c -> (acc +. c, true)
            | Some _ | None -> (acc, any))
          (0.0, false) data.rows
      in
      if seen then Observed.known ~observed_at sum else Observed.unreported
  | Observed.Loading _ | Observed.Absent | Observed.Unreported
  | Observed.Failed _ ->
      Observed.unreported

let effective_spend_24h_usd t =
  let prov = provider_spend_24h_usd t in
  if Observed.is_value prov then prov else keeper_attributed_spend_24h_usd t

let spend_24h_breakdown t =
  let provider_usd = provider_spend_24h_usd t in
  let keeper_attributed_usd = keeper_attributed_spend_24h_usd t in
  let source, total_usd =
    if Observed.is_value provider_usd then (Spend_provider_24h, provider_usd)
    else if Observed.is_value keeper_attributed_usd then
      (Spend_keeper_turns_24h, keeper_attributed_usd)
    else (Spend_unreported, Observed.unreported)
  in
  let system_unattributed_usd =
    match
      (Observed.to_option provider_usd, Observed.to_option keeper_attributed_usd)
    with
    | Some p, Some k when Float.is_finite p && Float.is_finite k && p > k +. 0.005
      ->
        Some (p -. k)
    | _ -> None
  in
  {
    source;
    total_usd;
    provider_usd;
    keeper_attributed_usd;
    system_unattributed_usd;
  }

let keeper_spend_table_window t =
  match Observed.to_option t.efficiency with
  | Some eff when eff.keepers <> [] -> (
      match eff.window_kind with
      | Some Wire_runtime.Efficiency_month_complete ->
          Spend_window_month_complete
            { month = eff.month; days_covered = eff.days_covered }
      | Some Wire_runtime.Efficiency_month_mtd | None ->
          Spend_window_mtd
            { month = eff.month; days_covered = eff.days_covered })
  | Some _ | None -> (
      match Observed.to_option t.keeper_costs with
      | Some kc when kc.rows <> [] ->
          Spend_window_24h { window_minutes = kc.window_minutes }
      | Some _ | None -> Spend_window_none)

let tool_series_totals t =
  match Observed.to_option t.tool_series with
  | None -> None
  | Some ts ->
      let calls, fails, latest_p95 =
        List.fold_left
          (fun (c, f, p95) (b : Wire_runtime.tool_series_bucket) ->
            match b.activity with
            | Wire_runtime.Series_idle -> (c, f, p95)
            | Wire_runtime.Series_active { calls = bc; failures = bf; p95_ms; _ } ->
                (c + bc, f + bf, Some p95_ms))
          (0, 0, None) ts.buckets
      in
      Some (calls, fails, latest_p95)

let cache_hit_series_24h t =
  let from_buckets (buckets : Wire_runtime.aggregated_metrics_bucket list) =
    List.map
      (fun (b : Wire_runtime.aggregated_metrics_bucket) ->
        (b.ts_start, b.cache_hit_pct))
      buckets
  in
  match Observed.to_option t.models_metrics with
  | Some m when m.hourly_buckets <> [] -> from_buckets m.hourly_buckets
  | Some _ | None -> (
      match Observed.to_option t.runtime_metrics with
      | Some r when r.hourly_buckets <> [] -> from_buckets r.hourly_buckets
      | Some _ | None -> [])

let velocity_series_24h t =
  let token_pts_of_eff (eff : Wire_runtime.efficiency_month) =
    List.filter_map
      (fun (s : Wire_runtime.token_velocity_sample) ->
        match
          ( Observed.to_option s.input_tok_per_min
          , Observed.to_option s.output_tok_per_min )
        with
        | Some inp, Some outp ->
            let cr = Option.value ~default:0.0 (Observed.to_option s.cache_read_tok_per_min) in
            Some (s.at_unix, Float.max inp cr, outp)
        | _ -> None)
      eff.velocity
  in
  let from_eff =
    match Observed.to_option t.efficiency with
    | Some eff -> token_pts_of_eff eff
    | None -> []
  in
  if from_eff <> [] then Velocity_tokens from_eff
  else
    let buckets =
      match Observed.to_option t.models_metrics with
      | Some m when m.hourly_buckets <> [] -> m.hourly_buckets
      | Some _ | None -> (
          match Observed.to_option t.runtime_metrics with
          | Some r -> r.hourly_buckets
          | None -> [])
    in
    let token_pts_of_buckets =
      List.filter_map
        (fun (b : Wire_runtime.aggregated_metrics_bucket) ->
          match (b.input_tokens, b.output_tokens) with
          | Some inp, Some outp ->
              Some (b.ts_start, Float.of_int inp, Float.of_int outp)
          | _ -> None)
        buckets
    in
    if token_pts_of_buckets <> [] then Velocity_tokens token_pts_of_buckets
    else if buckets <> [] then
      Velocity_calls_and_spend
        (List.map
           (fun (b : Wire_runtime.aggregated_metrics_bucket) ->
             (b.ts_start, Float.of_int b.entry_count, b.total_cost_usd))
           buckets)
    else
      match Observed.to_option t.tool_series with
      | Some ts when ts.buckets <> [] ->
          Velocity_tool_calls_and_p95
            (List.map
               (fun (b : Wire_runtime.tool_series_bucket) ->
                 match b.activity with
                 | Wire_runtime.Series_idle -> (b.start_unix, 0.0, 0.0)
                 | Wire_runtime.Series_active { calls; p95_ms; _ } ->
                     (b.start_unix, Float.of_int calls, p95_ms))
               ts.buckets)
      | Some _ | None -> Velocity_empty

let sync_keeper_companies (ks : Wire_fleet.keeper_summary list) t =
  let grouped = Wire_fleet.group_by_company ks in
  let resolved = Hashtbl.create (max 16 (List.length ks)) in
  List.iter
    (fun (g : Wire_fleet.company_group) ->
      List.iter
        (fun (k : Wire_fleet.keeper_summary) ->
          Hashtbl.replace resolved k.name g.company)
        g.keepers)
    grouped;
  let keeper_companies =
    List.fold_left
      (fun acc (k : Wire_fleet.keeper_summary) ->
        let from_group = Hashtbl.find_opt resolved k.name in
        let raw_c = String.trim k.company in
        let has_explicit_company =
          (not (String.equal raw_c ""))
          && (not (String.equal (String.lowercase_ascii raw_c) "ungrouped"))
          && not (String.equal raw_c "Other")
        in
        let comp =
          match from_group with
          | Some g when not (String.equal g "Other") -> g
          | Some _ | None ->
              if has_explicit_company then raw_c else "Other"
        in
        String_map.add k.name comp acc)
      String_map.empty ks
  in
  { t with keeper_companies }

let keeper_costs_24h_assoc t =
  match Observed.to_option t.keeper_costs with
  | None -> []
  | Some kc ->
      List.filter_map
        (fun (r : Wire_runtime.keeper_cost_row) ->
          match Observed.to_option r.total_cost_usd with
          | Some c -> Some (r.keeper_name, c)
          | None -> None)
        kc.rows

(* The roster carries no cost or tokens; keeper-costs is their one source.
   A keeper the response lists no row for reads as [Absent]. *)
let keeper_cost_field ~keeper t field =
  let value =
    Observed.bind t.keeper_costs (fun (kc : Wire_runtime.keeper_costs_window) ->
        match
          List.find_opt
            (fun (r : Wire_runtime.keeper_cost_row) ->
              String.equal r.keeper_name keeper)
            kc.rows
        with
        | Some r -> field r
        | None -> Observed.absent)
  in
  if Observed.is_stale t.keeper_costs then Observed.invalidate value else value

let keeper_cost_usd ~keeper t =
  keeper_cost_field ~keeper t (fun (r : Wire_runtime.keeper_cost_row) ->
      r.total_cost_usd)

let keeper_tokens ~keeper t =
  keeper_cost_field ~keeper t (fun (r : Wire_runtime.keeper_cost_row) ->
      r.total_tokens)

let keeper_costs_window_label t =
  match Observed.to_option t.keeper_costs with
  | Some kc -> Some (Printf.sprintf "%dh" (Int.max 1 (kc.window_minutes / 60)))
  | None -> None

let compare_keeper_spend (a : keeper_spend_row) (b : keeper_spend_row) =
  let c = Float.compare b.cost_usd a.cost_usd in
  if c <> 0 then c
  else
    let cc = Int.compare b.calls a.calls in
    if cc <> 0 then cc else String.compare a.keeper b.keeper

let keeper_spend_rows t : keeper_spend_row list =
  let company_of name =
    match String_map.find_opt name t.keeper_companies with
    | Some c -> c
    | None ->
        Option.value ~default:"Other"
          (Wire_fleet.classify_company_single ~group:None name)
  in
  let raw =
    match Observed.to_option t.efficiency with
    | Some eff when eff.keepers <> [] ->
        List.map
          (fun (k : Wire_runtime.keeper_efficiency_row) : keeper_spend_row ->
            {
              keeper = k.keeper;
              company = company_of k.keeper;
              calls = k.calls;
              turns = k.turns;
              input_tokens = k.input_tokens;
              output_tokens = k.output_tokens;
              cache_paired_read_tokens = k.cache_paired_read_tokens;
              cache_paired_input_tokens = k.cache_paired_input_tokens;
              cache_hit_pct = k.cache_hit_pct;
              cost_usd = k.cost_usd;
              cost_complete = k.cost_complete;
              cost_per_turn_usd =
                (if k.turns > 0 then Some (k.cost_usd /. Float.of_int k.turns)
                else None);
            })
          eff.keepers
        |> List.stable_sort compare_keeper_spend
    | Some _ | None -> (
        match Observed.to_option t.keeper_costs with
        | None -> []
        | Some kc ->
            List.map
              (fun (r : Wire_runtime.keeper_cost_row) : keeper_spend_row ->
                let cost_usd =
                  Option.value ~default:0.0 (Observed.to_option r.total_cost_usd)
                in
                let tok =
                  Option.value ~default:0 (Observed.to_option r.total_tokens)
                in
                {
                  keeper = r.keeper_name;
                  company = company_of r.keeper_name;
                  calls = r.sample_count;
                  turns = r.sample_count;
                  input_tokens = tok;
                  output_tokens = 0;
                  cache_paired_read_tokens = None;
                  cache_paired_input_tokens = None;
                  cache_hit_pct = Observed.unreported;
                  cost_usd;
                  cost_complete =
                    Option.is_some (Observed.to_option r.total_cost_usd)
                    && r.cost_missing_samples = 0;
                  cost_per_turn_usd =
                    (if r.sample_count > 0 then
                       Some (cost_usd /. Float.of_int r.sample_count)
                    else None);
                })
              kc.rows
            |> List.stable_sort compare_keeper_spend)
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then raw
  else
    List.filter
      (fun (r : keeper_spend_row) ->
        contains_ci ~needle:q r.keeper || contains_ci ~needle:q r.company)
      raw

let cache_hit_pct_of_spend_rows rows =
  let paired_input, paired_read, paired_count =
    List.fold_left
      (fun (input_total, read_total, count) (row : keeper_spend_row) ->
        match row.cache_paired_input_tokens, row.cache_paired_read_tokens with
        | Some input, Some read when input > 0 && read >= 0 && read <= input ->
            (input_total + input, read_total + read, count + 1)
        | Some _, Some _ | Some _, None | None, Some _ | None, None ->
            (input_total, read_total, count))
      (0, 0, 0) rows
  in
  if paired_count > 0 then
    Some (100.0 *. Float.of_int paired_read /. Float.of_int paired_input)
  else
    match rows with
    | [ row ] -> Observed.to_option row.cache_hit_pct
    | [] | _ :: _ :: _ -> None

let grouped_keeper_spend_rows t : company_spend_group list =
  let rows = keeper_spend_rows t in
  let comp_tbl : (string, keeper_spend_row list) Hashtbl.t = Hashtbl.create 8 in
  List.iter
    (fun (r : keeper_spend_row) ->
      let prev =
        match Hashtbl.find_opt comp_tbl r.company with Some xs -> xs | None -> []
      in
      Hashtbl.replace comp_tbl r.company (r :: prev))
    rows;
  Hashtbl.fold
    (fun company rev_members acc ->
      let members = List.stable_sort compare_keeper_spend (List.rev rev_members) in
      let total_cost_usd =
        List.fold_left
          (fun s (m : keeper_spend_row) -> s +. m.cost_usd)
          0.0 members
      in
      let cost_complete = List.for_all (fun (m : keeper_spend_row) -> m.cost_complete) members in
      { company; total_cost_usd; cost_complete; members } :: acc)
    comp_tbl []
  |> List.sort (fun (a : company_spend_group) (b : company_spend_group) ->
         let c = Float.compare b.total_cost_usd a.total_cost_usd in
         if c <> 0 then c else String.compare a.company b.company)

let keeper_spend_display_rows t : keeper_spend_row list =
  List.concat_map
    (fun (g : company_spend_group) -> g.members)
    (grouped_keeper_spend_rows t)

let selected_keeper_spend_row t =
  let rows = keeper_spend_display_rows t in
  List.nth_opt rows (clamp_index (List.length rows) t.selected_index)

let company_spend_rollups t =
  let rows = keeper_spend_rows t in
  let tbl : (string, int * int * int * float * bool) Hashtbl.t = Hashtbl.create 8 in
  List.iter
    (fun (r : keeper_spend_row) ->
      let kc, calls, turns, cost, complete =
        match Hashtbl.find_opt tbl r.company with
        | Some v -> v
        | None -> (0, 0, 0, 0.0, true)
      in
      Hashtbl.replace tbl r.company
        (kc + 1, calls + r.calls, turns + r.turns, cost +. r.cost_usd,
         complete && r.cost_complete))
    rows;
  Hashtbl.fold
    (fun company (keeper_count, calls, turns, cost_usd, cost_complete) acc ->
      { company; keeper_count; calls; turns; cost_usd; cost_complete } :: acc)
    tbl []
  |> List.sort (fun a b ->
         let c = Float.compare b.cost_usd a.cost_usd in
         if c <> 0 then c else String.compare a.company b.company)

let set_fusion_prompt prompt t =
  { t with fusion_launch_draft = { t.fusion_launch_draft with prompt } }

let set_fusion_keeper keeper t =
  { t with fusion_launch_draft = { t.fusion_launch_draft with keeper } }

let set_fusion_submitting submitting t =
  { t with fusion_launch_draft = { t.fusion_launch_draft with submitting } }

let clear_fusion_draft t = { t with fusion_launch_draft = empty_fusion_draft }

let filtered_lanes t =
  let lanes =
    match Observed.to_option t.runtime_resolved with
    | Some snap -> snap.lanes
    | None -> []
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then lanes
  else
    List.filter
      (fun (l : Wire_runtime.failover_lane) ->
        contains_ci ~needle:q l.id
        || List.exists (fun rid -> contains_ci ~needle:q rid) l.runtime_ids)
      lanes

let filtered_tools t =
  let tools =
    match Observed.to_option t.tools_catalog with
    | Some xs -> xs
    | None -> []
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then tools
  else
    List.filter
      (fun (tool : Wire_runtime.tool_summary) ->
        contains_ci ~needle:q tool.name
        ||
        match tool.description with
        | Some d -> contains_ci ~needle:q d
        | None -> false)
      tools

let filtered_tool_catalog_entries t =
  let entries =
    match Observed.to_option t.tools_dashboard with
    | Some dash when dash.entries <> [] -> dash.entries
    | Some _ | None -> (
        match Observed.to_option t.tools_catalog with
        | None -> []
        | Some xs ->
            List.map
              (fun (s : Wire_runtime.tool_summary) :
                   Wire_runtime.tool_catalog_entry ->
                let domain_kind, family =
                  Wire_runtime.classify_tool_domain_family s.name
                in
                let domain = Wire_runtime.tool_domain_to_string domain_kind in
                {
                  name = s.name;
                  description = s.description;
                  public_names = [];
                  calls_count = s.calls;
                  failure_count = 0;
                  failure_rate_pct = s.failure_rate_pct;
                  p95_ms = None;
                  direct_call_allowed = None;
                  surfaces = [];
                  domain;
                  family;
                  doc_refs = [];
                  visibility = Wire_runtime.Field_not_reported;
                  required_permission = Wire_runtime.Field_not_reported;
                })
              xs)
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then entries
  else
    List.filter
      (fun (e : Wire_runtime.tool_catalog_entry) ->
        contains_ci ~needle:q e.name
        || contains_ci ~needle:q e.domain
        || contains_ci ~needle:q e.family
        || List.exists (contains_ci ~needle:q) e.public_names
        || List.exists (contains_ci ~needle:q) e.surfaces
        ||
        match e.description with
        | Some d -> contains_ci ~needle:q d
        | None -> false)
      entries

let domain_rank dom =
  Wire_runtime.tool_domain_rank (Wire_runtime.tool_domain_of_string dom)

let grouped_tools_catalog t : tool_domain_group list =
  let entries = filtered_tool_catalog_entries t in
  let dom_tbl : (string, Wire_runtime.tool_catalog_entry list) Hashtbl.t =
    Hashtbl.create 16
  in
  List.iter
    (fun (e : Wire_runtime.tool_catalog_entry) ->
      let prev =
        match Hashtbl.find_opt dom_tbl e.domain with Some xs -> xs | None -> []
      in
      Hashtbl.replace dom_tbl e.domain (e :: prev))
    entries;
  let cmp_tool (a : Wire_runtime.tool_catalog_entry)
      (b : Wire_runtime.tool_catalog_entry) =
    let ca = Option.value ~default:0 (Observed.to_option a.calls_count) in
    let cb = Option.value ~default:0 (Observed.to_option b.calls_count) in
    let c = Int.compare cb ca in
    if c <> 0 then c else String.compare a.name b.name
  in
  Hashtbl.fold
    (fun domain items acc ->
      let fam_tbl : (string, Wire_runtime.tool_catalog_entry list) Hashtbl.t =
        Hashtbl.create 8
      in
      List.iter
        (fun (e : Wire_runtime.tool_catalog_entry) ->
          let prev =
            match Hashtbl.find_opt fam_tbl e.family with
            | Some xs -> xs
            | None -> []
          in
          Hashtbl.replace fam_tbl e.family (e :: prev))
        items;
      let families =
        Hashtbl.fold
          (fun family tools facc ->
            { family; tools = List.sort cmp_tool tools } :: facc)
          fam_tbl []
        |> List.sort (fun (a : tool_family_group) (b : tool_family_group) ->
               String.compare a.family b.family)
      in
      let total_calls =
        List.fold_left
          (fun s (e : Wire_runtime.tool_catalog_entry) ->
            s + Option.value ~default:0 (Observed.to_option e.calls_count))
          0 items
      in
      { domain; families; total_calls } :: acc)
    dom_tbl []
  |> List.sort (fun (a : tool_domain_group) (b : tool_domain_group) ->
         let r = Int.compare (domain_rank a.domain) (domain_rank b.domain) in
         if r <> 0 then r else String.compare a.domain b.domain)

let tools_catalog_display_entries t =
  grouped_tools_catalog t
  |> List.concat_map (fun (d : tool_domain_group) ->
         List.concat_map (fun (f : tool_family_group) -> f.tools) d.families)

let selected_tool_catalog_entry t =
  let xs = tools_catalog_display_entries t in
  List.nth_opt xs (clamp_index (List.length xs) t.tools_catalog_selected_index)

let filtered_fusion_runs t =
  let live_runs =
    match Observed.to_option t.fusion_runs with Some xs -> xs | None -> []
  in
  let historical_only =
    List.filter_map
      (fun (h : Wire_runtime.fusion_historical_evidence) ->
        if
          List.exists
            (fun (r : Wire_runtime.fusion_run) -> String.equal r.run_id h.run_id)
            live_runs
        then None
        else
          Some
            {
              Wire_runtime.run_id = h.run_id;
              keeper = "board";
              preset = "historical";
              topology = Wire_runtime.Simple;
              status = Wire_runtime.Fusion_completed;
              stage = "evidence";
              started_at_unix = h.created_at_unix;
              finished_at_unix = None;
              decision = None;
              summary = Some h.title;
            })
      t.fusion_historical_evidence
  in
  let runs = live_runs @ historical_only in
  let q = String.trim t.filter_query in
  if String.equal q "" then runs
  else
    List.filter
      (fun (r : Wire_runtime.fusion_run) ->
        contains_ci ~needle:q r.run_id
        || contains_ci ~needle:q r.keeper
        || contains_ci ~needle:q r.preset
        || contains_ci ~needle:q r.stage
        ||
        match r.summary with
        | Some s -> contains_ci ~needle:q s
        | None -> false)
      runs

let selected_fusion_run t =
  let xs = filtered_fusion_runs t in
  List.nth_opt xs (clamp_index (List.length xs) t.fusion_selected_index)

let mcp_client_read_failures t =
  match Observed.to_option t.mcp_clients with
  | Some (snap : Wire_runtime.mcp_clients_snapshot) -> snap.read_failures
  | None -> []

let filtered_mcp_clients t =
  let items =
    match Observed.to_option t.mcp_clients with
    | Some (snap : Wire_runtime.mcp_clients_snapshot) -> snap.clients
    | None -> []
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then items
  else
    List.filter
      (fun (c : Wire_runtime.mcp_client_row) ->
        contains_ci ~needle:q c.name
        || contains_ci ~needle:q c.agent_type
        || contains_ci ~needle:q c.status
        || (match c.keeper_name with
            | Some k -> contains_ci ~needle:q k
            | None -> false)
        || List.exists (contains_ci ~needle:q) c.capabilities)
      items

let connector_name_page ~connector_id ~scope t =
  Connector_names_map.find_opt (connector_id, scope) t.connector_names
  |> Option.value ~default:Observed.unreported

let update_connector_name_page ~connector_id ~scope update t =
  let page = update (connector_name_page ~connector_id ~scope t) in
  { t with
    connector_names = Connector_names_map.add (connector_id, scope) page t.connector_names }

let connector_target_names ~connector_id ~scope t =
  Observed.to_option (connector_name_page ~connector_id ~scope t)
  |> Option.fold ~none:[] ~some:(fun (page : Wire_runtime.connector_names_page) -> page.mappings)

let connector_channel_names ~connector_id =
  connector_target_names ~connector_id ~scope:Wire_runtime.Channel_names

let connector_channel_name ~connector_id ~channel_id t =
  List.find_map
    (fun (m : Wire_runtime.connector_name_mapping) ->
      if String.equal m.id channel_id then Some m.name else None)
    (connector_channel_names ~connector_id t)

let connector_bindings (c : Wire_runtime.connector_row) =
  match c.configured_bindings with
  | Wire_runtime.Bindings_read bindings -> bindings
  | Wire_runtime.Bindings_unreadable _ -> []

let filtered_connectors t =
  let cs =
    match Observed.to_option t.connectors with
    | Some xs -> xs
    | None -> []
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then cs
  else
    List.filter
      (fun (c : Wire_runtime.connector_row) ->
        contains_ci ~needle:q c.connector_id
        || contains_ci ~needle:q c.display_name
        || List.exists
             (fun (b : Wire_runtime.connector_binding) ->
               let channel_name =
                 match b.target with
                 | Wire_runtime.Channel_target channel_id ->
                     connector_channel_name ~connector_id:c.connector_id
                       ~channel_id t
                 | Wire_runtime.Server_target _ -> None
               in
               contains_ci ~needle:q (Wire_runtime.binding_target_id b.target)
               || contains_ci ~needle:q b.keeper_name
               || Option.fold ~none:false ~some:(contains_ci ~needle:q)
                    channel_name)
             (connector_bindings c)
        ||
        match c.error with
        | Some err -> contains_ci ~needle:q err
        | None -> false)
      cs

let filtered_addon_instances t =
  let items =
    match Observed.to_option t.lane_addons with
    | Some snap -> snap.instances
    | None -> []
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then items
  else
    List.filter
      (fun (inst : Wire_runtime.addon_instance) ->
        contains_ci ~needle:q inst.title
        || contains_ci ~needle:q inst.addon_id
        || contains_ci ~needle:q inst.instance_id
        || (match inst.execution_kind with
            | Some k -> contains_ci ~needle:q k
            | None -> false)
        || List.exists (contains_ci ~needle:q) inst.action_names)
      items

let declaration_for_addon (inst : Wire_runtime.addon_instance) t =
  match Observed.to_option t.lane_addons with
  | None -> None
  | Some snap ->
      List.find_opt
        (fun (d : Wire_runtime.addon_declaration) ->
          Option.equal String.equal d.instance_id (Some inst.instance_id)
          || Option.equal String.equal inst.config_declaration_id (Some d.id)
          || String.equal d.id inst.addon_id)
        snap.declarations

let selected_addon_instance t =
  let items = filtered_addon_instances t in
  List.nth_opt items (clamp_index (List.length items) t.addon_selected_index)

let selected_live_machine t =
  match selected_addon_instance t with
  | Some inst -> (
      match inst.runtime_presence, inst.phase with
      | Addon_live, (Addon_attached | Addon_observing) ->
          Option.map
            (fun source -> (source, inst.instance_id))
            (Wire_machine_stream.source_of_addon_id inst.addon_id)
      | Addon_live, (Addon_detaching | Addon_detached | Addon_failed | Addon_phase_other _)
      | Addon_retained, _ -> None)
  | None -> None

let open_machine_view ~instance_id source t =
  let subscription = { Wire_machine_stream.source; id = t.next_machine_view_id } in
  {
    t with
    machine_view = Some { subscription; instance_id; publication = None;
                          screen = Screen_waiting; screen_read = Screen_idle };
    next_machine_view_id = t.next_machine_view_id + 1;
  }

let close_machine_view ?(restore_selection = false) t =
  match t.machine_view with
  | Some view when restore_selection ->
      let addon_selected_index =
        filtered_addon_instances t
        |> List.find_index (fun (row : Wire_runtime.addon_instance) ->
               String.equal row.instance_id view.instance_id)
        |> Option.value ~default:t.addon_selected_index
      in
      { t with machine_view = None; addon_selected_index }
  | Some _ -> { t with machine_view = None }
  | None -> t

let apply_machine_publication ~subscription publication t =
  match t.machine_view with
  | Some view when Wire_machine_stream.equal_subscription subscription view.subscription ->
      (* A new frame keeps the last picture on screen until its own arrives. *)
      let screen, screen_read, read =
        match publication, view.screen_read with
        | Wire_machine_stream.Frame _, Screen_idle ->
            view.screen, Screen_reading { again = false }, Some subscription
        | Wire_machine_stream.Frame _, Screen_reading _ ->
            view.screen, Screen_reading { again = true }, None
        | (Wire_machine_stream.No_machine | Wire_machine_stream.Unavailable), Screen_idle ->
            Screen_waiting, Screen_idle, None
        | (Wire_machine_stream.No_machine | Wire_machine_stream.Unavailable), Screen_reading _ ->
            Screen_waiting, Screen_reading { again = false }, None
      in
      ( { t with machine_view = Some { view with publication = Some publication; screen; screen_read } },
        read )
  | Some _ | None -> t, None

let apply_machine_screen ~subscription result t =
  match t.machine_view with
  | Some view when Wire_machine_stream.equal_subscription subscription view.subscription ->
      (* A picture that returns after the machine stopped is not shown. *)
      let screen =
        match view.publication, result with
        | Some (Wire_machine_stream.Frame _), Ok picture -> Screen_shown picture
        | Some (Wire_machine_stream.Frame _), Error reason -> Screen_failed reason
        | Some (Wire_machine_stream.No_machine | Wire_machine_stream.Unavailable), (Ok _ | Error _)
        | None, (Ok _ | Error _) -> view.screen
      in
      let screen_read, read =
        match view.screen_read with
        | Screen_reading { again = true } -> Screen_reading { again = false }, Some subscription
        | Screen_reading { again = false } | Screen_idle -> Screen_idle, None
      in
      ({ t with machine_view = Some { view with screen; screen_read } }, read)
  | Some _ | None -> t, None

let filtered_browser_clients t =
  let items =
    match Observed.to_option t.browser_lane with
    | Some bl -> bl.clients
    | None -> []
  in
  let q = String.trim t.filter_query in
  if String.equal q "" then items
  else
    List.filter
      (fun (c : Wire_runtime.browser_client_row) ->
        contains_ci ~needle:q c.client_id
        || contains_ci ~needle:q c.browser
        || contains_ci ~needle:q c.transport
        || (match c.space with
            | Some sp -> contains_ci ~needle:q sp.space_name
            | None -> false)
        || (match c.ownership with
            | Some o -> contains_ci ~needle:q o
            | None -> false)
        || List.exists
             (fun (act : Wire_runtime.browser_interaction_row) ->
               contains_ci ~needle:q act.action
               ||
               match act.actor with
               | Some a -> contains_ci ~needle:q a
               | None -> false)
             c.interactions)
      items

let selected_browser_client t =
  let items = filtered_browser_clients t in
  List.nth_opt items
    (clamp_index (List.length items) t.browser_client_selected_index)

let filtered_browser_tabs t =
  match selected_browser_client t with
  | None -> []
  | Some cl -> (
      match Observed.to_option (browser_tabs_for ~client_id:cl.client_id t) with
      | None -> []
      | Some resp ->
          let q = String.trim t.filter_query in
          if String.equal q "" then resp.tabs
          else
            List.filter
              (fun (tb : Wire_runtime.browser_tab_row) ->
                contains_ci ~needle:q tb.title
                || contains_ci ~needle:q tb.url
                ||
                match tb.label with
                | Some l -> contains_ci ~needle:q l
                | None -> false)
              resp.tabs)

let selected_browser_tab t =
  let items = filtered_browser_tabs t in
  List.nth_opt items
    (clamp_index (List.length items) t.browser_tab_selected_index)

let apply_browser_tabs ~observed_at ~client_id resp t =
  let selected_client_matches =
    match selected_browser_client t with
    | Some cl -> String.equal cl.client_id client_id
    | None -> false
  in
  let prev_tab_id =
    if selected_client_matches then
      Option.map
        (fun (tb : Wire_runtime.browser_tab_row) -> tb.id)
        (selected_browser_tab t)
    else None
  in
  let next_map =
    let held =
      Option.value ~default:Observed.unreported
        (String_map.find_opt client_id t.browser_tabs)
    in
    String_map.add client_id
      (Observed.settle (Observed.answer ~observed_at resp) held)
      t.browser_tabs
  in
  if not selected_client_matches then
    { t with browser_tabs = next_map }
  else
    let next_t = { t with browser_tabs = next_map } in
    let tabs = filtered_browser_tabs next_t in
    let idx =
      match prev_tab_id with
      | Some want_id ->
          let rec find i = function
            | [] -> 0
            | (tb : Wire_runtime.browser_tab_row) :: rest ->
                if Int.equal tb.id want_id then i else find (i + 1) rest
          in
          find 0 tabs
      | None -> 0
    in
    let scroll =
      if idx = 0 then 0
      else
        Store_scroll.adjust_scroll ~scroll:t.browser_tab_scroll_offset idx
    in
    {
      next_t with
      browser_tab_selected_index = idx;
      browser_tab_scroll_offset = scroll;
    }

let selected_lane t =
  let lanes = filtered_lanes t in
  List.nth_opt lanes (clamp_index (List.length lanes) t.selected_index)

let select_lane_by_id lane_id t =
  let find_idx lanes =
    let rec loop i = function
      | [] -> None
      | (l : Wire_runtime.failover_lane) :: rest ->
          if String.equal l.id lane_id then Some i else loop (i + 1) rest
    in
    loop 0 lanes
  in
  let t0, idx_opt =
    match find_idx (filtered_lanes t) with
    | Some i -> (t, Some i)
    | None ->
        let cleared = { t with filter_query = "" } in
        (cleared, find_idx (filtered_lanes cleared))
  in
  match idx_opt with
  | Some idx ->
      {
        t0 with
        pending_lane_id = None;
        selected_index = idx;
        scroll_offset = Store_scroll.adjust_scroll ~scroll:t0.scroll_offset idx;
        detail_scroll_offset = 0;
      }
  | None -> { t0 with pending_lane_id = Some lane_id }

let selected_connector t =
  let cs = filtered_connectors t in
  List.nth_opt cs (clamp_index (List.length cs) t.connector_selected_index)

let selected_connector_binding t =
  Option.bind (selected_connector t) (fun c ->
    let bindings = connector_bindings c in
    List.nth_opt bindings
      (clamp_index (List.length bindings) t.connector_binding_selected_index))

(* A refresh can shrink the selected connector's binding list; the stored index
   stays on a row the screen draws. *)
let apply_connectors ~observed_at connectors t =
  let t =
    {
      t with
      connectors =
        Observed.settle (Observed.answer ~observed_at connectors) t.connectors;
    }
  in
  let length =
    match selected_connector t with
    | Some c -> List.length (connector_bindings c)
    | None -> 0
  in
  let connector_binding_selected_index =
    clamp_index length t.connector_binding_selected_index
  in
  {
    t with
    connector_binding_selected_index;
    connector_binding_scroll_offset =
      Int.min t.connector_binding_scroll_offset connector_binding_selected_index;
  }

let subscription_window_count ?now_unix t =
  let accounts =
    List.filter
      (fun acc ->
        t.show_unreported_accounts || is_account_usable ?now_unix t acc)
      (filtered_accounts t)
  in
  List.fold_left
    (fun acc (acc_row : Wire_runtime.account_usage) ->
      match acc_row.state with
      | Wire_runtime.Account_reported ws ->
          let sub_n =
            List.fold_left
              (fun n (w : Wire_runtime.usage_window) ->
                match w.utilization with
                | Wire_runtime.Util_fraction _
                | Wire_runtime.Util_percent _
                | Wire_runtime.Util_credit_unlimited
                | Wire_runtime.Util_credit_overage _ ->
                    n + 1
                | Wire_runtime.Util_usd _
                | Wire_runtime.Util_credit_balance _
                | Wire_runtime.Util_credit_retracted ->
                    n)
              0 ws
          in
          acc + sub_n
      | Wire_runtime.Account_not_reported_since_start
      | Wire_runtime.Account_reported_no_windows _ ->
          acc)
    0 accounts

let credits_list_len ?now_unix t =
  let p = partition_accounts_by_usability ?now_unix t in
  let base =
    List.length p.usable_credits
    + List.length p.usable_subscriptions
    + List.length p.usable_api_ready
  in
  let extra =
    match p.unusable with
    | [] -> 0
    | xs -> if t.show_unreported_accounts then 1 + List.length xs else 1
  in
  base + extra

let visual_row_for_selection t ~selected_index =
  match t.active_tab with
  | Nav.Runtime_efficiency_spend ->
      let groups = grouped_keeper_spend_rows t in
      let rec walk vis_row item_idx = function
        | [] -> (selected_index, selected_index)
        | (g : company_spend_group) :: rest ->
            let n = List.length g.members in
            if selected_index < item_idx + n then
              let offset = selected_index - item_idx in
              let row = vis_row + 1 + offset in
              ((if offset = 0 then vis_row else row), row)
            else walk (vis_row + 1 + n) (item_idx + n) rest
      in
      walk 0 0 groups
  | Nav.Runtime_failover_lanes ->
      let lanes = filtered_lanes t in
      let rec walk vis_row idx = function
        | [] -> (vis_row, vis_row)
        | (lane : Wire_runtime.failover_lane) :: rest ->
            let slot_n = List.length lane.runtime_ids in
            if idx >= selected_index then (vis_row, vis_row + slot_n)
            else walk (vis_row + 1 + slot_n) (idx + 1) rest
      in
      walk 0 0 lanes
  | Nav.Runtime_tools_usage ->
      let groups = grouped_tools_catalog t in
      let rec walk_dom vis_row item_idx = function
        | [] -> (selected_index, selected_index)
        | (d : tool_domain_group) :: d_rest ->
            let has_fam_hdr = List.length d.families > 1 in
            let rec walk_fam vr ii first_in_dom = function
              | [] -> walk_dom vr ii d_rest
              | (f : tool_family_group) :: f_rest ->
                  let n = List.length f.tools in
                  let fam_hdr = vr in
                  let first_item_row = if has_fam_hdr then vr + 1 else vr in
                  if selected_index < ii + n then
                    let offset = selected_index - ii in
                    let row = first_item_row + offset in
                    let hdr =
                      if offset = 0 then
                        if first_in_dom then fam_hdr - 1 else fam_hdr
                      else row
                    in
                    (max 0 hdr, row)
                  else walk_fam (first_item_row + n) (ii + n) false f_rest
            in
            walk_fam (vis_row + 1) item_idx true d.families
      in
      walk_dom 0 0 groups
  | Nav.Runtime_quotas_credits
  | Nav.Runtime_fusion
  | Nav.Runtime_connectors
  | Nav.Runtime_addons_browser ->
      (selected_index, selected_index)

let reset_detail_scroll t = { t with detail_scroll_offset = 0 }

let move_selection ?now_unix ?(pane_index = 0) ?viewport_rows ?max_detail_scroll
    ~delta t =
  match t.active_tab with
  | Nav.Runtime_quotas_credits ->
      if pane_index = 0 then
        let total = subscription_window_count ?now_unix t in
        let max_scroll =
          match max_detail_scroll with
          | Some ms -> max 0 ms
          | None ->
              let vis =
                max 1
                  (Option.value viewport_rows
                     ~default:Store_scroll.default_viewport_rows)
              in
              let truncated = total > vis && vis >= 2 in
              let visible_limit = if truncated then vis - 1 else vis in
              max 0 (total - visible_limit)
        in
        let quota_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll (t.quota_scroll_offset + delta)
        in
        { t with quota_scroll_offset }
      else
        let len = credits_list_len ?now_unix t in
        let selected_index = clamp_index len (t.selected_index + delta) in
        let scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows ~scroll:t.scroll_offset
            selected_index
        in
        { t with selected_index; scroll_offset }
  | Nav.Runtime_efficiency_spend ->
      let len = List.length (keeper_spend_display_rows t) in
      let selected_index = clamp_index len (t.selected_index + delta) in
      let header_row, vis_row = visual_row_for_selection t ~selected_index in
      let scroll_offset =
        adjust_grouped_scroll ?viewport_rows ~scroll:t.scroll_offset ~header_row
          vis_row
      in
      { t with selected_index; scroll_offset }
  | Nav.Runtime_failover_lanes ->
      if pane_index = 1 then
        let max_scroll =
          match max_detail_scroll with
          | Some ms -> max 0 ms
          | None -> (
              match selected_lane t with
              | Some lane ->
                  let vis = max 1 (Option.value viewport_rows ~default:6) in
                  max 0 (List.length lane.runtime_ids - vis)
              | None -> 0)
        in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll
            (t.detail_scroll_offset + delta)
        in
        { t with detail_scroll_offset }
      else
        let len = List.length (filtered_lanes t) in
        let selected_index = clamp_index len (t.selected_index + delta) in
        let header_row, vis_row = visual_row_for_selection t ~selected_index in
        let scroll_offset =
          adjust_grouped_scroll ?viewport_rows ~scroll:t.scroll_offset
            ~header_row vis_row
        in
        let detail_scroll_offset =
          if Int.equal selected_index t.selected_index then
            t.detail_scroll_offset
          else 0
        in
        { t with selected_index; scroll_offset; detail_scroll_offset }
  | Nav.Runtime_fusion ->
      if pane_index = 1 then
        let max_scroll =
          match max_detail_scroll with Some ms -> max 0 ms | None -> 20
        in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll (t.detail_scroll_offset + delta)
        in
        { t with detail_scroll_offset }
      else
        let len = List.length (filtered_fusion_runs t) in
        let fusion_selected_index =
          clamp_index len (t.fusion_selected_index + delta)
        in
        let fusion_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows
            ~scroll:t.fusion_scroll_offset fusion_selected_index
        in
        let detail_scroll_offset =
          if Int.equal fusion_selected_index t.fusion_selected_index then
            t.detail_scroll_offset
          else 0
        in
        {
          t with
          fusion_selected_index;
          fusion_scroll_offset;
          detail_scroll_offset;
        }
  | Nav.Runtime_tools_usage -> (
      match t.tools_subview with
      | Tools_usage_calls ->
          let buckets_n =
            match
              ( Observed.to_option t.tool_series_summary
              , Observed.to_option t.tool_series )
            with
            | Some s, _ -> List.length s.series.buckets
            | None, Some ts -> List.length ts.buckets
            | None, None -> 0
          in
          let max_scroll =
            match max_detail_scroll with
            | Some ms -> max 0 ms
            | None ->
                let vis = max 1 (Option.value viewport_rows ~default:10) in
                max 0 (buckets_n - vis)
          in
          let scroll_offset =
            Store_scroll.clamp_scroll ~max_scroll (t.scroll_offset + delta)
          in
          { t with scroll_offset }
      | Tools_catalog_tree ->
          let len = List.length (tools_catalog_display_entries t) in
          let tools_catalog_selected_index =
            clamp_index len (t.tools_catalog_selected_index + delta)
          in
          let header_row, vis_row =
            visual_row_for_selection t
              ~selected_index:tools_catalog_selected_index
          in
          let tools_catalog_scroll_offset =
            adjust_grouped_scroll ?viewport_rows
              ~scroll:t.tools_catalog_scroll_offset ~header_row vis_row
          in
          {
            t with
            tools_catalog_selected_index;
            tools_catalog_scroll_offset;
          }
      | Tools_keeper_skills ->
          if pane_index = 1 then
            let len = List.length (filtered_skill_surfaces t) in
            let skill_selected_index =
              clamp_index len (t.skill_selected_index + delta)
            in
            let skill_scroll_offset =
              Store_scroll.adjust_scroll ?viewport_rows
                ~scroll:t.skill_scroll_offset skill_selected_index
            in
            { t with skill_selected_index; skill_scroll_offset }
          else
            let max_scroll =
              match max_detail_scroll with
              | Some ms -> max 0 ms
              | None -> (
                  match Observed.to_option t.tools_dashboard with
                  | Some
                      {
                        effective_keeper_surface =
                          Some (Wire_runtime.Keeper_surface_available s);
                        _;
                      } ->
                      let vis = max 1 (Option.value viewport_rows ~default:10) in
                      max 0 (List.length s.tools + 8 - vis)
                  | Some
                      {
                        effective_keeper_surface =
                          Some (Wire_runtime.Keeper_surface_unavailable _) | None;
                        _;
                      }
                  | None ->
                      0)
            in
            let scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll (t.scroll_offset + delta)
            in
            { t with scroll_offset }
      | Tools_quality_gate ->
          if pane_index = 1 then
            let max_scroll =
              match max_detail_scroll with
              | Some ms -> max 0 ms
              | None -> (
                  let rej_n =
                    match Observed.to_option t.gate_tool_events with
                    | Some ev -> List.length ev.tool_rejections
                    | None -> 0
                  in
                  let wait_n =
                    match Observed.to_option t.keeper_waiting_inventory with
                    | Some (_, inv) -> List.length inv.rows
                    | None -> 0
                  in
                  let vis = max 1 (Option.value viewport_rows ~default:10) in
                  max 0 (rej_n + wait_n + 10 - vis))
            in
            let detail_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (t.detail_scroll_offset + delta)
            in
            { t with detail_scroll_offset }
          else
            let max_scroll =
              match max_detail_scroll with
              | Some ms -> max 0 ms
              | None -> (
                  match Observed.to_option t.tool_quality with
                  | Some tq ->
                      let vis = max 1 (Option.value viewport_rows ~default:10) in
                      let total_lines =
                        4 + Int.min 20 (List.length tq.by_tool)
                        + (if tq.failure_categories = [] then 0
                           else
                             2 + Int.min 12 (List.length tq.failure_categories))
                        + (if tq.by_keeper = [] then 0
                           else 2 + Int.min 10 (List.length tq.by_keeper))
                        + (if tq.by_runtime = [] then 0
                           else 2 + Int.min 10 (List.length tq.by_runtime))
                      in
                      max 0 (total_lines - vis)
                  | None -> 0)
            in
            let scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll (t.scroll_offset + delta)
            in
            { t with scroll_offset }
      | Tools_prompts_presets ->
          if pane_index = 1 then
            let max_scroll =
              match max_detail_scroll with Some ms -> max 0 ms | None -> 200
            in
            let detail_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (t.detail_scroll_offset + delta)
            in
            { t with detail_scroll_offset }
          else
            let len = pp_section_len t in
            let pp_selected_index =
              clamp_index len (t.pp_selected_index + delta)
            in
            let pp_scroll_offset =
              Store_scroll.adjust_scroll ?viewport_rows
                ~scroll:t.pp_scroll_offset pp_selected_index
            in
            let changed = not (Int.equal pp_selected_index t.pp_selected_index) in
            let preset_detail =
              if changed && equal_prompts_presets_section t.pp_section Sec_presets
              then Observed.absent
              else t.preset_detail
            in
            {
              t with
              pp_selected_index;
              pp_scroll_offset;
              preset_detail;
              detail_scroll_offset =
                (if changed then 0 else t.detail_scroll_offset);
            })
  | Nav.Runtime_connectors ->
      (* Panes: 0 connectors, 1 the selected connector's bindings, 2 MCP
         clients. *)
      if pane_index = 2 then
        let len = List.length (filtered_mcp_clients t) in
        let mcp_client_selected_index =
          clamp_index len (t.mcp_client_selected_index + delta)
        in
        let mcp_client_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows
            ~scroll:t.mcp_client_scroll_offset mcp_client_selected_index
        in
        { t with mcp_client_selected_index; mcp_client_scroll_offset }
      else if pane_index = 1 then
        let len =
          match selected_connector t with
          | Some c -> List.length (connector_bindings c)
          | None -> 0
        in
        let connector_binding_selected_index =
          clamp_index len (t.connector_binding_selected_index + delta)
        in
        let connector_binding_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows
            ~scroll:t.connector_binding_scroll_offset
            connector_binding_selected_index
        in
        {
          t with
          connector_binding_selected_index;
          connector_binding_scroll_offset;
        }
      else
        let len = List.length (filtered_connectors t) in
        let connector_selected_index =
          clamp_index len (t.connector_selected_index + delta)
        in
        let connector_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows
            ~scroll:t.connector_scroll_offset connector_selected_index
        in
        let moved =
          not (Int.equal connector_selected_index t.connector_selected_index)
        in
        {
          t with
          connector_selected_index;
          connector_scroll_offset;
          connector_binding_selected_index =
            (if moved then 0 else t.connector_binding_selected_index);
          connector_binding_scroll_offset =
            (if moved then 0 else t.connector_binding_scroll_offset);
        }
  | Nav.Runtime_addons_browser ->
      if t.addon_catalog_mode then
        if pane_index = 1 then
          let max_scroll =
            match max_detail_scroll with Some ms -> max 0 ms | None -> 0
          in
          let detail_scroll_offset =
            Store_scroll.clamp_scroll ~max_scroll
              (t.detail_scroll_offset + delta)
          in
          { t with detail_scroll_offset }
        else
          let entries =
            match Observed.to_option t.addon_package_catalog with
            | None -> []
            | Some cat ->
                let q = String.trim t.filter_query in
                if String.equal q "" then cat.entries
                else
                  List.filter
                    (function
                      | Wire_runtime.Catalog_issue { path; message } ->
                          contains_ci ~needle:q path
                          || contains_ci ~needle:q message
                      | Wire_runtime.Catalog_package
                          { manifest_path; title; description; ui_category; _ }
                        ->
                          contains_ci ~needle:q manifest_path
                          || contains_ci ~needle:q title
                          || Option.fold ~none:false
                               ~some:(contains_ci ~needle:q) description
                          || Option.fold ~none:false
                               ~some:(contains_ci ~needle:q) ui_category)
                    cat.entries
          in
          let len = List.length entries in
          let addon_catalog_selected_index =
            clamp_index len (t.addon_catalog_selected_index + delta)
          in
          let addon_catalog_scroll_offset =
            Store_scroll.adjust_scroll ?viewport_rows
              ~scroll:t.addon_catalog_scroll_offset
              addon_catalog_selected_index
          in
          {
            t with
            addon_catalog_selected_index;
            addon_catalog_scroll_offset;
            detail_scroll_offset = 0;
          }
      else if pane_index = 1 then
        match t.browser_right_focus with
        | `Clients ->
            let len = List.length (filtered_browser_clients t) in
            let browser_client_selected_index =
              clamp_index len (t.browser_client_selected_index + delta)
            in
            let browser_client_scroll_offset =
              Store_scroll.adjust_scroll ?viewport_rows
                ~scroll:t.browser_client_scroll_offset
                browser_client_selected_index
            in
            let changed =
              not
                (Int.equal browser_client_selected_index
                   t.browser_client_selected_index)
            in
            {
              t with
              browser_client_selected_index;
              browser_client_scroll_offset;
              browser_tab_selected_index =
                (if changed then 0 else t.browser_tab_selected_index);
              browser_tab_scroll_offset =
                (if changed then 0 else t.browser_tab_scroll_offset);
            }
        | `Tabs ->
            let len = List.length (filtered_browser_tabs t) in
            let browser_tab_selected_index =
              clamp_index len (t.browser_tab_selected_index + delta)
            in
            let browser_tab_scroll_offset =
              Store_scroll.adjust_scroll ?viewport_rows
                ~scroll:t.browser_tab_scroll_offset browser_tab_selected_index
            in
            { t with browser_tab_selected_index; browser_tab_scroll_offset }
      else
        let len = List.length (filtered_addon_instances t) in
        let addon_selected_index =
          clamp_index len (t.addon_selected_index + delta)
        in
        let addon_scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows ~scroll:t.addon_scroll_offset
            addon_selected_index
        in
        { t with addon_selected_index; addon_scroll_offset }

let set_show_unreported_accounts ?now_unix show_unreported_accounts t =
  let next = { t with show_unreported_accounts } in
  let len = credits_list_len ?now_unix next in
  let selected_index = clamp_index len next.selected_index in
  let scroll_offset =
    if selected_index < next.scroll_offset then selected_index
    else next.scroll_offset
  in
  let max_quota_scroll =
    Int.max 0 (subscription_window_count ?now_unix next - 1)
  in
  let quota_scroll_offset =
    Store_scroll.clamp_scroll ~max_scroll:max_quota_scroll
      next.quota_scroll_offset
  in
  { next with selected_index; scroll_offset; quota_scroll_offset }

let toggle_unreported_accounts ?now_unix t =
  set_show_unreported_accounts ?now_unix (not t.show_unreported_accounts) t

let set_filter filter_query t =
  {
    t with
    filter_query;
    selected_index = 0;
    scroll_offset = 0;
    quota_scroll_offset = 0;
    fusion_selected_index = 0;
    fusion_scroll_offset = 0;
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
    detail_scroll_offset = 0;
  }

let mark_stale_all t =
  {
    t with
    usage_windows = Observed.invalidate t.usage_windows;
    usage_history = Observed.invalidate t.usage_history;
    keeper_costs = Observed.invalidate t.keeper_costs;
    efficiency = Observed.invalidate t.efficiency;
    models_metrics = Observed.invalidate t.models_metrics;
    runtime_metrics = Observed.invalidate t.runtime_metrics;
    runtime_resolved = Observed.invalidate t.runtime_resolved;
    runtime_config_raw = Observed.invalidate t.runtime_config_raw;
    setup_inventory = Observed.invalidate t.setup_inventory;
    runtime_probe = Observed.invalidate t.runtime_probe;
    exact_lane_runs = Observed.invalidate t.exact_lane_runs;
    lanes_inventory = Observed.invalidate t.lanes_inventory;
    lanes_inventory_absent = false;
    lanes_inventory_auth_denied = false;
    standalone_lanes = Observed.invalidate t.standalone_lanes;
    standalone_lanes_absent = false;
    standalone_lanes_auth_denied = false;
    exact_run_detail = Observed.invalidate t.exact_run_detail;
    verification_runs = Observed.invalidate t.verification_runs;
    goal_verification_runs = Observed.invalidate t.goal_verification_runs;
    runtime_raw_preview = Observed.invalidate t.runtime_raw_preview;
    addon_declaration_doc = Observed.invalidate t.addon_declaration_doc;
    pending_addon_decl_path = None;
    addon_last_action_receipt =
      Observed.invalidate t.addon_last_action_receipt;
    addon_slice = Observed.invalidate t.addon_slice;
    browser_scene = Observed.invalidate t.browser_scene;
    browser_screenshot = Observed.invalidate t.browser_screenshot;
    browser_last_receipt = Observed.invalidate t.browser_last_receipt;
    fusion_runs = Observed.invalidate t.fusion_runs;
    fusion_detail = Observed.invalidate t.fusion_detail;
    fusion_board_evidence = Observed.invalidate t.fusion_board_evidence;
    fusion_config = Observed.invalidate t.fusion_config;
    fusion_config_auth_denied = false;
    tool_series = Observed.invalidate t.tool_series;
    tool_series_summary = Observed.invalidate t.tool_series_summary;
    tool_detail_series = Observed.invalidate t.tool_detail_series;
    tools_dashboard = Observed.invalidate t.tools_dashboard;
    tools_catalog = Observed.invalidate t.tools_catalog;
    tool_quality = Observed.invalidate t.tool_quality;
    tool_quality_absent = false;
    gate_tool_events = Observed.invalidate t.gate_tool_events;
    gate_tool_events_absent = false;
    keeper_waiting_inventory = Observed.invalidate t.keeper_waiting_inventory;
    keeper_waiting_inventory_absent_keepers = String_set.empty;
    keeper_board_attention_status =
      String_map.map Observed.invalidate t.keeper_board_attention_status;
    mcp_tools_list = Observed.invalidate t.mcp_tools_list;
    skills = Observed.invalidate t.skills;
    skill_editor_sources = Observed.invalidate t.skill_editor_sources;
    skill_editor_sources_absent = false;
    skill_editor_sources_auth_denied = false;
    skill_editor_tools = Observed.invalidate t.skill_editor_tools;
    skill_editor_tools_absent = false;
    skill_editor_tools_auth_denied = false;
    skill_editor_loaded = Observed.invalidate t.skill_editor_loaded;
    skill_editor_preview = Observed.invalidate t.skill_editor_preview;
    async_requests = Observed.invalidate t.async_requests;
    async_requests_absent = false;
    async_requests_auth_denied = false;
    prompts_catalog = Observed.invalidate t.prompts_catalog;
    prompts_absent = false;
    presets_listing = Observed.invalidate t.presets_listing;
    presets_absent = false;
    presets_auth_denied = false;
    preset_detail = Observed.invalidate t.preset_detail;
    runtime_params = Observed.invalidate t.runtime_params;
    runtime_params_absent = false;
    connectors = Observed.invalidate t.connectors;
    browser_lane = Observed.invalidate t.browser_lane;
    browser_tabs = String_map.map Observed.invalidate t.browser_tabs;
    lane_addons = Observed.invalidate t.lane_addons;
    lane_addon_asks = Observed.invalidate t.lane_addon_asks;
    addon_package_catalog = Observed.invalidate t.addon_package_catalog;
    addon_package_preview = Observed.invalidate t.addon_package_preview;
    mcp_clients = Observed.invalidate t.mcp_clients;
  }

let apply_fusion_runs_snapshot ~observed_at
    (snap : Wire_runtime.fusion_runs_snapshot) t =
  let next =
    {
      t with
      fusion_runs =
        Observed.settle (Observed.answer ~observed_at snap.runs) t.fusion_runs;
      fusion_replay = snap.replay;
      fusion_historical_evidence = snap.historical_evidence;
    }
  in
  match selected_fusion_run t with
  | None -> next
  | Some previous ->
      (match
         List.find_index
           (fun (r : Wire_runtime.fusion_run) ->
             String.equal r.run_id previous.run_id)
           (filtered_fusion_runs next)
       with
      | None -> next
      | Some index ->
          let delta = index - t.fusion_selected_index in
          { next with
            fusion_selected_index = index;
            fusion_scroll_offset = Int.max 0 (t.fusion_scroll_offset + delta) })

let apply_fusion_detail ~observed_at ~run_id detail t =
  {
    t with
    fusion_detail =
      Observed.settle (Observed.answer ~observed_at (run_id, detail)) t.fusion_detail;
  }

let fusion_detail_for ~run_id t =
  match Observed.to_option t.fusion_detail with
  | Some (id, detail) when String.equal id run_id -> Some detail
  | Some _ | None -> None

let apply_fusion_board_evidence ~observed_at ~post_id post t =
  {
    t with
    fusion_board_evidence =
      Observed.settle
        (Observed.answer ~observed_at (post_id, post))
        t.fusion_board_evidence;
  }

let fusion_board_evidence_for ~post_id t =
  match Observed.to_option t.fusion_board_evidence with
  | Some (id, post) when String.equal id post_id -> Some post
  | Some _ | None -> None

let is_retained_fusion_run ~run_id t =
  match Observed.to_option t.fusion_runs with
  | Some runs ->
      List.exists
        (fun (r : Wire_runtime.fusion_run) -> String.equal r.run_id run_id)
        runs
  | None -> false

let historical_evidence_for_run ~run_id t =
  List.find_opt
    (fun (h : Wire_runtime.fusion_historical_evidence) ->
      String.equal h.run_id run_id)
    t.fusion_historical_evidence

let apply_fusion_config ~observed_at cfg t =
  {
    t with
    fusion_config = Observed.settle (Observed.answer ~observed_at cfg) t.fusion_config;
    fusion_config_auth_denied = false;
  }

let mark_fusion_config_denied ~at ~reason t =
  {
    t with
    fusion_config = Observed.failed ~reason ~retryable:false ~at;
    fusion_config_auth_denied = true;
  }

let toggle_addon_catalog_mode t =
  {
    t with
    addon_catalog_mode = not t.addon_catalog_mode;
    addon_catalog_selected_index = 0;
    addon_catalog_scroll_offset = 0;
  }

let apply_addon_package_catalog ~observed_at cat t =
  let len = List.length cat.Wire_runtime.entries in
  {
    t with
    addon_package_catalog =
      Observed.settle (Observed.answer ~observed_at cat) t.addon_package_catalog;
    addon_catalog_selected_index = clamp_index len t.addon_catalog_selected_index;
  }

let apply_addon_package_preview ~observed_at ~manifest_path prev t =
  {
    t with
    addon_package_preview =
      Observed.settle
        (Observed.answer ~observed_at (manifest_path, prev))
        t.addon_package_preview;
  }

let filtered_addon_catalog_entries t =
  match Observed.to_option t.addon_package_catalog with
  | None -> []
  | Some cat ->
      let q = String.trim t.filter_query in
      if String.equal q "" then cat.entries
      else
        List.filter
          (function
            | Wire_runtime.Catalog_issue { path; message } ->
                contains_ci ~needle:q path || contains_ci ~needle:q message
            | Wire_runtime.Catalog_package
                { manifest_path; title; description; ui_category; _ } ->
                contains_ci ~needle:q manifest_path
                || contains_ci ~needle:q title
                || Option.fold ~none:false ~some:(contains_ci ~needle:q)
                     description
                || Option.fold ~none:false ~some:(contains_ci ~needle:q)
                     ui_category)
          cat.entries

let selected_addon_catalog_entry t =
  let xs = filtered_addon_catalog_entries t in
  List.nth_opt xs (clamp_index (List.length xs) t.addon_catalog_selected_index)

let addon_preview_for ~manifest_path t =
  match Observed.to_option t.addon_package_preview with
  | Some (p, prev) when String.equal p manifest_path -> Some prev
  | Some _ | None -> None

let apply_tool_quality ~observed_at tq t =
  {
    t with
    tool_quality = Observed.settle (Observed.answer ~observed_at tq) t.tool_quality;
    tool_quality_absent = false;
  }

let apply_gate_tool_events ~observed_at ev t =
  {
    t with
    gate_tool_events =
      Observed.settle (Observed.answer ~observed_at ev) t.gate_tool_events;
    gate_tool_events_absent = false;
  }

let apply_keeper_waiting_inventory ~observed_at ~keeper inv t =
  {
    t with
    keeper_waiting_inventory =
      Observed.settle
        (Observed.answer ~observed_at (keeper, inv))
        t.keeper_waiting_inventory;
    keeper_waiting_inventory_absent_keepers =
      String_set.remove keeper t.keeper_waiting_inventory_absent_keepers;
  }

let keeper_board_attention_status_for ~keeper t =
  match String_map.find_opt keeper t.keeper_board_attention_status with
  | Some obs -> obs
  | None -> Observed.absent

let update_keeper_board_attention_status ~keeper f t =
  let held =
    match String_map.find_opt keeper t.keeper_board_attention_status with
    | Some obs -> obs
    | None -> Observed.unreported
  in
  {
    t with
    keeper_board_attention_status =
      String_map.add keeper (f held) t.keeper_board_attention_status;
  }

let apply_keeper_board_attention_status ~observed_at ~keeper status t =
  update_keeper_board_attention_status ~keeper
    (Observed.settle (Observed.answer ~observed_at status))
    t

let is_keeper_waiting_inventory_absent ~keeper t =
  String_set.mem keeper t.keeper_waiting_inventory_absent_keepers

let mark_keeper_waiting_inventory_absent ~keeper t =
  let keeper_waiting_inventory =
    match Observed.to_option t.keeper_waiting_inventory with
    | Some (k, _) when String.equal k keeper -> Observed.absent
    | Some _ | None -> t.keeper_waiting_inventory
  in
  {
    t with
    keeper_waiting_inventory;
    keeper_waiting_inventory_absent_keepers =
      String_set.add keeper t.keeper_waiting_inventory_absent_keepers;
  }

let clear_keeper_waiting_inventory_absent ~keeper t =
  {
    t with
    keeper_waiting_inventory_absent_keepers =
      String_set.remove keeper t.keeper_waiting_inventory_absent_keepers;
  }

let keeper_waiting_inventory_for ~keeper t =
  if is_keeper_waiting_inventory_absent ~keeper t then None
  else
    match Observed.to_option t.keeper_waiting_inventory with
    | Some (k, inv) when String.equal k keeper -> Some inv
    | Some _ | None -> None

let apply_runtime_standings entries t =
  let runtime_standings =
    List.fold_left
      (fun acc (rid, st) -> String_map.add rid st acc)
      String_map.empty entries
  in
  { t with runtime_standings; runtime_standings_error = None }

let mark_runtime_standings_failed reason t =
  { t with runtime_standings_error = Some reason }

let standing_for ~runtime_id t =
  String_map.find_opt runtime_id t.runtime_standings

let degraded_standings ~now_unix t =
  String_map.fold
    (fun rid st acc ->
      if Wire_runtime.standing_is_degraded ~now_unix st then (rid, st) :: acc
      else acc)
    t.runtime_standings []
  |> List.rev

let apply_mcp_tools_list ~observed_at tools t =
  {
    t with
    mcp_tools_list =
      Observed.settle (Observed.answer ~observed_at tools) t.mcp_tools_list;
  }

let mcp_tool_schema_for ~name t =
  match Observed.to_option t.mcp_tools_list with
  | None -> None
  | Some xs ->
      List.find_opt
        (fun (e : Wire_runtime.mcp_tool_schema_entry) ->
          String.equal e.name name)
        xs

let apply_mcp_call_result ~observed_at res t =
  {
    t with
    mcp_call_result =
      Observed.settle (Observed.answer ~observed_at res) t.mcp_call_result;
  }

let next_mcp_rpc_id t =
  let id = t.mcp_next_rpc_id in
  ({ t with mcp_next_rpc_id = id + 1 }, id)

let apply_lanes_inventory ~observed_at inv t =
  {
    t with
    lanes_inventory =
      Observed.settle (Observed.answer ~observed_at inv) t.lanes_inventory;
    lanes_inventory_absent = false;
    lanes_inventory_auth_denied = false;
  }

let apply_standalone_lanes ~observed_at snap t =
  {
    t with
    standalone_lanes =
      Observed.settle (Observed.answer ~observed_at snap) t.standalone_lanes;
    standalone_lanes_absent = false;
    standalone_lanes_auth_denied = false;
  }

let apply_exact_run_detail ~observed_at ~run_id detail t =
  {
    t with
    exact_run_detail =
      Observed.settle (Observed.answer ~observed_at (run_id, detail)) t.exact_run_detail;
  }

let exact_run_detail_for ~run_id t =
  match Observed.to_option t.exact_run_detail with
  | Some (id, d) when String.equal id run_id -> Some d
  | Some _ | None -> None

let apply_verification_runs ~observed_at snap t =
  {
    t with
    verification_runs =
      Observed.settle (Observed.answer ~observed_at snap) t.verification_runs;
  }

let apply_goal_verification_runs ~observed_at snap t =
  {
    t with
    goal_verification_runs =
      Observed.settle (Observed.answer ~observed_at snap) t.goal_verification_runs;
  }

let raw_preview_warnings t =
  match Observed.to_option t.runtime_raw_preview with
  | Some res -> res.exact_output_warnings
  | None -> []

let dismiss_runtime_raw_preview t =
  { t with runtime_raw_preview = Observed.absent; detail_scroll_offset = 0 }

let apply_runtime_raw_preview ~observed_at res t =
  {
    t with
    runtime_raw_preview =
      Observed.settle (Observed.answer ~observed_at res) t.runtime_raw_preview;
    detail_scroll_offset =
      (if res.exact_output_warnings = [] then t.detail_scroll_offset else 0);
  }

let apply_addon_declaration_doc ~observed_at ~source_path doc t =
  {
    t with
    addon_declaration_doc =
      Observed.settle
        (Observed.answer ~observed_at (source_path, doc))
        t.addon_declaration_doc;
    pending_addon_decl_path = None;
  }

let apply_addon_action_receipt ~observed_at recp t =
  {
    t with
    addon_last_action_receipt =
      Observed.settle (Observed.answer ~observed_at recp) t.addon_last_action_receipt;
  }

let apply_addon_slice ~observed_at sl t =
  { t with addon_slice = Observed.settle (Observed.answer ~observed_at sl) t.addon_slice }

let addon_request_nonce =
  let pid = Unix.getpid () in
  let ms = Int64.of_float (Unix.gettimeofday () *. 1000.0) in
  Printf.sprintf "%d-%Lx" pid ms

let next_addon_request_id t =
  let n = t.addon_req_seq in
  ( { t with addon_req_seq = n + 1 },
    Printf.sprintf "tui-addon-%s-%d" addon_request_nonce n )

let apply_browser_scene ~observed_at ~tab_id sc t =
  {
    t with
    browser_scene =
      Observed.settle (Observed.answer ~observed_at (tab_id, sc)) t.browser_scene;
  }

let apply_browser_screenshot ~observed_at ~tab_id shot t =
  {
    t with
    browser_screenshot =
      Observed.settle (Observed.answer ~observed_at (tab_id, shot)) t.browser_screenshot;
  }

let apply_browser_op_receipt ~observed_at recp t =
  {
    t with
    browser_last_receipt =
      Observed.settle (Observed.answer ~observed_at recp) t.browser_last_receipt;
  }
