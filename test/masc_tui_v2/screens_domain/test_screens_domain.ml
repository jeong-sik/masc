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
      until = Some (until, Wire_runtime_standing.Until_by_provider) }

let payment_block : Wire_runtime_standing.t option =
  Some
    { Wire_runtime_standing.state = Wire_runtime_standing.Blocked;
      cause = Some Wire_runtime_standing.Cause_payment; until = None }

(* A measured context reading: [ratio] of a 200k-token window. *)
let measured_context ratio : Wire_fleet.context_reading =
  Wire_fleet.Context_measured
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
  let keeper_a : Wire_fleet.keeper_summary =
    {
      name = "e-masc-the-leader";
      group = Some "MASC Core Eng";
      company = "MASC Core Eng";
      health = Wire_fleet.Keeper_working;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_fleet.Activation_autonomous;
      runtime_id = "claude-opus-1";
      model_id = Some "claude-opus-4";
      current_task_id = Some "task-3898";
      context = Observed.known ~observed_at:now_mono (measured_context 0.48);
      total_turns = Observed.known ~observed_at:now_mono 312;
      last_turn_at_unix = Some (now_unix -. 30.0);
      active_turn = None;
    }
  in
  let keeper_b : Wire_fleet.keeper_summary =
    {
      keeper_a with
      name = "code-reviewer";
      group = Some "Code Review Family";
      company = "Code Review Family";
      runtime_id = "glm-5-3";
    }
  in
  let fleet = Fleet_store.apply_keepers ~observed_at:now_mono [ keeper_a; keeper_b ] m0.fleet in
  let done_task_1 : Wire_work.task =
    {
      id = "task-1";
      title = "Review PR #54340";
      description = None;
      priority = 1;
      status =
        Wire_work.Done
          {
            assignee = "code-reviewer";
            completed_at = "2026-11-21T12:00:00Z";
            notes = None;
          };
      goal_link = Wire_work.Linked "goal-1";
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let done_task_2 : Wire_work.task =
    {
      done_task_1 with
      id = "task-2";
      status =
        Wire_work.Done
          {
            assignee = "e-masc-the-leader";
            completed_at = "2026-11-21T13:00:00Z";
            notes = None;
          };
    }
  in
  let work =
    Work_store.apply_planning ~observed_at:now_mono
      { goals = []; tasks = [ done_task_1; done_task_2 ] }
      m0.work
  in
  (* Knowledge fixtures *)
  let p1 : Wire_knowledge.board_post =
    {
      id = "p-chain-22";
      title = "WKBL 조정 타래 (22) — 11월 외부 방문 캠페인";
      body =
        "## 핵심 진행\n\n- **#54344** `W2 경보` MERGED 확인\n- [Wiki RFC](masc://wiki/wkbl-campaign) 갱신 완료";
      author = "wkbl-web-leader";
      hearth = Some "wkbl";
      post_kind = Some Wire_knowledge.Human_post;
      visibility = Some Wire_knowledge.Vis_internal;
      created_at_unix = now_unix -. 840.0;
      updated_at_unix = Some (now_unix -. 120.0);
      score = 3;
      comment_count = 2;
      author_karma = Observed.known ~observed_at:now_mono 14;
      succession_chain_root_id = Some "chain-wkbl";
      chain_depth = Some 22;
      is_signal = true;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let p2 : Wire_knowledge.board_post =
    {
      p1 with
      id = "p-chain-21";
      title = "WKBL 조정 타래 (21) — 선행 점검";
      author = "wkbl-growth";
      created_at_unix = now_unix -. 3600.0;
      chain_depth = Some 21;
    }
  in
  let p3 : Wire_knowledge.board_post =
    {
      id = "p-direct-1";
      title = "3-Stack Native Overhaul 착수 보고";
      body = "Clockwork, ACP, Living Memory 착수.";
      author = "e-masc-the-leader";
      hearth = Some "ops";
      post_kind = Some Wire_knowledge.Automation_post;
      visibility = Some Wire_knowledge.Vis_direct;
      created_at_unix = now_unix -. 900.0;
      updated_at_unix = None;
      score = 5;
      comment_count = 1;
      author_karma = Observed.unreported;
      succession_chain_root_id = None;
      chain_depth = None;
      is_signal = true;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let p_noise : Wire_knowledge.board_post =
    {
      id = "p-verify-noise";
      title = "Verify: automated heartbeat check #991";
      body = "automated verify output";
      author = "verifier-bot";
      hearth = Some "sandbox";
      post_kind = Some Wire_knowledge.System_post;
      visibility = Some Wire_knowledge.Vis_internal;
      created_at_unix = now_unix -. 60.0;
      updated_at_unix = None;
      score = 0;
      comment_count = 0;
      author_karma = Observed.absent;
      succession_chain_root_id = None;
      chain_depth = None;
      is_signal = false;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let comments : Wire_knowledge.board_comment list =
    [
      {
        id = "c-1";
        post_id = "p-chain-22";
        parent_id = None;
        author = "code-reviewer";
        body = "#54340 on-head review posted cleanly.";
        created_at_unix = now_unix -. 540.0;
        score = 2;
        attachments = [];
      };
    ]
  in
  let lint_counts : Wire_knowledge.wiki_lint_counts =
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
  let dup_cand : Wire_knowledge.wiki_duplicate_candidate =
    {
      page_a = "release-runbook";
      title_a = "Release Runbook";
      page_b = "release-guide";
      title_b = "Release Runbook";
      reason = "normalized_title_match";
    }
  in
  let wiki_page_1 : Wire_knowledge.wiki_page_summary =
    {
      slug = "release-runbook";
      file = "release-runbook.md";
      title = "릴리스 런북 (Release Runbook)";
      summary = "Native Stack 병합 및 릴리스 검증 절차";
      source = Wire_knowledge.Source_direct_experience;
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
  let wiki_page_2 : Wire_knowledge.wiki_page_summary =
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
  let wiki_index : Wire_knowledge.wiki_index =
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
  let wiki_detail : Wire_knowledge.wiki_page_detail =
    {
      page = "release-runbook";
      slug = "release-runbook";
      file = "release-runbook.md";
      frontmatter =
        {
          title = "릴리스 런북 (Release Runbook)";
          summary = "Native Stack 병합 및 릴리스 검증 절차";
          source = Wire_knowledge.Source_direct_experience;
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
              Wire_knowledge.Link_page { slug = "stack-guide"; exists = true };
            raw = "stack-guide.md";
            line = 3;
          };
          {
            text = "Missing Page";
            target = Wire_knowledge.Link_page { slug = "missing"; exists = false };
            raw = "missing.md";
            line = 5;
          };
        ];
      embeds = [];
      backlinks = [ "wiki-home"; "ops-checklist" ];
      lint_findings =
        [
          {
            kind = Wire_knowledge.Broken_link;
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
  let wiki_log : Wire_knowledge.wiki_log_response =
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
  let artifact_1 : Wire_knowledge.artifact_entry =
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
  let world_memory : Wire_knowledge.world_memory =
    {
      ledger_state = Wire_knowledge.World_ledger_available;
      ledger_sha256 = Some "9f86d081884c";
      claims_count = 1025;
      facts_count = 1134;
      conflicts_count = 2;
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
      active_conflicts =
        [
          {
            conflict_id = "conf-01";
            description = "main CI trigger policy mismatch";
            member_count = 2;
            competing_claims =
              [
                {
                  keeper_id = "e-masc-the-leader";
                  claim_sha256 = "1111aaaa";
                  claim = "cron-minimal every 30m only";
                  origin = "derived:board:p-1";
                };
                {
                  keeper_id = "ci-watcher";
                  claim_sha256 = "2222bbbb";
                  claim = "full PR trigger on push";
                  origin = "derived:board:p-2";
                };
              ];
          };
        ];
      briefing =
        {
          status = Wire_knowledge.Briefing_current;
          text = Some "3-Stack Overhaul active; 2 live conflicts pending";
          source_ids_count = 18;
        };
      librarian_writers =
        Wire_knowledge.Writers_running
          {
            error_count = 0;
            warn_count = 1;
            keepers =
              [
                {
                  keeper = "e-masc-the-leader";
                  state = Wire_knowledge.Writer_idle;
                  available_act_tokens = [ "resume"; "adopt" ];
                  snapshot_file = None;
                };
                {
                  keeper = "wkbl-growth";
                  state = Wire_knowledge.Writer_resting;
                  available_act_tokens =
                    [ "resume"; "restart_reading"; "skip_item"; "skip_line" ];
                  snapshot_file = None;
                };
              ];
          };
    }
  in
  let fact_added : Wire_knowledge.memory_fact_entry =
    {
      event_order = None;
      added_at_rev = Some 3828;
      memory_id = "mem-101";
      category = "constraint";
      origin = "derived:board:p-ead334";
      text = "Check full stack approval before ready transition";
      first_seen_unix = now_unix -. 7200.0;
      last_seen_unix = Some (now_unix -. 600.0);
      retrieval = Some { retrieval_count = 12; last_retrieved_at_unix = Some (now_unix -. 120.0); heat = Wire_knowledge.Heat_hot };
    }
  in
  let fact_before : Wire_knowledge.memory_fact_entry =
    {
      fact_added with
      memory_id = "mem-102";
      category = "lesson";
      text = "Run full dune build before push";
      retrieval = Some { retrieval_count = 4;
                         last_retrieved_at_unix = Some (now_unix -. 120.0);
                         heat = Wire_knowledge.Heat_warm };
    }
  in
  let fact_after : Wire_knowledge.memory_fact_entry =
    {
      fact_before with
      text = "Use targeted minimal check; skip full local sweep";
    }
  in
  let keeper_diff : Wire_knowledge.memory_diff =
    {
      scope = Wire_knowledge.Scope_keeper "e-masc-the-leader";
      range =
        {
          window = Some "24h";
          from_rev = Some 3794;
          to_rev = Some 3828;
          end_total = None;
          from_unix = Some (now_unix -. 86400.0);
          to_unix = Some now_unix;
        };
      retrieval_heat =
        Some {
          hot = 14;
          warm = 28;
          cold = 90;
          never_retrieved = 12;
          total_events = 1186;
          unreadable_event_lines = 0;
        };
      body =
        Wire_knowledge.Keeper_diff
          {
            counts =
              {
                total_facts_now = 313;
                added = 1;
                updated = 1;
                retracted = 1;
                invalidated = 1;
                journal_failures_in_window = 0;
                journal_quarantines_in_window = 0;
                undecodable_journal_lines = 0;
                history_coverage = None;
              };
            revisions =
              [
                {
                  rev = 3828;
                  at_unix = now_unix -. 300.0;
                  source = "turn:3588";
                  added = 1;
                  removed = 1;
                  invalidated = 0;
                };
              ];
            added = [ fact_added ];
            updated =
              [
                {
                  relation = Wire_knowledge.Revision;
                  after_source = None;
                  event_order = None;
                  at_rev = Some 3827;
                  at_unix = None;
                  before = fact_before;
                  after = fact_after;
                };
              ];
            retracted =
              [
                {
                  memory_id = "mem-099";
                  category = "fact";
                  text = "Legacy serve binding active";
                  event_order = None;
                  removed_at_rev = Some 3825;
                  at_unix = None;
                  removed_by = Some "librarian";
                  drop_reason = Some "superseded";
                };
              ];
            invalidated =
              [
                {
                  memory_id = "mem-098";
                  text = "Stale premise fact";
                  event_order = None;
                  at_rev = Some 3826;
                  at_unix = None;
                  missing_premise_ids = [ "mem-010" ];
                };
              ];
            writer_status =
              Some
                (Wire_knowledge.Keeper_writer_active
                   {
                     state = Wire_knowledge.Writer_idle;
                     available_act_tokens = [ "resume"; "adopt" ];
                     snapshot_file = None;
                   });
          };
    }
  in
  let knowledge =
    m0.knowledge
    |> Knowledge_store.apply_board ~observed_at:now_mono
         {
           posts = [ p1; p2; p3; p_noise ];
           count = 4;
           sort_by = "recent";
           signal_only = true;
         }
    |> Knowledge_store.apply_thread ~observed_at:now_mono (p1, comments)
    |> Knowledge_store.apply_wiki_index ~observed_at:now_mono wiki_index
    |> Knowledge_store.set_wiki_page ~slug:wiki_detail.slug
         (Observed.known ~observed_at:now_mono wiki_detail)
    |> Knowledge_store.apply_wiki_log ~observed_at:now_mono wiki_log
    |> Knowledge_store.apply_artifacts ~observed_at:now_mono [ artifact_1 ]
    |> Knowledge_store.apply_world_memory ~observed_at:now_mono world_memory
    |> Knowledge_store.set_memory_diff_keeper (Some "e-masc-the-leader")
    |> Knowledge_store.set_memory_view_mode Knowledge_store.View_diff
    |> Knowledge_store.set_memory_diff ~keeper:(Some "e-masc-the-leader")
         ~window:Knowledge_store.Window_24h
         (Observed.known ~observed_at:now_mono keeper_diff)
    |> Knowledge_store.record_memory_act_answer ~keeper:"wkbl-growth"
         (Wire_knowledge.Memory_act_done Wire_knowledge.Writer_idle)
  in
  (* Runtime fixtures *)
  let acct_sub_active : Wire_runtime.account_usage =
    {
      scope = "subscription";
      scope_id = "claude_max_1c0558f0";
      credential_source = Wire_runtime.Source_provider_row "claude_max_1c0558f0";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "claude"; display_name = "Claude Max" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "7d";
              source = None;
              kind = Wire_runtime.Window_seven_day;
              role = Wire_runtime.Role_gates_model_calls;
              utilization = Wire_runtime.Util_fraction 0.82;
              resets_at_unix = Some (now_unix +. 90_000.0);
              observed_at_unix = now_unix;
            };
            {
              limit_id = Some "5h";
              source = None;
              kind = Wire_runtime.Window_five_hour;
              role = Wire_runtime.Role_gates_model_calls;
              utilization = Wire_runtime.Util_percent 18;
              resets_at_unix = Some (now_unix +. 7200.0);
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Subscription_zero;
      standing = verified_standing;
    }
  in
  let acct_sub_cooldown : Wire_runtime.account_usage =
    {
      scope = "subscription";
      scope_id = "kimi_coding_b2c3d4e5";
      credential_source = Wire_runtime.Source_provider_row "kimi_coding_b2c3d4e5";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "kimi"; display_name = "Kimi Coding" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "5h";
              source = None;
              kind = Wire_runtime.Window_five_hour;
              role = Wire_runtime.Role_gates_model_calls;
              utilization = Wire_runtime.Util_percent 100;
              resets_at_unix = Some (now_unix +. 1800.0);
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Subscription_zero;
      standing = window_deferral ~until:(now_unix +. 1800.0);
    }
  in
  let acct_api_openrouter : Wire_runtime.account_usage =
    {
      scope = "api_wallet";
      scope_id = "openrouter_primary";
      credential_source = Wire_runtime.Source_provider_row "openrouter_primary";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "openrouter"; display_name = "OpenRouter" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "wallet";
              source = None;
              kind = Wire_runtime.Window_provider_label "wallet";
              role = Wire_runtime.Role_gates_model_calls;
              utilization =
                Wire_runtime.Util_credit_balance
                  { currency = "USD"; total = Some 80.0; remaining = 39.05 };
              resets_at_unix = None;
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Amount 39.05;
      standing = verified_standing;
    }
  in
  let acct_api_exhausted : Wire_runtime.account_usage =
    {
      scope = "api_wallet";
      scope_id = "ollama_cloud_1";
      credential_source = Wire_runtime.Source_provider_row "ollama_cloud_1";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "ollama_cloud"; display_name = "Ollama Cloud" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "wallet";
              source = None;
              kind = Wire_runtime.Window_provider_label "wallet";
              role = Wire_runtime.Role_gates_model_calls;
              utilization =
                Wire_runtime.Util_credit_balance
                  { currency = "USD"; total = Some 100.0; remaining = 0.0 };
              resets_at_unix = None;
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Exhausted_zero;
      standing = payment_block;
    }
  in
  let acct_unreported : Wire_runtime.account_usage =
    {
      scope = "api_wallet";
      scope_id = "claude_api_team";
      credential_source = Wire_runtime.Source_provider_row "anthropic";
      runtime_ids = [ "claude-sonnet-5" ];
      credential_state = None;
      providers = [ { id = "anthropic"; display_name = "Claude API" } ];
      state = Wire_runtime.Account_not_reported_since_start;
      cost_state = Format_val.Unreported;
      standing = None;
    }
  in
  let velocity =
    List.init 48 (fun i ->
        let fi = float_of_int i in
        {
          Wire_runtime.at_unix = now_unix -. (float_of_int (48 - i) *. 1800.0);
          input_tok_per_min =
            Observed.known ~observed_at:now_mono (80_000.0 +. (fi *. 1500.0));
          cache_read_tok_per_min =
            Observed.known ~observed_at:now_mono (76_000.0 +. (fi *. 1450.0));
          output_tok_per_min =
            Observed.known ~observed_at:now_mono (14_000.0 +. (fi *. 250.0));
        })
  in
  let efficiency : Wire_runtime.efficiency_month =
    {
      month = "2026-11";
      window_kind = Some Wire_runtime.Efficiency_month_mtd;
      generated_at_unix = now_unix;
      days_covered = 21;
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
            cost_usd = 63.10;
            cost_complete = true;
            calls = 2418;
            failed = 12;
            deferred = 3;
            tool_ms = 14_200.0;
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
            cost_usd = 21.40;
            cost_complete = true;
            calls = 1142;
            failed = 4;
            deferred = 1;
            tool_ms = 9_100.0;
          };
        ];
      fleet =
        {
          turns_total = 690;
          calls_per_turn = 5.1;
          tool_s_per_turn = 1.4;
          output_tokens_per_turn = 2637.0;
          input_tokens_per_turn = 10144.0;
          cost_usd_per_turn = 0.12;
          cost_complete = true;
          fleet_cache_hit_pct = Observed.known ~observed_at:now_mono 95.7;
        };
      velocity;
    }
  in
  let resolved : Wire_runtime.runtime_resolved_snapshot =
    {
      generated_at_iso = "2026-11-21T20:00:00Z";
      provider_admission = [];
      config_path = Some ".masc/runtime.toml";
      default_route = Some "sonnet-then-glm";
      lanes =
        [
          {
            id = "sonnet-then-glm";
            declared = true;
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
            transport = Some "http";
            is_local = false;
            is_default = true;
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
            transport = Some "http";
            is_local = false;
            is_default = false;
            credential_state = None;
            supports_image_input = None;
            supports_image_output = None;
          };
        ];
      media = None;
    }
  in
  let probe : Wire_runtime.runtime_probe_snapshot =
    {
      generated_at = "2026-11-21T20:00:00Z";
      cache_ttl_sec = 300.0;
      cache_age_sec = Some 12.0;
      cache_hit = true;
      refresh_state = Wire_runtime.Probe_fresh;
      status = Wire_runtime.Probe_degraded;
      default_runtime_id = Some "claude-sonnet-5";
      runtimes_count = 4;
      probed_count = 4;
      reachable_count = 2;
      failed_count = 2;
      skipped_count = 0;
      providers =
        [
          {
            runtime_id = "claude-sonnet-5";
            transport = `Http;
            status = "ok";
            reachable = Some true;
            http_status = Some 200;
            latency_ms = Some 142.0;
            error = None;
            checked_at = "2026-11-21T20:00:00Z";
          };
          {
            runtime_id = "glm-5-3";
            transport = `Http;
            status = "ok";
            reachable = Some true;
            http_status = Some 200;
            latency_ms = Some 210.0;
            error = None;
            checked_at = "2026-11-21T20:00:00Z";
          };
          (* Outside-lane failures — MUST be isolated from active SSOT header *)
          {
            runtime_id = "external-unused-1";
            transport = `Http;
            status = "error";
            reachable = Some false;
            http_status = Some 429;
            latency_ms = None;
            error = Some "rate_limited";
            checked_at = "2026-11-21T20:00:00Z";
          };
          {
            runtime_id = "external-unused-2";
            transport = `Http;
            status = "error";
            reachable = Some false;
            http_status = Some 402;
            latency_ms = None;
            error = Some "quota_exceeded";
            checked_at = "2026-11-21T20:00:00Z";
          };
        ];
      errors = [];
      observations = [];
      limitations = [];
    }
  in
  let tool_series : Wire_runtime.tool_series =
    {
      generated_at_unix = now_unix;
      bucket_width = `Hour;
      utc_offset_min = 540;
      buckets =
        List.init 24 (fun i ->
            {
              Wire_runtime.start_unix =
                now_unix -. (float_of_int (24 - i) *. 3600.0);
              activity =
                Wire_runtime.Series_active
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
    |> Runtime_store.apply_runtime_resolved ~observed_at:now_mono resolved
    |> Runtime_store.apply_usage_windows ~observed_at:now_mono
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
    |> Runtime_store.apply_runtime_probe ~observed_at:now_mono probe
    |> Runtime_store.apply_efficiency ~observed_at:now_mono efficiency
    |> Runtime_store.apply_exact_lane_runs ~observed_at:now_mono
         [
           {
             run_id = "ex-1";
             lane = "verifier";
             subject_id = Some "task-3898";
             status =
               Wire_runtime.Task_verification Wire_runtime.Task_review_approved;
             started_at_unix = now_unix -. 60.0;
           };
         ]
    |> Runtime_store.apply_fusion_runs ~observed_at:now_mono
         [
           {
             run_id = "fu-1";
             keeper = "e-masc-the-leader";
             preset = "council-3";
             topology = Wire_runtime.Judge_of_judges;
             started_at_unix = now_unix -. 180.0;
             finished_at_unix = Some (now_unix -. 120.0);
             status = Wire_runtime.Fusion_completed;
             stage = "final";
             decision = Some "Approve stack #54340";
             summary = None;
           };
         ]
    |> Runtime_store.apply_tool_series ~observed_at:now_mono tool_series
    |> (fun (rt : Runtime_store.t) ->
         {
           rt with
           tools_catalog =
             Observed.known ~observed_at:now_mono
               [
                 {
                   Wire_runtime.name = "masc_board_post";
                   description = Some "Post to board";
                   calls = Observed.known ~observed_at:now_mono 412;
                   failure_rate_pct = Observed.known ~observed_at:now_mono 0.8;
                 };
               ];
         })
    |> Runtime_store.apply_connectors ~observed_at:now_mono
         [
           {
             connector_id = "slack-ops";
             display_name = "Slack #masc-ops";
             connection = Wire_runtime.Connector_connected;
             error = None;
             configured_bindings =
               Wire_runtime.Bindings_read
                 [
                   {
                     target = Wire_runtime.Channel_target "C0OPS";
                     keeper_name = "alpha";
                     stance = None;
                   };
                 ];
             gateway = None;
           };
         ]
    |> Runtime_store.apply_browser_lane ~observed_at:now_mono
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
    |> Runtime_store.apply_lane_addons ~observed_at:now_mono
         {
           configuration_complete = true;
           declarations =
             [
               {
                 id = "browser-ego";
                 source_path = ".masc/config/addons/browser-ego.toml";
                 enabled = true;
                 source_revision = "rev-1";
                 desired_revision = "rev-1";
                 applied_revision = Some "rev-1";
                 instance_id = Some "inst-browser-1";
                 application_kind = "applied";
                 application_messages = [];
                 ui_category = Some "browser";
               };
             ];
           instances =
             [
               {
                 runtime_presence = Wire_runtime.Addon_live;
                 instance_id = "inst-browser-1";
                 addon_id = "browser-ego";
                 title = "Browser Ego Addon";
                 revision = "rev-1";
                 phase = Wire_runtime.Addon_observing;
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
                 action_names = [ "navigate"; "read_tabs" ];
                 config_declaration_id = Some "browser-ego";
               };
             ];
           issues = [];
         }
    |> Runtime_store.apply_browser_tabs ~observed_at:now_mono
         ~client_id:"ego-space-1"
         {
           client_id = Some "ego-space-1";
           tabs =
             [
               {
                 id = 42;
                 title = "MASC Dashboard";
                 url = "https://github.com/jeong-sik/masc";
                 active = true;
                 window_id = Some 1;
                 opened_by = Some Wire_runtime.Tab_origin_agent;
                 label = Some "research";
                 dialog_present = false;
                 dialog_kind = None;
               };
             ];
           complete = true;
           unavailable_count = 0;
           error = None;
         }
    |> Runtime_store.apply_mcp_clients ~observed_at:now_mono
         {
           Wire_runtime.clients =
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
    {
      calls = 412;
      failures = 8;
      failure_unclassified = 0;
      p50_ms = Observed.known ~observed_at:now_mono 4.2;
      p95_ms = Observed.known ~observed_at:now_mono 18.5;
      max_ms = Observed.known ~observed_at:now_mono 120.0;
      failure_classes =
        {
          dependency_unavailable = 3;
          runtime_failure = 2;
          policy_rejection = 2;
          workflow_rejection = 1;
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
            presence = "running";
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
            presence = "running";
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
            binding_state = "unassigned";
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
      codebase = Some "ocaml";
      url = "https://github.com/jeong-sik/masc";
      resolved_local_path = "/workspace/masc";
      default_branch = "main";
      status = Wire_infra.Repo_cloning;
      keepers = [ "e-masc-the-leader"; "code-reviewer" ];
      auto_sync = true;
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
    |> Infra_store.apply_repositories ~observed_at:now_mono [ repo_1 ]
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
                         Knowledge_store.toggle_succession_chain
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
                   let world_diff : Wire_knowledge.memory_diff =
                     {
                       scope = Wire_knowledge.Scope_world;
                       range =
                         {
                           window = Some "7d";
                           from_rev = Some 100;
                           to_rev = Some 105;
                           end_total = None;
                           from_unix = None;
                           to_unix = None;
                         };
                       retrieval_heat =
                         Some {
                           hot = 3;
                           warm = 5;
                           cold = 2;
                           never_retrieved = 1;
                           total_events = 40;
                           unreadable_event_lines = 0;
                         };
                       body =
                         Wire_knowledge.World_diff
                           {
                             counts =
                               {
                                 total_claims_now = 1025;
                                 added = 1;
                                 updated = 1;
                                 retracted = 1;
                                 incomplete_batches = 0;
                                 aborted_batches = 0;
                               };
                             history = None;
                             unparseable_timestamps = 0;
                             revisions = [];
                             added =
                               [
                                 {
                                   seq = 1;
                                   batch_id = "b1";
                                   fact_id = "f-add-1";
                                   summary = "Added world claim";
                                   recorded_at = "2026-11-21T18:00:00Z";
                                   claim_id = None; author_keeper = None;
                                   claim_text = None;
                                   payload = `Assoc [ ("claim", `String "ok") ];
                                 };
                               ];
                             updated =
                               [
                                 {
                                   seq = 2;
                                   fact_id = "f-upd-2";
                                   summary = "Updated world claim";
                                   recorded_at = "2026-11-21T19:00:00Z";
                                   before_text = None;
                                   claim_id = None; author_keeper = None;
                                   claim_text = None;
                                   before = `Assoc [ ("ttl", `Int 30) ];
                                   after = `Assoc [ ("ttl", `Int 300) ];
                                 };
                               ];
                             retracted =
                               [
                                 {
                                   seq = 3;
                                   batch_id = "b2";
                                   fact_id = "f-ret-3";
                                   summary = "Retracted stale claim";
                                   recorded_at = "2026-11-21T19:30:00Z";
                                   claim_id = None; author_keeper = None;
                                   claim_text = None;
                                   payload = `Null;
                                 };
                               ];
                           };
                     }
                   in
                   let m_wd =
                     {
                       m with
                       knowledge =
                         m.knowledge
                         |> Knowledge_store.set_memory_diff_keeper None
                         |> Knowledge_store.set_memory_diff ~keeper:None
                              ~window:Knowledge_store.Window_24h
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
                |> Knowledge_store.toggle_thread_view );
              ("Wiki", Knowledge_store.set_tab Nav.Knowledge_wiki m_base.knowledge);
              ( "Artifacts"
              , Knowledge_store.set_tab Nav.Knowledge_artifacts m_base.knowledge );
            ])
        langs)
    sizes

let test_fusion_tool_output_preview () =
  let model = make_rich_model ~lang:Say.Lang_en ~cols:140 ~rows:40 in
  let run = Option.get (Runtime_store.selected_fusion_run model.runtime) in
  let meta_json_str =
    Yojson.Safe.to_string
      (`Assoc
         [
           ( "tool_trace",
             `Assoc
               [
                 ( "events",
                   `List
                     [
                       `Assoc
                         [
                           ("event", `String "completed");
                           ( "output",
                             `Assoc
                               [
                                 ( "text",
                                   `String
                                     "/* **look** */\nBearer secret_tok_999" );
                                 ("truncated", `Bool false);
                               ] );
                         ];
                     ] );
               ] );
         ])
  in
  let post =
    `Assoc
      [
        ( "data",
          `Assoc
            [
              ( "boardPost",
                `Assoc
                  [
                    ("__typename", `String "BoardPostFound");
                    ( "post",
                      `Assoc
                        [
                          ("postId", `String "fusion-post");
                          ("title", `String "Fusion evidence");
                          ("author", `String "fusion");
                          ("body", `String "");
                          ("metaJson", `String meta_json_str);
                        ] );
                  ] );
            ] );
      ]
    |> Wire_runtime.decode_fusion_board_evidence
    |> Result.get_ok
  in
  let detail : Wire_runtime.fusion_run_detail =
    { run; evidence = Wire_runtime.Evidence_recorded post }
  in
  let runtime =
    Runtime_store.apply_fusion_detail ~observed_at:now_mono ~run_id:run.run_id
      detail model.runtime
  in
  let output =
    Update_nav.fusion_detail_lines ~width:32 { model with runtime } ~run_id:run.run_id
    |> List.map (fun (line : Update_nav.styled_line) -> line.text)
    |> String.concat "\n"
  in
  Alcotest.(check bool) "literal comment" true
    (contains_sub ~needle:"/* **look** */" ~haystack:output);
  Alcotest.(check bool) "tool output uses the secret scrubber" true
    (contains_sub ~needle:"Bearer [redacted]" ~haystack:output);
  Alcotest.(check bool) "synthetic secret is absent" false
    (contains_sub ~needle:"secret_tok_999" ~haystack:output)

let test_runtime_all_tabs_and_invariants () =
  let sizes = [ (140, 40); (90, 28) ] in
  let langs = [ Say.Lang_ko; Say.Lang_en ] in
  let tabs =
    [
      Nav.Runtime_quotas_credits;
      Nav.Runtime_efficiency_spend;
      Nav.Runtime_failover_lanes;
      Nav.Runtime_fusion;
      Nav.Runtime_tools_usage;
      Nav.Runtime_connectors;
      Nav.Runtime_addons_browser;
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
                  runtime = Runtime_store.set_tab tab m_base.runtime;
                }
              in
              let lbl =
                Printf.sprintf "Runtime/%dx%d/%s" cols rows (Say.lang_code lang)
              in
              let grid =
                render_into ~cols ~rows (fun ~cache ~rect g ->
                    Screen_runtime.render ~model:m ~cache ~rect g)
              in
              assert_grid_invariants ~label:lbl grid;
              match tab with
              | Nav.Runtime_quotas_credits -> ()
              | Nav.Runtime_efficiency_spend ->
                  (* Full-width btop Braille chart: verify Braille extends past 60% of width at 140x40 *)
                  if cols = 140 then begin
                    let max_braille_x = ref (-1) in
                    for y = 0 to rows - 1 do
                      for x = 0 to cols - 1 do
                        match (Cell_grid.get grid ~x ~y).glyph with
                        | Cell_grid.Braille _ ->
                            if x > !max_braille_x then max_braille_x := x
                        | Cell_grid.Empty
                        | Cell_grid.Ascii _
                        | Cell_grid.Utf8 _
                        | Cell_grid.Continuation ->
                            ()
                      done
                    done;
                    Alcotest.(check bool)
                      (lbl
                      ^ " full-width Braille chart fills past col 100 (kills 60% right void)")
                      true (!max_braille_x >= 100)
                  end
              | Nav.Runtime_failover_lanes ->
                  (* Also test toggling outside-lane probes view *)
                  let m_ext =
                    {
                      m with
                      runtime =
                        Runtime_store.toggle_outside_lane_probes m.runtime;
                    }
                  in
                  let g_ext =
                    render_into ~cols ~rows (fun ~cache ~rect g ->
                        Screen_runtime.render ~model:m_ext ~cache ~rect g)
                  in
                  assert_grid_invariants ~label:(lbl ^ "/ExtOpen") g_ext
              | Nav.Runtime_fusion -> ()
              | Nav.Runtime_tools_usage -> ()
              | Nav.Runtime_connectors -> ()
              | Nav.Runtime_addons_browser -> ())
            tabs)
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
  let art_a : Wire_knowledge.artifact_entry =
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
  let art_b : Wire_knowledge.artifact_entry =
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
        |> Knowledge_store.apply_artifacts ~observed_at:now_mono [ art_a; art_b ]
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
        Knowledge_store.select_wiki_slug ~slug:"orphan-notes" m_base.knowledge;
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
  (* P1-7: Failover Cascade Trees scrolls to lower selected lane at 90x28 *)
  let many_lanes =
    List.init 12 (fun i ->
        {
          Wire_runtime.id = Printf.sprintf "lane-%02d-cascade" i;
          declared = true;
          runtime_ids = [ "claude-sonnet-5"; "glm-5-3" ];
        })
  in
  let resolved_many =
    match Observed.to_option m_base.runtime.runtime_resolved with
    | Some snap -> { snap with lanes = many_lanes }
    | None ->
        {
          Wire_runtime.generated_at_iso = "2026-11-21T20:00:00Z";
          provider_admission = [];
          config_path = None;
          default_route = None;
          lanes = many_lanes;
          runtimes = [];
          media = None;
        }
  in
  let rt_scroll =
    m_base.runtime
    |> Runtime_store.set_tab Nav.Runtime_failover_lanes
    |> Runtime_store.apply_runtime_resolved ~observed_at:now_mono resolved_many
    |> Runtime_store.move_selection ~delta:11
  in
  let m_scroll = { m_base with runtime = rt_scroll } in
  let g_scroll =
    render_into ~cols:90 ~rows:28 (fun ~cache ~rect g ->
        Screen_runtime.render ~model:m_scroll ~cache ~rect g)
  in
  assert_grid_invariants ~label:"Reg/P1-7-FailoverScroll" g_scroll;
  let txt_scroll = grid_all_text g_scroll in
  Alcotest.(check bool)
    "P1-7 lower selected lane-11-cascade scrolled into view at 90x28" true
    (contains_sub ~needle:"lane-11-cascade" ~haystack:txt_scroll);
  (* P2-2: Efficiency table can select the last keeper cleanly *)
  let rt_eff_last =
    m_base.runtime
    |> Runtime_store.set_tab Nav.Runtime_efficiency_spend
    |> Runtime_store.move_selection ~delta:1
  in
  let g_eff_last =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
        Screen_runtime.render
          ~model:{ m_base with runtime = rt_eff_last }
          ~cache ~rect g)
  in
  assert_grid_invariants ~label:"Reg/P2-2-EffSelection" g_eff_last;
  (* P2-3: wiki_lint report extracts Orphan_page findings *)
  let lint_rep : Wire_knowledge.wiki_lint_report =
    {
      pages_total = 2;
      pages_unreadable = 0;
      findings =
        [
          {
            kind = Wire_knowledge.Orphan_page;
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
        |> Knowledge_store.apply_wiki_lint ~observed_at:now_mono lint_rep;
    }
  in
  let g_lint =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect g ->
        Screen_knowledge.render ~model:m_lint ~cache ~rect g)
  in
  Alcotest.(check bool) "P2-3 wiki_lint displays extracted orphan slug" true
    (contains_sub ~needle:"stray-orphan-slug" ~haystack:(grid_all_text g_lint));
  (* R2-P1-2: Uninitialized now_unix=0.0 never formats bogus 20779d countdowns or 'now' ages *)
  let missing_glyph = Glyph.to_utf8 Glyph.Missing_absent in
  Alcotest.(check string) "format_countdown guards now_unix=0.0" missing_glyph
    (Domain_helpers.format_countdown ~now_unix:0.0 1_795_252_092.0);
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

let count_braille_in_rect (grid : Cell_grid.t) ~x0 ~x1 ~y0 ~y1 =
  let c = ref 0 in
  for y = Int.max 0 y0 to Int.min (Cell_grid.rows grid - 1) y1 do
    for x = Int.max 0 x0 to Int.min (Cell_grid.cols grid - 1) x1 do
      match (Cell_grid.get grid ~x ~y).glyph with
      | Cell_grid.Braille mask when mask <> 0 -> incr c
      | Cell_grid.Braille _
      | Cell_grid.Empty
      | Cell_grid.Ascii _
      | Cell_grid.Utf8 _
      | Cell_grid.Continuation ->
          ()
    done
  done;
  !c

let assert_no_cobalt_selection ~label (grid : Cell_grid.t) =
  let cobalt = Color.of_rgb 0x1D4ED8 in
  for y = 0 to Cell_grid.rows grid - 1 do
    for x = 0 to Cell_grid.cols grid - 1 do
      let cell = Cell_grid.get grid ~x ~y in
      if Color.equal cell.style.bg cobalt then
        Alcotest.failf "%s: legacy #1D4ED8 cobalt bg found at (%d,%d)" label x y
    done
  done

let test_v25_runtime_efficiency_real_charts () =
  (* Live 8935 scenario: efficiency is Unreported, models/metrics + keeper_costs + tool_series drive all 3 panels *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_ko () in
  let freshness = { m0.freshness with last_wall_unix = now_unix } in
  let buckets =
    List.init 24 (fun i ->
        let fi = float_of_int i in
        {
          Wire_runtime.ts_start = now_unix -. (float_of_int (24 - i) *. 3600.0);
          entry_count = 35 + (i * 4);
          success_count = 34 + (i * 4);
          error_count = 1;
          total_cost_usd = Some (0.40 +. (fi *. 0.08));
          p95_latency_ms = Some (420.0 +. (fi *. 18.0));
          (* Bucket max is 97.2% while fleet_cache_hit_pct below is 98.0% -> peak must clamp to >= current *)
          cache_hit_pct = Some (94.0 +. (fi *. (3.2 /. 23.0)));
          input_tokens = None;
          output_tokens = None;
          cache_read_tokens = None;
        })
  in
  let models_metrics : Wire_runtime.models_metrics_snapshot =
    {
      window_minutes = 1440;
      bucket_minutes = 60;
      total_entries = 948;
      total_error_entries = 12;
      models = [];
      hourly_buckets = buckets;
      fleet_cache_hit_pct = Observed.known ~observed_at:now_mono 98.0;
      fleet_cost_usd = Observed.known ~observed_at:now_mono 14.82;
      fleet_input_tokens = 1_000_000;
      fleet_output_tokens = 85_000;
      fleet_cache_read_tokens = 979_000;
      fleet_cache_creation_tokens = 12_000;
      fleet_tool_calls = 412;
      fleet_p95_latency_ms = Some 640.0;
    }
  in
  let keeper_costs : Wire_runtime.keeper_costs_window =
    {
      generated_at_unix = now_unix;
      window_minutes = 1440;
      rows =
        [
          {
            keeper_name = "e-masc-the-leader";
            sample_count = 120;
            total_tokens = Observed.known ~observed_at:now_mono 820_000;
            total_cost_usd = Observed.known ~observed_at:now_mono 9.10;
            tokens_reported_samples = 120;
            tokens_missing_samples = 0;
            cost_reported_samples = 120;
            cost_missing_samples = 0;
          };
          {
            keeper_name = "code-reviewer";
            sample_count = 88;
            total_tokens = Observed.known ~observed_at:now_mono 410_000;
            total_cost_usd = Observed.known ~observed_at:now_mono 5.72;
            tokens_reported_samples = 88;
            tokens_missing_samples = 0;
            cost_reported_samples = 88;
            cost_missing_samples = 0;
          };
        ];
    }
  in
  let rt_models =
    m0.runtime
    |> Runtime_store.set_tab Nav.Runtime_efficiency_spend
    |> Runtime_store.apply_models_metrics ~observed_at:now_mono models_metrics
    |> Runtime_store.apply_keeper_costs ~observed_at:now_mono keeper_costs
  in
  let m_models = { m0 with freshness; runtime = rt_models } in
  let g =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render ~model:m_models ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"v25/RuntimeEfficiencyModels" g;
  assert_no_cobalt_selection ~label:"v25/RuntimeEfficiencyModels" g;
  (* Left chart (cols 10..62) and right Dual-Mirror chart (cols 78..134) BOTH span left/mid/right thirds *)
  let left_l = count_braille_in_rect g ~x0:10 ~x1:26 ~y0:6 ~y1:22 in
  let left_m = count_braille_in_rect g ~x0:27 ~x1:44 ~y0:6 ~y1:22 in
  let left_r = count_braille_in_rect g ~x0:45 ~x1:63 ~y0:6 ~y1:22 in
  let right_l = count_braille_in_rect g ~x0:78 ~x1:95 ~y0:6 ~y1:22 in
  let right_m = count_braille_in_rect g ~x0:96 ~x1:114 ~y0:6 ~y1:22 in
  let right_r = count_braille_in_rect g ~x0:115 ~x1:135 ~y0:6 ~y1:22 in
  Alcotest.(check bool)
    (Printf.sprintf "left cache chart fills all 3 thirds (%d/%d/%d)" left_l left_m left_r)
    true (left_l >= 10 && left_m >= 10 && left_r >= 10);
  Alcotest.(check bool)
    (Printf.sprintf "right dual-mirror chart fills all 3 thirds (%d/%d/%d)"
       right_l right_m right_r)
    true (right_l >= 10 && right_m >= 10 && right_r >= 10);
  (* Also verify Velocity_tool_calls_and_p95 fallback when only tool_series exists *)
  let tool_series : Wire_runtime.tool_series =
    {
      generated_at_unix = now_unix;
      bucket_width = `Hour;
      utc_offset_min = 540;
      buckets =
        List.init 12 (fun i ->
            {
              Wire_runtime.start_unix =
                now_unix -. (float_of_int (12 - i) *. 3600.0);
              activity =
                Wire_runtime.Series_active
                  {
                    calls = 40 + (i * 12);
                    failures = 1;
                    deferred = 0;
                    p95_ms = 25.0 +. (float_of_int i *. 18.0);
                  };
            });
    }
  in
  let rt_tools_only =
    m0.runtime
    |> Runtime_store.set_tab Nav.Runtime_efficiency_spend
    |> Runtime_store.apply_tool_series ~observed_at:now_mono tool_series
  in
  let g_ts =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render
          ~model:{ m0 with freshness; runtime = rt_tools_only }
          ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"v25/RuntimeEfficiencyToolSeries" g_ts;
  let ts_braille = count_braille_in_rect g_ts ~x0:68 ~x1:139 ~y0:4 ~y1:24 in
  Alcotest.(check bool)
    (Printf.sprintf "tool_series fallback draws Braille dual-mirror (got %d)"
       ts_braille)
    true (ts_braille >= 20)

let test_v25_runtime_quotas_collapsed_and_expanded_unreported () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_ko () in
  let freshness = { m0.freshness with last_wall_unix = now_unix } in
  let mk_unrep ?(runtime_ids = []) id disp =
    {
      Wire_runtime.scope = "api_wallet";
      scope_id = id;
      credential_source = Wire_runtime.Source_provider_row id;
      runtime_ids;
      credential_state = None;
      providers = [ { id; display_name = disp } ];
      state = Wire_runtime.Account_not_reported_since_start;
      cost_state = Format_val.Unreported;
      standing = None;
    }
  in
  let acct_zai : Wire_runtime.account_usage =
    {
      scope = "subscription";
      scope_id = "1d3a9988";
      credential_source = Wire_runtime.Source_provider_row "1d3a9988";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "glm-coding"; display_name = "Z.AI Coding" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "5h";
              source = None;
              kind = Wire_runtime.Window_five_hour;
              role = Wire_runtime.Role_gates_model_calls;
              utilization = Wire_runtime.Util_percent 64;
              resets_at_unix = Some (now_unix +. 5400.0);
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Subscription_zero;
      standing = verified_standing;
    }
  in
  let acct_or : Wire_runtime.account_usage =
    {
      scope = "api_wallet";
      scope_id = "openrouter";
      credential_source = Wire_runtime.Source_provider_row "openrouter";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "openrouter"; display_name = "OpenRouter" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "wallet";
              source = None;
              kind = Wire_runtime.Window_provider_label "wallet";
              role = Wire_runtime.Role_gates_model_calls;
              utilization =
                Wire_runtime.Util_credit_balance
                  { currency = "USD"; total = Some 80.0; remaining = 2.50 };
              resets_at_unix = None;
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Amount 2.50;
      standing = verified_standing;
    }
  in
  let acct_exh : Wire_runtime.account_usage =
    {
      scope = "api_wallet";
      scope_id = "ollama_cloud";
      credential_source = Wire_runtime.Source_provider_row "ollama_cloud";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = "ollama_cloud"; display_name = "Ollama Cloud" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "wallet";
              source = None;
              kind = Wire_runtime.Window_provider_label "wallet";
              role = Wire_runtime.Role_gates_model_calls;
              utilization =
                Wire_runtime.Util_credit_balance
                  { currency = "USD"; total = Some 20.0; remaining = 0.0 };
              resets_at_unix = None;
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Exhausted_zero;
      standing = payment_block;
    }
  in
  let resolved : Wire_runtime.runtime_resolved_snapshot =
    {
      generated_at_iso = "2026-11-22T02:00:00Z";
      provider_admission = [];
      config_path = Some ".masc/runtime.toml";
      default_route = Some "default";
      lanes = [];
      runtimes =
        [
          {
            id = "alice.opus";
            provider_id = "claude_code_1c0558f0";
            provider = "claude_code_1c0558f0";
            model = Some "opus";
            declared_reasoning_effort = None;
            transport = Some "cli";
            is_local = false;
            is_default = true;
            credential_state = None;
            supports_image_input = None;
            supports_image_output = None;
          };
        ];
      media = None;
    }
  in
  let rt =
    m0.runtime
    |> Runtime_store.set_tab Nav.Runtime_quotas_credits
    |> Runtime_store.apply_runtime_resolved ~observed_at:now_mono resolved
    |> Runtime_store.apply_usage_windows ~observed_at:now_mono
         ({
            accounts =
              [
                mk_unrep ~runtime_ids:[ "alice.opus" ] "claude_code_1c0558f0"
                  "claude_code_1c0558f0";
                mk_unrep "custom_cli_9f8e7d6c" "custom_cli_9f8e7d6c";
                mk_unrep "antigravity_e5f60718" "antigravity_e5f60718";
                acct_zai;
                acct_or;
                acct_exh;
              ];
          })
  in
  let g_collapsed =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render ~model:{ m0 with freshness; runtime = rt } ~cache
          ~rect gr)
  in
  assert_grid_invariants ~label:"v25/RuntimeQuotasCollapsed" g_collapsed;
  assert_no_cobalt_selection ~label:"v25/RuntimeQuotasCollapsed" g_collapsed;
  (* Expanding via toggle_unreported_accounts *)
  let rt_exp = Runtime_store.toggle_unreported_accounts rt in
  let g_exp =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render ~model:{ m0 with freshness; runtime = rt_exp }
          ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"v25/RuntimeQuotasExpanded" g_exp

let test_v25_infra_sandboxes_8col_mapping_and_inspector () =
  let m_base = make_rich_model ~lang:Say.Lang_ko ~cols:140 ~rows:40 in
  let m =
    {
      m_base with
      infra =
        Infra_store.set_tab Nav.Infra_sandboxes m_base.infra
        |> Infra_store.move_selection ~delta:2;
    }
  in
  let g =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_infra.render ~model:m ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"v25/InfraSandboxes8Col" g;
  assert_no_cobalt_selection ~label:"v25/InfraSandboxes8Col" g

let test_v25_knowledge_stacked_bar_and_conflict_rails () =
  let m_base = make_rich_model ~lang:Say.Lang_ko ~cols:140 ~rows:40 in
  let m_mem =
    {
      m_base with
      knowledge = Knowledge_store.set_tab Nav.Knowledge_memory m_base.knowledge;
    }
  in
  let g =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_knowledge.render ~model:m_mem ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"v25/KnowledgeMemory" g;
  assert_no_cobalt_selection ~label:"v25/KnowledgeMemory" g;
  let theme = Theme.of_preset m_mem.theme_preset in
  let violet = Color.of_rgb theme.status_ai in
  let amber = Color.of_rgb theme.status_attention in
  let rail_utf8 = Glyph.to_utf8 Glyph.Left_rail in
  let violet_rails = ref 0 in
  let amber_rails = ref 0 in
  let stacked_blocks = ref 0 in
  for y = 0 to 39 do
    for x = 0 to 139 do
      let c = Cell_grid.get g ~x ~y in
      match c.glyph with
      | Cell_grid.Utf8 s when String.equal s rail_utf8 ->
          if Color.equal c.style.fg violet then incr violet_rails;
          if Color.equal c.style.fg amber then incr amber_rails
      | Cell_grid.Utf8 s when String.equal s "\xe2\x96\x88" ->
          if x >= 65 then incr stacked_blocks
      | Cell_grid.Utf8 _
      | Cell_grid.Empty
      | Cell_grid.Ascii _
      | Cell_grid.Braille _
      | Cell_grid.Continuation ->
          ()
    done
  done;
  Alcotest.(check bool)
    (Printf.sprintf "MVCC Claim A renders Violet ▎ rail (got %d)" !violet_rails)
    true (!violet_rails >= 2);
  Alcotest.(check bool)
    (Printf.sprintf "MVCC Claim B renders Amber ▎ rail (got %d)" !amber_rails)
    true (!amber_rails >= 2);
  Alcotest.(check bool)
    (Printf.sprintf "Temporal Memory renders HOT/WARM/COLD Stacked_bar (got %d blocks)"
       !stacked_blocks)
    true (!stacked_blocks >= 20);
  (* Also verify Wiki Wide renders on 140x40 *)
  let m_wiki =
    {
      m_base with
      knowledge = Knowledge_store.set_tab Nav.Knowledge_wiki m_base.knowledge;
    }
  in
  let g_wiki =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_knowledge.render ~model:m_wiki ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"v25/KnowledgeWikiToc" g_wiki;
  assert_no_cobalt_selection ~label:"v25/KnowledgeWikiToc" g_wiki

let test_p1_7_fleet_health_counts_ssot () =
  let mk_k ~name ~health ?(paused = false) ?(keepalive_running = true) () :
      Wire_fleet.keeper_summary =
    {
      name;
      group = Some "MASC Core";
      company = "MASC Core";
      health;
      paused;
      keepalive_running;
      activation_mode = Wire_fleet.Activation_autonomous;
      runtime_id = "sonnet";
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
        mk_k ~name:(Printf.sprintf "work-%d" i) ~health:Wire_fleet.Keeper_working ())
    @ List.init 7 (fun i ->
        mk_k ~name:(Printf.sprintf "ok-%d" i) ~health:Wire_fleet.Keeper_healthy ())
    @ [ mk_k ~name:"deg-0" ~health:Wire_fleet.Keeper_degraded () ]
    @ List.init 5 (fun i ->
        mk_k ~name:(Printf.sprintf "fail-%d" i) ~health:Wire_fleet.Keeper_failing
          ~keepalive_running:true ())
    @ List.init 16 (fun i ->
        mk_k ~name:(Printf.sprintf "off-%d" i) ~health:Wire_fleet.Keeper_offline
          ~keepalive_running:false ())
  in
  let hc = Fleet_store.fleet_health_counts keepers in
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
    (hc.active + hc.failing + hc.paused + hc.offline);
  let k_off = mk_k ~name:"stopped-k" ~health:Wire_fleet.Keeper_offline ~keepalive_running:false () in
  let k_fail = mk_k ~name:"broken-k" ~health:Wire_fleet.Keeper_failing () in
  Alcotest.(check bool) "Keeper_offline maps to Health.Idle (not Down)" true
    (match Fleet_store.keeper_live_state k_off with
    | Health.Idle -> true
    | Health.Healthy
    | Health.Working _
    | Health.Needs_attention _
    | Health.Degraded _
    | Health.Down _ ->
        false);
  Alcotest.(check bool) "Keeper_failing maps to Health.Down" true
    (match Fleet_store.keeper_live_state k_fail with
    | Health.Down _ -> true
    | Health.Healthy
    | Health.Working _
    | Health.Needs_attention _
    | Health.Idle
    | Health.Degraded _ ->
        false)

let test_p1_5_infra_sandboxes_404_fallback_honesty () =
  let mk_k ~name ~health : Wire_fleet.keeper_summary =
    {
      name;
      group = Some "MASC Core";
      company = "MASC Core";
      health;
      paused = false;
      keepalive_running = (health <> Wire_fleet.Keeper_offline);
      activation_mode = Wire_fleet.Activation_autonomous;
      runtime_id = "sonnet";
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
        mk_k ~name:(Printf.sprintf "vm-ok-%02d" i) ~health:Wire_fleet.Keeper_healthy)
    @ List.init 14 (fun i ->
        mk_k ~name:(Printf.sprintf "vm-off-%02d" i) ~health:Wire_fleet.Keeper_offline)
  in
  let profiles =
    List.map (fun (k : Wire_fleet.keeper_summary) -> (k.name, Wire_fleet.Profile_microvm))
      keepers
  in
  let infra =
    Infra_store.empty
    |> Infra_store.set_tab Nav.Infra_sandboxes
    |> Infra_store.apply_sandboxes_fallback ~observed_at:now_mono
         ~wall_unix:now_unix ~keepers ~sandbox_profiles:profiles
         ~tool_series_totals:None
  in
  (match Observed.to_option infra.sandboxes with
  | None -> Alcotest.fail "expected fallback sandboxes snapshot"
  | Some snap ->
      Alcotest.(check int) "19 microVM guests synthesized" 19 snap.microvm_declared;
      Alcotest.(check int)
        "microvm_running = 0 when agent_socket = Socket_absent (never 5/19)" 0
        snap.microvm_running;
      List.iter
        (fun (g : Wire_infra.microvm_guest) ->
          Alcotest.(check bool) "fallback shim_parity = Shim_undeclared" true
            (g.shim_parity = Wire_infra.Shim_undeclared);
          Alcotest.(check bool)
            "fallback presence is NOT 'running' when Socket_absent" false
            (String.equal g.presence "running"))
        snap.microvm_guests);
  List.iter
    (fun lang ->
      let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang () in
      let m =
        {
          m0 with
          freshness = { m0.freshness with last_wall_unix = now_unix };
          infra;
        }
      in
      let g =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_infra.render ~model:m ~cache ~rect gr)
      in
      assert_grid_invariants ~label:("P1-5/InfraFallback/" ^ Say.lang_code lang) g;
      (* Zoomed Infra_sandboxes *)
      let m_zoom_sb =
        {
          m with
          nav =
            {
              m.nav with
              workspace = Nav.Infra;
              zoomed = true;
              pane_index = 0;
            };
          infra = Infra_store.set_tab Nav.Infra_sandboxes m.infra;
        }
      in
      let g_zoom =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_infra.render ~model:m_zoom_sb ~cache ~rect gr)
      in
      assert_grid_invariants ~label:("P1-5/SandboxZoom/" ^ Say.lang_code lang) g_zoom)
    [ Say.Lang_ko; Say.Lang_en ]

let test_p0_1_p0_2_runtime_spend_provenance_mtd_and_dual_usd () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_ko () in
  let freshness = { m0.freshness with last_wall_unix = now_unix } in
  (* 32 active keepers in fleet roster *)
  let active_keepers =
    List.init 32 (fun i ->
        {
          Wire_fleet.name = Printf.sprintf "active-keeper-%02d" i;
          group = Some "MASC Core";
          company = "MASC Core";
          health = Wire_fleet.Keeper_healthy;
          paused = false;
          keepalive_running = true;
          activation_mode = Wire_fleet.Activation_autonomous;
          runtime_id = "sonnet";
          model_id = None;
          current_task_id = None;
          context = Observed.unreported;
          total_turns = Observed.unreported;
          last_turn_at_unix = None;
          active_turn = None;
        })
  in
  let fleet = Fleet_store.apply_keepers ~observed_at:now_mono active_keepers m0.fleet in
  let keeper_costs : Wire_runtime.keeper_costs_window =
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
          };
        ];
    }
  in
  (* 1. Keeper-costs only: Spend_keeper_turns_24h & Spend_window_24h *)
  let rt_kp_only =
    m0.runtime
    |> Runtime_store.apply_keeper_costs ~observed_at:now_mono keeper_costs
  in
  let bd_kp = Runtime_store.spend_24h_breakdown rt_kp_only in
  Alcotest.(check bool) "keeper-only source = Spend_keeper_turns_24h" true
    (bd_kp.source = Runtime_store.Spend_keeper_turns_24h);
  Alcotest.(check (option (float 0.01))) "keeper-only total = 7.83" (Some 7.83)
    (Observed.to_option bd_kp.total_usd);
  Alcotest.(check (option (float 0.01))) "keeper-only system delta = None" None
    bd_kp.system_unattributed_usd;
  (match Runtime_store.keeper_spend_table_window rt_kp_only with
  | Runtime_store.Spend_window_24h { window_minutes = 1440 } -> ()
  | Runtime_store.Spend_window_24h _
  | Runtime_store.Spend_window_mtd _
  | Runtime_store.Spend_window_month_complete _
  | Runtime_store.Spend_window_none ->
      Alcotest.fail "expected Spend_window_24h(1440)");
  (* 2. Add models/metrics ($82.57 24h provider total, peak 4200 calls & $6.12/h)
     and monthly MTD efficiency (40 keepers = 32 active + 8 retired). *)
  let buckets =
    List.init 24 (fun i ->
        let fi = float_of_int i in
        {
          Wire_runtime.ts_start = now_unix -. (float_of_int (24 - i) *. 3600.0);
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
  let models_metrics : Wire_runtime.models_metrics_snapshot =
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
          Wire_runtime.keeper = Printf.sprintf "active-keeper-%02d" i;
          turns = 100 + i;
          input_tokens = 200_000;
          cache_read_tokens = Observed.unreported;
          cache_paired_read_tokens = None;
          cache_paired_input_tokens = None;
          cache_creation_tokens = Observed.unreported;
          output_tokens = 12_000;
          cache_hit_pct = Observed.unreported;
          cost_usd = 16.0;
          cost_complete = true;
          calls = 250;
          failed = 1;
          deferred = 0;
          tool_ms = 5000.0;
        })
    @ List.init 8 (fun i ->
        {
          Wire_runtime.keeper = Printf.sprintf "retired-keeper-%02d" i;
          turns = 50 + i;
          input_tokens = 80_000;
          cache_read_tokens = Observed.unreported;
          cache_paired_read_tokens = None;
          cache_paired_input_tokens = None;
          cache_creation_tokens = Observed.unreported;
          output_tokens = 4_000;
          cache_hit_pct = Observed.unreported;
          cost_usd = 20.05;
          cost_complete = true;
          calls = 120;
          failed = 0;
          deferred = 0;
          tool_ms = 2000.0;
        })
  in
  let eff_mtd : Wire_runtime.efficiency_month =
    {
      month = "2026-11";
      window_kind = Some Wire_runtime.Efficiency_month_mtd;
      generated_at_unix = now_unix;
      days_covered = 22;
      keepers = eff_rows;
      fleet =
        {
          turns_total = 4200;
          calls_per_turn = 2.4;
          tool_s_per_turn = 1.2;
          output_tokens_per_turn = 120.0;
          input_tokens_per_turn = 2100.0;
          cost_usd_per_turn = 0.16;
          cost_complete = true;
          fleet_cache_hit_pct = Observed.unreported;
        };
      velocity = [];
    }
  in
  let rt_full =
    rt_kp_only
    |> Runtime_store.set_tab Nav.Runtime_efficiency_spend
    |> Runtime_store.apply_models_metrics ~observed_at:now_mono models_metrics
    |> Runtime_store.apply_efficiency ~observed_at:now_mono eff_mtd
  in
  let bd_full = Runtime_store.spend_24h_breakdown rt_full in
  Alcotest.(check bool) "provider source = Spend_provider_24h" true
    (bd_full.source = Runtime_store.Spend_provider_24h);
  Alcotest.(check (option (float 0.01))) "provider total = 82.57" (Some 82.57)
    (Observed.to_option bd_full.total_usd);
  Alcotest.(check (option (float 0.01))) "keeper attributed = 7.83" (Some 7.83)
    (Observed.to_option bd_full.keeper_attributed_usd);
  Alcotest.(check (option (float 0.01))) "system delta = 74.74" (Some 74.74)
    bd_full.system_unattributed_usd;
  (match Runtime_store.keeper_spend_table_window rt_full with
  | Runtime_store.Spend_window_mtd { month = "2026-11"; days_covered = 22 } -> ()
  | Runtime_store.Spend_window_mtd _
  | Runtime_store.Spend_window_month_complete _
  | Runtime_store.Spend_window_24h _
  | Runtime_store.Spend_window_none ->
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
      window_kind = Some Wire_runtime.Efficiency_month_complete;
    }
  in
  let rt_complete =
    Runtime_store.apply_efficiency ~observed_at:now_mono eff_complete rt_full
  in
  (match Runtime_store.keeper_spend_table_window rt_complete with
  | Runtime_store.Spend_window_month_complete { month = "2026-10"; days_covered = 31 } -> ()
  | Runtime_store.Spend_window_month_complete _
  | Runtime_store.Spend_window_mtd _
  | Runtime_store.Spend_window_24h _
  | Runtime_store.Spend_window_none ->
      Alcotest.fail "expected Spend_window_month_complete(2026-10, 31)")

(* A held-back account's detail says when the server looks at it again and
   who set that time, in the dashboard's words (RFC quotas D4). *)
let test_standing_detail_names_the_end_and_who_set_it () =
  let now_unix = 1_795_250_000.0 in
  let until = now_unix +. 600.0 in
  let clock _ = Some "14:30" in
  let detail standing =
    Runtime_standing_view.detail_label ~lang:Say.Lang_ko ~now_unix ~clock
      standing
  in
  let countdown = Domain_helpers.format_countdown ~now_unix until in
  Alcotest.(check string) "a deferral names its end and who set it"
    (Printf.sprintf
       "뒤로 밀림 · 사용 창 · 14:30 (%s) 까지 다른 후보 먼저 (제공사가 밝힌 시각)"
       countdown)
    (detail
       { Wire_runtime_standing.state = Wire_runtime_standing.Deferred;
         cause = Some Wire_runtime_standing.Cause_window;
         until = Some (until, Wire_runtime_standing.Until_by_provider) });
  Alcotest.(check string) "an account block says when it is checked again"
    (Printf.sprintf "막힘 (계정) · 결제 · 다시 확인 14:30 (%s)" countdown)
    (detail
       { Wire_runtime_standing.state = Wire_runtime_standing.Blocked_account;
         cause = Some Wire_runtime_standing.Cause_payment;
         until = Some (until, Wire_runtime_standing.Until_by_masc) });
  Alcotest.(check string) "a block without a cause says so"
    "막힘 · 원인 모름"
    (detail
       { Wire_runtime_standing.state = Wire_runtime_standing.Blocked;
         cause = None; until = None })

let test_p1_9_p1_10_quotas_max_window_buckets_and_human_cooldowns () =
  (* Saturated Subscription_zero account: 5h=0%, 7d=100% (max across ALL windows!) *)
  let acct_sat_sub : Wire_runtime.account_usage =
    {
      scope = "subscription";
      scope_id = "sub_sat";
      credential_source = Wire_runtime.Source_provider_row "claude_code_sat";
      runtime_ids = [ "slot-5d" ];
      credential_state = None;
      providers = [ { id = "claude_code_sat"; display_name = "Claude Code Sat" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "5h";
              source = None;
              kind = Wire_runtime.Window_five_hour;
              role = Wire_runtime.Role_gates_model_calls;
              utilization = Wire_runtime.Util_percent 0;
              resets_at_unix = Some (now_unix +. 3600.0);
              observed_at_unix = now_unix;
            };
            {
              limit_id = Some "7d";
              source = None;
              kind = Wire_runtime.Window_seven_day;
              role = Wire_runtime.Role_gates_model_calls;
              utilization = Wire_runtime.Util_percent 100;
              resets_at_unix = Some (now_unix +. (5.0 *. 86400.0) +. (21.0 *. 3600.0));
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Subscription_zero;
      standing = window_deferral ~until:(now_unix +. (5.0 *. 86400.0) +. (21.0 *. 3600.0));
    }
  in
  let mk_cooldown_sub ~id ~disp ~reset_sec : Wire_runtime.account_usage =
    {
      scope = "subscription";
      scope_id = id;
      credential_source = Wire_runtime.Source_provider_row id;
      runtime_ids = [ "slot-" ^ String.sub id 3 (String.length id - 3) ];
      credential_state = None;
      providers = [ { id; display_name = disp } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "7d";
              source = None;
              kind = Wire_runtime.Window_seven_day;
              role = Wire_runtime.Role_gates_model_calls;
              utilization = Wire_runtime.Util_percent 100;
              resets_at_unix = Some (now_unix +. reset_sec);
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Subscription_zero;
      standing = window_deferral ~until:(now_unix +. reset_sec);
    }
  in
  let acct_cd_43h =
    mk_cooldown_sub ~id:"cd_43h" ~disp:"Cooldown 43h"
      ~reset_sec:((43.0 *. 3600.0) +. (58.0 *. 60.0))
  in
  let acct_cd_12m =
    mk_cooldown_sub ~id:"cd_12m" ~disp:"Cooldown 12m"
      ~reset_sec:((12.0 *. 60.0) +. 4.0)
  in
  let acct_ollama_exh : Wire_runtime.account_usage =
    {
      scope = "api_wallet";
      scope_id = "ollama_cloud";
      credential_source = Wire_runtime.Source_provider_row "ollama_cloud";
      runtime_ids = [ "slot-ollama" ];
      credential_state = None;
      providers = [ { id = "ollama_cloud"; display_name = "Ollama Cloud" } ];
      state =
        Wire_runtime.Account_reported
          [
            {
              limit_id = Some "wallet";
              source = None;
              kind = Wire_runtime.Window_provider_label "wallet";
              role = Wire_runtime.Role_gates_model_calls;
              utilization =
                Wire_runtime.Util_credit_balance
                  { currency = "USD"; total = Some 20.0; remaining = 0.0 };
              resets_at_unix = None;
              observed_at_unix = now_unix;
            };
          ];
      cost_state = Format_val.Exhausted_zero;
      standing = payment_block;
    }
  in
  (* Extra healthy subscription accounts so left Quotas pane overflows (>16 rows) *)
  let extra_subs =
    List.init 18 (fun i ->
        let id = Printf.sprintf "sub_extra_%02d" i in
        {
          Wire_runtime.scope = "subscription";
          scope_id = id;
          credential_source = Wire_runtime.Source_provider_row id;
          runtime_ids = [];
          credential_state = None;
          providers = [ { id; display_name = Printf.sprintf "Sub Extra %02d" i } ];
          state =
            Wire_runtime.Account_reported
              [
                {
                  limit_id = Some "5h";
                  source = None;
                  kind = Wire_runtime.Window_five_hour;
                  role = Wire_runtime.Role_gates_model_calls;
                  utilization = Wire_runtime.Util_percent (15 + (i * 3));
                  resets_at_unix = Some (now_unix +. 7200.0);
                  observed_at_unix = now_unix;
                };
              ];
          cost_state = Format_val.Subscription_zero;
          standing = verified_standing;
        })
  in
  let accounts =
    [ acct_sat_sub; acct_cd_43h; acct_cd_12m; acct_ollama_exh ] @ extra_subs
  in
  let runtimes : Wire_runtime.runtime_option list =
    [
      { id = "slot-ollama"; provider_id = "ollama_cloud"; provider = "ollama_cloud"; model = Some "qwen3"; declared_reasoning_effort = None; transport = Some "http"; is_local = false; is_default = false; credential_state = None; supports_image_input = None; supports_image_output = None };
      { id = "slot-5d"; provider_id = "claude_code_sat"; provider = "claude_code_sat"; model = Some "sonnet"; declared_reasoning_effort = None; transport = Some "cli"; is_local = false; is_default = true; credential_state = None; supports_image_input = None; supports_image_output = None };
      { id = "slot-43h"; provider_id = "cd_43h"; provider = "cd_43h"; model = Some "glm"; declared_reasoning_effort = None; transport = Some "http"; is_local = false; is_default = false; credential_state = None; supports_image_input = None; supports_image_output = None };
      { id = "slot-12m"; provider_id = "cd_12m"; provider = "cd_12m"; model = Some "kimi"; declared_reasoning_effort = None; transport = Some "http"; is_local = false; is_default = false; credential_state = None; supports_image_input = None; supports_image_output = None };
    ]
  in
  let resolved : Wire_runtime.runtime_resolved_snapshot =
    {
      generated_at_iso = "2026-11-22T02:00:00Z";
      provider_admission = [];
      config_path = Some ".masc/runtime.toml";
      default_route = Some "lane-honesty";
      lanes =
        [
          {
            id = "lane-honesty";
            declared = true;
            runtime_ids = [ "slot-ollama"; "slot-5d"; "slot-43h"; "slot-12m" ];
          };
        ];
      runtimes;
      media = None;
    }
  in
  let probe : Wire_runtime.runtime_probe_snapshot =
    {
      generated_at = "2026-11-22T02:00:00Z";
      cache_ttl_sec = 60.0;
      cache_age_sec = Some 5.0;
      cache_hit = true;
      refresh_state = Wire_runtime.Probe_fresh;
      status = Wire_runtime.Probe_degraded;
      default_runtime_id = Some "slot-5d";
      runtimes_count = 4;
      probed_count = 4;
      reachable_count = 1;
      failed_count = 3;
      skipped_count = 0;
      providers =
        [
          (* The probe reached it in 297ms while its account reports
             Exhausted_zero. Only the server's standing holds a runtime back
             (RFC quotas D4); this fixture sends none, so the row is unread. *)
          {
            runtime_id = "slot-ollama";
            transport = `Http;
            status = "ok";
            reachable = Some true;
            http_status = Some 200;
            latency_ms = Some 297.0;
            error = None;
            checked_at = "2026-11-22T02:00:00Z";
          };
          {
            runtime_id = "slot-5d";
            transport = `Cli;
            status = "rate_limited";
            reachable = Some false;
            http_status = Some 429;
            latency_ms = None;
            error = Some "rate_limited";
            checked_at = "2026-11-22T02:00:00Z";
          };
          {
            runtime_id = "slot-43h";
            transport = `Http;
            status = "rate_limited";
            reachable = Some false;
            http_status = Some 429;
            latency_ms = None;
            error = Some "rate_limited";
            checked_at = "2026-11-22T02:00:00Z";
          };
          {
            runtime_id = "slot-12m";
            transport = `Http;
            status = "rate_limited";
            reachable = Some false;
            http_status = Some 429;
            latency_ms = None;
            error = Some "rate_limited";
            checked_at = "2026-11-22T02:00:00Z";
          };
        ];
      errors = [];
      observations = [];
      limitations = [];
    }
  in
  List.iter
    (fun lang ->
      let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang () in
      let freshness = { m0.freshness with last_wall_unix = now_unix } in
      let rt_base =
        m0.runtime
        |> Runtime_store.apply_runtime_resolved ~observed_at:now_mono resolved
        |> Runtime_store.apply_usage_windows ~observed_at:now_mono
             ({ accounts })
        |> Runtime_store.apply_runtime_probe ~observed_at:now_mono probe
      in
      (* A. Quotas & Credits tab *)
      let g_q =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_runtime.render
              ~model:
                {
                  m0 with
                  freshness;
                  runtime = Runtime_store.set_tab Nav.Runtime_quotas_credits rt_base;
                }
              ~cache ~rect gr)
      in
      assert_grid_invariants ~label:("P1-9/Quotas/" ^ Say.lang_code lang) g_q;
      (* B. Failover Lanes tab *)
      let g_l =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_runtime.render
              ~model:
                {
                  m0 with
                  freshness;
                  runtime = Runtime_store.set_tab Nav.Runtime_failover_lanes rt_base;
                }
              ~cache ~rect gr)
      in
      assert_grid_invariants ~label:("P1-10/Lanes/" ^ Say.lang_code lang) g_l;
      (* Exhausted_zero provider returning HTTP 429 *)
      let probe_exh_429 =
        {
          probe with
          providers =
            [
              {
                runtime_id = "slot-ollama";
                transport = `Http;
                status = "rate_limited";
                reachable = Some false;
                http_status = Some 429;
                latency_ms = None;
                error = Some "429 quota exhausted";
                checked_at = "2026-11-22T02:00:00Z";
              };
            ];
        }
      in
      let resolved_exh_429 =
        {
          resolved with
          lanes =
            [ { id = "lane-exh-429"; declared = true; runtime_ids = [ "slot-ollama" ] } ];
        }
      in
      let rt_exh_429 =
        m0.runtime
        |> Runtime_store.apply_runtime_resolved ~observed_at:now_mono resolved_exh_429
        |> Runtime_store.apply_usage_windows ~observed_at:now_mono
             { accounts }
        |> Runtime_store.apply_runtime_probe ~observed_at:now_mono probe_exh_429
        |> Runtime_store.set_tab Nav.Runtime_failover_lanes
      in
      let g_exh_429 =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_runtime.render
              ~model:{ m0 with freshness; runtime = rt_exh_429 }
              ~cache ~rect gr)
      in
      assert_grid_invariants ~label:("P1-10/Exh429/" ^ Say.lang_code lang) g_exh_429)
    [ Say.Lang_ko; Say.Lang_en ]

let test_feature_wave1_domain_renders () =
  let m_base = make_rich_model ~lang:Say.Lang_en ~cols:140 ~rows:40 in
  (* 1. Artifacts right pane renders HTML body preview *)
  let sel_art =
    match Knowledge_store.selected_artifact m_base.knowledge with
    | Some a -> a
    | None -> Alcotest.fail "expected sample artifact in make_rich_model"
  in
  let detail : Wire_knowledge.published_artifact_detail =
    {
      artifact = sel_art;
      content = "<!doctype html>\n<h1>Daily Scorecard HTML Body</h1>";
      revisions = [];
      sharing = Some { shared = false; version = 0 };
    }
  in
  let m_art =
    {
      m_base with
      nav = { m_base.nav with workspace = Nav.Knowledge };
      knowledge =
        m_base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_store.apply_artifact_detail ~observed_at:now_mono detail;
    }
  in
  let g_art =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_knowledge.render ~model:m_art ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave1/Artifacts" g_art;
  let txt_art = grid_all_text g_art in
  Alcotest.(check bool) "Artifacts right pane shows HTML body preview" true
    (contains_sub ~needle:"Daily Scorecard HTML Body" ~haystack:txt_art);

  (* 2. Runtime_addons_browser *)
  let m_ab =
    {
      m_base with
      nav = { m_base.nav with workspace = Nav.Runtime };
      runtime = Runtime_store.set_tab Nav.Runtime_addons_browser m_base.runtime;
    }
  in
  let render_addons model =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render ~model ~cache ~rect gr)
  in
  let g_ab =
    render_addons
      { m_ab with
        freshness =
          { m_ab.freshness with
            observer = Health.Live { last_event_ns = now_mono; revision = 1 } } }
  in
  assert_grid_invariants ~label:"Wave1/AddonsBrowser" g_ab;

  (* 3. Infra Activity & Logs for Entry_event *)
  let m_logs =
    {
      m_base with
      nav = { m_base.nav with workspace = Nav.Infra };
      infra =
        m_base.infra
        |> Infra_store.set_tab Nav.Infra_activity_logs
        |> Infra_store.set_source_filter Infra_store.Source_events;
    }
  in
  let g_logs =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_infra.render ~model:m_logs ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave1/InfraEvents" g_logs

let test_wave2_tools_artifacts_board_renders () =
  let m_base = make_rich_model ~lang:Say.Lang_en ~cols:140 ~rows:40 in
  (* 1. Runtime_tools_usage: all 3 subviews (Usage Calls, Catalog Tree, Keeper Surface & Skills) + Tool_dive *)
  let live_dash =
    match
      Wire_runtime.decode_tools_dashboard ~observed_at:now_mono
        (Yojson.Safe.from_string
           {|{"data":{"dashboardTools":{
               "__typename": "DashboardToolsReady",
               "totalCalls": 99,
               "distinctToolsCalled": 1,
               "registeredCount": 2,
               "tools": [
                 { "name": "masc_board_post",
                   "description": "Post to board",
                   "directCallAllowed": true,
                   "visibility": "default",
                   "requiredPermission": null,
                   "domain": null,
                   "family": null,
                   "surfaces": ["keeper", "mcp"],
                   "docRefs": [] },
                 { "name": "keeper_memory_search",
                   "description": "Search memory",
                   "directCallAllowed": true,
                   "visibility": "default",
                   "requiredPermission": null,
                   "domain": null,
                   "family": null,
                   "surfaces": ["keeper"],
                   "docRefs": [] }
               ],
               "usageByTool": [
                 { "name": "masc_board_post",
                   "publicNames": ["board_post"],
                   "callCount": 99,
                   "deferredCount": 0,
                   "failureCount": 1,
                   "p95Ms": 45.0 }
               ],
               "neverCalled": [],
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
               },
               "volumeGcSummary": null,
               "keeperCleanupSummary": null
             }}}|})
    with
    | Ok d -> d
    | Error e -> Alcotest.fail e
  in
  let skills =
    match
      Wire_runtime.decode_skills_snapshot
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
    |> Runtime_store.set_tab Nav.Runtime_tools_usage
    |> Runtime_store.apply_tools_dashboard ~observed_at:now_mono live_dash
    |> Runtime_store.apply_skills ~observed_at:now_mono skills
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
    |> Runtime_store.set_tools_subview Runtime_store.Tools_prompts_presets
    |> Runtime_store.apply_prompts_catalog ~observed_at:now_mono
         {
           prompts =
             [
               {
                 key = "keeper.system";
                 category = "keeper";
                 operator_surface = "tui";
                 description = "Keeper prompt";
                 effective = "Line1\nLine2";
                 file_value = Some "Default";
                 override_value = Some "Line1\nLine2";
                 file_path = None;
                 source = "override";
                 has_override = true;
                 override_default_moved = false;
                 char_count = 11;
                 template_variables = [ "keeper" ];
               };
             ];
           held_back =
             [ { key = "bad.prompt"; bytes = 99999; reason = "size limit" } ];
         }
    |> Runtime_store.apply_presets_listing ~observed_at:now_mono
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
    |> Runtime_store.apply_runtime_params ~observed_at:now_mono
         {
           parameters =
             [
               {
                 key = "keeper.max_turns";
                 current = `Int 16;
                 default = `Int 8;
                 has_override = true;
                 description = Some "Max turns";
                 value_type = Some "int";
                 choices = [];
               };
             ];
         }
    |> Runtime_store.apply_async_requests ~observed_at:now_mono
         {
           state =
             Wire_runtime.Async_ready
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
                 completed_at = None;
                 ok = None;
                 result_preview = None;
               };
             ];
         }
  in
  List.iter
    (fun (lbl, sec) ->
      let rt_s = Runtime_store.set_prompts_presets_section sec rt_pp_base in
      let g_pp =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_runtime.render ~model:{ m_base with runtime = rt_s } ~cache
              ~rect gr)
      in
      assert_grid_invariants ~label:("Wave4L3/" ^ lbl) g_pp)
    [
      ("Prompts", Runtime_store.Sec_prompts);
      ("Presets", Runtime_store.Sec_presets);
      ("Params", Runtime_store.Sec_params);
      ("Async", Runtime_store.Sec_async_requests);
    ];
  let rt_sd =
    rt2
    |> Runtime_store.apply_skill_editor_loaded ~observed_at:now_mono
         ~reference:"ocaml-coding"
         {
           reference = "ocaml-coding";
           reference_json = `Assoc [];
           snapshot_revision = "rev-1";
           source_text = "---\nname: ocaml-coding\n---\n# Guide";
           access = Wire_runtime.Skill_read_write;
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
    |> Runtime_store.apply_exact_run_detail ~observed_at:now_mono ~run_id:"run-42"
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
    |> Runtime_store.apply_lane_addon_asks ~observed_at:now_mono
         [
           {
             declaration_id = "decl-1";
             title = "Demo";
             ask_id = "ask-1";
             asked_at = 1700000000.0;
             context = None;
             questions =
               [
                 {
                   question_id = "q-1";
                   header = "Confirmation";
                   prompt = "Confirm?";
                   mode = Wire_work.Ask_single;
                   allow_free_text = false;
                   free_text_hint = None;
                   choices = [];
                 };
               ];
             resolution = Wire_work.Ask_open;
           };
         ]
    |> Runtime_store.apply_browser_op_receipt ~observed_at:now_mono
         { ok = true; summary = "click done"; data_json = None; error = None }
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
              runtime = Runtime_store.set_tab Nav.Runtime_addons_browser rt_l4;
            }
          ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Wave4L4/AddonsBrowserOperator" g_ab;

  (* 2. Rich HTML Artifact rendering: strips <script>, toggles [v] Raw *)
  let sel_art = Option.get (Knowledge_store.selected_artifact m_base.knowledge) in
  let html_detail : Wire_knowledge.published_artifact_detail =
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
      sharing = Some { shared = true; version = 1 };
    }
  in
  let chk : Wire_knowledge.artifact_check =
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
        |> Knowledge_store.select_artifact_by_id ~id_or_sha:sel_art.id
        |> Knowledge_store.apply_artifact_detail ~observed_at:now_mono html_detail
        |> Knowledge_store.apply_artifact_checks ~observed_at:now_mono [ chk ]
        |> Knowledge_store.set_artifact_search "Val2";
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
      knowledge = Knowledge_store.toggle_artifact_view_mode m_art_doc.knowledge;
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
  let p_root = Option.get (Knowledge_store.selected_post m_base.knowledge) in
  let c1 : Wire_knowledge.board_comment =
    {
      id = "c-1";
      post_id = p_root.id;
      parent_id = None;
      author = "alpha";
      body = "Top level comment";
      created_at_unix = 1795252000.0;
      score = 2;
      attachments = [];
    }
  in
  let c2 : Wire_knowledge.board_comment =
    {
      id = "c-2";
      post_id = p_root.id;
      parent_id = Some "c-1";
      author = "beta";
      body = "Nested reply comment";
      created_at_unix = 1795252010.0;
      score = 1;
      attachments = [];
    }
  in
  let k_armed =
    let k0 =
      m_base.knowledge
      |> Knowledge_store.apply_thread ~observed_at:now_mono (p_root, [ c1; c2 ])
    in
    match
      Knowledge_store.press_vote ~target:(Knowledge_store.Vote_post p_root.id)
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
  let selected_reply =
    k_armed
    |> Knowledge_store.toggle_thread_view
    |> Knowledge_store.step_thread_comment ~post_id:p_root.id ~delta:1
    |> Knowledge_store.selected_thread_comment ~post_id:p_root.id
    |> Option.map (fun (row : Knowledge_store.threaded_comment) ->
           (row.comment.id, row.comment.parent_id))
  in
  Alcotest.(check (option (pair string (option string))))
    "Selecting the nested comment preserves its reply parent"
    (Some (c2.id, Some c1.id)) selected_reply

let test_layer3_repos_prs_git_drift_and_board_multiline_visibility () =
  let m_base = make_rich_model ~lang:Say.Lang_en ~cols:140 ~rows:40 in
  let sel_repo = Option.get (Infra_store.selected_repository m_base.infra) in
  let pulls_snap : Wire_infra.repository_pulls_snapshot =
    {
      reader_state = "ready";
      reader_detail = None;
      repositories_error = None;
      entries =
        [
          {
            repository_id = sel_repo.id;
            slug = Some "jeong-sik/masc";
            state = "read";
            undecodable = 0;
            failure_summary = None;
            pulls =
              [
                {
                  repo_slug = "jeong-sik/masc";
                  number = 54666;
                  draft = false;
                  checks = "passing";
                  review = "approved";
                  mergeable = "mergeable";
                  author = Some "jeong-sik";
                  keeper = None;
                  title = Some "Operator visibility wave";
                  head_review = "reviewed_on_head";
                };
              ];
          };
        ];
    }
  in
  let repo_obs : Wire_infra.repository_observation =
    {
      repo_id = sel_repo.id;
      git_status =
        Some
          {
            available = true;
            dirty = true;
            changed_files = 3;
            conflicted_files = 0;
            error = None;
          };
      sync_currency =
        Some
          {
            available = true;
            target_ref = Some "origin/main";
            behind = 2;
            ahead = 1;
            error = None;
          };
    }
  in
  let m_repo =
    {
      m_base with
      infra =
        m_base.infra
        |> Infra_store.set_tab Nav.Infra_repos_changes
        |> Infra_store.apply_repository_pulls ~observed_at:now_mono pulls_snap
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
  let extra_pull (entry : Wire_infra.repository_pulls_entry) =
    match entry.pulls with
    | first :: rest -> { entry with pulls = first :: { first with number = 54667 } :: rest }
    | [] -> entry
  in
  let two_pulls =
    { compact with infra = Infra_store.apply_repository_pulls ~observed_at:now_mono
        { pulls_snap with entries = List.map extra_pull pulls_snap.entries } compact.infra }
  in
  let diff_end model =
    let last, _ = Update_nav_move.apply_move model Masc_tui_keymap.Keymap.End in
    last.infra.diff_scroll_offset
  in
  Alcotest.(check int) "an undisplayed pull leaves the final diff line reachable"
    (diff_end compact) (diff_end two_pulls);

  (* Board preview: multi-line comments *)
  let p_root = Option.get (Knowledge_store.selected_post m_base.knowledge) in
  let multi_c : Wire_knowledge.board_comment =
    {
      id = "c-multi";
      post_id = p_root.id;
      parent_id = None;
      author = "reviewer";
      body = "LineOneToken\n\n- LineTwoToken\n- LineThreeToken";
      created_at_unix = 1795252000.0;
      score = 4;
      attachments = [];
    }
  in
  let k_multi =
    m_base.knowledge
    |> Knowledge_store.apply_thread ~observed_at:now_mono (p_root, [ multi_c ])
  in
  let g_board =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_knowledge.render ~model:{ m_base with knowledge = k_multi }
          ~cache ~rect gr)
  in
  assert_grid_invariants ~label:"Layer3/BoardMultiLinePreview" g_board;
  let txt_board = grid_all_text g_board in
  Alcotest.(check bool) "Board preview renders multi-line comment" true
    (contains_sub ~needle:"LineOneToken" ~haystack:txt_board
     && contains_sub ~needle:"LineTwoToken" ~haystack:txt_board)

let test_runtime_quotas_grouped_paused_runtimes_parity () =
  let tz_offset_sec = 9 * 3600 in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_ko ~cols:140 ~rows:40 ~tz_offset_sec ()
  in
  let now_unix = 1795658400.0 in
  let now_mono = Clock.Mono.of_ns 1_000_000_000L in
  let freshness = { m0.freshness with last_wall_unix = now_unix } in
  let mk_rt ~id ~provider ~model : Wire_runtime.runtime_option =
    {
      id;
      provider_id = provider;
      provider;
      model = Some model;
      declared_reasoning_effort = None;
      transport = Some "cli";
      is_local = false;
      is_default = false;
      credential_state = None;
      supports_image_input = None;
      supports_image_output = None;
    }
  in
  let mk_standing ~cause ~until ~by : Wire_runtime_standing.t =
    {
      Wire_runtime_standing.state = Wire_runtime_standing.Deferred;
      cause = Some cause;
      until = Some (until, by);
    }
  in
  let resolved : Wire_runtime.runtime_resolved_snapshot =
    {
      generated_at_iso = "2026-11-26T02:00:00Z";
      provider_admission = [];
      config_path = Some ".masc/runtime.toml";
      default_route = Some "default";
      lanes = [];
      runtimes =
        [
          mk_rt ~id:"claude_code_8ad4ff55:opus" ~provider:"claude_code_8ad4ff55" ~model:"opus";
          mk_rt ~id:"claude_code_8ad4ff55:sonnet" ~provider:"claude_code_8ad4ff55" ~model:"sonnet";
          mk_rt ~id:"codex_e641909e:gpt5" ~provider:"codex_e641909e" ~model:"gpt-5";
          mk_rt ~id:"codex_e641909e:mini" ~provider:"codex_e641909e" ~model:"gpt-5-mini";
          mk_rt ~id:"codex_5675bb80:gpt5" ~provider:"codex_5675bb80" ~model:"gpt-5";
          mk_rt ~id:"gemini:pro" ~provider:"gemini" ~model:"gemini-pro";
        ];
      media = None;
    }
  in
  let standings =
    [
      ( "claude_code_8ad4ff55:opus"
      , mk_standing ~cause:Wire_runtime_standing.Cause_window
          ~until:(now_unix +. 172_800.0)
          ~by:Wire_runtime_standing.Until_by_provider );
      ( "claude_code_8ad4ff55:sonnet"
      , mk_standing ~cause:Wire_runtime_standing.Cause_window
          ~until:(now_unix +. 172_800.0)
          ~by:Wire_runtime_standing.Until_by_provider );
      ( "codex_e641909e:gpt5"
      , mk_standing ~cause:Wire_runtime_standing.Cause_window
          ~until:(now_unix +. 300.0)
          ~by:Wire_runtime_standing.Until_by_provider );
      ( "codex_5675bb80:gpt5"
      , mk_standing ~cause:Wire_runtime_standing.Cause_window
          ~until:(now_unix +. 360.0)
          ~by:Wire_runtime_standing.Until_by_provider );
      ( "gemini:pro"
      , mk_standing ~cause:Wire_runtime_standing.Cause_payment
          ~until:(now_unix +. 420.0) ~by:Wire_runtime_standing.Until_by_masc );
    ]
  in
  let rt =
    m0.runtime
    |> Runtime_store.set_tab Nav.Runtime_quotas_credits
    |> Runtime_store.apply_runtime_resolved ~observed_at:now_mono resolved
    |> Runtime_store.apply_usage_windows ~observed_at:now_mono
         ({ accounts = [] })
    |> Runtime_store.apply_runtime_standings standings
  in
  let g =
    render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
        Screen_runtime.render ~model:{ m0 with freshness; runtime = rt } ~cache
          ~rect gr)
  in
  assert_grid_invariants ~label:"Quotas/GroupedPausedRuntimes" g;
  (* Each provider row names the standing the server gave, not a judgment
     the TUI made from usage windows (RFC quotas D4). *)
  let txt = grid_all_text g in
  List.iter
    (fun needle ->
      Alcotest.(check bool) ("a provider row says " ^ needle) true
        (contains_sub ~needle ~haystack:txt))
    [ "뒤로 밀림 · 사용 창"; "뒤로 밀림 · 결제" ]

let test_pr2_rail_focus_and_runtime_p3_invariants () =
  let now_unix = 1795658400.0 in
  let now_mono = Clock.Mono.of_ns 1_000_000_000L in
  (* 1. File Peek: Left_rail ▎ is never clobbered by line numbers AND respects focus/blur *)
  let peek : Nav.file_peek =
    { keeper = "keeper-a"; path = "lib/sample.ml"; line = 2 }
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en ~cols:90 ~rows:24 () in
  let infra =
    m0.infra
    |> Infra_store.open_file_peek ~keeper:peek.keeper ~path:peek.path
    |> Infra_store.apply_file_peek ~observed_at:now_mono ~keeper:peek.keeper
         ~path:peek.path
         {
           path = peek.path;
           content = "let alpha = 1\nlet beta = 2\nlet gamma = 3";
           revision = "rev-1";
         }
  in
  let m_focused = { m0 with infra } in
  let m_blurred =
    { m_focused with nav = { m_focused.nav with pane_index = 1 } }
  in
  let theme = Theme.of_preset m_focused.theme_preset in
  let rail_utf8 = Glyph.to_utf8 Glyph.Left_rail in
  let find_rail_cell grid =
    let found = ref None in
    for y = 0 to Cell_grid.rows grid - 1 do
      for x = 0 to Cell_grid.cols grid - 1 do
        if Option.is_none !found then
          let c = Cell_grid.get grid ~x ~y in
          if Cell_grid.glyph_equal c.glyph (Cell_grid.Utf8 rail_utf8) then
            found := Some (x, y, c)
      done
    done;
    !found
  in
  let g_foc =
    render_into ~cols:90 ~rows:24 (fun ~cache ~rect gr ->
        Screen_file_peek.render ~peek ~model:m_focused ~cache ~rect gr)
  in
  let g_blur =
    render_into ~cols:90 ~rows:24 (fun ~cache ~rect gr ->
        Screen_file_peek.render ~peek ~model:m_blurred ~cache ~rect gr)
  in
  Alcotest.(check bool) "File Peek shows target line code without clobbering rail"
    true (contains_sub ~needle:"let beta = 2" ~haystack:(grid_all_text g_foc));
  (match find_rail_cell g_foc with
  | None -> Alcotest.fail "Focused File Peek must preserve Left_rail ▎ on target row"
  | Some (rx, ry, c) ->
      Alcotest.(check bool) "Focused File Peek rail uses theme.accent fg" true
        (Color.equal c.style.fg (Color.of_rgb theme.accent));
      Alcotest.(check bool) "Focused File Peek rail uses selection_bg" true
        (Color.equal c.style.bg (Color.of_rgb theme.selection_bg));
      Alcotest.(check bool) "Blurred File Peek omits active Left_rail ▎" true
        (Option.is_none (find_rail_cell g_blur));
      let blur_cell = Cell_grid.get g_blur ~x:rx ~y:ry in
      Alcotest.(check bool) "Blurred File Peek target row uses calm surface_2 bg"
        true (Color.equal blur_cell.style.bg (Color.of_rgb theme.surface_2)));
  (* 2. #54848 P3 #2: UTF-8 safe provider_disambiguator *)
  let mk_rt ~id ~provider ~model : Wire_runtime.runtime_option =
    {
      id;
      provider_id = provider;
      provider;
      model = Some model;
      declared_reasoning_effort = None;
      transport = Some "cli";
      is_local = false;
      is_default = false;
      credential_state = None;
      supports_image_input = None;
      supports_image_output = None;
    }
  in
  let resolved : Wire_runtime.runtime_resolved_snapshot =
    {
      generated_at_iso = "2026-11-26T02:00:00Z";
      provider_admission = [];
      config_path = Some ".masc/runtime.toml";
      default_route = Some "default";
      lanes = [];
      runtimes =
        [
          mk_rt ~id:"claude_팀프로덕션갑:opus" ~provider:"claude_팀프로덕션갑" ~model:"opus";
          mk_rt ~id:"claude_팀프로덕션을:sonnet" ~provider:"claude_팀프로덕션을" ~model:"sonnet";
          mk_rt ~id:"gemini:pro" ~provider:"gemini" ~model:"gemini-pro";
        ];
      media = None;
    }
  in
  let standings : (string * Wire_runtime_standing.t) list =
    [
      ( "claude_팀프로덕션갑:opus"
      , {
          Wire_runtime_standing.state = Wire_runtime_standing.Deferred;
          cause = Some Wire_runtime_standing.Cause_window;
          until =
            Some (now_unix +. 3600.0, Wire_runtime_standing.Until_by_provider);
        } );
      ( "claude_팀프로덕션을:sonnet"
      , {
          Wire_runtime_standing.state = Wire_runtime_standing.Deferred;
          cause = Some Wire_runtime_standing.Cause_rate;
          until = Some (now_unix +. 120.0, Wire_runtime_standing.Until_by_masc);
        } );
    ]
  in
  List.iter
    (fun lang ->
      let m_rt0 = Model.initial ~auth_session:Rbac.admin_session ~lang ~cols:140 ~rows:40 () in
      let rt =
        m_rt0.runtime
        |> Runtime_store.set_tab Nav.Runtime_quotas_credits
        |> Runtime_store.apply_runtime_resolved ~observed_at:now_mono resolved
        |> Runtime_store.apply_usage_windows ~observed_at:now_mono
             ({ accounts = [] })
        |> Runtime_store.apply_runtime_standings standings
      in
      let m_rt =
        {
          m_rt0 with
          nav = { m_rt0.nav with workspace = Nav.Runtime };
          freshness = { m_rt0.freshness with last_wall_unix = now_unix };
          runtime = rt;
        }
      in
      let g_rt =
        render_into ~cols:140 ~rows:40 (fun ~cache ~rect gr ->
            Screen_runtime.render ~model:m_rt ~cache ~rect gr)
      in
      let txt = grid_all_text g_rt in
      Alcotest.(check bool) "UTF-8 provider_disambiguator emits valid UTF-8" true
        (String.is_valid_utf_8 txt))
    [ Say.Lang_ko; Say.Lang_en ]

(* [Update_nav] measures the Wiki card with the layout [Screen_knowledge]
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
  let page_a : Wire_knowledge.wiki_page_detail =
    {
      page = "page-a";
      slug = "page-a";
      file = "page-a.md";
      frontmatter =
        {
          title = "page-a";
          summary = "";
          source = Wire_knowledge.Source_observation;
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
            target = Wire_knowledge.Link_page { slug = "page-b"; exists = true };
            raw = "page-b.md";
            line = 1;
          };
        ];
      embeds = [];
      backlinks = [ "page-b" ];
      lint_findings = [];
    }
  in
  let summary slug text : Wire_knowledge.wiki_page_summary =
    {
      slug;
      file = slug ^ ".md";
      title = slug;
      summary = text;
      source = Wire_knowledge.Source_observation;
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
  let idx : Wire_knowledge.wiki_index =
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
      Knowledge_store.empty
      |> Knowledge_store.set_tab Nav.Knowledge_wiki
      |> Knowledge_store.apply_wiki_index ~observed_at:now_mono idx
    in
    let knowledge =
      (if loaded then
         Knowledge_store.set_wiki_page ~slug:"page-a"
           (Observed.known ~observed_at:now_mono page_a)
           index
       else index)
      |> Knowledge_store.select_wiki_slug ~slug:"page-a"
    in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; zoomed; pane_index };
      knowledge;
    }
  in
  (* Chrome hands the screen an inset body rect (x > 0) of the size
     [Model.inner_body_width] x [Model.inner_body_height]. *)
  let draw (m : Model.t) =
    let w = Model.inner_body_width m and h = Model.inner_body_height m in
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
    let s = Update_nav.knowledge_detail_max_scroll m in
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
        (Model.is_wiki_detail_active m);
      check_max_scroll label m;
      let picked, _ = Update_nav.step_wiki_link ~now:now_mono ~delta:1 m in
      Alcotest.(check (option string)) (label ^ ": > picks the link")
        (Some "page-b.md")
        (Knowledge_store.selected_wiki_link ~slug:"page-a" picked.knowledge);
      Alcotest.(check bool) (label ^ ": > scrolls past the first screenful")
        true
        (picked.knowledge.detail_scroll_offset > 0);
      let unpicked =
        {
          picked with
          knowledge =
            Knowledge_store.select_wiki_link ~slug:"page-a" None
              picked.knowledge;
        }
      in
      Alcotest.(check int) (label ^ ": the picked link is drawn reversed") 1
        (reversed_cells (draw picked) - reversed_cells (draw unpicked)))
    [ ("zoomed 140x40", 140, 40, true, 0); ("split 220x50", 220, 50, false, 1) ];
  check_max_scroll "summary only, split 220x50"
    (model ~cols:220 ~rows:50 ~zoomed:false ~pane_index:1 ~loaded:false)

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

let test_runtime_connectors_slack_config_state_verdicts () =
  let render_slack ~error ~(gateway : Wire_runtime.connector_gateway) =
    let m0 = make_rich_model ~lang:Say.Lang_ko ~cols:160 ~rows:40 in
    let rt =
      m0.runtime
      |> Runtime_store.set_tab Nav.Runtime_connectors
      |> Runtime_store.apply_connectors ~observed_at:now_mono
           [
             {
               connector_id = "slack";
               display_name = "Slack";
               connection = Wire_runtime.Connector_offline;
               error;
               configured_bindings = Wire_runtime.Bindings_read [];
               gateway = Some gateway;
             };
           ]
    in
    let grid =
      render_into ~cols:160 ~rows:40 (fun ~cache ~rect g ->
          Screen_runtime.render ~model:{ m0 with runtime = rt } ~cache ~rect g)
    in
    assert_grid_invariants ~label:"Runtime_connectors/slack_config_state" grid;
    grid_all_text grid
  in
  let base_gateway : Wire_runtime.connector_gateway =
    {
      gateway_state = Wire_runtime.Gateway_disconnected;
      bot_token_present = false;
      app_token_present = Some false;
      config_state = Wire_runtime.Config_enabled;
      trigger_policy = "mention_or_thread";
      last_ready_at = None;
      server_directory = None;
    }
  in
  (* Enabled with neither shared token stays "공유 앱 미설정" even when the
     connector carries an unrelated error (stray file, DM file, or binding). *)
  let unused_text =
    render_slack ~error:(Some "stray file ghost.toml") ~gateway:base_gateway
  in
  Alcotest.(check bool) "unused shared app stays not-set-up despite connector error" true
    (contains_sub ~needle:"게이트웨이 끊김 · 공유 앱 미설정" ~haystack:unused_text);
  Alcotest.(check bool) "unused shared app does not report missing bot token" false
    (contains_sub ~needle:"봇 토큰 없음" ~haystack:unused_text);
  Alcotest.(check bool) "unused shared app does not report generic connector error" false
    (contains_sub ~needle:"커넥터 오류" ~haystack:unused_text);
  (* Operator-disabled connector shows grey "꺼짐 · 커넥터 꺼짐". *)
  let disabled_text =
    render_slack
      ~error:(Some "Slack connector disabled by [slack] enabled=false")
      ~gateway:{ base_gateway with config_state = Wire_runtime.Config_disabled }
  in
  Alcotest.(check bool) "disabled connector shows off and connector disabled" true
    (contains_sub ~needle:"게이트웨이 꺼짐 · 커넥터 꺼짐" ~haystack:disabled_text);
  Alcotest.(check bool) "disabled connector does not show unused shared app" false
    (contains_sub ~needle:"공유 앱 미설정" ~haystack:disabled_text);
  (* Invalid configuration / trigger-policy rejection shows "설정 오류" + reason. *)
  let invalid_text =
    render_slack
      ~error:(Some "invalid Slack trigger policy")
      ~gateway:
        {
          base_gateway with
          config_state =
            Wire_runtime.Config_invalid "invalid Slack trigger policy";
        }
  in
  Alcotest.(check bool) "invalid config shows config error and reason" true
    (contains_sub ~needle:"게이트웨이 설정 오류 · invalid Slack trigger policy"
       ~haystack:invalid_text);
  Alcotest.(check bool) "invalid config does not show off" false
    (contains_sub ~needle:"게이트웨이 꺼짐" ~haystack:invalid_text);
  Alcotest.(check bool) "invalid config does not show missing bot token" false
    (contains_sub ~needle:"봇 토큰 없음" ~haystack:invalid_text);
  (* Enabled with only bot token still names the missing app token. *)
  let missing_app_text =
    render_slack ~error:None
      ~gateway:{ base_gateway with bot_token_present = true; app_token_present = Some false }
  in
  Alcotest.(check bool) "bot-only shared config names missing app token" true
    (contains_sub ~needle:"앱 토큰 없음" ~haystack:missing_app_text)

let () =
  Alcotest.run "masc_tui_screens_domain"
    [
      ( "knowledge"
      , [
          Alcotest.test_case "4 sub-tabs + 4 dives at 140x40 & 90x28 (KO/EN)"
            `Quick test_knowledge_all_tabs_and_dives;
          Alcotest.test_case "Layer 3: Repos PRs/git drift invariants, undisplayed-pull diff scroll & Board multi-line comment"
            `Quick test_layer3_repos_prs_git_drift_and_board_multiline_visibility;
          Alcotest.test_case
            "Wiki card scroll and > match the drawn card (zoomed, rail, summary)"
            `Quick test_wiki_card_scroll_matches_the_drawn_card;
        ] );
      ( "runtime"
      , [
          Alcotest.test_case
            "7 sub-tabs, full-width charts & SSOT isolation"
            `Quick test_runtime_all_tabs_and_invariants;
          Alcotest.test_case "Fusion detail keeps literal tool output and scrubs secrets"
            `Quick test_fusion_tool_output_preview;
          Alcotest.test_case
            "Quotas grouped paused runtimes keep grid invariants"
            `Quick test_runtime_quotas_grouped_paused_runtimes_parity;
          Alcotest.test_case
            "PR 2: File Peek rail/focus parity & #54848 P3 UTF-8 disambiguator"
            `Quick test_pr2_rail_focus_and_runtime_p3_invariants;
          Alcotest.test_case
            "Runtime Connectors Slack config_state distinguishes off, invalid, and unused shared app"
            `Quick test_runtime_connectors_slack_config_state_verdicts;
        ] );
      ( "infra"
      , [
          Alcotest.test_case
            "3 sub-tabs + 3 dives (structured & [J] Json_tree) at 140x40 & 90x28"
            `Quick test_infra_all_tabs_and_dives;
        ] );
      ( "observed_states"
      , [
          Alcotest.test_case "empty/loading/failed Observed resilience" `Quick
            test_empty_loading_and_failed_observed_states;
        ] );
      ( "verifier_regressions"
      , [
          Alcotest.test_case
            "P1-1..P1-7 & P2-1..P2-3 data integrity, redaction, filter/slug sync, scrolling"
            `Quick test_p1_p2_verifier_regressions;
        ] );
      ( "v25_renewal"
      , [
          Alcotest.test_case
            "Runtime Efficiency full-width Braille charts, peak>=current & tool_series fallback"
            `Quick test_v25_runtime_efficiency_real_charts;
          Alcotest.test_case
            "Runtime Quotas collapsed & expanded unreported accounts keep grid invariants"
            `Quick test_v25_runtime_quotas_collapsed_and_expanded_unreported;
          Alcotest.test_case
            "Infra Sandboxes 8-col render keeps grid invariants"
            `Quick test_v25_infra_sandboxes_8col_mapping_and_inspector;
          Alcotest.test_case
            "Knowledge Memory Stacked_bar, Violet/Amber ▎ conflict rails & Wiki wide grid invariants"
            `Quick test_v25_knowledge_stacked_bar_and_conflict_rails;
        ] );
      ( "p0_p1_data_truth"
      , [
          Alcotest.test_case
            "P1-7 Fleet_store.fleet_health_counts SSOT & offline vs failing separation"
            `Quick test_p1_7_fleet_health_counts_ssot;
          Alcotest.test_case
            "P1-5 Infra 404 fallback Shim_undeclared guests, 0 running & grid invariants"
            `Quick test_p1_5_infra_sandboxes_404_fallback_honesty;
          Alcotest.test_case
            "P0-1/P0-2 Spend 24h provenance, MTD & completed-month windows, grid invariants"
            `Quick test_p0_1_p0_2_runtime_spend_provenance_mtd_and_dual_usd;
          Alcotest.test_case
            "P1-9/P1-10 Quotas, Failover Lanes and Exhausted+429 keep grid invariants"
            `Quick test_p1_9_p1_10_quotas_max_window_buckets_and_human_cooldowns;
          Alcotest.test_case "a held-back account's detail names its end"
            `Quick test_standing_detail_names_the_end_and_who_set_it;
          Alcotest.test_case
            "Feature Wave 1: Artifacts HTML body preview, Addons & Browser, Infra events invariants"
            `Quick test_feature_wave1_domain_renders;
          Alcotest.test_case
            "Feature Wave 2: Tools 3-subview + Tool_dive, Rich HTML Artifacts & Threaded Board"
            `Quick test_wave2_tools_artifacts_board_renders;
          Alcotest.test_case "Screen_file_peek.classify_peek pure mode dispatch"
            `Quick test_screen_file_peek_classify_modes;
        ] );
    ]
