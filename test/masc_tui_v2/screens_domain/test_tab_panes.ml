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
    surfaces = List.init 90 surface;
    shadows;
    rejections;
  }

let skills_drawn (m : Model.t) =
  let rect = Pane_layout.body_rect m in
  let grid = Cell_grid.create ~cols:(Rect.right rect) ~rows:(Rect.bottom rect) in
  Screen_runtime.render ~model:m ~cache:(Card.Cache.create ()) ~rect grid;
  let line y =
    String.init rect.w (fun x ->
        match (Cell_grid.get grid ~x:(rect.x + x) ~y:(rect.y + y)).glyph with
        | Cell_grid.Ascii c -> c
        | Cell_grid.Empty | Cell_grid.Braille _ | Cell_grid.Utf8 _
        | Cell_grid.Continuation ->
            ' ')
  in
  let lines = List.init rect.h line in
  List.filter
    (fun i -> List.exists (Text_util.contains_ci ~needle:(skill_name i)) lines)
    (List.init 90 Fun.id)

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
      let down times =
        List.fold_left
          (fun m _ -> fst (Update_nav_move.apply_move m Keymap.Down))
          m (List.init times Fun.id)
      in
      let label what = Printf.sprintf "%dx%d zoomed %b: %s" cols rows zoomed what in
      let first = skills_drawn m in
      let shown = List.length first in
      Alcotest.(check (list int))
        (label "the last row that is drawn does not slide the list")
        first
        (skills_drawn (down (shown - 1)));
      let card = List.nth (Pane_layout.pane_rects m) (if zoomed then 0 else 1) in
      Alcotest.(check (list int))
        (label "nor does a click on its card")
        first
        (skills_drawn (click (down (shown - 1)) ~x:(card.x + 1) ~y:(card.y + 1)));
      Alcotest.(check (list int))
        (label "the row after it slides the list by one")
        (List.map succ first)
        (skills_drawn (down shown)))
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
      , [ Alcotest.test_case "Skills" `Quick test_skills_slide_at_the_last_row ] );
      ( "a click leaves the text where it was"
      , [
          Alcotest.test_case "Memory diagram" `Quick
            test_a_click_leaves_the_diagram_where_it_was;
        ] );
    ]
