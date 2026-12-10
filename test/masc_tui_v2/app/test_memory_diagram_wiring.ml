open Alcotest
open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_app

let rendering (d : Knowledge_store.memory_diagram_state) =
  match d.render with
  | Knowledge_store.Diagram_rendering _ -> true
  | Knowledge_store.(Diagram_rendered _ | Diagram_render_failed _) -> false

let now0 = Clock.Mono.zero
let obs v = Observed.known ~observed_at:now0 v

let sample_png ~w ~h =
  let b = Bytes.create 33 in
  Bytes.blit_string "\137PNG\r\n\026\n" 0 b 0 8;
  Bytes.set_int32_be b 8 13l;
  Bytes.blit_string "IHDR" 0 b 12 4;
  Bytes.set_int32_be b 16 (Int32.of_int w);
  Bytes.set_int32_be b 20 (Int32.of_int h);
  Bytes.set b 24 '\008';
  Bytes.set b 25 '\006';
  Bytes.set b 26 '\000';
  Bytes.set b 27 '\000';
  Bytes.set b 28 '\000';
  Bytes.set_int32_be b 29 0l;
  Bytes.to_string b

let sample_palette () =
  Palette.of_responses
    ~foreground:(Some (Palette.make_rgb ~red:226 ~green:232 ~blue:240))
    ~background:(Some (Palette.make_rgb ~red:15 ~green:23 ~blue:42))
    ~ansi:(Array.make Palette.ansi_slot_count None)
  |> Option.get

let mk_ev ~id ~rev ~ts ~kind ?(before = []) ?(after = []) ?reason () :
    Wire_knowledge.memory_activity_event =
  { identity = id; recorded_at_unix = ts; revision = rev; kind; before; after; reason }

let mk_fact id claim : Wire_knowledge.memory_activity_fact =
  { memory_id = id; claim }

let sample_activity ~keeper : Wire_knowledge.keeper_memory_activity =
  let e1 =
    mk_ev ~id:"ev-1" ~rev:1 ~ts:1_700_000_100.0
      ~kind:Wire_knowledge.Activity_created
      ~after:[ mk_fact "m-1" None ]
      ~reason:"initial observation" ()
  in
  let e2 =
    mk_ev ~id:"ev-2" ~rev:2 ~ts:1_700_000_200.0
      ~kind:Wire_knowledge.Activity_revised
      ~before:[ mk_fact "m-1" None ]
      ~after:[ mk_fact "m-2" (Some "Revised claim body for m-2") ]
      ~reason:"refined after review" ()
  in
  let e3 =
    mk_ev ~id:"ev-3" ~rev:3 ~ts:1_700_000_300.0
      ~kind:Wire_knowledge.Activity_relation_unavailable
      ~before:[ mk_fact "m-2" None ]
      ~after:[ mk_fact "m-3" None ]
      ~reason:"legacy journal entry" ()
  in
  {
    keeper;
    limit = 50;
    journal_lines = 3;
    undecodable_lines = 0;
    events = [ e1; e2; e3 ];
    notes = [ "window covers last 50 journal lines" ];
  }

let sample_facts ~keeper : Wire_knowledge.keeper_memory_facts =
  let mk_ord id claim =
    {
      Wire_knowledge.memory_id = id;
      claim;
      category = Wire_knowledge.Cat_fact;
      origin = Wire_knowledge.Origin_authored;
      basis = Wire_knowledge.Basis_observed;
      first_seen_unix = 1_700_000_100.0;
      last_seen_unix = 1_700_000_300.0;
      merged_from = [];
      events =
        {
          retrieval = Wire_knowledge.Never_retrieved;
          search_turns = [];
          retracted_count = 0;
          revised_from = [];
        };
    }
  in
  {
    keeper;
    ordinary =
      Wire_knowledge.Memory_store_present
        {
          revision = 3;
          snapshot_sha256 = "abc123";
          updated_at_unix = 1_700_000_300.0;
          facts =
            [
              mk_ord "m-1" "Snapshot full claim for m-1";
              mk_ord "m-3" "Snapshot body for m-3 (still unconfirmed relation)";
              mk_ord "m-orphan" "Fact with no activity event";
            ];
          support_invalidations = [];
        };
    source_bound = Wire_knowledge.Memory_store_absent;
    events_unreadable_lines = 0;
    search_history = None;
    events_read_error = None;
  }

let sample_keeper name : Wire_fleet.keeper_summary =
  {
    name;
    group = Some "Core";
    company = "Core";
    health = Wire_fleet.Keeper_healthy;
    paused = false;
    keepalive_running = true;
    activation_mode = Wire_fleet.Activation_autonomous;
    runtime_id = "claude-sonnet";
    model_id = Some "claude-sonnet";
    current_task_id = None;
    context =
      obs
        (Wire_fleet.Context_measured
           {
             ratio = Some 0.25;
             tokens = 50_000;
             window = Some 200_000;
             absolute_turn = None;
             measured_at_unix = None;
           });
    total_turns = obs 10;
    last_turn_at_unix = Some 1_700_000_300.0;
    active_turn = None;
  }

let key_char ?(ctrl = false) c : Keymap.Input.key_event =
  { key = Keymap.Input.Char c; mods = { ctrl; alt = false; shift = false } }

let key_special key : Keymap.Input.key_event =
  { key; mods = Keymap.Input.no_mods }

let model_in_keeper_memory_dive ~keeper =
  let m0 = Model.initial ~cols:140 ~rows:40 ~lang:Say.Lang_ko ~wall_unix:1_700_000_500.0 () in
  let fleet =
    Fleet_store.empty
    |> Fleet_store.apply_keepers ~observed_at:now0
         [ sample_keeper keeper; sample_keeper "beta" ]
    |> Fleet_store.select_keeper keeper
  in
  let knowledge =
    Knowledge_store.empty
    |> Knowledge_store.set_memory_diff_keeper (Some keeper)
    |> Knowledge_store.set_memory_view_mode Knowledge_store.View_evolution
    |> Knowledge_store.set_keeper_memory_activity ~keeper
         (Observed.known ~observed_at:now0 (sample_activity ~keeper))
    |> Knowledge_store.set_keeper_memory_facts ~keeper
         (Observed.known ~observed_at:now0 (sample_facts ~keeper))
  in
  let m1 = { m0 with fleet; knowledge } in
  let m2, _ =
    Update_nav.jump_to_keeper ~preserve_return:false ~zoomed:true
      ~tab:Nav.Keeper_memory m1 keeper
  in
  m2

(* 1. Pure Wire -> Memory_lineage.chart adapter (all 8 kinds + fact resolution + unconfirmed preserved) *)

let test_wire_to_lineage_adapter () =
  let pairs =
    [
      (Wire_knowledge.Activity_created, Memory_lineage.Created);
      (Wire_knowledge.Activity_reobserved, Memory_lineage.Reobserved);
      (Wire_knowledge.Activity_revised, Memory_lineage.Revised);
      (Wire_knowledge.Activity_absorbed, Memory_lineage.Absorbed);
      (Wire_knowledge.Activity_retracted, Memory_lineage.Retracted);
      (Wire_knowledge.Activity_removed, Memory_lineage.Removed);
      (Wire_knowledge.Activity_invalidated, Memory_lineage.Invalidated);
      ( Wire_knowledge.Activity_relation_unavailable
      , Memory_lineage.Relation_unavailable );
    ]
  in
  List.iter
    (fun (wire_k, expected_k) ->
      check bool "exact kind mapping" true
        (Memory_lineage.equal_event_kind
           (Memory_diagram.lineage_kind_of_wire wire_k)
           expected_k))
    pairs;

  let act = sample_activity ~keeper:"alpha" in
  let facts = sample_facts ~keeper:"alpha" in
  let ev3 = List.nth act.events 2 in
  (* Wrong keeper returns None *)
  check bool "wrong keeper rejected" true
    (Option.is_none
       (Memory_diagram.chart_of_activity ~keeper:"other" ~activity:act
          ~facts:(Some facts) ~selected:ev3));

  let chart =
    match
      Memory_diagram.chart_of_activity ~keeper:"alpha" ~activity:act
        ~facts:(Some facts) ~selected:ev3
    with
    | Some c -> c
    | None -> fail "expected chart for alpha/ev-3"
  in
  check int "all 3 connected events kept" 3 (List.length chart.events);
  check bool "Relation_unavailable preserved on selected" true
    (Memory_lineage.equal_event_kind chart.selected.kind
       Memory_lineage.Relation_unavailable);
  (* Ordinary snapshot resolved m-1 claim *)
  let m1_claim =
    Memory_lineage.fact_claim_text ~ko:false chart
      { Memory_lineage.memory_id = "m-1"; claim = None }
  in
  check string "m-1 claim resolved from ordinary snapshot"
    "Snapshot full claim for m-1" m1_claim;
  (* m-3 has observed claim from ordinary snapshot, yet Relation_unavailable stays unconfirmed *)
  let m3_status, _ =
    Memory_lineage.fact_status ~ko:false chart
      { Memory_lineage.memory_id = "m-3"; claim = None }
  in
  check string "Relation_unavailable never promoted to retained" "unconfirmed"
    m3_status;

  (* Pure fallbacks never crash even on very narrow widths *)
  let chart = Memory_lineage.Single_lineage chart in
  let narrow_rows, narrow_note =
    Memory_diagram.render_mermaid_fallback ~ko:false ~now:1_700_000_500.0
      ~max_width:14 ~kind:Knowledge_store.Diagram_pele_card chart
  in
  check bool "narrow Mermaid fallback produces lines" true
    (List.length narrow_rows > 0);
  check bool "narrow Mermaid produces diagnostic note when too wide" true
    (Option.is_some narrow_note);
  let tree_rows =
    Memory_diagram.render_tree_lines ~ko:false ~now:1_700_000_500.0
      ~keeper_name:"alpha" ~max_width:60 chart
  in
  check bool "Memory_tree renders non-empty lines" true (List.length tree_rows > 0)

(* 2. PNG IHDR parser *)

let test_png_ihdr_parser () =
  let valid = sample_png ~w:1240 ~h:620 in
  check (option (pair int int)) "valid PNG IHDR" (Some (1240, 620))
    (Memory_diagram.parse_png_dimensions valid);
  check (option (pair int int)) "empty bytes -> None" None
    (Memory_diagram.parse_png_dimensions "");
  check (option (pair int int)) "truncated 24 bytes -> None" None
    (Memory_diagram.parse_png_dimensions (String.sub valid 0 24));
  check (option (pair int int)) "truncated 32 bytes (missing CRC) -> None" None
    (Memory_diagram.parse_png_dimensions (String.sub valid 0 32));
  let bad_sig = "X" ^ String.sub valid 1 (String.length valid - 1) in
  check (option (pair int int)) "invalid signature -> None" None
    (Memory_diagram.parse_png_dimensions bad_sig);
  let bad_chunk =
    let b = Bytes.of_string valid in
    Bytes.blit_string "IDAT" 0 b 12 4;
    Bytes.to_string b
  in
  check (option (pair int int)) "non-IHDR first chunk -> None" None
    (Memory_diagram.parse_png_dimensions bad_chunk);
  let short_ihdr_len =
    let b = Bytes.of_string valid in
    Bytes.set_int32_be b 8 12l;
    Bytes.to_string b
  in
  check (option (pair int int)) "IHDR len < 13 -> None" None
    (Memory_diagram.parse_png_dimensions short_ihdr_len);
  let long_ihdr_len =
    let b = Bytes.of_string valid in
    Bytes.set_int32_be b 8 14l;
    Bytes.to_string b
  in
  check (option (pair int int)) "IHDR len > 13 -> None" None
    (Memory_diagram.parse_png_dimensions long_ihdr_len);
  check (option (pair int int)) "zero width -> None" None
    (Memory_diagram.parse_png_dimensions (sample_png ~w:0 ~h:100));
  check (option (pair int int)) "zero height -> None" None
    (Memory_diagram.parse_png_dimensions (sample_png ~w:100 ~h:0));
  let neg_dim =
    let b = Bytes.of_string valid in
    Bytes.set_int32_be b 16 (-1l);
    Bytes.to_string b
  in
  check (option (pair int int)) "negative / >2^31-1 width -> None" None
    (Memory_diagram.parse_png_dimensions neg_dim)

(* 3. Store/Update lifecycle: ., Ctrl+O, v, stale reply drop, Esc/scope close, y copy, scroll bounds *)

let find_render_cmd cmds =
  List.find_opt
    (function
      | Cmd.Render_memory_diagram _ -> true
      | Cmd.Batch _
      | Cmd.Http_get _
      | Cmd.Http_post _
      | Cmd.Http_put _
      | Cmd.Http_delete _
      | Cmd.Http_post_stream _
      | Cmd.Sync_streams _
      | Cmd.Open_keeper_gift_windows _
      | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
      | Cmd.Voice_cmd _
      | Cmd.Copy_clipboard _
      | Cmd.Cancel_memory_diagram
      | Cmd.Fetch_artifact_and_copy _
      | Cmd.Export_artifact _
      | Cmd.Upload_attachment_file _
      | Cmd.Paste_clipboard_image _
      | Cmd.Fetch_inspector_image _
      | Cmd.Export_attachment _
      | Cmd.Play_media _
      | Cmd.Stop_media_playback
      | Cmd.Open_memory_postcard _
      | Cmd.Open_external_url _
      | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
      | Cmd.Start_local_server
      | Cmd.Restart_tui
      | Cmd.Quit _ ->
          false)
    (Cmd.flatten cmds)

let has_cancel_diagram_cmd cmds =
  List.exists
    (function
      | Cmd.Cancel_memory_diagram -> true
      | Cmd.Batch _
      | Cmd.Http_get _
      | Cmd.Http_post _
      | Cmd.Http_put _
      | Cmd.Http_delete _
      | Cmd.Http_post_stream _
      | Cmd.Sync_streams _
      | Cmd.Open_keeper_gift_windows _
      | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
      | Cmd.Voice_cmd _
      | Cmd.Copy_clipboard _
      | Cmd.Render_memory_diagram _
      | Cmd.Fetch_artifact_and_copy _
      | Cmd.Export_artifact _
      | Cmd.Upload_attachment_file _
      | Cmd.Paste_clipboard_image _
      | Cmd.Fetch_inspector_image _
      | Cmd.Export_attachment _
      | Cmd.Play_media _
      | Cmd.Stop_media_playback
      | Cmd.Open_memory_postcard _
      | Cmd.Open_external_url _
      | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
      | Cmd.Start_local_server
      | Cmd.Restart_tui
      | Cmd.Quit _ ->
          false)
    (Cmd.flatten cmds)

let has_substring s sub =
  let n = String.length s in
  let m = String.length sub in
  if m = 0 then true
  else
    let rec loop i =
      if i + m > n then false
      else if String.equal (String.sub s i m) sub then true
      else loop (i + 1)
    in
    loop 0

let parse_kitty_param s key =
  let needle = "," ^ key ^ "=" in
  let n = String.length s in
  let m = String.length needle in
  let rec find i =
    if i + m > n then None
    else if String.equal (String.sub s i m) needle then
      let start = i + m in
      let rec scan j =
        if j < n && s.[j] >= '0' && s.[j] <= '9' then scan (j + 1) else j
      in
      let stop = scan start in
      if stop > start then int_of_string_opt (String.sub s start (stop - start))
      else None
    else find (i + 1)
  in
  find 0

let test_store_diagram_keybindings_and_scope_safety () =
  let m0 = model_in_keeper_memory_dive ~keeper:"alpha" in
  (* Press '.' -> opens Diagram_pele_card in Auto mode & emits Render_memory_diagram *)
  let m1, cmds1 = Update.step ~now:now0 m0 (Msg.Key_event (key_char ".")) in
  let req_id1 =
    match m1.knowledge.memory_diagram with
    | Some d ->
        check string "keeper matches" "alpha" d.keeper;
        check string "event_identity matches first event" "ev-1"
          d.event_identity;
        check bool "kind is Diagram_pele_card" true
          (Knowledge_store.equal_memory_diagram_kind d.kind
             Knowledge_store.Diagram_pele_card);
        check bool "mode is Auto" true
          (Knowledge_store.equal_memory_diagram_mode d.mode
             Knowledge_store.Diagram_mode_auto);
        check bool "diagram is rendering" true (rendering d);
        check bool "copy_source populated" true (String.length d.copy_source > 0);
        check bool "request_id is positive" true (d.request_id > 0);
        d.request_id
    | None -> fail "expected memory_diagram open after '.'"
  in
  check bool "emits Cmd.Render_memory_diagram" true
    (Option.is_some (find_render_cmd cmds1));

  (* Stale epoch reply dropped *)
  let long_lines = List.init 80 (fun i -> Printf.sprintf "line-%02d" i) in
  let stale_epoch_msg =
    Msg.Memory_diagram_rendered
      {
        epoch = Epoch.next m1.epoch;
        request_id = req_id1;
        keeper = "alpha";
        event_identity = "ev-1";
        kind = Knowledge_store.Diagram_pele_card;
        mode = Knowledge_store.Diagram_mode_auto;
        result = Ok (Knowledge_store.Diagram_text { lines = long_lines; note = None });
      }
  in
  let m_stale_ep, _ = Update.step ~now:now0 m1 stale_epoch_msg in
  check bool "stale epoch reply dropped" true
    (rendering (Option.get m_stale_ep.knowledge.memory_diagram));

  (* Stale request_id reply with identical 5-tuple dropped *)
  let stale_req_msg =
    Msg.Memory_diagram_rendered
      {
        epoch = m1.epoch;
        request_id = req_id1 - 1;
        keeper = "alpha";
        event_identity = "ev-1";
        kind = Knowledge_store.Diagram_pele_card;
        mode = Knowledge_store.Diagram_mode_auto;
        result = Ok (Knowledge_store.Diagram_text { lines = long_lines; note = None });
      }
  in
  let m_stale_req, _ = Update.step ~now:now0 m1 stale_req_msg in
  check bool "stale request_id reply dropped" true
    (rendering (Option.get m_stale_req.knowledge.memory_diagram));

  (* Wrong keeper reply dropped *)
  let wrong_keeper_msg =
    Msg.Memory_diagram_rendered
      {
        epoch = m1.epoch;
        request_id = req_id1;
        keeper = "beta";
        event_identity = "ev-1";
        kind = Knowledge_store.Diagram_pele_card;
        mode = Knowledge_store.Diagram_mode_auto;
        result = Ok (Knowledge_store.Diagram_text { lines = long_lines; note = None });
      }
  in
  let m_wrong_kp, _ = Update.step ~now:now0 m1 wrong_keeper_msg in
  check bool "wrong keeper reply dropped" true
    (rendering (Option.get m_wrong_kp.knowledge.memory_diagram));

  (* Wrong mode reply dropped *)
  let wrong_mode_msg =
    Msg.Memory_diagram_rendered
      {
        epoch = m1.epoch;
        request_id = req_id1;
        keeper = "alpha";
        event_identity = "ev-1";
        kind = Knowledge_store.Diagram_pele_card;
        mode = Knowledge_store.Diagram_mode_tree;
        result = Ok (Knowledge_store.Diagram_text { lines = long_lines; note = None });
      }
  in
  let m_wrong_mode, _ = Update.step ~now:now0 m1 wrong_mode_msg in
  check bool "wrong mode reply dropped" true
    (rendering (Option.get m_wrong_mode.knowledge.memory_diagram));

  (* Matching reply lands cleanly *)
  let ok_msg =
    Msg.Memory_diagram_rendered
      {
        epoch = m1.epoch;
        request_id = req_id1;
        keeper = "alpha";
        event_identity = "ev-1";
        kind = Knowledge_store.Diagram_pele_card;
        mode = Knowledge_store.Diagram_mode_auto;
        result =
          Ok
            (Knowledge_store.Diagram_text
               { lines = long_lines; note = Some "fallback note" });
      }
  in
  let m2, _ = Update.step ~now:now0 m1 ok_msg in
  check bool "matching reply applied" true
    (Option.is_some (Knowledge_store.memory_diagram_rendered (Option.get m2.knowledge.memory_diagram)));

  (* Exact scroll bounds: j increments, G clamps strictly to (total - body_h) *)
  let body_rect = Option.get (Memory_diagram.active_diagram_body_rect m2) in
  let expected_max = max 0 (List.length long_lines - body_rect.h) in
  let m_j, _ = Update.step ~now:now0 m2 (Msg.Key_event (key_char "j")) in
  check int "j scrolls diagram by 1" 1
    (Option.get m_j.knowledge.memory_diagram).scroll;
  let m_end, _ = Update.step ~now:now0 m_j (Msg.Key_event (key_char "G")) in
  check int "G clamps strictly to exact max_scroll" expected_max
    (Option.get m_end.knowledge.memory_diagram).scroll;
  let m_top, _ = Update.step ~now:now0 m_end (Msg.Key_event (key_char "g")) in
  check int "g returns to 0" 0
    (Option.get m_top.knowledge.memory_diagram).scroll;

  (* [y] copies copy_source to clipboard *)
  let _, copy_cmds = Update.step ~now:now0 m2 (Msg.Key_event (key_char "y")) in
  let expected_copy = (Option.get m2.knowledge.memory_diagram).copy_source in
  let copied =
    List.find_map
      (function
        | Cmd.Copy_clipboard s -> Some s
        | Cmd.Batch _
        | Cmd.Http_get _
        | Cmd.Http_post _
        | Cmd.Http_put _
        | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
        | Cmd.Voice_cmd _
        | Cmd.Render_memory_diagram _
        | Cmd.Cancel_memory_diagram
        | Cmd.Fetch_artifact_and_copy _
        | Cmd.Export_artifact _
      | Cmd.Upload_attachment_file _
      | Cmd.Paste_clipboard_image _
      | Cmd.Fetch_inspector_image _
      | Cmd.Export_attachment _
      | Cmd.Play_media _
      | Cmd.Stop_media_playback
        | Cmd.Open_memory_postcard _
        | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Quit _ ->
            None)
      (Cmd.flatten copy_cmds)
  in
  check (option string) "y copies diagram copy_source" (Some expected_copy)
    copied;

  (* [v] cycles Auto -> Mermaid -> Tree -> Auto with strictly increasing request_id *)
  let m_v1, cmds_v1 = Update.step ~now:now0 m2 (Msg.Key_event (key_char "v")) in
  let d_v1 = Option.get m_v1.knowledge.memory_diagram in
  check bool "v #1 switches to Mermaid" true
    (Knowledge_store.equal_memory_diagram_mode d_v1.mode
       Knowledge_store.Diagram_mode_mermaid);
  check bool "v #1 increments request_id" true (d_v1.request_id > req_id1);
  check bool "v #1 re-dispatches Render_memory_diagram" true
    (Option.is_some (find_render_cmd cmds_v1));
  let m_v2, _ = Update.step ~now:now0 m_v1 (Msg.Key_event (key_char "v")) in
  let d_v2 = Option.get m_v2.knowledge.memory_diagram in
  check bool "v #2 switches to Tree" true
    (Knowledge_store.equal_memory_diagram_mode d_v2.mode
       Knowledge_store.Diagram_mode_tree);
  let m_v3, _ = Update.step ~now:now0 m_v2 (Msg.Key_event (key_char "v")) in
  let d_v3 = Option.get m_v3.knowledge.memory_diagram in
  check bool "v #3 wraps back to Auto" true
    (Knowledge_store.equal_memory_diagram_mode d_v3.mode
       Knowledge_store.Diagram_mode_auto);
  check bool "v #3 request_id strictly > initial Auto request_id" true
    (d_v3.request_id > req_id1);
  (* Late reply from initial Auto request_id MUST NOT overwrite v #3 Auto diagram *)
  let m_v3_after_stale, _ = Update.step ~now:now0 m_v3 ok_msg in
  check bool "late Auto reply with old request_id dropped after 3x v" true
    (rendering (Option.get m_v3_after_stale.knowledge.memory_diagram));

  (* Esc closes diagram without popping dive AND emits Cancel_memory_diagram *)
  let m_esc, esc_cmds =
    Update.step ~now:now0 m2 (Msg.Key_event (key_special Keymap.Input.Escape))
  in
  check bool "Esc closes memory_diagram" true
    (Option.is_none m_esc.knowledge.memory_diagram);
  check bool "Esc emits Cancel_memory_diagram" true
    (has_cancel_diagram_cmd esc_cmds);
  check bool "Esc preserves Keepers zoomed Focus Mode" true
    (Nav.equal_workspace m_esc.nav.workspace Nav.Keepers
    && m_esc.nav.zoomed
    && Nav.equal_keeper_tab m_esc.fleet.keeper_dive_tab Nav.Keeper_memory);

  (* Re-opening with '.' after Esc allocates strictly higher request_id *)
  let m_reopen, _ = Update.step ~now:now0 m_esc (Msg.Key_event (key_char ".")) in
  let d_reopen = Option.get m_reopen.knowledge.memory_diagram in
  check bool "reopen request_id strictly greater than closed diagram" true
    (d_reopen.request_id > req_id1);
  let m_reopen_stale, _ = Update.step ~now:now0 m_reopen ok_msg in
  check bool "reply from pre-Esc request_id dropped after reopen" true
    (rendering (Option.get m_reopen_stale.knowledge.memory_diagram));

  (* Ctrl+O opens Diagram_formation_tree *)
  let m_tree, cmds_tree =
    Update.step ~now:now0 m_esc (Msg.Key_event (key_char ~ctrl:true "o"))
  in
  (match m_tree.knowledge.memory_diagram with
  | Some d ->
      check bool "Ctrl+O opens Diagram_formation_tree" true
        (Knowledge_store.equal_memory_diagram_kind d.kind
           Knowledge_store.Diagram_formation_tree)
  | None -> fail "expected Diagram_formation_tree on Ctrl+O");
  check bool "Ctrl+O emits Render_memory_diagram" true
    (Option.is_some (find_render_cmd cmds_tree));

  (* Scope safety: workspace switch, keeper switch, filter, c chat hotkey all close diagram *)
  let m_ws, _ = Update_nav.switch_workspace m_tree Nav.Pulse in
  check bool "switch_workspace closes diagram" true
    (Option.is_none m_ws.knowledge.memory_diagram);

  let m_kp_switch =
    {
      m_tree with
      knowledge =
        Knowledge_store.set_memory_diff_keeper (Some "beta") m_tree.knowledge;
    }
  in
  check bool "keeper switch closes diagram" true
    (Option.is_none m_kp_switch.knowledge.memory_diagram);

  let m_chat, chat_cmds =
    Update.step ~now:now0 m_tree (Msg.Key_event (key_char "c"))
  in
  check bool "c chat hotkey closes diagram" true
    (Option.is_none m_chat.knowledge.memory_diagram);
  check bool "c chat hotkey closing diagram emits Cancel_memory_diagram" true
    (has_cancel_diagram_cmd chat_cmds);

  (* View_facts fact -> latest matching event resolution *)
  let m_facts =
    {
      m0 with
      knowledge =
        Knowledge_store.set_memory_view_mode Knowledge_store.View_facts
          m0.knowledge;
    }
  in
  let m_facts_open, _ =
    Update.step ~now:now0 m_facts (Msg.Key_event (key_char "."))
  in
  (match m_facts_open.knowledge.memory_diagram with
  | Some d ->
      check string "fact m-1 resolves to latest matching event ev-2" "ev-2"
        d.event_identity
  | None -> fail "expected diagram opened from View_facts matching fact")

(* 4. Cmd_executor Auto/Mermaid/Tree + Pele/Fallback decision tree *)

let test_cmd_executor_render_decisions () =
  let act = sample_activity ~keeper:"alpha" in
  let facts = sample_facts ~keeper:"alpha" in
  let ev2 = List.nth act.events 1 in
  let chart =
    Memory_diagram.chart_of_activity ~keeper:"alpha" ~activity:act
      ~facts:(Some facts) ~selected:ev2
    |> Option.get
    |> fun lineage -> Memory_lineage.Single_lineage lineage
  in
  let pal = sample_palette () in
  let kitty_probe : Probe.observation =
    {
      palette = Some pal;
      graphics = Some Probe.Graphics_supported;
      cell_pixels = Some (10, 20);
    }
  in
  let png = sample_png ~w:1240 ~h:540 in

  (* Auto + Kitty + Palette + Pele Ok -> Diagram_pele_png with parsed dimensions *)
  let called = ref 0 in
  let payload_svg =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ ->
        incr called;
        Ok png)
      ~probe:kitty_probe ~term_program:None ~palette:(Some pal) ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_pele_card
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100 ~chart ()
  in
  check int "Pele invoked once" 1 !called;
  (match payload_svg with
  | Knowledge_store.Diagram_pele_png
      { pixel_size = Some (1240, 540); fallback_lines = _ :: _; _ } ->
      ()
  | Knowledge_store.Diagram_pele_png _ | Knowledge_store.Diagram_text _ ->
      fail "expected Diagram_pele_png with parsed IHDR 1240x540 and fallback lines");

  (* Auto + unsupported graphics -> Mermaid fallback with diagnostic note, Pele NOT called *)
  let called_no_gfx = ref 0 in
  let payload_no_gfx =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ ->
        incr called_no_gfx;
        Ok png)
      ~probe:Probe.empty_observation ~term_program:None ~palette:(Some pal)
      ~keeper:"alpha" ~kind:Knowledge_store.Diagram_pele_card
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100 ~chart ()
  in
  check int "Pele skipped without graphics" 0 !called_no_gfx;
  (match payload_no_gfx with
  | Knowledge_store.Diagram_text { lines = _ :: _; note = Some _ } -> ()
  | Knowledge_store.Diagram_text _ | Knowledge_store.Diagram_pele_png _ ->
      fail "expected Diagram_text fallback with note when graphics unsupported");

  (* Auto + Kitty + missing terminal OSC 11 palette on SVG card -> falls back to active TUI Theme
     palette and STILL emits Diagram_pele_png! *)
  let no_pal_scene = ref None in
  let payload_no_pal =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun sc ->
        no_pal_scene := Some sc;
        Ok png)
      ~theme_preset:Theme.Paper_light
      ~probe:{ kitty_probe with palette = None }
      ~term_program:None ~palette:None ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_pele_card
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100 ~chart ()
  in
  (match payload_no_pal with
  | Knowledge_store.Diagram_pele_png
      { pixel_size = Some (1240, 540); format_label = "Pele SVG"; _ } ->
      ()
  | Knowledge_store.Diagram_pele_png _ | Knowledge_store.Diagram_text _ ->
      fail "expected Diagram_pele_png using Theme fallback palette when OSC 11 palette is None");
  let expected_paper_colors =
    Pele.colors_of_palette (Palette.of_theme (Theme.of_preset Theme.Paper_light))
  in
  (match !no_pal_scene with
  | Some sc ->
      check (option (pair string string))
        "Pele scene uses active Theme fallback colors"
        (Some expected_paper_colors) sc.colors
  | None -> fail "expected Pele scene to be invoked with fallback theme palette");

  (* Auto + Ghostty TERM_PROGRAM with probe.graphics=None -> Kitty_protocol -> Pele SVG PNG *)
  let ghostty_called = ref 0 in
  let payload_ghostty =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ ->
        incr ghostty_called;
        Ok png)
      ~probe:Probe.empty_observation ~term_program:(Some "ghostty")
      ~palette:None ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_pele_card
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100 ~chart ()
  in
  check int "Ghostty fallback invokes Pele without startup probe reply" 1
    !ghostty_called;
  (match payload_ghostty with
  | Knowledge_store.Diagram_pele_png { pixel_size = Some (1240, 540); _ } -> ()
  | Knowledge_store.Diagram_pele_png _ | Knowledge_store.Diagram_text _ ->
      fail "expected Diagram_pele_png on Ghostty when probe.graphics = None");

  (* Auto + Kitty + Pele error on Formation Tree -> Memory_tree fallback with note *)
  let payload_tree_err =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ -> Error "masc-pele is not installed")
      ~probe:kitty_probe ~term_program:None ~palette:None ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_formation_tree
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:80 ~chart ()
  in
  (match payload_tree_err with
  | Knowledge_store.Diagram_text { lines = _ :: _; note = Some _ } -> ()
  | Knowledge_store.Diagram_text _ | Knowledge_store.Diagram_pele_png _ ->
      fail "expected Formation tree fallback with note when Pele fails");

  (* Auto + Kitty + Pele returns corrupt/truncated PNG -> text fallback, NEVER Diagram_pele_png *)
  let payload_corrupt_svg =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ -> Ok (String.sub png 0 29))
      ~probe:kitty_probe ~term_program:None ~palette:(Some pal) ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_pele_card
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100 ~chart ()
  in
  (match payload_corrupt_svg with
  | Knowledge_store.Diagram_text { lines = _ :: _; note = Some _ } -> ()
  | Knowledge_store.Diagram_text _ | Knowledge_store.Diagram_pele_png _ ->
      fail "expected Diagram_text fallback when Pele returns truncated PNG");
  let payload_corrupt_tree =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ -> Ok "not-a-png")
      ~probe:kitty_probe ~term_program:None ~palette:(Some pal) ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_formation_tree
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:80 ~chart ()
  in
  (match payload_corrupt_tree with
  | Knowledge_store.Diagram_text { lines = _ :: _; note = Some _ } -> ()
  | Knowledge_store.Diagram_text _ | Knowledge_store.Diagram_pele_png _ ->
      fail
        "expected Formation tree text fallback when Pele returns invalid PNG");

  (* Forced Mermaid / Tree modes NEVER invoke Pele *)
  let forced_calls = ref 0 in
  let _ =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ ->
        incr forced_calls;
        Ok png)
      ~probe:kitty_probe ~term_program:None ~palette:(Some pal) ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_pele_card
      ~mode:Knowledge_store.Diagram_mode_mermaid ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100 ~chart ()
  in
  let _ =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ ->
        incr forced_calls;
        Ok png)
      ~probe:kitty_probe ~term_program:None ~palette:(Some pal) ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_formation_tree
      ~mode:Knowledge_store.Diagram_mode_tree ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100 ~chart ()
  in
  check int "forced Mermaid/Tree never invoke Pele" 0 !forced_calls

(* 5. Graphics overlay lifecycle state machine *)

let test_graphics_overlay_lifecycle () =
  let m0 = model_in_keeper_memory_dive ~keeper:"alpha" in
  let png = sample_png ~w:1240 ~h:540 in
  let m_open, _ = Update.step ~now:now0 m0 (Msg.Key_event (key_char ".")) in
  let req_id = (Option.get m_open.knowledge.memory_diagram).request_id in
  let m_png, _ =
    Update.step ~now:now0 m_open
      (Msg.Memory_diagram_rendered
         {
           epoch = m_open.epoch;
           request_id = req_id;
           keeper = "alpha";
           event_identity = "ev-1";
           kind = Knowledge_store.Diagram_pele_card;
           mode = Knowledge_store.Diagram_mode_auto;
           result =
             Ok
               (Knowledge_store.Diagram_pele_png
                  {
                    png;
                    pixel_size = Some (1240, 540);
                    format_label = "Pele SVG";
                    fallback_lines = [ "fallback" ];
                  });
         })
  in
  let kitty_probe : Probe.observation =
    {
      palette = Some (sample_palette ());
      graphics = Some Probe.Graphics_supported;
      cell_pixels = Some (10, 20);
    }
  in
  let mem_id_token =
    Printf.sprintf "i=%d" (Graphics.image_id Graphics.Memory_diagram)
  in
  let body_rect = Option.get (Memory_diagram.active_diagram_body_rect m_png) in

  (* Transition 1: None -> active PNG emits bounded Kitty replace_png once with Memory_diagram slot ID *)
  let s1 =
    App.step_memory_graphic ~active:None ~probe:kitty_probe ~term_program:None
      ~in_tmux:false ~model:m_png ~full_repaint:false
  in
  check string "no pre-clear on initial placement" "" s1.pre_present_bytes;
  check bool "emits Kitty placement bytes" true
    (String.length s1.post_present_bytes > 0);
  check bool "placement binds Memory_diagram slot id" true
    (String.contains s1.post_present_bytes '\x1b'
    && has_substring s1.post_present_bytes mem_id_token);
  (match
     parse_kitty_param s1.post_present_bytes "c",
     parse_kitty_param s1.post_present_bytes "r"
   with
  | Some c, Some r ->
      check bool "Kitty c= strictly within body_rect.w" true
        (c >= 1 && c <= body_rect.w);
      check bool "Kitty r= strictly within body_rect.h" true
        (r >= 1 && r <= body_rect.h)
  | (Some _ | None), (Some _ | None) ->
      fail "expected explicit c= and r= bounds on Kitty placement");
  check bool "tracks active graphic state" true (Option.is_some s1.next_state);

  (* Kitty with cell_pixels = None MUST still bound both c= and r= with 1:2 aspect ratio *)
  let cols_no_cp, rows_no_cp =
    Graphics.fit_cells ~cell_pixels:None ~image_pixels:(Some (1240, 540))
      ~columns:66 ~rows:30
  in
  check (pair int int) "1240x540 in 66x30 without cell_pixels -> (66, 14)"
    (66, 14) (cols_no_cp, rows_no_cp);
  let cols_banner, rows_banner =
    Graphics.fit_cells ~cell_pixels:(Some (10, 20))
      ~image_pixels:(Some (1240, 100)) ~columns:12 ~rows:10
  in
  check (pair int int) "wide banner in 12x10 bounds c=12, r=1" (12, 1)
    (cols_banner, rows_banner);
  let cols_no_img, rows_no_img =
    Graphics.fit_cells ~cell_pixels:None ~image_pixels:None ~columns:40 ~rows:20
  in
  check (pair int int) "missing image_pixels caps strictly to box" (40, 20)
    (cols_no_img, rows_no_img);
  let kitty_no_cell_pixels = { kitty_probe with cell_pixels = None } in
  let s_no_cp =
    App.step_memory_graphic ~active:None ~probe:kitty_no_cell_pixels
      ~term_program:None ~in_tmux:false ~model:m_png ~full_repaint:false
  in
  (match
     parse_kitty_param s_no_cp.post_present_bytes "c",
     parse_kitty_param s_no_cp.post_present_bytes "r"
   with
  | Some c, Some r ->
      check bool "cell_pixels=None c= bounded" true
        (c >= 1 && c <= body_rect.w);
      check bool "cell_pixels=None r= bounded" true
        (r >= 1 && r <= body_rect.h)
  | (Some _ | None), (Some _ | None) ->
      fail "expected explicit c= and r= when cell_pixels = None");

  (* Transition 2: Unchanged key + rect skips redundant re-emit *)
  let s2 =
    App.step_memory_graphic ~active:s1.next_state ~probe:kitty_probe
      ~term_program:None ~in_tmux:false ~model:m_png ~full_repaint:false
  in
  check string "unchanged -> no pre-clear" "" s2.pre_present_bytes;
  check bool "unchanged -> no invalidate_rect" true
    (Option.is_none s2.invalidate_rect);
  check string "unchanged -> skips redundant place" "" s2.post_present_bytes;
  check bool "unchanged -> preserves active state" true
    (Option.equal App.equal_memory_graphic_state s1.next_state s2.next_state);

  (* Transition 2b: Composer '/' and '@' popups clear Kitty graphic cleanly without screen invalidation, then re-place on dismiss *)
  let m_focused, _ = Update.step ~now:now0 m_png (Msg.Key_event (key_char "i")) in
  let m_slash, _ =
    Update.step ~now:now0 m_focused (Msg.Key_event (key_char "/"))
  in
  check bool "composer slash popup active" true
    (match Composer_popup.resolve m_slash with
    | Composer_popup.Composer_popup_slash _ -> true
    | Composer_popup.Composer_popup_none | Composer_popup.Composer_popup_mention _ ->
        false);
  let s_popup =
    App.step_memory_graphic ~active:s2.next_state ~probe:kitty_probe
      ~term_program:None ~in_tmux:false ~model:m_slash ~full_repaint:false
  in
  check string "slash popup emits Kitty delete_image"
    (Graphics.delete_image ~image_id:(Graphics.image_id Graphics.Memory_diagram))
    s_popup.pre_present_bytes;
  check bool "Kitty slash popup needs no cell invalidation" true
    (Option.is_none s_popup.invalidate_rect);
  check string "slash popup suppresses placement" "" s_popup.post_present_bytes;
  check bool "slash popup clears active state" true
    (Option.is_none s_popup.next_state);
  let m_dismiss, _ =
    Update.step ~now:now0 m_slash (Msg.Key_event (key_special Keymap.Input.Escape))
  in
  let s_after_dismiss =
    App.step_memory_graphic ~active:s_popup.next_state ~probe:kitty_probe
      ~term_program:None ~in_tmux:false ~model:m_dismiss ~full_repaint:false
  in
  check bool "dismissing slash popup re-places Kitty graphic" true
    (String.length s_after_dismiss.post_present_bytes > 0
    && Option.is_some s_after_dismiss.next_state);

  let m_mention, _ =
    Update.step ~now:now0 m_focused (Msg.Key_event (key_char "@"))
  in
  check bool "composer mention popup active" true
    (match Composer_popup.resolve m_mention with
    | Composer_popup.Composer_popup_mention _ -> true
    | Composer_popup.Composer_popup_none | Composer_popup.Composer_popup_slash _ ->
        false);
  let s_mention =
    App.step_memory_graphic ~active:s2.next_state ~probe:kitty_probe
      ~term_program:None ~in_tmux:false ~model:m_mention ~full_repaint:false
  in
  check bool "Kitty mention popup clears graphic via delete_image without cell invalidation" true
    (String.length s_mention.pre_present_bytes > 0
    && Option.is_none s_mention.invalidate_rect
    && Option.is_none s_mention.next_state);

  (* Transition 3: Mode switch to Mermaid emits Kitty delete_image without full cell invalidation *)
  let m_mermaid, _ = Update.step ~now:now0 m_png (Msg.Key_event (key_char "v")) in
  let s3 =
    App.step_memory_graphic ~active:s2.next_state ~probe:kitty_probe
      ~term_program:None ~in_tmux:false ~model:m_mermaid ~full_repaint:false
  in
  check string "mode switch emits Kitty delete_image"
    (Graphics.delete_image ~image_id:(Graphics.image_id Graphics.Memory_diagram))
    s3.pre_present_bytes;
  check bool "Kitty mode switch needs no cell invalidation" true
    (Option.is_none s3.invalidate_rect);
  check string "mode switch emits no placement" "" s3.post_present_bytes;
  check bool "mode switch resets active state to None" true
    (Option.is_none s3.next_state);

  (* Transition 4: Esc close emits Kitty delete_image without cell invalidation *)
  let m_closed, _ =
    Update.step ~now:now0 m_png (Msg.Key_event (key_special Keymap.Input.Escape))
  in
  let s4 =
    App.step_memory_graphic ~active:s1.next_state ~probe:kitty_probe
      ~term_program:None ~in_tmux:true ~model:m_closed ~full_repaint:false
  in
  check string "Esc under TMUX wraps delete_image in tmux DCS"
    (Graphics.tmux_wrapped
       (Graphics.delete_image
          ~image_id:(Graphics.image_id Graphics.Memory_diagram)))
    s4.pre_present_bytes;
  check bool "Kitty Esc close needs no cell invalidation" true
    (Option.is_none s4.invalidate_rect);
  check bool "Esc clears active graphic state" true
    (Option.is_none s4.next_state);

  (* Transition 5: iTerm2 protocol uses OSC 1337 placement, invalidates only its rect on popup & close, and re-places *)
  let s_it2 =
    App.step_memory_graphic ~active:None ~probe:Probe.empty_observation
      ~term_program:(Some "iTerm.app") ~in_tmux:false ~model:m_png
      ~full_repaint:false
  in
  check bool "iTerm2 emits OSC 1337 placement" true
    (String.length s_it2.post_present_bytes > 0);
  let s_it2_popup =
    App.step_memory_graphic ~active:s_it2.next_state
      ~probe:Probe.empty_observation ~term_program:(Some "iTerm.app")
      ~in_tmux:false ~model:m_slash ~full_repaint:false
  in
  check bool "iTerm2 slash popup invalidates only diagram rect & clears active state"
    true
    (Option.equal Rect.equal (Some body_rect) s_it2_popup.invalidate_rect
    && Option.is_none s_it2_popup.next_state);
  let s_it2_after =
    App.step_memory_graphic ~active:s_it2_popup.next_state
      ~probe:Probe.empty_observation ~term_program:(Some "iTerm.app")
      ~in_tmux:false ~model:m_dismiss ~full_repaint:false
  in
  check bool "iTerm2 re-places image cleanly after popup dismiss" true
    (String.length s_it2_after.post_present_bytes > 0
    && Option.is_some s_it2_after.next_state);
  let s_it2_close =
    App.step_memory_graphic ~active:s_it2.next_state
      ~probe:Probe.empty_observation ~term_program:(Some "iTerm.app")
      ~in_tmux:false ~model:m_closed ~full_repaint:false
  in
  check string "iTerm2 close has no Kitty delete bytes" ""
    s_it2_close.pre_present_bytes;
  check bool "iTerm2 close invalidates only diagram rect to repaint cells" true
    (Option.equal Rect.equal (Some body_rect) s_it2_close.invalidate_rect)

(* 6. TERM=dumb + TERM_PROGRAM=iTerm.app masking *)

let test_term_dumb_masks_term_program () =
  let env_of pairs k = List.assoc_opt k pairs in
  check (option string) "TERM=dumb masks iTerm.app" None
    (Graphics.effective_term_program
       ~getenv:(env_of [ ("TERM", "dumb"); ("TERM_PROGRAM", "iTerm.app") ]));
  check (option string) "TERM=DUMB masks iTerm.app" None
    (Graphics.effective_term_program
       ~getenv:(env_of [ ("TERM", " DUMB "); ("TERM_PROGRAM", "iTerm.app") ]));
  check (option string) "empty TERM masks iTerm.app" None
    (Graphics.effective_term_program
       ~getenv:(env_of [ ("TERM", ""); ("TERM_PROGRAM", "iTerm.app") ]));
  check (option string) "missing TERM masks iTerm.app" None
    (Graphics.effective_term_program
       ~getenv:(env_of [ ("TERM_PROGRAM", "iTerm.app") ]));
  check (option string) "xterm-256color preserves iTerm.app" (Some "iTerm.app")
    (Graphics.effective_term_program
       ~getenv:
         (env_of [ ("TERM", "xterm-256color"); ("TERM_PROGRAM", "iTerm.app") ]));

  let term_program =
    Graphics.effective_term_program
      ~getenv:(env_of [ ("TERM", "dumb"); ("TERM_PROGRAM", "iTerm.app") ])
  in
  check bool "dumb terminal resolves to Unsupported_protocol" true
    (Graphics.equal_graphics_protocol
       (Graphics.protocol_of_probe ~graphics:None ~term_program)
       Graphics.Unsupported_protocol);
  let act = sample_activity ~keeper:"alpha" in
  let facts = sample_facts ~keeper:"alpha" in
  let chart =
    Memory_diagram.chart_of_activity ~keeper:"alpha" ~activity:act
      ~facts:(Some facts) ~selected:(List.hd act.events)
    |> Option.get
    |> fun lineage -> Memory_lineage.Single_lineage lineage
  in
  let pele_calls = ref 0 in
  let payload =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun _ ->
        incr pele_calls;
        Ok (sample_png ~w:1240 ~h:540))
      ~probe:Probe.empty_observation ~term_program
      ~palette:(Some (sample_palette ())) ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_pele_card
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:80 ~chart ()
  in
  check int "dumb + iTerm.app never calls Pele" 0 !pele_calls;
  (match payload with
  | Knowledge_store.Diagram_text { lines = _ :: _; note = Some _ } -> ()
  | Knowledge_store.Diagram_text _ | Knowledge_store.Diagram_pele_png _ ->
      fail "expected text fallback on TERM=dumb");
  let m0 = model_in_keeper_memory_dive ~keeper:"alpha" in
  let m_open, _ = Update.step ~now:now0 m0 (Msg.Key_event (key_char ".")) in
  let req_id = (Option.get m_open.knowledge.memory_diagram).request_id in
  let m_png, _ =
    Update.step ~now:now0 m_open
      (Msg.Memory_diagram_rendered
         {
           epoch = m_open.epoch;
           request_id = req_id;
           keeper = "alpha";
           event_identity = "ev-1";
           kind = Knowledge_store.Diagram_pele_card;
           mode = Knowledge_store.Diagram_mode_auto;
           result =
             Ok
               (Knowledge_store.Diagram_pele_png
                  {
                    png = sample_png ~w:1240 ~h:540;
                    pixel_size = Some (1240, 540);
                    format_label = "Pele SVG";
                    fallback_lines = [ "fallback" ];
                  });
         })
  in
  let step_dumb =
    App.step_memory_graphic ~active:None ~probe:Probe.empty_observation
      ~term_program ~in_tmux:false ~model:m_png ~full_repaint:false
  in
  check string "TERM=dumb emits zero OSC 1337 bytes" ""
    step_dumb.post_present_bytes;
  let step_tmux_ghostty =
    App.step_memory_graphic ~active:None ~probe:Probe.empty_observation
      ~term_program:(Some "ghostty") ~in_tmux:true ~model:m_png
      ~full_repaint:false
  in
  check string "tmux with graphics=None emits zero Kitty APC bytes even for ghostty"
    "" step_tmux_ghostty.post_present_bytes;
  let step_direct_ghostty =
    App.step_memory_graphic ~active:None ~probe:Probe.empty_observation
      ~term_program:(Some "ghostty") ~in_tmux:false ~model:m_png
      ~full_repaint:false
  in
  check bool "direct Ghostty with graphics=None emits Kitty APC bytes" true
    (String.length step_direct_ghostty.post_present_bytes > 0)

(* 7. Hidden diagram on narrow 4 Keepers / Micro does not hijack Esc/y/v,
      Enter is no-op in 3 -> Memory when diagram open,
      [r] retries failed diagram, Msg.Resize re-layouts open text diagram *)

let test_visibility_enter_refresh_and_resize () =
  (* 7a. Compact (< 104 cols) 4 Keepers > Memory renders open diagram in full body card;
         switching away from Keeper_memory tab (or Micro viewport) hides diagram without key hijack *)
  let m0 =
    Model.initial ~cols:140 ~rows:40 ~lang:Say.Lang_ko
      ~wall_unix:1_700_000_500.0 ()
  in
  let fleet =
    Fleet_store.empty
    |> Fleet_store.apply_keepers ~observed_at:now0
         [ sample_keeper "alpha"; sample_keeper "beta" ]
    |> Fleet_store.select_keeper "alpha"
    |> Fleet_store.set_keeper_dive_tab Nav.Keeper_memory
  in
  let knowledge =
    Knowledge_store.empty
    |> Knowledge_store.set_memory_diff_keeper (Some "alpha")
    |> Knowledge_store.set_keeper_memory_activity ~keeper:"alpha"
         (Observed.known ~observed_at:now0 (sample_activity ~keeper:"alpha"))
    |> Knowledge_store.set_keeper_memory_facts ~keeper:"alpha"
         (Observed.known ~observed_at:now0 (sample_facts ~keeper:"alpha"))
  in
  let m_kp0, _ = Update_nav.switch_workspace { m0 with fleet; knowledge } Nav.Keepers in
  (* Compact width (cols=80 < 104) on 4 Keepers > Memory opens diagram cleanly in full body card *)
  let m_compact0, _ =
    Update.step ~now:now0 m_kp0 (Msg.Resize { cols = 80; rows = 30 })
  in
  let m_compact_open, cmds_compact_open =
    Update.step ~now:now0 m_compact0 (Msg.Key_event (key_char "."))
  in
  check bool "diagram active on compact (< 104) 4 Keepers > Memory" true
    (Option.is_some (Memory_diagram.active_diagram m_compact_open));
  check bool "compact 4 Keepers > Memory dispatches Render_memory_diagram" true
    (Option.is_some (find_render_cmd cmds_compact_open));
  let m_compact_v, _ =
    Update.step ~now:now0 m_compact_open (Msg.Key_event (key_char "v"))
  in
  check bool "v cycles mode on compact 4 Keepers > Memory" true
    (Knowledge_store.equal_memory_diagram_mode
       (Option.get m_compact_v.knowledge.memory_diagram).mode
       Knowledge_store.Diagram_mode_mermaid);
  let m_compact_esc, _ =
    Update.step ~now:now0 m_compact_v (Msg.Key_event (key_special Keymap.Input.Escape))
  in
  check bool "Esc closes compact 4 Keepers > Memory diagram cleanly" true
    (Option.is_none m_compact_esc.knowledge.memory_diagram);

  (* Hidden diagram when tab is switched away from Keeper_memory does NOT hijack v / y / Esc *)
  let m_kp_open, _ = Update.step ~now:now0 m_kp0 (Msg.Key_event (key_char ".")) in
  check bool "diagram active on wide split 4 Keepers" true
    (Option.is_some (Memory_diagram.active_diagram m_kp_open));
  let m_hidden =
    {
      m_kp_open with
      fleet = Fleet_store.set_keeper_dive_tab Nav.Keeper_chat m_kp_open.fleet;
    }
  in
  check bool "non-Memory tab hides active_memory_keeper" true
    (Option.is_none (Memory_diagram.active_memory_keeper m_hidden));
  check bool "non-Memory tab hides active_diagram" true
    (Option.is_none (Memory_diagram.active_diagram m_hidden));
  let m_hidden_v, cmds_hidden_v =
    Update.step ~now:now0 m_hidden (Msg.Key_event (key_char "v"))
  in
  check bool "v does not re-render hidden diagram" true
    (Option.is_none (find_render_cmd cmds_hidden_v));
  check bool "hidden diagram mode unchanged by v" true
    (Knowledge_store.equal_memory_diagram_mode
       (Option.get m_hidden_v.knowledge.memory_diagram).mode
       Knowledge_store.Diagram_mode_auto);
  let _, cmds_hidden_y =
    Update.step ~now:now0 m_hidden (Msg.Key_event (key_char "y"))
  in
  let copied_hidden =
    List.exists
      (function
        | Cmd.Copy_clipboard s ->
            String.equal s
              (Option.get m_hidden.knowledge.memory_diagram).copy_source
        | Cmd.Batch _
        | Cmd.Http_get _
        | Cmd.Http_post _
        | Cmd.Http_put _
        | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
        | Cmd.Voice_cmd _
        | Cmd.Render_memory_diagram _
        | Cmd.Cancel_memory_diagram
        | Cmd.Fetch_artifact_and_copy _
        | Cmd.Export_artifact _
      | Cmd.Upload_attachment_file _
      | Cmd.Paste_clipboard_image _
      | Cmd.Fetch_inspector_image _
      | Cmd.Export_attachment _
      | Cmd.Play_media _
      | Cmd.Stop_media_playback
        | Cmd.Open_memory_postcard _
        | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Quit _ ->
            false)
      (Cmd.flatten cmds_hidden_y)
  in
  check bool "y does not copy hidden diagram" false copied_hidden;
  let m_hidden_esc, _ =
    Update.step ~now:now0 m_hidden (Msg.Key_event (key_special Keymap.Input.Escape))
  in
  check bool "Esc does not hijack/close hidden diagram" true
    (Option.is_some m_hidden_esc.knowledge.memory_diagram);

  (* Micro viewport also hides active_diagram on Keepers Memory *)
  let m_dive = model_in_keeper_memory_dive ~keeper:"alpha" in
  let m_dive_open, dive_open_cmds =
    Update.step ~now:now0 m_dive (Msg.Key_event (key_char "."))
  in
  (match find_render_cmd (Cmd.flatten dive_open_cmds) with
  | Some (Cmd.Render_memory_diagram { pele_timeout_s; _ }) ->
      check (float 0.0) "explicit Memory render has no default deadline" 0.0
        pele_timeout_s
  | Some _ | None -> fail "expected a Memory render command");
  let m_micro, _ =
    Update.step ~now:now0 m_dive_open (Msg.Resize { cols = 50; rows = 14 })
  in
  check bool "Micro viewport hides active_diagram" true
    (Option.is_none (Memory_diagram.active_diagram m_micro));

  (* 7b. Enter in 3 -> Memory with open diagram is a no-op (never pins or pushes a dive) *)
  let diff_snap : Wire_knowledge.memory_diff =
    {
      scope = Wire_knowledge.Scope_keeper "alpha";
      range =
        {
          from_rev = Some 1;
          to_rev = Some 3;
          from_unix = Some 1_700_000_100.0;
          to_unix = Some 1_700_000_300.0;
          window = Some "24h";
        };
      retrieval_heat =
        Some {
          hot = 0;
          warm = 0;
          cold = 0;
          never_retrieved = 0;
          total_events = 0;
          unreadable_event_lines = 0;
        };
      body =
        Wire_knowledge.Keeper_diff
          {
            counts =
              {
                total_facts_now = 2;
                added = 0;
                updated = 0;
                retracted = 0;
                invalidated = 0;
                journal_failures_in_window = 0;
                journal_quarantines_in_window = 0;
                undecodable_journal_lines = 0;
                history_coverage = None;
              };
            revisions = [];
            added = [];
            updated = [];
            retracted = [];
            invalidated = [];
            writer_status = None;
          };
    }
  in
  let k_mem =
    knowledge
    |> Knowledge_store.set_tab Nav.Knowledge_memory
    |> Knowledge_store.set_memory_diff_keeper (Some "alpha")
    |> Knowledge_store.set_memory_diff ~keeper:(Some "alpha")
         ~window:Knowledge_store.Window_24h
         (Observed.known ~observed_at:now0 diff_snap)
  in
  let m_k3, _ =
    Update_nav.switch_workspace { m0 with fleet; knowledge = k_mem } Nav.Knowledge
  in
  let m_k3_open, _ = Update.step ~now:now0 m_k3 (Msg.Key_event (key_char ".")) in
  check bool "3 -> Memory opens diagram" true
    (Option.is_some (Memory_diagram.active_diagram m_k3_open));
  let m_k3_enter, _ =
    Update.step ~now:now0 m_k3_open (Msg.Key_event (key_special Keymap.Input.Enter))
  in
  check bool "Enter in 3 -> Memory does not push a dive" true
    (Option.is_none (Model.active_inspector m_k3_enter));
  check bool "Enter in 3 -> Memory keeps diagram open" true
    (Option.is_some (Memory_diagram.active_diagram m_k3_enter));

  let missing_id = "m-retracted-outside-activity-window" in
  let selected_diff =
    match diff_snap.body with
    | Wire_knowledge.Keeper_diff body ->
        let retracted : Wire_knowledge.memory_retracted_fact =
          {
            event_order = None;
            memory_id = missing_id;
            category = "fact";
            text = "Retracted memory";
            removed_at_rev = Some 3;
            at_unix = Some 1_700_000_300.0;
            removed_by = None;
            drop_reason = None;
          }
        in
        { diff_snap with
          body = Wire_knowledge.Keeper_diff
            { body with counts = { body.counts with retracted = 1 };
              retracted = [ retracted ] } }
    | Wire_knowledge.World_diff _ -> fail "expected a keeper diff fixture"
  in
  let selection =
    m_k3.knowledge
    |> Knowledge_store.set_memory_view_mode Knowledge_store.View_diff
    |> Knowledge_store.set_memory_diff ~keeper:(Some "alpha")
         ~window:Knowledge_store.Window_24h
         (Observed.known ~observed_at:now0 selected_diff)
  in
  check bool "the retracted row is selected" true
    (match Knowledge_store.selected_memory_diff_item_for
       ~keeper_opt:(Some "alpha") selection with
    | Some (Knowledge_store.Keeper_retracted fact) -> String.equal fact.memory_id missing_id
    | _ -> false);
  let m_missing, missing_commands =
    Update.step ~now:now0 { m_k3 with knowledge = selection }
      (Msg.Key_event (key_char "."))
  in
  check bool "missing selected fact cannot open another memory diagram" true
    (Option.is_none m_missing.knowledge.memory_diagram);
  check bool "missing selected fact sends no renderer command" true
    (Option.is_none (find_render_cmd (Cmd.flatten missing_commands)));

  (* 7c. [r] retries a Failed diagram with incremented request_id *)
  let req_failed = (Option.get m_dive_open.knowledge.memory_diagram).request_id in
  let m_failed, _ =
    Update.step ~now:now0 m_dive_open
      (Msg.Memory_diagram_rendered
         {
           epoch = m_dive_open.epoch;
           request_id = req_failed;
           keeper = "alpha";
           event_identity = "ev-1";
           kind = Knowledge_store.Diagram_pele_card;
           mode = Knowledge_store.Diagram_mode_auto;
           result = Error "transient pele failure";
         })
  in
  check bool "diagram enters Failed state" true
    (match (Option.get m_failed.knowledge.memory_diagram).render with
    | Knowledge_store.Diagram_render_failed _ -> true
    | Knowledge_store.(Diagram_rendering _ | Diagram_rendered _) -> false);
  let preferences =
    match
      Wire_config.decode_tui_preferences
        (`Assoc
          [ ( "data",
              `Assoc
                [ ( "tuiPreferences",
                    `Assoc
                      [ ("theme", `Null); ("language", `Null);
                        ("boardSort", `Null); ("reduceMotion", `Null);
                        ("hintsVisible", `Null);
                        ("coalesceQueuedInput", `Null);
                        ("sendOnStop", `Null); ("audioInputDevice", `Null);
                        ("peleTimeoutS", `Float 17.5) ] ) ] ) ])
    with
    | Ok preferences -> preferences
    | Error detail -> fail detail
  in
  let m_configured, _ =
    Update.step ~now:now0 m_failed
      (Msg.Http_reply
         { epoch = m_failed.epoch; reply = Msg.Reply_tui_preferences (Ok preferences) })
  in
  let m_retry, retry_cmds =
    Update.step ~now:now0 m_configured (Msg.Key_event (key_char "r"))
  in
  let d_retry = Option.get m_retry.knowledge.memory_diagram in
  check bool "[r] puts failed diagram back into Loading" true
    (rendering d_retry);
  check bool "[r] allocates fresh request_id" true
    (d_retry.request_id > req_failed);
  (match find_render_cmd retry_cmds with
  | Some (Cmd.Render_memory_diagram { pele_timeout_s; _ }) ->
      check (float 0.0) "[r] uses the newly observed deadline" 17.5
        pele_timeout_s
  | Some _ | None -> fail "expected a new Memory render command");

  (* 7d. Msg.Resize re-layouts open text/fallback diagram to new width,
         but avoids redundant Pele re-dispatch for active PNGs *)
  let m_text, _ =
    Update.step ~now:now0 m_retry
      (Msg.Memory_diagram_rendered
         {
           epoch = m_retry.epoch;
           request_id = d_retry.request_id;
           keeper = "alpha";
           event_identity = "ev-1";
           kind = Knowledge_store.Diagram_pele_card;
           mode = Knowledge_store.Diagram_mode_auto;
           result =
             Ok
               (Knowledge_store.Diagram_text
                  { lines = [ "wide-layout" ]; note = None });
         })
  in
  let m_resized_text, resize_text_cmds =
    Update.step ~now:now0 m_text (Msg.Resize { cols = 96; rows = 40 })
  in
  let d_resized = Option.get m_resized_text.knowledge.memory_diagram in
  check bool "Resize on text diagram increments request_id" true
    (d_resized.request_id > d_retry.request_id);
  (match find_render_cmd resize_text_cmds with
  | Some (Cmd.Render_memory_diagram { max_width; request_id; _ }) ->
      check int "Resize command carries new request_id" d_resized.request_id
        request_id;
      check bool "Resize command uses narrowed max_width (< 100)" true
        (max_width < 100)
  | Some _ | None ->
      fail "expected Cmd.Render_memory_diagram when resizing open text diagram");

  let m_png_live, _ =
    Update.step ~now:now0 m_resized_text
      (Msg.Memory_diagram_rendered
         {
           epoch = m_resized_text.epoch;
           request_id = d_resized.request_id;
           keeper = "alpha";
           event_identity = "ev-1";
           kind = Knowledge_store.Diagram_pele_card;
           mode = Knowledge_store.Diagram_mode_auto;
           result =
             Ok
               (Knowledge_store.Diagram_pele_png
                  {
                    png = sample_png ~w:1240 ~h:540;
                    pixel_size = Some (1240, 540);
                    format_label = "Pele SVG";
                    fallback_lines = [ "fallback" ];
                  });
         })
  in
  let _, resize_png_cmds =
    Update.step ~now:now0 m_png_live (Msg.Resize { cols = 120; rows = 40 })
  in
  check bool "Resize on visible PNG does not re-spawn Pele" true
    (Option.is_none (find_render_cmd resize_png_cmds))

(* 8. Cooperative Pele subprocess cancellation kills sleeping helper promptly *)

let test_pele_cooperative_cancellation () =
  let tmp_dir = Filename.temp_file "masc-pele-cancel-" "" in
  Sys.remove tmp_dir;
  Unix.mkdir tmp_dir 0o700;
  let script = Filename.concat tmp_dir "slow-pele.sh" in
  Fun.protect
    ~finally:(fun () ->
      (try Sys.remove script with Sys_error _ -> ());
      try Unix.rmdir tmp_dir with Unix.Unix_error _ -> ())
    (fun () ->
      Out_channel.with_open_bin script (fun oc ->
          Out_channel.output_string oc "#!/bin/sh\nexec /bin/sleep 5\n");
      Unix.chmod script 0o700;
      let cancelled = Atomic.make false in
      let scene =
        Pele.scene ~format:Pele.Svg ~max_width:800 ~font_size:14 ~now_ms:0L
          ~colors:None "<svg/>"
      in
      let runner =
        Pele.process_runner ~executable:script ~timeout_s:5.0
          ~cancelled:(fun () -> Atomic.get cancelled)
          ()
      in
      let t0 = Clock.Mono.now () in
      let res = ref (Ok "") in
      Eio_main.run (fun env ->
          let clock = Eio.Stdenv.clock env in
          Eio.Fiber.both
            (fun () ->
              res :=
                Eio_unix.run_in_systhread (fun () ->
                    Pele.render ~cache_dir:tmp_dir ~timeout_s:5.0
                      ~cancelled:(fun () -> Atomic.get cancelled)
                      ~runner scene))
            (fun () ->
              Eio.Time.sleep clock 0.05;
              Atomic.set cancelled true));
      let elapsed = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t0 in
      check (result string string) "cancelled Pele returns Error"
        (Error "Pele was cancelled") !res;
  check bool "Pele cooperative cancellation kills sleeping helper promptly" true
    (elapsed < 1.5);
  (* Keymap Help SSOT documents '.', 'Ctrl+O', and 'v' with zero collisions *)
  check int "keymap has zero collisions" 0 (List.length (Keymap.collisions ()));
  let help_groups =
    Keymap.help_entries ~scope_chain:Keymap.all_scopes ~lang:Say.Lang_en
  in
  let help_keys =
    List.concat_map
      (fun (g : Keymap.help_group) ->
        List.concat_map (fun (e : Keymap.help_entry) -> e.keys) g.entries)
      help_groups
  in
  check bool "Help SSOT lists '.'" true (List.mem "." help_keys);
  check bool "Help SSOT lists 'v'" true (List.mem "v" help_keys);
  check bool "Help SSOT lists 'Ctrl+O'" true (List.mem "Ctrl+O" help_keys);
  let md_ref = Keymap.render_markdown_reference ~lang:Say.Lang_en () in
  check bool "Markdown reference documents '.'" true
    (has_substring md_ref "`.`");
  check bool "Markdown reference documents 'v'" true
    (has_substring md_ref "`v`");
  check bool "Markdown reference documents Formation Tree on Ctrl+O" true
    (has_substring md_ref "Formation Tree"))

let test_all_subviews_and_orphan_fact_category_graph () =
  let m0 = model_in_keeper_memory_dive ~keeper:"alpha" in

  (* 1. All keeper-scoped subviews in Keepers Memory allow '.' and Ctrl+O,
        and Esc restores the exact prior subview. Kmem_facts_tree opens the
        full multi-node Category_graph instead of a single-fact snapshot. *)
  let check_keeper_subview ~expect_category_graph label subview =
    let m_sv =
      { m0 with knowledge = { m0.knowledge with keeper_memory_subview = subview } }
    in
    let m_open, cmds_open =
      Update.step ~now:now0 m_sv (Msg.Key_event (key_char "."))
    in
    check bool (label ^ ": '.' opens diagram") true
      (Option.is_some (Memory_diagram.active_diagram m_open));
    check bool (label ^ ": '.' dispatches Render_memory_diagram") true
      (Option.is_some (find_render_cmd cmds_open));
    let m_tree, _ =
      Update.step ~now:now0 m_open (Msg.Key_event (key_char ~ctrl:true "o"))
    in
    let d_tree = Option.get m_tree.knowledge.memory_diagram in
    if expect_category_graph then begin
      check bool (label ^ ": opens Diagram_category_graph") true
        (Knowledge_store.equal_memory_diagram_kind d_tree.kind
           Knowledge_store.Diagram_category_graph);
      check bool (label ^ ": Ctrl+O switches Category_graph to Tree mode") true
        (Knowledge_store.equal_memory_diagram_mode d_tree.mode
           Knowledge_store.Diagram_mode_tree)
    end
    else
      check bool (label ^ ": Ctrl+O switches to Formation Tree") true
        (Knowledge_store.equal_memory_diagram_kind d_tree.kind
           Knowledge_store.Diagram_formation_tree);
    let m_esc, _ =
      Update.step ~now:now0 m_tree (Msg.Key_event (key_special Keymap.Input.Escape))
    in
    check bool (label ^ ": Esc closes diagram") true
      (Option.is_none m_esc.knowledge.memory_diagram);
    check bool (label ^ ": Esc preserves exact prior keeper_memory_subview") true
      (Knowledge_store.equal_keeper_memory_subview
         m_esc.knowledge.keeper_memory_subview subview)
  in
  check_keeper_subview ~expect_category_graph:true "Kmem_facts_tree"
    Knowledge_store.Kmem_facts_tree;
  check_keeper_subview ~expect_category_graph:false "Kmem_health"
    Knowledge_store.Kmem_health;
  check_keeper_subview ~expect_category_graph:false "Kmem_journal"
    Knowledge_store.Kmem_journal;

  (* 2. Non-Diff_flow subviews in 3 Knowledge -> Memory (Mem_health_ledger, Mem_context)
        allow '.' and Ctrl+O when a keeper is selected *)
  let m_k_base =
    let m_init =
      Model.initial ~cols:140 ~rows:40 ~lang:Say.Lang_en
        ~wall_unix:1_700_000_500.0 ()
    in
    let knowledge =
      Knowledge_store.empty
      |> Knowledge_store.set_tab Nav.Knowledge_memory
      |> Knowledge_store.set_memory_diff_keeper (Some "alpha")
      |> Knowledge_store.set_keeper_memory_activity ~keeper:"alpha"
           (Observed.known ~observed_at:now0 (sample_activity ~keeper:"alpha"))
      |> Knowledge_store.set_keeper_memory_facts ~keeper:"alpha"
           (Observed.known ~observed_at:now0 (sample_facts ~keeper:"alpha"))
    in
    fst (Update_nav.switch_workspace { m_init with knowledge } Nav.Knowledge)
  in
  List.iter
    (fun (label, subview) ->
      let m_sv =
        { m_k_base with knowledge = { m_k_base.knowledge with memory_subview = subview } }
      in
      let m_open, cmds_open =
        Update.step ~now:now0 m_sv (Msg.Key_event (key_char "."))
      in
      check bool (label ^ ": '.' opens diagram") true
        (Option.is_some (Memory_diagram.active_diagram m_open));
      check bool (label ^ ": '.' emits Render_memory_diagram") true
        (Option.is_some (find_render_cmd cmds_open));
      let m_esc, _ =
        Update.step ~now:now0 m_open
          (Msg.Key_event (key_special Keymap.Input.Escape))
      in
      check bool (label ^ ": Esc closes diagram") true
        (Option.is_none m_esc.knowledge.memory_diagram);
      check bool (label ^ ": Esc preserves exact prior memory_subview") true
        (Knowledge_store.equal_memory_subview m_esc.knowledge.memory_subview
           subview))
    [
      ("Mem_health_ledger", Knowledge_store.Mem_health_ledger);
      ("Mem_context", Knowledge_store.Mem_context);
    ];

  (* 3. Ordinary fact absent from last 50 activity events (m-orphan) opens the
        full multi-node Category_graph covering all facts with m-orphan focused! *)
  let m_facts_en =
    let m_en =
      Model.initial ~cols:140 ~rows:40 ~lang:Say.Lang_en
        ~wall_unix:1_700_000_500.0 ()
    in
    let fleet = m0.fleet in
    let knowledge =
      m0.knowledge
      |> Knowledge_store.set_memory_view_mode Knowledge_store.View_facts
    in
    let m1, _ =
      Update_nav.jump_to_keeper ~preserve_return:false ~zoomed:true
        ~tab:Nav.Keeper_memory { m_en with fleet; knowledge } "alpha"
    in
    (* Move selection down twice to reach m-orphan (index 2: m-1, m-3, m-orphan) *)
    let m2, _ = Update.step ~now:now0 m1 (Msg.Key_event (key_char "j")) in
    let m3, _ = Update.step ~now:now0 m2 (Msg.Key_event (key_char "j")) in
    m3
  in
  let m_orphan_open, orphan_cmds =
    Update.step ~now:now0 m_facts_en (Msg.Key_event (key_char "."))
  in
  let d_orphan =
    match m_orphan_open.knowledge.memory_diagram with
    | Some d -> d
    | None ->
        fail
          "expected multi-node category graph for ordinary fact absent from activity"
  in
  check string "orphan fact category graph event_identity" "category:m-orphan"
    d_orphan.event_identity;
  check bool "orphan fact opens Diagram_category_graph" true
    (Knowledge_store.equal_memory_diagram_kind d_orphan.kind
       Knowledge_store.Diagram_category_graph);
  check bool "orphan fact uses Diagram_source_category_graph (Some m-orphan)" true
    (match d_orphan.source with
    | Knowledge_store.Diagram_source_category_graph (Some id) ->
        String.equal id "m-orphan"
    | Knowledge_store.Diagram_source_category_graph None
    | Knowledge_store.Diagram_source_event _
    | Knowledge_store.Diagram_source_merge_pipeline _
    | Knowledge_store.Diagram_source_merge_metrics _
    | Knowledge_store.Diagram_source_world_graph ->
        false);
  (match find_render_cmd orphan_cmds with
  | Some (Cmd.Render_memory_diagram { chart = Category_graph cg; _ }) ->
      check (option string) "focus_id points to m-orphan" (Some "m-orphan")
        cg.focus_id;
      let total_facts =
        List.fold_left
          (fun acc (cl : Memory_lineage.category_cluster) ->
            acc + List.length cl.facts)
          0 cg.clusters
      in
      check int "all 3 ordinary facts included in multi-node Category_graph" 3
        total_facts;
      let chart = Memory_lineage.Category_graph cg in
      let probe = { Probe.empty_observation with graphics = Some Probe.Graphics_supported } in
      let render ~mode run_pele =
        Cmd_executor.render_memory_diagram_payload ~run_pele ~probe
          ~term_program:None ~palette:None ~keeper:"alpha"
          ~kind:Knowledge_store.Diagram_category_graph ~mode ~ko:false
          ~tz_offset_sec:0 ~now_unix:1_700_000_500.0 ~max_width:100 ~chart ()
      in
      let scene_for_category (scene : Pele.scene) =
        check bool "category graph uses Pele.Graph format" true
          (match scene.format with Pele.Graph -> true | Svg | Mermaid | Chart -> false);
        check bool "category graph JSON carries clusters & m-orphan" true
          (has_substring scene.source "\"clusters\""
          && has_substring scene.source "m-orphan");
        Ok (sample_png ~w:960 ~h:640)
      in
      (match render ~mode:Knowledge_store.Diagram_mode_auto scene_for_category with
      | Knowledge_store.Diagram_pele_png { format_label; _ } ->
          check string "category graph graphics format" "Pele Graph" format_label
      | Diagram_text _ -> fail "expected Pele Graph PNG for Category_graph");
      let no_pele _ = fail "forced text must not call Pele" in
      List.iter
        (fun mode ->
          match render ~mode no_pele with
          | Knowledge_store.Diagram_text { lines = _ :: _ as lines; _ } ->
              let body = String.concat "\n" lines in
              check bool "text contains focused m-orphan fact" true
                (has_substring body "m-orphan")
          | Knowledge_store.Diagram_text _ | Diagram_pele_png _ ->
              fail "expected non-empty text fallback for Category_graph")
        [ Knowledge_store.Diagram_mode_mermaid; Diagram_mode_tree ]
  | Some _ | None -> fail "expected Category_graph render command for orphan fact");
  (* Works even when activity is Observed.absent *)
  let unobserved =
    {
      m_facts_en with
      knowledge =
        Knowledge_store.set_keeper_memory_activity ~keeper:"alpha"
          Observed.absent m_facts_en.knowledge;
    }
  in
  let _, unobserved_cmds =
    Update.step ~now:now0 unobserved (Msg.Key_event (key_char "."))
  in
  (match find_render_cmd unobserved_cmds with
  | Some (Cmd.Render_memory_diagram { chart = Category_graph cg; _ }) ->
      check (option string) "absent activity still opens Category_graph on m-orphan"
        (Some "m-orphan") cg.focus_id
  | Some _ | None ->
      fail "expected Category_graph when activity is Observed.absent");
  (* Cycling [v] on Category_graph works cleanly (Auto -> Mermaid -> Tree) *)
  let m_orphan_v1, cmds_v1 =
    Update.step ~now:now0 m_orphan_open (Msg.Key_event (key_char "v"))
  in
  check bool "v cycles Category_graph to Mermaid" true
    (Knowledge_store.equal_memory_diagram_mode
       (Option.get m_orphan_v1.knowledge.memory_diagram).mode
       Knowledge_store.Diagram_mode_mermaid);
  check bool "v re-dispatches Render_memory_diagram for Category_graph" true
    (Option.is_some (find_render_cmd cmds_v1))

let test_multi_diagram_cycle_and_world_graph () =
  (* 1. [t] cycles open Keeper diagram across all multi-node views *)
  let m0 = model_in_keeper_memory_dive ~keeper:"alpha" in
  let m_card, _ = Update.step ~now:now0 m0 (Msg.Key_event (key_char ".")) in
  let expect_step label m expected_kind check_chart =
    let m_next, cmds = Update.step ~now:now0 m (Msg.Key_event (key_char "t")) in
    let d = Option.get m_next.knowledge.memory_diagram in
    check bool (label ^ ": kind matches") true
      (Knowledge_store.equal_memory_diagram_kind d.kind expected_kind);
    (match find_render_cmd cmds with
    | Some (Cmd.Render_memory_diagram { chart; _ }) ->
        check bool (label ^ ": chart variant matches") true (check_chart chart)
    | Some _ | None -> fail (label ^ ": expected Cmd.Render_memory_diagram"));
    m_next
  in
  let m_tree =
    expect_step "t #1 -> Formation Tree" m_card
      Knowledge_store.Diagram_formation_tree
      (function
        | Memory_lineage.Single_lineage _ -> true
        | Memory_lineage.(
            Category_graph _ | Merge_pipeline _ | Merge_metrics_chart _
            | World_graph _) ->
            false)
  in
  let m_cat =
    expect_step "t #2 -> Category Graph" m_tree
      Knowledge_store.Diagram_category_graph
      (function
        | Memory_lineage.Category_graph _ -> true
        | Memory_lineage.(
            Single_lineage _ | Merge_pipeline _ | Merge_metrics_chart _
            | World_graph _) ->
            false)
  in
  let m_merge =
    expect_step "t #3 -> Merge Pipeline" m_cat
      Knowledge_store.Diagram_merge_pipeline
      (function
        | Memory_lineage.Merge_pipeline mg -> List.length mg.events = 3
        | Memory_lineage.(
            Single_lineage _ | Category_graph _ | Merge_metrics_chart _
            | World_graph _) ->
            false)
  in
  let m_mcat =
    expect_step "t #4 -> Merge Metrics (Categories)" m_merge
      Knowledge_store.Diagram_merge_metrics
      (function
        | Memory_lineage.Merge_metrics_chart { kind = Chart_categories; _ } ->
            true
        | Memory_lineage.Merge_metrics_chart { kind = Chart_merge_velocity; _ }
        | Memory_lineage.(
            Single_lineage _ | Category_graph _ | Merge_pipeline _
            | World_graph _) ->
            false)
  in
  let m_mvel =
    expect_step "t #5 -> Merge Metrics (Velocity)" m_mcat
      Knowledge_store.Diagram_merge_metrics
      (function
        | Memory_lineage.Merge_metrics_chart { kind = Chart_merge_velocity; _ }
          ->
            true
        | Memory_lineage.Merge_metrics_chart { kind = Chart_categories; _ }
        | Memory_lineage.(
            Single_lineage _ | Category_graph _ | Merge_pipeline _
            | World_graph _) ->
            false)
  in
  let _m_wrap =
    expect_step "t #6 -> wraps to Pele Card" m_mvel
      Knowledge_store.Diagram_pele_card
      (function
        | Memory_lineage.Single_lineage _ -> true
        | Memory_lineage.(
            Category_graph _ | Merge_pipeline _ | Merge_metrics_chart _
            | World_graph _) ->
            false)
  in

  (* 2. Pele.Chart invoked for Merge_metrics_chart and Pele.Graph for Merge_pipeline *)
  let act = sample_activity ~keeper:"alpha" in
  let facts = sample_facts ~keeper:"alpha" in
  let probe =
    {
      Probe.palette = Some (sample_palette ());
      graphics = Some Probe.Graphics_supported;
      cell_pixels = Some (10, 20);
    }
  in
  let png = sample_png ~w:1024 ~h:512 in
  let mg =
    Option.get
      (Memory_diagram.merge_pipeline_of_activity ~keeper:"alpha" ~activity:act
         ~facts ())
  in
  let mc =
    Option.get
      (Memory_diagram.merge_metrics_of_keeper ~keeper:"alpha"
         ~kind:Memory_lineage.Chart_merge_velocity ~facts:(Some facts)
         ~activity:(Some act))
  in
  let seen_merge_fmt = ref None in
  let _ =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun sc ->
        seen_merge_fmt := Some sc.format;
        Ok png)
      ~probe ~term_program:None ~palette:None ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_merge_pipeline
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100
      ~chart:(Memory_lineage.Merge_pipeline mg) ()
  in
  check bool "Merge_pipeline invokes Pele.Graph" true
    (match !seen_merge_fmt with
    | Some Pele.Graph -> true
    | Some (Pele.Svg | Pele.Mermaid | Pele.Chart) | None -> false);
  let seen_chart_fmt = ref None in
  let _ =
    Cmd_executor.render_memory_diagram_payload
      ~run_pele:(fun sc ->
        seen_chart_fmt := Some sc.format;
        Ok png)
      ~probe ~term_program:None ~palette:None ~keeper:"alpha"
      ~kind:Knowledge_store.Diagram_merge_metrics
      ~mode:Knowledge_store.Diagram_mode_auto ~ko:false ~tz_offset_sec:0
      ~now_unix:1_700_000_500.0 ~max_width:100
      ~chart:(Memory_lineage.Merge_metrics_chart mc) ()
  in
  check bool "Merge_metrics_chart invokes Pele.Chart" true
    (match !seen_chart_fmt with
    | Some Pele.Chart -> true
    | Some (Pele.Svg | Pele.Mermaid | Pele.Graph) | None -> false);

  (* 3. World Memory scope (3 Knowledge > Memory, memory_diff_keeper = None) *)
  let wm : Wire_knowledge.world_memory =
    {
      ledger_state = Wire_knowledge.World_ledger_available;
      ledger_sha256 = Some "sha-world";
      claims_count = 2;
      facts_count = 2;
      conflicts_count = 1;
      excluded_count = 0;
      claims =
        [
          {
            claim_id = "wc-1";
            claim = "Canonical world policy";
            stage = "canonical";
            supporting_keepers = [ "alpha" ];
            support_count = 1;
            has_source_bound = false;
            category = Some "constraint";
            scope = Some "workspace";
          };
          {
            claim_id = "wc-2";
            claim = "Conflicting draft policy";
            stage = "working";
            supporting_keepers = [ "beta" ];
            support_count = 1;
            has_source_bound = false;
            category = Some "constraint";
            scope = Some "tui";
          };
        ];
      edges =
        [
          {
            from_fact_id = "wc-1";
            to_fact_id = "wc-2";
            kind = Wire_knowledge.World_edge_contradicts;
            reason = "scope mismatch";
          };
        ];
      active_conflicts = [];
      briefing =
        {
          status = Wire_knowledge.Briefing_current;
          text = Some "world summary";
          source_ids_count = 2;
          error = None;
          building_pass = None;
        };
      librarian_writers = Wire_knowledge.Writers_none_in_process;
      ordinary_absence_detail = None;
    }
  in
  let m_world =
    let m_init =
      Model.initial ~cols:140 ~rows:40 ~lang:Say.Lang_en
        ~wall_unix:1_700_000_500.0 ()
    in
    let knowledge =
      Knowledge_store.empty
      |> Knowledge_store.set_tab Nav.Knowledge_memory
      |> Knowledge_store.apply_world_memory ~observed_at:now0 wm
    in
    fst (Update_nav.switch_workspace { m_init with knowledge } Nav.Knowledge)
  in
  let m_w_open, w_cmds =
    Update.step ~now:now0 m_world (Msg.Key_event (key_char "."))
  in
  let d_world = Option.get (Memory_diagram.active_diagram m_w_open) in
  check bool "World '.' opens Diagram_world_graph" true
    (Knowledge_store.equal_memory_diagram_kind d_world.kind
       Knowledge_store.Diagram_world_graph);
  check bool "World scope active_diagram_body_rect is Some" true
    (Option.is_some (Memory_diagram.active_diagram_body_rect m_w_open));
  (match find_render_cmd w_cmds with
  | Some (Cmd.Render_memory_diagram { chart = World_graph wg; _ }) ->
      check int "World_graph carries both claims" 2 (List.length wg.claims);
      check int "World_graph carries conflict edge" 1 (List.length wg.edges)
  | Some _ | None -> fail "expected World_graph render command on World '.'");
  let m_w_tree, _ =
    Update.step ~now:now0 m_w_open (Msg.Key_event (key_char ~ctrl:true "o"))
  in
  check bool "World Ctrl+O switches to Tree mode" true
    (Knowledge_store.equal_memory_diagram_mode
       (Option.get m_w_tree.knowledge.memory_diagram).mode
       Knowledge_store.Diagram_mode_tree);
  check bool "World diagram never matches a Keeper scope" false
    (Knowledge_store.memory_diagram_matches_scope ~keeper_opt:(Some "alpha")
       d_world);
  let m_w_png, _ =
    Update.step ~now:now0 m_w_open
      (Msg.Memory_diagram_rendered
         {
           epoch = m_w_open.epoch;
           request_id = d_world.request_id;
           keeper = d_world.keeper;
           event_identity = d_world.event_identity;
           kind = Knowledge_store.Diagram_world_graph;
           mode = Knowledge_store.Diagram_mode_auto;
           result =
             Ok
               (Knowledge_store.Diagram_pele_png
                  {
                    png;
                    pixel_size = Some (1024, 512);
                    format_label = "Pele Graph";
                    fallback_lines = [ "world fallback" ];
                  });
         })
  in
  let s_world_gfx =
    App.step_memory_graphic ~active:None ~probe ~term_program:None
      ~in_tmux:false ~model:m_w_png ~full_repaint:false
  in
  check bool "World diagram PNG places Kitty graphic bytes" true
    (String.length s_world_gfx.post_present_bytes > 0);

  (* 4. World Memory text diagram relayouts cleanly on Msg.Resize (P2-1) *)
  let m_w_text, _ =
    Update.step ~now:now0 m_w_open
      (Msg.Memory_diagram_rendered
         {
           epoch = m_w_open.epoch;
           request_id = d_world.request_id;
           keeper = d_world.keeper;
           event_identity = d_world.event_identity;
           kind = Knowledge_store.Diagram_world_graph;
           mode = Knowledge_store.Diagram_mode_auto;
           result =
             Ok
               (Knowledge_store.Diagram_text
                  { lines = [ "wide-world-tree" ]; note = None });
         })
  in
  let m_w_resized, w_resize_cmds =
    Update.step ~now:now0 m_w_text (Msg.Resize { cols = 96; rows = 40 })
  in
  let d_w_resized = Option.get m_w_resized.knowledge.memory_diagram in
  check bool "World text diagram Resize increments request_id" true
    (d_w_resized.request_id > d_world.request_id);
  (match find_render_cmd w_resize_cmds with
  | Some (Cmd.Render_memory_diagram { max_width; request_id; _ }) ->
      check int "World Resize render carries new request_id"
        d_w_resized.request_id request_id;
      check bool "World Resize render narrows max_width (< 100)" true
        (max_width < 100)
  | Some _ | None ->
      fail "expected Cmd.Render_memory_diagram on World text diagram Resize");

  (* 5. [t] skips empty metrics views when only facts or only activity exist (P2-2) *)
  let m_facts_only =
    let knowledge =
      { m0.knowledge with keeper_memory_subview = Knowledge_store.Kmem_facts_tree }
      |> Knowledge_store.set_keeper_memory_activity ~keeper:"alpha" Observed.absent
    in
    { m0 with knowledge }
  in
  let m_fo_cat, _ =
    Update.step ~now:now0 m_facts_only (Msg.Key_event (key_char "."))
  in
  let m_fo_mcat =
    expect_step "facts-only t #1 -> Chart_categories" m_fo_cat
      Knowledge_store.Diagram_merge_metrics
      (function
        | Memory_lineage.Merge_metrics_chart { kind = Chart_categories; _ } ->
            true
        | Memory_lineage.Merge_metrics_chart { kind = Chart_merge_velocity; _ }
        | Memory_lineage.(
            Single_lineage _ | Category_graph _ | Merge_pipeline _
            | World_graph _) ->
            false)
  in
  let _m_fo_wrap =
    expect_step "facts-only t #2 -> wraps directly to Category_graph (skips velocity)"
      m_fo_mcat Knowledge_store.Diagram_category_graph
      (function
        | Memory_lineage.Category_graph _ -> true
        | Memory_lineage.(
            Single_lineage _ | Merge_pipeline _ | Merge_metrics_chart _
            | World_graph _) ->
            false)
  in
  let m_act_only =
    {
      m0 with
      knowledge =
        Knowledge_store.set_keeper_memory_facts ~keeper:"alpha" Observed.absent
          m0.knowledge;
    }
  in
  let m_ao_card, _ =
    Update.step ~now:now0 m_act_only (Msg.Key_event (key_char "."))
  in
  let m_ao_tree =
    expect_step "activity-only t #1 -> Formation Tree" m_ao_card
      Knowledge_store.Diagram_formation_tree
      (function
        | Memory_lineage.Single_lineage _ -> true
        | Memory_lineage.(
            Category_graph _ | Merge_pipeline _ | Merge_metrics_chart _
            | World_graph _) ->
            false)
  in
  let m_ao_merge =
    expect_step "activity-only t #2 -> Merge Pipeline" m_ao_tree
      Knowledge_store.Diagram_merge_pipeline
      (function
        | Memory_lineage.Merge_pipeline _ -> true
        | Memory_lineage.(
            Single_lineage _ | Category_graph _ | Merge_metrics_chart _
            | World_graph _) ->
            false)
  in
  let m_ao_vel =
    expect_step "activity-only t #3 -> Chart_merge_velocity (skips categories)"
      m_ao_merge Knowledge_store.Diagram_merge_metrics
      (function
        | Memory_lineage.Merge_metrics_chart { kind = Chart_merge_velocity; _ }
          ->
            true
        | Memory_lineage.Merge_metrics_chart { kind = Chart_categories; _ }
        | Memory_lineage.(
            Single_lineage _ | Category_graph _ | Merge_pipeline _
            | World_graph _) ->
            false)
  in
  let _m_ao_wrap =
    expect_step "activity-only t #4 -> wraps to Pele Card" m_ao_vel
      Knowledge_store.Diagram_pele_card
      (function
        | Memory_lineage.Single_lineage _ -> true
        | Memory_lineage.(
            Category_graph _ | Merge_pipeline _ | Merge_metrics_chart _
            | World_graph _) ->
            false)
  in
  ()

let test_pure_multi_node_adapters () =
  let facts : Wire_knowledge.keeper_memory_facts =
    {
      keeper = "alpha";
      ordinary =
        Wire_knowledge.Memory_store_present
          {
            revision = 7;
            snapshot_sha256 = "sha7";
            updated_at_unix = 1_700_000_700.0;
            facts =
              [
                {
                  Wire_knowledge.memory_id = "f-obs";
                  claim = "Observed constraint";
                  category = Wire_knowledge.Cat_constraint;
                  origin = Wire_knowledge.Origin_authored;
                  basis = Wire_knowledge.Basis_observed;
                  first_seen_unix = 1_700_000_100.0;
                  last_seen_unix = 1_700_000_200.0;
                  merged_from = [ "f-raw-a" ];
                  events =
                    {
                      retrieval = Wire_knowledge.Never_retrieved;
                      search_turns = [];
                      retracted_count = 0;
                      revised_from = [];
                    };
                };
                {
                  Wire_knowledge.memory_id = "f-drv";
                  claim = "Derived lesson";
                  category = Wire_knowledge.Cat_lesson;
                  origin = Wire_knowledge.Origin_authored;
                  basis =
                    Wire_knowledge.Basis_derived
                      [ { rule_id = "r-1"; premise_ids = [ "f-obs" ] } ];
                  first_seen_unix = 1_700_000_200.0;
                  last_seen_unix = 1_700_000_300.0;
                  merged_from = [];
                  events =
                    {
                      retrieval =
                        Wire_knowledge.Retrieved
                          {
                            count = 3;
                            distinct_days = 2;
                            last_at_unix = 1_700_000_300.0;
                          };
                      search_turns = [];
                      retracted_count = 0;
                      revised_from = [ "f-old" ];
                    };
                };
                {
                  Wire_knowledge.memory_id = "f-c2";
                  claim = "Second constraint";
                  category = Wire_knowledge.Cat_constraint;
                  origin = Wire_knowledge.Origin_injected;
                  basis = Wire_knowledge.Basis_observed;
                  first_seen_unix = 1_700_000_150.0;
                  last_seen_unix = 1_700_000_250.0;
                  merged_from = [];
                  events =
                    {
                      retrieval = Wire_knowledge.Never_retrieved;
                      search_turns = [];
                      retracted_count = 0;
                      revised_from = [];
                    };
                };
              ];
            support_invalidations =
              [
                {
                  memory_id = "f-inv";
                  claim = "Invalidated derived";
                  basis = Wire_knowledge.Basis_observed;
                  missing_premise_ids = [ "f-missing" ];
                };
              ];
          };
      source_bound = Wire_knowledge.Memory_store_absent;
      events_unreadable_lines = 0;
      search_history = None;
      events_read_error = None;
    }
  in
  let internals : Wire_knowledge.memory_os_internals =
    {
      keeper = "alpha";
      compaction =
        {
          present = false;
          epoch_count = 0;
          archived_turns_count = 0;
          anchor_bytes = 0;
          latest_epoch_id = None;
          covers_through_turn = None;
          archived_epochs_through = None;
          observations_count = None;
          read_error = None;
        };
      canonical_turns =
        {
          present = false;
          turn_count = 0;
          latest_turn_id = None;
          latest_runtime_kind = None;
          latest_runtime_id = None;
          compaction_watermark_seq = None;
          compaction_watermark_epoch = None;
          history_resets_count = 0;
          latest_reset_at_unix = None;
          read_error = None;
        };
      memory_digest =
        {
          present = false;
          revision = None;
          digest_sha256 = None;
          bytes = 0;
          fact_count = 0;
          derived_count = 0;
        };
      librarian_molt =
        {
          writer_kind = "idle";
          writer_state = Some "idle";
          pending_molt_kind = Some "molt";
          pending_molt_categories = [ "constraint" ];
          available_act_tokens = [];
        };
    }
  in
  (* Wrong keeper rejected *)
  check bool "category_graph_of_facts rejects mismatched keeper" true
    (Option.is_none
       (Memory_diagram.category_graph_of_facts ~keeper:"beta" ~facts ()));
  let cg =
    Option.get
      (Memory_diagram.category_graph_of_facts ~keeper:"alpha" ~facts ~internals
         ~focus_id:"f-drv" ())
  in
  check int "2 category clusters" 2 (List.length cg.clusters);
  check bool "constraint cluster marked pending_molt" true
    (List.exists
       (fun (c : Memory_lineage.category_cluster) ->
         String.equal c.category "constraint" && c.pending_molt)
       cg.clusters);
  check bool "derives, revises, merges, and invalidation edges extracted" true
    (List.length cg.edges >= 4);

  (* Category buckets sorted descending by total with observed/derived split *)
  let buckets =
    Memory_diagram.category_buckets_of_facts ~keeper:"alpha" ~facts ~internals ()
  in
  (match buckets with
  | [ b0; b1 ] ->
      check string "top bucket is constraint" "constraint" b0.category;
      check int "constraint observed=2" 2 b0.observed;
      check int "constraint derived=0" 0 b0.derived;
      check bool "constraint pending_molt=true" true b0.pending_molt;
      check string "second bucket is lesson" "lesson" b1.category;
      check int "lesson derived=1" 1 b1.derived;
      check bool "lesson pending_molt=false" false b1.pending_molt
  | [] | [ _ ] | _ :: _ :: _ :: _ -> fail "expected exactly 2 category buckets");

  (* Merge activity counts and velocity ticks spanning multi-week history *)
  let act : Wire_knowledge.keeper_memory_activity =
    {
      keeper = "alpha";
      limit = 50;
      journal_lines = 5;
      undecodable_lines = 0;
      events =
        [
          mk_ev ~id:"e1" ~rev:10 ~ts:1_700_000_100.0
            ~kind:Wire_knowledge.Activity_created ();
          mk_ev ~id:"e2" ~rev:11 ~ts:1_700_600_200.0
            ~kind:Wire_knowledge.Activity_absorbed ();
          mk_ev ~id:"e3" ~rev:11 ~ts:1_700_600_210.0
            ~kind:Wire_knowledge.Activity_revised ();
          mk_ev ~id:"e4" ~rev:12 ~ts:1_701_800_300.0
            ~kind:Wire_knowledge.Activity_retracted ();
          mk_ev ~id:"e-bad-ts" ~rev:99 ~ts:0.0
            ~kind:Wire_knowledge.Activity_removed ();
        ];
      notes = [];
    }
  in
  let counts = Memory_diagram.merge_counts_of_activity act in
  check int "created=1" 1 counts.created;
  check int "absorbed=1" 1 counts.absorbed;
  check int "revised=1" 1 counts.revised;
  check int "retracted=1" 1 counts.retracted;
  check int "removed=1" 1 counts.removed;
  let vel = Memory_diagram.merge_velocity_of_activity act in
  check int "3 valid-timestamp revisions in velocity ticks" 3
    (List.length vel.ticks);
  (match vel.window with
  | Memory_flow.Window_revs { from_rev; to_rev } ->
      check int "velocity window from_rev=10" 10 from_rev;
      check int "velocity window to_rev=12" 12 to_rev
  | Memory_flow.Window_24h | Memory_flow.Window_7d | Memory_flow.Window_30d ->
      fail "expected merge_velocity_of_activity to derive Window_revs from ticks");
  let r11 =
    List.find (fun (t : Memory_flow.merge_tick) -> Int.equal t.rev 11) vel.ticks
  in
  check int "rev 11 consolidated=2" 2 r11.consolidated;
  check int "rev 11 removed_or_invalidated=0" 0 r11.removed_or_invalidated;
  let r12 =
    List.find (fun (t : Memory_flow.merge_tick) -> Int.equal t.rev 12) vel.ticks
  in
  check int "rev 12 removed_or_invalidated=1" 1 r12.removed_or_invalidated;

  (* Merge velocity chart build, Dual_mirror_chart eligibility & exact consumed rows *)
  let built_vel =
    Memory_flow.build_merge_velocity ~now_unix:1_795_000_000.0 vel
  in
  check int "built velocity observed_count matches valid ticks" 3
    built_vel.observed_count;
  check (option string) "merge velocity omits unrelated [M] hotkey_hint" None
    built_vel.spec.hotkey_hint;
  (match built_vel.spec.kind with
  | Chart.Spec.Dual_inverted { window; _ } ->
      check string "Dual_inverted window label matches observed revisions"
        "r10..r12"
        (Chart.Time_window.label window);
      let s_lbl, m_lbl, e_lbl = Chart.Time_window.ticks window in
      check (triple string string string)
        "Dual_inverted x-axis ticks match observed revisions"
        ("r10", "r11", "r12") (s_lbl, m_lbl, e_lbl)
  | Chart.Spec.Time_series _ | Chart.Spec.Ratio_gauge _
  | Chart.Spec.Stacked_bar _ ->
      fail "expected Dual_inverted chart spec for merge velocity");
  check int "narrow width (< 36) skips velocity chart" 0
    (Memory_flow.merge_velocity_height_for ~avail_w:35 ~avail_h:20);
  check int "short height (< 14) skips velocity chart" 0
    (Memory_flow.merge_velocity_height_for ~avail_w:36 ~avail_h:13);
  check int "36x14 reserves 6 rows (minimum Dual_mirror_chart)" 6
    (Memory_flow.merge_velocity_height_for ~avail_w:36 ~avail_h:14);
  check int "80x15 reserves 7 rows (Dual_mirror_chart with zero hairline)" 7
    (Memory_flow.merge_velocity_height_for ~avail_w:80 ~avail_h:15);
  let caps = Presenter.default_capabilities in
  List.iter
    (fun (w, h) ->
      match Chart.Render_mode.resolve ~avail_w:w ~avail_h:h ~caps built_vel.spec with
      | Chart.Render_mode.Dual_mirror_chart _ -> ()
      | Chart.Render_mode.Inline_sparkline _
      | Chart.Render_mode.Numeric_delta_pill
      | Chart.Render_mode.Full_area_chart _
      | Chart.Render_mode.Half_block_gauge _ ->
          fail
            (Printf.sprintf
               "expected Dual_mirror_chart at %dx%d for merge velocity" w h))
    [ (36, 6); (80, 7) ];
  let grid6 = Cell_grid.create ~cols:80 ~rows:10 in
  let used6 =
    Memory_flow.draw_merge_velocity grid6
      ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:6)
      ~theme:Theme.default ~caps ~lang:Say.Lang_en ~now_unix:1_795_000_000.0 vel
  in
  check int "draw_merge_velocity at 80x6 consumes 6 rows" 6 used6;
  let grid7 = Cell_grid.create ~cols:80 ~rows:10 in
  let used7 =
    Memory_flow.draw_merge_velocity grid7
      ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:7)
      ~theme:Theme.default ~caps ~lang:Say.Lang_en ~now_unix:1_795_000_000.0 vel
  in
  check int "draw_merge_velocity at 80x7 consumes 7 rows" 7 used7;
  let grid_narrow = Cell_grid.create ~cols:40 ~rows:10 in
  let used_spark =
    Memory_flow.draw_merge_velocity grid_narrow
      ~rect:(Rect.make ~x:0 ~y:0 ~w:32 ~h:5)
      ~theme:Theme.default ~caps ~lang:Say.Lang_en ~now_unix:1_795_000_000.0 vel
  in
  check int "direct draw_merge_velocity at 32x5 reports exact 2 sparkline rows" 2
    used_spark;
  let used_empty =
    Memory_flow.draw_merge_velocity grid_narrow
      ~rect:(Rect.make ~x:0 ~y:0 ~w:0 ~h:0)
      ~theme:Theme.default ~caps ~lang:Say.Lang_en ~now_unix:1_795_000_000.0 vel
  in
  check int "empty rect consumes 0 rows" 0 used_empty;

  (* World graph preserves legacy & unknown stages without coercing to World_working *)
  let wm : Wire_knowledge.world_memory =
    {
      ledger_state = Wire_knowledge.World_ledger_available;
      ledger_sha256 = None;
      claims_count = 2;
      facts_count = 2;
      conflicts_count = 0;
      excluded_count = 0;
      claims =
        [
          {
            claim_id = "c-cryst";
            claim = "Legacy crystallized claim";
            stage = "crystallized";
            supporting_keepers = [ "alpha" ];
            support_count = 1;
            has_source_bound = false;
            category = None;
            scope = None;
          };
          {
            claim_id = "c-custom";
            claim = "Future stage claim";
            stage = "experimental_v9";
            supporting_keepers = [ "beta" ];
            support_count = 1;
            has_source_bound = false;
            category = Some "lesson";
            scope = Some "workspace";
          };
        ];
      edges = [];
      active_conflicts = [];
      briefing =
        {
          status = Wire_knowledge.Briefing_missing;
          text = None;
          source_ids_count = 0;
          error = None;
          building_pass = None;
        };
      librarian_writers = Wire_knowledge.Writers_none_in_process;
      ordinary_absence_detail = None;
    }
  in
  let wg = Option.get (Memory_diagram.world_graph_of_world_memory wm) in
  let find_stage id =
    (List.find (fun (c : Memory_lineage.world_claim_node) -> String.equal c.claim_id id) wg.claims).stage
  in
  check bool "crystallized stage preserved" true
    (Memory_lineage.equal_world_claim_stage (find_stage "c-cryst")
       Memory_lineage.World_crystallized);
  check bool "unknown stage preserved as World_stage_unknown" true
    (Memory_lineage.equal_world_claim_stage (find_stage "c-custom")
       (Memory_lineage.World_stage_unknown "experimental_v9"))

let test_dot_without_selected_event_opens_nothing () =
  (* Facts are stored but the journal holds no event to select. [.] then
     opens nothing and asks for nothing, instead of drawing the first
     stored fact. *)
  let no_events =
    obs { (sample_activity ~keeper:"alpha") with events = []; journal_lines = 0 }
  in
  let press_dot label m =
    let m_next, cmds = Update.step ~now:now0 m (Msg.Key_event (key_char ".")) in
    check bool (label ^ ": '.' opens no diagram") true
      (Option.is_none m_next.knowledge.memory_diagram);
    check bool (label ^ ": '.' sends no renderer or fetch command") true
      (Option.is_none (find_render_cmd cmds)
      && List.for_all
           (function Cmd.Http_get _ -> false | _ -> true)
           (Cmd.flatten cmds))
  in
  (* Keeper dive: Health and Journal carry no selection of their own. *)
  let m_dive = model_in_keeper_memory_dive ~keeper:"alpha" in
  let m_dive =
    {
      m_dive with
      knowledge =
        Knowledge_store.set_keeper_memory_activity ~keeper:"alpha" no_events
          m_dive.knowledge;
    }
  in
  List.iter
    (fun (label, subview) ->
      press_dot label
        {
          m_dive with
          knowledge = { m_dive.knowledge with keeper_memory_subview = subview };
        })
    [
      ("Kmem_health", Knowledge_store.Kmem_health);
      ("Kmem_journal", Knowledge_store.Kmem_journal);
    ];
  (* Diff/Flow in evolution mode has no event row to stand on. *)
  press_dot "View_evolution"
    {
      m_dive with
      knowledge =
        Knowledge_store.set_memory_view_mode Knowledge_store.View_evolution
          {
            m_dive.knowledge with
            keeper_memory_subview = Knowledge_store.Kmem_diff_flow;
          };
    };
  (* 3 Knowledge > Memory: Health & Ledger and Context. *)
  let m_init =
    Model.initial ~cols:140 ~rows:40 ~lang:Say.Lang_ko
      ~wall_unix:1_700_000_500.0 ()
  in
  let knowledge =
    Knowledge_store.empty
    |> Knowledge_store.set_tab Nav.Knowledge_memory
    |> Knowledge_store.set_memory_diff_keeper (Some "alpha")
    |> Knowledge_store.set_keeper_memory_activity ~keeper:"alpha" no_events
    |> Knowledge_store.set_keeper_memory_facts ~keeper:"alpha"
         (obs (sample_facts ~keeper:"alpha"))
  in
  let m_knowledge, _ =
    Update_nav.switch_workspace { m_init with knowledge } Nav.Knowledge
  in
  List.iter
    (fun (label, subview) ->
      press_dot label
        {
          m_knowledge with
          knowledge = { m_knowledge.knowledge with memory_subview = subview };
        })
    [
      ("Mem_health_ledger", Knowledge_store.Mem_health_ledger);
      ("Mem_context", Knowledge_store.Mem_context);
    ];
  (* With a selected journal event the same subview opens that event. *)
  let m_health = model_in_keeper_memory_dive ~keeper:"alpha" in
  let m_health =
    {
      m_health with
      knowledge =
        {
          m_health.knowledge with
          keeper_memory_subview = Knowledge_store.Kmem_health;
        };
    }
  in
  let m_opened, _ =
    Update.step ~now:now0 m_health (Msg.Key_event (key_char "."))
  in
  check bool "Kmem_health with a selected event opens that event" true
    (match m_opened.knowledge.memory_diagram with
     | Some { source = Knowledge_store.Diagram_source_event "ev-1"; _ } -> true
     | Some _ | None -> false)

(* The picture of a diagram is drawn over the tab's body, whatever the cells
   under it hold, so the personal-Memory view and a diagram never coexist. *)
let test_personal_memory_and_a_diagram_never_coexist () =
  let m =
    { (model_in_keeper_memory_dive ~keeper:"alpha") with
      auth_session = Rbac.admin_session
    }
  in
  let press m c = Update.step ~now:now0 m (Msg.Key_event (key_char c)) in
  let personal (m : Model.t) =
    Option.is_some (Personal_memory_store.view m.personal_memory)
  in
  let drawn (m : Model.t) = Option.is_some (Memory_diagram.active_diagram m) in
  let m, _ = press m "." in
  check bool "a diagram is open" true (drawn m);
  let m, cmds = press m "E" in
  check bool "E opens the personal view" true (personal m);
  check bool "and closes the diagram" true
    (Option.is_none m.knowledge.memory_diagram);
  check bool "and cancels its render" true (has_cancel_diagram_cmd cmds);
  let m, _ = press m "." in
  check bool "a diagram opens again" true (drawn m);
  check bool "and drops the personal view" false (personal m)

let test_progress_belongs_to_the_open_render () =
  let model = model_in_keeper_memory_dive ~keeper:"alpha" in
  let opened_at = Clock.Mono.after_s now0 10.0 in
  let model, _ = Update.step ~now:opened_at model (Msg.Key_event (key_char ".")) in
  let diagram = Option.get model.knowledge.memory_diagram in
  let observed_at = Clock.Mono.after_s opened_at 12.0 in
  let progress model ~epoch ~request_id phase =
    Update.step ~now:observed_at model
      (Msg.Memory_diagram_progressed { epoch; request_id; phase })
    |> fst
  in
  let remains_in model expected =
    match (Option.get model.Model.knowledge.memory_diagram).render with
    | Knowledge_store.Diagram_rendering { phase; started_at } ->
        phase = expected && Clock.Mono.equal opened_at started_at
    | Knowledge_store.(Diagram_rendered _ | Diagram_render_failed _) -> false
  in
  let epoch = model.epoch and request_id = diagram.request_id in
  let model = progress model ~epoch:(Epoch.next epoch) ~request_id Loading_fonts in
  let model = progress model ~epoch ~request_id:(request_id - 1) Loading_fonts in
  check bool "stale reports leave the original phase and start time" true
    (remains_in model Preparing_diagram);
  let model = progress model ~epoch ~request_id Loading_fonts in
  check bool "confirmed work advances the current render" true
    (remains_in model Loading_fonts);
  let model = progress model ~epoch ~request_id Preparing_image in
  check bool "a late earlier phase cannot replace the latest phase" true
    (remains_in model Loading_fonts);
  let model, _ =
    Update.step ~now:observed_at model
      (Msg.Memory_diagram_rendered
         { epoch; request_id; keeper = diagram.keeper; event_identity = diagram.event_identity;
           kind = diagram.kind; mode = diagram.mode;
           result = Ok (Knowledge_store.Diagram_text { lines = []; note = None }) })
  in
  let model = progress model ~epoch ~request_id Rasterizing in
  check bool "a late phase cannot reopen a completed render" true
    (Option.is_some
       (Knowledge_store.memory_diagram_rendered (Option.get model.knowledge.memory_diagram)))

let () =
  run "masc_tui_v2_memory_diagram_wiring"
    [
      ( "memory_diagram_wiring",
        [
          test_case "Wire_knowledge -> Memory_lineage adapter & fallbacks" `Quick
            test_wire_to_lineage_adapter;
          test_case "PNG IHDR parser validation" `Quick test_png_ihdr_parser;
          test_case
            "Store/Update keybindings, request_id gating, scope safety & scroll bounds"
            `Quick test_store_diagram_keybindings_and_scope_safety;
          test_case "Cmd_executor Auto/Mermaid/Tree & Pele fallback decisions"
            `Quick test_cmd_executor_render_decisions;
          test_case "progress advances only the open render and stops at completion"
            `Quick test_progress_belongs_to_the_open_render;
          test_case
            "Kitty/iTerm2 graphics bounds, composer popup clear & lifecycle"
            `Quick test_graphics_overlay_lifecycle;
          test_case "TERM=dumb masks TERM_PROGRAM=iTerm.app everywhere" `Quick
            test_term_dumb_masks_term_program;
          test_case
            "Compact 4 Keepers, hidden tab non-hijack, 3->Memory Enter no-op, [r] retry & Resize relayout"
            `Quick test_visibility_enter_refresh_and_resize;
          test_case
            "All keeper-scoped subviews & orphan ordinary fact multi-node Category_graph"
            `Quick test_all_subviews_and_orphan_fact_category_graph;
          test_case
            "Multi-diagram [t] cycle, Pele.Graph/Chart dispatch & World Memory graph"
            `Quick test_multi_diagram_cycle_and_world_graph;
          test_case
            "Pure multi-node category, merge velocity & world stage adapters"
            `Quick test_pure_multi_node_adapters;
          test_case
            "'.' without a selected journal event opens no diagram"
            `Quick test_dot_without_selected_event_opens_nothing;
          test_case "Pele cooperative cancellation kills sleeping helper promptly"
            `Quick test_pele_cooperative_cancellation;
          test_case "personal Memory and a diagram never coexist" `Quick
            test_personal_memory_and_a_diagram_never_coexist;
        ] );
    ]
