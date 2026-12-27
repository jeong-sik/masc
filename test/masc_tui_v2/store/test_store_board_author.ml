open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let listed = { (board_post "stock") with body = "  first line\n  second line\n" }

let edition ?(closed = false) revision =
  let author_version = Some { Wire_board.node_id = "node-stock"; revision } in
  let closed_by = if closed then Some listed.author else None in
  let closed_summary = if closed then Some "Counted" else None in
  { listed with extras = Some
      { author_version; closed_by; closed_summary; closed_successor = None;
        audience_label = None; flair_label = None; reactions = None } }

let read post (m : Model.t) =
  { m with knowledge =
      Knowledge_board_store.apply_thread ~observed_at:t1 (post, []) m.knowledge }

let board () =
  let first = Model.initial ~auth_session:Rbac.worker_session ~cols:140 ~rows:40 () in
  let knowledge = Knowledge_store.set_tab Nav.Knowledge_board first.knowledge in
  let feed = { Wire_board.posts = [listed]; has_more = false; unreadable_sources = [] } in
  { first with nav = { first.nav with workspace = Nav.Knowledge; sidebar_focused = false;
                                      pane_index = 1 };
               knowledge = { knowledge with board = Observed.known ~observed_at:t0 feed } }

let event message m = Update.step ~now:t2 m message
let press key m = fst (event (Msg.Key_event key) m)
let letter key = press (char_key key)
let paste s m = fst (event (Msg.Paste_text s) m)
let submit = event (Msg.Key_event (key Keymap.Input.Enter))

let neither_write_nor_close message (m : Model.t) =
  let next, cmds = submit m in
  Alcotest.(check bool) message false
    (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds);
  Alcotest.(check bool) "draft stays open" true (Option.is_some next.inline_modal);
  next

let send_to id node_id m =
  match submit m with
  | next, [ Cmd.Http_post { req = (Cmd.Post_board_author
      { post_id; modal_submission_id; version; change } as req); _ } ] ->
      Alcotest.(check string) "endpoint" "/graphql" (Cmd.post_request_path req);
      Alcotest.(check string) "refresh the public post number" id post_id;
      let open Yojson.Safe.Util in
      let input = Cmd.post_request_body req |> member "variables" |> member "input" in
      Alcotest.(check string) "write by node id" node_id (input |> member "postId" |> to_string);
      Alcotest.(check string) "version in GraphQL" version.revision
        (input |> member "expectedAuthorRevision" |> to_string);
      next, modal_submission_id, version.revision, change
  | _ -> Alcotest.fail "expected one author mutation"

let send = send_to listed.id "node-stock"

let answer modal_submission_id result (m : Model.t) =
  let reply = Msg.Reply_board_author { post_id = listed.id; modal_submission_id; result } in
  event (Msg.Http_reply { epoch = m.epoch; reply }) m

let saved = Ok (Wire_board.Post_saved { unresolved_recipients = [] })

let test_who_can_open () =
  let loaded = read (edition "first") (board ()) in
  let ignores (m : Model.t) =
    List.iter (fun key ->
      let next, cmds = event (Msg.Key_event (char_key key)) m in
      Alcotest.(check bool) "no author form" true (Option.is_none next.inline_modal);
      Alcotest.(check bool) "no author POST" false
        (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)) [ "e"; "x" ]
  in
  ignores (board ());
  ignores (board () |> read listed);
  ignores { loaded with auth_session = Rbac.player_session };
  ignores { loaded with knowledge = { loaded.knowledge with thread_view = Knowledge_state.Thread_comments } };
  ignores { loaded with knowledge =
      { loaded.knowledge with active_thread = Observed.invalidate loaded.knowledge.active_thread } }

let test_one_edition () =
  let latest = { (edition "new") with title = "Changed"; body = "New text" } in
  let first = board () |> read latest in
  let check_content expected (m : Model.t) =
    match Knowledge_board_store.board_detail_post m.knowledge with
    | None -> Alcotest.fail "lost the selected post"
    | Some p -> Alcotest.(check (pair string string)) "title and body agree"
                  expected (p.title, p.body)
  in
  check_content (latest.title, latest.body) first;
  let feed = { Wire_board.posts = [listed]; has_more = false; unreadable_sources = [] } in
  let changed =
    { first with knowledge = { first.knowledge with board = Observed.known ~observed_at:t2 feed } }
  in
  check_content (listed.title, listed.body) changed;
  Alcotest.(check bool) "the previous thread cannot supply a revision for different text"
    true (Option.is_none (letter "e" changed).inline_modal)

let test_edit () =
  let opened = board () |> read (edition "first") |> letter "e" in
  let draft = neither_write_nor_close "nothing edited" opened |> paste " edited" in
  let kept = read (edition "second") draft |> neither_write_nor_close "a newer edition wins" in
  let field (m : Model.t) key =
    match m.inline_modal with
    | None -> Alcotest.fail "lost the draft"
    | Some modal -> Modal_form.modal_field_value ~key modal
  in
  Alcotest.(check string) "keep typed title" (listed.title ^ " edited")
    (field kept "board_edit_title");
  let pending, ticket, revision, change = send draft in
  Alcotest.(check string) "bind on open" "first" revision;
  (match change with
   | Wire_board.Edit_post { title; body } ->
       Alcotest.(check string) "new title" (listed.title ^ " edited") title;
       Alcotest.(check string) "untouched whitespace" listed.body body
   | Close_post _ | Reopen_post -> Alcotest.fail "wrong edit");
  List.iter (fun result ->
    let refused, commands = answer ticket result pending in
    Alcotest.(check string) "keep the title after failure" (listed.title ^ " edited")
      (field refused "board_edit_title");
    Alcotest.(check bool) "reread the visible thread" true
      (List.exists (function
         | Cmd.Http_get { req = Cmd.Get_board_thread { post_id }; _ } -> String.equal listed.id post_id
         | _ -> false) commands);
    ignore (neither_write_nor_close "no blind resend" refused);
    ignore (neither_write_nor_close "do not rebind on reread" (read (edition "later") refused)))
    [ Error (Msg.Decode_error "incomplete receipt"); Ok (Wire_board.Post_refused "changed") ];
  let posted, _ = answer ticket saved pending in
  Alcotest.(check bool) "confirmed update closes this form" true (Option.is_none posted.inline_modal)

let test_closure () =
  let loaded = board () |> read (edition "first") in
  let opened = letter "x" loaded in
  let filled =
    neither_write_nor_close "summary required" opened
    |> paste "Counted" |> press (key Keymap.Input.Tab) |> paste "next"
  in
  let first, ticket, _, change = send filled in
  (match change with
   | Wire_board.Close_post { summary; successor } ->
       Alcotest.(check (pair string (option string))) "summary and next post"
         ("Counted", Some "next") (summary, successor)
   | Edit_post _ | Reopen_post -> Alcotest.fail "wrong closure");
  ignore (neither_write_nor_close "no duplicate submit" first);
  let second, later, _, _ =
    first |> press (key Keymap.Input.Escape) |> letter "x" |> paste "Another summary" |> send
  in
  List.iter (fun result ->
    let late, _ = answer ticket result second in
    match late.inline_modal with
    | Some { submitting = true; submission_id; error = None; _ } ->
        Alcotest.(check int) "late answer leaves the second form pending" later submission_id
    | _ -> Alcotest.fail "an earlier response changed a different draft")
    [ saved; Error (Msg.Decode_error "lost"); Ok (Wire_board.Post_refused "stale") ];
  let closed = read (edition ~closed:true "closed") (board ()) in
  let reopened, current, revision, change = closed |> letter "x" |> send in
  Alcotest.(check string) "reopen against the closed revision" "closed" revision;
  Alcotest.(check bool) "reopen with confirmation" true (change = Wire_board.Reopen_post);
  let confirmed, _ = answer current (Ok Wire_board.Post_saved_without_readback) reopened in
  Alcotest.(check bool) "a committed change needs no second write" true
    (Option.is_none confirmed.inline_modal)

let reply (m : Model.t) reply = fst (event (Msg.Http_reply { epoch = m.epoch; reply }) m)

let feed_reply posts (m : Model.t) =
  reply m (Msg.Reply_board_feed {
    filter = Knowledge_board_store.board_filter m.knowledge;
    result = Ok { Wire_board.posts; has_more = false; unreadable_sources = [] } })

let thread (p : Wire_board.board_post) m =
  reply m (Msg.Reply_board_thread { post_id = p.id; result = Ok (p, []) })

let check_selection id (m : Model.t) =
  let selection = Knowledge_board_store.board_selection m.knowledge in
  let post_id (p : Wire_board.board_post) = p.id in
  List.iter (Alcotest.(check (option string)) "highlight, preview and write target agree" (Some id))
    [ Option.map post_id selection.highlighted; Option.map post_id selection.detail;
      Knowledge_board_store.board_detail_post_id m.knowledge ]

let thread_reads = List.filter_map (function
  | Cmd.Http_get { req = Cmd.Get_board_thread { post_id }; _ } -> Some post_id
  | _ -> None)

let next_edition (p : Wire_board.board_post) =
  let version = { Wire_board.node_id = "node-later"; revision = "lead" } in
  { p with extras = Option.map (fun (e : Wire_board.board_post_extras) ->
       { e with author_version = Some version }) (edition "lead").extras }

let test_folded_post () =
  let line position = Some { Wire_board.root_id = listed.id; position; length = 2 } in
  let lead = { (board_post "later") with line = line 2 } in
  let closed =
    let p = edition ~closed:true "closed" in
    { p with line = line 1; updated_at_unix = Some 102.;
             extras = Option.map (fun (e : Wire_board.board_post_extras) ->
                 { e with closed_successor = Some lead.title }) p.extras }
  in
  let folded =
    { closed with extras = Option.map (fun (e : Wire_board.board_post_extras) ->
          { e with author_version = None; closed_successor = None }) closed.extras }
  in
  let feed = feed_reply [lead; folded] in
  let before = board () |> read (edition "open") in
  let pending, ticket, _, _ =
    before |> letter "x" |> paste "Counted" |> press (key Keymap.Input.Tab)
    |> paste lead.id |> send
  in
  let acknowledged = fst (answer ticket saved pending) in
  let feed_first = feed acknowledged in
  check_selection listed.id feed_first;
  Alcotest.(check bool) "cannot act on the old revision" true
    (Option.is_none (letter "x" feed_first).inline_modal);
  let loaded = thread closed feed_first in
  List.iter (fun m ->
    check_selection listed.id m;
    let _, _, revision, change = m |> letter "x" |> send in
    Alcotest.(check string) "reopen only the post just closed" "closed" revision;
    Alcotest.(check bool) "reopen instead of closing its successor" true
      (change = Wire_board.Reopen_post))
    [ loaded; acknowledged |> thread closed |> feed ];
  let collapsed, cmds = event (Msg.Key_event (char_key " ")) loaded in
  check_selection lead.id collapsed;
  Alcotest.(check (list string)) "ask for the successor on explicit collapse" [lead.id]
    (thread_reads cmds);
  let late = thread closed collapsed in
  check_selection lead.id late;
  Alcotest.(check bool) "no hidden author action after a delayed reply" true
    (Option.is_none (letter "e" late).inline_modal);
  let _, _, revision, _ =
    late |> thread (next_edition lead) |> letter "e" |> paste " edit"
    |> send_to lead.id "node-later"
  in
  Alcotest.(check string) "edit uses the successor revision" "lead" revision;
  let absent = { before with knowledge = { before.knowledge with board = Observed.absent } } in
  let linked, _ = Nav_jump.jump_to_knowledge_thread absent listed.id in
  let joined = feed linked in
  check_selection listed.id joined;
  check_selection lead.id (feed_reply [lead] joined)

let test_filtered_post () =
  let first = { listed with title = "pending" } in
  let second = { (board_post "later") with title = "pending second crate" } in
  let original = { (edition "first") with title = first.title } in
  let before = board () |> feed_reply [first; second] |> thread original in
  let search text m =
    let typing =
      String.fold_left (fun m c -> letter (String.make 1 c) m) (letter "/" m) text
    in
    submit typing
  in
  let both, same = search "second" before in
  check_selection first.id both;
  Alcotest.(check (list string)) "a body match keeps the open thread" [] (thread_reads same);
  let searched, reads = search "crate" before in
  check_selection second.id searched;
  Alcotest.(check (list string)) "finishing a filter asks for the new post"
    [second.id] (thread_reads reads);
  let wiki = letter "]" before in
  Alcotest.(check bool) "left Board for Wiki" true
    (Nav.equal_knowledge_tab wiki.knowledge.active_tab Nav.Knowledge_wiki);
  let wiki_filtered, _ = search "crate" wiki in
  let returned = letter "[" wiki_filtered in
  check_selection second.id returned;
  let pending, _ = search "pend" before in
  let edited = { original with title = "done"; updated_at_unix = Some 110. } in
  let after_feed = feed_reply [{ edited with extras = None }; second] in
  List.iter (fun m ->
    check_selection second.id m;
    List.iter (fun action ->
      Alcotest.(check bool) "the filtered-out post cannot be changed" true
        (Option.is_none (letter action m).inline_modal)) ["x"; "e"];
    let ready = thread (next_edition second) m |> thread edited in
    check_selection second.id ready;
    let _, _, revision, _ =
      ready |> letter "x" |> paste "finished" |> send_to second.id "node-later"
    in
    Alcotest.(check string) "the visible result owns the request" "lead" revision)
    [ thread original searched; thread original returned;
      pending |> after_feed |> thread edited;
      pending |> thread edited |> after_feed ];
  let empty, _ = search "zz" before in
  let late = thread original empty in
  Alcotest.(check (option string)) "an empty result stays empty after a late reply" None
    (Knowledge_board_store.board_detail_post_id late.knowledge)

let suites =
  [ "board_author",
    [ Alcotest.test_case "only a fresh author thread can open the form" `Quick test_who_can_open
    ; Alcotest.test_case "show and edit the same edition" `Quick test_one_edition
    ; Alcotest.test_case "keep the open post until its reader folds the chain" `Quick test_folded_post
    ; Alcotest.test_case "a filtered-out title never becomes a direct jump" `Quick test_filtered_post
    ; Alcotest.test_case "keep a stale draft and preserve the untouched body" `Quick test_edit
    ; Alcotest.test_case "close, reopen and ignore earlier replies" `Quick test_closure ] ]
