open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L
let theme = Theme.of_preset Theme.Midnight

let char_key ?(shift = false) s : Input_decoder.key_event =
  {
    key = Input_decoder.Char s;
    mods = { Input_decoder.no_mods with shift };
  }

let special_key k : Input_decoder.key_event =
  { key = k; mods = Input_decoder.no_mods }

let step ?(now = t1) m ev = Update.step ~now m (Msg.Key_event ev)

let cell_text (c : Cell_grid.cell) =
  match c.glyph with
  | Cell_grid.Empty -> " "
  | Cell_grid.Ascii ch -> String.make 1 ch
  | Cell_grid.Braille m -> Cell_grid.braille_utf8 m
  | Cell_grid.Utf8 s -> s
  | Cell_grid.Continuation -> ""

let check_max_width ~label ~width lines =
  List.iteri
    (fun idx text ->
      let dw = Grapheme.display_width text in
      if dw > width then
        Alcotest.failf
          "%s: line %d exceeded width %d (got %d): %S" label idx width dw text)
    lines

let check_styled_max_width ~label ~width (lines : Update_nav.styled_line list) =
  List.iteri
    (fun idx (ln : Update_nav.styled_line) ->
      match ln.tone with
      | Update_nav.Line_section -> ()
      | Update_nav.Line_plain | Update_nav.Line_selected | Update_nav.Line_ok
      | Update_nav.Line_warn | Update_nav.Line_error | Update_nav.Line_accent ->
          let dw = Grapheme.display_width ln.text in
          if dw > width then
            Alcotest.failf
              "%s: line %d exceeded width %d (got %d): %S" label idx width dw
              ln.text)
    lines

(* ========================================================================= *)
(* 1. UI Primitives: Json_tree, Html_doc, Chat_transcript hanging wrap       *)
(* ========================================================================= *)

let test_prefixed_payload_preserves_structure () =
  let wrap width prefix payload =
    Chat_transcript.wrap_prefixed_lines ~width ~prefix payload
  in
  Alcotest.(check (list string)) "retain prefix spacing and remove controls"
    [ "    key: value  with spaces" ]
    (wrap 80 "\027[36m    key: \027[0m" "value  with spaces\000");
  Alcotest.(check (list string)) "retain nesting in a multiline payload"
    [ "  jobs:"; "    build:"; "      steps:"; "        - run: make" ]
    (wrap 80 "  " "jobs:\n  build:\n    steps:\n      - run: make");
  Alcotest.(check (list string)) "retain nesting through overflow"
    [ "    step: one"; "    two three" ]
    (wrap 14 "  " "  step: one two three");
  Alcotest.(check (list string)) "deep indentation leaves room for wide clusters"
    [ "    한"; "    글" ] (wrap 6 "" "     한글");
  Alcotest.(check (list string)) "wrap a whitespace-only literal row"
    [ "   "; "   "; "  " ] (wrap 3 "" "        ");
  Alcotest.(check string) "keep aligned columns across multiple breaks"
    "a           b" (String.concat "" (wrap 4 "" "a           b"));
  Alcotest.(check (list string)) "strip bidi controls; keep grapheme clusters"
    [ "  👩‍🔬" ] (wrap 4 "" "  \u{202E}👩‍🔬");
  Alcotest.(check (list string)) "indivisible two-cell glyph in a one-cell pane"
    [ "…" ] (wrap 1 "" "👩‍🔬")

let test_json_tree_deep_expand_and_control_sanitization () =
  let rec make_deep depth =
    if depth <= 0 then
      `Assoc
        [
          ( String.make 80 'k'
          , `String "line1\nline2\twith\rcontrols_and_한글_payload_0123456789" );
        ]
    else `Assoc [ ("level_" ^ Int.to_string depth, make_deep (depth - 1)) ]
  in
  let deep = make_deep 16 in
  let flat_default =
    Json_tree.flatten ~max_depth:2 ~redact_secrets:true deep
  in
  let flat_expanded =
    Json_tree.flatten ~max_depth:2
      ~expanded:[ "$.level_16.level_15" ]
      ~redact_secrets:true deep
  in
  Alcotest.(check bool)
    "explicit ~expanded opens nodes beyond max_depth"
    true
    (List.length flat_expanded > List.length flat_default);
  let flat_full =
    Json_tree.flatten ~max_depth:20 ~redact_secrets:true deep
  in
  List.iter
    (fun w ->
      let grid = Cell_grid.create ~cols:w ~rows:22 in
      let rect = Rect.make ~x:0 ~y:0 ~w ~h:22 in
      ignore (Json_tree.draw grid ~rect ~theme ~scroll:0 flat_full);
      for row = 0 to 21 do
        for col = 0 to w - 1 do
          let ch = cell_text (Cell_grid.get grid ~x:col ~y:row) in
          if
            String.contains ch '\n'
            || String.contains ch '\r'
            || String.contains ch '\t'
          then
            Alcotest.failf
              "Json_tree.draw leaked control char at w=%d (%d,%d): %S" w col row
              ch
        done
      done;
      (* Deepest row at depth 16 must still draw visible non-space content *)
      let bottom_row =
        let buf = Buffer.create w in
        for col = 0 to w - 1 do
          Buffer.add_string buf (cell_text (Cell_grid.get grid ~x:col ~y:16))
        done;
        String.trim (Buffer.contents buf)
      in
      Alcotest.(check bool)
        (Printf.sprintf "depth 16 stays visible at width=%d" w)
        true
        (String.length bottom_row > 0))
    [ 24; 40; 80; 120 ]

let test_html_doc_wide_table_and_narrow_wrap () =
  let cols_hdr =
    List.init 12 (fun i -> Printf.sprintf "<th>Col%02d</th>" i)
    |> String.concat ""
  in
  let cols_row =
    List.init 12 (fun i ->
        Printf.sprintf "<td>token_%02d_%s_한글</td>" i (String.make 24 'x'))
    |> String.concat ""
  in
  let html =
    Printf.sprintf
      "<html><body><h1>Title %s</h1><table><thead><tr>%s</tr></thead><tbody><tr>%s</tr></tbody></table><pre>%s</pre></body></html>"
      (String.make 120 'H') cols_hdr cols_row (String.make 140 'P')
  in
  List.iter
    (fun w ->
      let rendered = Html_doc.render_lines ~width:w ~theme ~lang:Say.Lang_en html in
      Alcotest.(check bool)
        (Printf.sprintf "Html_doc renders non-empty lines at width=%d" w)
        true
        (List.length rendered > 0);
      let eff_w = Int.max 4 w in
      let plain_lines =
        List.map (fun (ln : Html_doc.rendered_line) -> ln.text) rendered
      in
      check_max_width
        ~label:(Printf.sprintf "Html_doc w=%d" w)
        ~width:eff_w plain_lines)
    [ 8; 20; 48; 80; 120; 200 ]

let test_chat_transcript_tool_output_single_pass_wrap () =
  (* Reproduces @ego-qa #5: 38-param args + huge unbroken hex/path values *)
  let long_hex = String.concat "" (List.init 25 (fun _ -> "0123456789abcdef")) in
  let big_json =
    `Assoc
      (List.init 38 (fun i ->
           ( Printf.sprintf "param_%02d_extremely_long_key_name" i
           , `String
               (Printf.sprintf "val_%02d_%s_한글테스트" i
                  (if i = 0 then long_hex else String.make 60 'a')) )))
    |> Yojson.Safe.to_string
  in
  List.iter
    (fun w ->
      let shown_res, hidden_res =
        Chat_transcript.tool_output_display_lines ~theme
          ~tools_mode:Slash.Tools_results ~width:w big_json
      in
      Alcotest.(check int)
        (Printf.sprintf "Tools_results caps at 12 preview lines (w=%d)" w)
        12 (List.length shown_res);
      Alcotest.(check bool)
        (Printf.sprintf "Tools_results reports hidden lines > 0 (w=%d)" w)
        true (hidden_res > 0);
      let shown_full, _ =
        Chat_transcript.tool_output_display_lines ~theme
          ~tools_mode:Slash.Tools_full ~width:w big_json
      in
      Alcotest.(check bool)
        (Printf.sprintf "Tools_full shows more lines than Tools_results (w=%d)" w)
        true
        (List.length shown_full > List.length shown_res);
      let texts =
        List.map
          (fun (ln : Markdown.rendered_line) ->
            ln.spans
            |> List.map (fun (sp : Markdown.styled_span) -> sp.text)
            |> String.concat "")
          shown_res
      in
      let body_w = Int.max 1 (w - 4) in
      check_max_width
        ~label:(Printf.sprintf "tool_output w=%d" w)
        ~width:body_w texts;
      (* Ensure no 4-char orphan chopping bug on the first wrapped lines *)
      let non_empty_first_5 =
        List.filteri (fun i _ -> i < 5) texts
        |> List.filter (fun s -> String.length (String.trim s) > 0)
      in
      List.iteri
        (fun i s ->
          let trimmed_w = Grapheme.display_width (String.trim s) in
          if i < 3 && body_w >= 40 && trimmed_w <= 6 then
            Alcotest.failf
              "4-char orphan wrap regression at w=%d line %d: %S" w i s)
        non_empty_first_5)
    [ 48; 80; 120; 170 ]

(* ========================================================================= *)
(* 2. Split Resize & Clamping Across All 6 Workspaces + Inspectors           *)
(* ========================================================================= *)

let test_keymap_split_bindings_and_zero_collisions () =
  Alcotest.(check int) "zero keymap collisions" 0
    (List.length (Keymap.collisions ()));
  let nav_chain = Keymap.scope_chain_of_focus (Nav.Workspace_focused Nav.Pulse) in
  let check_act label ev expected =
    match Keymap.dispatch ~scope_chain:nav_chain ev with
    | Some act ->
        Alcotest.(check bool) label true (Keymap.equal_action act expected)
    | None -> Alcotest.failf "%s: expected dispatch" label
  in
  check_act "'=' dispatches Reset_pane_sizes" (char_key "=")
    Keymap.Reset_pane_sizes;
  check_act "'{' dispatches Step_revision Prev" (char_key "{")
    (Keymap.Step_revision Keymap.Prev);
  check_act "'}' dispatches Step_revision Next" (char_key "}")
    (Keymap.Step_revision Keymap.Next);
  check_act "'[' stays Sub_tab Prev" (char_key "[")
    (Keymap.Sub_tab Keymap.Prev);
  check_act "']' stays Sub_tab Next" (char_key "]")
    (Keymap.Sub_tab Keymap.Next)

let test_effective_split_ratio_for_width_clamping () =
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:84 ~rows:26
      ()
  in
  let m_max = Model.adjust_split_ratio ~delta:0.50 m0 in
  let m_min = Model.adjust_split_ratio ~delta:(-0.50) m0 in
  (* Narrow 84-col split: both panes must keep >= 24 cols *)
  let r_hi =
    Model.effective_split_ratio_for_width ~total_w:84 ~base:0.60 m_max
  in
  let left_hi = int_of_float (Float.floor (82.0 *. r_hi)) in
  let right_hi = 82 - left_hi in
  Alcotest.(check bool) "narrow right pane >= 24 cols" true (right_hi >= 24);
  Alcotest.(check bool) "narrow left pane >= 24 cols" true (left_hi >= 24);
  let r_lo =
    Model.effective_split_ratio_for_width ~total_w:84 ~base:0.32 m_min
  in
  let left_lo = int_of_float (Float.floor (82.0 *. r_lo)) in
  let right_lo = 82 - left_lo in
  Alcotest.(check bool) "narrow left pane >= 24 cols at min" true (left_lo >= 24);
  Alcotest.(check bool) "narrow right pane >= 24 cols at min" true (right_lo >= 24);
  (* Wide 200-col split responds monotonically to delta *)
  let r_base =
    Model.effective_split_ratio_for_width ~total_w:200 ~base:0.48 m0
  in
  let r_wide =
    Model.effective_split_ratio_for_width ~total_w:200 ~base:0.48 m_max
  in
  let r_narrow =
    Model.effective_split_ratio_for_width ~total_w:200 ~base:0.48 m_min
  in
  Alcotest.(check bool) "wide ratio > base > narrow" true
    (r_wide > r_base && r_base > r_narrow);
  (* Wiki_card_layout responds to split_ratio_delta *)
  let rect200 = Rect.make ~x:0 ~y:0 ~w:200 ~h:40 in
  let f0 = Wiki_card_layout.frame ~zoomed:false Layout.Wide rect200 in
  let f_hi =
    Wiki_card_layout.frame ~split_ratio_delta:0.16 ~zoomed:false Layout.Wide
      rect200
  in
  Alcotest.(check bool) "Wiki split responds to split_ratio_delta" true
    (f_hi.aside.w > f0.aside.w && f_hi.preview.w < f0.preview.w);
  (* Code_review_layout reflects sidebar_width & left_ratio *)
  let cw_default =
    Code_review_layout.effective_diff_pane_width ~viewport_cols:200
      ~sidebar_docked:true ()
  in
  let cw_wider_left =
    Code_review_layout.effective_diff_pane_width ~sidebar_width:32
      ~left_ratio:0.48 ~viewport_cols:200 ~sidebar_docked:true ()
  in
  Alcotest.(check bool)
    "Code_review_layout narrows diff pane when sidebar & left_ratio grow" true
    (cw_wider_left < cw_default)

let test_split_resize_across_all_6_workspaces_and_verification_json () =
  let base =
    Model.initial ~auth_session:Rbac.admin_session ~cols:160 ~rows:44
      ()
  in
  let base = { base with nav = { base.nav with sidebar_open = Some false } } in
  let sample_verif : Wire_work.verification_request =
    {
      request_id = "ver-split-1";
      task_id = "task-1";
      task_title = "Split verification";
      submitted_by = "alpha";
      created_at_unix = Some 1700000000.0;
      completion_contract = [ "check" ];
      required_artifacts = [];
      submitted_evidence = Wire_work.Submitted [];
      evidence_projection_error = None;
      review_observation = None;
    }
  in
  let cases : (string * Model.t) list =
    [
      ("Pulse", { base with nav = { base.nav with workspace = Nav.Pulse } });
      ( "Work/Pipeline"
      , {
          base with
          nav = { base.nav with workspace = Nav.Work };
          work = Work_store.set_tab Nav.Work_pipeline base.work;
        } );
      ( "Work/Tasks"
      , {
          base with
          nav = { base.nav with workspace = Nav.Work };
          work = Work_store.set_tab Nav.Work_tasks base.work;
        } );
      ( "Work/Schedules"
      , {
          base with
          nav = { base.nav with workspace = Nav.Work };
          work = Work_store.set_tab Nav.Work_schedules base.work;
        } );
      ( "Work/Harness"
      , {
          base with
          nav = { base.nav with workspace = Nav.Work };
          work = Work_store.set_tab Nav.Work_harness base.work;
        } );
      ( "Knowledge/Board"
      , {
          base with
          nav = { base.nav with workspace = Nav.Knowledge };
          knowledge = Knowledge_store.set_tab Nav.Knowledge_board base.knowledge;
        } );
      ( "Knowledge/Wiki"
      , {
          base with
          nav = { base.nav with workspace = Nav.Knowledge };
          knowledge = Knowledge_store.set_tab Nav.Knowledge_wiki base.knowledge;
        } );
      ( "Knowledge/Artifacts (single-rev)"
      , {
          base with
          nav = { base.nav with workspace = Nav.Knowledge };
          knowledge =
            Knowledge_store.set_tab Nav.Knowledge_artifacts base.knowledge;
        } );
      ( "Knowledge/Memory"
      , {
          base with
          nav = { base.nav with workspace = Nav.Knowledge };
          knowledge =
            Knowledge_store.set_tab Nav.Knowledge_memory base.knowledge;
        } );
      ( "Keepers"
      , { base with nav = { base.nav with workspace = Nav.Keepers } } );
      ( "Runtime/Quotas"
      , {
          base with
          nav = { base.nav with workspace = Nav.Runtime };
          runtime =
            Runtime_store.set_tab Nav.Runtime_quotas_credits base.runtime;
        } );
      ( "Runtime/Failover"
      , {
          base with
          nav = { base.nav with workspace = Nav.Runtime };
          runtime =
            Runtime_store.set_tab Nav.Runtime_failover_lanes base.runtime;
        } );
      ( "Runtime/Fusion"
      , {
          base with
          nav = { base.nav with workspace = Nav.Runtime };
          runtime = Runtime_store.set_tab Nav.Runtime_fusion base.runtime;
        } );
      ( "Runtime/Tools/Prompts"
      , {
          base with
          nav = { base.nav with workspace = Nav.Runtime };
          runtime =
            base.runtime
            |> Runtime_store.set_tab Nav.Runtime_tools_usage
            |> Runtime_store.set_tools_subview
                 Runtime_store.Tools_prompts_presets;
        } );
      ( "Runtime/Addons"
      , {
          base with
          nav = { base.nav with workspace = Nav.Runtime };
          runtime =
            Runtime_store.set_tab Nav.Runtime_addons_browser base.runtime;
        } );
      ( "Infra/Sandboxes"
      , {
          base with
          nav = { base.nav with workspace = Nav.Infra };
          infra = Infra_store.set_tab Nav.Infra_sandboxes base.infra;
        } );
      ( "Infra/Repos"
      , {
          base with
          nav = { base.nav with workspace = Nav.Infra };
          infra = Infra_store.set_tab Nav.Infra_repos_changes base.infra;
        } );
      ( "Infra/Logs"
      , {
          base with
          nav = { base.nav with workspace = Nav.Infra };
          infra = Infra_store.set_tab Nav.Infra_activity_logs base.infra;
        } );
      ( "Infra/Code (browse)"
      , {
          base with
          nav = { base.nav with workspace = Nav.Infra };
          infra = Infra_store.set_tab Nav.Infra_code base.infra;
        } );
      ( "Verification_inspector + JSON sidecar"
      , {
          base with
          nav =
            {
              base.nav with
              workspace = Nav.Work;
              inspector = Some (Nav.Verification_inspector "ver-split-1");
            };
          work =
            Work_store.apply_verifications ~observed_at:t0 [ sample_verif ]
              base.work;
          infra = { base.infra with show_raw_json = true };
        } );
    ]
  in
  let first_pane_w m =
    match Model.pane_rects m with r :: _ -> r.w | [] -> 0
  in
  List.iter
    (fun (label, m0) ->
      let w0 = first_pane_w m0 in
      let m1, _ = step m0 (char_key "}") in
      let m2, _ = step m1 (char_key "}") in
      Alcotest.(check bool)
        (label ^ ": '}' increases split_ratio_delta")
        true
        (m2.nav.split_ratio_delta > m0.nav.split_ratio_delta);
      let w2 = first_pane_w m2 in
      Alcotest.(check bool)
        (label ^ ": '}' widens pane 0 in Model.pane_rects")
        true (w2 > w0);
      let m_narrow, _ = step m0 (char_key "{") in
      let m_narrow2, _ = step m_narrow (char_key "{") in
      Alcotest.(check bool)
        (label ^ ": '{' decreases split_ratio_delta")
        true
        (m_narrow2.nav.split_ratio_delta < m0.nav.split_ratio_delta);
      let w_narrow = first_pane_w m_narrow2 in
      Alcotest.(check bool)
        (label ^ ": '{' narrows pane 0 in Model.pane_rects")
        true (w_narrow < w0);
      let m_reset, _ = step m2 (char_key "=") in
      Alcotest.(check (float 1e-6))
        (label ^ ": '=' resets split_ratio_delta to 0.0")
        0.0 m_reset.nav.split_ratio_delta;
      Alcotest.(check int)
        (label ^ ": '=' restores pane 0 width")
        w0 (first_pane_w m_reset))
    cases;
  (* Keepers split also updates Chat_transcript.keeper_content_rect_size *)
  let m_keep0 =
    { base with nav = { base.nav with workspace = Nav.Keepers } }
  in
  let cw0, _ =
    Chat_transcript.keeper_content_rect_size ~embedded:true ~model:m_keep0
  in
  let m_keep1, _ = step m_keep0 (char_key "}") in
  let m_keep2, _ = step m_keep1 (char_key "}") in
  let cw2, _ =
    Chat_transcript.keeper_content_rect_size ~embedded:true ~model:m_keep2
  in
  Alcotest.(check bool)
    "Keepers '}' updates Chat_transcript.keeper_content_rect_size"
    true (cw2 < cw0)

(* ========================================================================= *)
(* 3. All 5 Inspectors + Detail Panes: Wrap, Fold, Scroll-Bound Parity       *)
(* ========================================================================= *)

let test_tool_inspector_wrap_fold_and_unreadable_access () =
  let params = List.init 38 (fun i -> Printf.sprintf "param_%02d_long_name" i) in
  let entry : Wire_runtime.tool_catalog_entry =
    {
      name = "masc_extreme_tool";
      domain = "ops";
      family = "stress";
      surfaces = [ "mcp"; "http"; "cli" ];
      public_names = [ "masc_extreme_tool_public_alias_0123456789" ];
      direct_call_allowed = Some true;
      doc_refs = [ "docs/very/long/path/to/tool/reference/document.md" ];
      description =
        Some
          (String.concat "\n\n"
             (List.init 10 (fun i ->
                  Printf.sprintf "Paragraph %d: %s" i (String.make 90 'd'))));
      required_permission =
        Wire_runtime.Field_unreadable "unknown permission token foo_bar";
      visibility = Wire_runtime.Field_reported Wire_runtime.Visibility_default;
      calls_count = Observed.known ~observed_at:t0 42;
      failure_count = 1;
      failure_rate_pct = Observed.known ~observed_at:t0 2.4;
      p95_ms = Some 45.0;
    }
  in
  let schema : Wire_runtime.mcp_tool_schema_entry =
    {
      name = "masc_extreme_tool";
      description = entry.description;
      param_names = params;
      required_params = [ "param_00_long_name"; "param_01_long_name" ];
      input_schema = `Assoc [];
    }
  in
  let mcp_res : Wire_runtime.mcp_tool_call_result =
    {
      tool_name = "masc_extreme_tool";
      is_error = false;
      content_texts =
        [
          String.concat "\n"
            (List.init 60 (fun i ->
                 Printf.sprintf "out_row_%02d: %s" i (String.make 100 'x')));
        ];
      structured_json = None;
      raw_error = None;
    }
  in
  let base =
    Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:32
      ()
  in
  let rt =
    base.runtime
    |> Runtime_store.apply_tools_dashboard ~observed_at:t0
         {
           is_warming = false;
           registered_count = 1;
           distinct_tools_called = 1;
           total_calls = 42;
           entries = [ entry ];
           effective_keeper_surface = None;
           volume_gc_summary = None;
           keeper_cleanup_summary = None;
         }
    |> Runtime_store.apply_mcp_tools_list ~observed_at:t0 [ schema ]
    |> Runtime_store.apply_mcp_call_result ~observed_at:t0 mcp_res
  in
  let m0, _ =
    Update_nav.open_inspector { base with runtime = rt }
      (Nav.Tool_inspector "masc_extreme_tool")
  in
  Alcotest.(check bool) "Tool_inspector opens in Fold_compact" true
    (Model.equal_fold_mode m0.nav.inspector_fold Model.Fold_compact);
  List.iter
    (fun w ->
      let lines_c =
        Update_nav.tool_inspector_lines ~width:w ~theme m0
          ~tool_name:"masc_extreme_tool"
      in
      check_styled_max_width
        ~label:(Printf.sprintf "Tool_inspector compact w=%d" w)
        ~width:w lines_c)
    [ 24; 60; 100; 180 ];
  let compact_lines =
    Update_nav.tool_inspector_lines ~width:80 ~theme m0
      ~tool_name:"masc_extreme_tool"
  in
  (* Unreadable Access must appear near the top before Schema/MCP Out *)
  let access_idx =
    List.find_index
      (fun (ln : Update_nav.styled_line) ->
        ln.tone = Update_nav.Line_warn && String.starts_with ~prefix:"Access:" ln.text)
      compact_lines
  in
  Alcotest.(check bool) "unreadable Access is near top (idx <= 4)" true
    (match access_idx with Some i -> i <= 4 | None -> false);
  (* [Space] expands Schema + full MCP output *)
  let m_exp, _ = step m0 (char_key " ") in
  Alcotest.(check bool) "[Space] toggles to Fold_expanded" true
    (Model.equal_fold_mode m_exp.nav.inspector_fold Model.Fold_expanded);
  let expanded_lines =
    Update_nav.tool_inspector_lines ~width:80 ~theme m_exp
      ~tool_name:"masc_extreme_tool"
  in
  check_styled_max_width ~label:"Tool_inspector expanded w=80" ~width:80
    expanded_lines;
  Alcotest.(check bool) "expanded has strictly more lines than compact" true
    (List.length expanded_lines > List.length compact_lines);
  (* End -> Space re-fold clamps inspector_scroll_offset cleanly *)
  let m_end, _ = step m_exp (special_key Input_decoder.End) in
  let end_exp = m_end.nav.inspector_scroll_offset in
  Alcotest.(check bool) "expanded End scrolls > 0" true (end_exp > 0);
  let m_refold, _ = step m_end (char_key " ") in
  Alcotest.(check bool) "refold clamps scroll <= compact end" true
    (m_refold.nav.inspector_scroll_offset <= end_exp);
  (* close_inspector resets inspector_fold *)
  let m_closed, _ = Update_nav.close_inspector m_exp in
  Alcotest.(check bool) "close_inspector resets inspector_fold to Fold_compact"
    true
    (Model.equal_fold_mode m_closed.nav.inspector_fold Model.Fold_compact)

let test_skill_and_exact_run_and_file_and_verification_inspectors () =
  let base =
    Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:30
      ()
  in
  (* 1. Skill_inspector *)
  let rt_sk =
    base.runtime
    |> Runtime_store.apply_skill_editor_loaded ~observed_at:t0
         ~reference:"extreme-skill"
         {
           reference = "extreme-skill";
           reference_json = `Assoc [];
           snapshot_revision = "rev-999999999999999";
           source_text =
             String.concat "\n"
               [
                 "# Extreme Skill " ^ String.make 120 'S';
                 "한글과 긴 경로 https://example.com/" ^ String.make 150 'p';
               ];
           access = Wire_runtime.Skill_read_write;
         }
    |> Runtime_store.apply_skill_editor_preview ~observed_at:t0
         {
           reference = Some "extreme-skill";
           kind = Some "guide";
           activation_tool = None;
           execution = None;
           body_bytes = Some 512;
           diagnostics =
             List.init 10 (fun i ->
                 Printf.sprintf "diagnostic_%02d: %s" i (String.make 90 'w'));
         }
  in
  let m_sk, _ =
    Update_nav.open_inspector { base with runtime = rt_sk }
      (Nav.Skill_inspector "extreme-skill")
  in
  let sk_c =
    Update_nav.skill_inspector_lines ~width:60 m_sk ~reference:"extreme-skill"
  in
  check_styled_max_width ~label:"Skill compact w=60" ~width:60 sk_c;
  let m_sk_exp, _ = step m_sk (char_key " ") in
  let sk_e =
    Update_nav.skill_inspector_lines ~width:60 m_sk_exp
      ~reference:"extreme-skill"
  in
  check_styled_max_width ~label:"Skill expanded w=60" ~width:60 sk_e;
  Alcotest.(check bool) "Skill [Space] expands diagnostics & metadata" true
    (List.length sk_e > List.length sk_c);

  (* 2. Exact_run_inspector *)
  let make_obj n pfx =
    `Assoc
      (List.init n (fun i ->
           ( Printf.sprintf "%s_key_%02d" pfx i
           , `String (Printf.sprintf "%s_val_%s" pfx (String.make 80 'v')) )))
  in
  let rt_ex =
    base.runtime
    |> Runtime_store.apply_exact_run_detail ~observed_at:t0 ~run_id:"run-x"
         {
           run_id = "run-x";
           run_kind = "exact_output";
           lane = "verifier";
           subject_id = Some "task-extreme-0123456789";
           actor = Some "alpha";
           status = "succeeded";
           started_at = Some 1700000000.0;
           elapsed_s = Some 4.25;
           selected_slot = Some "slot-extreme-long-name-0123456789";
           skill_evidence_state = Some "verified";
           input_json = Some (make_obj 25 "in");
           output_json = Some (make_obj 25 "out");
           raw_json = make_obj 40 "raw";
         }
  in
  let m_ex, _ =
    Update_nav.open_inspector { base with runtime = rt_ex }
      (Nav.Exact_run_inspector "run-x")
  in
  let ex_c =
    Update_nav.exact_run_inspector_lines ~width:64 m_ex ~run_id:"run-x"
  in
  check_styled_max_width ~label:"Exact_run compact w=64" ~width:64 ex_c;
  let m_ex_exp, _ = step m_ex (char_key " ") in
  let ex_e =
    Update_nav.exact_run_inspector_lines ~width:64 m_ex_exp ~run_id:"run-x"
  in
  check_styled_max_width ~label:"Exact_run expanded w=64" ~width:64 ex_e;
  Alcotest.(check bool) "Exact_run [Space] unfolds Raw Payload + long JSON" true
    (List.length ex_e > List.length ex_c + 30);

  (* 3. File_inspector wrap toggle via [Space] *)
  let long_file =
    String.concat "\n"
      (List.init 10 (fun i ->
           Printf.sprintf "let line_%02d = \"%s\"" i (String.make 140 'z')))
  in
  let unwrapped =
    Update_nav.file_peek_display_lines ~width:50 ~wrapped:false long_file
  in
  let wrapped =
    Update_nav.file_peek_display_lines ~width:50 ~wrapped:true long_file
  in
  Alcotest.(check int) "File_inspector unwrapped preserves 10 source lines" 10
    (List.length unwrapped);
  Alcotest.(check bool) "File_inspector wrapped expands > 30 visual lines" true
    (List.length wrapped >= 30);
  let has_cont_none =
    List.exists (fun (n_opt, _) -> Option.is_none n_opt) wrapped
  in
  Alcotest.(check bool) "File_inspector wrapped continuation rows have None line number"
    true has_cont_none;
  check_max_width ~label:"File_inspector wrapped text_w=42" ~width:42
    (List.map snd wrapped);

  (* 4. Verification_inspector 4 tabs width bounds *)
  let verif : Wire_work.verification_request =
    {
      request_id = "ver-extreme";
      task_id = "task-extreme";
      task_title = "Extreme verification";
      submitted_by = "alpha";
      created_at_unix = Some 1700000000.0;
      completion_contract = [];
      required_artifacts = [];
      submitted_evidence = Wire_work.Submitted [];
      evidence_projection_error = None;
      review_observation = None;
    }
  in
  let work_v =
    base.work
    |> Work_store.apply_verification_evidence ~observed_at:t0
         ~verification_id:"ver-extreme"
         {
           task_id = "task-extreme";
           verification_id = "ver-extreme";
           authority_kind = "operator";
           authority_actor = "admin-very-long-actor-name";
           producer = Some "ci-runner-extreme-0123456789";
           available = true;
           unavailable_reason = None;
           items =
             [
               Wire_work.Verif_ev_artifact
                 {
                   reference = "artifact://" ^ String.make 120 'r';
                   content = "한글 evidence " ^ String.make 140 'e';
                   bytes = 12345;
                 };
               Wire_work.Verif_ev_stored_body
                 {
                   reference = "stored://" ^ String.make 100 's';
                   bytes = 99999;
                   sha256 = String.make 64 'f';
                 };
             ];
         }
    |> Work_store.apply_verification_summary ~observed_at:t0
         {
           updated_at = "2026-12-01T12:00:00Z";
           total = 10;
           unreadable =
             [
               {
                 unreadable_path = "/very/long/path/" ^ String.make 120 'u';
                 unreadable_detail = "한글 detail " ^ String.make 120 'd';
               };
             ];
           fd_observation =
             {
               process_exhaustion_total = 1;
               system_exhaustion_total = 2;
               last_exhaustion_at = Some 1.7e9;
               external_warn_total = 3;
               external_crit_total = 4;
               last_external_signal_at = None;
               last_external_signal_reason = Some (String.make 120 'r');
             };
         }
    |> Work_store.apply_verification_specs ~observed_at:t0
         {
           updated_at = "2026-12-01T12:00:00Z";
           rocq = None;
           external_specs = External_specs {
             specs_dir = Some ("/very/long/path/" ^ String.make 80 'd');
             entries =
               [
                 {
                   name = "ExtremeSpec";
                   category = "safety";
                   has_clean_cfg = true;
                   has_buggy_cfg = false;
                   path = "/specs/" ^ String.make 120 't' ^ ".tla";
                   mtime_iso = "2026-12-01T12:00:00Z";
                 };
               ];
           };
         }
    |> Work_store.apply_verification_tlc_results ~observed_at:t0
         {
           updated_at = "2026-12-01T12:00:00Z";
           results_dir = Some ("/tlc/out/" ^ String.make 80 'o');
           entries =
             [
               {
                 spec_name = "ExtremeSpec";
                 cfg_name = "clean_extreme_config_0123456789";
                 category = "safety";
                 status = "FAILED";
                 states_explored = Some 100000;
                 distinct_states = Some 50000;
                 diameter = None;
                 violation = Some ("Invariant broken: " ^ String.make 140 'v');
                 last_run_at = None;
                 log_path = None;
               };
             ];
         }
  in
  List.iter
    (fun tab ->
      let mv =
        {
          base with
          work = Work_store.set_verification_dive_tab tab work_v;
        }
      in
      List.iter
        (fun w ->
          let lines = Update_nav.verification_dive_tab_lines ~width:w mv verif in
          check_styled_max_width
            ~label:(Printf.sprintf "Verification w=%d" w)
            ~width:w lines)
        [ 20; 48; 80 ])
    [
      Work_store.Verif_tab_evidence;
      Work_store.Verif_tab_summary;
      Work_store.Verif_tab_specs;
      Work_store.Verif_tab_tlc;
    ]

let test_workspace_detail_wrap_and_fold () =
  let base =
    Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:32
      ()
  in
  (* Knowledge > Artifacts JSON wrapping *)
  let long_json =
    `Assoc [ ("payload", `String (String.make 200 'J')) ]
    |> Yojson.Safe.to_string
  in
  let wrapped_art = Update_nav.artifact_json_wrapped_lines ~width:40 long_json in
  Alcotest.(check bool) "artifact JSON wraps into multiple lines" true
    (List.length wrapped_art >= 5);
  check_max_width ~label:"artifact JSON w=40" ~width:40 wrapped_art;

  (* Runtime > Tools > Prompts [Space] fold on pane 1 *)
  let long_prompt_body =
    String.concat "\n"
      (List.init 40 (fun i ->
           Printf.sprintf "Prompt line %02d: %s" i (String.make 80 'p')))
  in
  let rt_p =
    base.runtime
    |> Runtime_store.set_tab Nav.Runtime_tools_usage
    |> Runtime_store.set_tools_subview Runtime_store.Tools_prompts_presets
    |> Runtime_store.apply_prompts_catalog ~observed_at:t0
         {
           prompts =
             [
               {
                 key = "keeper.extreme";
                 category = "keeper";
                 operator_surface = "tui";
                 description = String.make 120 'D';
                 effective = long_prompt_body;
                 file_value = None;
                 override_value = None;
                 file_path = None;
                 source = "override";
                 has_override = true;
                 override_default_moved = false;
                 char_count = String.length long_prompt_body;
                 template_variables = [ "a"; "b" ];
               };
             ];
           held_back = [];
         }
  in
  let m_pp =
    {
      base with
      nav = { base.nav with workspace = Nav.Runtime; pane_index = 1 };
      runtime = rt_p;
    }
  in
  let pp_exp = Update_nav.runtime_pp_detail_lines ~width:56 m_pp in
  check_styled_max_width ~label:"Prompts expanded w=56" ~width:56 pp_exp;
  let m_pp_fold, _ = step m_pp (char_key " ") in
  let pp_fold = Update_nav.runtime_pp_detail_lines ~width:56 m_pp_fold in
  check_styled_max_width ~label:"Prompts folded w=56" ~width:56 pp_fold;
  Alcotest.(check bool) "Prompts pane 1 [Space] folds long prompt body" true
    (List.length pp_fold < List.length pp_exp);

  (* Infra > Activity Logs [Space]: pane 0 cycles filter, pane 1 folds attrs *)
  let big_log : Wire_infra.system_log_entry =
    {
      seq = 1;
      ts = "2026-12-01T12:00:00Z";
      level = Wire_infra.Log_info;
      source = "server";
      module_name = "test";
      message = "big attrs";
      keeper = Some "alpha";
      turn_id = None;
      category = None;
      details =
        `Assoc
          (List.init 30 (fun i ->
               (Printf.sprintf "attr_%02d" i, `String "value")));
    }
  in
  let tree =
    Json_tree.flatten ~max_depth:5 ~redact_secrets:true big_log.details
  in
  let vis_exp, hid_exp =
    Update_nav.log_detail_visible_tree_lines ~fold:Model.Fold_expanded tree
  in
  let vis_cmp, hid_cmp =
    Update_nav.log_detail_visible_tree_lines ~fold:Model.Fold_compact tree
  in
  Alcotest.(check int) "Logs expanded hides 0 lines" 0 hid_exp;
  Alcotest.(check int) "Logs expanded shows all lines" (List.length tree)
    (List.length vis_exp);
  Alcotest.(check int) "Logs compact previews 8 lines" 8 (List.length vis_cmp);
  Alcotest.(check int) "Logs compact hides remaining lines"
    (List.length tree - 8) hid_cmp;
  let m_log_p0 =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 0 };
      infra =
        base.infra
        |> Infra_store.set_tab Nav.Infra_activity_logs
        |> Infra_store.apply_log_snapshot [ big_log ];
    }
  in
  let m_log_p0_sp, _ = step m_log_p0 (char_key " ") in
  Alcotest.(check bool)
    "Infra Logs pane 0 [Space] keeps cycling log level filter" true
    (m_log_p0_sp.infra.log_level_filter <> m_log_p0.infra.log_level_filter
     && Model.equal_fold_mode m_log_p0_sp.nav.detail_payload_fold
          m_log_p0.nav.detail_payload_fold);
  let m_log_p1 = { m_log_p0 with nav = { m_log_p0.nav with pane_index = 1 } } in
  let m_log_p1_sp, _ = step m_log_p1 (char_key " ") in
  Alcotest.(check bool)
    "Infra Logs pane 1 [Space] toggles detail_payload_fold without changing level filter"
    true
    (m_log_p1_sp.infra.log_level_filter = m_log_p1.infra.log_level_filter
     && Model.equal_fold_mode m_log_p1_sp.nav.detail_payload_fold
          Model.Fold_compact)

(* ========================================================================= *)
(* 4. Chrome Toast Placement Inside Card Bounds (@ego-qa #4)                 *)
(* ========================================================================= *)

let test_toast_never_overwrites_card_bottom_border_footer () =
  let row_text grid ~cols y =
    let buf = Buffer.create cols in
    for x = 0 to cols - 1 do
      Buffer.add_string buf (cell_text (Cell_grid.get grid ~x ~y))
    done;
    Buffer.contents buf
  in
  List.iter
    (fun (cols, rows) ->
      let m_plain =
        Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ()
      in
      let m_toast =
        Model.with_toast ~now:t0 ~level:Model.Toast_info
          (Say.literal "Tools: results (Ctrl+O cycles)") m_plain
      in
      let layout =
        Masc_tui_screens_core.Chrome.compute_layout ~model:m_plain ~cols ~rows
      in
      let draw_card rect grid =
        let cache = Card.Cache.create () in
        let spec =
          {
            (Card.default_spec ~title:"Keeper Detail") with
            footer_hint = Some "[W] Wake/Online · [K] Stop";
          }
        in
        ignore (Card.draw ~cache grid ~rect ~theme spec)
      in
      let g_plain = Cell_grid.create ~cols ~rows in
      let g_toast = Cell_grid.create ~cols ~rows in
      ignore
        (Masc_tui_screens_core.Chrome.render_frame ~model:m_plain
           ~cache:(Card.Cache.create ()) ~render_body:draw_card
           ~render_overlay:(fun _ _ -> ())
           g_plain);
      ignore
        (Masc_tui_screens_core.Chrome.render_frame ~model:m_toast
           ~cache:(Card.Cache.create ()) ~render_body:draw_card
           ~render_overlay:(fun _ _ -> ())
           g_toast);
      let bottom_y = Rect.bottom layout.body - 1 in
      let border_plain = row_text g_plain ~cols bottom_y in
      let border_toast = row_text g_toast ~cols bottom_y in
      Alcotest.(check string)
        (Printf.sprintf "card bottom border untouched by toast at %dx%d" cols
           rows)
        border_plain border_toast;
      (* Confirm toast actually rendered on the inset row above the border *)
      let inset_y = Rect.bottom layout.body - 2 in
      let inset_plain = row_text g_plain ~cols inset_y in
      let inset_toast = row_text g_toast ~cols inset_y in
      Alcotest.(check bool)
        (Printf.sprintf "toast visibly rendered on inset row at %dx%d" cols
           rows)
        true
        (not (String.equal inset_plain inset_toast)))
    [ (84, 26); (120, 36); (200, 50) ]

let () =
  Alcotest.run "masc_tui_extreme_payload_layout"
    [
      ( "ui_primitives"
      , [
          Alcotest.test_case "Json_tree deep expand & control sanitization"
            `Quick test_json_tree_deep_expand_and_control_sanitization;
          Alcotest.test_case "prefixed payload preserves structure" `Quick
            test_prefixed_payload_preserves_structure;
          Alcotest.test_case "Html_doc 12-col table & narrow wrap bounds"
            `Quick test_html_doc_wide_table_and_narrow_wrap;
          Alcotest.test_case "Chat_transcript single-pass tool output wrap"
            `Quick test_chat_transcript_tool_output_single_pass_wrap;
        ] );
      ( "split_resize"
      , [
          Alcotest.test_case "Keymap split bindings & zero collisions" `Quick
            test_keymap_split_bindings_and_zero_collisions;
          Alcotest.test_case "Clamped split ratios across narrow & wide widths"
            `Quick test_effective_split_ratio_for_width_clamping;
          Alcotest.test_case "Split resize '{'/'}'/'=' across all 6 workspaces"
            `Quick
            test_split_resize_across_all_6_workspaces_and_verification_json;
        ] );
      ( "inspectors_and_detail"
      , [
          Alcotest.test_case
            "Tool_inspector wrap, [Space] fold, scroll clamp & unreadable Access"
            `Quick test_tool_inspector_wrap_fold_and_unreadable_access;
          Alcotest.test_case
            "Skill, Exact_run, File & Verification inspectors wrap/fold" `Quick
            test_skill_and_exact_run_and_file_and_verification_inspectors;
          Alcotest.test_case "Workspace detail panes wrap & [Space] fold" `Quick
            test_workspace_detail_wrap_and_fold;
        ] );
      ( "chrome_toast"
      , [
          Alcotest.test_case
            "Toast pill insets above card bottom border footer" `Quick
            test_toast_never_overwrites_card_bottom_border_footer;
        ] );
    ]
