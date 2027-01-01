open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture
module Diff_fixture = Tui_memory_diff_fixture

let test_memory_explorer_store_fetches_reading_and_sse () =
  let t0 = Clock.Mono.of_ns 5_000_000_000L in
  let get_paths cmds =
    List.filter_map
      (function
        | Cmd.Http_get { req; _ } -> Some (Cmd.get_request_path req)
        | Cmd.Http_post _
        | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
        | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _
        | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models
        | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _
        | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _
        | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback
        | Cmd.Open_memory_postcard _
        | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Quit _ ->
            None)
      cmds
  in
  let has_path p paths = List.exists (String.equal p) paths in
  let diff_path keeper =
    Cmd.get_request_path
      (Cmd.Get_memory_diff { keeper; window = Knowledge_state.Window_24h })
  in
  (* 1. Fix 3 -> 기억 dead set_memory_diff_keeper bug: selecting writer in pane 0 scopes + fetches all 5 endpoints *)
  let wm : Wire_world_memory.world_memory =
    {
      ledger_state = Wire_world_memory.World_ledger_available;
      claims = [];
      edges = [];
      conflicts = [];
      briefing =
        {
          status = Wire_world_memory.Briefing_current;
          text = Some "world ok";
          source_ids_count = 1;
        };
      librarian_writers =
        Wire_world_memory.Writers_running
          {
            error_count = 0;
            warn_count = 0;
            keepers =
              [
                {
                  keeper = "alpha";
                  state = Wire_world_memory.Writer_idle;
                  available_act_tokens = [];
                  snapshot_file = None;
                };
                {
                  keeper = "beta";
                  state = Wire_world_memory.Writer_open;
                  available_act_tokens = [ "resume" ];
                  snapshot_file = None;
                };
              ];
          };
    }
  in
  let m0 =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge; pane_index = 0 };
      knowledge =
        base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.apply_world_memory ~observed_at:t0 wm;
    }
  in
  Alcotest.(check (option string)) "initial scope is World (None)" None
    m0.knowledge.memory_diff_keeper;
  (* Move Down from World Memory (idx 0) -> writer alpha (idx 1) *)
  let m1, cmds1 = Update.step ~now:t0 m0 (Msg.Key_event (char_key "j")) in
  Alcotest.(check (option string)) "Down onto alpha sets memory_diff_keeper"
    (Some "alpha") m1.knowledge.memory_diff_keeper;
  let paths1 = get_paths cmds1 in
  Alcotest.(check bool) "fetches alpha memory-facts" true
    (has_path "/api/v1/keepers/alpha/memory-facts" paths1);
  Alcotest.(check bool) "fetches alpha memory activity via GraphQL" true
    (has_path (Wire_keeper_memory.keeper_memory_activity_path ~keeper:"alpha" ()) paths1);
  Alcotest.(check bool) "fetches alpha memory-diff" true
    (has_path (diff_path (Some "alpha")) paths1);
  Alcotest.(check bool) "fetches alpha memory-os-internals" true
    (has_path "/api/v1/keepers/alpha/memory-os-internals" paths1);
  Alcotest.(check bool) "fetches the fleet's memory health" true
    (has_path (Wire_keeper_memory_health.keeper_memory_health_path ()) paths1);
  let press key m = Update.step ~now:t0 m (Msg.Key_event (char_key key)) in
  let recoveries cmds =
    List.filter_map
      (function
        | Cmd.Http_post { req = Cmd.Post_memory_act { keeper; act; _ }; _ } -> Some (keeper, act)
        | _ -> None)
      cmds
  in
  let no_resume m =
    let next, sent = press "a" m in
    Alcotest.(check bool) "no recovery was submitted" true (recoveries sent = []);
    next
  in
  let blank (m : Model.t) =
    Alcotest.(check bool) "the person must name a Keeper" true
      (match m.inline_modal with
       | Some md ->
           List.exists (fun (f : Model.modal_form_field) -> f.key = "memory_keeper" && f.value = "") md.fields
       | None -> false)
  in
  let named =
    let fleet =
      { m0.fleet with
        selected_keeper = Some "beta";
        keepers = Observed.known ~observed_at:t0 [ sample_keeper "beta" ];
        keeper_dive_tab = Nav.Keeper_memory }
    in
    { m0 with fleet }
  in
  blank (no_resume named);
  let details =
    { named with nav = { named.nav with workspace = Nav.Keepers; pane_index = 1 } }
  in
  let _, from_details = press "a" details in
  Alcotest.(check bool) "the Keeper memory pane uses its own selection" true
    (recoveries from_details = [ ("beta", Wire_world_memory.Act_resume) ]);
  let gone = { details.fleet with selected_keeper = Some "gone" } in
  blank (no_resume { details with fleet = gone });
  let no_selection = { named with fleet = { named.fleet with selected_keeper = None } } in
  let toggled, _ = press "m" no_selection in
  Alcotest.(check (option string)) "toggle never picks the first Keeper" None
    toggled.knowledge.memory_diff_keeper;
  blank (no_resume m0);
  blank (fst (press "A" m0));
  Alcotest.(check (option (list string))) "alpha has no recovery, even though beta does"
    (Some []) (Memory_recovery.actions ~keeper:"alpha" m1.knowledge);
  ignore (no_resume m1);
  let beta, _ = press "j" m1 in
  let _, sent = press "a" beta in
  Alcotest.(check bool) "resume only the selected writer" true
    (recoveries sent = [ ("beta", Wire_world_memory.Act_resume) ]);
  let duplicated =
    match wm.librarian_writers with
    | Writers_running ({ keepers = [ first; second ]; _ } as writers) ->
        { wm with librarian_writers = Writers_running { writers with keepers = [ first; second; second ] } }
    | Writers_running _ | Writers_none_in_process -> Alcotest.fail "expected two writers"
  in
  let duplicate_rows = { beta.knowledge with world_memory = Observed.known ~observed_at:t0 duplicated } in
  ignore (no_resume { beta with knowledge = duplicate_rows });
  let filtered = { beta.knowledge with filter_query = "alpha" } in
  blank (no_resume { beta with knowledge = filtered });
  let stale = { beta.knowledge with world_memory = Observed.invalidate beta.knowledge.world_memory } in
  ignore (no_resume { beta with knowledge = stale });
  let without_matching_report writer_status =
    let diff = Diff_fixture.keeper_diff ~writer_status [] in
    let knowledge = Knowledge_memory_store.set_memory_diff ~keeper:(Some "beta")
        ~window:beta.knowledge.memory_diff_window (Observed.known ~observed_at:t0 diff) beta.knowledge in
    ignore (no_resume { beta with knowledge })
  in
  without_matching_report Wire_memory_diff.Keeper_writer_none;
  without_matching_report
    (Keeper_writer_active { keeper = "alpha"; state = Writer_stopped "offline";
                            available_act_tokens = [ "resume" ]; snapshot_file = None });
  (* Move Up back to World Memory (idx 0) resets memory_diff_keeper to None *)
  let m_world, cmds_w = Update.step ~now:t0 m1 (Msg.Key_event (char_key "k")) in
  Alcotest.(check (option string)) "Up back to idx 0 restores World scope" None
    m_world.knowledge.memory_diff_keeper;
  Alcotest.(check bool) "fetches world memory diff" true
    (has_path (diff_path None) (get_paths cmds_w));
  (* Move Down onto alpha and press Enter -> scopes + focuses pane 1 *)
  let m_enter_pane, _ =
    Update.step ~now:t0 m1
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Enter; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check int) "Enter on writer row focuses pane 1" 1
    m_enter_pane.nav.pane_index;
  Alcotest.(check (option string)) "Enter keeps alpha scope" (Some "alpha")
    m_enter_pane.knowledge.memory_diff_keeper;

  (* 2. Populate activity + facts + health; verify PR 2 selected_activity_event hook, modes, sort, and reading *)
  let ev1 : Wire_keeper_memory.memory_activity_event =
    {
      identity = "ev-1";
      recorded_at_unix = 1795252001.0;
      revision = 4;
      kind = Wire_keeper_memory.Activity_created;
      before = [];
      after = [ { memory_id = "m-1"; claim = Some "First claim" } ];
      reason = None;
    }
  in
  let ev2 : Wire_keeper_memory.memory_activity_event =
    {
      identity = "ev-2";
      recorded_at_unix = 1795252002.0;
      revision = 5;
      kind = Wire_keeper_memory.Activity_revised;
      before = [ { memory_id = "m-1"; claim = Some "First claim" } ];
      after = [ { memory_id = "m-2"; claim = Some "Revised claim" } ];
      reason = Some "Updated after test";
    }
  in
  let act_data : Wire_keeper_memory.keeper_memory_activity =
    {
      keeper = "alpha";
      limit = 50;
      journal_lines = 2;
      undecodable_lines = 0;
      events = [ ev1; ev2 ];
      notes = [];
    }
  in
  let f_recent_low : Wire_keeper_memory.keeper_ordinary_fact =
    {
      memory_id = "f-rec";
      claim = "Recent but unretrieved";
      category = Wire_keeper_memory.Cat_fact;
      origin = Wire_keeper_memory.Origin_authored;
      basis = Wire_keeper_memory.Basis_observed;
      first_seen_unix = 1795251000.0;
      last_seen_unix = 1795252000.0;
      merged_from = [];
      events = { retrieval = Wire_keeper_memory.Never_retrieved; search_turns = []; retracted_count = 0; revised_from = [] };
    }
  in
  let f_older_hot : Wire_keeper_memory.keeper_ordinary_fact =
    {
      memory_id = "f-hot";
      claim = "Older but retrieved 9x";
      category = Wire_keeper_memory.Cat_lesson;
      origin = Wire_keeper_memory.Origin_authored;
      basis = Wire_keeper_memory.Basis_observed;
      first_seen_unix = 1795200000.0;
      last_seen_unix = 1795210000.0;
      merged_from = [];
      events =
        {
          retrieval =
            Wire_keeper_memory.Retrieved
              { count = 9; distinct_days = 4; last_at_unix = 1795251900.0 };
          search_turns = [];
          retracted_count = 0;
          revised_from = [ "f-old" ];
        };
    }
  in
  let facts_data : Wire_keeper_memory.keeper_memory_facts =
    {
      keeper = "alpha";
      ordinary =
        Wire_keeper_memory.Memory_store_present
          {
            revision = 5;
            snapshot_sha256 = "sha5";
            updated_at_unix = 1795252000.0;
            facts = [ f_recent_low; f_older_hot ];
            support_invalidations = [];
          };
      source_bound = Wire_keeper_memory.Memory_store_absent;
      events_unreadable_lines = 0;
      search_history = None;
      events_read_error = None;
    }
  in
  let m_loaded, _ =
    Update.step ~now:t0 m_enter_pane
      (Msg.Http_reply
         {
           epoch = m_enter_pane.epoch;
           reply =
             Msg.Reply_keeper_memory_activity
               { keeper = "alpha"; result = Ok act_data };
         })
  in
  let m_loaded, _ =
    Update.step ~now:t0 m_loaded
      (Msg.Http_reply
         {
           epoch = m_loaded.epoch;
           reply =
             Msg.Reply_keeper_memory_facts
               { keeper = "alpha"; result = Ok facts_data };
         })
  in
  let capture n ids : Wire_prompt_capture.prompt_index_entry =
    { pie_turn_ref = "trace#" ^ string_of_int n; pie_trace_id = "trace";
      pie_absolute_turn = n; pie_captured_at_unix = Float.of_int n;
      pie_capture_id = None;
      pie_total_block_bytes = 0; pie_assembled_bytes = 0; pie_has_assembled = false;
      pie_system_prompt_bytes = 0; pie_has_system_prompt = false;
      pie_ordinary_memory_ids = ids; pie_blocks = [] } in
  let entries = List.init 11 (fun i -> capture (11 - i) (if i = 0 then Some ["f-hot"] else None)) in
  let index : Wire_prompt_capture.prompt_capture_index =
    {pci_keeper = "alpha"; pci_skipped_rows = 0; pci_entries = entries} in
  let searched trace turn count : Wire_keeper_memory.memory_search_turn =
    {search_turn_ref = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:turn;
     search_recorded_at = Float.of_int turn; search_count = count} in
  let fact = { f_older_hot with events = { f_older_hot.events with search_turns =
    [searched "other" 11 8; searched "trace" 6 2; searched "trace" 1 1] } } in
  let scoped = {facts_data with search_history = Some Search_available; ordinary =
    (match facts_data.ordinary with
     | Wire_keeper_memory.Memory_store_present s -> Memory_store_present {s with facts = [f_recent_low; fact]}
     | _ -> Alcotest.fail "missing ordinary test store")} in
  let accepted model reply = fst (Update.step ~now:t0 model
    (Msg.Http_reply { epoch = model.epoch; reply })) in
  let m_scene = accepted m_loaded (Msg.Reply_keeper_memory_facts {keeper = "alpha"; result = Ok scoped}) in
  let enter model = Update.step ~now:t0 model
    (Msg.Key_event { Keymap.Input.key = Keymap.Input.Enter; mods = Keymap.Input.no_mods }) in
  (* A fact can be opened before the capture index has arrived. The index
     then changes the list order while the detail retains its own identity. *)
  let early, _ = enter m_scene in
  let index_for_both = {index with pci_entries =
    List.map (fun (e : Wire_prompt_capture.prompt_index_entry) -> if e.pie_absolute_turn = 8
      then {e with pie_ordinary_memory_ids = Some ["f-rec"]} else e) index.pci_entries} in
  let captures (model : Model.t) keeper idx =
    let module S = Keeper_context_store in
    let ks = S.get_keeper ~keeper model.keeper_context in
    let generation = S.next_prompt_generation ks Prompt_index in
    let req = Cmd.Get_keeper_prompt_captures {keeper; limit = 100; generation} in
    let read = Cmd.read_of_get ~epoch:model.epoch ~now:t0 req in
    let keeper_context = S.reserve_prompt_read ~keeper ~generation ~read Prompt_index
        model.keeper_context in
    Update.step ~now:t0 {model with keeper_context}
      (Msg.Http_reply {epoch = model.epoch; reply =
          Msg.Reply_keeper_prompt_captures {keeper; generation; result = Ok idx}}) in
  let wrong, wrong_cmds = captures early "beta" {index_for_both with pci_keeper = "beta"} in
  Alcotest.(check bool) "another keeper's captures never start a transcript" false
    (has_path (Wire_turn_records.keeper_turn_transcript_path ~keeper:"alpha" ~turn_ref:"trace#8") (get_paths wrong_cmds));
  let late_data, late_cmds = captures wrong "alpha" index_for_both in
  Alcotest.(check bool) "late captures request the opened fact's original turn" true
    (has_path (Wire_turn_records.keeper_turn_transcript_path ~keeper:"alpha" ~turn_ref:"trace#8") (get_paths late_cmds));
  let diagram, _ = Update.step ~now:t0 late_data (Msg.Key_event (char_key ".")) in
  Alcotest.(check bool) "relationship dive stays on the open fact after the list reorders" true
    (match diagram.knowledge.memory_diagram with
     | Some {source = Knowledge_state.Diagram_source_category_graph (Some "f-rec"); _} -> true | _ -> false);
  let m_scene, _ = captures m_scene "alpha" index in
  let kept, _ = enter m_scene in
  Alcotest.(check bool) "Enter opens the same highlighted fact after a later capture promotes another fact" true
    (match kept.knowledge.memory_reading with
     | Some (Knowledge_state.Reading_ordinary_fact {fact; _}) -> String.equal fact.memory_id "f-rec"
     | _ -> false);
  let remaining = {scoped with ordinary =
    (match scoped.ordinary with
     | Wire_keeper_memory.Memory_store_present store -> Memory_store_present {store with facts = [fact]}
     | _ -> Alcotest.fail "missing ordinary store")} in
  let removed = accepted m_scene (Msg.Reply_keeper_memory_facts {keeper = "alpha"; result = Ok remaining}) in
  let fallback, _ = enter removed in
  Alcotest.(check bool) "when the highlighted fact is removed Enter opens the nearest surviving row" true
    (match fallback.knowledge.memory_reading with
     | Some (Knowledge_state.Reading_ordinary_fact {fact; _}) -> String.equal fact.memory_id "f-hot"
     | _ -> false);
  (* The promoted fact is now the preceding row. *)
  let m_scene, _ = Update.step ~now:t0 m_scene (Msg.Key_event (char_key "k")) in
  let opened, requests = Update.step ~now:t0 m_scene
    (Msg.Key_event { Keymap.Input.key = Keymap.Input.Enter; mods = Keymap.Input.no_mods }) in
  let turns model = match model.Model.knowledge.memory_reading with
    | Some (Knowledge_state.Reading_ordinary_fact {turns; _}) ->
        List.map (fun (turn : Memory_turns.t) -> turn.turn_ref, turn.included, turn.searches) turns
    | _ -> Alcotest.fail "expected ordinary fact reading" in
  Alcotest.(check (list (triple string bool int))) "same turn number in another trace never joins"
    ["trace#11", true, 0; "trace#6", false, 2] (turns opened);
  Alcotest.(check bool) "opens exact most recent turn"
    true (has_path (Wire_turn_records.keeper_turn_transcript_path ~keeper:"alpha" ~turn_ref:"trace#11") (get_paths requests));
  let later, requests = Update.step ~now:t0 opened (Msg.Key_event (char_key "t")) in
  Alcotest.(check bool) "cycling requests the search turn"
    true (has_path (Wire_turn_records.keeper_turn_transcript_path ~keeper:"alpha" ~turn_ref:"trace#6") (get_paths requests));
  let retained, repeats = captures later "alpha" index_for_both in
  Alcotest.(check bool) "a refreshed list preserves the selected full turn reference" true
    (match Option.bind retained.knowledge.memory_reading Knowledge_memory_reading.reading_turn with
     | Some ("alpha", turn) -> String.equal turn.turn_ref "trace#6" | _ -> false);
  Alcotest.(check bool) "preserving a selected turn avoids a duplicate transcript request" false
    (has_path (Wire_turn_records.keeper_turn_transcript_path ~keeper:"alpha" ~turn_ref:"trace#6") (get_paths repeats));
  let reply ref_ : Wire_turn_records.turn_transcript =
    {keeper = "alpha"; turn_ref = ref_; found = true; user = [];
     assistant = [{role = "assistant"; ts_unix = 1.; content = "original answer"}]} in
  let receive model turn_ref =
    accepted model (Msg.Reply_keeper_turn_transcript {keeper = "alpha"; turn_ref; result = Ok (reply turn_ref)}) in
  let late = receive later "trace#11" in
  (match late.knowledge.memory_reading with
   | Some (Reading_ordinary_fact {transcript = Turn_loading; _}) -> ()
   | _ -> Alcotest.fail "stale turn transcript replaced active reading");
  (match (receive late "trace#6").knowledge.memory_reading with
   | Some (Reading_ordinary_fact {transcript = Turn_read {turn_ref = "trace#6"; _}; _}) -> ()
   | _ -> Alcotest.fail "missing exact transcript");
  let wide, _ = Update.step ~now:t0 m_scene (Msg.Key_event (char_key "w")) in
  let wide, _ = Update.step ~now:t0 wide
    (Msg.Key_event { Keymap.Input.key = Keymap.Input.Enter; mods = Keymap.Input.no_mods }) in
  Alcotest.(check int) "100-capture window includes historical search" 3 (List.length (turns wide));
  let change seq kind id actor text =
    Wire_memory_diff.Claim_changed (Diff_fixture.claim_change ~seq ~kind ~actor ~id text) in
  let published = Diff_fixture.world_diff ~total_claims_now:1
    [ change 2 Claim_added "A" "alpha" "earlier"
    ; change 3 Claim_retracted "A" "beta" "withdrawn"
    ; change 4 Claim_added "B" "gamma" "newer" ] in
  let world = Knowledge_memory_store.set_memory_diff ~keeper:None ~window:Window_24h
    (Observed.known ~observed_at:t0 published) Knowledge_state.empty in
  let world_claims state = List.map (fun (s : Knowledge_state.world_story) ->
    s.claim, s.changes, Knowledge_state.String_set.cardinal s.authors) (Knowledge_memory_store.world_stories state) in
  Alcotest.(check (list (triple string int int))) "world timeline groups each memory across public change kinds"
    ["newer",1,1; "withdrawn",2,2] (world_claims world);
  Alcotest.(check (list (triple string int int))) "a new claim alone does not rank among revisions"
    ["withdrawn",1,1] (world_claims (Knowledge_memory_store.cycle_world_order world));
  let current id supporters : Wire_world_memory.world_claim = {claim_id = id; claim = "current " ^ id; stage = "canonical";
    supporting_keepers = supporters; support_count = List.length supporters;
    category = "uncategorized"; scope = "unreported"} in
  let participants = Knowledge_memory_store.apply_world_memory ~observed_at:t0
    {wm with claims = [current "A" ["now"]; current "Z" ["five"; "four"; "three"; "two"; "one"]]} world
    |> Knowledge_memory_store.cycle_world_order |> Knowledge_memory_store.cycle_world_order in
  Alcotest.(check (list string)) "current support ranks ahead of period writers and excludes retired claims"
    ["current Z"; "current A"] (List.map (fun (story : Knowledge_state.world_story) -> story.claim)
       (Knowledge_memory_store.world_stories participants));
  (* The default opens a fact. The Evolution shortcut owns its own cursor. *)
  let m_loaded, _ = Update.step ~now:t0 m_loaded (Msg.Key_event (char_key "e")) in

  Alcotest.(check (option string)) "selected_activity_event initially ev-1"
    (Some "ev-1")
    (Option.map (fun (e : Wire_keeper_memory.memory_activity_event) -> e.identity)
       (Knowledge_memory_store.selected_activity_event m_loaded.knowledge));
  let m_ev2, _ = Update.step ~now:t0 m_loaded (Msg.Key_event (char_key "j")) in
  Alcotest.(check (option string)) "selected_activity_event moves to ev-2"
    (Some "ev-2")
    (Option.map (fun (e : Wire_keeper_memory.memory_activity_event) -> e.identity)
       (Knowledge_memory_store.selected_activity_event m_ev2.knowledge));
  (* Enter opens full reading without opening an inspector; Esc closes reading *)
  let m_read, _ =
    Update.step ~now:t0 m_ev2
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Enter; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "Enter opens Reading_activity" true
    (match m_read.knowledge.memory_reading with
    | Some (Knowledge_state.Reading_activity { event; _ }) ->
        String.equal event.identity "ev-2"
    | _ -> false);
  Alcotest.(check bool) "inspector not opened" true (Option.is_none m_read.nav.inspector);
  (* Short entry does NOT overshoot scroll past its exact projected line bound;
     long multi-line entry scrolls cleanly up to exact projected max_scroll (< 200) and stops. *)
  let m_read_short_scr, _ = Update.step ~now:t0 m_read (Msg.Key_event (char_key "j")) in
  Alcotest.(check int) "short reading clamps at exact max_scroll (0)" 0
    m_read_short_scr.knowledge.memory_reading_scroll;
  let long_claim =
    String.concat "\n" (List.init 45 (fun i -> Printf.sprintf "Long reading paragraph line %02d" i))
  in
  let long_entry =
    Knowledge_state.Reading_ordinary_fact
      {
        keeper = "alpha";
        revision = 5;
        fact = { f_recent_low with claim = long_claim };
        turns = []; turn_index = 0; transcript = Turn_loading;
      }
  in
  let m_read_long =
    { m_read with knowledge = Knowledge_memory_store.open_memory_reading long_entry m_read.knowledge }
  in
  let m_read_scr, _ = Update.step ~now:t0 m_read_long (Msg.Key_event (char_key "j")) in
  Alcotest.(check int) "j scrolls memory_reading_scroll on overflowing entry" 1
    m_read_scr.knowledge.memory_reading_scroll;
  let m_read_end, _ =
    Update.step ~now:t0 m_read_scr
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.End; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "End lands on positive exact bound (< 200)" true
    (m_read_end.knowledge.memory_reading_scroll > 5
     && m_read_end.knowledge.memory_reading_scroll < 100);
  let m_read_end_dn, _ = Update.step ~now:t0 m_read_end (Msg.Key_event (char_key "j")) in
  Alcotest.(check int) "j at End does not overshoot exact max_scroll"
    m_read_end.knowledge.memory_reading_scroll
    m_read_end_dn.knowledge.memory_reading_scroll;
  let m_closed, _ =
    Update.step ~now:t0 m_read_scr
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Escape; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "Esc closes memory_reading" true
    (Option.is_none m_closed.knowledge.memory_reading);

  (* Mode switch (t, f, d, e) & Facts sort toggle (s) *)
  let m_facts, _ = Update.step ~now:t0 m_closed (Msg.Key_event (char_key "f")) in
  Alcotest.(check bool) "f switches to View_facts" true
    (Knowledge_state.equal_memory_view_mode m_facts.knowledge.memory_view_mode
       Knowledge_state.View_facts);
  let first_id st =
    match Knowledge_memory_store.filtered_memory_fact_rows ~keeper:"alpha" st with
    | Knowledge_state.Fact_ordinary { fact; _ } :: _ -> Some fact.memory_id
    | _ -> None
  in
  Alcotest.(check (option string)) "Recency sort puts f-rec first" (Some "f-rec")
    (first_id m_facts.knowledge);
  let m_facts_sorted, _ = Update.step ~now:t0 m_facts (Msg.Key_event (char_key "s")) in
  Alcotest.(check (option string)) "s toggles Retrieved sort putting f-hot first"
    (Some "f-hot") (first_id m_facts_sorted.knowledge);
  let m_diff_mode, _ = Update.step ~now:t0 m_facts_sorted (Msg.Key_event (char_key "t")) in
  Alcotest.(check bool) "t cycles Facts -> Diff" true
    (Knowledge_state.equal_memory_view_mode m_diff_mode.knowledge.memory_view_mode
       Knowledge_state.View_diff);

  (* 3. Separate Observed.t isolation: failed health fetch NEVER overwrites facts/activity *)
  let m_health_err, _ =
    Update.step ~now:t0 m_loaded
      (Msg.Http_reply
         {
           epoch = m_loaded.epoch;
           reply =
             Msg.Reply_keeper_memory_health
               (Error (Msg.Transport Health.Timeout));
         })
  in
  Alcotest.(check bool) "health becomes Failed" true
    (match m_health_err.knowledge.keeper_memory_health with
    | Observed.Failed { retryable = true; _ } -> true
    | _ -> false);
  Alcotest.(check bool) "facts stay Value" true
    (Observed.is_value
       (Knowledge_memory_store.keeper_memory_facts_for ~keeper:"alpha"
          m_health_err.knowledge));
  Alcotest.(check bool) "activity stays Value" true
    (Observed.is_value
       (Knowledge_memory_store.keeper_memory_activity_for ~keeper:"alpha"
          m_health_err.knowledge));

  (* 4. SSE invalidation: a memory_health notice for the scoped keeper refetches
        everything the open memory view draws of it *)
  let observe (m : Model.t) event =
    Update.step ~now:t0 m
      (Msg.Sse_event
         {
           epoch = m.epoch;
           event =
             Msg.Sse_observer_delivery
               { cursor = Some 10; decoded = Wire_observer.Event event };
         })
  in
  let memory_written keeper =
    Wire_observer.Dataset_changed
      { dataset = `Memory_health; keeper = Some keeper }
  in
  let m_shown_diff =
    {
      m_loaded with
      knowledge =
        Knowledge_memory_store.set_memory_diff ~keeper:(Some "alpha")
          ~window:Knowledge_state.Window_24h
          (Observed.known ~observed_at:t0 published)
          m_loaded.knowledge;
    }
  in
  let m_sse1, cmds_sse1 = observe m_shown_diff (memory_written "alpha") in
  Alcotest.(check bool) "alpha's memory write marks its activity stale" true
    (Observed.is_stale
       (Knowledge_memory_store.keeper_memory_activity_for ~keeper:"alpha"
          m_sse1.knowledge));
  Alcotest.(check bool) "alpha's memory write marks its diff stale" true
    (Observed.is_stale (Knowledge_memory_store.current_memory_diff m_sse1.knowledge));
  let sse_paths = get_paths cmds_sse1 in
  Alcotest.(check bool) "alpha's memory write refetches activity" true
    (has_path (Wire_keeper_memory.keeper_memory_activity_path ~keeper:"alpha" ()) sse_paths);
  Alcotest.(check bool) "alpha's memory write refetches the diff" true
    (has_path (diff_path (Some "alpha")) sse_paths);
  Alcotest.(check bool) "alpha's memory write refetches facts" true
    (has_path "/api/v1/keepers/alpha/memory-facts" sse_paths);
  Alcotest.(check bool) "alpha's memory write refetches health" true
    (has_path (Wire_keeper_memory_health.keeper_memory_health_path ()) sse_paths);

  (* 5. Keepers Focus Mode Keeper_memory: Enter opens reading without opening an inspector; Esc closes reading first *)
  let m_dive =
    {
      m_loaded with
      fleet =
        m_loaded.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav =
        {
          m_loaded.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let m_dive_read, _ =
    Update.step ~now:t0 m_dive
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Enter; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "Enter in Keeper_memory Focus Mode keeps inspector = None" true
    (Option.is_none m_dive_read.nav.inspector);
  Alcotest.(check bool) "Enter in Keeper_memory Focus Mode opens full reading" true
    (Option.is_some m_dive_read.knowledge.memory_reading);
  let m_dive_esc1, _ =
    Update.step ~now:t0 m_dive_read
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Escape; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "First Esc closes reading" true
    (Option.is_none m_dive_esc1.knowledge.memory_reading);
  Alcotest.(check bool) "First Esc keeps Keepers Focus Mode zoomed" true
    m_dive_esc1.nav.zoomed;
  let m_dive_esc2, _ =
    Update.step ~now:t0 m_dive_esc1
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Escape; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "Second Esc exits Keepers Focus Mode" false
    m_dive_esc2.nav.zoomed;
  let _, cmds_journal_page =
    observe
      {
        m_dive with
        knowledge =
          Knowledge_memory_store.set_keeper_memory_subview
            Knowledge_state.Kmem_journal m_dive.knowledge;
      }
      (memory_written "alpha")
  in
  Alcotest.(check bool) "alpha's memory write refetches its open journal page" true
    (has_path
       (Wire_keeper_memory_journal.keeper_memory_journal_path ~keeper:"alpha"
          ~limit:50 ~activity:true ())
       (get_paths cmds_journal_page));

  (* 6. Issue #54520: Per-keeper facts/activity maps isolate each keeper's values,
        404s, and errors: late replies for alpha land on alpha's own slot without
        touching beta, non-retryable failures on beta stay on beta's slot without
        poisoning alpha or gamma, and switching alpha -> beta -> alpha preserves
        alpha's cached facts & activity without unnecessary refetching. *)
  let m_beta =
    {
      m_loaded with
      knowledge = Knowledge_memory_store.set_memory_diff_keeper (Some "beta") m_loaded.knowledge;
    }
  in
  let late_alpha_404 =
    Msg.Http_reply
      {
        epoch = m_beta.epoch;
        reply =
          Msg.Reply_keeper_memory_facts
            {
              keeper = "alpha";
              result =
                Error
                  (Msg.Http_error
                     { status = 404; body = "not found"; api_error = None });
            };
      }
  in
  let m_after_late_404, _ = Update.step ~now:t0 m_beta late_alpha_404 in
  Alcotest.(check bool) "late alpha 404 lands on alpha slot only" true
    (match
       Knowledge_memory_store.keeper_memory_facts_for ~keeper:"alpha"
         m_after_late_404.knowledge
     with
    | Observed.Absent -> true
    | _ -> false);
  Alcotest.(check bool) "late alpha 404 leaves beta slot Unreported" true
    (match
       Knowledge_memory_store.keeper_memory_facts_for ~keeper:"beta"
         m_after_late_404.knowledge
     with
    | Observed.Unreported -> true
    | _ -> false);
  let late_alpha_err =
    Msg.Http_reply
      {
        epoch = m_beta.epoch;
        reply =
          Msg.Reply_keeper_memory_activity
            {
              keeper = "alpha";
              result = Error (Msg.Decode_error "stale decode failure");
            };
      }
  in
  let m_after_late_err, _ = Update.step ~now:t0 m_after_late_404 late_alpha_err in
  Alcotest.(check bool) "late alpha decode error keeps alpha's previous value stale (not wiped)" true
    (Observed.is_value
       (Knowledge_memory_store.keeper_memory_activity_for ~keeper:"alpha"
          m_after_late_err.knowledge)
     && Observed.is_stale
          (Knowledge_memory_store.keeper_memory_activity_for ~keeper:"alpha"
             m_after_late_err.knowledge));
  Alcotest.(check bool) "late alpha decode error records incident even while viewing beta" true
    (Incidents.count m_after_late_err.incidents > Incidents.count m_after_late_404.incidents);
  Alcotest.(check bool) "late alpha decode error leaves beta activity Unreported" true
    (match
       Knowledge_memory_store.keeper_memory_activity_for ~keeper:"beta"
         m_after_late_err.knowledge
     with
    | Observed.Unreported -> true
    | _ -> false);
  (* Non-retryable Failed on beta stays strictly on beta's slot; switching to
     gamma still fetches gamma, and returning to alpha keeps alpha's cached value. *)
  let m_beta_failed, _ =
    Update.step ~now:t0 m_beta
      (Msg.Http_reply
         {
           epoch = m_beta.epoch;
           reply =
             Msg.Reply_keeper_memory_facts
               { keeper = "beta"; result = Error (Msg.Decode_error "bad beta json") };
         })
  in
  Alcotest.(check bool) "beta facts marked Failed(retryable=false)" true
    (match
       Knowledge_memory_store.keeper_memory_facts_for ~keeper:"beta"
         m_beta_failed.knowledge
     with
    | Observed.Failed { retryable = false; _ } -> true
    | _ -> false);
  let m_gamma =
    {
      m_beta_failed with
      knowledge =
        Knowledge_memory_store.set_memory_diff_keeper (Some "gamma")
          m_beta_failed.knowledge;
    }
  in
  Alcotest.(check bool) "gamma slot stays Unreported despite beta non-retryable failure" true
    (match
       Knowledge_memory_store.keeper_memory_facts_for ~keeper:"gamma" m_gamma.knowledge
     with
    | Observed.Unreported -> true
    | _ -> false);
  let gamma_fetch_paths = get_paths (View_fetches.fetches_for_current_view m_gamma) in
  Alcotest.(check bool) "gamma facts fetched cleanly after beta non-retryable failure" true
    (has_path "/api/v1/keepers/gamma/memory-facts" gamma_fetch_paths);
  let m_back_alpha =
    {
      m_beta_failed with
      knowledge =
        Knowledge_memory_store.set_memory_diff_keeper (Some "alpha")
          m_beta_failed.knowledge;
    }
  in
  Alcotest.(check bool) "switching alpha -> beta -> alpha preserves alpha's cached facts" true
    (Observed.is_value
       (Knowledge_memory_store.keeper_memory_facts_for ~keeper:"alpha"
          m_back_alpha.knowledge)
     && not
          (Observed.is_stale
             (Knowledge_memory_store.keeper_memory_facts_for ~keeper:"alpha"
                m_back_alpha.knowledge)));
  let alpha_refetch_paths = get_paths (View_fetches.fetches_for_current_view m_back_alpha) in
  Alcotest.(check bool) "returning to cached alpha does not needlessly refetch facts" false
    (has_path "/api/v1/keepers/alpha/memory-facts" alpha_refetch_paths);
  (* World scope ignores stale keeper diff & returns None for selected_activity_event *)
  let keeper_diff =
    Diff_fixture.keeper_diff
      [ Wire_memory_diff.Fact_added { fact = Diff_fixture.fact ~id:"md-1" "Alpha diff entry" } ]
  in
  (* The first 24h request is still out when the user changes the window.
     The notice refreshes only the 7d view, then the old 24h answer arrives. *)
  let press model key = Update.step ~now:t0 model (Msg.Key_event (char_key key)) in
  let requested cmds req = has_path (Cmd.get_request_path req) (get_paths cmds) in
  let day = Cmd.Get_memory_diff { keeper = Some "alpha"; window = Window_24h } in
  let answer_day model =
    accepted model
      (Msg.Reply_memory_diff
         { keeper = Some "alpha"; window = Window_24h;
           result = Ok (Wire_memory_diff.Memory_diff_ready keeper_diff) })
  in
  let week, _ = press m_diff_mode "w" in
  let changed, reads = observe week (memory_written "alpha") in
  Alcotest.(check bool) "a write refreshes the open week" true
    (requested reads (Cmd.Get_memory_diff { keeper = Some "alpha"; window = Window_7d }));
  Alcotest.(check bool) "a hidden day waits for navigation" false (requested reads day);
  let outdated = answer_day changed in
  Alcotest.(check bool) "a late reply leaves the hidden day stale" true
    (Observed.is_stale
       (Knowledge_memory_store.memory_diff_for ~keeper:(Some "alpha")
          ~window:Window_24h outdated.knowledge));
  let month, _ = press outdated "w" in
  let back, reads = press month "w" in
  Alcotest.(check bool) "returning to the day re-reads the outdated answer" true
    (requested reads day);
  let current = answer_day back in
  Alcotest.(check bool) "the new answer serves the day without an extra read" false
    (requested (View_fetches.fetches_for_current_view current) day);

  (* A Keeper change also hides pending reads, this time for every window. *)
  let beta, _ = press m1 "j" in
  Alcotest.(check (option string)) "beta is selected when alpha's memory changes"
    (Some "beta") beta.knowledge.memory_diff_keeper;
  let changed, reads = observe beta (memory_written "alpha") in
  let activity = Cmd.Get_keeper_memory_activity { keeper = "alpha"; limit = 50 } in
  Alcotest.(check bool) "beta does not request alpha's activity" false
    (requested reads activity);
  let late =
    accepted changed (Msg.Reply_keeper_memory_activity { keeper = "alpha"; result = Ok act_data })
  in
  let late =
    accepted late (Msg.Reply_keeper_memory_facts { keeper = "alpha"; result = Ok facts_data })
  in
  let _, reads = press late "k" in
  Alcotest.(check bool) "returning to alpha re-reads activity" true (requested reads activity);
  Alcotest.(check bool) "returning to alpha re-reads facts" true
    (requested reads (Cmd.Get_keeper_memory_facts { keeper = "alpha" }));

  let m_with_kdiff =
    {
      m_loaded with
      knowledge =
        Knowledge_memory_store.set_memory_diff ~keeper:(Some "alpha")
          ~window:Knowledge_state.Window_24h
          (Observed.known ~observed_at:t0 keeper_diff)
          m_loaded.knowledge;
    }
  in
  let k_world = Knowledge_memory_store.set_memory_diff_keeper None m_with_kdiff.knowledge in
  Alcotest.(check int) "World scope filtered_memory_diff_items ignores stale keeper diff" 0
    (List.length (Knowledge_memory_store.filtered_memory_diff_items k_world));
  Alcotest.(check bool) "World scope selected_activity_event is None" true
    (Option.is_none (Knowledge_memory_store.selected_activity_event k_world));

  (* 7. P1 #2: memory_reading closes on workspace switch, Keepers c hotkey, set_filter;
        stale reading never hijacks Esc outside Memory view *)
  let m_ws_switched, _ = Update.step ~now:t0 m_read (Msg.Key_event (char_key "1")) in
  Alcotest.(check bool) "switch_workspace closes memory_reading" true
    (Option.is_none m_ws_switched.knowledge.memory_reading);
  let m_filtered =
    { m_read with knowledge = Knowledge_store.set_filter "foo" m_read.knowledge }
  in
  Alcotest.(check bool) "set_filter closes memory_reading" true
    (Option.is_none m_filtered.knowledge.memory_reading);
  let m_dive_c, _ = Update.step ~now:t0 m_dive_read (Msg.Key_event (char_key "c")) in
  Alcotest.(check bool) "Keepers c hotkey closes memory_reading" true
    (Option.is_none m_dive_c.knowledge.memory_reading);
  (* Even if a reading remained set on a non-memory tab, Esc unzooms / does NOT hijack *)
  let m_stale_on_other_dive =
    {
      m_dive_read with
      fleet =
        Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox m_dive_read.fleet;
    }
  in
  let m_esc_other, _ =
    Update.step ~now:t0 m_stale_on_other_dive
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Escape; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "Esc on Keeper_sandbox unzooms instead of hijacking stale reading" false
    m_esc_other.nav.zoomed;

  (* 8. P1 #4: Zoomed (z) 3->기억 scrolls right pane (not hidden left pane);
        Zoomed 4->Keepers->기억 accepts e/f/d mode hotkeys *)
  let m_zoomed_mem =
    {
      m_loaded with
      nav = { m_loaded.nav with pane_index = 0; zoomed = true };
    }
  in
  let m_zoomed_j, _ = Update.step ~now:t0 m_zoomed_mem (Msg.Key_event (char_key "j")) in
  Alcotest.(check (option string)) "zoomed 3->기억 j keeps alpha scope" (Some "alpha")
    m_zoomed_j.knowledge.memory_diff_keeper;
  Alcotest.(check int) "zoomed 3->기억 j advances right-pane activity cursor" 1
    m_zoomed_j.knowledge.selected_activity_index;
  let m_keepers_zoomed =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    let fleet =
      base.fleet
      |> Fleet_roster.apply_keepers ~observed_at:t0
           [ sample_keeper "alpha"; sample_keeper "beta" ]
      |> Fleet_roster.select_keeper "alpha"
      |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Keepers; pane_index = 0; zoomed = true };
      fleet;
      knowledge = Knowledge_memory_store.set_memory_diff_keeper (Some "alpha") base.knowledge;
    }
  in
  let m_kz_f, _ = Update.step ~now:t0 m_keepers_zoomed (Msg.Key_event (char_key "f")) in
  Alcotest.(check bool) "zoomed 4->Keepers->기억 f switches to View_facts" true
    (Knowledge_state.equal_memory_view_mode m_kz_f.knowledge.memory_view_mode
       Knowledge_state.View_facts);
  (* Embedded 4->Keepers pane-0 keeper switch closes memory_reading & syncs memory_diff_keeper *)
  let m_emb_read =
    {
      m_keepers_zoomed with
      nav = { m_keepers_zoomed.nav with zoomed = false; pane_index = 0 };
      knowledge =
        Knowledge_memory_store.open_memory_reading
          (Knowledge_state.Reading_activity { keeper = "alpha"; event = ev1; notes = [] })
          m_keepers_zoomed.knowledge;
    }
  in
  let m_emb_switched, _ = Update.step ~now:t0 m_emb_read (Msg.Key_event (char_key "j")) in
  Alcotest.(check (option string)) "embedded Keepers pane-0 j syncs memory_diff_keeper to beta"
    (Some "beta") m_emb_switched.knowledge.memory_diff_keeper;
  Alcotest.(check bool) "embedded Keepers pane-0 j closes alpha memory_reading" true
    (Option.is_none m_emb_switched.knowledge.memory_reading);
  (* Embedded 4->Keepers sub-tab cycle away from Keeper_memory closes memory_reading *)
  let m_emb_tab_read =
    {
      m_emb_read with
      nav = { m_emb_read.nav with pane_index = 1 };
    }
  in
  let m_emb_tab_away, _ =
    Update.step ~now:t0 m_emb_tab_read (Msg.Key_event (char_key "]"))
  in
  Alcotest.(check bool) "embedded Keepers sub-tab cycle closes memory_reading" true
    (Option.is_none m_emb_tab_away.knowledge.memory_reading);

  (* 9. P2 #5: Pinned Window_revs in Knowledge > Memory opens Reading_diff_item on Enter
     even when originally in View_evolution (pin switches to View_diff and reads the Window_revs slot). *)
  let dive_window = Knowledge_state.Window_revs { from_rev = 1; to_rev = 5 } in
  let m_diff_pin =
    {
      m_loaded with
      nav =
        {
          m_loaded.nav with
          workspace = Nav.Knowledge;
          zoomed = true;
          pane_index = 0;
        };
      knowledge =
        m_loaded.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.pin_memory_diff_revs ~keeper:(Some "alpha")
             ~from_rev:1 ~to_rev:5
        |> Knowledge_memory_store.set_memory_diff ~keeper:(Some "alpha")
             ~window:dive_window
             (Observed.known ~observed_at:t0 keeper_diff);
    }
  in
  let m_dd_enter, _ =
    Update.step ~now:t0 m_diff_pin
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Enter; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "Pinned Window_revs Enter opens Reading_diff_item" true
    (match m_dd_enter.knowledge.memory_reading with
    | Some (Knowledge_state.Reading_diff_item { keeper = Some "alpha"; item = Knowledge_state.Keeper_added f }) ->
        String.equal f.memory_id "md-1"
    | _ -> false);

  (* 9b. Pinned Window_revs Down moves the cursor over the pinned slot, keeps
     the pinned window and keeper, and Enter then opens the second item. *)
  let keeper_diff_two =
    Diff_fixture.keeper_diff
      [ Wire_memory_diff.Fact_added { fact = Diff_fixture.fact ~id:"md-1" "Alpha diff entry" }
      ; Wire_memory_diff.Fact_added
          { fact = Diff_fixture.fact ~id:"md-2" "Alpha second diff entry" }
      ]
  in
  let m_diff_pin_two =
    {
      m_diff_pin with
      knowledge =
        Knowledge_memory_store.set_memory_diff ~keeper:(Some "alpha")
          ~window:dive_window
          (Observed.known ~observed_at:t0 keeper_diff_two)
          m_diff_pin.knowledge;
    }
  in
  let m_dd_down, _ =
    Update.step ~now:t0 m_diff_pin_two
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Down; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check int) "Pinned Window_revs Down moves the cursor over the pinned slot" 1
    m_dd_down.knowledge.selected_diff_index;
  Alcotest.(check bool) "Pinned Window_revs Down keeps the pinned window and keeper" true
    (Knowledge_state.equal_memory_diff_window
       m_dd_down.knowledge.memory_diff_window
       m_diff_pin_two.knowledge.memory_diff_window
    && Option.equal String.equal m_dd_down.knowledge.memory_diff_keeper
         m_diff_pin_two.knowledge.memory_diff_keeper);
  let m_dd_down_enter, _ =
    Update.step ~now:t0 m_dd_down
      (Msg.Key_event { Keymap.Input.key = Keymap.Input.Enter; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "Pinned Window_revs Enter opens the item under the cursor" true
    (match m_dd_down_enter.knowledge.memory_reading with
    | Some (Knowledge_state.Reading_diff_item { keeper = Some "alpha"; item = Knowledge_state.Keeper_added f }) ->
        String.equal f.memory_id "md-2"
    | _ -> false);

  (* 10. P2 #6: Cross-keeper SSE events do NOT mark alpha's loaded slots stale *)
  let m_sse_other_health, _ = observe m_loaded (memory_written "other") in
  Alcotest.(check bool) "other-keeper memory_health notice keeps alpha facts fresh" false
    (Observed.is_stale
       (Knowledge_memory_store.keeper_memory_facts_for ~keeper:"alpha"
          m_sse_other_health.knowledge));
  Alcotest.(check bool) "other-keeper memory_health notice keeps alpha activity fresh" false
    (Observed.is_stale
       (Knowledge_memory_store.keeper_memory_activity_for ~keeper:"alpha"
          m_sse_other_health.knowledge));
  (* The server sends this observation beside each memory_health notice. *)
  let m_sse_observed, cmds_observed =
    observe m_loaded
      (Wire_observer.Observation_changed
         { topic = `Keeper_memory_health; scope = `Keeper "other" })
  in
  Alcotest.(check bool) "the observation beside it keeps alpha facts fresh" false
    (Observed.is_stale
       (Knowledge_memory_store.keeper_memory_facts_for ~keeper:"alpha"
          m_sse_observed.knowledge));
  Alcotest.(check (list string)) "the observation beside it reads nothing" []
    (get_paths cmds_observed)

(* The graph refuses the health of a Keeper whose Memory is not the person's to
   read. The pane that asked keeps the refusal, and asks again only when the
   person refreshes. A server that failed is an incident and is asked again. *)
let test_a_refused_keeper_health_stays_on_its_pane () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let pane =
    {
      m0 with
      server_identity = { m0.server_identity with health = Some (sample_health ()) };
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav = { m0.nav with workspace = Nav.Keepers; zoomed = true };
      knowledge =
        m0.knowledge
        |> Knowledge_memory_store.set_memory_diff_keeper (Some "alpha")
        |> Knowledge_memory_store.set_keeper_memory_subview
             Knowledge_state.Kmem_health;
    }
  in
  let asks_health ?force m =
    List.exists
      (function
        | Cmd.Http_get
            { req = Cmd.Get_keeper_memory_health { keeper = Some "alpha" }; _ } ->
            true
        | _ -> false)
      (View_fetches.fetches_for_current_view ?force m)
  in
  let answered error =
    Update.step ~now:t0 pane
      (Msg.Http_reply
         {
           epoch = pane.epoch;
           reply =
             Msg.Reply_memory_health_keeper
               { keeper = "alpha"; result = Error error };
         })
  in
  let incidents (m : Model.t) = Incidents.count m.incidents in
  let refusal =
    Msg.Http_error { status = 403; body = "not yours"; api_error = None }
  in
  Alcotest.(check bool) "the pane asks for its Keeper's health" true
    (asks_health pane);
  let refused, cmds = answered refusal in
  (match refused.knowledge.memory_health_keeper with
  | Observed.Failed { reason; _ } ->
      Alcotest.(check string) "the pane keeps the server's reason"
        (Msg.http_error_detail refusal) reason
  | Observed.Loading _ | Observed.Value _ | Observed.Absent
  | Observed.Unreported ->
      Alcotest.fail "the pane lost the refusal");
  Alcotest.(check int) "no request follows" 0 (List.length cmds);
  Alcotest.(check int) "no incident" (incidents pane) (incidents refused);
  Alcotest.(check bool) "no toast" true (Option.is_none refused.toast);
  Alcotest.(check bool) "it is not asked again by itself" false
    (asks_health refused);
  Alcotest.(check bool) "a refresh asks again" true
    (asks_health ~force:true refused);
  let failed, _ =
    answered (Msg.Http_error { status = 500; body = "boom"; api_error = None })
  in
  Alcotest.(check int) "a failed server is an incident" (incidents pane + 1)
    (incidents failed);
  Alcotest.(check bool) "a failed server is asked again" true
    (asks_health failed)

(* The server says that it cannot read the memory: the read failed in its words
   and may succeed later. A diff that was on the screen stays there. *)
let test_memory_diff_unavailable () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let memory_view =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_memory base.knowledge;
    }
  in
  let keeper = None and window = memory_view.knowledge.memory_diff_window in
  let receive read (m : Model.t) =
    fst
      (Update.step ~now:t0 m
         (Msg.Http_reply
            {
              epoch = m.epoch;
              reply = Msg.Reply_memory_diff { keeper; window; result = Ok read };
            }))
  in
  let reason = "the World log does not open" in
  let unavailable = receive (Wire_memory_diff.Memory_diff_unavailable { detail = reason }) in
  let diff (m : Model.t) = Knowledge_memory_store.memory_diff_for ~keeper ~window m.knowledge in
  let asks_again label (m : Model.t) =
    Alcotest.(check bool) label true
      (List.exists
         (function
           | Cmd.Http_get { req = Cmd.Get_memory_diff _; _ } -> true
           | _ -> false)
         (View_fetches.fetches_for_current_view m))
  in
  let never_read = unavailable memory_view in
  (match diff never_read with
   | Observed.Failed failure ->
       Alcotest.(check string) "the server's own words" reason failure.reason
   | _ -> Alcotest.fail "a memory that cannot be read is a failed read");
  asks_again "the view reads it again" never_read;
  let shown = Diff_fixture.world_diff ~total_claims_now:3 [] in
  let kept = memory_view |> receive (Wire_memory_diff.Memory_diff_ready shown) |> unavailable in
  (match diff kept with
   | Observed.Value { data; reading = Observed.Read_failed failure; _ } ->
       Alcotest.(check bool) "the diff on the screen stays" true (data = shown);
       Alcotest.(check string) "with the reason" reason failure.reason
   | _ -> Alcotest.fail "a failed read must keep what was on the screen");
  asks_again "a kept diff is read again too" kept

let test_agent_core_activity_skips_provider_lifecycle () =
  let deliver ?tool kind (m : Model.t) =
    let ev : Wire_observer.agent_core_event =
      {
        kind;
        agent = Some "alpha";
        tool;
        task = None;
        turn = None;
        tool_use_id = None;
        at_unix = 1795252090.0;
        run_id = None;
        execution_id = None;
      }
    in
    fst
      (Update.step ~now:t0 m
         (Msg.Sse_event
            {
              epoch = m.epoch;
              event =
                Msg.Sse_observer_delivery
                  {
                    cursor = Some 1;
                    decoded = Wire_observer.Event (Wire_observer.Agent_core ev);
                  };
            }))
  in
  let core_rows (m : Model.t) =
    List.length
      (List.filter
         (fun (row : Infra_store.activity_row) ->
           match row.kind with
           | Infra_store.Activity_agent_core -> true
           | _ -> false)
         m.infra.activity_events)
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m1 = deliver Wire_observer.Telemetry m0 in
  Alcotest.(check int) "telemetry adds no activity row" (core_rows m0)
    (core_rows m1);
  let m2 = deliver (Wire_observer.Agent_completed { elapsed_s = 3.5 }) m1 in
  Alcotest.(check int) "agent_completed adds one [CORE] row" (core_rows m1 + 1)
    (core_rows m2);
  let m3 =
    List.fold_left (fun m kind -> deliver kind m) m2
      Wire_observer.[ Turn_started; Turn_ready; Turn_completed ]
  in
  Alcotest.(check int) "one provider call adds no activity rows" (core_rows m2)
    (core_rows m3);
  let m4 = deliver ~tool:"read_file" Wire_observer.Tool_completed m3 in
  Alcotest.(check int) "tool completion still adds one [CORE] row"
    (core_rows m3 + 1) (core_rows m4)

let suites =
  [ ( "memory"
    , [ Alcotest.test_case "Memory explorer: set_memory_diff_keeper, 5 fetches, modes/sort, reading, Observed isolation & SSE"
            `Quick test_memory_explorer_store_fetches_reading_and_sse
      ; Alcotest.test_case "a refused Keeper's health stays on its pane" `Quick
            test_a_refused_keeper_health_stays_on_its_pane
      ; Alcotest.test_case "a memory the server cannot read is a read that failed" `Quick
            test_memory_diff_unavailable
      ; Alcotest.test_case "Agent-core activity skips provider lifecycle" `Quick
            test_agent_core_activity_skips_provider_lifecycle
      ; Alcotest.test_case
            "prompt, artifact, and memory commands enforce credential permissions"
            `Quick
            (fun () ->
              let admin_reads =
                [
                  ( "prompt captures",
                    Cmd.Get_keeper_prompt_captures
                      { keeper = "k1"; limit = 20; generation = 1 } );
                  ( "prompt capture",
                    Cmd.Get_keeper_prompt_capture
                      { keeper = "k1"; turn_ref = "t-1"; generation = 1 } );
                  ( "prompt diff",
                    Cmd.Get_keeper_prompt_diff
                      { keeper = "k1"; from_ref = "t-1"; to_ref = "t-2"; generation = 1 } );
                  ("artifact checks", Cmd.Get_artifact_checks);
                ]
              in
              let world_reads =
                [
                  ("world memory", Cmd.Get_world_memory);
                  ( "world memory diff",
                    Cmd.Get_memory_diff
                      { keeper = None; window = Knowledge_state.Window_24h } );
                ]
              in
              let keeper_diff =
                Cmd.Get_memory_diff
                  { keeper = Some "k1"; window = Knowledge_state.Window_24h }
              in
              let memory_reads = world_reads @ [ ("keeper memory diff", keeper_diff) ] in
              let artifact_check =
                Cmd.Post_artifact_check
                  {
                    expected_workspace = None;
                    id = "art-1";
                    revision = 1;
                    body_sha256 = String.make 64 'a';
                    checked = true;
                    expected_change_id = None;
                  }
              in
              let epoch = Epoch.initial in
              let reads =
                List.map
                  (fun (_, req) -> Cmd.Http_get { epoch; req })
                  (admin_reads @ memory_reads)
              in
              let batch = reads @ [ Cmd.Http_post { epoch; req = artifact_check } ] in
              let check_verdict label expected actual =
                Alcotest.(check bool) label true
                  (Rbac.equal_access_verdict expected actual)
              in
              let check_reads actor session expected =
                List.iter (fun (name, request) ->
                  check_verdict (actor ^ " " ^ name) expected
                    (Rbac_policy.decide_get session request))
              in
              let check_batch actor session expected =
                Alcotest.(check int) (actor ^ " permitted commands") expected
                  (List.length (Rbac_policy.filter_cmds session batch))
              in
              let cases =
                [
                  ("admin session", Rbac.admin_session, Rbac.Allowed, Rbac.Allowed, 8);
                  ("admin PAT", Rbac.admin_pat, Rbac.Denied Rbac.Pat_cannot_admin, Rbac.Allowed, 3);
                  ("worker session", Rbac.worker_session, Rbac.Denied Rbac.Requires_admin, Rbac.Allowed, 3);
                  ( "player session",
                    Rbac.player_session,
                    Rbac.Denied Rbac.Requires_admin,
                    Rbac.Denied Rbac.Requires_worker_or_admin,
                    0 );
                ]
              in
              List.iter (fun (actor, session, admin, memory, count) ->
                check_reads actor session admin admin_reads;
                check_reads actor session memory memory_reads;
                check_verdict (actor ^ " post artifact check") admin
                  (Rbac_policy.decide_post session artifact_check);
                check_batch actor session count)
                cases;
              check_reads "service worker" Rbac.service_worker Rbac.Allowed world_reads;
              check_verdict "service worker keeper memory diff"
                (Rbac.Denied Rbac.Human_credential_required)
                (Rbac_policy.decide_get Rbac.service_worker keeper_diff);
              check_batch "service worker" Rbac.service_worker 2)
      ; Alcotest.test_case
            "epoch advance settles Turn_loading memory reading, clears pending memory acts, and re-fetches image inspector"
            `Quick
            (fun () ->
              let admin_whoami : Wire_common.auth_whoami =
                match Rbac.admin_session with
                | Rbac.Signed_in { principal; role; binding; _ } ->
                    { principal; role; binding }
                | Rbac.Probing_health | Rbac.Probing_identity _
                | Rbac.Signed_out _ | Rbac.Auth_unavailable _ ->
                    Alcotest.fail "admin_session must be Signed_in"
              in
              let complete_handshake ~now (m : Model.t) =
                let m1, _ =
                  Update.step ~now m
                    (Msg.Server_health_result
                       { epoch = m.epoch; result = Ok (sample_health ()) })
                in
                Update.step ~now m1
                  (Msg.Http_reply
                     {
                       epoch = m1.epoch;
                       reply = Msg.Reply_auth_whoami (Ok admin_whoami);
                     })
              in
              let m_base =
                Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
                |> complete_handshake ~now:t0 |> fst
              in
              let fact : Wire_keeper_memory.keeper_ordinary_fact =
                {
                  memory_id = "f-loading";
                  claim = "Fact awaiting turn transcript";
                  category = Wire_keeper_memory.Cat_fact;
                  origin = Wire_keeper_memory.Origin_authored;
                  basis = Wire_keeper_memory.Basis_observed;
                  first_seen_unix = 1795251000.0;
                  last_seen_unix = 1795252000.0;
                  merged_from = [];
                  events =
                    {
                      retrieval = Wire_keeper_memory.Never_retrieved;
                      search_turns = [];
                      retracted_count = 0;
                      revised_from = [];
                    };
                }
              in
              let turn : Memory_turns.t =
                {
                  turn_ref = "tr-1";
                  number = 1;
                  at_unix = 1795252000.0;
                  included = true;
                  searches = 0;
                }
              in
              let reading =
                Knowledge_state.Reading_ordinary_fact
                  {
                    keeper = "alpha";
                    revision = 3;
                    fact;
                    turns = [ turn ];
                    turn_index = 0;
                    transcript = Knowledge_state.Turn_loading;
                  }
              in
              let img : Wire_chat_history.retained_image =
                {
                  media_path = "/api/v1/attachments/img-epoch-1";
                  caption = None;
                  mime_type = Some "image/png";
                  attachment_id = Some "img-epoch-1";
                  width = Some 64;
                  height = Some 64;
                  bytes = Some 128;
                  filename = Some "shot.png";
                  kind = Wire_attachment.Kind_image;
                }
              in
              let knowledge =
                m_base.knowledge
                |> Knowledge_memory_store.open_memory_reading reading
                |> fun k ->
                {
                  k with
                  pending_memory_acts =
                    Knowledge_state.String_map.singleton "alpha" 42;
                }
              in
              let m_e1 =
                Image_inspector_model.open_image_inspector
                  ~read:(Cmd.read_of_inspector_image ~epoch:m_base.epoch ~now:t0)
                  ~images:[ img ]
                  {
                    m_base with
                    knowledge;
                    nav =
                      {
                        m_base.nav with
                        overlay = Some (Nav.System_gate Nav.Media_viewer);
                      };
                  }
              in
              let e1 = m_e1.epoch in
              Alcotest.(check bool) "E1 image_inspector starts Loading" true
                (match m_e1.image_inspector with
                | Some st -> Observed.is_loading st.fetched
                | None -> false);
              let m_probe, _ =
                Update.step ~now:t1 m_e1 (Msg.Server_start_result (Ok ()))
              in
              Alcotest.(check bool) "epoch advanced E1 -> E2" false
                (Epoch.equal e1 m_probe.epoch);
              Alcotest.(check bool) "memory_reading leaves Turn_loading on epoch advance" true
                (match m_probe.knowledge.memory_reading with
                | Some (Knowledge_state.Reading_ordinary_fact { transcript = Knowledge_state.Turn_failed _; _ }) ->
                    true
                | _ -> false);
              Alcotest.(check bool) "pending_memory_acts cleared on epoch advance" true
                (Knowledge_state.String_map.is_empty m_probe.knowledge.pending_memory_acts);
              Alcotest.(check bool) "image_inspector.fetched resets from Loading to Unreported" true
                (match m_probe.image_inspector with
                | Some { fetched = Observed.Unreported; _ } -> true
                | _ -> false);
              let m_e2, cmds_e2 = complete_handshake ~now:t2 m_probe in
              Alcotest.(check bool) "fresh E2 Fetch_inspector_image emitted after same-identity reconnect"
                true
                (List.exists
                   (function
                     | Cmd.Fetch_inspector_image { epoch; url; format_png = true } ->
                         Epoch.equal epoch m_e2.epoch
                         && String.equal url img.media_path
                     | _ -> false)
                   cmds_e2);
              Alcotest.(check bool) "image_inspector reserves fresh E2 Loading read" true
                (match m_e2.image_inspector with
                | Some { fetched = Observed.Loading read; _ } ->
                    Epoch.equal read.epoch m_e2.epoch
                | _ -> false);
              Alcotest.(check bool) "memory_reading remains settled out of Turn_loading after E2 reconnect"
                true
                (match m_e2.knowledge.memory_reading with
                | Some (Knowledge_state.Reading_ordinary_fact { transcript = Knowledge_state.Turn_failed _; _ }) ->
                    true
                | _ -> false);
              let has_inspector_image_fetch cmds =
                List.exists
                  (function Cmd.Fetch_inspector_image _ -> true | _ -> false)
                  cmds
              in
              let m_img_ok, _ =
                Update.step ~now:t2 m_e2
                  (Msg.Inspector_image_fetched
                     {
                       epoch = m_e2.epoch;
                       url = img.media_path;
                       result = Ok ("png", Some (64, 64), Some (Error "synthetic"));
                     })
              in
              Alcotest.(check bool) "loaded image does not re-fetch on fetches_for_current_view"
                false
                (has_inspector_image_fetch
                   (View_fetches.fetches_for_current_view ~force:false m_img_ok));
              Alcotest.(check bool) "loaded image does not re-fetch on bootstrap_fetches"
                false
                (has_inspector_image_fetch
                   (View_fetches.bootstrap_fetches m_img_ok));
              let m_img_err, _ =
                Update.step ~now:t2 m_e2
                  (Msg.Inspector_image_fetched
                     {
                       epoch = m_e2.epoch;
                       url = img.media_path;
                       result = Error "image route failed";
                     })
              in
              Alcotest.(check bool) "failed image does not re-fetch on fetches_for_current_view"
                false
                (has_inspector_image_fetch
                   (View_fetches.fetches_for_current_view ~force:false m_img_err));
              Alcotest.(check bool) "failed image does not re-fetch on bootstrap_fetches"
                false
                (has_inspector_image_fetch
                   (View_fetches.bootstrap_fetches m_img_err)))
      ] )
  ]
