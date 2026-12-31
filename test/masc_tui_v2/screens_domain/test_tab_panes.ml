(* A click acts on the card under it: every pane the mouse knows of a tab is
   where a card of that tab is drawn, whatever the size of the terminal, and a
   click beside the cards moves to none of them. A list slides when its
   selection passes the last row that is drawn. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_domain

let sizes =
  [ (80, 24); (80, 45); (100, 24); (100, 30); (120, 24); (139, 36); (160, 45); (220, 60) ]

let glyph grid ~x ~y =
  match (Cell_grid.get grid ~x ~y).glyph with
  | Cell_grid.Utf8 s -> s
  | Cell_grid.Ascii _ | Cell_grid.Empty | Cell_grid.Braille _
  | Cell_grid.Continuation ->
      ""

(* One card from corner to corner. The focused one is drawn with heavy lines. *)
let is_card grid (r : Rect.t) =
  let right = Rect.right r - 1 and bottom = Rect.bottom r - 1 in
  let shows ~light ~heavy (x, y) =
    let drawn = glyph grid ~x ~y in
    String.equal drawn light || String.equal drawn heavy
  in
  shows ~light:"╭" ~heavy:"┏" (r.x, r.y)
  && shows ~light:"╮" ~heavy:"┓" (right, r.y)
  && shows ~light:"╰" ~heavy:"┗" (r.x, bottom)
  && shows ~light:"╯" ~heavy:"┛" (right, bottom)
  && List.for_all
       (fun i -> shows ~light:"│" ~heavy:"┃" (r.x, r.y + 1 + i))
       (List.init (r.h - 2) Fun.id)

let focus pane_index (m : Model.t) = { m with nav = { m.nav with pane_index } }

let click (m : Model.t) ~x ~y =
  let press = Keymap.Input.Left_press { col = x + 1; row = y + 1 } in
  fst (Update.step ~now:Clock.Mono.zero m (Msg.Mouse_event press))

let check_tab ~render name open_tab =
  List.iter
    (fun (cols, rows) ->
      let m =
        open_tab
          (Model.initial ~auth_session:Rbac.admin_session ~cols ~rows
             ~lang:Say.Lang_en ())
      in
      let grid = Cell_grid.create ~cols ~rows in
      render ~model:m ~cache:(Card.Cache.create ()) ~rect:(Pane_layout.body_rect m) grid;
      let panes = Pane_layout.pane_rects m in
      let label what = Printf.sprintf "%s at %dx%d: %s" name cols rows what in
      Alcotest.(check int)
        (label "as many panes as the keys reach")
        (Pane_layout.focusable_pane_count m)
        (List.length panes);
      match panes with
      (* One pane has the whole body, whatever is drawn in it. *)
      | [ _ ] -> ()
      | _ ->
          List.iteri
            (fun i pane ->
              Alcotest.(check bool)
                (label (Printf.sprintf "pane %d is a card" i))
                true
                (* A screen too short for a card leaves it out. *)
                (Rect.is_empty pane || is_card grid pane))
            panes;
          let body = Pane_layout.body_rect m in
          List.iter
            (fun x ->
              if not (List.exists (Rect.contains ~x ~y:body.y) panes) then
                List.iteri
                  (fun i _ ->
                    Alcotest.(check int)
                      (label "a click beside the cards keeps the focus")
                      i
                      (click (focus i m) ~x ~y:body.y).nav.pane_index)
                  panes)
            [ body.x; Rect.right body - 1 ])
    sizes

let test_knowledge () =
  List.iter
    (fun tab ->
      check_tab ~render:Screen_knowledge.render (Say.resolve Say.Lang_en (Nav.knowledge_tab_label tab))
        (fun m ->
          {
            m with
            nav = { m.nav with workspace = Nav.Knowledge };
            knowledge = { m.knowledge with active_tab = tab };
          }))
    Nav.
      [
        Knowledge_board;
        Knowledge_wiki;
        Knowledge_artifacts;
        Knowledge_memory;
      ]

let test_runtime () =
  let check name active_tab tools_subview =
    check_tab ~render:Screen_runtime.render name (fun m ->
        {
          m with
          nav = { m.nav with workspace = Nav.Runtime };
          runtime = { m.runtime with active_tab; tools_subview };
        })
  in
  let tools name = check name Nav.Runtime_tools_usage in
  check "Connectors" Nav.Runtime_connectors Runtime_state.Tools_usage_calls;
  check "Add-ons" Nav.Runtime_addons_browser Runtime_state.Tools_usage_calls;
  tools "Keeper tools and Skills" Runtime_state.Tools_keeper_skills;
  tools "Tool quality" Runtime_state.Tools_quality_gate;
  tools "Prompts" Runtime_state.Tools_prompts_presets

let test_infra () =
  let check ?(acting_rail_open = false) name active_tab =
    check_tab ~render:Screen_infra.render name (fun m ->
        {
          m with
          nav = { m.nav with workspace = Nav.Infra };
          infra = { m.infra with active_tab; acting_rail_open };
        })
  in
  check "Sandboxes" Nav.Infra_sandboxes;
  check "Code" Nav.Infra_code;
  check "Activity & Logs" Nav.Infra_activity_logs;
  check "Activity & Logs beside who acts" ~acting_rail_open:true Nav.Infra_activity_logs

let rows_in_list = 90
let skill_name = Printf.sprintf "skill-%02d"

let skills ~rejections ~shadows : Wire_skills.skills_snapshot =
  let surface i : Wire_skills.skill_surface_entry =
    {
      reference = skill_name i;
      reference_json = None;
      kind = Wire_skills.Skill_instruction;
      summary = None;
      error = None;
    }
  in
  {
    state = "ready";
    snapshot_revision = None;
    surfaces = List.init rows_in_list surface;
    shadows;
    rejections;
  }

let render_screen (m : Model.t) =
  match m.nav.workspace with
  | Nav.Knowledge -> Screen_knowledge.render ~model:m
  | Nav.Runtime -> Screen_runtime.render ~model:m
  | Nav.Infra -> Screen_infra.render ~model:m
  | Nav.Pulse | Nav.Work | Nav.Keepers ->
      Alcotest.fail "drawn by another library"

(* The rows the focused card shows, by the number in their names. *)
let listed ~name (m : Model.t) =
  let rect = Pane_layout.body_rect m in
  let grid = Cell_grid.create ~cols:(Rect.right rect) ~rows:(Rect.bottom rect) in
  render_screen m ~cache:(Card.Cache.create ()) ~rect grid;
  let card =
    match Pane_layout.pane_rects m with
    | [ whole ] -> whole
    | panes -> List.nth panes m.nav.pane_index
  in
  let line y =
    String.init card.w (fun x ->
        match (Cell_grid.get grid ~x:(card.x + x) ~y:(card.y + y)).glyph with
        | Cell_grid.Ascii c -> c
        | Cell_grid.Empty | Cell_grid.Braille _ | Cell_grid.Utf8 _
        | Cell_grid.Continuation ->
            ' ')
  in
  let lines = List.init card.h line in
  List.filter
    (fun i -> List.exists (Text_util.contains_ci ~needle:(name i)) lines)
    (List.init rows_in_list Fun.id)

let press key m = fst (Update_nav_move.apply_move m key)

(* Down to the last row that is drawn, and from the end back up to the first,
   the list stays where it is. The first row to leave is [heading], if there is
   one over the list. *)
let check_list ?(heading = false) ~label ~name m =
  let times n key m = List.fold_left (fun m _ -> press key m) m (List.init n Fun.id) in
  let first = listed ~name m in
  let shown = List.length first in
  Alcotest.(check bool) (label "some rows are drawn, not all") true
    (shown > 0 && shown < rows_in_list);
  let on_last = times (shown - 1) Keymap.Down m in
  Alcotest.(check (list int))
    (label "the last row that is drawn does not slide the list")
    first (listed ~name on_last);
  Alcotest.(check (list int))
    (label "the row after it slides the list by one")
    (if heading then first @ [ shown ] else List.map succ first)
    (listed ~name (press Keymap.Down on_last));
  let at_end = press Keymap.End m in
  Alcotest.(check (list int))
    (label "up to its first row from the end, the list stays")
    (listed ~name at_end)
    (listed ~name (times (shown - 1) Keymap.Up at_end));
  on_last

let test_skills_slide_at_the_last_row () =
  List.iter
    (fun ((cols, rows), zoomed, found) ->
      let m =
        Model.initial ~auth_session:Rbac.admin_session ~cols ~rows
          ~lang:Say.Lang_en ()
      in
      let m =
        {
          m with
          nav = { m.nav with workspace = Nav.Runtime; zoomed; pane_index = 1 };
          runtime =
            {
              m.runtime with
              active_tab = Nav.Runtime_tools_usage;
              tools_subview = Runtime_state.Tools_keeper_skills;
              skills = Observed.known ~observed_at:Clock.Mono.zero found;
            };
        }
      in
      let label what = Printf.sprintf "%dx%d zoomed %b: %s" cols rows zoomed what in
      let on_last = check_list ~label ~name:skill_name m in
      let card = List.nth (Pane_layout.pane_rects m) (if zoomed then 0 else 1) in
      Alcotest.(check (list int))
        (label "nor does a click on its card slide it")
        (listed ~name:skill_name m)
        (listed ~name:skill_name (click on_last ~x:(card.x + 1) ~y:(card.y + 1))))
    (List.concat_map
       (fun size ->
         List.concat_map
           (fun zoomed ->
             [
               (size, zoomed, skills ~rejections:[] ~shadows:[]);
               (size, zoomed, skills ~rejections:[ "a" ] ~shadows:[ "b" ]);
             ])
           [ false; true ])
       sizes)

let addon_name = Printf.sprintf "addon-%02d"
let client_name = Printf.sprintf "client-%02d"
let tab_name = Printf.sprintf "page-%02d"
let package_name = Printf.sprintf "package-%02d"

(* The lists of the Add-ons tab, each as long as [rows_in_list]. *)
let addons_and_browser (runtime : Runtime_state.t) =
  let known v = Observed.known ~observed_at:Clock.Mono.zero v in
  let addon i : Wire_lane_addons.addon_instance =
    {
      runtime_presence = Wire_lane_addons.Addon_live;
      instance_id = addon_name i;
      addon_id = addon_name i;
      title = addon_name i;
      revision = "r1";
      phase = Wire_lane_addons.Addon_observing;
      execution_kind = None;
      resolved_image = None;
      observation_seq = 0;
      rows_count = 0;
      observation_pending = false;
      visibility_kind = None;
      visibility_keeper = None;
      host_cycles = None;
      host_waiting_count = 0;
      host_issue_kind = None;
      action_selector = Masc_tui_core.Nav.No_action_schema;
      config_declaration_id = None;
    }
  in
  let client i : Wire_browser_lane.browser_client_row =
    {
      client_id = client_name i;
      browser = "Ego";
      version = "1";
      engine_version = "1";
      transport = "ego";
      space = None;
      ownership = None;
      presence_state = None;
      presence_reason = None;
      interactions = [];
      last_activities = [];
    }
  in
  let tab i : Wire_browser_lane.browser_tab_row =
    {
      id = i;
      title = tab_name i;
      url = "about:blank";
      active = false;
      window_id = None;
      opened_by = None;
      label = None;
      dialog_present = false;
      dialog_kind = None;
    }
  in
  let addons : Wire_lane_addons.lane_addons_snapshot =
    {
      configuration_complete = true;
      declarations = [];
      instances = List.init rows_in_list addon;
      issues = [];
    }
  in
  let browser : Wire_browser_lane.browser_lane_status =
    {
      ok = true;
      available = true;
      inventory_complete = true;
      client_count = rows_in_list;
      issue_count = 0;
      automatic_browse_ok = true;
      detail = None;
      clients = List.init rows_in_list client;
      issues = [];
    }
  in
  let tabs : Wire_browser_lane.browser_tabs_response =
    Wire_browser_lane.Tabs_read {
      client_id = (client_name 0); space_id = None;
      tabs = List.init rows_in_list tab;
      coverage = All_tabs;
    }
  in
  let packages : Wire_lane_addon_packages.addon_package_catalog =
    {
      root = "/";
      entries =
        List.init rows_in_list (fun i ->
            Wire_lane_addon_packages.Catalog_issue
              { path = package_name i; message = "unreadable" });
    }
  in
  {
    runtime with
    active_tab = Nav.Runtime_addons_browser;
    lane_addons = known addons;
    browser_lane = known browser;
    browser_tabs = Runtime_state.String_map.singleton (client_name 0) (known tabs);
    addon_package_catalog = known packages;
  }

let at_every_size what check =
  List.iter
    (fun (cols, rows) ->
      let label text = Printf.sprintf "%s at %dx%d: %s" what cols rows text in
      check ~label
        (Model.initial ~auth_session:Rbac.admin_session ~cols ~rows
           ~lang:Say.Lang_en ()))
    sizes

let check_runtime_list ?heading what ~pane_index ~name set =
  at_every_size what (fun ~label (m : Model.t) ->
      ignore
        (check_list ?heading ~label ~name
           {
             m with
             nav = { m.nav with workspace = Nav.Runtime; pane_index };
             runtime = set m.runtime;
           }))

let test_addons_slide_at_the_last_row () =
  let check what ~pane_index ~name set =
    check_runtime_list what ~pane_index ~name (fun runtime ->
        set (addons_and_browser runtime))
  in
  check "Add-ons" ~pane_index:0 ~name:addon_name Fun.id;
  check "Packages" ~pane_index:0 ~name:package_name (fun runtime ->
      { runtime with addon_view = Catalog });
  check "Browser clients" ~pane_index:1 ~name:client_name (fun runtime ->
      { runtime with addon_view = Browser; browser_right_focus = `Clients });
  check "Browser tabs" ~pane_index:1 ~name:tab_name (fun runtime ->
      { runtime with addon_view = Browser; browser_right_focus = `Tabs })

let connector_name = Printf.sprintf "conn-%02d"
let channel_name = Printf.sprintf "chan-%02d"
let mcp_name = Printf.sprintf "mcp-%02d"

(* The lists of the Connectors tab. The first connector has them all, under what
   its gateway says. *)
let connectors ~server_directory (runtime : Runtime_state.t) =
  let gateway : Wire_connectors.connector_gateway =
    {
      gateway_state = Wire_connectors.Gateway_connected;
      bot_token_present = Some true;
      config_state = Wire_connectors.Config_enabled;
      trigger_policy = "mention_only";
      last_ready_at = None;
      server_directory;
    }
  in
  let binding i : Wire_connectors.connector_binding =
    {
      target = Wire_connectors.Channel_target (channel_name i);
      keeper_name = "alpha";
      stance = None;
    }
  in
  let connector i : Wire_connectors.connector_row =
    {
      connector_id = connector_name i;
      display_name = connector_name i;
      connection = Wire_connectors.Connector_connected;
      enabled = true;
      config_state = Wire_connectors.Config_enabled;
      error = None;
      configured_bindings =
        Some (Wire_connectors.Bindings_read (List.init rows_in_list binding));
      gateway = Some gateway;
    }
  in
  let client i : Wire_mcp_clients.mcp_client_row =
    {
      name = mcp_name i;
      agent_type = "agent";
      keeper_name = None;
      keeper_id = None;
      status = "active";
      current_task = None;
      session_bound_at_unix = None;
      last_seen_unix = None;
      capabilities = [];
    }
  in
  let observed_at = Clock.Mono.zero in
  { runtime with active_tab = Nav.Runtime_connectors }
  |> Runtime_connectors_store.apply_connectors ~observed_at
       (List.init rows_in_list connector)
  |> Runtime_mcp_store.apply_mcp_clients ~observed_at
       { clients = List.init rows_in_list client; read_failures = [] }

let test_connectors_slide_at_the_last_row () =
  let directory : Wire_connectors.server_directory =
    {
      bot_user_name = None;
      guild_count = 1;
      directory_state = Wire_connectors.Directory_complete;
      authentication_failed = [];
      permission_denied = [];
      directory_errors = [];
    }
  in
  List.iter
    (fun server_directory ->
      let check what ~pane_index ~name =
        check_runtime_list what ~pane_index ~name (connectors ~server_directory)
      in
      check "Connectors" ~pane_index:0 ~name:connector_name;
      check "Bindings" ~pane_index:1 ~name:channel_name;
      check "MCP clients" ~pane_index:2 ~name:mcp_name)
    [ None; Some directory ]

let spender_name = Printf.sprintf "spender-%02d"

(* The first spends the most, so the table keeps this order. *)
let spenders : Wire_keeper_costs.keeper_costs_window =
  let row i : Wire_keeper_costs.keeper_cost_row =
    {
      keeper_name = spender_name i;
      sample_count = 1;
      total_tokens = Observed.known ~observed_at:Clock.Mono.zero 1;
      total_cost_usd =
        Observed.known ~observed_at:Clock.Mono.zero (float_of_int (rows_in_list - i));
      tokens_reported_samples = 1;
      tokens_missing_samples = 0;
      cost_reported_samples = 1;
      cost_missing_samples = 0;
      rows_unread = false;
    }
  in
  {
    generated_at_unix = 0.;
    window_minutes = 1440;
    rows = List.init rows_in_list row;
  }

let test_spend_slides_at_the_last_row () =
  check_runtime_list ~heading:true "Spend" ~pane_index:0 ~name:spender_name
    (fun runtime ->
      { runtime with active_tab = Nav.Runtime_efficiency_spend }
      |> Runtime_spend_store.apply_keeper_costs ~observed_at:Clock.Mono.zero spenders)

let post_name = Printf.sprintf "post-%02d"
let leaf_name = Printf.sprintf "leaf-%02d"
let artifact_name = Printf.sprintf "work-%02d"

let board_feed ~unreadable_sources : Wire_board.board_feed =
  let post i : Wire_board.board_post =
    {
      id = post_name i;
      node_id = "node-" ^ post_name i;
      title = post_name i;
      body = "";
      author = "alpha";
      hearth = None;
      post_kind = Some Wire_board.Human_post;
      visibility = Some Wire_board.Vis_public;
      created_at_unix = 0.;
      updated_at_unix = None;
      score = 0;
      comment_count = 0;
      author_karma = Observed.unreported;
      line = None;
      extras = None;
      pinned = false;
      attachments = [];
      typed_media = [];
    }
  in
  { posts = List.init rows_in_list post; has_more = false; unreadable_sources }

(* All under one topic. *)
let wiki_index ~duplicates ~orphans : Wire_wiki.wiki_index =
  let page i : Wire_wiki.wiki_page_summary =
    {
      slug = leaf_name i;
      file = leaf_name i;
      title = leaf_name i;
      summary = "";
      source = Wire_wiki.Source_research;
      author = "alpha";
      created = "2026-12-01";
      updated = "2026-12-01";
      revision = 1;
      tags = [ "topic" ];
      backlink_count = 0;
      outgoing_link_count = 0;
      sources_count = 0;
      hearsay_count = 0;
      sha256 = "";
    }
  in
  {
    pages_total = rows_in_list;
    pages = List.init rows_in_list page;
    lint =
      {
        counts =
          {
            broken_link = 0;
            unsupported_link = 0;
            broken_media_embed = 0;
            broken_wiki_embed = 0;
            broken_artifact_embed = 0;
            invalid_embed = 0;
            unsupported_embed = 0;
            orphan = List.length orphans;
            orphan_unconfirmed = 0;
            missing_sources = 0;
            hearsay_only = 0;
            unreadable_page = 0;
            revision_log_gap = 0;
            revision_log_hole = 0;
            duplicate_title_candidates = List.length duplicates;
          };
        orphans;
        duplicate_title_candidates = duplicates;
      };
  }

let wiki_log ~entries : Wire_wiki.wiki_log_response =
  let entry idx : Wire_wiki.wiki_log_entry =
    {
      idx;
      written_at_unix = 0.;
      action = "edit";
      revision = 1;
      page = "other";
      author = None;
      note = None;
    }
  in
  {
    total_lines = entries;
    entries = List.init entries entry;
    unknown_action = 0;
    unreadable_line = 0;
    limit = entries;
  }

let artifact i : Wire_artifacts.artifact_entry =
  {
    id = artifact_name i;
    revision = 1;
    title = artifact_name i;
    summary = "";
    author = "alpha";
    created_at_unix = 0.;
    body = { sha256 = artifact_name i; bytes = 1; mime = "text/markdown" };
  }

let test_knowledge_slides_at_the_last_row () =
  let observed_at = Clock.Mono.zero in
  let check ?heading what ~name active_tab read =
    at_every_size what (fun ~label (m : Model.t) ->
        let opened =
          {
            m with
            nav = { m.nav with workspace = Nav.Knowledge; pane_index = 0 };
            knowledge = read { m.knowledge with active_tab };
          }
        in
        (* The first page or artifact to be selected adds the row of open
           documents over the list. *)
        let at_end = press Keymap.End opened in
        Alcotest.(check (list int))
          (label "the first key goes to the end and the next one does not slide it")
          (listed ~name at_end)
          (listed ~name (press Keymap.Up at_end));
        opened |> press Keymap.Down |> press Keymap.Up
        |> check_list ?heading ~label ~name
        |> ignore)
  in
  List.iter
    (fun (what, unreadable_sources) ->
      check what ~name:post_name Nav.Knowledge_board
        (Knowledge_board_store.apply_board ~observed_at
           (board_feed ~unreadable_sources)))
    [ ("Board", []); ("Board read in part", [ Wire_board.Source_votes ]) ];
  check "Artifacts" ~name:artifact_name Nav.Knowledge_artifacts
    (Knowledge_documents_store.apply_artifacts ~observed_at
       (List.init rows_in_list artifact));
  let twin : Wire_wiki.wiki_duplicate_candidate =
    { page_a = "a"; title_a = "A"; page_b = "b"; title_b = "B"; reason = "title" }
  in
  List.iter
    (fun (duplicates, orphans, entries) ->
      check ~heading:true "Wiki" ~name:leaf_name Nav.Knowledge_wiki
        (fun knowledge ->
          knowledge
          |> Knowledge_documents_store.apply_wiki_index ~observed_at
               (wiki_index ~duplicates ~orphans)
          |> Knowledge_documents_store.apply_wiki_log ~observed_at
               (wiki_log ~entries)))
    [ ([], [], 0); ([ twin ], [], 1); ([ twin; twin; twin ], [ "alone" ], 9) ]

let box_name = Printf.sprintf "box-%02d"
let file_name = Printf.sprintf "file-%02d"
let found_name = Printf.sprintf "found-%02d"
let line_name = Printf.sprintf "line-%02d"

(* These rows fill more columns than the narrower cards have room for. *)
let guests : Wire_infra.sandboxes_snapshot =
  let guest i : Wire_infra.microvm_guest =
    {
      keeper = box_name i;
      backend = "microvm";
      guest_name = "guest";
      presence = Sandboxes_graphql_t.Gp_running;
      agent_socket = Wire_infra.Socket_present { path_basename = None };
      shim_parity = Wire_infra.Shim_undeclared;
      network_mode = Wire_infra.Net_none;
      cpus = Observed.unreported;
      memory_mib = Observed.unreported;
      volume = Wire_infra.Volume_declared "volume";
      metrics_24h = Wire_infra.Tools_unobserved Sandboxes_graphql_t.Not_requested;
    }
  in
  {
    (Tui_sandbox_fixture.fleet []) with
    microvm_declared = rows_in_list;
    microvm_running = rows_in_list;
    microvm_guests = List.init rows_in_list guest;
  }

let file_tree (code : Infra_store.code_state) =
  let node i : Wire_infra.workspace_tree_node =
    {
      path = file_name i;
      label = file_name i;
      depth = 0;
      parent = "";
      has_children = false;
    }
  in
  {
    code with
    tree_loaded = true;
    children_by_dir =
      Infra_store.String_map.singleton "" (List.init rows_in_list node);
  }

let search_results (code : Infra_store.code_state) =
  let found i : Wire_infra.workspace_search_match =
    { path = found_name i; line = 1; text = "" }
  in
  let result : Wire_infra.workspace_search_result =
    {
      root = "";
      query = "word";
      matches = List.init rows_in_list found;
      truncated = false;
    }
  in
  {
    code with
    right_mode = Infra_store.Code_search_results;
    search_result =
      Observed.known ~observed_at:Clock.Mono.zero (code.scope, result);
  }

let outline_places (code : Infra_store.code_state) =
  let place i : Wire_infra.lsp_location =
    { path = found_name i; in_workspace = true; line = 1; character = 1 }
  in
  {
    code with
    right_mode = Infra_store.Code_lsp_results;
    lsp_asked = Some (Wire_infra.Lsp_outline { keeper = "alpha"; path = "a" });
    lsp_answer =
      Observed.known ~observed_at:Clock.Mono.zero
        (Wire_infra.Lsp_locations (List.init rows_in_list place));
  }

let log_lines =
  let line i : Wire_infra.system_log_entry =
    {
      seq = rows_in_list - i;
      ts = "2026-12-01T00:00:00Z";
      level = Wire_infra.Log_info;
      source = "server";
      module_name = "";
      message = line_name i;
      keeper = None;
      turn_id = None;
      category = None;
      details = `Null;
    }
  in
  List.init rows_in_list line

let test_infra_slides_at_the_last_row () =
  let check ?(zoomed = false) what ~pane_index ~name set =
    at_every_size what (fun ~label (m : Model.t) ->
        ignore
          (check_list ~label ~name
             {
               m with
               nav = { m.nav with workspace = Nav.Infra; zoomed; pane_index };
               infra = set m.infra;
             }))
  in
  let sandboxes what found =
    check what ~pane_index:0 ~name:box_name (fun infra ->
        Infra_store.apply_sandboxes ~observed_at:Clock.Mono.zero found
          { infra with active_tab = Nav.Infra_sandboxes })
  in
  sandboxes "Docker sandboxes"
    (Tui_sandbox_fixture.fleet (List.init rows_in_list box_name));
  sandboxes "MicroVM sandboxes" guests;
  let code ?zoomed what ~pane_index ~name set =
    check ?zoomed what ~pane_index ~name (fun infra ->
        { infra with active_tab = Nav.Infra_code; code = set infra.code })
  in
  code "Files" ~pane_index:0 ~name:file_name file_tree;
  List.iter
    (fun zoomed ->
      code ~zoomed "Search results" ~pane_index:1 ~name:found_name search_results;
      code ~zoomed "Places" ~pane_index:1 ~name:found_name outline_places)
    [ false; true ];
  List.iter
    (fun acting_rail_open ->
      check "Logs" ~pane_index:0 ~name:line_name (fun infra ->
          {
            infra with
            active_tab = Nav.Infra_activity_logs;
            acting_rail_open;
            logs = log_lines;
            logs_loaded = true;
          }))
    [ false; true ]

let world_graph ~scroll : Knowledge_state.memory_diagram_state =
  {
    request_id = 1;
    keeper = Knowledge_state.world_diagram_scope_key;
    event_identity = "";
    source = Knowledge_state.Diagram_source_world_graph;
    revision = 1;
    kind = Knowledge_state.Diagram_world_graph;
    mode = Knowledge_state.Diagram_mode_tree;
    render =
      Knowledge_state.Diagram_rendered
        (Knowledge_state.Diagram_text
           { lines = List.init 200 string_of_int; note = None });
    scroll;
    copy_source = "";
  }

let test_a_click_leaves_the_diagram_where_it_was () =
  let scroll = 5 in
  List.iter
    (fun (cols, rows) ->
      let m =
        Model.initial ~auth_session:Rbac.admin_session ~cols ~rows
          ~lang:Say.Lang_en ()
      in
      let m =
        {
          m with
          nav = { m.nav with workspace = Nav.Knowledge; pane_index = 1 };
          knowledge =
            {
              m.knowledge with
              active_tab = Nav.Knowledge_memory;
              memory_diagram = Some (world_graph ~scroll);
            };
        }
      in
      let card = List.nth (Pane_layout.pane_rects m) 1 in
      let clicked = click m ~x:(card.x + 1) ~y:(card.y + 1) in
      Alcotest.(check (option int))
        (Printf.sprintf "%dx%d" cols rows)
        (Some scroll)
        (Option.map
           (fun (diagram : Knowledge_state.memory_diagram_state) -> diagram.scroll)
           clicked.knowledge.memory_diagram))
    sizes

let () =
  Alcotest.run "masc_tui_tab_panes"
    [
      ( "every pane is a card"
      , [
          Alcotest.test_case "Knowledge" `Quick test_knowledge;
          Alcotest.test_case "Runtime" `Quick test_runtime;
          Alcotest.test_case "Infra" `Quick test_infra;
        ] );
      ( "a list slides at its last row"
      , [
          Alcotest.test_case "Skills" `Quick test_skills_slide_at_the_last_row;
          Alcotest.test_case "Add-ons and browser" `Quick
            test_addons_slide_at_the_last_row;
          Alcotest.test_case "Connectors" `Quick
            test_connectors_slide_at_the_last_row;
          Alcotest.test_case "Spend" `Quick test_spend_slides_at_the_last_row;
          Alcotest.test_case "Knowledge" `Quick
            test_knowledge_slides_at_the_last_row;
          Alcotest.test_case "Infra" `Quick test_infra_slides_at_the_last_row;
        ] );
      ( "a click leaves the text where it was"
      , [
          Alcotest.test_case "Memory diagram" `Quick
            test_a_click_leaves_the_diagram_where_it_was;
        ] );
    ]
