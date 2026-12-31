(* Store, palette, debounce, stale-reply guard, ID-pinned selection,
   unsearched-sandbox ("찾아보지 않음") rendering, and 7-destination navigation
   tests for [Ctrl+K] global search. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_core
open Masc_tui_screens_domain

let mk_key ?(ctrl = false) ?(alt = false) ?(shift = false) key :
    Keymap.Input.key_event =
  { key; mods = { Keymap.Input.ctrl; alt; shift } }

let char_key ?ctrl ?alt ?shift s =
  mk_key ?ctrl ?alt ?shift (Keymap.Input.Char s)

let t0 = Clock.Mono.of_ns 1_000_000_000L

let base_model ?(auth_session = Rbac.admin_session) ?(lang = Say.Lang_ko) () =
  let m = Model.initial ~auth_session ~cols:120 ~rows:36 () in
  { m with lang }

let step ~now m msg = Update.step ~now m msg

let tick ~now m =
  step ~now m (Msg.Tick { wall_unix = 1_700_000_000.0 })

let http_get_cmds cmds =
  List.filter_map
    (function
      | Cmd.Http_get { epoch; req } -> Some (epoch, req)
      | Cmd.Http_post _ | Cmd.Http_put _ | Cmd.Http_delete _
      | Cmd.Http_post_stream _ | Cmd.Sync_streams _
      | Cmd.Open_keeper_gift_windows _ | Cmd.Set_bearer_token _
      | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
      | Cmd.Voice_cmd _ | Cmd.Copy_clipboard _ | Cmd.Render_memory_diagram _
      | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models
      | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _
      | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _
      | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _
      | Cmd.Play_media _ | Cmd.Stop_media_playback
      | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
      | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
      | Cmd.Start_local_server | Cmd.Restart_tui | Cmd.Quit _ ->
          None)
    cmds

let global_search_cmds cmds =
  http_get_cmds cmds
  |> List.filter_map (function
       | ( epoch
         , Cmd.Get_global_search { scope; query; limit_per_bucket; generation } )
         ->
           Some (epoch, scope, query, limit_per_bucket, generation)
       | _, _ -> None)

let has_get_path expected cmds =
  http_get_cmds cmds
  |> List.exists (fun (_, req) ->
         String.equal (Cmd.get_request_path req) expected)

let grid_all_text (grid : Cell_grid.t) =
  let cols = Cell_grid.cols grid in
  let rows = Cell_grid.rows grid in
  List.init rows (fun y ->
      let buf = Buffer.create cols in
      for x = 0 to cols - 1 do
        match (Cell_grid.get grid ~x ~y).glyph with
        | Cell_grid.Empty -> Buffer.add_char buf ' '
        | Cell_grid.Ascii c -> Buffer.add_char buf c
        | Cell_grid.Braille mask -> Buffer.add_string buf (Cell_grid.braille_utf8 mask)
        | Cell_grid.Utf8 s -> Buffer.add_string buf s
        | Cell_grid.Continuation -> ()
      done;
      Buffer.contents buf)
  |> String.concat "\n"

let make_result ~query ?(buckets = []) ?(degraded_buckets = [])
    ?(unsearched_sandboxes = []) () : Wire_global_search.global_search_result =
  let total_hit_count =
    List.fold_left
      (fun acc (b : Wire_global_search.bucket) -> acc + List.length b.hits)
      0 buckets
  in
  let scopes =
    List.map (fun (b : Wire_global_search.bucket) -> b.scope) buckets
  in
  {
    query;
    limit_per_bucket = 8;
    scopes;
    total_hit_count;
    buckets;
    degraded_buckets;
    unsearched_sandboxes;
  }

let sample_all_hits_result ~query () =
  let mk_bucket scope hits : Wire_global_search.bucket =
    {
      scope;
      status = Wire_global_search.Bucket_ok;
      hit_count = List.length hits;
      truncated = false;
      searched_root_count = 1;
      unsearched_sandbox_count = 0;
      hits;
    }
  in
  make_result ~query
    ~buckets:
      [
        mk_bucket Wire_global_search.Scope_board_posts
          [
            Wire_global_search.Hit_board_post
              {
                node_id = "BoardPost:post-1";
                post_id = "post-1";
                title = "Aurora rollout post";
                snippet = "Ship aurora search";
                author = "alice";
                hearth = Some "ops";
                visibility = Wire_global_search.Vis_public;
                reply_count = 2;
                updated_at = "2026-12-31T00:00:00Z";
              };
          ];
        mk_bucket Wire_global_search.Scope_board_comments
          [
            Wire_global_search.Hit_board_comment
              {
                node_id = "BoardComment:cmt-1";
                comment_id = "cmt-1";
                post_id = "post-1";
                post_title = "Aurora rollout post";
                offset = 0;
                author = "bob";
                snippet = "Aurora comment";
                created_at = "2026-12-31T01:00:00Z";
              };
          ];
        mk_bucket Wire_global_search.Scope_wiki
          [
            Wire_global_search.Hit_wiki
              {
                node_id = "WikiPage:aurora-guide";
                slug = "aurora-guide";
                title = "Aurora Guide";
                summary = "Guide summary";
                snippet = "Guide snippet";
                snippet_line = Some 10;
                score = 8.0;
                updated = "2026-12-31T00:00:00Z";
                tags = [ "ops" ];
              };
          ];
        mk_bucket Wire_global_search.Scope_tasks
          [
            Wire_global_search.Hit_task
              {
                node_id = "Task:task-42";
                task_id = "task-42";
                title = "Aurora TUI task";
                snippet = "Wire globalSearch";
                status = Wire_global_search.Task_in_progress;
                priority = 1;
                assignee = Some "alice";
                updated_at = "2026-12-31T00:00:00Z";
              };
          ];
        mk_bucket Wire_global_search.Scope_goals
          [
            Wire_global_search.Hit_goal
              {
                node_id = "Goal:goal-7";
                goal_id = "goal-7";
                title = "Aurora Phase 2 Goal";
                snippet = "Deliver search";
                phase = Wire_global_search.Goal_executing;
                priority = 1;
                updated_at = "2026-12-31T00:00:00Z";
              };
          ];
        mk_bucket Wire_global_search.Scope_files
          [
            Wire_global_search.Hit_file
              {
                repository_id = "repo-main";
                repository_name = "MASC";
                path = "lib/search/global_search.ml";
                matched_line = Some 26;
                snippet = "let aurora_search = true";
                match_kind = Wire_global_search.Match_content;
              };
          ];
        mk_bucket Wire_global_search.Scope_memos
          [
            Wire_global_search.Hit_memo
              {
                repository_id = "repo-main";
                repository_name = "MASC";
                path = "lib/ide_memo/ide_memo.ml";
                memo_line = 12;
                author = "alice";
                kind = Wire_global_search.Memo_decision;
                text = "keep aurora parser bounded";
              };
          ];
      ]
    ()

(* ------------------------------------------------------------------------- *)
(* 1. Empty open = 0 fetch, prefix scoping, debounce coalescing, RBAC gate   *)
(* ------------------------------------------------------------------------- *)

let test_empty_open_zero_fetch_prefixes_and_debounce () =
  let m0 = base_model () in
  let m_open, open_cmds = step ~now:t0 m0 (Msg.Key_event (char_key ~ctrl:true "k")) in
  Alcotest.(check int) "empty Ctrl+K open emits 0 search cmds" 0
    (List.length (global_search_cmds open_cmds));
  Alcotest.(check bool) "empty Ctrl+K open schedules no debounce deadline" true
    (Option.is_none (Global_search_store.debounce_deadline m_open.global_search));
  let m_tick0, tick0_cmds = tick ~now:(Clock.Mono.after_ms t0 1000) m_open in
  Alcotest.(check int) "Tick on empty Ctrl+K emits 0 search cmds" 0
    (List.length (global_search_cmds tick0_cmds));
  (* Slash input stays local-only -> 0 server fetch *)
  let m_slash, slash_cmds = step ~now:t0 m_tick0 (Msg.Paste_text "/help") in
  Alcotest.(check int) "slash paste emits 0 cmds" 0
    (List.length (global_search_cmds slash_cmds));
  Alcotest.(check bool) "slash query schedules no debounce" true
    (Option.is_none (Global_search_store.debounce_deadline m_slash.global_search));
  let _, slash_tick_cmds = tick ~now:(Clock.Mono.after_ms t0 500) m_slash in
  Alcotest.(check int) "Tick on slash query emits 0 search cmds" 0
    (List.length (global_search_cmds slash_tick_cmds));
  (* Bare scope prefix ':file ' -> 0 server fetch, renders hint row *)
  let m_bare, _ =
    step ~now:t0 m_open (Msg.Paste_text ":file ")
  in
  Alcotest.(check bool) "bare :file prefix schedules no debounce" true
    (Option.is_none (Global_search_store.debounce_deadline m_bare.global_search));
  let _, bare_tick_cmds = tick ~now:(Clock.Mono.after_ms t0 500) m_bare in
  Alcotest.(check int) "Tick on bare :file prefix emits 0 search cmds" 0
    (List.length (global_search_cmds bare_tick_cmds));
  (* Typing coalesces within 150ms debounce and emits once when due *)
  let m_a, _ = step ~now:t0 m_open (Msg.Paste_text "au") in
  let t1 = Clock.Mono.after_ms t0 80 in
  let m_aur, _ = step ~now:t1 m_a (Msg.Key_event (char_key "r")) in
  Alcotest.(check bool) "non-empty query sets debounce deadline" true
    (Option.is_some (Global_search_store.debounce_deadline m_aur.global_search));
  let m_early, early_cmds = tick ~now:(Clock.Mono.after_ms t0 180) m_aur in
  Alcotest.(check int) "early Tick before 80+150ms emits 0 search cmds" 0
    (List.length (global_search_cmds early_cmds));
  let m_due, due_cmds = tick ~now:(Clock.Mono.after_ms t1 150) m_early in
  (match global_search_cmds due_cmds with
  | [ (_, scope, query, limit, _) ] ->
      Alcotest.(check bool) "unprefixed query uses Filter_all" true
        (Wire_global_search.equal_scope_filter scope Wire_global_search.Filter_all);
      Alcotest.(check string) "query trimmed" "aur" query;
      Alcotest.(check int) "default limit" Global_search_store.default_limit_per_bucket limit
  | _ -> Alcotest.fail "expected exactly 1 Get_global_search command when debounce matures");
  Alcotest.(check bool) "debounce deadline cleared after dispatch" true
    (Option.is_none (Global_search_store.debounce_deadline m_due.global_search));
  (* Scope prefixes dispatch exact scoped queries *)
  let check_prefix input expected_scope expected_query =
    let m_p, _ = step ~now:t0 m_open (Msg.Paste_text input) in
    let _, p_cmds = tick ~now:(Clock.Mono.after_ms t0 200) m_p in
    match global_search_cmds p_cmds with
    | [ (_, scope, query, _, _) ] ->
        Alcotest.(check bool) (input ^ " scope") true
          (Wire_global_search.equal_scope_filter scope expected_scope);
        Alcotest.(check string) (input ^ " query") expected_query query
    | _ -> Alcotest.fail (input ^ ": expected 1 scoped Get_global_search")
  in
  check_prefix ":file target.ml" Wire_global_search.Filter_files "target.ml";
  check_prefix "~memo decision" Wire_global_search.Filter_memos "decision";
  check_prefix "#aurora" Wire_global_search.Filter_board "aurora";
  check_prefix ":wiki guide" Wire_global_search.Filter_wiki "guide";
  check_prefix ":task build" Wire_global_search.Filter_work "build";
  (* Player lacks Workspace_read -> 0 debounce and 0 fetches *)
  let m_player0 = base_model ~auth_session:Rbac.player_session () in
  let m_player_open, _ =
    step ~now:t0 m_player0 (Msg.Key_event (char_key ~ctrl:true "k"))
  in
  let m_player_typed, _ = step ~now:t0 m_player_open (Msg.Paste_text "aurora") in
  Alcotest.(check bool) "Player gets no debounce deadline" true
    (Option.is_none (Global_search_store.debounce_deadline m_player_typed.global_search));
  let _, player_cmds = tick ~now:(Clock.Mono.after_ms t0 500) m_player_typed in
  Alcotest.(check int) "Player emits 0 global search cmds" 0
    (List.length (global_search_cmds player_cmds))

(* ------------------------------------------------------------------------- *)
(* 2. Stale / out-of-order reply discard & epoch guard                       *)
(* ------------------------------------------------------------------------- *)

let test_stale_out_of_order_and_epoch_discard () =
  let m0 = base_model () in
  let m_open, _ = step ~now:t0 m0 (Msg.Key_event (char_key ~ctrl:true "k")) in
  (* Search 1: "alpha" *)
  let m1, _ = step ~now:t0 m_open (Msg.Paste_text "alpha") in
  let t1 = Clock.Mono.after_ms t0 200 in
  let m1_sent, cmds1 = tick ~now:t1 m1 in
  let epoch1, scope1, query1, _, gen1 =
    match global_search_cmds cmds1 with
    | [ x ] -> x
    | _ -> Alcotest.fail "expected gen1 search"
  in
  (* User immediately edits to "alphab" (Search 2) before Search 1 replies *)
  let m2, _ = step ~now:t1 m1_sent (Msg.Key_event (char_key "b")) in
  let t2 = Clock.Mono.after_ms t1 200 in
  let m2_sent, cmds2 = tick ~now:t2 m2 in
  let epoch2, scope2, query2, _, gen2 =
    match global_search_cmds cmds2 with
    | [ x ] -> x
    | _ -> Alcotest.fail "expected gen2 search"
  in
  Alcotest.(check bool) "gen2 > gen1" true (gen2 > gen1);
  (* Out-of-order reply for gen1 arrives first -> MUST be discarded *)
  let alpha_res = sample_all_hits_result ~query:"alpha" () in
  let m_after_stale, _ =
    step ~now:t2 m2_sent
      (Msg.Http_reply
         {
           epoch = epoch1;
           reply =
             Msg.Reply_global_search
               { scope = scope1; query = query1; generation = gen1; result = Ok alpha_res };
         })
  in
  Alcotest.(check bool) "stale gen1 reply does NOT settle active gen2 search" true
    (Global_search_store.is_waiting m_after_stale.global_search
     && Option.is_none (Global_search_store.active_settled m_after_stale.global_search));
  (* Current gen2 reply arrives -> accepted *)
  let alphab_res = sample_all_hits_result ~query:"alphab" () in
  let m_settled, _ =
    step ~now:t2 m_after_stale
      (Msg.Http_reply
         {
           epoch = epoch2;
           reply =
             Msg.Reply_global_search
               { scope = scope2; query = query2; generation = gen2; result = Ok alphab_res };
         })
  in
  (match Global_search_store.active_settled m_settled.global_search with
  | Some { outcome = Global_search_store.Settled_ok res; _ } ->
      Alcotest.(check string) "gen2 result settled" "alphab" res.query
  | Some _ | None -> Alcotest.fail "expected gen2 Settled_ok");
  (* Late duplicate gen1 reply after gen2 settled -> still discarded *)
  let m_still_gen2, _ =
    step ~now:t2 m_settled
      (Msg.Http_reply
         {
           epoch = epoch1;
           reply =
             Msg.Reply_global_search
               { scope = scope1; query = query1; generation = gen1; result = Ok alpha_res };
         })
  in
  (match Global_search_store.active_settled m_still_gen2.global_search with
  | Some { outcome = Global_search_store.Settled_ok res; _ } ->
      Alcotest.(check string) "late gen1 reply did not overwrite gen2" "alphab" res.query
  | Some _ | None -> Alcotest.fail "expected gen2 to remain settled");
  (* Stale epoch reply discarded *)
  let m_new_epoch = { m2_sent with epoch = Epoch.next m2_sent.epoch } in
  let m_after_old_epoch, _ =
    step ~now:t2 m_new_epoch
      (Msg.Http_reply
         {
           epoch = epoch2;
           reply =
             Msg.Reply_global_search
               { scope = scope2; query = query2; generation = gen2; result = Ok alphab_res };
         })
  in
  Alcotest.(check bool) "stale epoch reply discarded" true
    (Option.is_none (Global_search_store.active_settled m_after_old_epoch.global_search));
  (* Closing palette with Esc resets global_search so late replies are dropped *)
  let m_closed, _ =
    step ~now:t2 m2_sent (Msg.Key_event (mk_key Keymap.Input.Escape))
  in
  let m_after_close_reply, _ =
    step ~now:t2 m_closed
      (Msg.Http_reply
         {
           epoch = epoch2;
           reply =
             Msg.Reply_global_search
               { scope = scope2; query = query2; generation = gen2; result = Ok alphab_res };
         })
  in
  Alcotest.(check bool) "post-close late reply discarded" true
    (Option.is_none (Global_search_store.active_settled m_after_close_reply.global_search))

(* ------------------------------------------------------------------------- *)
(* 3. ID-pinned selection stability across async arrival & Backspace         *)
(* ------------------------------------------------------------------------- *)

let test_id_pinned_selection_across_async_and_backspace () =
  let m0 = base_model () in
  let m_open, _ = step ~now:t0 m0 (Msg.Key_event (char_key ~ctrl:true "k")) in
  (* Type 'a' (matches local entries AND schedules server search) *)
  let m_typed, _ = step ~now:t0 m_open (Msg.Key_event (char_key "a")) in
  let m_moved, _ = step ~now:t0 m_typed (Msg.Key_event (mk_key Keymap.Input.Down)) in
  let pinned_before =
    match List.nth_opt (Palette_search.palette_entries m_moved) m_moved.palette.selected with
    | Some e -> Palette_search.entry_id e
    | None -> Alcotest.fail "expected selected entry after Down"
  in
  Alcotest.(check (option string)) "Down pins entry_id" (Some pinned_before)
    m_moved.global_search.pinned_entry_id;
  let t1 = Clock.Mono.after_ms t0 200 in
  let m_sent, cmds = tick ~now:t1 m_moved in
  let epoch, scope, query, _, gen =
    match global_search_cmds cmds with
    | [ x ] -> x
    | _ -> Alcotest.fail "expected search cmd"
  in
  let res = sample_all_hits_result ~query () in
  let m_arrived, _ =
    step ~now:t1 m_sent
      (Msg.Http_reply
         {
           epoch;
           reply = Msg.Reply_global_search { scope; query; generation = gen; result = Ok res };
         })
  in
  let selected_after_async =
    match
      List.nth_opt (Palette_search.palette_entries m_arrived)
        m_arrived.palette.selected
    with
    | Some e -> Palette_search.entry_id e
    | None -> Alcotest.fail "expected selected entry after async reply"
  in
  Alcotest.(check string) "async Reply_global_search keeps ID-pinned selection"
    pinned_before selected_after_async;
  (* Pin onto a server-only FILE hit, then Backspace clears query -> pin drops cleanly *)
  let entries = Palette_search.palette_entries m_arrived in
  let file_idx =
    match
      List.find_index
        (fun (e : Palette_search.palette_entry) -> String.equal e.badge "FILE")
        entries
    with
    | Some i -> i
    | None -> Alcotest.fail "expected FILE hit in palette_entries"
  in
  let m_pinned_file = Palette_search.pin_current_selection ~selected:file_idx m_arrived in
  Alcotest.(check (option string)) "FILE hit ID pinned"
    (Some "file:repo-main:lib/search/global_search.ml:26")
    m_pinned_file.global_search.pinned_entry_id;
  let m_backspaced, _ =
    step ~now:t1 m_pinned_file (Msg.Key_event (mk_key Keymap.Input.Backspace))
  in
  Alcotest.(check int) "Backspace when pinned server hit disappears resets selected to 0"
    0 m_backspaced.palette.selected;
  Alcotest.(check (option string)) "dropped pin cleared (no resurrection)" None
    m_backspaced.global_search.pinned_entry_id

(* ------------------------------------------------------------------------- *)
(* 4. Honest partial-read UI & "찾아보지 않음" rendering                      *)
(* ------------------------------------------------------------------------- *)

let notice_texts m =
  Palette_search.pinned_notices m
  |> List.map (fun (n : Palette_search.notice) -> (n.tone, n.text))

let test_honest_unsearched_sandbox_and_degraded_rendering () =
  let m0 = base_model ~lang:Say.Lang_ko () in
  let m_open, _ = step ~now:t0 m0 (Msg.Key_event (char_key ~ctrl:true "k")) in
  let m_typed, _ = step ~now:t0 m_open (Msg.Paste_text ":file needle") in
  let t1 = Clock.Mono.after_ms t0 200 in
  let m_sent, cmds = tick ~now:t1 m_typed in
  let epoch, scope, query, _, gen =
    match global_search_cmds cmds with
    | [ x ] -> x
    | _ -> Alcotest.fail "expected :file search cmd"
  in
  let unsearched_res =
    make_result ~query
      ~buckets:
        [
          {
            scope = Wire_global_search.Scope_files;
            status = Wire_global_search.Bucket_unsearched;
            hit_count = 0;
            truncated = false;
            searched_root_count = 0;
            unsearched_sandbox_count = 1;
            hits = [];
          };
        ]
      ~degraded_buckets:
        [
          {
            scope = Wire_global_search.Scope_files;
            reason = Wire_global_search.Reason_sandbox_unsearched;
            message = "1 sandbox not searched";
          };
          {
            scope = Wire_global_search.Scope_files;
            reason = Wire_global_search.Reason_file_truncated;
            message = "1 file partially scanned";
          };
        ]
      ~unsearched_sandboxes:
        [
          {
            keeper = "microvm-stopped";
            backend = Wire_global_search.Sandbox_micro_vm;
            reason = Wire_global_search.Skip_stopped_vm_not_booted;
            message = "MicroVM sandbox not searched";
          };
        ]
      ()
  in
  let m_unsearched, _ =
    step ~now:t1 m_sent
      (Msg.Http_reply
         {
           epoch;
           reply =
             Msg.Reply_global_search
               { scope; query; generation = gen; result = Ok unsearched_res };
         })
  in
  let notices = notice_texts m_unsearched in
  Alcotest.(check bool) "renders 찾아보지 않음 warning with sandbox name" true
    (List.exists
       (fun (tone, text) ->
         tone = Palette_search.Notice_warning
         && Text_util.contains_ci ~needle:"찾아보지 않음" text
         && Text_util.contains_ci ~needle:"microvm-stopped" text)
       notices);
  Alcotest.(check bool) "does NOT pretend unsearched sandbox is 0 matches" false
    (List.exists
       (fun (_, text) ->
         Text_util.contains_ci ~needle:"일치하는 서버 검색 결과가 없습니다" text)
       notices);
  Alcotest.(check bool) "renders FILE_TRUNCATED degraded warning" true
    (List.exists
       (fun (tone, text) ->
         tone = Palette_search.Notice_warning
         && Text_util.contains_ci ~needle:"부분 검색" text)
       notices);
  (* Render actual Overlay_palette into Cell_grid and verify terminal output *)
  let cols, rows = (104, 26) in
  let grid = Cell_grid.create ~cols ~rows in
  let cache = Card.Cache.create () in
  Overlay_palette.render_palette grid ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:cols ~h:rows)
    ~theme:Theme.default ~model:m_unsearched;
  let rendered = grid_all_text grid in
  Alcotest.(check bool) "rendered palette cell grid contains 찾아보지 않음" true
    (Text_util.contains_ci ~needle:"찾아보지 않음" rendered);
  Alcotest.(check bool) "rendered palette cell grid names microvm-stopped" true
    (Text_util.contains_ci ~needle:"microvm-stopped" rendered);
  (* Contrast: genuine 0 matches (Bucket_ok, 0 unsearched sandboxes) *)
  let m_zero_typed, _ = step ~now:t1 m_open (Msg.Paste_text ":file nonexistent") in
  let t2 = Clock.Mono.after_ms t1 200 in
  let m_zero_sent, zero_cmds = tick ~now:t2 m_zero_typed in
  let z_epoch, z_scope, z_query, _, z_gen =
    match global_search_cmds zero_cmds with
    | [ x ] -> x
    | _ -> Alcotest.fail "expected zero-match search cmd"
  in
  let empty_ok_res =
    make_result ~query:z_query
      ~buckets:
        [
          {
            scope = Wire_global_search.Scope_files;
            status = Wire_global_search.Bucket_ok;
            hit_count = 0;
            truncated = false;
            searched_root_count = 1;
            unsearched_sandbox_count = 0;
            hits = [];
          };
        ]
      ()
  in
  let m_zero, _ =
    step ~now:t2 m_zero_sent
      (Msg.Http_reply
         {
           epoch = z_epoch;
           reply =
             Msg.Reply_global_search
               { scope = z_scope; query = z_query; generation = z_gen; result = Ok empty_ok_res };
         })
  in
  let zero_notices = notice_texts m_zero in
  Alcotest.(check bool) "genuine 0 matches shows no-matches notice" true
    (List.exists
       (fun (_, text) ->
         Text_util.contains_ci ~needle:"일치하는 서버 검색 결과가 없습니다" text)
       zero_notices);
  Alcotest.(check bool) "genuine 0 matches does NOT say 찾아보지 않음" false
    (List.exists
       (fun (_, text) -> Text_util.contains_ci ~needle:"찾아보지 않음" text)
       zero_notices);
  (* Retryable HTTP 503 error renders retryable Notice_error *)
  let m_err_typed, _ = step ~now:t2 m_open (Msg.Paste_text ":file errcase") in
  let t3 = Clock.Mono.after_ms t2 200 in
  let m_err_sent, err_cmds = tick ~now:t3 m_err_typed in
  let e_epoch, e_scope, e_query, _, e_gen =
    match global_search_cmds err_cmds with
    | [ x ] -> x
    | _ -> Alcotest.fail "expected error search cmd"
  in
  let err_503 =
    Msg.Http_error { status = 503; body = "search overloaded"; api_error = None }
  in
  let m_err, _ =
    step ~now:t3 m_err_sent
      (Msg.Http_reply
         {
           epoch = e_epoch;
           reply =
             Msg.Reply_global_search
               { scope = e_scope; query = e_query; generation = e_gen; result = Error err_503 };
         })
  in
  Alcotest.(check bool) "503 error renders retryable Notice_error" true
    (List.exists
       (fun (tone, text) ->
         tone = Palette_search.Notice_error
         && Text_util.contains_ci ~needle:"재시도 가능" text)
       (notice_texts m_err))

(* ------------------------------------------------------------------------- *)
(* 5. Selecting hits dispatches exact navigation for all 7 hit types         *)
(* ------------------------------------------------------------------------- *)

let test_hit_selection_navigates_all_seven_destinations () =
  let m0 = base_model () in
  let m_open, _ = step ~now:t0 m0 (Msg.Key_event (char_key ~ctrl:true "k")) in
  let m_typed, _ = step ~now:t0 m_open (Msg.Paste_text "aurora") in
  let t1 = Clock.Mono.after_ms t0 200 in
  let m_sent, cmds = tick ~now:t1 m_typed in
  let epoch, scope, query, _, gen =
    match global_search_cmds cmds with
    | [ x ] -> x
    | _ -> Alcotest.fail "expected search cmd"
  in
  let m_ready, _ =
    step ~now:t1 m_sent
      (Msg.Http_reply
         {
           epoch;
           reply =
             Msg.Reply_global_search
               {
                 scope;
                 query;
                 generation = gen;
                 result = Ok (sample_all_hits_result ~query ());
               };
         })
  in
  let choose_badge badge =
    let entries = Palette_search.palette_entries m_ready in
    let idx =
      match
        List.find_index
          (fun (e : Palette_search.palette_entry) ->
            Palette_search.equal_palette_section e.section
              Palette_search.Pal_sec_global_search
            && String.equal e.badge badge)
          entries
      with
      | Some i -> i
      | None -> Alcotest.fail ("missing global search entry with badge " ^ badge)
    in
    let m_sel = Palette_search.pin_current_selection ~selected:idx m_ready in
    step ~now:t1 m_sel (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  (* 1. Board post *)
  let m_post, post_cmds = choose_badge "POST" in
  Alcotest.(check bool) "POST navigates to Knowledge" true
    (Nav.equal_workspace m_post.nav.workspace Nav.Knowledge);
  Alcotest.(check bool) "POST fetches board thread post-1" true
    (has_get_path (Wire_board.board_post_path ~post_id:"post-1") post_cmds);
  (* 2. Board comment *)
  let m_cmt, cmt_cmds = choose_badge "CMT" in
  Alcotest.(check bool) "CMT navigates to Knowledge" true
    (Nav.equal_workspace m_cmt.nav.workspace Nav.Knowledge);
  Alcotest.(check bool) "CMT opens thread comments view" true
    (m_cmt.knowledge.thread_view = Knowledge_state.Thread_comments);
  Alcotest.(check (option string)) "CMT targets comment cmt-1" (Some "cmt-1")
    m_cmt.knowledge.thread_selected_comment;
  Alcotest.(check bool) "CMT fetches parent board thread post-1" true
    (has_get_path (Wire_board.board_post_path ~post_id:"post-1") cmt_cmds);
  (* 3. Wiki *)
  let m_wiki, _ = choose_badge "WIKI" in
  Alcotest.(check bool) "WIKI navigates to Knowledge" true
    (Nav.equal_workspace m_wiki.nav.workspace Nav.Knowledge);
  Alcotest.(check bool) "WIKI opens Wiki tab" true
    (Nav.equal_knowledge_tab m_wiki.knowledge.active_tab Nav.Knowledge_wiki);
  Alcotest.(check (option string)) "WIKI selects aurora-guide" (Some "aurora-guide")
    (Knowledge_documents_store.selected_wiki_slug m_wiki.knowledge);
  (* 4. Task (unloaded fallback filters Work > Tasks and triggers fetch) *)
  let m_task, _ = choose_badge "TASK" in
  Alcotest.(check bool) "TASK navigates to Work" true
    (Nav.equal_workspace m_task.nav.workspace Nav.Work);
  Alcotest.(check bool) "TASK opens Work_tasks" true
    (Nav.equal_work_tab m_task.work.active_tab Nav.Work_tasks);
  Alcotest.(check string) "TASK filters to task-42" "task-42"
    m_task.work.filter_query;
  (* 5. Goal (unloaded fallback filters Work > Pipeline and triggers fetch) *)
  let m_goal, _ = choose_badge "GOAL" in
  Alcotest.(check bool) "GOAL navigates to Work" true
    (Nav.equal_workspace m_goal.nav.workspace Nav.Work);
  Alcotest.(check bool) "GOAL opens Work_pipeline" true
    (Nav.equal_work_tab m_goal.work.active_tab Nav.Work_pipeline);
  Alcotest.(check string) "GOAL filters to goal-7" "goal-7"
    m_goal.work.filter_query;
  (* 6. File hit -> Infra > Code with Ws_repo, path, pending_jump_line=26, Get_workspace_file *)
  let forty_lines =
    String.concat "\n" (List.init 40 (fun i -> Printf.sprintf "line %d" (i + 1)))
  in
  let m_file, file_cmds = choose_badge "FILE" in
  Alcotest.(check bool) "FILE navigates to Infra" true
    (Nav.equal_workspace m_file.nav.workspace Nav.Infra);
  Alcotest.(check bool) "FILE opens Infra_code" true
    (Nav.equal_infra_tab m_file.infra.active_tab Nav.Infra_code);
  Alcotest.(check bool) "FILE sets Ws_repo repo-main" true
    (Wire_infra.equal_workspace_scope m_file.infra.code.scope
       (Wire_infra.Ws_repo "repo-main"));
  Alcotest.(check (option string)) "FILE sets active_file_path"
    (Some "lib/search/global_search.ml") m_file.infra.code.active_file_path;
  Alcotest.(check (option (pair string int))) "FILE sets pending_jump_line"
    (Some ("lib/search/global_search.ml", 26)) m_file.infra.code.pending_jump_line;
  Alcotest.(check bool) "FILE fetches workspace file" true
    (has_get_path
       (Wire_infra.workspace_file_path ~scope:(Wire_infra.Ws_repo "repo-main")
          ~path:"lib/search/global_search.ml" ())
       file_cmds);
  let m_file_loaded, _ =
    step ~now:t1 m_file
      (Msg.Http_reply
         {
           epoch = m_file.epoch;
           reply =
             Msg.Reply_workspace_file
               {
                 scope = Wire_infra.Ws_repo "repo-main";
                 path = "lib/search/global_search.ml";
                 result =
                   Ok
                     {
                       Wire_infra.path = "lib/search/global_search.ml";
                       content = forty_lines;
                       revision = "r1";
                     };
               };
         })
  in
  Alcotest.(check int) "FILE sets 0-based cursor line 25 once file loads" 25
    m_file_loaded.infra.code.file_cursor_line;
  Alcotest.(check int) "FILE sets 0-based scroll offset 25 once file loads" 25
    m_file_loaded.infra.code.file_scroll_offset;
  Alcotest.(check (option (pair string int))) "FILE clears pending_jump_line after apply"
    None m_file_loaded.infra.code.pending_jump_line;
  (* 7. Memo hit -> Infra > Code with memo_line=12 *)
  let m_memo, memo_cmds = choose_badge "MEMO" in
  Alcotest.(check bool) "MEMO navigates to Infra" true
    (Nav.equal_workspace m_memo.nav.workspace Nav.Infra);
  Alcotest.(check (option string)) "MEMO sets active_file_path"
    (Some "lib/ide_memo/ide_memo.ml") m_memo.infra.code.active_file_path;
  Alcotest.(check (option (pair string int))) "MEMO sets pending_jump_line"
    (Some ("lib/ide_memo/ide_memo.ml", 12)) m_memo.infra.code.pending_jump_line;
  Alcotest.(check bool) "MEMO fetches workspace file" true
    (has_get_path
       (Wire_infra.workspace_file_path ~scope:(Wire_infra.Ws_repo "repo-main")
          ~path:"lib/ide_memo/ide_memo.ml" ())
       memo_cmds);
  let m_memo_loaded, _ =
    step ~now:t1 m_memo
      (Msg.Http_reply
         {
           epoch = m_memo.epoch;
           reply =
             Msg.Reply_workspace_file
               {
                 scope = Wire_infra.Ws_repo "repo-main";
                 path = "lib/ide_memo/ide_memo.ml";
                 result =
                   Ok
                     {
                       Wire_infra.path = "lib/ide_memo/ide_memo.ml";
                       content = forty_lines;
                       revision = "r1";
                     };
               };
         })
  in
  Alcotest.(check int) "MEMO sets 0-based cursor line 11 once file loads" 11
    m_memo_loaded.infra.code.file_cursor_line;
  Alcotest.(check int) "MEMO sets 0-based scroll offset 11 once file loads" 11
    m_memo_loaded.infra.code.file_scroll_offset;
  Alcotest.(check (option (pair string int))) "MEMO clears pending_jump_line after apply"
    None m_memo_loaded.infra.code.pending_jump_line

(* ------------------------------------------------------------------------- *)
(* 6. Default single-repo fallback basename -> Ws_project when unloaded      *)
(* ------------------------------------------------------------------------- *)

let test_unloaded_repositories_default_workspace_fallback_uses_ws_project () =
  let mk_with_ws ~base_path =
    let m0 = base_model () in
    let ws : Wire_common.workspace_identity =
      {
        instance_id = Some "srv-1";
        base_path;
        masc_root = Filename.concat base_path ".masc";
        workspace_sha256 = None;
      }
    in
    {
      m0 with
      server_identity = { m0.server_identity with workspace = Some ws };
    }
  in
  let settle_file_and_memo ~base_path ~repository_id ~file_path ~memo_path =
    let m0 = mk_with_ws ~base_path in
    let m_open, _ = step ~now:t0 m0 (Msg.Key_event (char_key ~ctrl:true "k")) in
    let m_typed, _ = step ~now:t0 m_open (Msg.Paste_text "needle") in
    let t1 = Clock.Mono.after_ms t0 200 in
    let m_sent, cmds = tick ~now:t1 m_typed in
    let epoch, scope, query, _, gen =
      match global_search_cmds cmds with
      | [ x ] -> x
      | [] | _ :: _ :: _ -> Alcotest.fail "expected search cmd"
    in
    let res =
      make_result ~query
        ~buckets:
          [
            {
              scope = Wire_global_search.Scope_files;
              status = Wire_global_search.Bucket_ok;
              hit_count = 1;
              truncated = false;
              searched_root_count = 1;
              unsearched_sandbox_count = 0;
              hits =
                [
                  Wire_global_search.Hit_file
                    {
                      repository_id;
                      repository_name = repository_id;
                      path = file_path;
                      matched_line = Some 18;
                      snippet = "let needle = 1";
                      match_kind = Wire_global_search.Match_content;
                    };
                ];
            };
            {
              scope = Wire_global_search.Scope_memos;
              status = Wire_global_search.Bucket_ok;
              hit_count = 1;
              truncated = false;
              searched_root_count = 1;
              unsearched_sandbox_count = 0;
              hits =
                [
                  Wire_global_search.Hit_memo
                    {
                      repository_id;
                      repository_name = repository_id;
                      path = memo_path;
                      memo_line = 9;
                      author = "alice";
                      kind = Wire_global_search.Memo_comment;
                      text = "needle memo";
                    };
                ];
            };
          ]
        ()
    in
    let m_ready, _ =
      step ~now:t1 m_sent
        (Msg.Http_reply
           {
             epoch;
             reply =
               Msg.Reply_global_search
                 { scope; query; generation = gen; result = Ok res };
           })
    in
    let pick badge =
      let entries = Palette_search.palette_entries m_ready in
      let idx =
        match
          List.find_index
            (fun (e : Palette_search.palette_entry) ->
              Palette_search.equal_palette_section e.section
                Palette_search.Pal_sec_global_search
              && String.equal e.badge badge)
            entries
        with
        | Some i -> i
        | None -> Alcotest.fail ("missing badge " ^ badge)
      in
      let m_sel = Palette_search.pin_current_selection ~selected:idx m_ready in
      step ~now:t1 m_sel (Msg.Key_event (mk_key Keymap.Input.Enter))
    in
    (pick "FILE", pick "MEMO")
  in
  (* Single-repo checkout '/Users/dev/masc' with unloaded m.infra.repositories ->
     repository_id="masc" MUST map to Ws_project (not Ws_repo "masc" 404). *)
  let (m_file, file_cmds), (m_memo, memo_cmds) =
    settle_file_and_memo ~base_path:"/Users/dev/masc" ~repository_id:"masc"
      ~file_path:"lib/search/global_search.ml" ~memo_path:"lib/ide_memo/ide_memo.ml"
  in
  Alcotest.(check bool) "unloaded repos + workspace basename FILE -> Ws_project" true
    (Wire_infra.equal_workspace_scope m_file.infra.code.scope Wire_infra.Ws_project);
  Alcotest.(check bool) "FILE fetches Ws_project workspace file path" true
    (has_get_path
       (Wire_infra.workspace_file_path ~scope:Wire_infra.Ws_project
          ~path:"lib/search/global_search.ml" ())
       file_cmds);
  Alcotest.(check bool) "unloaded repos + workspace basename MEMO -> Ws_project" true
    (Wire_infra.equal_workspace_scope m_memo.infra.code.scope Wire_infra.Ws_project);
  Alcotest.(check bool) "MEMO fetches Ws_project workspace file path" true
    (has_get_path
       (Wire_infra.workspace_file_path ~scope:Wire_infra.Ws_project
          ~path:"lib/ide_memo/ide_memo.ml" ())
       memo_cmds);
  (* Root '/' workspace falls back to repository_id="workspace" -> Ws_project *)
  let (m_root_file, _), _ =
    settle_file_and_memo ~base_path:"/" ~repository_id:"workspace"
      ~file_path:"README.md" ~memo_path:"README.md"
  in
  Alcotest.(check bool) "root '/' fallback id 'workspace' -> Ws_project" true
    (Wire_infra.equal_workspace_scope m_root_file.infra.code.scope Wire_infra.Ws_project);
  (* Distinct repository_id != workspace basename stays Ws_repo *)
  let (m_subrepo_file, _), _ =
    settle_file_and_memo ~base_path:"/Users/dev/masc" ~repository_id:"repo-sub"
      ~file_path:"src/main.ml" ~memo_path:"src/main.ml"
  in
  Alcotest.(check bool) "distinct repo_id keeps Ws_repo" true
    (Wire_infra.equal_workspace_scope m_subrepo_file.infra.code.scope
       (Wire_infra.Ws_repo "repo-sub"))

(* ------------------------------------------------------------------------- *)
(* 7. RBAC demotion & identity switch purge settled global_search state      *)
(* ------------------------------------------------------------------------- *)

let test_rbac_demotion_and_identity_switch_purge_global_search () =
  let m0 = base_model ~auth_session:Rbac.admin_session ~lang:Say.Lang_ko () in
  let m_open, _ = step ~now:t0 m0 (Msg.Key_event (char_key ~ctrl:true "k")) in
  let m_typed, _ = step ~now:t0 m_open (Msg.Paste_text ":file secret") in
  let t1 = Clock.Mono.after_ms t0 200 in
  let m_sent, cmds = tick ~now:t1 m_typed in
  let epoch, scope, query, _, gen =
    match global_search_cmds cmds with
    | [ x ] -> x
    | [] | _ :: _ :: _ -> Alcotest.fail "expected :file search cmd"
  in
  let sensitive_res =
    make_result ~query
      ~buckets:
        [
          {
            scope = Wire_global_search.Scope_files;
            status = Wire_global_search.Bucket_unsearched;
            hit_count = 1;
            truncated = false;
            searched_root_count = 1;
            unsearched_sandbox_count = 1;
            hits =
              [
                Wire_global_search.Hit_file
                  {
                    repository_id = "repo-main";
                    repository_name = "MASC";
                    path = "lib/private_secret.ml";
                    matched_line = Some 7;
                    snippet = "let secret_note = 1";
                    match_kind = Wire_global_search.Match_content;
                  };
              ];
          };
        ]
      ~unsearched_sandboxes:
        [
          {
            keeper = "alice-private-keeper";
            backend = Wire_global_search.Sandbox_micro_vm;
            reason = Wire_global_search.Skip_stopped_vm_not_booted;
            message = "MicroVM sandbox not searched";
          };
        ]
      ()
  in
  let m_settled, _ =
    step ~now:t1 m_sent
      (Msg.Http_reply
         {
           epoch;
           reply =
             Msg.Reply_global_search
               { scope; query; generation = gen; result = Ok sensitive_res };
         })
  in
  let has_global_entry m =
    List.exists
      (fun (e : Palette_search.palette_entry) ->
        Palette_search.equal_palette_section e.section
          Palette_search.Pal_sec_global_search)
      (Palette_search.palette_entries m)
  in
  Alcotest.(check bool) "admin sees settled file hit before transition" true
    (has_global_entry m_settled);
  Alcotest.(check bool) "admin sees private sandbox notice before transition" true
    (List.exists
       (fun (_, text) -> Text_util.contains_ci ~needle:"alice-private-keeper" text)
       (notice_texts m_settled));
  (* 7a. Demotion to Player purges settled hits & notices even with Palette open *)
  let m_player, _ =
    Update_session.apply_auth_session_transition ~now:t1
      ~next_session:Rbac.player_session m_settled
  in
  Alcotest.(check bool) "Player demotion clears active_settled" true
    (Option.is_none (Global_search_store.active_settled m_player.global_search));
  Alcotest.(check bool) "Player demotion hides all global search entries" false
    (has_global_entry m_player);
  Alcotest.(check int) "Player demotion hides all global search notices" 0
    (List.length (notice_texts m_player));
  (* 7b. Defense-in-depth render gate: even unpurged global_search never renders for Player *)
  let m_player_unpurged = { m_settled with auth_session = Rbac.player_session } in
  Alcotest.(check bool) "render gate blocks global search entries for Player" false
    (has_global_entry m_player_unpurged);
  Alcotest.(check int) "render gate blocks notices & sandbox names for Player" 0
    (List.length (notice_texts m_player_unpurged));
  (* 7c. Identity switch to another Admin purges prior user's Direct/sandbox results *)
  let other_admin =
    Rbac.Signed_in
      {
        principal = { kind = Rbac.Human; id = "other-admin" };
        role = Rbac.Admin;
        binding = { kind = Rbac.Session; id = "sess-other-admin" };
        auth_methods = Rbac.default_auth_methods;
      }
  in
  let m_switched, _ =
    Update_session.apply_auth_session_transition ~now:t1
      ~next_session:other_admin m_settled
  in
  Alcotest.(check bool) "identity switch clears prior user's active_settled" true
    (Option.is_none (Global_search_store.active_settled m_switched.global_search));
  Alcotest.(check bool) "identity switch hides prior user's global search entries" false
    (has_global_entry m_switched);
  Alcotest.(check bool) "identity switch hides prior user's private sandbox name" false
    (List.exists
       (fun (_, text) -> Text_util.contains_ci ~needle:"alice-private-keeper" text)
       (notice_texts m_switched));
  (* 7d. Same-person demotion (Admin -> Worker, changed=false, demoted=true) also clears *)
  let same_person_worker =
    Rbac.Signed_in
      {
        principal = { kind = Rbac.Human; id = "operator-admin" };
        role = Rbac.Worker;
        binding = { kind = Rbac.Session; id = "ses-admin" };
        auth_methods = Rbac.default_auth_methods;
      }
  in
  let m_worker, _ =
    Update_session.apply_auth_session_transition ~now:t1
      ~next_session:same_person_worker m_settled
  in
  Alcotest.(check bool) "same-person Admin -> Worker demotion clears settled results" true
    (Option.is_none (Global_search_store.active_settled m_worker.global_search));
  (* Late reply from pre-transition epoch/generation is dropped *)
  let m_after_late, _ =
    step ~now:t1 m_switched
      (Msg.Http_reply
         {
           epoch;
           reply =
             Msg.Reply_global_search
               { scope; query; generation = gen; result = Ok sensitive_res };
         })
  in
  Alcotest.(check bool) "late pre-switch reply cannot repopulate global_search" true
    (Option.is_none (Global_search_store.active_settled m_after_late.global_search))

(* ------------------------------------------------------------------------- *)
(* 8. Comment dive post-reply & already-open honesty (no wrong comment /     *)
(*    false "댓글 없음" on truncated or deleted comments)                     *)
(* ------------------------------------------------------------------------- *)

let mk_board_post ~id ~comment_count : Wire_board.board_post =
  {
    id;
    node_id = "BoardPost:" ^ id;
    title = "Aurora thread " ^ id;
    body = "Main post body";
    author = "alice";
    hearth = Some "ops";
    post_kind = None;
    visibility = None;
    created_at_unix = 1_700_000_000.0;
    updated_at_unix = None;
    score = 5;
    comment_count;
    author_karma = Observed.unreported;
    line = None;
    extras = None;
    pinned = false;
    attachments = [];
    typed_media = [];
  }

let mk_board_comment ~id ~body : Wire_board.board_comment =
  {
    id;
    parent_id = None;
    author = "bob";
    author_karma = Observed.unreported;
    body;
    audience_label = None;
    created_at_unix = 1_700_000_100.0;
    score = 2;
    attachments = [];
  }

let render_board_text (m : Model.t) =
  let cols, rows = (120, 32) in
  let grid = Cell_grid.create ~cols ~rows in
  let cache = Card.Cache.create () in
  Knowledge_board_view.render_board ~model:m ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:cols ~h:rows)
    ~theme:Theme.default ~bp:Layout.Standard grid;
  grid_all_text grid

let test_comment_dive_post_reply_and_missing_comment_honesty () =
  let dive_into_comment ~base_m ~post_id ~comment_id =
    let m_open, _ = step ~now:t0 base_m (Msg.Key_event (char_key ~ctrl:true "k")) in
    let m_typed, _ = step ~now:t0 m_open (Msg.Paste_text "#aurora") in
    let t1 = Clock.Mono.after_ms t0 200 in
    let m_sent, cmds = tick ~now:t1 m_typed in
    let epoch, scope, query, _, gen =
      match global_search_cmds cmds with
      | [ x ] -> x
      | [] | _ :: _ :: _ -> Alcotest.fail "expected #aurora search cmd"
    in
    let res =
      make_result ~query
        ~buckets:
          [
            {
              scope = Wire_global_search.Scope_board_comments;
              status = Wire_global_search.Bucket_ok;
              hit_count = 1;
              truncated = false;
              searched_root_count = 1;
              unsearched_sandbox_count = 0;
              hits =
                [
                  Wire_global_search.Hit_board_comment
                    {
                      node_id = "BoardComment:" ^ comment_id;
                      comment_id;
                      post_id;
                      post_title = "Aurora thread " ^ post_id;
                      offset = 0;
                      author = "bob";
                      snippet = "Target comment snippet";
                      created_at = "2026-12-31T01:00:00Z";
                    };
                ];
            };
          ]
        ()
    in
    let m_ready, _ =
      step ~now:t1 m_sent
        (Msg.Http_reply
           {
             epoch;
             reply =
               Msg.Reply_global_search
                 { scope; query; generation = gen; result = Ok res };
           })
    in
    let m_jumped, jump_cmds =
      step ~now:t1 m_ready (Msg.Key_event (mk_key Keymap.Input.Enter))
    in
    (t1, m_jumped, jump_cmds)
  in
  let c1 = mk_board_comment ~id:"cmt-1" ~body:"FIRST_COMMENT_BODY" in
  let c2 = mk_board_comment ~id:"cmt-2" ~body:"SECOND_COMMENT_BODY" in
  (* 8a. Unloaded post -> reply contains target cmt-2 -> renders cmt-2 body *)
  let t1, m_found_jump, _ =
    dive_into_comment ~base_m:(base_model ()) ~post_id:"post-1" ~comment_id:"cmt-2"
  in
  let post_2 = mk_board_post ~id:"post-1" ~comment_count:2 in
  let m_found, _ =
    step ~now:t1 m_found_jump
      (Msg.Http_reply
         {
           epoch = m_found_jump.epoch;
           reply = Msg.Reply_board_thread { post_id = "post-1"; result = Ok (post_2, [ c1; c2 ]) };
         })
  in
  (match Knowledge_board_store.selected_thread_comment_at ~post_id:"post-1" m_found.knowledge with
  | Some (_, tc) ->
      Alcotest.(check string) "post-reply lands on exact cmt-2" "cmt-2" tc.comment.id
  | None -> Alcotest.fail "expected cmt-2 to be selected after Reply_board_thread");
  let found_screen = render_board_text m_found in
  Alcotest.(check bool) "rendered board shows exact cmt-2 body" true
    (Text_util.contains_ci ~needle:"SECOND_COMMENT_BODY" found_screen);
  (* 8b. Unloaded post with >100 comments -> target cmt-old absent from reply ->
     honest notice, NOT comment #1 and NOT "댓글 없음" *)
  let t1, m_old_jump, _ =
    dive_into_comment ~base_m:(base_model ()) ~post_id:"post-1" ~comment_id:"cmt-old"
  in
  let post_150 = mk_board_post ~id:"post-1" ~comment_count:150 in
  let m_old_replied, _ =
    step ~now:t1 m_old_jump
      (Msg.Http_reply
         {
           epoch = m_old_jump.epoch;
           reply =
             Msg.Reply_board_thread { post_id = "post-1"; result = Ok (post_150, [ c1; c2 ]) };
         })
  in
  Alcotest.(check bool) "absent older comment does NOT silently select comment #1" true
    (Option.is_none
       (Knowledge_board_store.selected_thread_comment_at ~post_id:"post-1"
          m_old_replied.knowledge));
  let old_screen = render_board_text m_old_replied in
  Alcotest.(check bool) "absent older comment renders honest missing notice" true
    (Text_util.contains_ci ~needle:"찾은 댓글을 불러오지 못했습니다" old_screen);
  Alcotest.(check bool) "absent older comment does NOT claim 댓글 없음" false
    (Text_util.contains_ci ~needle:"댓글 없음" old_screen);
  Alcotest.(check bool) "absent older comment does NOT silently show FIRST_COMMENT_BODY" false
    (Text_util.contains_ci ~needle:"FIRST_COMMENT_BODY" old_screen);
  (* Stepping with > clears missing state and browses loaded comments *)
  let m_stepped =
    {
      m_old_replied with
      knowledge =
        Knowledge_board_store.step_thread_comment ~post_id:"post-1" ~delta:1
          m_old_replied.knowledge;
    }
  in
  (match Knowledge_board_store.selected_thread_comment_at ~post_id:"post-1" m_stepped.knowledge with
  | Some (_, tc) -> Alcotest.(check string) "step clears missing jump and shows cmt-1" "cmt-1" tc.comment.id
  | None -> Alcotest.fail "expected step_thread_comment to recover into loaded comments");
  (* 8c. Already freshly open thread lacking deleted cmt-deleted -> re-fetches,
     shows loading (NOT "댓글 없음"), and after reply renders honest missing notice *)
  let t1, m_already_jump, already_cmds =
    dive_into_comment ~base_m:m_found ~post_id:"post-1" ~comment_id:"cmt-deleted"
  in
  Alcotest.(check bool) "already-open post re-fetches thread for missing comment" true
    (has_get_path (Wire_board.board_post_path ~post_id:"post-1") already_cmds);
  let pending_screen = render_board_text m_already_jump in
  Alcotest.(check bool) "already-open post shows loading notice instead of 댓글 없음" true
    (Text_util.contains_ci ~needle:"찾은 댓글을 불러오는 중" pending_screen);
  Alcotest.(check bool) "already-open post does NOT show 댓글 없음 while fetching" false
    (Text_util.contains_ci ~needle:"댓글 없음" pending_screen);
  let m_deleted_replied, _ =
    step ~now:t1 m_already_jump
      (Msg.Http_reply
         {
           epoch = m_already_jump.epoch;
           reply = Msg.Reply_board_thread { post_id = "post-1"; result = Ok (post_2, [ c1; c2 ]) };
         })
  in
  let deleted_screen = render_board_text m_deleted_replied in
  Alcotest.(check bool) "deleted comment renders honest missing notice after reply" true
    (Text_util.contains_ci ~needle:"찾은 댓글을 불러오지 못했습니다" deleted_screen);
  Alcotest.(check bool) "deleted comment does NOT claim 댓글 없음" false
    (Text_util.contains_ci ~needle:"댓글 없음" deleted_screen)

(* ------------------------------------------------------------------------- *)
(* 9. Pinned notices stay visible above >viewport hits (16 & 36 rows) +      *)
(*    Enter while waiting keeps palette open                                 *)
(* ------------------------------------------------------------------------- *)

let test_pinned_notices_visible_when_hits_exceed_viewport () =
  let m0 = base_model ~lang:Say.Lang_ko () in
  let m_open, _ = step ~now:t0 m0 (Msg.Key_event (char_key ~ctrl:true "k")) in
  let m_typed, _ = step ~now:t0 m_open (Msg.Paste_text ":file overflow") in
  let t1 = Clock.Mono.after_ms t0 200 in
  let m_sent, cmds = tick ~now:t1 m_typed in
  (* P3 #2: Enter while waiting keeps palette open and preserves query *)
  let m_enter_waiting, _ =
    step ~now:t1 m_sent (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter while scoped search is waiting keeps Palette open" true
    (Option.equal Nav.equal_overlay m_enter_waiting.nav.overlay (Some Nav.Palette));
  Alcotest.(check string) "Enter while waiting preserves typed query" ":file overflow"
    m_enter_waiting.palette.query;
  let epoch, scope, query, _, gen =
    match global_search_cmds cmds with
    | [ x ] -> x
    | [] | _ :: _ :: _ -> Alcotest.fail "expected :file overflow search cmd"
  in
  let eight_files =
    List.init 8 (fun i ->
        Wire_global_search.Hit_file
          {
            repository_id = "repo-main";
            repository_name = "MASC";
            path = Printf.sprintf "lib/file_%02d.ml" (i + 1);
            matched_line = Some (10 + i);
            snippet = "let overflow = true";
            match_kind = Wire_global_search.Match_content;
          })
  in
  let res_8 =
    make_result ~query
      ~buckets:
        [
          {
            scope = Wire_global_search.Scope_files;
            status = Wire_global_search.Bucket_truncated;
            hit_count = 8;
            truncated = true;
            searched_root_count = 1;
            unsearched_sandbox_count = 1;
            hits = eight_files;
          };
        ]
      ~degraded_buckets:
        [
          {
            scope = Wire_global_search.Scope_files;
            reason = Wire_global_search.Reason_file_truncated;
            message = "truncated";
          };
        ]
      ~unsearched_sandboxes:
        [
          {
            keeper = "microvm-stopped";
            backend = Wire_global_search.Sandbox_micro_vm;
            reason = Wire_global_search.Skip_stopped_vm_not_booted;
            message = "stopped";
          };
        ]
      ()
  in
  let m_ready, _ =
    step ~now:t1 m_sent
      (Msg.Http_reply
         {
           epoch;
           reply =
             Msg.Reply_global_search
               { scope; query; generation = gen; result = Ok res_8 };
         })
  in
  (* 16-row terminal: 8 hits exceed modal list height; notices stay pinned at top
     both at selection 0 AND after scrolling to the last hit with End! *)
  let m_16 = { m_ready with viewport = { Model.cols = 96; rows = 16 } } in
  let m_16_end, _ = step ~now:t1 m_16 (Msg.Key_event (mk_key Keymap.Input.End)) in
  List.iter
    (fun (label, m_view) ->
      let grid = Cell_grid.create ~cols:96 ~rows:16 in
      let cache = Card.Cache.create () in
      Overlay_palette.render_palette grid ~cache
        ~rect:(Rect.make ~x:0 ~y:0 ~w:96 ~h:16)
        ~theme:Theme.default ~model:m_view;
      let text = grid_all_text grid in
      Alcotest.(check bool) (label ^ ": 찾아보지 않음 visible in 16-row terminal") true
        (Text_util.contains_ci ~needle:"찾아보지 않음" text);
      Alcotest.(check bool) (label ^ ": microvm-stopped visible in 16-row terminal") true
        (Text_util.contains_ci ~needle:"microvm-stopped" text);
      Alcotest.(check bool) (label ^ ": 부분 검색 경고 visible in 16-row terminal") true
        (Text_util.contains_ci ~needle:"부분 검색 경고" text))
    [ ("top", m_16); ("end", m_16_end) ];
  (* 36-row terminal with :work 16 hits (8 tasks + 8 goals) + TIMEOUT warning *)
  let m_work_typed, _ = step ~now:t1 m_open (Msg.Paste_text ":work sprint") in
  let t2 = Clock.Mono.after_ms t1 200 in
  let m_work_sent, work_cmds = tick ~now:t2 m_work_typed in
  let w_epoch, w_scope, w_query, _, w_gen =
    match global_search_cmds work_cmds with
    | [ x ] -> x
    | [] | _ :: _ :: _ -> Alcotest.fail "expected :work sprint search cmd"
  in
  let eight_tasks =
    List.init 8 (fun i ->
        Wire_global_search.Hit_task
          {
            node_id = Printf.sprintf "Task:t-%d" i;
            task_id = Printf.sprintf "t-%d" i;
            title = Printf.sprintf "Sprint task %d" i;
            snippet = "sprint";
            status = Wire_global_search.Task_todo;
            priority = 2;
            assignee = None;
            updated_at = "2026-12-31T00:00:00Z";
          })
  in
  let eight_goals =
    List.init 8 (fun i ->
        Wire_global_search.Hit_goal
          {
            node_id = Printf.sprintf "Goal:g-%d" i;
            goal_id = Printf.sprintf "g-%d" i;
            title = Printf.sprintf "Sprint goal %d" i;
            snippet = "sprint";
            phase = Wire_global_search.Goal_executing;
            priority = 1;
            updated_at = "2026-12-31T00:00:00Z";
          })
  in
  let work_res =
    make_result ~query:w_query
      ~buckets:
        [
          {
            scope = Wire_global_search.Scope_tasks;
            status = Wire_global_search.Bucket_ok;
            hit_count = 8;
            truncated = false;
            searched_root_count = 1;
            unsearched_sandbox_count = 0;
            hits = eight_tasks;
          };
          {
            scope = Wire_global_search.Scope_goals;
            status = Wire_global_search.Bucket_degraded;
            hit_count = 8;
            truncated = false;
            searched_root_count = 1;
            unsearched_sandbox_count = 0;
            hits = eight_goals;
          };
        ]
      ~degraded_buckets:
        [
          {
            scope = Wire_global_search.Scope_goals;
            reason = Wire_global_search.Reason_timeout;
            message = "timed out";
          };
        ]
      ()
  in
  let m_work_ready, _ =
    step ~now:t2 m_work_sent
      (Msg.Http_reply
         {
           epoch = w_epoch;
           reply =
             Msg.Reply_global_search
               { scope = w_scope; query = w_query; generation = w_gen; result = Ok work_res };
         })
  in
  let grid36 = Cell_grid.create ~cols:110 ~rows:36 in
  let cache36 = Card.Cache.create () in
  Overlay_palette.render_palette grid36 ~cache:cache36
    ~rect:(Rect.make ~x:0 ~y:0 ~w:110 ~h:36)
    ~theme:Theme.default ~model:m_work_ready;
  let text36 = grid_all_text grid36 in
  Alcotest.(check bool) "36-row :work 16-hit palette keeps TIMEOUT warning pinned on screen" true
    (Text_util.contains_ci ~needle:"부분 검색 경고" text36
     && Text_util.contains_ci ~needle:"시간 초과" text36)

(* ------------------------------------------------------------------------- *)
(* 10. Auto-re-dispatch & honest waiting notice on login check, role change, *)
(*     and epoch bump / workspace mismatch                                   *)
(* ------------------------------------------------------------------------- *)

let render_palette_text (m : Model.t) =
  let cols, rows = (104, 26) in
  let grid = Cell_grid.create ~cols ~rows in
  let cache = Card.Cache.create () in
  Overlay_palette.render_palette grid ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:cols ~h:rows)
    ~theme:Theme.default ~model:m;
  grid_all_text grid

let test_auto_redispatch_after_login_check_role_change_and_epoch_bump () =
  (* 10a. Typing ':file authready' during Probing_identity shows honest session-check
     notice (never "일치하는 항목이 없습니다.") and auto-dispatches once whoami succeeds *)
  let probing = Rbac.Probing_identity { auth_methods = Rbac.default_auth_methods } in
  let m_probe0 = base_model ~auth_session:probing ~lang:Say.Lang_ko () in
  let m_probe_open, _ = step ~now:t0 m_probe0 (Msg.Key_event (char_key ~ctrl:true "k")) in
  let m_probe_typed, _ = step ~now:t0 m_probe_open (Msg.Paste_text ":file authready") in
  let _, probe_tick_cmds = tick ~now:(Clock.Mono.after_ms t0 500) m_probe_typed in
  Alcotest.(check int) "typing during login check emits 0 search cmds" 0
    (List.length (global_search_cmds probe_tick_cmds));
  let probe_screen = render_palette_text m_probe_typed in
  Alcotest.(check bool) "login check shows session-waiting notice" true
    (Text_util.contains_ci ~needle:"세션 확인 중" probe_screen);
  Alcotest.(check bool) "login check does NOT falsely say 일치하는 항목이 없습니다" false
    (Text_util.contains_ci ~needle:"일치하는 항목이 없습니다" probe_screen);
  let admin_whoami : Wire_common.auth_whoami =
    {
      principal = { kind = Rbac.Human; id = "operator-admin" };
      role = Rbac.Admin;
      binding = { kind = Rbac.Session; id = "ses-admin" };
    }
  in
  let m_authed, authed_cmds =
    step ~now:(Clock.Mono.after_ms t0 600) m_probe_typed
      (Msg.Http_reply
         { epoch = m_probe_typed.epoch; reply = Msg.Reply_auth_whoami (Ok admin_whoami) })
  in
  (match global_search_cmds authed_cmds with
  | [ (ep, scope, query, _, _) ] ->
      Alcotest.(check bool) "auth completion dispatches on current epoch" true
        (Epoch.equal ep m_authed.epoch);
      Alcotest.(check bool) "auth completion keeps Filter_files" true
        (Wire_global_search.equal_scope_filter scope Wire_global_search.Filter_files);
      Alcotest.(check string) "auth completion keeps query" "authready" query
  | [] | _ :: _ :: _ ->
      Alcotest.fail "expected auto-dispatched Get_global_search after login completes");
  let authed_screen = render_palette_text m_authed in
  Alcotest.(check bool) "after auth completion palette shows searching notice" true
    (Text_util.contains_ci ~needle:"서버 통합 검색 중" authed_screen);
  (* 10b. Role transition Admin -> Worker via Reply_auth_whoami while palette open:
     purges old results AND auto-re-dispatches under new epoch *)
  let m_settled, _ =
    match global_search_cmds authed_cmds with
    | [ (ep, scope, query, _, gen) ] ->
        step ~now:(Clock.Mono.after_ms t0 700) m_authed
          (Msg.Http_reply
             {
               epoch = ep;
               reply =
                 Msg.Reply_global_search
                   {
                     scope;
                     query;
                     generation = gen;
                     result = Ok (sample_all_hits_result ~query ());
                   };
             })
    | [] | _ :: _ :: _ -> Alcotest.fail "unreachable"
  in
  let worker_whoami : Wire_common.auth_whoami =
    {
      principal = { kind = Rbac.Human; id = "operator-admin" };
      role = Rbac.Worker;
      binding = { kind = Rbac.Session; id = "ses-admin" };
    }
  in
  let m_role_changed, role_cmds =
    step ~now:(Clock.Mono.after_ms t0 800) m_settled
      (Msg.Http_reply
         { epoch = m_settled.epoch; reply = Msg.Reply_auth_whoami (Ok worker_whoami) })
  in
  Alcotest.(check bool) "role change clears old settled hits" true
    (Option.is_none (Global_search_store.active_settled m_role_changed.global_search));
  (match global_search_cmds role_cmds with
  | [ (ep, scope, query, _, _) ] ->
      Alcotest.(check bool) "role change re-dispatches under new epoch" true
        (Epoch.equal ep m_role_changed.epoch
         && not (Epoch.equal ep m_settled.epoch));
      Alcotest.(check bool) "role change re-dispatches Filter_files" true
        (Wire_global_search.equal_scope_filter scope Wire_global_search.Filter_files);
      Alcotest.(check string) "role change re-dispatches authready" "authready" query
  | [] | _ :: _ :: _ ->
      Alcotest.fail "expected auto-re-dispatched Get_global_search on role transition");
  let role_screen = render_palette_text m_role_changed in
  Alcotest.(check bool) "role transition shows searching notice (never empty)" true
    (Text_util.contains_ci ~needle:"서버 통합 검색 중" role_screen);
  Alcotest.(check bool) "role transition never falsely says 일치하는 항목이 없습니다" false
    (Text_util.contains_ci ~needle:"일치하는 항목이 없습니다" role_screen);
  (* 10c. Epoch bump via Workspace_mismatch: shows waiting-for-session notice while
     re-handshaking (never "일치하는 항목이 없습니다.") and auto-re-dispatches once ready *)
  let mismatch =
    Msg.Workspace_mismatch
      {
        expected_instance = Some "srv-1";
        observed_instance = Some "srv-2";
        observed_workspace_sha256 = None;
        message = "restarted";
      }
  in
  let ep_before, gen_before =
    match global_search_cmds role_cmds with
    | [ (ep, _, _, _, gen) ] -> (ep, gen)
    | [] | _ :: _ :: _ -> Alcotest.fail "expected role search cmd"
  in
  let m_restarting, _ =
    step ~now:(Clock.Mono.after_ms t0 900) m_role_changed
      (Msg.Http_reply
         {
           epoch = ep_before;
           reply =
             Msg.Reply_global_search
               {
                 scope = Wire_global_search.Filter_files;
                 query = "authready";
                 generation = gen_before;
                 result = Error mismatch;
               };
         })
  in
  let restarting_screen = render_palette_text m_restarting in
  Alcotest.(check bool) "workspace mismatch re-handshake shows session-waiting notice" true
    (Text_util.contains_ci ~needle:"세션 확인 중" restarting_screen);
  Alcotest.(check bool) "workspace mismatch never falsely says 일치하는 항목이 없습니다" false
    (Text_util.contains_ci ~needle:"일치하는 항목이 없습니다" restarting_screen);
  let m_recovered, recovered_cmds =
    step ~now:(Clock.Mono.after_ms t0 1000) m_restarting
      (Msg.Http_reply
         { epoch = m_restarting.epoch; reply = Msg.Reply_auth_whoami (Ok worker_whoami) })
  in
  (match global_search_cmds recovered_cmds with
  | [ (ep, _, query, _, _) ] ->
      Alcotest.(check bool) "post-restart recovery re-dispatches on recovered epoch" true
        (Epoch.equal ep m_recovered.epoch);
      Alcotest.(check string) "post-restart recovery preserves query" "authready" query
  | [] | _ :: _ :: _ ->
      Alcotest.fail "expected auto-re-dispatch after workspace mismatch recovery")

let () =
  Alcotest.run "palette_global_search"
    [
      ( "palette_global_search",
        [
          Alcotest.test_case "empty open = 0 fetch, prefix scoping, debounce, RBAC"
            `Quick test_empty_open_zero_fetch_prefixes_and_debounce;
          Alcotest.test_case "stale out-of-order replies, epoch change, and Esc reset"
            `Quick test_stale_out_of_order_and_epoch_discard;
          Alcotest.test_case "ID-pinned selection across async arrival and Backspace"
            `Quick test_id_pinned_selection_across_async_and_backspace;
          Alcotest.test_case "honest unsearched sandbox (찾아보지 않음) & degraded rendering"
            `Quick test_honest_unsearched_sandbox_and_degraded_rendering;
          Alcotest.test_case "hit selection dispatches exact navigation for all 7 hit types"
            `Quick test_hit_selection_navigates_all_seven_destinations;
          Alcotest.test_case "unloaded repositories default workspace basename maps to Ws_project"
            `Quick test_unloaded_repositories_default_workspace_fallback_uses_ws_project;
          Alcotest.test_case "RBAC demotion and identity switch purge settled global_search state"
            `Quick test_rbac_demotion_and_identity_switch_purge_global_search;
          Alcotest.test_case "comment dive post-reply & missing/deleted comment honesty"
            `Quick test_comment_dive_post_reply_and_missing_comment_honesty;
          Alcotest.test_case "pinned notices stay visible above >viewport hits (16 & 36 rows)"
            `Quick test_pinned_notices_visible_when_hits_exceed_viewport;
          Alcotest.test_case "auto-re-dispatch & honest waiting notice on login/role/epoch transitions"
            `Quick test_auto_redispatch_after_login_check_role_change_and_epoch_bump;
        ] );
    ]
