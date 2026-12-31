open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_nav_fix4_knowledge_board_chains_and_wiki_clusters () =
  let line root_id position length = { Wire_board.root_id; position; length } in
  let mk_post ?line id title ts : Wire_board.board_post =
    {
      id;
      node_id = "node-" ^ id;
      title;
      body = "body " ^ id;
      author = "alpha-1";
      hearth = Some "ops";
      post_kind = Some Wire_board.Human_post;
      visibility = Some Wire_board.Vis_public;
      created_at_unix = ts;
      updated_at_unix = None;
      score = 1;
      comment_count = 0;
      author_karma = Observed.known ~observed_at:t0 10;
      line;
      extras = None;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let posts =
    [
      mk_post ~line:(line "root-a" 3 3) "a-1" "Chain A lead" 300.0;
      mk_post ~line:(line "root-a" 2 3) "a-2" "Chain A child 1" 290.0;
      mk_post ~line:(line "root-a" 1 3) "a-3" "Chain A child 2" 280.0;
      mk_post "b-1" "Singleton B" 250.0;
      mk_post ~line:(line "root-c" 2 2) "c-1" "Chain C lead" 200.0;
      mk_post ~line:(line "root-c" 1 2) "c-2" "Chain C child" 190.0;
    ]
  in
  let feed : Wire_board.board_feed =
    { posts; has_more = false; unreadable_sources = [] }
  in
  let k0 = Knowledge_board_store.apply_board ~observed_at:t0 feed Knowledge_state.empty in
  let post_ids ks = List.map (fun (p : Wire_board.board_post) -> p.id) ks in
  Alcotest.(check (list string))
    "collapsed board_display_posts shows leads + singletons only"
    [ "a-1"; "b-1"; "c-1" ]
    (post_ids (Knowledge_board_store.board_display_posts k0));
  let filtered query =
    post_ids (Knowledge_board_store.filtered_posts (Knowledge_store.set_filter query k0))
  in
  Alcotest.(check (list string))
    "a filter keeps the posts that hold every word, in any order"
    [ "a-1"; "c-1" ] (filtered "lead chain");
  Alcotest.(check (list string))
    "the words may stand in different fields, and one may be half typed"
    [ "b-1" ] (filtered "alpha-1 singl");
  let k1 = Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1 k0 in
  Alcotest.(check (option string))
    "Down on collapsed board steps a-1 -> b-1" (Some "b-1")
    (Option.map (fun (p : Wire_board.board_post) -> p.id)
       (Knowledge_board_store.selected_post k1));
  let space_chain_root k =
    match Knowledge_board_store.board_space_effect k with
    | Knowledge_board_store.Board_space_toggle_chain root_id -> Some root_id
    | Knowledge_board_store.Board_space_toggle_signal_only -> None
  in
  Alcotest.(check (option string))
    "Space on a chained post folds its chain" (Some "root-a")
    (space_chain_root k0);
  Alcotest.(check (option string))
    "Space on a singleton post flips the signal-only filter" None
    (space_chain_root k1);
  (* Expand root-a while b-1 is selected -> preserves b-1 and re-syncs index to 3 *)
  let k_exp = Knowledge_board_store.toggle_succession_chain ~root_id:"root-a" k1 in
  Alcotest.(check (list string))
    "expanded root-a exposes chain members inline"
    [ "a-1"; "a-2"; "a-3"; "b-1"; "c-1" ]
    (post_ids (Knowledge_board_store.board_display_posts k_exp));
  Alcotest.(check (option string))
    "expanding chain preserves selected post b-1" (Some "b-1")
    (Option.map (fun (p : Wire_board.board_post) -> p.id)
       (Knowledge_board_store.selected_post k_exp));
  Alcotest.(check int) "selected_index synced to 3 after expand" 3
    k_exp.selected_index;
  (* Move up into a-2, then collapse root-a -> snaps cleanly to a-1 (index 0) *)
  let k_a2 = Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:(-2) k_exp in
  Alcotest.(check (option string))
    "Up twice lands on a-2" (Some "a-2")
    (Option.map (fun (p : Wire_board.board_post) -> p.id)
       (Knowledge_board_store.selected_post k_a2));
  let k_col = Knowledge_board_store.toggle_succession_chain ~root_id:"root-a" k_a2 in
  Alcotest.(check (option string))
    "collapsing active chain snaps selection to lead a-1" (Some "a-1")
    (Option.map (fun (p : Wire_board.board_post) -> p.id)
       (Knowledge_board_store.selected_post k_col));
  Alcotest.(check int) "selected_index synced to 0 after collapse" 0
    k_col.selected_index;
  let k_next = Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1 k_col in
  Alcotest.(check (option string))
    "Down after collapse advances cleanly to b-1" (Some "b-1")
    (Option.map (fun (p : Wire_board.board_post) -> p.id)
       (Knowledge_board_store.selected_post k_next));
  (* A newer post closes b-1 and comes first, with b-1 folded behind it. *)
  let b1_closed : Wire_board.board_feed =
    {
      feed with
      posts =
        mk_post ~line:(line "b-1" 2 2) "b-2" "B goes on" 310.0
        :: mk_post ~line:(line "b-1" 1 2) "b-1" "Singleton B" 250.0
        :: List.filter
             (fun (p : Wire_board.board_post) -> not (String.equal p.id "b-1"))
             posts;
    }
  in
  Alcotest.(check (option string))
    "the highlight stays on the line of the post it was on" (Some "b-2")
    (Option.map (fun (p : Wire_board.board_post) -> p.id)
       (Knowledge_board_store.selected_post
          (Knowledge_board_store.apply_board ~observed_at:t0 b1_closed k1)));
  (* Wiki topic clustering (language-neutral string option topic key) *)
  let mk_wiki slug tags : Wire_wiki.wiki_page_summary =
    {
      slug;
      file = slug ^ ".md";
      title = "Title " ^ slug;
      summary = "Summary " ^ slug;
      source = Wire_wiki.Source_research;
      author = "alpha-1";
      created = "2026-11-01";
      updated = "2026-11-22";
      revision = 1;
      tags;
      backlink_count = 0;
      outgoing_link_count = 0;
      sources_count = 1;
      hearsay_count = 0;
      sha256 = "sha-" ^ slug;
    }
  in
  let empty_lint : Wire_wiki.wiki_index_lint =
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
    }
  in
  let wiki_pages =
    [
      mk_wiki "page-untagged" [];
      mk_wiki "page-ops-1" [ "ops" ];
      mk_wiki "page-arch-1" [ "arch" ];
      mk_wiki "page-ops-2" [ "ops" ];
    ]
  in
  let idx : Wire_wiki.wiki_index =
    {
      pages_total = 4;
      pages = wiki_pages;
      lint = empty_lint;
    }
  in
  let clusters = Knowledge_documents_store.cluster_wiki_pages wiki_pages in
  Alcotest.(check (list (option string)))
    "cluster_wiki_pages uses language-neutral string option keys (None for untagged)"
    [ None; Some "ops"; Some "arch" ]
    (List.map fst clusters);
  let kw0 =
    Knowledge_state.empty
    |> Knowledge_store.set_tab Nav.Knowledge_wiki
    |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0 idx
  in
  let disp_slugs =
    Knowledge_documents_store.wiki_display_pages kw0
    |> List.map (fun (p : Wire_wiki.wiki_page_summary) -> p.slug)
  in
  Alcotest.(check (list string))
    "wiki_display_pages matches flattened cluster order"
    [ "page-untagged"; "page-ops-1"; "page-ops-2"; "page-arch-1" ]
    disp_slugs;
  let kw1 = Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:3 kw0 in
  Alcotest.(check (option string))
    "selected_wiki_page after 3 Down steps is page-arch-1" (Some "page-arch-1")
    (Option.map (fun (p : Wire_wiki.wiki_page_summary) -> p.slug)
       (Knowledge_documents_store.selected_wiki_page kw1));
  (* Re-applying wiki index with reordered pages preserves slug page-arch-1 *)
  let kw_re =
    Knowledge_documents_store.apply_wiki_index ~observed_at:t1
      { idx with pages = List.rev wiki_pages }
      kw1
  in
  Alcotest.(check (option string))
    "apply_wiki_index preserves selected slug across refresh" (Some "page-arch-1")
    (Option.map (fun (p : Wire_wiki.wiki_page_summary) -> p.slug)
       (Knowledge_documents_store.selected_wiki_page kw_re))

(* An artifact embed with no label is named by the artifact's title, which
   only the artifact list carries. A page with one asks for that list when it
   lands, unless the list is held fresh. An embed with its own label, or of a
   missing artifact, does not need the list; one the store could not check
   does. *)
let test_wiki_artifact_embed_reads_the_artifact_list () =
  let artifact_id = "artifact-0123456789abcdef0123456789abcdef" in
  let summary : Wire_wiki.wiki_page_summary =
    {
      slug = "guide";
      file = "guide.md";
      title = "Guide";
      summary = "Summary";
      source = Wire_wiki.Source_observation;
      author = "alpha";
      created = "2026-11-20";
      updated = "2026-11-22";
      revision = 3;
      tags = [];
      backlink_count = 0;
      outgoing_link_count = 0;
      sources_count = 1;
      hearsay_count = 0;
      sha256 = "sha-w3";
    }
  in
  let index : Wire_wiki.wiki_index =
    {
      pages_total = 1;
      pages = [ summary ];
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
  let artifact_embed ?(exists = Some true) label : Wire_wiki.wiki_embed =
    {
      target = Wire_wiki.Embed_artifact { id = artifact_id; exists };
      label;
      syntax = Wire_wiki.Embed_obsidian;
      raw = "![[artifact:" ^ artifact_id ^ "]]";
    }
  in
  let detail embeds : Wire_wiki.wiki_page_detail =
    {
      page = "guide";
      slug = "guide";
      file = "guide.md";
      frontmatter =
        {
          title = "Guide";
          summary = "Summary";
          source = Wire_wiki.Source_observation;
          author = "alpha";
          created = "2026-11-20";
          updated = "2026-11-22";
          revision = 3;
          tags = [];
        };
      sha256 = "sha-w3";
      body_markdown = "# Guide\n\n![[artifact:" ^ artifact_id ^ "]]";
      outgoing_links = [];
      embeds;
      backlinks = [];
      lint_findings = [];
    }
  in
  let entry : Wire_artifacts.artifact_entry =
    {
      id = artifact_id;
      revision = 1;
      title = "System Benchmark";
      summary = "HTML report";
      author = "haneul";
      created_at_unix = 1795000000.0;
      body = { sha256 = String.make 64 'd'; bytes = 512; mime = "text/html" };
    }
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let on_wiki_tab =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; inspector = None };
      knowledge =
        m0.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_wiki
        |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0 index;
    }
  in
  let page_lands ?(slug = "guide") (m : Model.t) page =
    Update.step ~now:t1 m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply = Msg.Reply_wiki_page { page = slug; result = Ok (Some page) };
         })
  in
  let asks_for_a_page cmds =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_wiki_page _; _ } -> true
        | _ -> false)
      cmds
  in
  let asks_for_artifacts cmds =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_artifacts _; _ } -> true
        | _ -> false)
      cmds
  in
  let with_artifact = detail [ artifact_embed None ] in
  let landed, cmds = page_lands on_wiki_tab with_artifact in
  Alcotest.(check bool) "a page that embeds an artifact asks for the artifact list"
    true (asks_for_artifacts cmds);
  let member : Rbac.auth_session =
    Rbac.Signed_in
      {
        principal = { kind = Rbac.Human; id = "usr-wiki-reader" };
        role = Rbac.Worker;
        binding = { kind = Rbac.Pat; id = "pat-wiki" };
        auth_methods = Rbac.default_auth_methods;
      }
  in
  let member_landed, member_cmds =
    page_lands { on_wiki_tab with auth_session = member } with_artifact
  in
  let generation =
    match
      List.filter_map
        (function
          | Cmd.Http_get { req = Cmd.Get_artifacts { generation }; _ } ->
              Some generation
          | _ -> None)
        member_cmds
    with
    | [ generation ] -> generation
    | _ -> Alcotest.fail "the selected Wiki page must request the member catalog once"
  in
  let member_listed, _ =
    Update.step ~now:t1 member_landed
      (Msg.Http_reply
         {
           epoch = member_landed.epoch;
           reply = Msg.Reply_artifacts { generation; result = Ok [ entry ] };
         })
  in
  Alcotest.(check (option (list (pair string string))))
    "the Wiki lookup stores the member catalog entry"
    (Some [ (entry.id, entry.title) ])
    (Observed.to_option member_listed.knowledge.artifacts
     |> Option.map
          (List.map (fun (item : Wire_artifacts.artifact_entry) -> (item.id, item.title))));
  let _, cmds_other = page_lands ~slug:"other" on_wiki_tab with_artifact in
  Alcotest.(check bool)
    "another page landing asks for neither the selected page nor the list" false
    (asks_for_a_page cmds_other || asks_for_artifacts cmds_other);
  let _, cmds_labelled = page_lands on_wiki_tab (detail [ artifact_embed (Some "bench") ]) in
  Alcotest.(check bool) "an artifact embed with its own label does not" false
    (asks_for_artifacts cmds_labelled);
  let _, cmds_missing =
    page_lands on_wiki_tab (detail [ artifact_embed ~exists:(Some false) None ])
  in
  Alcotest.(check bool) "an embed of a missing artifact does not" false
    (asks_for_artifacts cmds_missing);
  let unchecked = detail [ artifact_embed ~exists:None None ] in
  let _, cmds_unchecked = page_lands on_wiki_tab unchecked in
  Alcotest.(check bool) "an embed the store could not check still does" true
    (asks_for_artifacts cmds_unchecked);
  let _, cmds_plain = page_lands on_wiki_tab (detail []) in
  Alcotest.(check bool) "a page without an artifact embed does not" false
    (asks_for_artifacts cmds_plain);
  let listed =
    {
      on_wiki_tab with
      knowledge =
        Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ entry ] on_wiki_tab.knowledge;
    }
  in
  let _, cmds_listed = page_lands listed with_artifact in
  Alcotest.(check bool) "a list held fresh is not asked for again" false
    (asks_for_artifacts cmds_listed);
  let note (k : Knowledge_state.t) page =
    match Knowledge_documents_store.wiki_markdown_embeds ~lang:Say.Lang_en k page with
    | [ { Masc_tui_ui.Markdown.shown = Masc_tui_ui.Markdown.Embed_note note; _ } ] -> note
    | _ -> Alcotest.fail "expected one artifact note"
  in
  let mentions text part =
    let n = String.length part and m = String.length text in
    let rec at i = i + n <= m && (String.equal (String.sub text i n) part || at (i + 1)) in
    at 0
  in
  Alcotest.(check bool) "before the list is read the embed is named by its id" true
    (mentions (note landed.knowledge with_artifact) artifact_id);
  let named = note listed.knowledge with_artifact in
  Alcotest.(check bool) "with the list the embed is named by its title" true
    (mentions named "System Benchmark" && not (mentions named artifact_id));
  Alcotest.(check bool) "an embed the store could not check is named by its title too"
    true
    (mentions (note listed.knowledge unchecked) "System Benchmark");
  Alcotest.(check bool) "a label the page writes still wins" true
    (mentions (note listed.knowledge (detail [ artifact_embed (Some "bench") ])) "bench")

(* On a first visit to the Wiki tab the fetch list is built before the index
   lands, so it names no page. The index reply asks for the page it selects. *)
let test_wiki_index_reply_requests_selected_page () =
  let summary : Wire_wiki.wiki_page_summary =
    {
      slug = "guide";
      file = "guide.md";
      title = "Guide";
      summary = "Summary";
      source = Wire_wiki.Source_observation;
      author = "alpha";
      created = "2026-11-20";
      updated = "2026-11-22";
      revision = 3;
      tags = [ "ops" ];
      backlink_count = 0;
      outgoing_link_count = 0;
      sources_count = 1;
      hearsay_count = 0;
      sha256 = "sha-w3";
    }
  in
  let lint : Wire_wiki.wiki_index_lint =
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
    }
  in
  let index : Wire_wiki.wiki_index =
    {
      pages_total = 1;
      pages = [ summary ];
      lint;
    }
  in
  let detail : Wire_wiki.wiki_page_detail =
    {
      page = "guide";
      slug = "guide";
      file = "guide.md";
      frontmatter =
        {
          title = "Guide";
          summary = "Summary";
          source = Wire_wiki.Source_observation;
          author = "alpha";
          created = "2026-11-20";
          updated = "2026-11-22";
          revision = 3;
          tags = [ "ops" ];
        };
      sha256 = "sha-w3";
      body_markdown = "# Guide\nBody text";
      outgoing_links = [];
      embeds = [];
      backlinks = [];
      lint_findings = [];
    }
  in
  let wiki_page_gets cmds =
    List.filter_map
      (function
        | Cmd.Http_get { req = Cmd.Get_wiki_page { page }; _ } -> Some page
        | _ -> None)
      cmds
  in
  let index_reply (m : Model.t) =
    snd
      (Update.step ~now:t1 m
         (Msg.Http_reply
            { epoch = m.epoch; reply = Msg.Reply_wiki_index (Ok index) }))
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let on_wiki_tab =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; inspector = None };
      knowledge =
        Knowledge_store.set_tab Nav.Knowledge_wiki m0.knowledge;
    }
  in
  Alcotest.(check (list string))
    "the index reply asks for the page it selects" [ "guide" ]
    (wiki_page_gets (index_reply on_wiki_tab));
  let asked, _ =
    Update.step ~now:t1 on_wiki_tab
      (Msg.Http_reply
         { epoch = on_wiki_tab.epoch; reply = Msg.Reply_wiki_index (Ok index) })
  in
  Alcotest.(check bool) "the asked page reads as loading until it lands" true
    (Observed.is_loading
       (Knowledge_documents_store.wiki_page_for ~slug:"guide" asked.knowledge));
  let answered, _ =
    Update.step ~now:t1 asked
      (Msg.Http_reply
         {
           epoch = asked.epoch;
           reply = Msg.Reply_wiki_page { page = "guide"; result = Ok (Some detail) };
         })
  in
  Alcotest.(check bool) "the answer takes the loading slot's place" true
    (Observed.is_value
       (Knowledge_documents_store.wiki_page_for ~slug:"guide" answered.knowledge));
  let missing, cmds_missing =
    Update.step ~now:t1 asked
      (Msg.Http_reply
         {
           epoch = asked.epoch;
           reply = Msg.Reply_wiki_page { page = "guide"; result = Ok None };
         })
  in
  Alcotest.(check bool) "a page the server does not have is absent" true
    (Knowledge_documents_store.wiki_page_for ~slug:"guide" missing.knowledge
     = Observed.absent);
  Alcotest.(check (list string)) "and the answer does not ask for it again" []
    (wiki_page_gets cmds_missing);
  let refused, _ =
    Update.step ~now:t1 asked
      (Msg.Http_reply
         {
           epoch = asked.epoch;
           reply =
             Msg.Reply_wiki_page
               {
                 page = "guide";
                 result =
                   Error (Msg.Http_error { status = 503; body = ""; api_error = None });
               };
         })
  in
  Alcotest.(check bool) "a failed read leaves the loading slot failed" true
    (Observed.is_failed
       (Knowledge_documents_store.wiki_page_for ~slug:"guide" refused.knowledge));
  let page_loaded =
    {
      on_wiki_tab with
      knowledge =
        Knowledge_documents_store.set_wiki_page ~slug:detail.slug
          (Observed.known ~observed_at:t0 detail)
          on_wiki_tab.knowledge;
    }
  in
  Alcotest.(check (list string))
    "a page already held fresh is not asked for again" []
    (wiki_page_gets (index_reply page_loaded));
  let on_artifacts =
    {
      on_wiki_tab with
      knowledge =
        Knowledge_store.set_tab Nav.Knowledge_artifacts on_wiki_tab.knowledge;
    }
  in
  Alcotest.(check (list string))
    "the Artifacts view shows no page body, so none is asked for" []
    (wiki_page_gets (index_reply on_artifacts));
  let zoomed_wiki =
    {
      on_wiki_tab with
      nav = { on_wiki_tab.nav with zoomed = true };
    }
  in
  Alcotest.(check (list string))
    "zoomed Wiki asks for its selected page on index reply" [ "guide" ]
    (wiki_page_gets (index_reply zoomed_wiki));
  let zoomed_with_index, _ =
    Update.step ~now:t1 zoomed_wiki
      (Msg.Http_reply
         { epoch = zoomed_wiki.epoch; reply = Msg.Reply_wiki_index (Ok index) })
  in
  Alcotest.(check (list string))
    "a refresh under zoomed Wiki asks for the selected page"
    [ "guide" ]
    (wiki_page_gets (View_fetches.fetches_for_current_view zoomed_with_index))

let test_media_viewer_follows_artifact_dive_target () =
  let art_list : Wire_artifacts.artifact_entry =
    {
      id = "artifact-list-001";
      revision = 1;
      title = "List Selected";
      summary = "";
      author = "alpha";
      created_at_unix = 1_795_254_000.0;
      body = { sha256 = "sha-list-001"; bytes = 64; mime = "text/markdown" };
    }
  in
  let art_dive : Wire_artifacts.artifact_entry =
    {
      id = "artifact-dive-002";
      revision = 2;
      title = "Dive Target";
      summary = "";
      author = "beta";
      created_at_unix = 1_795_254_100.0;
      body = { sha256 = "sha-dive-002"; bytes = 128; mime = "text/html" };
    }
  in
  let knowledge =
    Knowledge_state.empty
    |> Knowledge_store.set_tab Nav.Knowledge_artifacts
    |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art_list; art_dive ]
    |> Knowledge_documents_store.select_artifact_by_id ~id_or_sha:art_dive.id
  in
  let m0 =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    {
      base with
      knowledge;
      nav =
        {
          base.nav with
          workspace = Nav.Knowledge;
          zoomed = true;
          overlay = Some (Nav.System_gate Nav.Media_viewer);
        };
    }
  in
  Alcotest.(check (option string))
    "focused_artifact resolves selected Knowledge_artifacts entry"
    (Some art_dive.id)
    (Option.map (fun (a : Wire_artifacts.artifact_entry) -> a.id)
       (Pane_focus.focused_artifact m0));
  let step_char ch m =
    Update.step ~now:t1 m
      (Msg.Key_event
         { key = Keymap.Input.Char ch; mods = Keymap.Input.no_mods })
  in
  let _, cmds_h = step_char "H" m0 in
  Alcotest.(check bool) "Media_viewer [H] copies focused artifact SHA-256" true
    (List.exists
       (function
         | Cmd.Copy_clipboard s -> String.equal s art_dive.body.sha256
         | _ -> false)
       cmds_h);
  let _, cmds_e = step_char "e" m0 in
  Alcotest.(check bool) "Media_viewer [e] exports focused artifact" true
    (List.exists
       (function
         | Cmd.Export_artifact { id; open_after = false; _ } ->
             String.equal id art_dive.id
         | _ -> false)
       cmds_e);
  let _, cmds_o = step_char "o" m0 in
  Alcotest.(check bool) "Media_viewer [o] opens focused artifact" true
    (List.exists
       (function
         | Cmd.Export_artifact { id; open_after = true; _ } ->
             String.equal id art_dive.id
         | _ -> false)
       cmds_o);
  let _, cmds_y = step_char "y" m0 in
  Alcotest.(check bool) "Media_viewer [y] fetches/copies focused artifact" true
    (List.exists
       (function
         | Cmd.Fetch_artifact_and_copy { id; _ } -> String.equal id art_dive.id
         | _ -> false)
       cmds_y);
  let ws_id : Wire_common.workspace_identity =
    {
      instance_id = Some "inst-media-test";
      base_path = "/tmp/test-ws";
      masc_root = "/tmp/test-ws/.masc";
      workspace_sha256 = None;
    }
  in
  let dive_detail : Wire_artifacts.published_artifact_detail =
    {
      artifact = art_dive;
      content = "<h1>Dive</h1>";
      revisions = [];
      sharing = Some { access = Wire_artifacts.Private; version = 1 };
    }
  in
  let m_with_ws =
    {
      m0 with
      knowledge =
        Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 dive_detail
          m0.knowledge;
      server_identity = { m0.server_identity with workspace = Some ws_id };
    }
  in
  let m_v, _ = step_char "v" m_with_ws in
  Alcotest.(check bool) "Media_viewer [v] toggles artifact_view_mode" true
    (m_v.knowledge.artifact_view_mode = `Raw_source);
  let _, cmds_hash =
    Update_actions.execute_action ~now:t1 m_with_ws Keymap.Copy_hash
  in
  Alcotest.(check bool) "Copy_hash under Media_viewer copies SHA-256" true
    (List.exists
       (function
         | Cmd.Copy_clipboard s -> String.equal s art_dive.body.sha256
         | _ -> false)
       cmds_hash);
  let copies m =
    let _, cmds = step_char "Y" m in
    List.filter_map
      (function Cmd.Copy_clipboard text -> Some text | _ -> None)
      cmds
  in
  let check_copies = Alcotest.(check (list string)) in
  let reader_url id = "https://reports.example.test:9443/shared/artifacts/" ^ id in
  let shared_at id =
    match External_url.of_string (reader_url id) with
    | Some url -> Wire_artifacts.Shared_at url
    | None -> Alcotest.fail "invalid reader address fixture"
  in
  check_copies "private document keeps clipboard unchanged" [] (copies m_with_ws);
  let enabling, cmds_share = step_char "P" m_with_ws in
  Alcotest.(check bool) "Toggle_artifact_share under Media_viewer targets artifact"
    true
    (List.exists
       (function
         | Cmd.Http_post
             { req = Cmd.Post_artifact_share { id; expected_version = 1; _ }; _ } ->
             String.equal id art_dive.id
         | _ -> false)
       cmds_share);
  let receive (m : Model.t) reply =
    fst (Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let share_response m result =
    receive m (Msg.Reply_artifact_share { id = art_dive.id; result })
  in
  let applied current =
    Ok { Wire_artifacts.id = art_dive.id; current; outcome = `Applied }
  in
  let enabled : Wire_artifacts.artifact_sharing =
    { access = shared_at art_dive.id; version = 2 }
  in
  let on = share_response enabling (applied enabled) in
  check_copies "[Y] copies the server's reader link" [ reader_url art_dive.id ]
    (copies on);
  let no_address =
    share_response enabling
      (applied { enabled with access = Wire_artifacts.Shared_without_address })
  in
  check_copies "no address means no guessed link" [] (copies no_address);
  let disabling, revoke_commands = step_char "P" on in
  Alcotest.(check bool) "revoke compares the observed share version" true
    (List.exists
       (function
         | Cmd.Http_post
             { req = Cmd.Post_artifact_share { id; shared = false; expected_version = 2; _ }; _ } ->
             String.equal id art_dive.id
         | _ -> false)
       revoke_commands);
  check_copies "pending revoke invalidates the link" [] (copies disabling);
  let uncertain =
    share_response disabling (Error (Msg.Decode_error "reply truncated"))
  in
  check_copies "unknown write outcome requires another read" [] (copies uncertain);
  let _, recheck = step_char "Y" uncertain in
  Alcotest.(check bool) "read the same publication again" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_artifact_detail { id; _ }; _ } ->
             String.equal id art_dive.id
         | _ -> false)
       recheck);
  let off =
    share_response disabling (applied { access = Wire_artifacts.Private; version = 3 })
  in
  check_copies "revocation clears the address" [] (copies off);
  check_copies "a late enable cannot restore a revoked link" []
    (copies (share_response off (applied enabled)));
  let late_detail = { dive_detail with sharing = Some enabled } in
  let read_at requested_at (m : Model.t) =
    let reply =
      Msg.Reply_artifact_detail { id = art_dive.id; requested_at; result = Ok late_detail }
    in
    fst (Update.step ~now:t2 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  check_copies "a read during revocation cannot supply a link" []
    (copies (read_at t2 disabling));
  check_copies "a pre-write read cannot settle a lost reply" []
    (copies (read_at t0 uncertain));
  check_copies "a fresh read can confirm a failed revoke" [ reader_url art_dive.id ]
    (copies (read_at t2 uncertain));
  check_copies "a late read cannot restore a revoked link" [] (copies (read_at t0 off));
  check_copies "a lower version cannot restore a revoked link" [] (copies (read_at t2 off));
  let same_body_entry = { art_list with body = art_dive.body } in
  let other_publication =
    {
      dive_detail with
      artifact = same_body_entry;
      sharing = Some { access = shared_at same_body_entry.id; version = 7 };
    }
  in
  let select id (m : Model.t) =
    { m with knowledge = Knowledge_documents_store.select_artifact_by_id ~id_or_sha:id m.knowledge }
  in
  let load_other (m : Model.t) =
    receive m
      (Msg.Reply_artifact_detail
         { id = art_list.id; requested_at = t0; result = Ok other_publication })
  in
  let elsewhere = select art_list.id enabling in
  let switched = load_other elsewhere in
  let after_publication = share_response switched (applied enabled) in
  Alcotest.(check bool) "the original publication still reports the change" true
    (match after_publication.toast with
     | Some { level = Model.Toast_success; _ } -> true
     | Some _ | None -> false);
  check_copies "the new document keeps its own link" [ reader_url art_list.id ]
    (copies after_publication);
  check_copies "the new selection cannot use the previous document's receipt" []
    (copies (share_response elsewhere (applied enabled)));
  let back = select art_list.id off |> load_other |> select art_dive.id in
  check_copies "switching away and back cannot revive an earlier link" []
    (copies (read_at t0 back));
  let m_wrong_detail =
    {
      m_with_ws with
      knowledge =
        m_with_ws.knowledge
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t1 [ same_body_entry; art_dive ]
        |> Knowledge_documents_store.select_artifact_by_id ~id_or_sha:art_dive.id
        |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t1 other_publication;
    }
  in
  check_copies "a matching digest cannot lend its link" [] (copies m_wrong_detail);
  let _, cmds_wrong_detail =
    Update_actions.execute_action ~now:t1 m_wrong_detail Keymap.Toggle_artifact_share
  in
  Alcotest.(check bool) "sharing requests the selected publication's detail" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_artifact_detail { id; revision = None }; _ } ->
             String.equal id art_dive.id
         | _ -> false)
       cmds_wrong_detail);
  Alcotest.(check bool) "an equal digest cannot share a different publication" false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_artifact_share _; _ } -> true
         | _ -> false)
       cmds_wrong_detail);
  let withheld_detail = { dive_detail with sharing = None } in
  let m_withheld =
    {
      m_with_ws with
      knowledge =
        Knowledge_documents_store.apply_artifact_detail ~observed_at:t1 withheld_detail
          m_with_ws.knowledge;
    }
  in
  check_copies "an unavailable share cannot supply a link" [] (copies m_withheld);
  let _, cmds_withheld =
    Update_actions.execute_action ~now:t1 m_withheld Keymap.Toggle_artifact_share
  in
  Alcotest.(check bool) "a withheld share version cannot authorize an update" false
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_artifact_share _; _ } -> true
         | _ -> false)
       cmds_withheld);
  (* Historical revision detail takes precedence over latest list metadata for [H] and [e]. *)
  let art_hist : Wire_artifacts.artifact_entry =
    {
      art_dive with
      revision = 1;
      title = "Historical Title";
      body = { art_dive.body with sha256 = "rev1-sha256-historical" };
    }
  in
  let row revision : Wire_artifacts.artifact_revision_summary =
    { revision; title = "Dive"; summary = ""; format = `Html; author = "alpha";
      created_at_unix = None; sha256 = "sha"; bytes = 0; mime_type = "text/html";
      preview = None; task_id = None; goal_id = None }
  in
  let hist_detail : Wire_artifacts.published_artifact_detail =
    { dive_detail with artifact = art_hist; content = "<h1>Rev1</h1>";
      revisions = [ row 2; row 1 ] }
  in
  let m_hist =
    {
      m_with_ws with
      knowledge =
        Knowledge_documents_store.apply_artifact_detail ~observed_at:t1 hist_detail
          m_with_ws.knowledge;
    }
  in
  let _, cmds_hist_hash =
    Update_actions.execute_action ~now:t1 m_hist Keymap.Copy_hash
  in
  Alcotest.(check bool) "Copy_hash uses historical revision sha256 from active detail"
    true
    (List.exists
       (function
         | Cmd.Copy_clipboard s -> String.equal s "rev1-sha256-historical"
         | _ -> false)
       cmds_hist_hash);
  let _, cmds_hist_export =
    Update_actions.execute_action ~now:t1 m_hist Keymap.Edit_or_export
  in
  Alcotest.(check bool) "Edit_or_export uses historical revision metadata from active detail"
    true
    (List.exists
       (function
         | Cmd.Export_artifact { revision = Some 1; filename_stem; _ } ->
             String.equal filename_stem "Historical Title"
         | _ -> false)
       cmds_hist_export);
  (* So do the keys of the media view, which shows that revision. *)
  Alcotest.(check bool) "Media_viewer [H] copies the hash of the revision it shows" true
    (List.exists
       (function
         | Cmd.Copy_clipboard s -> String.equal s "rev1-sha256-historical"
         | _ -> false)
       (snd (step_char "H" m_hist)));
  List.iter
    (fun ch ->
      Alcotest.(check bool)
        (Printf.sprintf "Media_viewer [%s] exports the revision it shows" ch)
        true
        (List.exists
           (function
             | Cmd.Export_artifact { revision = Some 1; filename_stem; _ } ->
                 String.equal filename_stem "Historical Title"
             | _ -> false)
           (snd (step_char ch m_hist))))
    [ "e"; "o" ];
  let confirm m = Update_actions.execute_action ~now:t1 m Keymap.Context_primary_action in
  let _, first = confirm m_hist in
  (match first with
   | [ Cmd.Http_get { req = Cmd.Get_artifact_checks; _ } ] -> ()
   | _ -> Alcotest.fail "before any listing, request only the check records");
  let mark (a : Wire_artifacts.artifact_entry) change_id : Wire_artifacts.artifact_check =
    { id = a.id; revision = a.revision; body_sha256 = a.body.sha256; change_id;
      checked = true; changed_by = "alpha"; changed_at = "2026-12-26T00:00:00Z" }
  in
  let listed = mark art_dive "listed" and opened = mark art_hist "opened" in
  let with_checks checks =
    let knowledge =
      Knowledge_documents_store.apply_artifact_checks ~observed_at:t1
        { checks; unreadable = [ "missing.json", "unreadable" ] } m_hist.knowledge
    in
    { m_hist with knowledge }
  in
  let missing, blocked = confirm (with_checks [ listed ]) in
  Alcotest.(check bool) "the listed revision cannot stand in for an unreadable open revision"
    true (List.is_empty blocked && Incidents.count missing.incidents > Incidents.count m_hist.incidents);
  let _, changed = confirm (with_checks [ listed; opened ]) in
  (match changed with
   | [ Cmd.Http_post
         { req = Cmd.Post_artifact_check
             { id; revision; body_sha256; checked; expected_change_id; expected_workspace }; _ } ] ->
       Alcotest.(check (option (pair string string))) "the workspace the viewer opened"
         (Some (ws_id.base_path, ws_id.masc_root)) expected_workspace;
       Alcotest.(check string) "open publication" art_hist.id id;
       Alcotest.(check int) "open revision" art_hist.revision revision;
       Alcotest.(check string) "open body" art_hist.body.sha256 body_sha256;
       Alcotest.(check bool) "the open revision's mark is cleared" false checked;
       Alcotest.(check (option string)) "only the open mark may change"
         (Some opened.change_id) expected_change_id
   | _ -> Alcotest.fail "a readable open revision must send exactly one check");
  (* Filtered-empty list leaves focused_artifact = None and emits 0 cmds. *)
  let m_filtered_empty =
    {
      m_with_ws with
      knowledge =
        Knowledge_store.set_filter "unmatched-filter-xyz" m_with_ws.knowledge;
    }
  in
  Alcotest.(check bool) "filtered-empty list returns None from focused_artifact"
    true
    (Option.is_none (Pane_focus.focused_artifact m_filtered_empty));
  let m_v_empty, cmds_v_empty = step_char "v" m_filtered_empty in
  Alcotest.(check bool) "filtered-empty [v] does not toggle artifact_view_mode"
    true
    (m_v_empty.knowledge.artifact_view_mode = `Document);
  Alcotest.(check int) "filtered-empty [v] emits 0 cmds" 0
    (List.length cmds_v_empty);
  let _, cmds_y_empty = step_char "y" m_filtered_empty in
  Alcotest.(check int) "filtered-empty [y] emits 0 cmds" 0
    (List.length cmds_y_empty);
  let _, cmds_o_empty = step_char "o" m_filtered_empty in
  Alcotest.(check int) "filtered-empty [o] emits 0 cmds" 0
    (List.length cmds_o_empty);
  let _, cmds_share_empty =
    Update_actions.execute_action ~now:t1 m_filtered_empty
      Keymap.Toggle_artifact_share
  in
  Alcotest.(check int) "filtered-empty Toggle_artifact_share emits 0 cmds" 0
    (List.length cmds_share_empty);
  let _, cmds_hash_empty =
    Update_actions.execute_action ~now:t1 m_filtered_empty Keymap.Copy_hash
  in
  Alcotest.(check int) "filtered-empty Copy_hash emits 0 cmds" 0
    (List.length cmds_hash_empty);
  let _, cmds_url_empty =
    Update_actions.execute_action ~now:t1 m_filtered_empty
      Keymap.Copy_public_url
  in
  Alcotest.(check int) "filtered-empty Copy_public_url emits 0 cmds" 0
    (List.length cmds_url_empty)

let test_board_closes_during_reply () =
  let open_post = { (board_post "topic") with updated_at_unix = Some 101. } in
  let closed =
    { open_post with
      updated_at_unix = Some 102.;
      extras = Some {
        Wire_board.closed_by = Some open_post.author; closed_successor = None;
        author_version = None; closed_summary = None;
        audience_label = None; flair_label = None; reactions = None;
      } }
  in
  let parent : Wire_board.board_comment =
    { id = "parent"; parent_id = None; audience_label = None; author = "beta";
      author_karma = Observed.unreported;
      body = "Ready?"; score = 0; created_at_unix = 101.; attachments = [] }
  in
  let initial = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
  let on_board =
    { initial with
      nav = { initial.nav with workspace = Nav.Knowledge; sidebar_focused = false; pane_index = 1 };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_board initial.knowledge }
  in
  let feed at rows (m : Model.t) =
    let board = Observed.known ~observed_at:at
        { Wire_board.posts = rows; has_more = false; unreadable_sources = [] } in
    { m with knowledge = { m.knowledge with board } }
  in
  let thread at post (m : Model.t) =
    let knowledge = Knowledge_board_store.apply_thread ~observed_at:at (post, [parent]) m.knowledge in
    { m with knowledge }
  in
  let press m input = Update.step ~now:t2 m (Msg.Key_event input) in
  let type_key m value = fst (press m (char_key value)) in
  let send m = press m (key Keymap.Input.Enter) in
  let thread_reads = List.filter_map (function
    | Cmd.Http_get { req = Cmd.Get_board_thread { post_id }; _ } -> Some post_id
    | _ -> None)
  in
  let refused m input =
    let next, cmds = press m input in
    Alcotest.(check bool) "no form for a closed post" true (Option.is_none next.inline_modal);
    Alcotest.(check (list string)) "ask about the same post when opening"
      [closed.id] (thread_reads cmds);
    Alcotest.(check bool) "no write when opening" false
      (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
  in
  let read = on_board |> feed t0 [open_post] |> thread t1 open_post in
  let closed_feed = read |> feed t1 [closed] |> thread t2 open_post in
  List.iter (refused closed_feed) [char_key "c"; char_key "a"; char_key ~shift:true "R"];
  let same_time = { open_post with updated_at_unix = closed.updated_at_unix } in
  refused (read |> thread t1 same_time |> feed t2 [closed]) (char_key "c");
  let from_link, _ = Nav_jump.jump_to_knowledge_thread on_board closed.id in
  refused (from_link |> thread t1 closed) (char_key "c");
  let armed = type_key closed_feed "+" in
  let _, votes = press armed (char_key "+") in
  Alcotest.(check bool) "a closed post can still be voted on" true
    (List.exists (function
       | Cmd.Http_post { req = Cmd.Post_board_vote { post_id = "topic"; _ }; _ } -> true
       | _ -> false) votes);
  let replies = type_key read "v" in
  let closed_detail = read |> thread t1 closed |> feed t2 [open_post] in
  refused (type_key closed_detail "v") (char_key "c");
  let writing = List.fold_left type_key replies ["c"; "o"; "k"] in
  let moved = feed t2 [board_post "selected"; closed] writing in
  let _, moved_cmds = send moved in
  Alcotest.(check bool) "a change of selection does not retarget a draft" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) moved_cmds);
  Alcotest.(check (list string)) "do not disturb a different selection" [] (thread_reads moved_cmds);
  let stopped, cmds = send (thread t1 closed writing) in
  Alcotest.(check bool) "no write after closure" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds);
  Alcotest.(check (list string)) "ask about the post when sending" [closed.id] (thread_reads cmds);
  let waiting, second = send stopped in
  Alcotest.(check (list string)) "a second Enter shares the pending read" [] (thread_reads second);
  Alcotest.(check bool) "no write while waiting" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) second);
  let answer (m : Model.t) result =
    Update.step ~now:t2 m (Msg.Http_reply {
      epoch = m.epoch; reply = Msg.Reply_board_thread { post_id = closed.id; result } })
  in
  let reply m post = answer m (Ok (post, [parent])) in
  let unavailable = Msg.Http_error { status = 404; body = ""; api_error = None } in
  let still_closed, _ = answer waiting (Error unavailable) in
  let _, refused_cmds = send still_closed in
  Alcotest.(check (list string)) "a permanent refusal is not retried" []
    (thread_reads refused_cmds);
  Alcotest.(check bool) "an unreadable post does not fall back to the open feed" false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) refused_cmds);
  (match stopped.inline_modal with
   | None -> Alcotest.fail "lost the draft"
   | Some form ->
       Alcotest.(check string) "draft" "ok" (Modal_form.modal_field_value ~key:"content" form);
       Alcotest.(check bool) "the closed post leaves an editable draft and a notice" true
         (not form.submitting && Option.is_some stopped.toast
          && Option.is_some (Knowledge_board_store.comment_refusal ~post_id:closed.id stopped.knowledge));
       let other_error = Some "earlier submission refused" in
       let prior = { stopped with inline_modal = Some { form with error = other_error } } in
       let after, _ = send prior in
       Alcotest.(check (option string)) "closure does not replace a server error"
         other_error (Option.bind after.inline_modal (fun modal -> modal.error)));
  let reopened = { open_post with updated_at_unix = Some 103. } in
  let comments cmds = List.filter_map (function
      | Cmd.Http_post { req = Cmd.Post_board_comment { post_id; parent_id; content; _ }; _ } ->
          Some (post_id, parent_id, content)
      | _ -> None) cmds in
  let sends_original m = comments (snd (send m)) in
  Alcotest.(check (list (triple string (option string) string)))
    "a new feed permits sending to the same comment"
    [("topic", Some "parent", "ok")] (sends_original (feed t2 [reopened] stopped));
  let reread, result = reply waiting reopened in
  Alcotest.(check (list (triple string (option string) string)))
    "reading a reopened post never sends a draft" [] (comments result);
  (match reread.inline_modal with
   | None -> Alcotest.fail "reopening lost the comment form"
   | Some form ->
       Alcotest.(check bool) "the closure clears without editing the draft" true
         (Option.is_none form.error &&
          Option.is_none (Knowledge_board_store.comment_refusal ~post_id:closed.id reread.knowledge)));
  Alcotest.(check (list (triple string (option string) string)))
    "Enter after the reply sends the original draft exactly once"
    [("topic", Some "parent", "ok")] (sends_original reread);
  (* The close event was lost. The write reply contains no post state. *)
  let posted, post_cmds = send writing in
  let reject m error =
    Update.step ~now:t2 m (Msg.Http_reply {
      epoch = posted.epoch; reply = board_form_reply post_cmds (Error error) })
  in
  let check_comments = Alcotest.(check (list (triple string (option string) string))) in
  let reason = Msg.Decode_error "unusable confirmation" in
  let declined, reads = reject posted reason in
  let warned (m : Model.t) =
    Option.exists (fun (toast : Model.toast) -> toast.level = Model.Toast_warning) m.toast in
  Alcotest.(check bool) "decoding an unreadable reply warns that the comment is unconfirmed" true
    (warned declined);
  let unconfirmed =
    match declined.toast with
    | Some toast -> Say.resolve declined.lang toast.message
    | None -> Alcotest.fail "missing unconfirmed comment warning"
  in
  let unknown_post, _ = Update.step ~now:t2 posted (Msg.Http_reply {
    epoch = posted.epoch;
    reply = Msg.Reply_board_create { modal_submission_id = 0;
      result = Ok Wire_board_mutation.Post_unconfirmed } }) in
  Alcotest.(check bool) "a server-reported unknown publication is a warning" true (warned unknown_post);
  Alcotest.(check (list string)) "an unconfirmed comment reads its own post once"
    [closed.id] (thread_reads reads);
  check_comments "the failed send is never replayed" [] (comments reads);
  let impatient, during = send declined in
  check_comments "Enter before readback cannot resend" [] (comments during);
  Alcotest.(check (list string)) "Enter shares the read after failure" [] (thread_reads during);
  let prior_read =
    Cmd.read_of_get ~epoch:posted.epoch ~now:t2 (Cmd.Get_board_thread { post_id = closed.id })
  in
  let already_reading =
    { posted with knowledge = Knowledge_board_store.reserve_thread
        ~post_id:closed.id ~read:prior_read posted.knowledge }
  in
  let lost, follow_up = reject already_reading (Msg.Transport (Health.Other_io "lost response")) in
  Alcotest.(check bool) "a lost response warns that the comment is unconfirmed" true (warned lost);
  Alcotest.(check (list string)) "the earlier read cannot stand in for a later write"
    [closed.id] (thread_reads follow_up);
  check_comments "a lost response does not replay the write" [] (comments follow_up);
  let lost_read = Error (Msg.Transport (Health.Other_io "lost read")) in
  let missed, _ = answer lost lost_read in
  check_comments "an old failed read cannot enable a second write" [] (sends_original missed);
  let failed_again, _ = answer missed lost_read in
  let retrying, retry_cmds = send failed_again in
  check_comments "a failed follow-up permits a read only" [] (comments retry_cmds);
  Alcotest.(check (list string)) "retry the post read, not the comment"
    [closed.id] (thread_reads retry_cmds);
  let missing, _ = answer retrying (Error unavailable) in
  let _, missing_cmds = send missing in
  check_comments "missing post cannot be sent to" [] (comments missing_cmds);
  Alcotest.(check (list string)) "no retry when the post is gone" [] (thread_reads missing_cmds);
  let recovered, _ = reply retrying reopened in
  check_comments "after a successful retry, Enter sends the original draft"
    [("topic", Some "parent", "ok")] (sends_original recovered);
  let older, _ = reply lost open_post in
  check_comments "the older open post cannot enable a second write" [] (sends_original older);
  let newer, after = reply older closed in
  check_comments "the later reply never writes" [] (comments after);
  check_comments "the later closure takes effect" [] (sends_original newer);
  let unchanged, _ = reply older open_post in
  check_comments "a new read can also confirm the post is still open"
    [("topic", Some "parent", "ok")] (sends_original unchanged);
  let now_closed, closed_cmds = reply impatient closed in
  check_comments "observing the closure does not post" [] (comments closed_cmds);
  (match now_closed.inline_modal with
   | None -> Alcotest.fail "the failed send lost the reply"
   | Some modal ->
       Alcotest.(check bool) "the same draft can be edited" false modal.submitting;
       Alcotest.(check string) "the draft survives the read" "ok"
         (Modal_form.modal_field_value ~key:"content" modal);
       Alcotest.(check (option string)) "the warning survives the read even after the toast changes"
         (Some unconfirmed) modal.error);
  let checking, check_cmds = send now_closed in
  check_comments "Enter while closed does not write" [] (comments check_cmds);
  Alcotest.(check (list string)) "Enter checks for reopening" [closed.id] (thread_reads check_cmds);
  let open_again, open_cmds = reply checking reopened in
  check_comments "reopening does not retry the failed send" [] (comments open_cmds);
  check_comments "a new Enter sends the original body to the same parent once"
    [("topic", Some "parent", "ok")] (sends_original open_again);
  let no_read label model error =
    Alcotest.(check (list string)) label [] (thread_reads (snd (reject model error)))
  in
  no_read "a late refusal leaves a different selection alone"
    (feed t2 [board_post "elsewhere"; closed] posted) reason;
  let next_attempt, next_cmds = send open_again in
  check_comments "a newer submission targets the same reply"
    [("topic", Some "parent", "ok")] (comments next_cmds);
  no_read "a late refusal belongs to the previous attempt" next_attempt reason;
  List.iter (fun status ->
      no_read "access and rate limits do not trigger a second request" posted
        (Msg.Http_error { status; body = ""; api_error = None }))
    [401; 403; 429];
  let other = { closed with id = "unrelated" } in
  let moved = thread t2 other (feed t1 [open_post; other] on_board) in
  Alcotest.(check bool) "another closed thread does not block this post" true
    (Option.is_some (type_key moved "c").inline_modal)

(* #54820 review: a jump to a Board post the feed does not list must show and
   act on that post, and a wiki jump made before the index lands must still
   select its page once the index arrives. *)
let test_uncached_knowledge_jumps () =
  let post = board_post in
  let listed = post "post-listed" in
  let far = post "post-far" in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let on_board board =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work };
      knowledge =
        { (Knowledge_store.set_tab Nav.Knowledge_board m0.knowledge) with board };
    }
  in
  let feed =
    Observed.known ~observed_at:t0
      {
        Wire_board.posts = [ listed ];
        has_more = false;
        unreadable_sources = [];
      }
  in
  let thread_reply (m : Model.t) post_id result =
    fst
      (Update.step ~now:t0 m
         (Msg.Http_reply
            { epoch = m.epoch; reply = Msg.Reply_board_thread { post_id; result } }))
  in
  let thread_gets cmds =
    List.filter_map
      (function
        | Cmd.Http_get { req = Cmd.Get_board_thread { post_id; _ }; _ } -> Some post_id
        | _ -> None)
      cmds
  in
  let detail_id (m : Model.t) =
    Option.map
      (fun (p : Wire_board.board_post) -> p.id)
      (Knowledge_board_store.board_detail_post m.knowledge)
  in
  let crud_id (m : Model.t) =
    let opened, _ = Update.step ~now:t0 m (Msg.Key_event (char_key "c")) in
    match opened.nav.overlay with
    | Some (Nav.Inline_action (Nav.Board_comment { post_id; parent_id = None })) ->
        Some post_id
    | Some _ | None -> None
  in
  (* Feed loaded, target absent from it. *)
  let jumped, cmds = Nav_jump.jump_to_knowledge_thread (on_board feed) "post-far" in
  Alcotest.(check (list string)) "the jump asks only for the target thread"
    [ "post-far" ] (thread_gets cmds);
  let shown = thread_reply jumped "post-far" (Ok (far, [])) in
  Alcotest.(check (option string)) "the target thread reply is kept"
    (Some "post-far")
    (Option.map
       (fun ((tp : Wire_board.board_post), _) -> tp.id)
       (Observed.to_option shown.knowledge.active_thread));
  Alcotest.(check (option string)) "the detail shows the target" (Some "post-far")
    (detail_id shown);
  Alcotest.(check (option string)) "comment and vote act on the target"
    (Some "post-far") (crud_id shown);
  let other = thread_reply shown "post-listed" (Ok (listed, [])) in
  Alcotest.(check (option string)) "a reply for the list selection does not replace it"
    (Some "post-far") (detail_id other);
  (* Feed not loaded yet. *)
  let jumped_absent, _ =
    Nav_jump.jump_to_knowledge_thread (on_board Observed.absent) "post-far"
  in
  let shown_absent = thread_reply jumped_absent "post-far" (Ok (far, [])) in
  Alcotest.(check (option string)) "without a feed the detail shows the loaded thread"
    (Some "post-far") (detail_id shown_absent);
  Alcotest.(check (option string)) "without a feed comment and vote act on it"
    (Some "post-far") (crud_id shown_absent);
  (* Moving the list selection returns the detail to the list. *)
  let two_feed =
    Observed.known ~observed_at:t0
      {
        Wire_board.posts = [ listed; post "post-next" ];
        has_more = false;
        unreadable_sources = [];
      }
  in
  let jumped2, _ = Nav_jump.jump_to_knowledge_thread (on_board two_feed) "post-far" in
  let shown2 = thread_reply jumped2 "post-far" (Ok (far, [])) in
  let moved =
    { shown2 with
      knowledge = Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1 shown2.knowledge }
  in
  Alcotest.(check (option string)) "moving the selection shows the listed post"
    (Some "post-next") (detail_id moved);
  (* A feed reply before or after the target thread reply keeps the target:
     the jump itself and an SSE [Board_changed] both refetch the feed. *)
  let feed_reply (m : Model.t) posts =
    Update.step ~now:t0 m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply =
             Msg.Reply_board_feed
               {
                 filter = Knowledge_board_store.board_filter m.knowledge;
                 result =
                   Ok
                    {
                      Wire_board.posts;
                      has_more = false;
                      unreadable_sources = [];
                    };
               };
         })
  in
  let fed_first, fed_first_cmds = feed_reply jumped [ listed ] in
  Alcotest.(check (list string)) "jump, feed: the feed asks for no other thread" []
    (thread_gets fed_first_cmds);
  Alcotest.(check (option string)) "jump, feed: the target stays the detail"
    (Some "post-far")
    (Knowledge_board_store.board_detail_post_id fed_first.knowledge);
  let fed_then_thread = thread_reply fed_first "post-far" (Ok (far, [])) in
  Alcotest.(check (option string)) "jump, feed, thread: the detail shows the target"
    (Some "post-far") (detail_id fed_then_thread);
  Alcotest.(check (option string)) "jump, feed, thread: comment acts on the target"
    (Some "post-far") (crud_id fed_then_thread);
  let thread_then_fed, thread_then_fed_cmds = feed_reply shown [ listed ] in
  Alcotest.(check (list string)) "jump, thread, feed: the feed asks for no other thread"
    [] (thread_gets thread_then_fed_cmds);
  Alcotest.(check (option string)) "jump, thread, feed: the detail shows the target"
    (Some "post-far") (detail_id thread_then_fed);
  Alcotest.(check (option string)) "jump, thread, feed: comment acts on the target"
    (Some "post-far") (crud_id thread_then_fed);
  let armed, _ =
    Update.step ~now:t0
      { thread_then_fed with nav = { thread_then_fed.nav with pane_index = 1 } }
      (Msg.Key_event (char_key "+"))
  in
  Alcotest.(check (option string)) "a vote in the detail arms on the target"
    (Some "post-far")
    (match armed.knowledge.armed_vote with
     | Some (Knowledge_state.Vote_post id, _) -> Some id
     | Some (Knowledge_state.Vote_comment _, _) | None -> None);
  let now_listed, now_listed_cmds = feed_reply shown [ listed; far ] in
  Alcotest.(check (option string)) "a feed that lists the target selects its row"
    (Some "post-far")
    (Option.map
       (fun (p : Wire_board.board_post) -> p.id)
       (Knowledge_board_store.selected_post now_listed.knowledge));
  Alcotest.(check (option string)) "and the detail keeps the target" (Some "post-far")
    (detail_id now_listed);
  Alcotest.(check (list string)) "and no thread is refetched" []
    (thread_gets now_listed_cmds);
  (* List Up on the first row and Down on the last row leave the selection
     where it is, so they must not swap the target for the list post. *)
  let press (m : Model.t) k = Update.step ~now:t0 m (Msg.Key_event (key k)) in
  let on_list = { shown with nav = { shown.nav with pane_index = 0 } } in
  List.iter
    (fun (label, k) ->
      let pressed, pressed_cmds = press on_list k in
      Alcotest.(check (option string)) (label ^ " at the list edge keeps the target")
        (Some "post-far") (detail_id pressed);
      Alcotest.(check (list string)) (label ^ " at the list edge asks for no thread") []
        (thread_gets pressed_cmds))
    [ ("Up", Keymap.Input.Up); ("Down", Keymap.Input.Down) ];
  (* The target's comments scroll in the detail pane. *)
  let long_comment : Wire_board.board_comment =
    {
      Wire_board.id = "c-far";
      parent_id = None;
      author_karma = Observed.unreported;
      audience_label = None;
      author = "beta";
      body = String.concat "\n\n" (List.init 50 (Printf.sprintf "Paragraph %d"));
      score = 1;
      created_at_unix = 110.0;
      attachments = [];
    }
  in
  let with_comments = thread_reply jumped "post-far" (Ok (far, [ long_comment ])) in
  let on_detail_pane =
    { with_comments with nav = { with_comments.nav with pane_index = 1 } }
  in
  let comments_view, _ =
    Update.step ~now:t0 on_detail_pane (Msg.Key_event (char_key "v"))
  in
  Alcotest.(check bool) "the detail switched to the target's comments" true
    (comments_view.knowledge.thread_view = Knowledge_state.Thread_comments);
  let scrolled, _ = press comments_view Keymap.Input.Down in
  Alcotest.(check bool) "Down scrolls the target's comment" true
    (scrolled.knowledge.thread_comment_scroll > 0);
  let back, _ = press scrolled Keymap.Input.Up in
  Alcotest.(check int) "and Up scrolls it back"
    comments_view.knowledge.thread_comment_scroll back.knowledge.thread_comment_scroll;
  (* Copy [y], open URL [o], vote refetch, empty-feed Enter zoom, and delete cleanup all target the uncached post. *)
  let _, copy_post_cmds = Update.step ~now:t0 shown (Msg.Key_event (char_key "y")) in
  Alcotest.(check bool) "[y] copies the uncached post body" true
    (List.exists
       (function Cmd.Copy_clipboard s -> String.equal s far.body | _ -> false)
       copy_post_cmds);
  let _, copy_comment_cmds =
    Update.step ~now:t0 comments_view (Msg.Key_event (char_key "y"))
  in
  Alcotest.(check bool) "[y] in comments view copies the uncached post's selected comment" true
    (List.exists
       (function
         | Cmd.Copy_clipboard s -> String.equal s long_comment.body
         | _ -> false)
       copy_comment_cmds);
  let _, open_url_cmds = Update.step ~now:t0 shown (Msg.Key_event (char_key "o")) in
  Alcotest.(check bool) "[o] opens the first URL from the uncached post body" true
    (List.exists
       (function
         | Cmd.Open_external_url u ->
             String.equal (u :> string) ("https://example.com/" ^ far.id)
         | _ -> false)
       open_url_cmds);
  (* [M] media viewer inspects the uncached target post + thread comment images,
     not the feed list selection's images (both with feed loaded and absent). *)
  let mk_img_att id url : Wire_attachment.t =
    {
      id;
      attachment_id = id;
      sha256 = None;
      url;
      mime_type = "image/png";
      kind = Wire_attachment.Kind_image;
      bytes = 1024;
      width = Some 640;
      height = Some 480;
      filename = Some (id ^ ".png");
      origin = Some "upload";
      retention = Some "persistent";
    }
  in
  let listed_img_url = "/api/v1/attachments/att_listed_img" in
  let far_post_img_url = "/api/v1/attachments/att_far_post" in
  let far_comment_img_url = "/api/v1/attachments/att_far_comment" in
  let listed_with_img =
    {
      listed with
      attachments = [ Wire_board.Given (mk_img_att "att_listed_img" listed_img_url) ];
    }
  in
  let far_with_img =
    {
      far with
      attachments =
        [
          Wire_board.Not_given { attachment_id = "att_gone"; detail = "not found" };
          Wire_board.Given (mk_img_att "att_far_post" far_post_img_url);
        ];
    }
  in
  let comment_with_img =
    {
      long_comment with
      attachments =
        [ Wire_board.Given (mk_img_att "att_far_comment" far_comment_img_url) ];
    }
  in
  let feed_with_img =
    Observed.known ~observed_at:t0
      {
        Wire_board.posts = [ listed_with_img ];
        has_more = false;
        unreadable_sources = [];
      }
  in
  let check_media_targets ~label (m_target : Model.t) =
    let m_media, media_cmds =
      Update.step ~now:t0 m_target (Msg.Key_event (char_key "M"))
    in
    Alcotest.(check bool) (label ^ ": opens Media_viewer overlay") true
      (Option.equal Nav.equal_overlay m_media.nav.overlay
         (Some (Nav.System_gate Nav.Media_viewer)));
    let inspected_paths =
      match m_media.image_inspector with
      | Some insp ->
          List.map (fun (img : Wire_chat_history.retained_image) -> img.media_path)
            insp.images
      | None -> []
    in
    Alcotest.(check (list string))
      (label ^ ": inspects uncached post + thread comment images")
      [ far_post_img_url; far_comment_img_url ]
      inspected_paths;
    let fetched_urls =
      List.filter_map
        (function
          | Cmd.Fetch_inspector_image { url; format_png = true; _ } -> Some url
          | _ -> None)
        media_cmds
    in
    Alcotest.(check (list string))
      (label ^ ": emits Fetch_inspector_image for uncached target's active attachment")
      [ far_comment_img_url ] fetched_urls
  in
  let jumped_img, _ =
    Nav_jump.jump_to_knowledge_thread (on_board feed_with_img) "post-far"
  in
  let shown_img =
    thread_reply jumped_img "post-far" (Ok (far_with_img, [ comment_with_img ]))
  in
  check_media_targets ~label:"[M] on uncached Board detail (feed on listed)"
    shown_img;
  let shown_absent_img =
    thread_reply jumped_absent "post-far"
      (Ok (far_with_img, [ comment_with_img ]))
  in
  check_media_targets ~label:"[M] on uncached Board detail (feed absent)"
    shown_absent_img;
  let _, voted_cmds =
    Update.step ~now:t0 shown
      (Msg.Http_reply
         {
           epoch = shown.epoch;
           reply = Msg.Reply_board_vote { post_id = "post-far"; result = Ok Wire_board_mutation.Recorded };
         })
  in
  Alcotest.(check (list string)) "Reply_board_vote refetches the uncached target thread"
    [ "post-far" ] (thread_gets voted_cmds);
  let on_loading_list =
    { jumped_absent with nav = { jumped_absent.nav with pane_index = 0 } }
  in
  let no_zoom_loading, _ =
    Update.step ~now:t0 on_loading_list (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter does not zoom an uncached target while still Loading" false
    no_zoom_loading.nav.zoomed;
  let on_absent_list =
    { shown_absent with nav = { shown_absent.nav with pane_index = 0 } }
  in
  let zoomed_absent, _ =
    Update.step ~now:t0 on_absent_list (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter zooms an uncached target once loaded even before the feed loads" true
    zoomed_absent.nav.zoomed;
  let pending outcome =
    let reply = Msg.Reply_board_delete { post_id = "post-far"; modal_submission_id = 1; result = Ok outcome } in
    let after, cmds = Update.step ~now:t0 zoomed_absent (Msg.Http_reply { epoch = zoomed_absent.epoch; reply }) in
    Alcotest.(check bool) "pending receipts warn without repeating a delete" true
      (Option.exists (fun (t : Model.toast) -> t.level = Model.Toast_warning) after.toast &&
       not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds));
    after
  in
  let undecided = pending Wire_board_mutation.Decision_pending in
  Alcotest.(check bool) "an undecided deletion keeps the visible thread" true
    (undecided.nav.zoomed && Knowledge_state.targets_post ~post_id:"post-far" undecided.knowledge);
  let applied = pending Wire_board_mutation.Persistence_pending in
  Alcotest.(check bool) "an applied deletion removes the thread while persistence is pending" true
    (not applied.nav.zoomed && Option.is_none applied.knowledge.active_thread_target);
  let deleted_absent, _ =
    Update.step ~now:t0 zoomed_absent
      (Msg.Http_reply
         {
           epoch = zoomed_absent.epoch;
           reply = Msg.Reply_board_delete { post_id = "post-far"; modal_submission_id = 1; result = Ok Wire_board_mutation.Deleted };
         })
  in
  Alcotest.(check bool) "Reply_board_delete unzooms and clears the deleted uncached target" true
    ((not deleted_absent.nav.zoomed)
     && Option.is_none deleted_absent.knowledge.active_thread_target
     &&
     match deleted_absent.knowledge.active_thread with
     | Observed.Absent -> true
     | Observed.Loading _ | Observed.Value _ | Observed.Unreported | Observed.Failed _ ->
         false);
  (* Wiki: the jump lands before the index. *)
  let summary slug : Wire_wiki.wiki_page_summary =
    {
      slug;
      file = slug ^ ".md";
      title = "Title " ^ slug;
      summary = "Summary " ^ slug;
      source = Wire_wiki.Source_research;
      author = "alpha-1";
      created = "2026-11-01";
      updated = "2026-11-22";
      revision = 1;
      tags = [];
      backlink_count = 0;
      outgoing_link_count = 0;
      sources_count = 1;
      hearsay_count = 0;
      sha256 = "sha-" ^ slug;
    }
  in
  let lint : Wire_wiki.wiki_index_lint =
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
    }
  in
  let index : Wire_wiki.wiki_index =
    {
      pages_total = 3;
      pages = [ summary "alpha"; summary "beta"; summary "gamma" ];
      lint;
    }
  in
  let wiki_jumped, jump_cmds =
    Nav_jump.jump_to_knowledge_wiki (on_board Observed.absent) "gamma"
  in
  Alcotest.(check (list string)) "the jump asks for its target before the index arrives"
    [ "gamma" ]
    (List.filter_map
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page }; _ } -> Some page
         | _ -> None)
       jump_cmds);
  Alcotest.(check (option string)) "the jump keeps the slug the index does not list yet"
    (Some "gamma") wiki_jumped.knowledge.pending_wiki_jump_slug;
  let indexed, index_cmds =
    Update.step ~now:t0 wiki_jumped
      (Msg.Http_reply
         { epoch = wiki_jumped.epoch; reply = Msg.Reply_wiki_index (Ok index) })
  in
  Alcotest.(check (option string)) "the index selects the jumped page" (Some "gamma")
    (Option.map
       (fun (p : Wire_wiki.wiki_page_summary) -> p.slug)
       (Knowledge_documents_store.selected_wiki_page indexed.knowledge));
  Alcotest.(check (list string)) "the index does not ask for the same page again"
    []
    (List.filter_map
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page }; _ } -> Some page
         | _ -> None)
       index_cmds);
  Alcotest.(check (option string)) "the pending slug is spent" None
    indexed.knowledge.pending_wiki_jump_slug;
  let m_fresh_wiki =
    let base = on_board Observed.absent in
    {
      base with
      knowledge =
        { base.knowledge with wiki_index = Observed.known ~observed_at:t0 index };
    }
  in
  let wiki_stale_jump, wiki_stale_cmds =
    Nav_jump.jump_to_knowledge_wiki m_fresh_wiki "delta"
  in
  Alcotest.(check (option string))
    "fresh wiki index missing jumped slug keeps pending slug"
    (Some "delta") wiki_stale_jump.knowledge.pending_wiki_jump_slug;
  Alcotest.(check bool)
    "fresh wiki index missing jumped slug triggers Get_wiki_index" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_index; _ } -> true
         | _ -> false)
       wiki_stale_cmds)

let test_wiki_body_link_follow_and_back () =
  let m0, _ =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.admin_session ())
      (Msg.Resize { cols = 140; rows = 40 })
  in
  let step m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
  let page slug body outgoing_links : Wire_wiki.wiki_page_detail =
    {
      page = slug;
      slug;
      file = slug ^ ".md";
      frontmatter =
        {
          title = slug;
          summary = "";
          source = Wire_wiki.Source_observation;
          author = "alpha";
          created = "2026-11-20";
          updated = "2026-11-22";
          revision = 1;
          tags = [];
        };
      sha256 = "sha-" ^ slug;
      body_markdown = body;
      outgoing_links;
      embeds = [];
      backlinks = [];
      lint_findings = [];
    }
  in
  let link text slug exists raw : Wire_wiki.wiki_outgoing_link =
    { text; target = Wire_wiki.Link_page { slug; exists }; raw; line = 1 }
  in
  (* The links sit below a screenful of text. *)
  let filler =
    String.concat "\n\n" (List.init 60 (fun i -> Printf.sprintf "Line %d." i))
  in
  let page_a =
    page "page-a"
      (filler
     ^ "\n\nSee [B](page-b.md) and [gone](page-gone.md).")
      [
        link "B" "page-b" true "page-b.md";
        link "gone" "page-gone" false "page-gone.md";
      ]
  in
  (* Page B embeds page A, which the index lists, and a page that is gone. *)
  let embed slug exists label : Wire_wiki.wiki_embed =
    let raw =
      match label with
      | Some label -> Printf.sprintf "![[wiki:%s|%s]]" slug label
      | None -> Printf.sprintf "![[wiki:%s]]" slug
    in
    {
      target = Wire_wiki.Embed_wiki { slug; exists };
      label;
      syntax = Wire_wiki.Embed_obsidian;
      raw;
    }
  in
  let page_b =
    {
      (page "page-b" "Body of page B. Back to ![[wiki:page-a|the start]], not ![[wiki:page-gone]]." [])
      with
      embeds = [ embed "page-a" true (Some "the start"); embed "page-gone" false None ];
    }
  in
  let summary (d : Wire_wiki.wiki_page_detail) :
      Wire_wiki.wiki_page_summary =
    {
      slug = d.slug;
      file = d.file;
      title = d.frontmatter.title;
      summary = "About " ^ d.slug;
      source = d.frontmatter.source;
      author = d.frontmatter.author;
      created = d.frontmatter.created;
      updated = d.frontmatter.updated;
      revision = d.frontmatter.revision;
      tags = d.frontmatter.tags;
      backlink_count = 0;
      outgoing_link_count = 0;
      sources_count = 0;
      hearsay_count = 0;
      sha256 = d.sha256;
    }
  in
  let idx : Wire_wiki.wiki_index =
    {
      pages_total = 2;
      pages = [ summary page_a; summary page_b ];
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
  let m_wiki =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; zoomed = true };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_wiki
        |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0 idx
        |> Knowledge_documents_store.set_wiki_page ~slug:"page-a"
             (Observed.known ~observed_at:t0 page_a)
        |> Knowledge_documents_store.set_wiki_page ~slug:"page-b"
             (Observed.known ~observed_at:t0 page_b)
        |> Knowledge_documents_store.select_wiki_slug ~slug:"page-a";
    }
  in
  let shown (m : Model.t) =
    Option.map
      (fun (p : Wire_wiki.wiki_page_summary) -> p.slug)
      (Knowledge_documents_store.selected_wiki_page m.knowledge)
  in
  let link_of (m : Model.t) slug = Knowledge_documents_store.selected_wiki_link ~slug m.knowledge in
  Alcotest.(check bool) "the zoomed page card is the wiki detail" true
    (Pane_focus.is_wiki_detail_active m_wiki);
  let m_plain_enter, _ = step m_wiki (key Keymap.Input.Enter) in
  Alcotest.(check (option string)) "Enter with no link selected keeps the page"
    (Some "page-a") (shown m_plain_enter);
  let m1, _ = step m_wiki (char_key ">") in
  Alcotest.(check (option string)) "> selects the link to the existing page"
    (Some "page-b.md") (link_of m1 "page-a");
  Alcotest.(check bool) "> scrolls the link into view" true
    (m1.knowledge.detail_scroll_offset > 0);
  let m2, _ = step m1 (char_key ">") in
  Alcotest.(check (option string)) "links to missing pages are not selectable"
    (Some "page-b.md") (link_of m2 "page-a");
  let m3, _ = step m2 (key Keymap.Input.Enter) in
  Alcotest.(check (option string)) "Enter opens the linked page" (Some "page-b")
    (shown m3);
  Alcotest.(check bool) "the opened page stays zoomed" true
    (Model.is_zoomed_active m3);
  Alcotest.(check (option string)) "the opened page has no link selected" None
    (link_of m3 "page-b");
  Alcotest.(check bool) "the opened page has a way back" true
    (Option.is_some (Knowledge_documents_store.wiki_link_back ~slug:"page-b" m3.knowledge));
  let m_jumped, _ = Nav_jump.jump_to_knowledge_wiki ~zoomed:true m3 "page-b" in
  Alcotest.(check bool) "a jump to the page forgets the way back" false
    (Wiki_links.wiki_link_back_ready m_jumped);
  let moved_back =
    Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1
      (Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:(-1) m3.knowledge)
  in
  Alcotest.(check (option string)) "the list returns to the opened page" (Some "page-b")
    (shown { m3 with knowledge = moved_back });
  Alcotest.(check bool) "moving the list selection forgets the way back" true
    (Option.is_none (Knowledge_documents_store.wiki_link_back ~slug:"page-b" moved_back));
  let m4, _ = step m3 (key Keymap.Input.Escape) in
  Alcotest.(check (option string)) "Esc returns to the page the link was followed from"
    (Some "page-a") (shown m4);
  Alcotest.(check (option string)) "with the followed link selected again"
    (Some "page-b.md") (link_of m4 "page-a");
  Alcotest.(check int) "and the scroll it was left at"
    m2.knowledge.detail_scroll_offset m4.knowledge.detail_scroll_offset;
  Alcotest.(check bool) "and still zoomed" true (Model.is_zoomed_active m4);
  let m5, _ = step m4 (key Keymap.Input.Escape) in
  Alcotest.(check bool) "with no trail left, Esc unzooms as before" false
    (Model.is_zoomed_active m5);
  let m_b, _ = Nav_jump.jump_to_knowledge_wiki ~zoomed:true m5 "page-b" in
  let m6, _ = step m_b (char_key ">") in
  Alcotest.(check (option string)) "> selects an embed of a listed page as its link"
    (Some "page-a.md") (link_of m6 "page-b");
  let m7, _ = step m6 (char_key ">") in
  Alcotest.(check (option string)) "an embed of a missing page is not selectable"
    (Some "page-a.md") (link_of m7 "page-b");
  let m8, _ = step m7 (key Keymap.Input.Enter) in
  Alcotest.(check (option string)) "Enter opens the embedded page" (Some "page-a")
    (shown m8);
  let stale_index =
    { idx with pages_total = 1; pages = [ summary page_a ] }
  in
  let stale =
    {
      m1 with
      knowledge =
        m1.knowledge
        |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0 stale_index
        |> Knowledge_documents_store.set_wiki_page ~slug:"page-b" Observed.unreported;
    }
  in
  let followed, requests = step stale (key Keymap.Input.Enter) in
  let requested_wiki_pages commands =
    commands
    |> List.filter_map (function
      | Cmd.Http_get { req = Cmd.Get_wiki_page { page }; _ } -> Some page
      | _ -> None)
  in
  Alcotest.(check (list string)) "the fresh link requests B with an older index"
    [ "page-b" ] (requested_wiki_pages requests);
  Alcotest.(check bool) "and refreshes the old index" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_index; _ } -> true
         | _ -> false)
       requests);
  Alcotest.(check (option string)) "the detail target is B" (Some "page-b")
    (Knowledge_documents_store.selected_wiki_slug followed.knowledge);
  Alcotest.(check (option string)) "B has no summary yet" None (shown followed);
  let still_stale, index_requests =
    Update.step ~now:t0 followed
      (Msg.Http_reply
         { epoch = followed.epoch; reply = Msg.Reply_wiki_index (Ok stale_index) })
  in
  Alcotest.(check (option string)) "an index that still lacks B preserves the detail target"
    (Some "page-b") (Knowledge_documents_store.selected_wiki_slug still_stale.knowledge);
  Alcotest.(check (list string)) "the pending detail read is not reissued"
    [] (requested_wiki_pages index_requests);
  let loaded, _ =
    Update.step ~now:t0 still_stale
      (Msg.Http_reply
         {
           epoch = still_stale.epoch;
           reply = Msg.Reply_wiki_page { page = "page-b"; result = Ok (Some page_b) };
         })
  in
  Alcotest.(check (option string)) "the selected detail can be read before the index lists B"
    (Some page_b.body_markdown)
    (Option.map
       (fun (detail : Wire_wiki.wiki_page_detail) -> detail.body_markdown)
       (Observed.to_option (Knowledge_documents_store.wiki_page_for ~slug:"page-b" loaded.knowledge)));
  let back, _ = step loaded (key Keymap.Input.Escape) in
  Alcotest.(check (option string)) "Esc follows the trail while B is still unlisted"
    (Some "page-a") (shown back);
  let reconciled, _ =
    Update.step ~now:t0 loaded
      (Msg.Http_reply { epoch = loaded.epoch; reply = Msg.Reply_wiki_index (Ok idx) })
  in
  Alcotest.(check (option string)) "the index catches up to the open page"
    (Some "page-b") (shown reconciled);
  Alcotest.(check (option string)) "the jump no longer needs reconciliation" None
    reconciled.knowledge.pending_wiki_jump_slug

let suites =
  [ ( "uncached_knowledge_jumps"
    , [ Alcotest.test_case "uncached Board and wiki jumps show their target" `Quick
            test_uncached_knowledge_jumps
      ] )
  ; ( "wiki_body_links"
    , [ Alcotest.test_case "select a body link, follow it with Enter, return with Esc"
            `Quick test_wiki_body_link_follow_and_back
      ] )
  ; ( "knowledge"
    , [ Alcotest.test_case "Board closes while writing a reply" `Quick
            test_board_closes_during_reply
      ; Alcotest.test_case "Fix 4: Knowledge Board succession chains & language-neutral Wiki clusters"
            `Quick test_nav_fix4_knowledge_board_chains_and_wiki_clusters
      ; Alcotest.test_case "The wiki index reply asks for the page it selects"
            `Quick test_wiki_index_reply_requests_selected_page
      ; Alcotest.test_case "wiki artifact embed reads the artifact list"
            `Quick test_wiki_artifact_embed_reads_the_artifact_list
      ; Alcotest.test_case
            "Knowledge_store wiki_search ranking and stale-reply guard" `Quick
            (fun () ->
              let mk_hit ~slug ~title ~score : Wire_wiki.wiki_search_result
                  =
                {
                  slug;
                  title;
                  summary = title ^ " summary";
                  source = Wire_wiki.Source_research;
                  updated = "2026-12-07T00:00:00Z";
                  revision = 1;
                  tags = [];
                  score;
                  match_tier = Wire_wiki.Tier_whole_query;
                  snippets = [];
                }
              in
              let resp_match : Wire_wiki.wiki_search_response =
                {
                  query = "  OCaml ";
                  limit = 30;
                  results =
                    [
                      mk_hit ~slug:"beta" ~title:"Beta" ~score:0.9;
                      mk_hit ~slug:"alpha" ~title:"Alpha" ~score:0.5;
                    ];
                }
              in
              let resp_stale : Wire_wiki.wiki_search_response =
                {
                  query = "rust";
                  limit = 30;
                  results =
                    [ mk_hit ~slug:"stale-slug" ~title:"Stale" ~score:1.0 ];
                }
              in
              let slugs ks =
                List.map
                  (fun (p : Wire_wiki.wiki_page_summary) -> p.slug)
                  (Knowledge_documents_store.wiki_pages_filtered ks)
              in
              let ks =
                Knowledge_state.empty
                |> Knowledge_store.set_filter "ocaml"
                |> Knowledge_documents_store.apply_wiki_search ~observed_at:t0 resp_match
              in
              Alcotest.(check bool)
                "wiki_search_matching_query trims and ignores case" true
                (Option.is_some (Knowledge_documents_store.wiki_search_matching_query ks));
              Alcotest.(check (list string))
                "wiki_pages_filtered preserves server-ranked order"
                [ "beta"; "alpha" ] (slugs ks);
              let m0 = Model.initial ~auth_session:Rbac.admin_session () in
              let m1 =
                {
                  m0 with
                  knowledge = Knowledge_store.set_filter "ocaml" m0.knowledge;
                }
              in
              let m2, _ =
                Update_http_knowledge.wiki_search ~now:t0 (Ok resp_match) m1
              in
              Alcotest.(check (option string))
                "matching wiki_search response is stored" (Some "  OCaml ")
                (Option.map
                   (fun (r : Wire_wiki.wiki_search_response) -> r.query)
                   (Knowledge_documents_store.wiki_search_matching_query m2.knowledge));
              Alcotest.(check (list string))
                "stored wiki_search yields ranked slugs" [ "beta"; "alpha" ]
                (slugs m2.knowledge);
              let m3, cmds_stale =
                Update_http_knowledge.wiki_search ~now:t1 (Ok resp_stale) m2
              in
              Alcotest.(check int)
                "stale out-of-order wiki_search emits no commands" 0
                (List.length cmds_stale);
              Alcotest.(check (list string))
                "stale out-of-order wiki_search does not overwrite results"
                [ "beta"; "alpha" ] (slugs m3.knowledge);
              let m_empty =
                {
                  m0 with
                  knowledge = Knowledge_store.set_filter "" m0.knowledge;
                }
              in
              let m_empty2, cmds_empty =
                Update_http_knowledge.wiki_search ~now:t2 (Ok resp_match)
                  m_empty
              in
              Alcotest.(check int)
                "wiki_search reply ignored when filter_query is empty" 0
                (List.length cmds_empty);
              Alcotest.(check bool)
                "empty filter_query has no matching wiki_search" false
                (Option.is_some
                   (Knowledge_documents_store.wiki_search_matching_query
                      m_empty2.knowledge)))
      ; Alcotest.test_case
            "a Board feed asked with another filter does not replace the list" `Quick
            (fun () ->
              let m0 = Model.initial ~auth_session:Rbac.admin_session () in
              let old_filter = Knowledge_board_store.board_filter m0.knowledge in
              let m =
                { m0 with
                  knowledge = Knowledge_board_store.set_board_sort Wire_board.Sort_hot m0.knowledge }
              in
              let reply (m : Model.t) filter result =
                fst
                  (Update.step ~now:t1 m
                     (Msg.Http_reply
                        { epoch = m.epoch; reply = Msg.Reply_board_feed { filter; result } }))
              in
              let feed ~has_more =
                Ok { Wire_board.posts = []; has_more; unreadable_sources = [] }
              in
              let has_more (m : Model.t) =
                Option.map (fun (feed : Wire_board.board_feed) -> feed.has_more)
                  (Observed.to_option m.knowledge.board)
              in
              let current =
                reply m (Knowledge_board_store.board_filter m.knowledge)
                  (feed ~has_more:true)
              in
              Alcotest.(check (option bool)) "the feed for this filter is shown" (Some true)
                (has_more current);
              let late = reply current old_filter (feed ~has_more:false) in
              Alcotest.(check (option bool)) "the late feed is dropped" (Some true)
                (has_more late);
              Alcotest.(check bool) "the list still counts as fresh" false
                (Observed.is_stale late.knowledge.board);
              let failed =
                reply current old_filter
                  (Error (Msg.Http_error { status = 500; body = "boom"; api_error = None }))
              in
              Alcotest.(check bool) "a late failure does not mark the list stale" false
                (Observed.is_stale failed.knowledge.board))
      ; Alcotest.test_case
            "Media_viewer honors selected Knowledge_artifacts entry across actions"
            `Quick test_media_viewer_follows_artifact_dive_target
      ] )
  ]
