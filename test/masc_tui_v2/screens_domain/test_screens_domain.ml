open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_domain

(* The standings the server sends with an account (RFC
   quotas-says-who-works-what-is-usable-and-when-limits-free D4). *)
let verified_standing : Wire_runtime_standing.t option =
  Some
    { Wire_runtime_standing.state = Wire_runtime_standing.Verified;
      cause = None; until = None }

let window_deferral ~until : Wire_runtime_standing.t option =
  Some
    { Wire_runtime_standing.state = Wire_runtime_standing.Deferred;
      cause = Some Wire_runtime_standing.Cause_window;
      until = Some (until, Wire_runtime_standing.By_provider) }

let payment_block : Wire_runtime_standing.t option =
  Some
    { Wire_runtime_standing.state = Wire_runtime_standing.Blocked;
      cause = Some Wire_runtime_standing.Cause_payment; until = None }

(* A measured context reading: [ratio] of a 200k-token window. *)
let measured_context ratio : Wire_keepers_roster.context_reading =
  Wire_keepers_roster.Context_measured
    {
      ratio = Some ratio;
      tokens = Float.to_int (ratio *. 200_000.0);
      window = Some 200_000;
      absolute_turn = None;
      measured_at_unix = None;
    }

let now_mono = Clock.Mono.of_ns 1_000_000_000L
let now_unix = 1_795_252_092.0

let grid_all_text (grid : Cell_grid.t) =
  let cols = Cell_grid.cols grid in
  let rows = Cell_grid.rows grid in
  let buf = Buffer.create (cols * rows) in
  for y = 0 to rows - 1 do
    for x = 0 to cols - 1 do
      let c = Cell_grid.get grid ~x ~y in
      match c.glyph with
      | Cell_grid.Empty -> Buffer.add_char buf ' '
      | Cell_grid.Ascii ch -> Buffer.add_char buf ch
      | Cell_grid.Braille mask ->
          Buffer.add_string buf (Cell_grid.braille_utf8 mask)
      | Cell_grid.Utf8 s -> Buffer.add_string buf s
      | Cell_grid.Continuation -> ()
    done;
    Buffer.add_char buf '\n'
  done;
  Buffer.contents buf

let contains_sub ~needle ~haystack =
  let n = String.length needle and h = String.length haystack in
  if n = 0 then true
  else if n > h then false
  else
    let rec scan i =
      if i + n > h then false
      else if String.equal (String.sub haystack i n) needle then true
      else scan (i + 1)
    in
    scan 0

let forbidden_emojis = [ "⚠"; "⚡"; "🔒"; "🔥"; "🚀"; "✅" ]

let assert_grid_invariants ~label (grid : Cell_grid.t) =
  let cols = Cell_grid.cols grid in
  let rows = Cell_grid.rows grid in
  let non_empty = ref 0 in
  for y = 0 to rows - 1 do
    let top_opens = ref [] in
    let top_closes = ref [] in
    let bot_opens = ref [] in
    let bot_closes = ref [] in
    for x = 0 to cols - 1 do
      let c = Cell_grid.get grid ~x ~y in
      (match c.glyph with
       | Cell_grid.Empty -> ()
       | Cell_grid.Ascii _ | Cell_grid.Braille _ | Cell_grid.Utf8 _ ->
           incr non_empty
       | Cell_grid.Continuation -> ());
      (* CJK / wide-cell integrity invariant *)
      if c.width = 2 then begin
        if x + 1 >= cols then
          Alcotest.failf "%s: width-2 glyph overflow at (%d,%d)" label x y;
        let next = Cell_grid.get grid ~x:(x + 1) ~y in
        match next.glyph with
        | Cell_grid.Continuation when next.width = 0 -> ()
        | _ ->
            Alcotest.failf
              "%s: width-2 glyph at (%d,%d) missing Continuation partner" label
              x y
      end;
      (match c.glyph with
       | Cell_grid.Continuation ->
           if x = 0 then
             Alcotest.failf "%s: orphan Continuation at col 0 row %d" label y;
           let prev = Cell_grid.get grid ~x:(x - 1) ~y in
           if prev.width <> 2 then
             Alcotest.failf
               "%s: orphan Continuation at (%d,%d) without width-2 leader" label
               x y
       | Cell_grid.Utf8 s ->
           List.iter
             (fun bad ->
               if contains_sub ~needle:bad ~haystack:s then
                 Alcotest.failf
                   "%s: forbidden width-ambiguous emoji %S at (%d,%d)" label bad
                   x y)
             forbidden_emojis;
           if String.equal s "╭" then top_opens := x :: !top_opens
           else if String.equal s "╮" then top_closes := x :: !top_closes
           else if String.equal s "╰" then bot_opens := x :: !bot_opens
           else if String.equal s "╯" then bot_closes := x :: !bot_closes
       | Cell_grid.Empty | Cell_grid.Ascii _ | Cell_grid.Braille _ -> ())
    done;
    (* Every closing card corner ╮/╯ must pair with an opening corner ╭/╰ to its left,
       and every closed card must have vertical │ sides down to a matching ╰..╯. *)
    List.iter
      (fun rx ->
        let has_open = List.exists (fun lx -> lx < rx) !top_opens in
        Alcotest.(check bool)
          (Printf.sprintf "%s row %d top-right corner at x=%d has top-left partner"
             label y rx)
          true has_open;
        (* Find nearest matching top-left corner for this card *)
        let lx_opt =
          !top_opens
          |> List.filter (fun lx -> lx < rx)
          |> List.fold_left
               (fun best lx ->
                 match best with None -> Some lx | Some b -> Some (Int.max b lx))
               None
        in
        match lx_opt with
        | None -> ()
        | Some lx ->
            let rec find_bottom ry =
              if ry >= rows then false
              else
                let lc = Cell_grid.get grid ~x:lx ~y:ry in
                let rc = Cell_grid.get grid ~x:rx ~y:ry in
                match lc.glyph, rc.glyph with
                | Cell_grid.Utf8 "╰", Cell_grid.Utf8 "╯" -> true
                | Cell_grid.Utf8 "│", Cell_grid.Utf8 "│" ->
                    find_bottom (ry + 1)
                | _ -> false
            in
            Alcotest.(check bool)
              (Printf.sprintf "%s card [%d..%d] starting at row %d closes cleanly"
                 label lx rx y)
              true
              (find_bottom (y + 1)))
      !top_closes;
    List.iter
      (fun rx ->
        let has_open = List.exists (fun lx -> lx < rx) !bot_opens in
        Alcotest.(check bool)
          (Printf.sprintf
             "%s row %d bottom-right corner at x=%d has bottom-left partner"
             label y rx)
          true has_open)
      !bot_closes
  done;
  Alcotest.(check bool)
    (Printf.sprintf "%s rendered non-empty content" label)
    true (!non_empty > 20)

(* --- Rich Fixture Model Covering Knowledge, Runtime, and Infra --- *)

let make_rich_model ~lang ~cols ~rows =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang () in
  let freshness = { m0.freshness with last_wall_unix = now_unix } in
  (* Fleet keepers + Done tasks for Company & Cost/Solved join *)
  let keeper_a : Wire_keepers_roster.keeper_summary =
    {
      name = "e-masc-the-leader";
      group = Some "MASC Core Eng";
      company = "MASC Core Eng";
      health = Wire_keepers_roster.Keeper_working;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "claude-opus-1";
      model_id = Some "claude-opus-4";
      current_task_id = Some "task-3898";
      context = Observed.known ~observed_at:now_mono (measured_context 0.48);
      total_turns = Observed.known ~observed_at:now_mono 312;
      last_turn_at_unix = Some (now_unix -. 30.0);
      active_turn = None;
    }
  in
  let keeper_b : Wire_keepers_roster.keeper_summary =
    {
      keeper_a with
      name = "code-reviewer";
      group = Some "Code Review Family";
      company = "Code Review Family";
      runtime = Wire_keepers_roster.Runs_on "glm-5-3";
    }
  in
  let fleet = Fleet_roster.apply_keepers ~observed_at:now_mono [ keeper_a; keeper_b ] m0.fleet in
  let done_task_1 : Wire_tasks.task =
    {
      id = "task-1";
      title = "Review PR #54340";
      description = None;
      priority = 1;
      status =
        Wire_tasks.Done
          {
            assignee = "code-reviewer";
            completed_at = "2026-11-21T12:00:00Z";
            notes = None;
          };
      goal_link = Wire_tasks.Linked "goal-1";
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let done_task_2 : Wire_tasks.task =
    {
      done_task_1 with
      id = "task-2";
      status =
        Wire_tasks.Done
          {
            assignee = "e-masc-the-leader";
            completed_at = "2026-11-21T13:00:00Z";
            notes = None;
          };
    }
  in
  let work =
    Work_store.apply_planning ~observed_at:now_mono
      (Tui_planning_fixture.snapshot ~goals:[] ~tasks:[ done_task_1; done_task_2 ])
      m0.work
  in
  (* Knowledge fixtures *)
  let p1 : Wire_board.board_post =
    {
      id = "p-chain-22";
      node_id = "node-p-chain-22";
      title = "WKBL 조정 타래 (22) — 11월 외부 방문 캠페인";
      body =
        "## 핵심 진행\n\n- **#54344** `W2 경보` MERGED 확인\n- [Wiki RFC](masc://wiki/wkbl-campaign) 갱신 완료";
      author = "wkbl-web-leader";
      hearth = Some "wkbl";
      post_kind = Some Wire_board.Human_post;
      visibility = Some Wire_board.Vis_internal;
      created_at_unix = now_unix -. 840.0;
      updated_at_unix = Some (now_unix -. 120.0);
      score = 3;
      comment_count = 2;
      author_karma = Observed.known ~observed_at:now_mono 14;
      line = Some { Wire_board.root_id = "chain-wkbl"; position = 22; length = 22 };
      extras = None;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let p2 : Wire_board.board_post =
    {
      p1 with
      id = "p-chain-21";
      title = "WKBL 조정 타래 (21) — 선행 점검";
      author = "wkbl-growth";
      created_at_unix = now_unix -. 3600.0;
      line = Some { Wire_board.root_id = "chain-wkbl"; position = 21; length = 22 };
    }
  in
  let p3 : Wire_board.board_post =
    {
      id = "p-direct-1";
      node_id = "node-p-direct-1";
      title = "3-Stack Native Overhaul 착수 보고";
      body = "Clockwork, ACP, Living Memory 착수.";
      author = "e-masc-the-leader";
      hearth = Some "ops";
      post_kind = Some Wire_board.Automation_post;
      visibility = Some Wire_board.Vis_direct;
      created_at_unix = now_unix -. 900.0;
      updated_at_unix = None;
      score = 5;
      comment_count = 1;
      author_karma = Observed.unreported;
      line = None;
      extras = None;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let p_noise : Wire_board.board_post =
    {
      id = "p-verify-noise";
      node_id = "node-p-verify-noise";
      title = "Verify: automated heartbeat check #991";
      body = "automated verify output";
      author = "verifier-bot";
      hearth = Some "sandbox";
      post_kind = Some Wire_board.System_post;
      visibility = Some Wire_board.Vis_internal;
      created_at_unix = now_unix -. 60.0;
      updated_at_unix = None;
      score = 0;
      comment_count = 0;
      author_karma = Observed.absent;
      line = None;
      extras = None;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let comments : Wire_board.board_comment list =
    [
      {
        id = "c-1";
        parent_id = None;
        audience_label = None;
        author = "code-reviewer";
        author_karma = Observed.known ~observed_at:now_mono 2;
        body = "#54340 on-head review posted cleanly.";
        created_at_unix = now_unix -. 540.0;
        score = 2;
        attachments = [];
      };
    ]
  in
  let lint_counts : Wire_wiki.wiki_lint_counts =
    {
      broken_link = 1;
      unsupported_link = 0;
      broken_media_embed = 0;
      broken_wiki_embed = 0;
      broken_artifact_embed = 0;
      invalid_embed = 0;
      unsupported_embed = 0;
      orphan = 1;
      orphan_unconfirmed = 0;
      missing_sources = 0;
      hearsay_only = 0;
      unreadable_page = 0;
      revision_log_gap = 0;
      revision_log_hole = 0;
      duplicate_title_candidates = 1;
    }
  in
  let dup_cand : Wire_wiki.wiki_duplicate_candidate =
    {
      page_a = "release-runbook";
      title_a = "Release Runbook";
      page_b = "release-guide";
      title_b = "Release Runbook";
      reason = "normalized_title_match";
    }
  in
  let wiki_page_1 : Wire_wiki.wiki_page_summary =
    {
      slug = "release-runbook";
      file = "release-runbook.md";
      title = "릴리스 런북 (Release Runbook)";
      summary = "Native Stack 병합 및 릴리스 검증 절차";
      source = Wire_wiki.Source_direct_experience;
      author = "e-masc-the-leader";
      created = "2026-10-01";
      updated = "2026-11-21";
      revision = 7;
      tags = [ "engineering"; "release" ];
      backlink_count = 4;
      outgoing_link_count = 3;
      sources_count = 2;
      hearsay_count = 0;
      sha256 = "abc1234567890def";
    }
  in
  let wiki_page_2 : Wire_wiki.wiki_page_summary =
    {
      wiki_page_1 with
      slug = "orphan-notes";
      file = "orphan-notes.md";
      title = "고아 연구 메모";
      tags = [ "research" ];
      backlink_count = 0;
      revision = 2;
    }
  in
  let wiki_index : Wire_wiki.wiki_index =
    {
      pages_total = 2;
      pages = [ wiki_page_1; wiki_page_2 ];
      lint =
        {
          counts = lint_counts;
          orphans = [ "orphan-notes" ];
          duplicate_title_candidates = [ dup_cand ];
        };
    }
  in
  let wiki_detail : Wire_wiki.wiki_page_detail =
    {
      page = "release-runbook";
      slug = "release-runbook";
      file = "release-runbook.md";
      frontmatter =
        {
          title = "릴리스 런북 (Release Runbook)";
          summary = "Native Stack 병합 및 릴리스 검증 절차";
          source = Wire_wiki.Source_direct_experience;
          author = "e-masc-the-leader";
          created = "2026-10-01";
          updated = "2026-11-21";
          revision = 7;
          tags = [ "engineering"; "release" ];
        };
      sha256 = "abc1234567890def";
      body_markdown =
        "# 릴리스 런북\n\n[Stack Guide](https://github.com/jeong-sik/masc) 확인.\n\n```ocaml\nlet ok = true\n```";
      outgoing_links =
        [
          {
            text = "Stack Guide";
            target =
              Wire_wiki.Link_page { slug = "stack-guide"; exists = true };
            raw = "stack-guide.md";
            line = 3;
          };
          {
            text = "Missing Page";
            target = Wire_wiki.Link_page { slug = "missing"; exists = false };
            raw = "missing.md";
            line = 5;
          };
        ];
      embeds = [];
      backlinks = [ "wiki-home"; "ops-checklist" ];
      lint_findings =
        [
          {
            kind = Wire_wiki.Broken_link;
            subject = "missing";
            page = Some "release-runbook";
            file = None;
            line = Some 5;
            target = Some "missing";
            form = None;
            reason = Some "target not found";
            log_revision = None;
            page_revision = None;
            missing_revision = None;
          };
        ];
    }
  in
  let wiki_log : Wire_wiki.wiki_log_response =
    {
      total_lines = 1;
      entries =
        [
          {
            idx = 1;
            written_at_unix = now_unix -. 600.0;
            action = "update";
            revision = 7;
            page = "release-runbook";
            author = Some "e-masc-the-leader";
            note = Some "Add Native Stack rules";
          };
        ];
      unknown_action = 0;
      unreadable_line = 0;
      limit = 20;
    }
  in
  let artifact_1 : Wire_artifacts.artifact_entry =
    {
      id = "artifact-e3b0c44298fc1c149afbf4c8996fb924";
      revision = 3;
      title = "일일 성과 리포트";
      summary = "2026-11-21 경기 지표 요약";
      author = "wkbl-web-leader";
      created_at_unix = now_unix -. 1200.0;
      body =
        {
          sha256 =
            "e3b0c44298fc1c149afbf4c8996fb924e3b0c44298fc1c149afbf4c8996fb924";
          bytes = 48_120;
          mime = "text/html";
        };
    }
  in
  let world_memory : Wire_world_memory.world_memory =
    {
      ledger_state = Wire_world_memory.World_ledger_available;
      claims =
        [
          {
            claim_id = "cl-1";
            claim = "Native Stack merges from top PR only";
            stage = "confirmed";
            supporting_keepers = [ "e-masc-the-leader"; "code-reviewer" ];
            support_count = 2;
            category = "constraint";
            scope = "workspace";
          };
        ];
      edges = [];
      conflicts =
        [
          {
            from_claim =
              {
                claim_id = "1111aaaa";
                claim = "cron-minimal every 30m only";
                stage = "consolidated";
                supporting_keepers = [ "e-masc-the-leader"; "code-reviewer" ];
                support_count = 2;
                category = "constraint";
                scope = "workspace";
              };
            to_claim =
              {
                claim_id = "2222bbbb";
                claim = "full PR trigger on push";
                stage = "working";
                supporting_keepers = [ "ci-watcher" ];
                support_count = 1;
                category = "constraint";
                scope = "workspace";
              };
            reason = "main CI trigger policy mismatch";
          };
        ];
      briefing =
        {
          status = Wire_world_memory.Briefing_current;
          text = Some "3-Stack Overhaul active; 2 live conflicts pending";
          source_ids_count = 18;
        };
      librarian_writers =
        Wire_world_memory.Writers_running
          {
            error_count = 0;
            warn_count = 1;
            keepers =
              [
                {
                  keeper = "e-masc-the-leader";
                  state = Wire_world_memory.Writer_idle;
                  available_act_tokens = [ "resume"; "adopt" ];
                  snapshot_file = None;
                };
                {
                  keeper = "wkbl-growth";
                  state = Wire_world_memory.Writer_resting;
                  available_act_tokens =
                    [ "resume"; "restart_reading"; "skip_item"; "skip_line" ];
                  snapshot_file = None;
                };
              ];
          };
    }
  in
  let keeper_diff =
    let open Tui_memory_diff_fixture in
    let fact ~id ~category ~heat ~hits =
      fact ~category ~id
        ~first_seen_unix:(now_unix -. 7200.0)
        ~retrieval:{ Wire_memory_diff.retrieval_count = hits; heat }
    in
    let lesson = fact ~category:"lesson" ~heat:Wire_memory_diff.Heat_warm ~hits:4 in
    keeper_diff
      ~range:
        (range ~from_rev:3794 ~to_rev:3828
           ~from_unix:(now_unix -. 86400.0)
           ~to_unix:now_unix ())
      ~retrieval_heat:
        (heat ~warm:28 ~cold:90 ~never_retrieved:12 ~total_events:1186 14)
      ~total_facts_now:313
      ~revisions:[ { rev = 3828; at_unix = now_unix -. 300.0; added = 1; removed = 1 } ]
      ~writer_status:
        (Wire_memory_diff.Keeper_writer_active
           {
             keeper = "e-masc-the-leader";
             state = Wire_world_memory.Writer_idle;
             available_act_tokens = [ "resume"; "adopt" ];
             snapshot_file = None;
           })
      [
        Wire_memory_diff.Fact_retracted
          (retraction ~id:"mem-099" ~at_rev:3825
             ~removed_by:Wire_memory_diff.Removed_by_librarian
             ~drop_reason:"superseded" "Legacy serve binding active");
        Wire_memory_diff.Fact_retracted
          (retraction ~id:"mem-098" ~at_rev:3826 ~missing_premise_ids:[ "mem-010" ]
             "Stale premise fact");
        Wire_memory_diff.Fact_updated
          {
            relation = Wire_memory_diff.Revision;
            after_source = Wire_memory_diff.Same_commit;
            at_rev = Some 3827;
            at_unix = now_unix -. 900.0;
            before = lesson ~id:"mem-102" "Run full dune build before push";
            after = lesson ~id:"mem-103" "Use targeted minimal check; skip full local sweep";
          };
        Wire_memory_diff.Fact_added
          {
            fact =
              fact ~id:"mem-101" ~category:"constraint" ~heat:Wire_memory_diff.Heat_hot
                ~hits:12 "Check full stack approval before ready transition";
          };
      ]
  in
  let knowledge =
    m0.knowledge
    |> Knowledge_board_store.apply_board ~observed_at:now_mono
         {
           posts = [ p1; p2; p3; p_noise ];
           has_more = false;
           unreadable_sources = [];
         }
    |> Knowledge_board_store.apply_thread ~observed_at:now_mono (p1, comments)
    |> Knowledge_documents_store.apply_wiki_index ~observed_at:now_mono wiki_index
    |> Knowledge_documents_store.set_wiki_page ~slug:wiki_detail.slug
         (Observed.known ~observed_at:now_mono wiki_detail)
    |> Knowledge_documents_store.apply_wiki_log ~observed_at:now_mono wiki_log
    |> Knowledge_documents_store.apply_artifacts ~observed_at:now_mono [ artifact_1 ]
    |> Knowledge_memory_store.apply_world_memory ~observed_at:now_mono world_memory
    |> Knowledge_memory_store.set_memory_diff_keeper (Some "e-masc-the-leader")
    |> Knowledge_memory_store.set_memory_view_mode Knowledge_state.View_diff
    |> Knowledge_memory_store.set_memory_diff ~keeper:(Some "e-masc-the-leader")
         ~window:Knowledge_state.Window_24h
         (Observed.known ~observed_at:now_mono keeper_diff)
    |> Knowledge_memory_store.record_memory_act_answer ~keeper:"wkbl-growth"
         (Wire_world_memory.Memory_act_done Wire_world_memory.Writer_idle)
  in
  (* Runtime fixtures *)
  let acct_sub_active : Wire_account_usage.account_usage =
    {
      scope = "subscription";
      scope_id = "claude_max_1c0558f0";
      credential_source = Wire_account_usage.Source_provider_row "claude_max_1c0558f0";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "claude"; display_name = "Claude Max" } ];
      state =
        Wire_account_usage.Account_reported
          [
            {
              limit_id = Some "7d";
              source = None;
              kind = Wire_account_usage.Window_seven_day;
              role = Wire_account_usage.Role_gates_model_calls;
              utilization = Wire_account_usage.Util_fraction 0.82;
              resets_at_unix = Some (now_unix +. 90_000.0);
              observed_at_unix = now_unix;
            };
            {
              limit_id = Some "5h";
              source = None;
              kind = Wire_account_usage.Window_five_hour;
              role = Wire_account_usage.Role_gates_model_calls;
              utilization = Wire_account_usage.Util_percent 18;
              resets_at_unix = Some (now_unix +. 7200.0);
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Subscription_zero;
      standing = verified_standing;
    }
  in
  let acct_sub_cooldown : Wire_account_usage.account_usage =
    {
      scope = "subscription";
      scope_id = "kimi_coding_b2c3d4e5";
      credential_source = Wire_account_usage.Source_provider_row "kimi_coding_b2c3d4e5";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "kimi"; display_name = "Kimi Coding" } ];
      state =
        Wire_account_usage.Account_reported
          [
            {
              limit_id = Some "5h";
              source = None;
              kind = Wire_account_usage.Window_five_hour;
              role = Wire_account_usage.Role_gates_model_calls;
              utilization = Wire_account_usage.Util_percent 100;
              resets_at_unix = Some (now_unix +. 1800.0);
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Subscription_zero;
      standing = window_deferral ~until:(now_unix +. 1800.0);
    }
  in
  let acct_api_openrouter : Wire_account_usage.account_usage =
    {
      scope = "api_wallet";
      scope_id = "openrouter_primary";
      credential_source = Wire_account_usage.Source_provider_row "openrouter_primary";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "openrouter"; display_name = "OpenRouter" } ];
      state =
        Wire_account_usage.Account_reported
          [
            {
              limit_id = Some "wallet";
              source = None;
              kind = Wire_account_usage.Window_provider_label "wallet";
              role = Wire_account_usage.Role_gates_model_calls;
              utilization =
                Wire_account_usage.Util_credit_balance
                  { currency = "USD"; total = Some 80.0; remaining = 39.05 };
              resets_at_unix = None;
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Amount 39.05;
      standing = verified_standing;
    }
  in
  let acct_api_exhausted : Wire_account_usage.account_usage =
    {
      scope = "api_wallet";
      scope_id = "ollama_cloud_1";
      credential_source = Wire_account_usage.Source_provider_row "ollama_cloud_1";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "ollama_cloud"; display_name = "Ollama Cloud" } ];
      state =
        Wire_account_usage.Account_reported
          [
            {
              limit_id = Some "wallet";
              source = None;
              kind = Wire_account_usage.Window_provider_label "wallet";
              role = Wire_account_usage.Role_gates_model_calls;
              utilization =
                Wire_account_usage.Util_credit_balance
                  { currency = "USD"; total = Some 100.0; remaining = 0.0 };
              resets_at_unix = None;
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Exhausted_zero;
      standing = payment_block;
    }
  in
  let acct_unreported : Wire_account_usage.account_usage =
    {
      scope = "api_wallet";
      scope_id = "claude_api_team";
      credential_source = Wire_account_usage.Source_provider_row "anthropic";
      runtime_ids = [ "claude-sonnet-5" ];
      credential_state = None;
      providers = [ { id = "anthropic"; display_name = "Claude API" } ];
      state = Wire_account_usage.Account_not_reported_since_start;
      cost_state = Format_val.Unreported;
      standing = None;
    }
  in
  let efficiency : Wire_keeper_efficiency.efficiency_month =
    {
      month = "2026-11";
      window_kind = Some Wire_keeper_efficiency.Efficiency_month_mtd;
      generated_at_unix = now_unix;
      days_covered = 21;
      tool_rows_rejected = 0;
      cost_rows_rejected = 0;
      cost_rows_conflicting = 0;
      keepers =
        [
          {
            keeper = "code-reviewer";
            turns = 410;
            input_tokens = 4_200_000;
            cache_read_tokens = Observed.known ~observed_at:now_mono 38_000_000;
            cache_paired_read_tokens = Some 38_000_000;
            cache_paired_input_tokens = Some 39_419_917;
            cache_creation_tokens = Observed.known ~observed_at:now_mono 900_000;
            output_tokens = 1_100_000;
            cache_hit_pct = Observed.known ~observed_at:now_mono 96.4;
            cost_subtotal_usd = Some 63.10;
            cost_complete = true; raw_only_turns = 0; manual_rows = 0;
            calls = 2418;
            failed = 12;
            deferred = 3;
            tool_timing =
              { measured = 2418; missing = 0; invalid = 0; overflowed = false;
                subtotal_ms = Some 14_200.0; rows_complete = true; total_ms = Some 14_200.0 };
          };
          {
            keeper = "e-masc-the-leader";
            turns = 280;
            input_tokens = 2_800_000;
            cache_read_tokens = Observed.known ~observed_at:now_mono 24_000_000;
            cache_paired_read_tokens = Some 24_000_000;
            cache_paired_input_tokens = Some 25_236_593;
            cache_creation_tokens = Observed.known ~observed_at:now_mono 500_000;
            output_tokens = 720_000;
            cache_hit_pct = Observed.known ~observed_at:now_mono 95.1;
            cost_subtotal_usd = Some 21.40;
            cost_complete = true; raw_only_turns = 0; manual_rows = 0;
            calls = 1142;
            failed = 4;
            deferred = 1;
            tool_timing =
              { measured = 1142; missing = 0; invalid = 0; overflowed = false;
                subtotal_ms = Some 9_100.0; rows_complete = true; total_ms = Some 9_100.0 };
          };
        ];
    }
  in
  let resolved : Wire_runtime_resolved.runtime_resolved_snapshot =
    {
      lanes =
        [
          {
            id = "sonnet-then-glm";
            runtime_ids = [ "claude-sonnet-5"; "glm-5-3" ];
          };
        ];
      runtimes =
        [
          {
            id = "claude-sonnet-5";
            provider_id = "anthropic";
            provider = "anthropic";
            model = Some "claude-sonnet-5";
            declared_reasoning_effort = None;
            is_local = false;
            credential_state = None;
            supports_image_input = None;
            supports_image_output = None;
          };
          {
            id = "glm-5-3";
            provider_id = "zhipu";
            provider = "zhipu";
            model = Some "glm-5.3-flash";
            declared_reasoning_effort = None;
            is_local = false;
            credential_state = None;
            supports_image_input = None;
            supports_image_output = None;
          };
        ];
    }
  in
  let tool_series : Wire_tool_series.series =
    {
      generated_at_unix = now_unix;
      bucket_width = `Hour;
      utc_offset_min = 540;
      buckets =
        List.init 24 (fun i ->
            {
              Wire_tool_series.start_unix =
                now_unix -. (float_of_int (24 - i) *. 3600.0);
              activity =
                Wire_tool_series.Series_active
                  {
                    calls = 120 + (i * 5);
                    failures = i mod 4;
                    deferred = 1;
                    p95_ms = 18.0 +. (float_of_int i *. 2.5);
                  };
            });
    }
  in
  let runtime =
    m0.runtime
    |> Runtime_spend_store.apply_runtime_resolved ~observed_at:now_mono resolved
    |> Runtime_accounts_store.apply_usage_windows ~observed_at:now_mono
         ({
            accounts =
              [
                acct_sub_active;
                acct_sub_cooldown;
                acct_api_openrouter;
                acct_api_exhausted;
                acct_unreported;
              ];
          })
    |> Runtime_spend_store.apply_efficiency ~observed_at:now_mono efficiency
    |> Runtime_lane_runs_store.apply_exact_lane_runs ~observed_at:now_mono
         [
           {
             run_id = "ex-1";
             lane = "verifier";
             subject_id = Some "task-3898";
             status =
               Wire_lane_runs.Task_verification Wire_lane_runs.Task_review_approved;
             started_at_unix = now_unix -. 60.0;
           };
         ]
    |> Runtime_tools_store.map_tool_usage
         (Tool_usage.publish ~observed_at:now_mono
            { tool_filter = None; series = tool_series;
              total_calls = 4260; total_failures = 36; total_deferred = 24;
              p50_ms = None; p95_ms = None;
              failure_classes = { dependency_unavailable = 0; policy_rejection = 0;
                runtime_failure = 0; workflow_rejection = 0;
                operator_cancelled = 0; unclassified = 36 } })
    |> Runtime_tools_store.apply_tools_dashboard ~observed_at:now_mono
         (Tui_tools_fixture.snapshot ~observed_at:now_mono
            ["masc_board_post", "Post to board", 412, 3])
    |> Runtime_connectors_store.apply_connectors ~observed_at:now_mono
         [
           {
             connector_id = "telegram-ops";
             display_name = "Telegram #masc-ops";
             connection = Wire_connectors.Connector_connected;
             enabled = true;
             config_state = Wire_connectors.Config_enabled;
             error = None;
             configured_bindings =
               Some
                 (Wire_connectors.Bindings_read
                    [
                      {
                        target = Wire_connectors.Channel_target "C0OPS";
                        keeper_name = "alpha";
                        stance = None;
                      };
                    ]);
             gateway = None;
           };
         ]
    |> Runtime_browser_store.apply_browser_lane ~observed_at:now_mono
         {
           ok = true;
           available = true;
           inventory_complete = true;
           client_count = 1;
           issue_count = 0;
           automatic_browse_ok = true;
           detail = Some "chromium-ready";
           clients =
             [
               {
                 client_id = "ego-space-1";
                 browser = "Ego Browser";
                 version = "131.0";
                 engine_version = "131.0.6778";
                 transport = "ego";
                 space = Some { space_id = 1; space_name = "research" };
                 ownership = Some "agent";
                 presence_state = Some "live";
                 presence_reason = None;
                 interactions =
                   [
                     {
                       request_id = "req-1";
                       actor = Some "e-masc-the-leader";
                       action = "navigate";
                       tab_id = Some 42;
                       phase = "active";
                     };
                   ];
                 last_activities = [];
               };
             ];
           issues = [];
         }
    |> Runtime_addons_store.apply_lane_addons ~observed_at:now_mono
         {
           configuration_complete = true;
           declarations =
             [
               {
                 id = "browser-ego";
                 title = "Browser Ego";
                 source_path = ".masc/config/addons/browser-ego.toml";
                 enabled = true;
                 source_revision = "rev-1";
                 desired_revision = "rev-1";
                 applied_revision = Some "rev-1";
                 instance_id = Some "inst-browser-1";
                 application_kind = Wire_lane_addons.Applied;
                 application_messages = [];
                 advertises_page = false;
                 ui_category = Some "browser";
               };
             ];
           instances =
             [
               {
                 runtime_presence = Wire_lane_addons.Addon_live;
                 instance_id = "inst-browser-1";
                 addon_id = "browser-ego";
                 title = "Browser Ego Addon";
                 revision = "rev-1";
                 phase = Wire_lane_addons.Addon_observing;
                 execution_kind = Some "native";
                 resolved_image = None;
                 observation_seq = 18;
                 rows_count = 3;
                 observation_pending = false;
                 visibility_kind = Some "workspace";
                 visibility_keeper = None;
                 host_cycles = Some 18;
                 host_waiting_count = 0;
                 host_issue_kind = None;
                 action_selector = Masc_tui_core.Nav.Action_choices
                   [ {action_field="kind"; action_value="navigate"};
                     {action_field="kind"; action_value="read_tabs"} ];
                 config_declaration_id = Some "browser-ego";
               };
             ];
           issues = [];
         }
    |> Runtime_browser_store.apply_browser_tabs ~observed_at:now_mono
         ~client_id:"ego-space-1"
         (Wire_browser_lane.Tabs_read {
           client_id = "ego-space-1"; space_id = Some 1;
           tabs =
             [
               {
                 id = 42;
                 title = "MASC Dashboard";
                 url = "https://github.com/jeong-sik/masc";
                 active = true;
                 window_id = Some 1;
                 opened_by = Some Wire_browser_lane.Tab_origin_agent;
                 label = Some "research";
                 dialog_present = false;
                 dialog_kind = None;
               };
             ];
           coverage = All_tabs;
         })
    |> Runtime_mcp_store.apply_mcp_clients ~observed_at:now_mono
         {
           Wire_mcp_clients.clients =
             [
               {
                 name = "codex-mcp-client";
                 agent_type = "mcp";
                 keeper_name = Some "e-masc-the-leader";
                 keeper_id = Some "k-1";
                 status = "connected";
                 current_task = Some "task-3898";
                 session_bound_at_unix = Some (now_unix -. 600.0);
                 last_seen_unix = Some (now_unix -. 5.0);
                 capabilities = [ "tools"; "resources" ];
               };
             ];
           read_failures = [];
         }
  in
  (* Infra fixtures *)
  let metrics_ok : Wire_infra.tool_metrics_24h =
    Wire_infra.Tools_measured
    {
      coverage = All_recorded;
      calls = 412;
      failures = 8;
      deferred = 0;
      p50_ms = Observed.known ~observed_at:now_mono 4.2;
      p95_ms = Observed.known ~observed_at:now_mono 18.5;
      max_ms = Observed.known ~observed_at:now_mono 120.0;
      failure_classes =
        {
          dependency_unavailable = 3;
          runtime_failure = 2;
          policy_rejection = 2;
          workflow_rejection = 1;
          unclassified = 0;
          operator_cancelled = 0;
        };
    }
  in
  let sandboxes : Wire_infra.sandboxes_snapshot =
    {
      probe_state = Wire_infra.Probe_fresh now_unix;
      microvm_declared = 2;
      microvm_running = 2;
      microvm_sockets_present = 2;
      microvm_shim_mismatch = 1;
      ssh_pools_count = 1;
      ssh_keepers_count = 1;
      ssh_unbound_keepers_count = 1;
      ssh_active_sessions = Observed.known ~observed_at:now_mono 3;
      ssh_max_sessions = 8;
      docker_keepers_count = 1;
      microvm_guests =
        [
          {
            keeper = "e-masc-the-leader";
            backend = "apple_container";
            guest_name = "vm-leader";
            presence = Masc_tui_protocol.Sandboxes_graphql_t.Gp_running;
            agent_socket =
              Wire_infra.Socket_present
                { path_basename = Some "e-masc-the-leader.sock" };
            shim_parity = Wire_infra.Shim_matched "3e2f6b7a";
            network_mode = Wire_infra.Net_inherit;
            cpus = Observed.known ~observed_at:now_mono 2;
            memory_mib = Observed.known ~observed_at:now_mono 2048;
            volume = Wire_infra.Volume_declared "masc-leader-work";
            metrics_24h = metrics_ok;
          };
          {
            keeper = "music-sensei";
            backend = "apple_container";
            guest_name = "vm-music";
            presence = Masc_tui_protocol.Sandboxes_graphql_t.Gp_running;
            agent_socket =
              Wire_infra.Socket_present
                { path_basename = Some "music-sensei.sock" };
            shim_parity =
              Wire_infra.Shim_mismatch
                { shim_identity = "old1234"; server_identity = Some "3e2f6b7a" };
            network_mode = Wire_infra.Net_none;
            cpus = Observed.known ~observed_at:now_mono 2;
            memory_mib = Observed.known ~observed_at:now_mono 2048;
            volume = Wire_infra.Volume_invalid "ext4 journal error";
            metrics_24h = metrics_ok;
          };
        ];
      ssh_pools =
        [
          {
            pool_name = "masc-ssh-review-team";
            host = "127.0.0.1";
            port = 22268;
            unix_user = "ops-user";
            remote_root = "/srv/masc";
            private_home = true;
            max_sessions = 8;
            active_sessions = Observed.known ~observed_at:now_mono 3;
            reachability =
              Wire_infra.Ssh_reachable
                { rtt_ms = 18.0; measured_at_unix = now_unix };
            accounts =
              [
                {
                  unix_user = "ops-user";
                  active_sessions = Observed.known ~observed_at:now_mono 3;
                  max_sessions = 8;
                  keepers = [ "code-reviewer" ];
                };
              ];
            keeper_sessions =
              [
                {
                  keeper = "code-reviewer";
                  last_dispatch = `Assoc [ ("tool", `String "git_diff"); ("ok", `Bool true) ];
                  metrics_24h = metrics_ok;
                };
              ];
            metrics_24h = metrics_ok;
          };
        ];
      ssh_unbound_keepers =
        [
          {
            keeper = "wkbl-unbound-agent";
            backend = "remote_ssh";
            binding_state = Masc_tui_protocol.Sandboxes_graphql_t.Sb_unbound;
            remote_endpoint = Some "127.0.0.1:22270";
            metrics_24h = metrics_ok;
          };
        ];
      docker_keepers =
        [
          {
            keeper = "docker-eval-bot";
            backend = "docker";
            network_mode = Wire_infra.Net_policy;
            metrics_24h = metrics_ok;
          };
        ];
      fleet_metrics_24h = metrics_ok;
      volume_gc_report =
        Some (`Assoc [ ("reclaimed_mib", `Int 512); ("status", `String "ok") ]);
      cleanup = Tui_sandbox_fixture.no_cleanup;
      host_storage =
        Some
          (`Assoc
            [ ("used_gib", `Float 41.2); ("total_gib", `Float 64.0) ]);
      unobserved_reasons = [];
    }
  in
  let repo_1 : Wire_infra.repository =
    {
      id = "repo-masc";
      name = "masc";
      url = "https://github.com/jeong-sik/masc";
      resolved_local_path = "/workspace/masc";
      default_branch = Some "main";
      status = Wire_infra.Repo_cloning;
      keepers = [ "e-masc-the-leader"; "code-reviewer" ];
      auto_sync = true;
      pulls = Pulls_not_read;
    }
  in
  let activity_1 : Wire_infra.repository_activity =
    {
      window_hours = 24.0;
      changes =
        [
          {
            path = "lib/masc_tui/screens_domain/screen_infra.ml";
            keeper = "e-masc-the-leader";
            turn_ref = None;
            change =
              Wire_infra.Change_edit
                {
                  before = "let mode = Net_inherit\nlet old_val = 0";
                  after = "let mode = Net_inherit\nlet new_val = 42\nlet ok = true";
                  replace_all = false;
                };
            line_evidence =
              Some
                (Wire_infra.Edit_ranges
                   [
                     {
                       old_range = { start_line = 10; end_line = 11 };
                       new_range = Some { start_line = 10; end_line = 12 };
                     };
                   ]);
            succeeded = true;
          };
        ];
      incomplete = 1;
      unattributed = 0;
    }
  in
  let log_1 : Wire_infra.system_log_entry =
    {
      seq = 1042;
      ts = "2026-11-21T20:11:44Z";
      level = Wire_infra.Log_warn;
      source = "sandbox";
      module_name = "microvm_pool";
      message = "ext4 journal warning detected on guest volume";
      keeper = Some "e-masc-the-leader";
      turn_id = Some 3595;
      category = Some "storage";
      details =
        `Assoc
          [
            ("guest", `String "vm-leader");
            ("api_key", `String "sk-live-secret-should-redact");
            ("latency_ms", `Float 6.2);
          ];
    }
  in
  let infra =
    m0.infra
    |> Infra_store.apply_sandboxes ~observed_at:now_mono sandboxes
    |> Infra_store.apply_repositories ~observed_at:now_mono
         { repositories = [ repo_1 ]; reader_problem = None; repositories_error = None }
    |> Infra_store.apply_repo_activity ~repo_id:"repo-masc" ~observed_at:now_mono
         activity_1
    |> Infra_store.apply_log_snapshot [ log_1 ]
    |> Infra_store.push_activity
         {
           at_unix = now_unix -. 10.0;
           kind = Infra_store.Activity_tool_call;
           keeper = Some "code-reviewer";
           summary = "git_diff completed (18ms)";
           detail = None;
         }
    |> Infra_store.record_stream_gap 7
  in
  let incidents, _inc =
    Incidents.push ~occurred_at_unix:(now_unix -. 1200.0)
      ~source:(Health.Source_keeper "wkbl-growth")
      ~summary:(Say.make ~ko:"직전 턴 일시 타임아웃" ~en:"Transient turn timeout")
      ~detail:"Recovered on automatic retry without operator action."
      ~status:Health.Resolved m0.incidents
  in
  { m0 with freshness; fleet; work; knowledge; runtime; infra; incidents }

let render_into ~cols ~rows fn =
  let grid = Cell_grid.create ~cols ~rows in
  let cache = Card.Cache.create () in
  let rect = Rect.make ~x:0 ~y:0 ~w:cols ~h:rows in
  fn ~cache ~rect grid;
  grid

(* --- Test Cases --- *)

let test_knowledge_all_tabs_and_dives () =
  let sizes = [ (140, 40); (90, 28) ] in
  let langs = [ Say.Lang_ko; Say.Lang_en ] in
  let tabs =
    [
      Nav.Knowledge_board;
      Nav.Knowledge_wiki;
      Nav.Knowledge_artifacts;
      Nav.Knowledge_memory;
    ]
  in
  List.iter
    (fun (cols, rows) ->
      List.iter
        (fun lang ->
          let m_base = make_rich_model ~lang ~cols ~rows in
          List.iter
            (fun tab ->
              let m =
                {
                  m_base with
                  knowledge = Knowledge_store.set_tab tab m_base.knowledge;
                }
              in
              let lbl =
                Printf.sprintf "Knowledge/%dx%d/%s" cols rows
                  (Say.lang_code lang)
              in
              let grid =
                render_into ~cols ~rows (fun ~cache ~rect g ->
                    Screen_knowledge.render ~model:m ~cache ~rect g)
              in
              assert_grid_invariants ~label:lbl grid;
              (match tab with
               | Nav.Knowledge_board ->
                   (* Also test expanded succession chain + zoomed preview *)
                   let m_exp =
                     {
                       m with
                       knowledge =
                         Knowledge_board_store.toggle_succession_chain
                           ~root_id:"chain-wkbl" m.knowledge;
                     }
                   in
                   let g_exp =
                     render_into ~cols ~rows (fun ~cache ~rect g ->
                         Screen_knowledge.render ~model:m_exp ~cache ~rect g)
                   in
                   assert_grid_invariants ~label:(lbl ^ "/ChainExpanded") g_exp;
                   let m_zoom =
                     { m with nav = { m.nav with zoomed = true } }
                   in
                   let g_zoom =
                     render_into ~cols ~rows (fun ~cache ~rect g ->
                         Screen_knowledge.render ~model:m_zoom ~cache ~rect g)
                   in
                   assert_grid_invariants ~label:(lbl ^ "/Zoomed") g_zoom
               | Nav.Knowledge_wiki ->
                   (* OSC 8 hyperlink interned for wiki links *)
                   Alcotest.(check bool)
                     (lbl ^ " interns OSC 8 wiki hyperlink") true
                     (Option.is_some (Cell_grid.hyperlink_uri grid 1))
               | Nav.Knowledge_artifacts ->
                   assert_grid_invariants ~label:(lbl ^ "/Artifacts") grid
               | Nav.Knowledge_memory ->
                   (* Also test World_diff variant *)
                   let world_diff =
                     let open Tui_memory_diff_fixture in
                     let change ?before_text seq kind id text =
                       Wire_memory_diff.Claim_changed
                         (claim_change ?before_text ~seq ~kind ~id text)
                     in
                     world_diff
                       ~range:(range ~from_rev:100 ~to_rev:105 ())
                       ~retrieval_heat:
                         (heat ~warm:5 ~cold:2 ~never_retrieved:1 ~total_events:40 3)
                       ~total_claims_now:1025
                       [
                         change 1 Claim_added "f-add-1" "Added world claim";
                         change 2 Claim_updated "f-upd-2" "Updated world claim"
                           ~before_text:"World claim";
                         change 3 Claim_retracted "f-ret-3" "Retracted stale claim";
                       ]
                   in
                   let m_wd =
                     {
                       m with
                       knowledge =
                         m.knowledge
                         |> Knowledge_memory_store.set_memory_diff_keeper None
                         |> Knowledge_memory_store.set_memory_diff ~keeper:None
                              ~window:Knowledge_state.Window_24h
                              (Observed.known ~observed_at:now_mono world_diff);
                     }
                   in
                   let g_wd =
                     render_into ~cols ~rows (fun ~cache ~rect g ->
                         Screen_knowledge.render ~model:m_wd ~cache ~rect g)
                   in
                   assert_grid_invariants ~label:(lbl ^ "/WorldDiff") g_wd))
            tabs;
          (* Zoomed Knowledge surfaces (Board Post/Comments, Wiki 66/34 Links+Lint, Artifacts) *)
          List.iter
            (fun (lbl, knowledge) ->
              let m_z =
                {
                  m_base with
                  nav = { m_base.nav with workspace = Nav.Knowledge; zoomed = true };
                  knowledge;
                }
              in
              let g =
                render_into ~cols ~rows (fun ~cache ~rect gr ->
                    Screen_knowledge.render ~model:m_z ~cache ~rect gr)
              in
              assert_grid_invariants
                ~label:(Printf.sprintf "KnowledgeZoom/%s/%dx%d" lbl cols rows)
                g)
            [
              ("BoardPost", Knowledge_store.set_tab Nav.Knowledge_board m_base.knowledge);
              ( "BoardComments"
              , m_base.knowledge
                |> Knowledge_store.set_tab Nav.Knowledge_board
                |> Knowledge_board_store.toggle_thread_view );
              ("Wiki", Knowledge_store.set_tab Nav.Knowledge_wiki m_base.knowledge);
              ( "Artifacts"
              , Knowledge_store.set_tab Nav.Knowledge_artifacts m_base.knowledge );
            ])
        langs)
    sizes

let test_infra_all_tabs_and_dives () =
  let sizes = [ (140, 40); (90, 28) ] in
  let langs = [ Say.Lang_ko; Say.Lang_en ] in
  let tabs =
    [
      Nav.Infra_sandboxes;
      Nav.Infra_repos_changes;
      Nav.Infra_activity_logs;
    ]
  in
  List.iter
    (fun (cols, rows) ->
      List.iter
        (fun lang ->
          let m_base = make_rich_model ~lang ~cols ~rows in
          List.iter
            (fun tab ->
              let m =
                {
                  m_base with
                  infra = Infra_store.set_tab tab m_base.infra;
                }
              in
              let lbl =
                Printf.sprintf "Infra/%dx%d/%s" cols rows (Say.lang_code lang)
              in
              let grid =
                render_into ~cols ~rows (fun ~cache ~rect g ->
                    Screen_infra.render ~model:m ~cache ~rect g)
              in
              assert_grid_invariants ~label:lbl grid;
              let text = grid_all_text grid in
              match tab with
              | Nav.Infra_sandboxes -> ()
              | Nav.Infra_repos_changes ->
                  (* OSC 8 file:// IDE link interned *)
                  Alcotest.(check bool)
                    (lbl ^ " interns file:// OSC 8 hyperlink") true
                    (Option.is_some (Cell_grid.hyperlink_uri grid 1));
                  (* Unified diff rendered *)
                  Alcotest.(check bool)
                    (lbl ^ " renders syntax-highlighted diff content") true
                    (contains_sub ~needle:"new_val = 42" ~haystack:text)
              | Nav.Infra_code -> ()
              | Nav.Infra_activity_logs ->
                  (* Full readable keeper name preserved *)
                  Alcotest.(check bool)
                    (lbl ^ " preserves full keeper name") true
                    (contains_sub ~needle:"e-masc-the-leader" ~haystack:text);
                  (* Secret redacted in Json_tree details *)
                  Alcotest.(check bool)
                    (lbl ^ " redacts secret api_key in Json_tree") false
                    (contains_sub ~needle:"sk-live-secret-should-redact"
                       ~haystack:text))
            tabs)
        langs)
    sizes

(* The sandbox panel lists the same logs and events as Activity & Logs. *)
let test_the_sandbox_panel_hides_secrets () =
  let m = make_rich_model ~lang:Say.Lang_en ~cols:160 ~rows:50 in
  let log : Wire_infra.system_log_entry =
    { seq = 2000
    ; ts = "2026-11-21T20:12:00Z"
    ; level = Wire_infra.Log_warn
    ; source = "sandbox"
    ; module_name = "ssh"
    ; message = "refused Bearer secret_log_tok"
    ; keeper = Some "e-masc-the-leader"
    ; turn_id = None
    ; category = None
    ; details = `Null
    }
  in
  let event : Infra_store.activity_row =
    { at_unix = now_unix
    ; kind = Infra_store.Activity_tool_call
    ; keeper = Some "e-masc-the-leader"
    ; summary = "asked Bearer secret_event_tok"
    ; detail = None
    }
  in
  let m =
    { m with
      infra =
        m.infra
        |> Infra_store.set_tab Nav.Infra_sandboxes
        |> Infra_store.apply_log_snapshot [ log ]
        |> Infra_store.push_activity event
    }
  in
  let text =
    grid_all_text
      (render_into ~cols:160 ~rows:50 (fun ~cache ~rect g ->
           Screen_infra.render ~model:m ~cache ~rect g))
  in
  let shows needle = contains_sub ~needle ~haystack:text in
  Alcotest.(check (pair bool bool)) "both lines are on the panel" (true, true)
    (shows "refused", shows "asked");
  Alcotest.(check (pair bool bool)) "neither secret is" (false, false)
    (shows "secret_log_tok", shows "secret_event_tok")

let test_empty_loading_and_failed_observed_states () =
  (* Ensure zero crashes when every Observed.t is Loading / Unreported / Failed *)
  let m_empty = Model.initial ~auth_session:Rbac.admin_session ~cols:90 ~rows:28 ~lang:Say.Lang_en () in
  let m_failed =
    {
      m_empty with
      knowledge =
        {
          m_empty.knowledge with
          board =
            Observed.failed ~reason:"http 503" ~retryable:true ~at:now_mono;
          world_memory = Observed.reserve (Observed.read ~epoch:Epoch.initial ~since_ns:now_mono ~deadline_ns:now_mono) Observed.unreported;
        };
      runtime =
        {
          m_empty.runtime with
          usage_windows = Observed.reserve (Observed.read ~epoch:Epoch.initial ~since_ns:now_mono ~deadline_ns:now_mono) Observed.unreported;
          efficiency =
            Observed.failed ~reason:"timeout" ~retryable:true ~at:now_mono;
        };
      infra =
        {
          m_empty.infra with
          sandboxes = Observed.reserve (Observed.read ~epoch:Epoch.initial ~since_ns:now_mono ~deadline_ns:now_mono) Observed.unreported;
          repositories = Observed.absent;
        };
    }
  in
  let g1 =
    render_into ~cols:90 ~rows:28 (fun ~cache ~rect g ->
        Screen_knowledge.render ~model:m_failed ~cache ~rect g)
  in
  assert_grid_invariants ~label:"Empty/Knowledge" g1;
  let g2 =
    render_into ~cols:90 ~rows:28 (fun ~cache ~rect g ->
        Screen_runtime.render ~model:m_failed ~cache ~rect g)
  in
  assert_grid_invariants ~label:"Empty/Runtime" g2;
  let g3 =
    render_into ~cols:90 ~rows:28 (fun ~cache ~rect g ->
        Screen_infra.render ~model:m_failed ~cache ~rect g)
  in
  assert_grid_invariants ~label:"Empty/Infra" g3

(* A list that was not read has no count, in its card or in its pill. *)
let test_a_list_that_was_not_read_is_not_counted () =
  let unread =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
      ~lang:Say.Lang_en ()
  in
  let read = make_rich_model ~lang:Say.Lang_en ~cols:140 ~rows:40 in
  let text render = grid_all_text (render_into ~cols:140 ~rows:40 render) in
  let check label expected needle text =
    Alcotest.(check bool) (label ^ ": " ^ needle) expected
      (Text_util.contains_ci ~needle text)
  in
  let sandboxes (m : Model.t) =
    text
      (Screen_infra.render
         ~model:{ m with infra = Infra_store.set_tab Nav.Infra_sandboxes m.infra })
  in
  check "unread sandboxes" false "Keeper Sandbox Fleet (" (sandboxes unread);
  check "read sandboxes" true "Keeper Sandbox Fleet (" (sandboxes read);
  let board (m : Model.t) =
    text
      (Screen_knowledge.render
         ~model:
           { m with
             knowledge =
               { (Knowledge_store.set_tab Nav.Knowledge_board m.knowledge) with
                 board_signal_only = false } })
  in
  List.iter
    (fun pill ->
      check "unread Board" false pill (board unread);
      check "read Board" true pill (board read))
    [ "All ("; "Verify ("; "Direct (" ];
  let efficiency (m : Model.t) =
    text
      (Screen_runtime.render
         ~model:
           { m with
             runtime = Runtime_state.set_tab Nav.Runtime_efficiency_spend m.runtime })
  in
  check "unread models and Keepers" true "— mdl · — kp" (efficiency unread);
  check "read models" false "— mdl" (efficiency read)

let test_p1_p2_verifier_regressions () =
  let m_base = make_rich_model ~lang:Say.Lang_en ~cols:140 ~rows:40 in
  (* P1-1: Sandboxes tab render *)
  let m_sbox =
    { m_base with infra = Infra_store.set_tab Nav.Infra_sandboxes m_base.infra }
  in
  let g_sbox =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
        Screen_infra.render ~model:m_sbox ~cache ~rect g)
  in
  assert_grid_invariants ~label:"Reg/P1-1-Sandboxes" g_sbox;
  (* P1-2: Zoomed Incidents overlay redacts secrets in embedded JSON and plain text (default & [Space] JSON modes) *)
  let inc_json_secret =
    "HTTP 500: {\"error\":\"upstream_fail\",\"api_key\":\"sk-live-secret-999\",\"token\":\"ghp_secretvalue123\"}"
  in
  let inc_plain_secret =
    "Auth failed Authorization: Bearer topsecret_bearer_xyz api_key=sk-plain-secret-888"
  in
  let incs_json, _ =
    Incidents.push ~occurred_at_unix:now_unix
      ~source:Health.Source_client_http
      ~summary:(Say.literal "HTTP 500")
      ~detail:inc_json_secret ~status:Health.Resolved m_base.incidents
  in
  let incs_plain, _ =
    Incidents.push ~occurred_at_unix:now_unix
      ~source:Health.Source_client_http
      ~summary:(Say.literal "Auth failure")
      ~detail:inc_plain_secret ~status:Health.Resolved m_base.incidents
  in
  List.iter
    (fun raw_flag ->
      let m_j =
        {
          m_base with
          nav = { m_base.nav with overlay = Some Nav.Incidents };
          incidents =
            { incs_json with zoomed = true; show_raw_json = raw_flag };
        }
      in
      let g_j =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
            Masc_tui_screens_core.Overlays.render ~model:m_j ~cache ~rect g)
      in
      let txt_j = grid_all_text g_j in
      Alcotest.(check bool)
        "P1-2 redacts sk-live-secret-999" false
        (contains_sub ~needle:"sk-live-secret-999" ~haystack:txt_j);
      Alcotest.(check bool)
        "P1-2 redacts ghp_secretvalue123" false
        (contains_sub ~needle:"ghp_secretvalue123" ~haystack:txt_j);
      Alcotest.(check bool)
        "P1-2 no raw JSON object dump in zoomed Incidents overlay" false
        (contains_sub ~needle:"{\"error\":" ~haystack:txt_j);
      let m_p =
        {
          m_base with
          nav = { m_base.nav with overlay = Some Nav.Incidents };
          incidents =
            { incs_plain with zoomed = true; show_raw_json = raw_flag };
        }
      in
      let g_p =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
            Masc_tui_screens_core.Overlays.render ~model:m_p ~cache ~rect g)
      in
      let txt_p = grid_all_text g_p in
      Alcotest.(check bool)
        "P1-2 redacts Bearer token" false
        (contains_sub ~needle:"topsecret_bearer_xyz" ~haystack:txt_p);
      Alcotest.(check bool)
        "P1-2 redacts plain sk-plain-secret-888" false
        (contains_sub ~needle:"sk-plain-secret-888" ~haystack:txt_p))
    [ false; true ];
  (* P1-4: Wiki & Artifacts lists respect k.filter_query and align with selected_* *)
  let m_wiki_f =
    {
      m_base with
      knowledge =
        m_base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_wiki
        |> Knowledge_store.set_filter "orphan";
    }
  in
  let g_wf =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
        Screen_knowledge.render ~model:m_wiki_f ~cache ~rect g)
  in
  let txt_wf = grid_all_text g_wf in
  Alcotest.(check bool) "P1-4 filtered Wiki shows matching orphan-notes" true
    (contains_sub ~needle:"고아 연구 메모" ~haystack:txt_wf);
  Alcotest.(check bool) "P1-4 filtered Wiki hides non-matching release-runbook"
    false
    (contains_sub ~needle:"릴리스 런북" ~haystack:txt_wf);
  let art_a : Wire_artifacts.artifact_entry =
    {
      id = "artifact-aaaa111122223333aaaa111122223333";
      revision = 1;
      title = "Alpha Report";
      summary = "First report";
      author = "alpha-writer";
      created_at_unix = now_unix -. 600.0;
      body = { sha256 = "aaaa111122223333"; bytes = 1024; mime = "text/html" };
    }
  in
  let art_b : Wire_artifacts.artifact_entry =
    {
      id = "artifact-bbbb444455556666bbbb444455556666";
      revision = 1;
      title = "Beta Report";
      summary = "Second report";
      author = "alpha-writer";
      created_at_unix = now_unix -. 300.0;
      body = { sha256 = "bbbb444455556666"; bytes = 2048; mime = "text/html" };
    }
  in
  let m_art_f =
    {
      m_base with
      knowledge =
        m_base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_documents_store.apply_artifacts ~observed_at:now_mono [ art_a; art_b ]
        |> Knowledge_store.set_filter "beta";
    }
  in
  let g_af =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
        Screen_knowledge.render ~model:m_art_f ~cache ~rect g)
  in
  let txt_af = grid_all_text g_af in
  Alcotest.(check bool) "P1-4 filtered Artifacts shows Beta Report" true
    (contains_sub ~needle:"Beta Report" ~haystack:txt_af);
  Alcotest.(check bool) "P1-4 filtered Artifacts hides Alpha Report" false
    (contains_sub ~needle:"Alpha Report" ~haystack:txt_af);
  (* P1-5: Zoomed Knowledge > Wiki slug matching prevents stale page body/backlinks bleed *)
  let m_wzoom =
    {
      m_base with
      nav = { m_base.nav with workspace = Nav.Knowledge; zoomed = true };
      knowledge =
        Knowledge_documents_store.select_wiki_slug ~slug:"orphan-notes" m_base.knowledge;
    }
  in
  let g_wdive =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
        Screen_knowledge.render ~model:m_wzoom ~cache ~rect g)
  in
  let txt_wdive = grid_all_text g_wdive in
  Alcotest.(check bool) "P1-5 zoomed Wiki does not leak release-runbook body" false
    (contains_sub ~needle:"let ok = true" ~haystack:txt_wdive);
  Alcotest.(check bool) "P1-5 zoomed Wiki does not leak release-runbook backlinks"
    false
    (contains_sub ~needle:"ops-checklist" ~haystack:txt_wdive);
  (* P2-2: Efficiency table can select the last keeper cleanly *)
  let rt_eff_last =
    m_base.runtime
    |> Runtime_state.set_tab Nav.Runtime_efficiency_spend
    |> Runtime_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1
  in
  let g_eff_last =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
        Screen_runtime.render
          ~model:{ m_base with runtime = rt_eff_last }
          ~cache ~rect g)
  in
  assert_grid_invariants ~label:"Reg/P2-2-EffSelection" g_eff_last;
  (* P2-3: wiki_lint report extracts Orphan_page findings *)
  let lint_rep : Wire_wiki.wiki_lint_report =
    {
      pages_total = 2;
      pages_unreadable = 0;
      findings =
        [
          {
            kind = Wire_wiki.Orphan_page;
            subject = "stray-orphan-slug";
            page = Some "stray-orphan-slug";
            file = None;
            line = None;
            target = None;
            form = None;
            reason = None;
            log_revision = None;
            page_revision = None;
            missing_revision = None;
          };
        ];
      counts =
        {
          broken_link = 0;
          unsupported_link = 0;
          broken_media_embed = 0;
          broken_wiki_embed = 0;
          broken_artifact_embed = 0;
          invalid_embed = 0;
          unsupported_embed = 0;
          orphan = 1;
          orphan_unconfirmed = 0;
          missing_sources = 0;
          hearsay_only = 0;
          unreadable_page = 0;
          revision_log_gap = 0;
          revision_log_hole = 0;
          duplicate_title_candidates = 0;
        };
      duplicate_title_candidates = [];
      log_hole_suppressed = false;
      log_unknown_action = 0;
      log_unreadable_line = 0;
    }
  in
  let m_lint =
    {
      m_base with
      knowledge =
        m_base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_wiki
        |> Knowledge_documents_store.apply_wiki_lint ~observed_at:now_mono lint_rep;
    }
  in
  let g_lint =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
        Screen_knowledge.render ~model:m_lint ~cache ~rect g)
  in
  Alcotest.(check bool) "P2-3 wiki_lint displays extracted orphan slug" true
    (contains_sub ~needle:"stray-orphan-slug" ~haystack:(grid_all_text g_lint));
  (* R2-P1-2: Uninitialized now_unix=0.0 never formats a bogus 'now' age *)
  let missing_glyph = Glyph.to_utf8 Glyph.Missing_absent in
  Alcotest.(check string) "format_age guards now_unix=0.0" missing_glyph
    (Domain_helpers.format_age ~now_unix:0.0 1_795_252_092.0);
  let redacted_dom_cookie =
    Domain_helpers.redact_secrets_in_text
      "Cookie: session=dom_sess_42; csrf=dom_csrf_99\nSet-Cookie: sid=dom_sid_7; HttpOnly\nCookie: session= \"dom_q_abc\"; csrf = 'dom_q_xyz'\nSet-Cookie: sid = \"dom_q_sid\"; HttpOnly\nCookie: session=abc'dom_def456; csrf=dom_apos_987\nSet-Cookie: sid=it's_dom; HttpOnly"
  in
  Alcotest.(check bool) "domain_helpers hides Cookie session" false
    (contains_sub ~needle:"dom_sess_42" ~haystack:redacted_dom_cookie);
  Alcotest.(check bool) "domain_helpers hides Set-Cookie sid" false
    (contains_sub ~needle:"dom_sid_7" ~haystack:redacted_dom_cookie);
  Alcotest.(check bool) "domain_helpers hides quoted Cookie session" false
    (contains_sub ~needle:"dom_q_abc" ~haystack:redacted_dom_cookie);
  Alcotest.(check bool) "domain_helpers hides quoted Cookie csrf" false
    (contains_sub ~needle:"dom_q_xyz" ~haystack:redacted_dom_cookie);
  Alcotest.(check bool) "domain_helpers hides quoted Set-Cookie sid" false
    (contains_sub ~needle:"dom_q_sid" ~haystack:redacted_dom_cookie);
  Alcotest.(check bool) "domain_helpers hides apostrophe Cookie suffix" false
    (contains_sub ~needle:"dom_def456" ~haystack:redacted_dom_cookie);
  Alcotest.(check bool) "domain_helpers hides apostrophe Cookie csrf" false
    (contains_sub ~needle:"dom_apos_987" ~haystack:redacted_dom_cookie);
  Alcotest.(check bool) "domain_helpers hides apostrophe Set-Cookie" false
    (contains_sub ~needle:"s_dom" ~haystack:redacted_dom_cookie);
  Alcotest.(check bool) "domain_helpers uses uppercase REDACTED" true
    (contains_sub ~needle:"[REDACTED]" ~haystack:redacted_dom_cookie)

let test_p1_7_fleet_health_counts_ssot () =
  let mk_k ~name ~health ?(paused = false) ?(keepalive_running = true) () :
      Wire_keepers_roster.keeper_summary =
    {
      name;
      group = Some "MASC Core";
      company = "MASC Core";
      health;
      paused;
      keepalive_running;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "sonnet";
      model_id = Some "claude-sonnet-4";
      current_task_id = None;
      context = Observed.unreported;
      total_turns = Observed.unreported;
      last_turn_at_unix = None;
      active_turn = None;
    }
  in
  (* Live 8935 realistic 32-keeper roster: 11 active (3 working + 7 healthy + 1 degraded),
     5 failing (with keepalive_running=true!), 16 ordinary offline keepers. *)
  let keepers =
    List.init 3 (fun i ->
        mk_k ~name:(Printf.sprintf "work-%d" i) ~health:Wire_keepers_roster.Keeper_working ())
    @ List.init 7 (fun i ->
        mk_k ~name:(Printf.sprintf "ok-%d" i) ~health:Wire_keepers_roster.Keeper_healthy ())
    @ [ mk_k ~name:"deg-0" ~health:Wire_keepers_roster.Keeper_degraded () ]
    @ List.init 5 (fun i ->
        mk_k ~name:(Printf.sprintf "fail-%d" i) ~health:Wire_keepers_roster.Keeper_failing
          ~keepalive_running:true ())
    @ List.init 16 (fun i ->
        mk_k ~name:(Printf.sprintf "off-%d" i) ~health:Wire_keepers_roster.Keeper_offline
          ~keepalive_running:false ())
  in
  let hc = Fleet_roster.fleet_health_counts keepers in
  Alcotest.(check int) "total = 32" 32 hc.total;
  Alcotest.(check int) "active = 11" 11 hc.active;
  Alcotest.(check int) "working = 3" 3 hc.working;
  Alcotest.(check int) "healthy = 7" 7 hc.healthy;
  Alcotest.(check int) "degraded = 1" 1 hc.degraded;
  Alcotest.(check int) "failing = 5 (never lumps 16 offline into 21)" 5 hc.failing;
  Alcotest.(check int) "offline = 16" 16 hc.offline;
  Alcotest.(check int) "paused = 0" 0 hc.paused;
  Alcotest.(check int) "active partition invariant" hc.active
    (hc.working + hc.healthy + hc.degraded);
  Alcotest.(check int) "total partition invariant" hc.total
    (hc.active + hc.failing + hc.paused + hc.offline)

let test_p1_5_infra_sandboxes_404_fallback_honesty () =
  let mk_k ~name ~health : Wire_keepers_roster.keeper_summary =
    {
      name;
      group = Some "MASC Core";
      company = "MASC Core";
      health;
      paused = false;
      keepalive_running = (health <> Wire_keepers_roster.Keeper_offline);
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "sonnet";
      model_id = None;
      current_task_id = None;
      context = Observed.unreported;
      total_turns = Observed.unreported;
      last_turn_at_unix = None;
      active_turn = None;
    }
  in
  let keepers =
    List.init 5 (fun i ->
        mk_k ~name:(Printf.sprintf "vm-ok-%02d" i) ~health:Wire_keepers_roster.Keeper_healthy)
    @ List.init 14 (fun i ->
        mk_k ~name:(Printf.sprintf "vm-off-%02d" i) ~health:Wire_keepers_roster.Keeper_offline)
  in
  let profiles =
    List.map (fun (k : Wire_keepers_roster.keeper_summary) -> (k.name, Wire_keepers_roster.Profile_microvm))
      keepers
  in
  let fleet = Fleet_roster.apply_keepers ~observed_at:now_mono keepers Fleet_state.empty in
  let fleet =
    { fleet with sandbox_profiles = Fleet_state.String_map.of_list profiles }
  in
  let infra = Infra_store.apply_missing_sandbox_route ~fleet Infra_store.empty in
  let view = Infra_store.sandbox_view ~fleet infra in
  Alcotest.(check int) "every declared profile remains selectable"
    (List.length keepers) (List.length view.entries);
  Alcotest.(check bool) "Keeper health cannot supply a socket observation" true
    (Option.is_none (Infra_store.sandbox_snapshot infra)
     && List.for_all (function
            | Infra_store.Declared { profile = Wire_keepers_roster.Profile_microvm; _ } -> true
            | Infra_store.Declared _ | Infra_store.Reported _ | Infra_store.Retained _ -> false)
          view.entries);
  let m =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
      ~lang:Say.Lang_en ()
  in
  let grid =
    render_into ~cols:140 ~rows:40
      (Screen_infra.render
         ~model:
           { m with fleet; infra = Infra_store.set_tab Nav.Infra_sandboxes infra })
  in
  Alcotest.(check bool) "the rows of the roster are counted" true
    (Text_util.contains_ci
       ~needle:(Printf.sprintf "Keeper Sandbox Fleet (%d)" (List.length keepers))
       (grid_all_text grid))

let test_p0_1_p0_2_runtime_spend_provenance_mtd_and_dual_usd () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_ko () in
  let freshness = { m0.freshness with last_wall_unix = now_unix } in
  (* 32 active keepers in fleet roster *)
  let active_keepers =
    List.init 32 (fun i ->
        {
          Wire_keepers_roster.name = Printf.sprintf "active-keeper-%02d" i;
          group = Some "MASC Core";
          company = "MASC Core";
          health = Wire_keepers_roster.Keeper_healthy;
          paused = false;
          keepalive_running = true;
          activation_mode = Wire_keepers_roster.Activation_autonomous;
          runtime = Wire_keepers_roster.Runs_on "sonnet";
          model_id = None;
          current_task_id = None;
          context = Observed.unreported;
          total_turns = Observed.unreported;
          last_turn_at_unix = None;
          active_turn = None;
        })
  in
  let fleet = Fleet_roster.apply_keepers ~observed_at:now_mono active_keepers m0.fleet in
  let keeper_costs : Wire_keeper_costs.keeper_costs_window =
    {
      generated_at_unix = now_unix;
      window_minutes = 1440;
      rows =
        [
          {
            keeper_name = "active-keeper-00";
            sample_count = 40;
            total_tokens = Observed.known ~observed_at:now_mono 120_000;
            total_cost_usd = Observed.known ~observed_at:now_mono 7.83;
            tokens_reported_samples = 40;
            tokens_missing_samples = 0;
            cost_reported_samples = 40;
            cost_missing_samples = 0;
            rows_unread = false;
          };
        ];
    }
  in
  (* 1. Keeper-costs only: Spend_keeper_turns_24h & Spend_window_rolling *)
  let rt_kp_only =
    m0.runtime
    |> Runtime_spend_store.apply_keeper_costs ~observed_at:now_mono keeper_costs
  in
  let spend = List.hd (Runtime_spend_store.keeper_spend_rows rt_kp_only) in
  Alcotest.(check (option int)) "metrics samples are turns" (Some 40) spend.turns;
  Alcotest.(check (option int)) "turn samples carry no call count" None spend.calls;
  let group = List.hd (Runtime_spend_store.grouped_keeper_spend_rows rt_kp_only) in
  Alcotest.(check (option int)) "group does not invent calls" None group.calls;
  Alcotest.(check (option (float 1e-9))) "same per-turn denominator for the group"
    (Some (7.83 /. 40.)) (Runtime_spend_store.cost_per_turn ~linked:group.cost_linked_to_turns ~cost_usd:group.total_cost_usd ~turns:group.turns);
  let partial_costs =
    { keeper_costs with rows = List.map (fun (row : Wire_keeper_costs.keeper_cost_row) ->
        { row with cost_missing_samples = 1; cost_reported_samples = 39 }) keeper_costs.rows }
  in
  let partial = Runtime_spend_store.apply_keeper_costs ~observed_at:now_mono partial_costs rt_kp_only in
  Alcotest.(check (option (float 0.))) "a subtotal is not a complete KPI" None
    (Observed.to_option (Runtime_spend_store.spend_24h_breakdown partial).total_usd);
  Alcotest.(check (option (float 0.))) "missing cost is not free" None
    (List.hd (Runtime_spend_store.keeper_spend_rows partial)).cost_usd;
  let other_window =
    Runtime_spend_store.apply_keeper_costs ~observed_at:now_mono
      {keeper_costs with window_minutes=30} rt_kp_only in
  Alcotest.(check (option (float 0.))) "shorter windows do not count as 24h" None
    (Observed.to_option (Runtime_spend_store.spend_24h_breakdown other_window).total_usd);
  let bd_kp = Runtime_spend_store.spend_24h_breakdown rt_kp_only in
  Alcotest.(check bool) "keeper-only source = Spend_keeper_turns_24h" true
    (bd_kp.source = Runtime_spend_store.Spend_keeper_turns_24h);
  Alcotest.(check (option (float 0.01))) "keeper-only total = 7.83" (Some 7.83)
    (Observed.to_option bd_kp.total_usd);
  let keeper = "active-keeper-00" in
  let check_amount = Alcotest.(check (option (float 1e-9))) in
  let daily rt = Observed.to_option (Runtime_spend_store.keeper_cost_24h_usd ~keeper rt) in
  check_amount "intact daily cell" (Some 7.83) (daily rt_kp_only);
  check_amount "no partial amount in the daily cell" None (daily partial);
  check_amount "no half-hour amount in the daily cell" None (daily other_window);
  check_amount "half-hour measurement retains its own amount" (Some 7.83)
    (Observed.to_option (Runtime_spend_store.keeper_cost_usd ~keeper other_window));
  Alcotest.(check (option string)) "actual duration" (Some "30m")
    (Runtime_spend_store.keeper_costs_window_label other_window);
  let group_total fleet rt =
    let amounts = Runtime_spend_store.keeper_costs_24h_assoc rt in
    let grouped = Fleet_roster.grouped_keepers ~keeper_costs_24h:amounts fleet in
    (List.hd grouped).cost_24h_usd
  in
  let idle (k : Wire_keepers_roster.keeper_summary) : Wire_keeper_costs.keeper_cost_row =
    { keeper_name = k.name; sample_count = 0; rows_unread = false
    ; cost_reported_samples = 0; cost_missing_samples = 0; total_cost_usd = Observed.absent
    ; tokens_reported_samples = 0; tokens_missing_samples = 0; total_tokens = Observed.absent }
  in
  let remaining = List.map idle (List.tl active_keepers) in
  let recorded = List.hd keeper_costs.rows in
  let read rows =
    Runtime_spend_store.apply_keeper_costs ~observed_at:now_mono
      { keeper_costs with rows } m0.runtime
  in
  let paid = read (recorded :: remaining) in
  let free = read ({ recorded with total_cost_usd = Observed.known ~observed_at:now_mono 0. } :: remaining) in
  let idle_only = read (List.map idle active_keepers) in
  let unread = read (recorded :: { (List.hd remaining) with rows_unread = true } :: List.tl remaining) in
  let partial_group = read (List.hd partial_costs.rows :: remaining) in
  let stale = { paid with keeper_costs = Observed.invalidate paid.keeper_costs } in
  let fleet_amount t = (Runtime_spend_store.spend_24h_breakdown t).keeper_attributed_usd in
  check_amount "no amount without turns" None (Observed.to_option (fleet_amount idle_only));
  check_amount "the fleet skips complete idle records" (Some 7.83) (Observed.to_option (fleet_amount paid));
  check_amount "unread is distinct from idle" None (Observed.to_option (fleet_amount unread));
  List.iter (fun axis ->
    let grouped = {fleet with group_axis = axis} in
    let value t = Observed.to_option (group_total grouped t) in
    check_amount "idle members do not hide an observed charge" (Some 7.83) (value paid);
    check_amount "a measured zero survives" (Some 0.) (value free);
    check_amount "a stale reading remains available" (Some 7.83) (value stale);
    Alcotest.(check bool) "the group carries the previous window's stale marker"
      true (Observed.is_stale (group_total grouped stale));
    List.iter (fun rt -> check_amount "no evidence of complete spend" None (value rt))
      [rt_kp_only; partial_group; unread; other_window; idle_only];
    check_amount "a truncated list cannot prove the group total" None
      (Observed.to_option (group_total {grouped with roster_truncated=true} paid)))
    [Fleet_state.Group_by_company; Fleet_state.Group_by_status;
     Fleet_state.Group_by_sandbox; Fleet_state.Group_by_runtime];
  (match Runtime_spend_store.keeper_spend_table_window rt_kp_only with
  | Runtime_spend_store.Spend_window_rolling { window_minutes = 1440 } -> ()
  | Runtime_spend_store.Spend_window_rolling _
  | Runtime_spend_store.Spend_window_mtd _
  | Runtime_spend_store.Spend_window_month_complete _
  | Runtime_spend_store.Spend_window_none ->
      Alcotest.fail "expected Spend_window_rolling(1440)");
  (* 2. Add models/metrics ($82.57 24h provider total, peak 4200 calls & $6.12/h)
     and monthly MTD efficiency (40 keepers = 32 active + 8 retired). *)
  let buckets =
    List.init 24 (fun i ->
        let fi = float_of_int i in
        {
          Wire_model_metrics.ts_start = now_unix -. (float_of_int (24 - i) *. 3600.0);
          entry_count = if i = 18 then 4200 else 300 + (i * 40);
          success_count = if i = 18 then 4190 else 295 + (i * 40);
          error_count = 5;
          total_cost_usd = Some (if i = 18 then 6.12 else 0.45 +. (fi *. 0.12));
          p95_latency_ms = Some 1200.0;
          cache_hit_pct = Some 97.5;
          input_tokens = None;
          output_tokens = None;
          cache_read_tokens = None;
        })
  in
  let models_metrics : Wire_model_metrics.models_metrics_snapshot =
    {
      window_minutes = 1440;
      bucket_minutes = 60;
      total_entries = 18_400;
      total_error_entries = 120;
      models = [];
      hourly_buckets = buckets;
      fleet_cache_hit_pct = Observed.known ~observed_at:now_mono 97.8;
      fleet_cost_usd = Observed.known ~observed_at:now_mono 82.57;
      fleet_input_tokens = 20_000_000;
      fleet_output_tokens = 1_200_000;
      fleet_cache_read_tokens = 19_560_000;
      fleet_cache_creation_tokens = 120_000;
      fleet_tool_calls = 9200;
      fleet_p95_latency_ms = Some 1400.0;
    }
  in
  let eff_rows =
    List.init 32 (fun i ->
        {
          Wire_keeper_efficiency.keeper = Printf.sprintf "active-keeper-%02d" i;
          turns = 100 + i;
          input_tokens = 200_000;
          cache_read_tokens = Observed.unreported;
          cache_paired_read_tokens = None;
          cache_paired_input_tokens = None;
          cache_creation_tokens = Observed.unreported;
          output_tokens = 12_000;
          cache_hit_pct = Observed.unreported;
          cost_subtotal_usd = Some 16.0;
          cost_complete = true; raw_only_turns = 0; manual_rows = 0;
          calls = 250;
          failed = 1;
          deferred = 0;
          tool_timing =
            { measured = 250; missing = 0; invalid = 0; overflowed = false;
              subtotal_ms = Some 5000.0; rows_complete = true; total_ms = Some 5000.0 };
        })
    @ List.init 8 (fun i ->
        {
          Wire_keeper_efficiency.keeper = Printf.sprintf "retired-keeper-%02d" i;
          turns = 50 + i;
          input_tokens = 80_000;
          cache_read_tokens = Observed.unreported;
          cache_paired_read_tokens = None;
          cache_paired_input_tokens = None;
          cache_creation_tokens = Observed.unreported;
          output_tokens = 4_000;
          cache_hit_pct = Observed.unreported;
          cost_subtotal_usd = Some 20.05;
          cost_complete = true; raw_only_turns = 0; manual_rows = 0;
          calls = 120;
          failed = 0;
          deferred = 0;
          tool_timing =
            { measured = 120; missing = 0; invalid = 0; overflowed = false;
              subtotal_ms = Some 2000.0; rows_complete = true; total_ms = Some 2000.0 };
        })
  in
  let eff_mtd : Wire_keeper_efficiency.efficiency_month =
    {
      month = "2026-11";
      window_kind = Some Wire_keeper_efficiency.Efficiency_month_mtd;
      generated_at_unix = now_unix;
      days_covered = 22;
      tool_rows_rejected = 0;
      cost_rows_rejected = 0;
      cost_rows_conflicting = 0;
      keepers = eff_rows;
    }
  in
  let rt_full =
    rt_kp_only
    |> Runtime_state.set_tab Nav.Runtime_efficiency_spend
    |> Runtime_spend_store.apply_models_metrics ~observed_at:now_mono models_metrics
    |> Runtime_spend_store.apply_efficiency ~observed_at:now_mono eff_mtd
  in
  let empty = Runtime_spend_store.apply_efficiency ~observed_at:now_mono
      { eff_mtd with keepers=[]; days_covered=0 } rt_full in
  Alcotest.(check bool) "a known empty month does not fall through to the rolling window"
    true (Runtime_spend_store.keeper_spend_rows empty = []);
  let owner = List.hd eff_rows in
  let damaged = { owner with tool_timing =
      {owner.tool_timing with measured=owner.calls - 1; missing=1; total_ms=None; rows_complete=false} } in
  let gaps = Runtime_spend_store.apply_efficiency ~observed_at:now_mono
      {eff_mtd with keepers=[damaged]; tool_rows_rejected=1} rt_full in
  let partial_row = List.hd (Runtime_spend_store.keeper_spend_rows gaps) in
  Alcotest.(check (option int)) "corrupt tool ledger keeps call count unknown" None partial_row.calls;
  Alcotest.(check (option int)) "a different ledger still supplies turns" (Some owner.turns) partial_row.turns;
  let view = render_into ~cols:160 ~rows:46 (fun ~cache ~rect gr ->
      Screen_runtime.render ~model:{ m0 with freshness; fleet; runtime = gaps } ~cache ~rect gr) in
  assert_grid_invariants ~label:"RuntimeEfficiency/incomplete" view;
  Alcotest.(check bool) "an intact month needs no duration warning" true
    (Option.is_none (Runtime_spend_store.monthly_duration_notice rt_full));
  let check_durations ~missing ~invalid =
    let owner =
      { owner with calls = 2; failed = 0; deferred = 0
      ; tool_timing = { measured = 1; missing; invalid; subtotal_ms = Some 0.
                      ; total_ms = None; overflowed = false; rows_complete = true } }
    in
    let month = { eff_mtd with keepers = [owner] } in
    let rt = Runtime_spend_store.apply_efficiency ~observed_at:now_mono month rt_full in
    let c = Option.get (Runtime_spend_store.monthly_duration_notice rt) in
    Alcotest.(check (list int)) "zero measured, one distinct reason for absence"
      [2; 1; missing; invalid]
      [c.recorded_calls; c.measured_durations; c.missing_durations; c.invalid_durations];
    Alcotest.(check (option int)) "both calls still count" (Some 2)
      (List.hd (Runtime_spend_store.keeper_spend_rows rt)).calls;
    let grid = render_into ~cols:140 ~rows:40
        (Screen_runtime.render ~model:{ m0 with freshness; fleet; runtime = rt }) in
    assert_grid_invariants ~label:"RuntimeEfficiency/duration causes" grid
  in
  check_durations ~missing:1 ~invalid:0;
  check_durations ~missing:0 ~invalid:1;
  let bd_full = Runtime_spend_store.spend_24h_breakdown rt_full in
  Alcotest.(check bool) "model source = Spend_models_24h" true
    (bd_full.source = Runtime_spend_store.Spend_models_24h);
  Alcotest.(check (option (float 0.01))) "provider total = 82.57" (Some 82.57)
    (Observed.to_option bd_full.total_usd);
  Alcotest.(check (option (float 0.01))) "keeper attributed = 7.83" (Some 7.83)
    (Observed.to_option bd_full.keeper_attributed_usd);
  let short = Runtime_spend_store.apply_models_metrics ~observed_at:now_mono
      {models_metrics with window_minutes=30} rt_full in
  let daily_summary = Runtime_spend_store.spend_24h_breakdown in
  check_amount "30-minute models cannot replace a daily reading" (Some 7.83)
    (Observed.to_option (daily_summary short).total_usd);
  let runtime_metrics : Wire_runtime_metrics.runtime_metrics_snapshot =
    { state=Runtime_metrics_ready; observed_at_unix=Some now_unix; window_minutes=1440;
      attributed_entries=1; unattributed_entries=0; runtimes=[]; hourly_buckets=[];
      fleet_cache_hit_pct=Observed.unreported; fleet_cost_usd=Observed.known ~observed_at:now_mono 0.;
      fleet_input_tokens=100; fleet_output_tokens=4; fleet_cache_read_tokens=0;
      fleet_cache_creation_tokens=0; fleet_tool_calls=0 }
  in
  let apply_runtime snapshot =
    daily_summary (Runtime_spend_store.apply_runtime_metrics ~observed_at:now_mono snapshot short)
  in
  let free = apply_runtime runtime_metrics in
  Alcotest.(check bool) "runtime source" true (free.source = Runtime_spend_store.Spend_runtimes_24h);
  check_amount "a reported zero is a measurement" (Some 0.) (Observed.to_option free.total_usd);
  check_amount "Keeper spending stays separate" (Some 7.83) (Observed.to_option free.keeper_attributed_usd);
  List.iter (fun snapshot ->
    let b = apply_runtime snapshot in
    Alcotest.(check bool) "a partial or short runtime view is not the day"
      true (b.source = Runtime_spend_store.Spend_keeper_turns_24h))
    [{runtime_metrics with unattributed_entries=1}; {runtime_metrics with window_minutes=90}];
  let rt_unread =
    Runtime_spend_store.apply_keeper_costs ~observed_at:now_mono
      { keeper_costs with
        rows =
          List.map
            (fun (row : Wire_keeper_costs.keeper_cost_row) ->
              { row with rows_unread = true })
            keeper_costs.rows
      }
      rt_full
  in
  check_amount "unread Keeper costs stay unknown" None
    (Observed.to_option (daily_summary rt_unread).keeper_attributed_usd);
  check_amount "the model measurement is independent" (Some 82.57)
    (Observed.to_option (daily_summary rt_unread).total_usd);
  (match Runtime_spend_store.keeper_spend_table_window rt_full with
  | Runtime_spend_store.Spend_window_mtd { month = "2026-11"; days_covered = 22 } -> ()
  | Runtime_spend_store.Spend_window_mtd _
  | Runtime_spend_store.Spend_window_month_complete _
  | Runtime_spend_store.Spend_window_rolling _
  | Runtime_spend_store.Spend_window_none ->
      Alcotest.fail "expected Spend_window_mtd(2026-11, 22)");
  let g =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render
          ~model:{ m0 with freshness; fleet; runtime = rt_full }
          ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"P0-1-P0-2/RuntimeEfficiency" g;
  (* Completed past month emits Spend_window_month_complete *)
  let eff_complete =
    {
      eff_mtd with
      month = "2026-10";
      days_covered = 31;
      window_kind = Some Wire_keeper_efficiency.Efficiency_month_complete;
    }
  in
  let rt_complete =
    Runtime_spend_store.apply_efficiency ~observed_at:now_mono eff_complete rt_full
  in
  (match Runtime_spend_store.keeper_spend_table_window rt_complete with
  | Runtime_spend_store.Spend_window_month_complete { month = "2026-10"; days_covered = 31 } -> ()
  | Runtime_spend_store.Spend_window_month_complete _
  | Runtime_spend_store.Spend_window_mtd _
  | Runtime_spend_store.Spend_window_rolling _
  | Runtime_spend_store.Spend_window_none ->
      Alcotest.fail "expected Spend_window_month_complete(2026-10, 31)")

let test_browser_tab_coverage_on_screen () =
  let open Wire_browser_lane in
  let open Runtime_browser_store in
  let cols, rows = 128, 32 in
  let base = make_rich_model ~cols ~rows ~lang:Say.Lang_en in
  let client_id = "ego-space-1" in
  let active = Option.get (selected_browser_tab base.runtime) in
  let show ?(filter = "") response =
    let runtime =
      apply_browser_tabs ~observed_at:now_mono ~client_id response
        { base.runtime with filter_query = filter }
    in
    let model = { base with runtime } in
    let tabs = filtered_browser_tabs runtime in
    let grid = render_into ~cols ~rows (fun ~cache ~rect grid ->
      Runtime_browser_view.draw ~model ~cache ~rect ~tabs ~clients:(filtered_browser_clients runtime)
        ~browser_issues:[] ~theme:(Theme.of_preset model.theme_preset) ~bp:Layout.Standard grid)
    in
    assert_grid_invariants ~label:"browser tab inventory" grid;
    let text = grid_all_text grid in
    let shows needle = contains_sub ~needle ~haystack:text in
    let selected = Option.map (fun (tab : browser_tab_row) -> tab.id)
        (selected_browser_tab runtime) in
    selected, shows
  in
  let listing coverage tabs = Tabs_read { client_id; space_id = Some 1; coverage; tabs } in
  let no_tabs label expected response =
    let selected, shows = show response in
    Alcotest.(check (option int)) label None selected;
    Alcotest.(check bool) label expected (shows "No open tabs");
    shows
  in
  let full = no_tabs "confirmed empty" true (listing All_tabs []) in
  Alcotest.(check bool) "count after a complete read" true (full "Open Tabs (0)");
  let partial = no_tabs "none readable" false (listing (Partial_tabs 2) []) in
  Alcotest.(check bool) "unread entries remain visible" true (partial "Unread 2");
  let pending = no_tabs "waiting for a receipt" false Tabs_deferred in
  Alcotest.(check bool) "pending notice" true (pending "Tab read deferred");
  let denied = no_tabs "refused without a reason" false (Tabs_refused None) in
  Alcotest.(check bool) "refused notice" true (denied "Tab read refused");
  let selected, mixed = show (listing (Partial_tabs 1) [active]) in
  Alcotest.(check (option int)) "partial read keeps the known tab" (Some active.id) selected;
  Alcotest.(check bool) "missing entry beside the table" true (mixed "Unread 1");
  let selected, filtered = show ~filter:client_id (listing All_tabs [active]) in
  Alcotest.(check (option int)) "a filtered tab cannot be selected" None selected;
  Alcotest.(check bool) "filter has no matches" true (filtered "No matching tabs");
  Alcotest.(check bool) "the browser is not empty" false (filtered "No open tabs")

let test_wave2_tools_artifacts_board_renders () =
  let m_base = make_rich_model ~lang:Say.Lang_en ~cols:140 ~rows:40 in
  (* 1. Runtime_tools_usage: all 3 subviews (Usage Calls, Catalog Tree, Keeper Surface & Skills) + Tool_dive *)
  let live_dash =
    match
      Wire_tool_catalog.decode_tools_dashboard ~observed_at:now_mono
        (Yojson.Safe.from_string
           {|{"data":{"dashboardTools":{
               "totalCalls": 99,
               "distinctToolsCalled": 1,
               "registeredCount": 2,
               "tools": [
                 { "name": "masc_board_post",
                   "backendToolName": "masc_board_post",
                   "usage": { "publicNames": ["board_post"], "callCount": 99,
                               "deferredCount": 0, "failureCount": 1,
                               "durationObservedCount": 99, "p95Ms": 45.0 },
                   "description": "Post to board",
                   "directCallAllowed": true,
                   "visibility": "default",
                   "requiredPermission": null,
                   "domain": "board",
                   "family": null,
                   "surfaces": ["keeper", "mcp"],
                   "docRefs": [] },
                 { "name": "keeper_memory_search",
                   "backendToolName": "keeper_memory_search",
                   "usage": null,
                   "description": "Search memory",
                   "directCallAllowed": true,
                   "visibility": "default",
                   "requiredPermission": null,
                   "domain": "memory",
                   "family": null,
                   "surfaces": ["keeper"],
                   "docRefs": [] }
               ],
               "effectiveKeeperSurface": {
                 "__typename": "DashboardEffectiveKeeperSurfaceAvailable",
                 "keeperName": "e-masc-the-leader",
                 "runtimeId": "claude-sonnet-4",
                 "toolDelivery": "DELIVERED",
                 "toolSurfaceBytes": 6400,
                 "skillToolSurfaceBytes": 800,
                 "skillDiscoveryBytes": 200,
                 "skillBodyBytes": 400,
                 "toolSurfaceSha256": null,
                 "tools": [{ "name": "masc_board_post", "origin": "DESCRIPTOR" }],
                 "skillsLeftOut": [],
                 "laneAddonConflicts": []
               }
             }}}|})
    with
    | Ok d -> d
    | Error e -> Alcotest.fail e
  in
  let skills =
    match
      Wire_skills.decode_skills_snapshot
        (Yojson.Safe.from_string
           {|{"data":{"skills":{
               "__typename": "SkillCatalogReady",
               "snapshotRevision": "rev-1",
               "surfaces": [{
                 "__typename": "SkillInstructionSurface",
                 "reference": {
                   "identity": { "sourceId": "ws", "packageId": "ocaml-coding", "name": "ocaml-coding" },
                   "contentRevision": "sha1" },
                 "activationTool": "masc_skill",
                 "execution": "on_demand",
                 "bodyBytes": 400 }],
               "shadows": [],
               "rejections": [] }}}|})
    with
    | Ok s -> s
    | Error e -> Alcotest.fail e
  in
  let rt0 =
    m_base.runtime
    |> Runtime_state.set_tab Nav.Runtime_tools_usage
    |> Runtime_tools_store.apply_tools_dashboard ~observed_at:now_mono live_dash
    |> Runtime_skills_store.apply_skills ~observed_at:now_mono skills
  in
  let rt1 = Runtime_store.cycle_tools_subview rt0 in
  let rt2 = Runtime_store.cycle_tools_subview rt1 in
  List.iteri
    (fun idx rt ->
      let g =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_runtime.render ~model:{ m_base with runtime = rt } ~cache ~rect gr)
      in
      assert_grid_invariants ~label:(Printf.sprintf "Wave2/ToolsSub%d" idx) g)
    [ rt0; rt1; rt2 ];
  (* Tool_dive *)
  let g_td =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render_inspector ~target:(`Tool "masc_board_post")
          ~model:{ m_base with runtime = rt1 } ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave2/ToolDive" g_td;
  (* Wave 4 Layer 3: Tools_prompts_presets (4 sections) & Skill_dive invariants *)
  let rt_pp_base =
    rt2
    |> Runtime_state.set_tools_subview Runtime_state.Tools_prompts_presets
    |> Runtime_prompts_store.apply_prompts_catalog ~observed_at:now_mono
         {
           prompts =
             [
               {
                 node_id = "prompt-1";
                 key = "keeper.system";
                 category = "keeper";
                 operator_surface = "tui";
                 description = "Keeper prompt";
                 effective = "Line1\nLine2";
                 source = Prompts_graphql_t.OVERRIDE;
                 saved =
                   Some
                     {
                       node_id = "text-1";
                       key = "keeper.system";
                       value = "Line1\nLine2";
                       held_back_reason = None;
                       default_moved = false;
                       revision = "r-1";
                     };
                 revision = "r-1";
                 template_variables = [ "keeper" ];
               };
             ];
           held_back =
             [
               {
                 node_id = "text-2";
                 key = "bad.prompt";
                 value = String.make 99999 'x';
                 held_back_reason = Some "size limit";
                 default_moved = true;
                 revision = "r-2";
               };
             ];
         }
    |> Runtime_prompts_store.apply_presets_listing ~observed_at:now_mono
         {
           presets =
             [
               {
                 name = "baseline";
                 description = "Base preset";
                 created_at = "2026-11-24T00:00:00Z";
                 override_count = 1;
                 override_keys = [ "keeper.system" ];
                 keepers = [ "alice" ];
                 assignment_count = 1;
                 lane_count = 1;
               };
             ];
           unreadable = [ { name = "corrupt"; reason = "bad json" } ];
         }
    |> Runtime_prompts_store.apply_async_requests ~observed_at:now_mono
         {
           state =
             Wire_async_requests.Async_ready
               {
                 active = 1;
                 runtime_owned = 1;
                 ownership_unknown = 0;
                 record_errors_count = 0;
               };
           requests =
             [
               {
                 request_id = "req-1";
                 keeper_name = "alice";
                 submitted_by = "operator";
                 status = "running";
                 worker_ownership = Some "runtime";
                 submitted_at = Some 1700000000.0;
                 elapsed_sec = Some 1.2;
               };
             ];
         }
  in
  List.iter
    (fun (lbl, sec) ->
      let rt_s = Runtime_state.set_prompts_presets_section sec rt_pp_base in
      let g_pp =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_runtime.render ~model:{ m_base with runtime = rt_s } ~cache
              ~rect gr)
      in
      assert_grid_invariants ~label:("Wave4L3/" ^ lbl) g_pp)
    [
      ("Prompts", Runtime_state.Sec_prompts);
      ("Presets", Runtime_state.Sec_presets);
      ("Async", Runtime_state.Sec_async_requests);
    ];
  let rt_sd =
    rt2
    |> Runtime_skills_store.apply_skill_editor_loaded ~observed_at:now_mono
         ~reference:"ocaml-coding"
         {
           reference = "ocaml-coding";
           reference_json = `Assoc [];
           snapshot_revision = "rev-1";
           source_text = "---\nname: ocaml-coding\n---\n# Guide";
           access = Wire_skills.Skill_read_write;
         }
  in
  let g_sd =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render_inspector ~target:(`Skill "ocaml-coding")
          ~model:{ m_base with runtime = rt_sd } ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave4L3/SkillDive" g_sd;
  let rt_l4 =
    rt_sd
    |> Runtime_lane_runs_store.apply_exact_run_detail ~observed_at:now_mono ~run_id:"run-42"
         {
           run_id = "run-42";
           run_kind = "exact_output";
           lane = "verifier";
           subject_id = Some "task-1";
           actor = Some "alpha";
           status = "succeeded";
           started_at = Some 1700000000.0;
           elapsed_s = Some 1.25;
           selected_slot = Some "s1";
           skill_evidence_state = Some "verified";
           input_json = Some (`Assoc [ ("prompt", `String "ok") ]);
           output_json = Some (`Assoc [ ("verdict", `String "pass") ]);
           raw_json = `Assoc [ ("run_id", `String "run-42") ];
         }
    |> Runtime_addons_store.apply_lane_addon_asks ~observed_at:now_mono
         [
           {
             declaration_id = "decl-1";
             title = "Demo";
             ask_id = "ask-1";
             asked_at = 1700000000.0;
             context = None;
             study = None; study_notes = [];
             asked_for = None;
             questions =
               [
                 {
                   question_id = "q-1";
                   header = "Confirmation";
                   prompt = "Confirm?";
                   mode = Wire_approvals.Ask_single;
                   allow_free_text = false;
                   free_text_hint = None;
                   choices = [];
                 };
               ];
             resolution = Wire_approvals.Ask_open;
           };
         ]
    |> Runtime_browser_store.apply_browser_op_receipt ~observed_at:now_mono
         (Wire_browser_lane.Interaction_completed
            { target_client = "ego-space-1"; target_space = Some 1; target_tab = 42 })
  in
  let g_erd =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render_inspector ~target:(`Exact_run "run-42")
          ~model:{ m_base with runtime = rt_l4 } ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave4L4/ExactRunDive" g_erd;
  let g_ab =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render
          ~model:
            {
              m_base with
              runtime = Runtime_state.set_tab Nav.Runtime_addons_browser rt_l4;
            }
          ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave4L4/AddonsBrowserOperator" g_ab;

  (* 2. Rich HTML Artifact rendering: strips <script>, toggles [v] Raw *)
  let sel_art = Option.get (Knowledge_documents_store.selected_artifact m_base.knowledge) in
  let html_detail : Wire_artifacts.published_artifact_detail =
    {
      artifact = sel_art;
      content =
        "<html><body><script>BAD_SCRIPT_TOKEN</script><h1>Wave 2 Table</h1>\
         <table><tr><th>ColA</th><th>ColB</th></tr><tr><td>Val1</td><td>Val2</td></tr></table></body></html>";
      revisions =
        [
          {
            revision = 1;
            title = "v1";
            summary = "init";
            format = `Html;
            author = "alpha";
            created_at_unix = Some 1795250000.0;
            sha256 = sel_art.body.sha256;
            bytes = sel_art.body.bytes;
            mime_type = "text/html";
            preview = None;
            task_id = None;
            goal_id = None;
          };
        ];
      sharing = Some { access = Wire_artifacts.Shared_without_address; version = 1 };
    }
  in
  let chk : Wire_artifacts.artifact_check =
    {
      id = sel_art.id;
      revision = sel_art.revision;
      body_sha256 = sel_art.body.sha256;
      checked = true;
      change_id = "chg-1";
      changed_by = "operator";
      changed_at = "2026-11-23T05:00:00Z";
    }
  in
  let m_art_doc =
    {
      m_base with
      nav = { m_base.nav with workspace = Nav.Knowledge; zoomed = true };
      knowledge =
        m_base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_documents_store.select_artifact_by_id ~id_or_sha:sel_art.id
        |> Knowledge_documents_store.apply_artifact_detail ~observed_at:now_mono html_detail
        |> Knowledge_documents_store.apply_artifact_checks ~observed_at:now_mono
             { checks = [ chk ]; unreadable = [] }
        |> Knowledge_documents_store.set_artifact_search "Val2";
    }
  in
  let g_doc =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_knowledge.render ~model:m_art_doc ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave2/ArtifactZoomDoc" g_doc;
  let txt_doc = grid_all_text g_doc in
  Alcotest.(check bool) "Zoomed Artifacts Doc strips <script>" false
    (contains_sub ~needle:"BAD_SCRIPT_TOKEN" ~haystack:txt_doc);
  let m_art_raw =
    {
      m_art_doc with
      knowledge = Knowledge_documents_store.toggle_artifact_view_mode m_art_doc.knowledge;
    }
  in
  let g_raw =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_knowledge.render ~model:m_art_raw ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave2/ArtifactZoomRaw" g_raw;
  Alcotest.(check bool) "Zoomed Artifacts Raw shows raw HTML source" true
    (contains_sub ~needle:"<h1>Wave 2 Table</h1>" ~haystack:(grid_all_text g_raw));

  (* 3. Board thread view and nested comment selection. *)
  let p_root = Option.get (Knowledge_board_store.selected_post m_base.knowledge) in
  let c1 : Wire_board.board_comment =
    {
      id = "c-1";
      parent_id = None;
      audience_label = None;
      author = "alpha";
      author_karma = Observed.unreported;
      body = "Top level comment";
      created_at_unix = 1795252000.0;
      score = 2;
      attachments = [];
    }
  in
  let c2 : Wire_board.board_comment =
    {
      id = "c-2";
      parent_id = Some "c-1";
      audience_label = None;
      author = "하늘관측담당자";
      author_karma = Observed.known ~observed_at:now_mono 12;
      body = "Nested reply comment";
      created_at_unix = 1795252010.0;
      score = 1;
      attachments = [];
    }
  in
  let k_armed =
    let k0 =
      m_base.knowledge
      |> Knowledge_board_store.apply_thread ~observed_at:now_mono (p_root, [ c1; c2 ])
    in
    match
      Knowledge_board_store.press_vote ~target:(Knowledge_state.Vote_post p_root.id)
        ~dir:`Up k0
    with
    | `Armed k1 | `Confirmed k1 -> k1
  in
  let g_th =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_knowledge.render
          ~model:
            {
              m_base with
              nav = { m_base.nav with workspace = Nav.Knowledge; zoomed = true };
              knowledge = k_armed;
            }
          ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave2/BoardZoomThreaded" g_th;
  let reading =
    k_armed
    |> Knowledge_board_store.toggle_thread_view
    |> Knowledge_board_store.step_thread_comment ~post_id:p_root.id ~delta:1
  in
  List.iter
    (fun cols ->
      let model =
        { m_base with
          nav = { m_base.nav with workspace = Nav.Knowledge; zoomed = true };
          knowledge = reading }
      in
      let grid =
        render_into ~cols ~rows:40 (fun ~cache ~rect gr ->
            Screen_knowledge.render ~model ~cache ~rect gr)
      in
      assert_grid_invariants ~label:"Board/reading a nested comment" grid)
    [ 40; 140 ];
  let selected_reply =
    reading
    |> Knowledge_board_store.selected_thread_comment ~post_id:p_root.id
    |> Option.map (fun (row : Knowledge_state.threaded_comment) ->
           (row.comment.id, row.comment.parent_id, Observed.to_option row.comment.author_karma))
  in
  Alcotest.(check (option (triple string (option string) (option int))))
    "Selecting the nested comment preserves its parent and author credits"
    (Some (c2.id, Some c1.id, Some 12)) selected_reply

let test_layer3_repos_prs_git_drift () =
  let m_base = make_rich_model ~lang:Say.Lang_en ~cols:140 ~rows:40 in
  let sel_repo = Option.get (Infra_store.selected_repository m_base.infra) in
  let pull : Wire_infra.repository_pull_row =
    {
      number = 54666;
      draft = false;
      checks = PASSING;
      review = APPROVED;
      mergeable = MERGEABLE;
      author = Some "jeong-sik";
      keeper = None;
      title = Some "Operator visibility wave";
      head_review = REVIEWED_ON_HEAD;
      head_approved = Some true;
    }
  in
  let with_pulls pulls : Wire_infra.repository_list =
    {
      repositories =
        [ { sel_repo with pulls = Pulls_read { pulls; undecodable = 0 } } ];
      reader_problem = None;
      repositories_error = None;
    }
  in
  let repo_obs : Wire_infra.repository_observation =
    {
      repo_id = sel_repo.id;
      git_status = Wire_infra.Worktree_changed { changed_files = 3; conflicted_files = 0 };
      sync_currency = Compared_with_ref { target_ref = "origin/main"; behind = 2; ahead = 1 };
    }
  in
  let m_repo =
    {
      m_base with
      infra =
        m_base.infra
        |> Infra_store.set_tab Nav.Infra_repos_changes
        |> Infra_store.apply_repositories ~observed_at:now_mono
             (with_pulls [ pull ])
        |> Infra_store.apply_repository_detail ~repo_id:sel_repo.id
             ~observed_at:now_mono repo_obs;
    }
  in
  let g_repo =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_infra.render ~model:m_repo ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Layer3/InfraReposPRsAndDrift" g_repo;

  let compact = Model.initial ~auth_session:Rbac.admin_session ~cols:90 ~rows:20 ~lang:Say.Lang_en () in
  let compact =
    { compact with infra = m_repo.infra;
      nav = { compact.nav with workspace = Nav.Infra; pane_index = 2 } }
  in
  let two_pulls =
    { compact with infra = Infra_store.apply_repositories ~observed_at:now_mono
        (with_pulls [ pull; { pull with number = 54667 } ]) compact.infra }
  in
  let diff_end model =
    let last, _ = Update_nav_move.apply_move model Masc_tui_keymap.Keymap.End in
    last.infra.diff_scroll_offset
  in
  Alcotest.(check int) "an undisplayed pull leaves the final diff line reachable"
    (diff_end compact) (diff_end two_pulls)

(* [Knowledge_scroll_limits] measures the Wiki card with the layout [Screen_knowledge]
   draws. Checked zoomed (stacked body), split on a wide screen (TOC rail),
   and with only the index summary loaded:
   - the max scroll is where the drawn card stops moving: one line more
     changes nothing and one line less changes the frame;
   - [>] picks the link below the first screenful, and the drawn card shows
     it reversed.
   The paragraphs wrap, so a width that differs between the two sides also
   changes the line count. *)
let test_wiki_card_scroll_matches_the_drawn_card () =
  let paragraph i =
    String.concat " " (List.init 40 (fun j -> Printf.sprintf "w%d-%d" i j))
  in
  let long_text = String.concat "\n\n" (List.init 40 paragraph) in
  let page_a : Wire_wiki.wiki_page_detail =
    {
      page = "page-a";
      slug = "page-a";
      file = "page-a.md";
      frontmatter =
        {
          title = "page-a";
          summary = "";
          source = Wire_wiki.Source_observation;
          author = "alpha";
          created = "2026-11-20";
          updated = "2026-11-22";
          revision = 1;
          tags = [];
        };
      sha256 = "sha-page-a";
      body_markdown = long_text ^ "\n\nSee [B](page-b.md).";
      outgoing_links =
        [
          {
            text = "B";
            target = Wire_wiki.Link_page { slug = "page-b"; exists = true };
            raw = "page-b.md";
            line = 1;
          };
        ];
      embeds = [];
      backlinks = [ "page-b" ];
      lint_findings = [];
    }
  in
  let summary slug text : Wire_wiki.wiki_page_summary =
    {
      slug;
      file = slug ^ ".md";
      title = slug;
      summary = text;
      source = Wire_wiki.Source_observation;
      author = "alpha";
      created = "2026-11-20";
      updated = "2026-11-22";
      revision = 1;
      tags = [];
      backlink_count = 0;
      outgoing_link_count = 0;
      sources_count = 0;
      hearsay_count = 0;
      sha256 = "sha-" ^ slug;
    }
  in
  let idx : Wire_wiki.wiki_index =
    {
      pages_total = 2;
      pages = [ summary "page-a" long_text; summary "page-b" "About page-b" ];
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
              orphan = 0;
              orphan_unconfirmed = 0;
              missing_sources = 0;
              hearsay_only = 0;
              unreadable_page = 0;
              revision_log_gap = 0;
              revision_log_hole = 0;
              duplicate_title_candidates = 0;
            };
          orphans = [];
          duplicate_title_candidates = [];
        };
    }
  in
  let model ~cols ~rows ~zoomed ~pane_index ~loaded =
    let m0 =
      Model.initial ~auth_session:Rbac.admin_session ~cols ~rows
        ~lang:Say.Lang_en ()
    in
    let index =
      Knowledge_state.empty
      |> Knowledge_store.set_tab Nav.Knowledge_wiki
      |> Knowledge_documents_store.apply_wiki_index ~observed_at:now_mono idx
    in
    let knowledge =
      (if loaded then
         Knowledge_documents_store.set_wiki_page ~slug:"page-a"
           (Observed.known ~observed_at:now_mono page_a)
           index
       else index)
      |> Knowledge_documents_store.select_wiki_slug ~slug:"page-a"
    in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; zoomed; pane_index };
      knowledge;
    }
  in
  (* Chrome hands the screen an inset body rect (x > 0) of the size
     [Pane_layout.inner_body_width] x [Pane_layout.inner_body_height]. *)
  let draw (m : Model.t) =
    let w = Pane_layout.inner_body_width m and h = Pane_layout.inner_body_height m in
    let grid = Cell_grid.create ~cols:(w + 1) ~rows:(h + 1) in
    let cache = Card.Cache.create () in
    Screen_knowledge.render ~model:m ~cache ~rect:(Rect.make ~x:1 ~y:1 ~w ~h)
      grid;
    grid
  in
  let at_scroll (m : Model.t) n =
    grid_all_text
      (draw { m with knowledge = { m.knowledge with detail_scroll_offset = n } })
  in
  let check_max_scroll label (m : Model.t) =
    let s = Knowledge_scroll_limits.knowledge_detail_max_scroll m in
    Alcotest.(check bool) (label ^ ": the card scrolls") true (s > 0);
    Alcotest.(check bool)
      (label ^ ": one line past the max scroll draws the same frame") true
      (String.equal (at_scroll m s) (at_scroll m (s + 1)));
    Alcotest.(check bool)
      (label ^ ": one line before the max scroll draws another frame") false
      (String.equal (at_scroll m (s - 1)) (at_scroll m s))
  in
  let reversed_cells grid =
    let n = ref 0 in
    for y = 0 to Cell_grid.rows grid - 1 do
      for x = 0 to Cell_grid.cols grid - 1 do
        if Attr.has (Cell_grid.get grid ~x ~y).style.attrs Attr.reverse then
          incr n
      done
    done;
    !n
  in
  List.iter
    (fun (label, cols, rows, zoomed, pane_index) ->
      let m = model ~cols ~rows ~zoomed ~pane_index ~loaded:true in
      Alcotest.(check bool) (label ^ ": the page card is the wiki detail") true
        (Pane_focus.is_wiki_detail_active m);
      check_max_scroll label m;
      let picked, _ = Wiki_links.step_wiki_link ~now:now_mono ~delta:1 m in
      Alcotest.(check (option string)) (label ^ ": > picks the link")
        (Some "page-b.md")
        (Knowledge_documents_store.selected_wiki_link ~slug:"page-a" picked.knowledge);
      Alcotest.(check bool) (label ^ ": > scrolls past the first screenful")
        true
        (picked.knowledge.detail_scroll_offset > 0);
      let unpicked =
        {
          picked with
          knowledge =
            Knowledge_documents_store.select_wiki_link ~slug:"page-a" None
              picked.knowledge;
        }
      in
      Alcotest.(check int) (label ^ ": the picked link is drawn reversed") 1
        (reversed_cells (draw picked) - reversed_cells (draw unpicked)))
    [ ("zoomed 140x40", 140, 40, true, 0); ("split 220x50", 220, 50, false, 1) ];
  check_max_scroll "summary only, split 220x50"
    (model ~cols:220 ~rows:50 ~zoomed:false ~pane_index:1 ~loaded:false)

(* The reader's place can lie past the end of this pane: a zoomed pane has fewer
   rows, the media view reads further down, and a revision can be shorter. *)
let test_artifact_pane_past_its_end_shows_its_last_row () =
  let artifact revision : Wire_artifacts.artifact_entry =
    {
      id = "art-report";
      revision;
      title = "Report";
      summary = "";
      author = "alpha";
      created_at_unix = now_unix;
      body = { sha256 = "sha"; bytes = 0; mime = "text/html" };
    }
  in
  let row revision : Wire_artifacts.artifact_revision_summary =
    { revision; title = "Report"; summary = ""; format = `Html; author = "alpha";
      created_at_unix = None; sha256 = "sha"; bytes = 0; mime_type = "text/html";
      preview = None; task_id = None; goal_id = None }
  in
  let read revision ~paragraphs (m : Model.t) =
    let words = String.concat " " (List.init 60 (Fun.const "word")) in
    let detail : Wire_artifacts.published_artifact_detail =
      {
        artifact = artifact revision;
        content =
          String.concat ""
            (List.init paragraphs (fun i -> Printf.sprintf "<p>%d %s</p>" i words));
        revisions = List.init revision (fun i -> row (revision - i));
        sharing = None;
      }
    in
    { m with
      knowledge =
        Knowledge_documents_store.apply_artifact_detail ~observed_at:now_mono detail
          m.knowledge }
  in
  let press ?(mods = Input_decoder.no_mods) key (m : Model.t) =
    fst (Update.step ~now:now_mono m (Msg.Key_event { key; mods }))
  in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
      ~lang:Say.Lang_en ()
  in
  let at_the_end : Model.t =
    { m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; pane_index = 1 };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_documents_store.apply_artifacts ~observed_at:now_mono [ artifact 1 ] }
    |> read 1 ~paragraphs:200
    |> press Input_decoder.End
  in
  (* The list of revisions follows the text, the oldest one last. *)
  let shows_its_last_row label (m : Model.t) =
    let w = Pane_layout.inner_body_width m and h = Pane_layout.inner_body_height m in
    let grid = Cell_grid.create ~cols:(w + 1) ~rows:(h + 1) in
    Screen_knowledge.render ~model:m ~cache:(Card.Cache.create ())
      ~rect:(Rect.make ~x:1 ~y:1 ~w ~h) grid;
    Alcotest.(check bool) label true
      (contains_sub ~needle:"r1 · Report" ~haystack:(grid_all_text grid))
  in
  shows_its_last_row "at the end" at_the_end;
  shows_its_last_row "a shorter revision" (read 2 ~paragraphs:20 at_the_end);
  let zoomed =
    { at_the_end with nav = { at_the_end.nav with zoomed = true; pane_index = 0 } }
  in
  shows_its_last_row "zoomed" zoomed;
  let last_place = Knowledge_scroll_limits.knowledge_detail_max_scroll zoomed in
  Alcotest.(check int) "the first step up leaves the last row" (last_place - 1)
    (press Input_decoder.Up zoomed).knowledge.detail_scroll_offset;
  let in_media_view =
    zoomed |> press (Input_decoder.Char "M") |> press Input_decoder.End
  in
  Alcotest.(check bool) "the media view reads further down" true
    (in_media_view.knowledge.detail_scroll_offset > last_place);
  shows_its_last_row "back from the media view"
    (press Input_decoder.Escape in_media_view);
  shows_its_last_row "from the media view to the menu"
    (press
       ~mods:{ Input_decoder.ctrl = true; alt = false; shift = false }
       (Input_decoder.Char "b") in_media_view)

let test_screen_file_peek_classify_modes () =
  let describe_mode = function
    | Screen_file_peek.Peek_code (Some Code_lexer.Ocaml) -> "code:ocaml"
    | Screen_file_peek.Peek_code (Some Code_lexer.Json) -> "code:json"
    | Screen_file_peek.Peek_code (Some Code_lexer.Markdown) -> "code:markdown"
    | Screen_file_peek.Peek_code (Some (Code_lexer.Diff _)) -> "code:diff"
    | Screen_file_peek.Peek_code
        (Some
          ( Code_lexer.Bash | Code_lexer.Yaml
          | Code_lexer.Toml | Code_lexer.Sql | Code_lexer.C_like
          | Code_lexer.Python | Code_lexer.Css )) ->
        "code:other"
    | Screen_file_peek.Peek_code None -> "code:none"
    | Screen_file_peek.Peek_json _ -> "json"
    | Screen_file_peek.Peek_diff (_ :: _) -> "diff:nonempty"
    | Screen_file_peek.Peek_diff [] -> "diff:empty"
    | Screen_file_peek.Peek_markdown -> "markdown"
    | Screen_file_peek.Peek_alphatex -> "alphatex"
    | Screen_file_peek.Peek_media { kind_label } ->
        Printf.sprintf "media:%s" kind_label
  in
  let check_mode ?(line = 1) label expected ~path ~content =
    Alcotest.(check string) label expected
      (describe_mode (Screen_file_peek.classify_peek ~line ~path ~content))
  in
  check_mode ".ml -> code:ocaml" "code:ocaml" ~path:"lib/foo.ml" ~content:"let x = 1";
  check_mode "valid .json -> json" "json" ~path:"data.json" ~content:"{\"a\":1}";
  check_mode "malformed .json -> code:json" "code:json" ~path:"broken.json" ~content:"{bad";
  check_mode ".diff -> diff:nonempty" "diff:nonempty" ~path:"change.diff"
    ~content:"--- a/x\n+++ b/x\n@@ -1,1 +1,1 @@\n-old\n+new\n";
  check_mode ".md -> markdown" "markdown" ~path:"README.md" ~content:"# Title";
  check_mode ".atex -> alphatex" "alphatex" ~path:"riff.atex" ~content:"0.6 2.6";
  check_mode ".wav -> media:AUDIO" "media:AUDIO" ~path:"clip.wav" ~content:"RIFF";
  check_mode ".mid -> media:MIDI" "media:MIDI" ~path:"song.mid" ~content:"MThd";
  check_mode ".mp4 -> media:VIDEO" "media:VIDEO" ~path:"demo.mp4" ~content:"ftyp";
  check_mode ".pdf -> media:PDF" "media:PDF" ~path:"spec.pdf" ~content:"%PDF";
  check_mode ".doc -> media:DOC" "media:DOC" ~path:"legacy.doc" ~content:"OLE2";
  check_mode ".xls -> media:XLS" "media:XLS" ~path:"sheet.xls" ~content:"OLE2";
  check_mode ".ppt -> media:PPT" "media:PPT" ~path:"deck.ppt" ~content:"OLE2";
  (* Target-line > 1 keeps 1:1 source code mode for non-1:1 rich renderers *)
  check_mode ~line:12 ".json at target line -> code:json" "code:json"
    ~path:"data.json" ~content:"{\"a\":1}";
  check_mode ~line:8 ".md at target line -> code:markdown" "code:markdown"
    ~path:"README.md" ~content:"# Title\nbody";
  check_mode ~line:4 ".diff at target line -> code:diff" "code:diff"
    ~path:"change.diff" ~content:"--- a/x\n+++ b/x\n@@ -1,1 +1,1 @@\n-old\n+new\n";
  check_mode ~line:3 ".atex at target line -> code:none" "code:none"
    ~path:"riff.atex" ~content:"0.6 2.6";
  (* Rendered-row scroll upper bound makes minified JSON & wrapped Markdown scrollable *)
  let theme = Theme.of_preset Theme.Midnight in
  let minified_json = "{\"a\":1,\"b\":{\"c\":2,\"d\":3,\"e\":4,\"f\":5}}" in
  let json_max =
    File_peek_mode.max_scroll ~theme ~width:60 ~height:3 ~path:"data.json"
      ~line:1 ~content:minified_json
  in
  Alcotest.(check bool) "single-line minified JSON tree has positive max_scroll"
    true (json_max > 0);
  let long_md =
    "This is a single long Markdown paragraph that wraps across several terminal rows at narrow width."
  in
  let md_max =
    File_peek_mode.max_scroll ~theme ~width:24 ~height:2 ~path:"doc.md" ~line:1
      ~content:long_md
  in
  Alcotest.(check bool) "wrapped single-line Markdown has positive max_scroll"
    true (md_max > 0)

let test_sandbox_d5_progressive_disclosure () =
  let metrics ~calls ~failures : Wire_infra.tool_metrics_24h =
    let latency = if calls = 0 then Observed.absent else Observed.known ~observed_at:now_mono 1. in
    Wire_infra.Tools_measured
      { coverage = All_recorded; calls; failures; deferred = 0;
        p50_ms = latency; p95_ms = latency; max_ms = latency;
        failure_classes =
          { dependency_unavailable = 0; runtime_failure = 0; policy_rejection = 0;
            workflow_rejection = 0; operator_cancelled = 0; unclassified = failures } }
  in
  let metrics_zero = metrics ~calls:0 ~failures:0 in
  let empty_snap : Wire_infra.sandboxes_snapshot =
    {
      probe_state = Wire_infra.Probe_fresh now_unix;
      microvm_declared = 0;
      microvm_running = 0;
      microvm_sockets_present = 0;
      microvm_shim_mismatch = 0;
      ssh_pools_count = 0;
      ssh_keepers_count = 0;
      ssh_unbound_keepers_count = 0;
      ssh_active_sessions = Observed.unreported;
      ssh_max_sessions = 0;
      docker_keepers_count = 0;
      microvm_guests = [];
      ssh_pools = [];
      ssh_unbound_keepers = [];
      docker_keepers = [];
      fleet_metrics_24h = metrics_zero;
      volume_gc_report = None; cleanup = Tui_sandbox_fixture.no_cleanup;
      host_storage = None;
      unobserved_reasons = [];
    }
  in
  let empty_wide =
    Sandbox_inspection.summary_layout ~wide:true
      empty_snap
  in
  let empty_compact =
    Sandbox_inspection.summary_layout ~wide:false
      empty_snap
  in
  Alcotest.(check bool) "empty hides microvm card" false
    empty_wide.show_microvm_card;
  Alcotest.(check bool) "empty hides ssh card" false empty_wide.show_ssh_card;
  Alcotest.(check bool) "empty hides storage card" false
    empty_wide.show_storage_card;
  Alcotest.(check bool) "empty has no storage alert lead" false
    empty_wide.storage_first;
  Alcotest.(check int) "empty wide has a quiet row and pending report" 2
    empty_wide.top_height;
  Alcotest.(check int) "empty compact has a quiet row and pending report" 2
    empty_compact.top_height;
  Alcotest.(check int) "empty lists 4 quiet empty groups" 4
    (List.length empty_wide.quiet_empty_groups);
  let guest : Wire_infra.microvm_guest =
    {
      keeper = "alpha";
      backend = "apple_container";
      guest_name = "vm-alpha";
      presence = Masc_tui_protocol.Sandboxes_graphql_t.Gp_running;
      agent_socket = Wire_infra.Socket_present { path_basename = Some "a.sock" };
      shim_parity = Wire_infra.Shim_matched "abc123";
      network_mode = Wire_infra.Net_inherit;
      cpus = Observed.known ~observed_at:now_mono 2;
      memory_mib = Observed.known ~observed_at:now_mono 1024;
      volume = Wire_infra.Volume_declared "vol-alpha";
      metrics_24h = metrics_zero;
    }
  in
  let ok_storage =
    `Assoc
      [ ("status", `String "ok"); ("health_status", `String "healthy") ]
  in
  let alert_storage =
    `Assoc
      [
        ("status", `String "ok");
        ("health_status", `String "exhausted_enospc");
        ("storage_space_exhaustion_observations_total", `Int 2);
      ]
  in
  let vm_only =
    Sandbox_inspection.summary_layout ~wide:true
      {
        empty_snap with
        microvm_declared = 1;
        microvm_running = 1;
        microvm_guests = [ guest ];
        host_storage = Some ok_storage;
      }
  in
  Alcotest.(check bool) "vm_only shows microvm card" true
    vm_only.show_microvm_card;
  Alcotest.(check bool) "vm_only hides empty ssh card" false
    vm_only.show_ssh_card;
  Alcotest.(check bool) "vm_only keeps healthy storage after vm" false
    vm_only.storage_first;
  Alcotest.(check int) "vm_only lists 3 quiet empty groups" 3
    (List.length vm_only.quiet_empty_groups);
  Alcotest.(check int) "vm_only reserves the card, quiet row and pending report" 7
    vm_only.top_height;
  let vm_alert =
    Sandbox_inspection.summary_layout ~wide:true
      {
        empty_snap with
        microvm_declared = 1;
        microvm_running = 1;
        microvm_guests = [ guest ];
        host_storage = Some alert_storage;
      }
  in
  Alcotest.(check bool) "ENOSPC alert moves storage card first" true
    vm_alert.storage_first;
  let vm_alert_compact =
    Sandbox_inspection.summary_layout ~wide:false
      {
        empty_snap with
        microvm_declared = 1;
        microvm_running = 1;
        microvm_guests = [ guest ];
        host_storage = Some alert_storage;
      }
  in
  Alcotest.(check bool) "compact ENOSPC alert leads with storage" true
    vm_alert_compact.storage_first;
  Alcotest.(check int) "compact vm_alert lists 3 quiet empty groups" 3
    (List.length vm_alert_compact.quiet_empty_groups);
  Alcotest.(check int) "compact vm_alert reserves the pending report below the cards"
    6 vm_alert_compact.top_height;
  (* A Keeper whose cleanup asks for a look is named above the list, and its
     own rows say why. *)
  let result ~keeper ~outcome ~needs_look : Sandboxes_graphql_t.keeper_cleanup_result =
    { cr_keeper = keeper; cr_step = Cs_guest_builds; cr_outcome = outcome;
      cr_reason = None; cr_needs_look = needs_look; cr_removed = None;
      cr_not_removed = None; cr_finished_at = now_unix }
  in
  let failed = result ~keeper:"alpha" ~outcome:Co_failed ~needs_look:true in
  let stopped = result ~keeper:"beta" ~outcome:Co_not_running ~needs_look:false in
  let cleanup_snap cleanup_results =
    { empty_snap with
      cleanup =
        { cleanup_pass =
            Some
              { cleanup_still_running = [ "alpha" ];
                cleanup_unreadable = [ { cu_keeper = "gone"; cu_reason = "toml" } ] };
          cleanup_results } }
  in
  let to_check = cleanup_snap [ stopped; failed ] in
  Alcotest.(check (list string)) "each Keeper to check once" [ "alpha"; "gone" ]
    (Sandbox_inspection.cleanup_to_check to_check.cleanup);
  List.iter
    (fun wide ->
      Alcotest.(check bool) "a cleanup to check shows the storage card" true
        (Sandbox_inspection.summary_layout ~wide to_check)
          .show_storage_card)
    [ true; false ];
  let cleanup_rows ?(snapshot = to_check) keeper =
    let infra = Infra_store.apply_sandboxes ~observed_at:now_mono snapshot Infra_store.empty in
    (Sandbox_inspection.layout ~zoomed:false ~height:40 ~infra
       (Wire_infra.Sandbox_microvm { guest with keeper }))
      .rows
    |> List.filter_map (function
         | Sandbox_inspection.Cleanup cleanup -> Some cleanup
         | _ -> None)
  in
  Alcotest.(check bool) "a Keeper's own cleanup rows" true
    (cleanup_rows "alpha" = Sandbox_inspection.[ Still_running; Finished failed ]
     && cleanup_rows "beta" = Sandbox_inspection.[ Finished stopped ]
     && cleanup_rows "gone" = Sandbox_inspection.[ Declaration_unread "toml" ]
     && cleanup_rows "delta" = []);
  let before_the_first_pass =
    { empty_snap with cleanup = { cleanup_pass = None; cleanup_results = [] } }
  in
  Alcotest.(check bool) "a cleanup that has not run is not one that found nothing" true
    (cleanup_rows ~snapshot:before_the_first_pass "delta"
     = Sandbox_inspection.[ Not_run_yet ]);
  (* What was not read is said, and is not the same as no old volumes. *)
  let with_left_volumes fields =
    { empty_snap with volume_gc_report = Some (`Assoc [ "left_volumes", `Assoc fields ]) }
  in
  let reading snap =
    let layout = Sandbox_inspection.summary_layout ~wide:false snap in
    Sandbox_inspection.left_volumes snap, List.map snd layout.volume_lines
  in
  let left_volumes fields = reading (with_left_volumes fields) in
  let skipped =
    { empty_snap with volume_gc_report =
        Some (`Assoc [ "outcome", `String "skipped"; "reason", `String "no container service" ]) }
  in
  let no_count =
    { empty_snap with volume_gc_report = Some (`Assoc [ "outcome", `String "failed" ]) }
  in
  let counts count size_bytes size_unknown records_not_read =
    [ "count", `Int count; "size_bytes", `Int size_bytes; "size_unknown", `Int size_unknown;
      "records_not_read", `Int records_not_read ]
  in
  let counted count size_bytes size_unknown records_not_read =
    left_volumes (counts count size_bytes size_unknown records_not_read)
  in
  let measured : Sandbox_inspection.observed_volumes =
    { count = 3; size_bytes = 2 * 1024 * 1024 * 1024; size_unknown = 1 }
  in
  Alcotest.(check bool) "waiting for the first report" true
    (reading empty_snap = (Sandbox_inspection.Report_pending, [ false ]));
  Alcotest.(check bool) "skipping a pass does not count any volumes" true
    (reading skipped = (Sandbox_inspection.Report_skipped, [ false ]));
  Alcotest.(check bool) "a report without a count is not zero" true
    (reading no_count = (Sandbox_inspection.Count_unavailable, [ true ]));
  Alcotest.(check bool) "an inconsistent zero is not a complete count" true
    (counted 0 0 1 0 = (Sandbox_inspection.Count_unavailable, [ true ]));
  Alcotest.(check bool) "only a verified empty inventory is quiet" true
    (counted 0 0 0 0 =
       (Sandbox_inspection.Counted { count = 0; size_bytes = 0; size_unknown = 0 }, []));
  Alcotest.(check bool) "every record read, some sizes unknown" true
    (counted 3 measured.size_bytes 1 0 = (Sandbox_inspection.Counted measured, [ false ]));
  Alcotest.(check bool) "an unreadable record precludes a zero total" true
    (counted 0 0 0 1 =
       (Sandbox_inspection.Partially_read { records_not_read = 1; observed = None }, [ true ]));
  Alcotest.(check bool) "warn and retain the observed subtotal" true
    (counted 3 measured.size_bytes 1 2 =
       (Sandbox_inspection.Partially_read { records_not_read = 2; observed = Some measured }, [ true; true ]));
  Alcotest.(check bool) "no reading at all" true
    (left_volumes [ "error", `String "no answer" ] = (Sandbox_inspection.Not_read "no answer", [ true ]));
  let catalog_unavail_snap : Wire_infra.sandboxes_snapshot =
    {
      empty_snap with
      unobserved_reasons =
        [
          {
            Wire_infra.scope = "remote_ssh_endpoints";
            reason = "unreadable";
          };
        ];
    }
  in
  let busy_partial =
    let report =
      `Assoc
        [ "left_volumes", `Assoc (counts 3 measured.size_bytes 1 2)
        ; "outcome", `String "failed"
        ; "reason", `String "no image" ]
    in
    { catalog_unavail_snap with
      microvm_declared = 1;
      microvm_running = 1;
      microvm_guests = [ guest ];
      host_storage = Some alert_storage;
      volume_gc_report = Some report }
  in
  List.iter
    (fun wide ->
      let layout = Sandbox_inspection.summary_layout ~wide busy_partial in
      Alcotest.(check bool) "a partial count does not mask a disk alert" true layout.storage_first;
      Alcotest.(check bool) "only the independent GC outcome remains" true
        (layout.gc_details =
           Some (`Assoc [ "outcome", `String "failed"; "reason", `String "no image" ]));
      Alcotest.(check bool) "an unread record without other GC details" true
        ((Sandbox_inspection.summary_layout ~wide (with_left_volumes (counts 0 0 0 1))).gc_details
         = None))
    [ true; false ];
  let catalog_unavail_wide =
    Sandbox_inspection.summary_layout ~wide:true
      catalog_unavail_snap
  in
  let catalog_unavail_compact =
    Sandbox_inspection.summary_layout ~wide:false
      catalog_unavail_snap
  in
  Alcotest.(check bool) "catalog_unavailable keeps ssh card visible" true
    catalog_unavail_wide.show_ssh_card;
  Alcotest.(check int) "catalog_unavailable lists only microVM 0 & Docker 0" 2
    (List.length catalog_unavail_wide.quiet_empty_groups);
  Alcotest.(check int) "compact keeps SSH, storage, quiet groups and the pending report"
    6 catalog_unavail_compact.top_height;
  (* Verify render invariants on loaded empty, compact alert, and catalog_unavailable snapshots *)
  List.iter
    (fun (label, snap) ->
      List.iter
        (fun (cols, rows) ->
          List.iter
            (fun lang ->
              let m0 =
                Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang
                  ()
              in
              let m =
                {
                  m0 with
                  infra =
                    m0.infra
                    |> Infra_store.set_tab Nav.Infra_sandboxes
                    |> Infra_store.apply_sandboxes ~observed_at:now_mono snap;
                }
              in
              let grid =
                render_into ~cols ~rows (fun ~cache ~rect g ->
                    Screen_infra.render ~model:m ~cache ~rect g)
              in
              assert_grid_invariants
                ~label:(Printf.sprintf "%s/%dx%d/%s" label cols rows
                          (Say.lang_code lang))
                grid)
            [ Say.Lang_ko; Say.Lang_en ])
        [ (140, 40); (100, 28); (90, 28) ])
    [
      ("Sandboxes/empty", empty_snap);
      ("Sandboxes/skipped", skipped);
      ("Sandboxes/no-count", no_count);
      ("Sandboxes/complete-empty", with_left_volumes (counts 0 0 0 0));
      ("Sandboxes/records-unread", with_left_volumes (counts 0 0 0 1));
      ("Sandboxes/partial", with_left_volumes (counts 3 measured.size_bytes 1 2));
      ("Sandboxes/partial-with-alert", busy_partial);
      ( "Sandboxes/vm-alert"
      , {
          empty_snap with
          microvm_declared = 1;
          microvm_running = 1;
          microvm_guests = [ guest ];
          host_storage = Some alert_storage;
        } );
      ("Sandboxes/catalog-unavailable", catalog_unavail_snap);
    ];
  let col_ids cols = List.map (fun (c : Table.column) -> c.id) cols in
  Alcotest.(check (list string))
    "empty entries keep core columns only"
    [ "keeper"; "backend"; "status" ]
    (col_ids (Infra_table_columns.sandboxes []));
  Alcotest.(check (list string))
    "declared entries keep core columns only"
    [ "keeper"; "backend"; "status" ]
    (col_ids
       (Infra_table_columns.sandboxes
          [
            Infra_store.Declared
              { keeper = "decl-k"; profile = Wire_keepers_roster.Profile_microvm };
          ]));
  Alcotest.(check (list string))
    "microvm with zero metrics drops rtt and fail24"
    [ "keeper"; "backend"; "status"; "host_pool"; "network"; "shim_acct" ]
    (col_ids
       (Infra_table_columns.sandboxes
          [ Infra_store.Reported (Wire_infra.Sandbox_microvm guest) ]));
  let ssh_pool : Wire_infra.ssh_pool =
    {
      pool_name = "pool-a";
      host = "127.0.0.1";
      port = 22;
      unix_user = "ops";
      remote_root = "/srv";
      private_home = true;
      max_sessions = 4;
      active_sessions = Observed.known ~observed_at:now_mono 1;
      reachability =
        Wire_infra.Ssh_reachable
          { rtt_ms = 12.0; measured_at_unix = now_unix };
      accounts = [];
      keeper_sessions = [];
      metrics_24h = metrics_zero;
    }
  in
  let ssh_session : Wire_infra.ssh_keeper_session =
    {
      keeper = "ssh-k";
      last_dispatch = `Null;
      metrics_24h = metrics ~calls:5 ~failures:1;
    }
  in
  Alcotest.(check (list string))
    "reachable ssh with metrics keeps rtt and fail24, drops network"
    [ "keeper"; "backend"; "status"; "rtt"; "host_pool"; "shim_acct"; "fail24" ]
    (col_ids
       (Infra_table_columns.sandboxes
          [
            Infra_store.Reported
              (Wire_infra.Sandbox_ssh_keeper { session = ssh_session; pool = ssh_pool });
          ]))

let test_put_clipped_keeps_spaces () =
  (* The columns taken, and where [a] and [b] are, from the left edge. *)
  let drawn text =
    let grid = Cell_grid.create ~cols:12 ~rows:1 in
    let took =
      Domain_helpers.put_clipped ~grid
        ~clip:(Rect.make ~x:0 ~y:0 ~w:12 ~h:1)
        ~x:0 ~y:0 ~max_w:12 ~style:Style.default text
    in
    let at letter =
      List.find_opt
        (fun x -> (Cell_grid.get grid ~x ~y:0).glyph = Cell_grid.Ascii letter)
        (List.init 12 Fun.id)
    in
    (took, (at 'a', at 'b'))
  in
  let shown = Alcotest.(pair int (pair (option int) (option int))) in
  Alcotest.check shown "spaces before, between and after" (7, (Some 2, Some 5))
    (drawn "  a  b ");
  Alcotest.check shown "a line break and the indent after it" (5, (Some 2, Some 4))
    (drawn "  a\n\n      b")

(* A closed post. A row of the list does not name the later post. *)
let closed_for closed_successor : Wire_board.board_post_extras =
  {
    audience_label = None;
    author_version = None;
    closed_by = Some "alpha";
    closed_summary = None;
    closed_successor;
    flair_label = None;
    reactions = None;
  }

let closed_post : Wire_board.board_post =
  {
    id = "p-closed";
    node_id = "node-p-closed";
    title = "Release v1";
    body = "First note";
    author = "alpha";
    hearth = None;
    post_kind = Some Wire_board.Human_post;
    visibility = Some Wire_board.Vis_public;
    created_at_unix = now_unix;
    updated_at_unix = None;
    score = 0;
    comment_count = 0;
    author_karma = Observed.unreported;
    line = None;
    extras = Some (closed_for None);
    pinned = false;
    attachments = [];
    typed_media = [];
  }

let board_with ?(unreadable_sources = []) ~zoomed post =
  let m =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
      ~lang:Say.Lang_en ()
  in
  {
    m with
    nav = { m.nav with workspace = Nav.Knowledge; zoomed };
    knowledge =
      Knowledge_board_store.apply_board ~observed_at:now_mono
        { Wire_board.posts = [ post ]; has_more = false; unreadable_sources }
        m.knowledge;
  }

let after_its_thread post comments (m : Model.t) =
  {
    m with
    knowledge =
      Knowledge_board_store.apply_thread ~observed_at:now_mono (post, comments)
        m.knowledge;
  }

let board_shows needle model =
  let grid =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect grid ->
        Screen_knowledge.render ~model ~cache ~rect grid)
  in
  assert_grid_invariants ~label:"Board" grid;
  contains_sub ~needle ~haystack:(grid_all_text grid)

let test_a_closed_post_leads_to_the_later_one () =
  let read =
    { closed_post with extras = Some (closed_for (Some "Release v2")) }
  in
  Alcotest.(check bool) "once its thread is read" true
    (board_shows "Release v2"
       (after_its_thread read [] (board_with ~zoomed:true closed_post)))

let test_a_file_that_cannot_be_given_is_told () =
  let not_given attachment_id detail =
    [ Wire_board.Not_given { attachment_id; detail } ]
  in
  let post =
    { closed_post with attachments = not_given "att_1" "no such file" }
  in
  let comment : Wire_board.board_comment =
    {
      id = "c-1";
      parent_id = None;
      author = "beta";
      author_karma = Observed.unreported;
      body = "See the log";
      audience_label = None;
      created_at_unix = now_unix;
      score = 0;
      attachments = not_given "att_2" "damaged file";
    }
  in
  let m = after_its_thread post [ comment ] (board_with ~zoomed:true post) in
  Alcotest.(check bool) "the post says why" true (board_shows "no such file" m);
  Alcotest.(check bool) "so does the comment under it" true
    (board_shows "damaged file" m);
  Alcotest.(check bool) "and the comment on its own" true
    (board_shows "damaged file"
       {
         m with
         knowledge = Knowledge_board_store.toggle_thread_view m.knowledge;
       })

let test_the_list_says_what_was_not_read () =
  let partial =
    board_with ~unreadable_sources:[ Wire_board.Source_posts ] ~zoomed:false
      closed_post
  in
  match
    Masc_tui_screens_core.Render_util.unread_board_note partial.knowledge.board
  with
  | None -> Alcotest.fail "a feed with an unread source has a note"
  | Some note ->
      let shows_note = board_shows (Say.resolve Say.Lang_en note) in
      Alcotest.(check bool) "beside the rows" true (shows_note partial);
      Alcotest.(check bool) "and nothing when all of it was read" false
        (shows_note (board_with ~zoomed:false closed_post))

let test_infra_changes_turn_ref_and_symbol_lookup_render () =
  let repo : Wire_infra.repository =
    {
      id = "repo-masc";
      name = "masc";
      url = "https://example.com/masc.git";
      resolved_local_path = "/srv/repos/masc";
      default_branch = Some "main";
      status = Wire_infra.Repo_active;
      keepers = [ "alpha" ];
      auto_sync = false;
      pulls = Wire_infra.Pulls_not_read;
    }
  in
  let mk_repos_model turn_ref =
    let m0 =
      Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
        ~lang:Say.Lang_ko ()
    in
    let activity : Wire_infra.repository_activity =
      {
        window_hours = 24.0;
        changes =
          [
            {
              path = "lib/a.ml";
              keeper = "alpha";
              turn_ref;
              change = Wire_infra.Change_write { content = "let x = 1\n" };
              line_evidence = None;
              succeeded = true;
            };
          ];
        incomplete = 0;
        unattributed = 0;
      }
    in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Infra; pane_index = 1 };
      infra =
        m0.infra
        |> Infra_store.set_tab Nav.Infra_repos_changes
        |> Infra_store.apply_repositories ~observed_at:now_mono
             {
               repositories = [ repo ];
               reader_problem = None;
               repositories_error = None;
             }
        |> Infra_store.apply_repo_activity ~repo_id:"repo-masc"
             ~observed_at:now_mono activity;
    }
  in
  let cache = Card.Cache.create () in
  let render_repos ~cols ~rows (m : Model.t) =
    let theme = Theme.of_preset m.theme_preset in
    let rect = Rect.make ~x:0 ~y:0 ~w:cols ~h:rows in
    let bp = Domain_helpers.layout_bp ~model:m ~rect in
    let grid = Cell_grid.create ~cols ~rows in
    Infra_changes_view.render_repos_changes ~model:m ~cache ~rect ~theme ~bp
      grid;
    grid_all_text grid
  in
  let txt_with = render_repos ~cols:140 ~rows:40 (mk_repos_model (Some "tr#77")) in
  Alcotest.(check bool) "renders turn_ref when present" true
    (contains_sub ~needle:"tr#77" ~haystack:txt_with);
  let txt_without = render_repos ~cols:140 ~rows:40 (mk_repos_model None) in
  Alcotest.(check bool) "omits turn_ref when absent" false
    (contains_sub ~needle:"tr#77" ~haystack:txt_without);
  List.iter
    (fun (cols, rows) ->
      ignore (render_repos ~cols ~rows (mk_repos_model (Some "tr#77"))))
    [ (80, 24); (40, 12) ];

  (* Infra > Code: symbol-lookup result + 503 sandbox-not-running refusal *)
  let m_code0 =
    let m0 =
      Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
        ~lang:Say.Lang_ko ()
    in
    let infra, attempt =
      m0.infra
      |> Infra_store.set_tab Nav.Infra_code
      |> Infra_store.set_code_scope (Wire_infra.Ws_keeper "alpha")
      |> Infra_store.ask_lsp
           (Wire_infra.Lsp_symbol_lookup
              { keeper = "alpha"; symbol = "run_turn"; path = None })
    in
    let res : Wire_infra.symbol_lookup_result =
      {
        symbol = "run_turn";
        path = None;
        definitions =
          [
            {
              path = "lib/def.ml";
              line = 14;
              declaration = Some "let run_turn () = ()";
              comment = None;
            };
          ];
        other_places = [ { path = "lib/use.ml"; lines = [ 9 ] } ];
        truncated = true;
        definitions_complete = false;
        notes = [ "ctags capped at 32 files" ];
      }
    in
    let infra =
      Infra_store.apply_lsp_answer ~observed_at:now_mono ~attempt
        (Wire_infra.Lsp_symbol_lookup_result res) infra
    in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Infra; pane_index = 1 };
      infra;
    }
  in
  let render_code ~cols ~rows (m : Model.t) =
    let theme = Theme.of_preset m.theme_preset in
    let rect = Rect.make ~x:0 ~y:0 ~w:cols ~h:rows in
    let bp = Domain_helpers.layout_bp ~model:m ~rect in
    let grid = Cell_grid.create ~cols ~rows in
    Infra_code_view.render_code ~model:m ~cache ~rect ~theme ~bp grid;
    grid_all_text grid
  in
  let code_txt = render_code ~cols:140 ~rows:40 m_code0 in
  Alcotest.(check bool) "renders symbol-lookup definition path:line" true
    (contains_sub ~needle:"lib/def.ml:14" ~haystack:code_txt);
  Alcotest.(check bool) "renders symbol-lookup other_place path:line" true
    (contains_sub ~needle:"lib/use.ml:9" ~haystack:code_txt);
  Alcotest.(check bool) "renders symbol-lookup note honestly" true
    (contains_sub ~needle:"ctags capped at 32 files" ~haystack:code_txt);
  List.iter
    (fun (cols, rows) -> ignore (render_code ~cols ~rows m_code0))
    [ (80, 24); (40, 12) ];
  let m_503 =
    let failure =
      Observed.refused
        ~request:(Say.make ~ko:"심볼 조회" ~en:"Symbol lookup")
        Observed.Sandbox_not_running ~detail:"HTTP 503" ~retryable:false
        ~at:now_mono
    in
    let code =
      {
        m_code0.infra.code with
        lsp_answer =
          Observed.settle (Observed.answer_failed failure) Observed.unreported;
      }
    in
    { m_code0 with infra = { m_code0.infra with code } }
  in
  let txt_503 = render_code ~cols:140 ~rows:40 m_503 in
  Alcotest.(check bool) "503 sandbox refusal shows [Esc] return hint" true
    (contains_sub ~needle:"[Esc]" ~haystack:txt_503);
  Alcotest.(check bool) "503 sandbox refusal shows no-boot notice" true
    (contains_sub ~needle:"자동 부팅하지 않음" ~haystack:txt_503);
  List.iter
    (fun (cols, rows) -> ignore (render_code ~cols ~rows m_503))
    [ (80, 24); (40, 12) ];

  (* [q] name picker never clips [l] symbol lookup hotkey in KO or EN *)
  let mk_picker_model ~cols ~rows lang =
    let m0 =
      Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang ()
    in
    let scope = Wire_infra.Ws_keeper "alpha" in
    let infra0 =
      m0.infra
      |> Infra_store.set_tab Nav.Infra_code
      |> Infra_store.set_code_scope scope
      |> Infra_store.set_code_active_file (Some "lib/a.ml")
      |> Infra_store.apply_workspace_file ~observed_at:now_mono ~scope
           ~path:"lib/a.ml"
           {
             path = "lib/a.ml";
             content = "let run () =\n  let task = ask x in\n  task\n";
             revision = "r1";
           }
    in
    let infra =
      match Infra_store.open_name_picker infra0 with
      | Ok opened -> opened
      | Error
          ( Infra_store.Picker_not_a_keeper_tree
          | Infra_store.Picker_no_open_file
          | Infra_store.Picker_no_name_on_line ) ->
          Alcotest.fail "expected name picker to open on Keeper file"
    in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Infra; pane_index = 1 };
      infra;
    }
  in
  List.iter
    (fun (label, lang, cols, rows) ->
      let txt = render_code ~cols ~rows (mk_picker_model ~cols ~rows lang) in
      Alcotest.(check bool)
        (label ^ " keeps [l] symbol lookup hotkey visible in [q] picker")
        true
        (contains_sub ~needle:"[l]" ~haystack:txt))
    [
      ("KO 140x40", Say.Lang_ko, 140, 40);
      ("EN 140x40", Say.Lang_en, 140, 40);
      ("KO 80x24", Say.Lang_ko, 80, 24);
      ("EN 80x24", Say.Lang_en, 80, 24);
    ]

let () =
  Alcotest.run "masc_tui_screens_domain"
    [
      ( "knowledge"
      , [
          Alcotest.test_case "4 sub-tabs + 4 dives at 140x40 & 90x28 (KO/EN)"
            `Quick test_knowledge_all_tabs_and_dives;
          Alcotest.test_case "Layer 3: Repos PRs/git drift invariants, undisplayed-pull diff scroll"
            `Quick test_layer3_repos_prs_git_drift;
          Alcotest.test_case
            "Wiki card scroll and > match the drawn card (zoomed, rail, summary)"
            `Quick test_wiki_card_scroll_matches_the_drawn_card;
          Alcotest.test_case "a place past the end of an artifact shows its last row"
            `Quick test_artifact_pane_past_its_end_shows_its_last_row;
          Alcotest.test_case "Board: a closed post leads to the later one"
            `Quick test_a_closed_post_leads_to_the_later_one;
          Alcotest.test_case "Board: a file that cannot be given is told" `Quick
            test_a_file_that_cannot_be_given_is_told;
          Alcotest.test_case "Board: the list says what was not read" `Quick
            test_the_list_says_what_was_not_read;
        ] );
      ( "infra"
      , [
          Alcotest.test_case
            "3 sub-tabs + 3 dives (structured & [J] Json_tree) at 140x40 & 90x28"
            `Quick test_infra_all_tabs_and_dives;
          Alcotest.test_case "the sandbox panel hides secrets"
            `Quick test_the_sandbox_panel_hides_secrets;
          Alcotest.test_case
            "Sandboxes D5 progressive disclosure and empty-column pruning"
            `Quick test_sandbox_d5_progressive_disclosure;
          Alcotest.test_case
            "Repos turn_ref & Code symbol-lookup render safely across 140x40/80x24/40x12"
            `Quick test_infra_changes_turn_ref_and_symbol_lookup_render;
        ] );
      ( "observed_states"
      , [
          Alcotest.test_case "empty/loading/failed Observed resilience" `Quick
            test_empty_loading_and_failed_observed_states;
          Alcotest.test_case "a list that was not read is not counted" `Quick
            test_a_list_that_was_not_read_is_not_counted;
        ] );
      ( "verifier_regressions"
      , [
          Alcotest.test_case
            "P1-1..P1-7 & P2-1..P2-3 data integrity, redaction, filter/slug sync, scrolling"
            `Quick test_p1_p2_verifier_regressions;
        ] );
      ( "p0_p1_data_truth"
      , [
          Alcotest.test_case
            "P1-7 Fleet_store.fleet_health_counts SSOT & offline vs failing separation"
            `Quick test_p1_7_fleet_health_counts_ssot;
          Alcotest.test_case
            "P1-5 an absent fleet route supplies declarations without telemetry"
            `Quick test_p1_5_infra_sandboxes_404_fallback_honesty;
          Alcotest.test_case
            "P0-1/P0-2 Spend 24h provenance, MTD & completed-month windows, grid invariants"
            `Quick test_p0_1_p0_2_runtime_spend_provenance_mtd_and_dual_usd;
          Alcotest.test_case "Browser tabs distinguish partial, empty and filtered reads"
            `Quick test_browser_tab_coverage_on_screen;
          Alcotest.test_case
            "Feature Wave 2: Tools 3-subview + Tool_dive, Rich HTML Artifacts & Threaded Board"
            `Quick test_wave2_tools_artifacts_board_renders;
          Alcotest.test_case "Screen_file_peek.classify_peek pure mode dispatch"
            `Quick test_screen_file_peek_classify_modes;
          Alcotest.test_case "a row keeps its indent, its columns and its last space"
            `Quick test_put_clipped_keeps_spaces;
        ] );
    ]
