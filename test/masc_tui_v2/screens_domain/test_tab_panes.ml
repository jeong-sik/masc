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
        Knowledge_studio;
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

(* The rows the focused card of the Runtime screen shows, by the number in their
   names. *)
let listed ~name (m : Model.t) =
  let rect = Pane_layout.body_rect m in
  let grid = Cell_grid.create ~cols:(Rect.right rect) ~rows:(Rect.bottom rect) in
  Screen_runtime.render ~model:m ~cache:(Card.Cache.create ()) ~rect grid;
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

(* Down to the last row that is drawn, and from the end back up to the first,
   the list stays where it is. The first row to leave is [heading], if there is
   one over the list. *)
let check_list ?(heading = false) ~label ~name m =
  let press key m = fst (Update_nav_move.apply_move m key) in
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
      action_names = [];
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
    {
      client_id = Some (client_name 0);
      tabs = List.init rows_in_list tab;
      complete = true;
      unavailable_count = 0;
      error = None;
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

let check_runtime_list ?heading what ~pane_index ~name set =
  List.iter
    (fun (cols, rows) ->
      let m =
        Model.initial ~auth_session:Rbac.admin_session ~cols ~rows
          ~lang:Say.Lang_en ()
      in
      let label text = Printf.sprintf "%s at %dx%d: %s" what cols rows text in
      ignore
        (check_list ?heading ~label ~name
           {
             m with
             nav = { m.nav with workspace = Nav.Runtime; pane_index };
             runtime = set m.runtime;
           }))
    sizes

let test_addons_slide_at_the_last_row () =
  let check what ~pane_index ~name set =
    check_runtime_list what ~pane_index ~name (fun runtime ->
        set (addons_and_browser runtime))
  in
  check "Add-ons" ~pane_index:0 ~name:addon_name Fun.id;
  check "Packages" ~pane_index:0 ~name:package_name (fun runtime ->
      { runtime with addon_catalog_mode = true });
  check "Browser clients" ~pane_index:1 ~name:client_name (fun runtime ->
      { runtime with browser_right_focus = `Clients });
  check "Browser tabs" ~pane_index:1 ~name:tab_name (fun runtime ->
      { runtime with browser_right_focus = `Tabs })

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
        ] );
      ( "a click leaves the text where it was"
      , [
          Alcotest.test_case "Memory diagram" `Quick
            test_a_click_leaves_the_diagram_where_it_was;
        ] );
    ]
