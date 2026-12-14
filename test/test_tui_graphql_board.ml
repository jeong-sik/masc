(** TUI GraphQL Board read contract tests ([Query.boardPosts] and
    [Query.boardPost]).

    Runs the exact GET paths generated from
    [lib/masc_tui/protocol/board_posts_graphql/board_posts_graphql.atd],
    [lib/masc_tui/protocol/board_post_graphql/board_post_graphql.atd], and
    [lib/masc_tui/protocol/fusion_board_post_graphql/fusion_board_post_graphql.atd]
    against the live [Masc.Graphql_api.handle_query] and decodes the server's
    answers through [Wire_knowledge.decode_board_feed],
    [Wire_knowledge.decode_board_feed_meta],
    [Wire_knowledge.decode_board_thread],
    [Wire_knowledge.decode_board_thread_meta], and
    [Wire_runtime.decode_fusion_board_evidence]. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Board = Masc.Board
module Board_dispatch = Masc.Board_dispatch
module Board_access = Masc_board_handlers.Board_access
module Clock = Masc_tui_core.Clock
module Observed = Masc_tui_core.Observed
module Wire_knowledge = Masc_tui_protocol.Wire_knowledge
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Wire_attachment = Masc_tui_protocol.Wire_attachment
module Posts_query = Masc_tui_protocol.Board_posts_graphql_query
module Post_query = Masc_tui_protocol.Board_post_graphql_query
module Fusion_query = Masc_tui_protocol.Fusion_board_post_graphql_query

let observed_at = Clock.Mono.of_ns 1_000_000_000L

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_board_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
      (match Sys.readdir path with
       | entries ->
           Array.iter
             (fun name -> remove_tree (Filename.concat path name))
             entries
       | exception Sys_error _ -> ());
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | {
      Unix.st_kind =
        Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK);
      _;
    } ->
      (try Unix.unlink path with Unix.Unix_error _ -> ())

let every_name_declared =
  Masc.Recipient_lookup.make (fun candidate ->
      Ok
        (Result.to_option
           (Board.Agent_id.parse
              (Masc.Recipient_lookup.Candidate.to_string candidate))))

let with_board_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let prev_base = Sys.getenv_opt "MASC_BASE_PATH" in
  Fun.protect
    ~finally:(fun () ->
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      (match prev_base with
       | None -> Unix.unsetenv "MASC_BASE_PATH"
       | Some v -> Unix.putenv "MASC_BASE_PATH" v);
      remove_tree base_path)
    (fun () ->
      Unix.putenv "MASC_BASE_PATH" base_path;
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None : string);
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      (match
         Board_dispatch.init_jsonl ~base_path
           ~recipient_lookup:every_name_declared ()
       with
       | Ok () -> ()
       | Error
           ( Board_dispatch.Workspace_mismatch _
           | Board_dispatch.Workspace_binding_refused _ ) ->
           Alcotest.fail "Board_dispatch.init_jsonl refused isolated workspace");
      f ~base_path ~config)

let ask_path ~config ?(board_reader = Board_access.Operator) path =
  let uri = Uri.of_string path in
  let query =
    match Uri.get_query_param uri "query" with
    | Some q -> q
    | None -> Alcotest.failf "missing query param in %s" path
  in
  let variables_json =
    match Uri.get_query_param uri "variables" with
    | Some raw -> Yojson.Safe.from_string raw
    | None -> Alcotest.failf "missing variables param in %s" path
  in
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~board_reader ~allow_mutations:false ~variables_json ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let create_post ?(author = "alice") ?(post_kind = Board.Human_post) ?visibility
    ?hearth ?meta_json ?attachment_ids ~title content =
  match
    Board_dispatch.create_post ~author ~title ~content ~post_kind ?visibility
      ?hearth ?meta_json ?attachment_ids ()
  with
  | Ok post -> Board.Post_id.to_string post.Board.id
  | Error failure ->
      Alcotest.fail (Board.Post_publication_failure.to_string failure)

let add_comment ~reader ~post_id ~author ?parent_id ?attachment_ids content =
  match
    Board_dispatch.add_comment ~reader ~post_id ~author ?parent_id
      ?attachment_ids ~content ()
  with
  | Ok comment -> Board.Comment_id.to_string comment.Board.id
  | Error err -> Alcotest.fail (Board.show_board_error err)

let put_gif_attachment ~base_path ~filename =
  let store = Attachment_store.create ~base_path in
  match
    Attachment_store.put ~origin:Attachment_store.User_upload
      ~created_by:"alice" ~retention:Attachment_store.Durable ~filename store
      ~bytes:"GIF89a\001\000\001\000\000\000\000;"
  with
  | Ok meta -> meta.Attachment_store.id
  | Error err -> Alcotest.fail (Attachment_store.put_error_to_string err)

let expect_ok label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s failed: %s" label msg

let expect_err label = function
  | Error msg -> msg
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label

let vars_of_path path =
  let uri = Uri.of_string path in
  match Uri.get_query_param uri "variables" with
  | Some raw -> Yojson.Safe.from_string raw
  | None -> Alcotest.failf "missing variables param in %s" path

let test_paths_and_get_budget () =
  Alcotest.(check string) "posts operation_name" "TuiBoardPostsQuery"
    Posts_query.operation_name;
  Alcotest.(check string) "post operation_name" "TuiBoardPostQuery"
    Post_query.operation_name;
  Alcotest.(check string) "fusion operation_name" "TuiFusionBoardPostQuery"
    Fusion_query.operation_name;
  let feed_full =
    Wire_knowledge.board_list_path ~sort_by:"discussed" ~hearth:"ops"
      ~signal_only:true ~limit:50 ~offset:10 ()
  in
  let post_full =
    Wire_knowledge.board_post_path
      ~post_id:"p-0123456789abcdef0123456789abcdef" ~comment_offset:0
      ~comment_limit:100 ()
  in
  let fusion_full =
    Wire_runtime.fusion_board_post_path
      ~post_id:"p-0123456789abcdef0123456789abcdef"
  in
  List.iter
    (fun (label, path) ->
      Alcotest.(check bool) (label ^ " uses GET /graphql?query=") true
        (String.starts_with ~prefix:"/graphql?query=" path);
      Alcotest.(check bool) (label ^ " stays well under 7500B GET limit") true
        (String.length path <= 7500))
    [ ("board_list_path", feed_full)
    ; ("board_post_path", post_full)
    ; ("fusion_board_post_path", fusion_full)
    ];
  let open Yojson.Safe.Util in
  let clamped_feed =
    Wire_knowledge.board_list_path ~sort_by:"unknown-sort" ~hearth:"   "
      ~signal_only:false ~limit:0 ~offset:(-5) ()
  in
  let v = vars_of_path clamped_feed in
  Alcotest.(check string) "unknown sort falls back to RECENT" "RECENT"
    (v |> member "sortBy" |> to_string);
  Alcotest.(check bool) "blank hearth omitted" true (v |> member "hearth" = `Null);
  Alcotest.(check bool) "signalOnly false" false
    (v |> member "signalOnly" |> to_bool);
  Alcotest.(check bool) "excludeSystem mirrors signalOnly=false" false
    (v |> member "excludeSystem" |> to_bool);
  Alcotest.(check int) "limit clamped to >= 1" 1 (v |> member "limit" |> to_int);
  Alcotest.(check int) "offset clamped to >= 0" 0
    (v |> member "offset" |> to_int);
  let clamped_post =
    Wire_knowledge.board_post_path ~post_id:"p-1" ~comment_offset:(-3)
      ~comment_limit:0 ()
  in
  let pv = vars_of_path clamped_post in
  Alcotest.(check int) "commentOffset clamped to >= 0" 0
    (pv |> member "commentOffset" |> to_int);
  Alcotest.(check int) "commentLimit clamped to >= 1" 1
    (pv |> member "commentLimit" |> to_int)

let test_live_board_posts_roundtrip () =
  with_board_workspace @@ fun ~base_path ~config ->
  let operator = Board_access.Operator in
  let att_id = put_gif_attachment ~base_path ~filename:"diagram.gif" in
  let media_meta =
    `Assoc
      [
        ( "attachments",
          `List
            [
              `Assoc
                [ ("kind", `String "audio")
                ; ("url", `String "https://example.invalid/clip.ogg")
                ; ("name", `String "standup.ogg")
                ]
            ] )
      ]
  in
  let p_root =
    create_post ~author:"alice" ~hearth:"ops" ~meta_json:media_meta
      ~attachment_ids:[ att_id ] ~title:"Release v1"
      "[flair:insight] Initial release note for @bob"
  in
  let p_next =
    create_post ~author:"alice" ~hearth:"ops" ~title:"Release v2"
      "Follow-up note"
  in
  (match
     Board_dispatch.set_closed ~post_id:p_root ~closed_by:"alice"
       ~successor:(Board.Successor p_next) ~summary:"continued in v2" ()
   with
   | Ok () -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  (match
     Board_dispatch.toggle_reaction ~reader:operator
       ~target_type:Board.Reaction_post ~target_id:p_root ~user_id:"bob"
       ~emoji:"👍"
   with
   | Ok (_ : Board_dispatch.reaction_write) -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  ignore
    (create_post ~author:"system" ~post_kind:Board.System_post ~hearth:"ops"
       ~title:"System tick" "noise"
      : string);
  let p_dm =
    create_post ~author:"alice" ~visibility:Board.Direct ~hearth:"ops"
      ~title:"Private ops DM" "Secret note for @bob"
  in
  let charlie_reader =
    Board_access.Workspace_member { actor_id = "charlie"; owned_keeper_ids = [] }
  in
  let path =
    Wire_knowledge.board_list_path ~sort_by:"recent" ~hearth:"ops"
      ~signal_only:true ~limit:10 ~offset:0 ()
  in
  let json = ask_path ~config ~board_reader:charlie_reader path in
  let feed =
    expect_ok "decode_board_feed"
      (Wire_knowledge.decode_board_feed ~observed_at json)
  in
  let meta =
    expect_ok "decode_board_feed_meta"
      (Wire_knowledge.decode_board_feed_meta json)
  in
  Alcotest.(check string) "sort_by" "recent" feed.sort_by;
  Alcotest.(check bool) "signal_only" true feed.signal_only;
  Alcotest.(check int) "2 visible signal posts (system filtered, DM hidden)" 2
    feed.count;
  Alcotest.(check bool) "Direct post hidden from outsider" false
    (List.exists
       (fun (p : Wire_knowledge.board_post) -> String.equal p.id p_dm)
       feed.posts);
  Alcotest.(check bool) "filtered_out_count >= 1" true
    (meta.filtered_out_count >= 1);
  let find_post id =
    match
      List.find_opt
        (fun (p : Wire_knowledge.board_post) -> String.equal p.id id)
        feed.posts
    with
    | Some p -> p
    | None -> Alcotest.failf "missing post %s in decoded feed" id
  in
  let root_post = find_post p_root in
  let next_post = find_post p_next in
  Alcotest.(check (option string)) "root chain root id" (Some p_root)
    root_post.succession_chain_root_id;
  Alcotest.(check (option int)) "root chain depth" (Some 0) root_post.chain_depth;
  Alcotest.(check (option string)) "next chain root id" (Some p_root)
    next_post.succession_chain_root_id;
  Alcotest.(check (option int)) "next chain depth" (Some 1) next_post.chain_depth;
  Alcotest.(check bool) "root post_kind is Human_post" true
    (root_post.post_kind = Some Wire_knowledge.Human_post);
  Alcotest.(check bool) "root author_karma observed" true
    (Option.is_some (Observed.to_option root_post.author_karma));
  Alcotest.(check int) "root attachment decoded" 1
    (List.length root_post.attachments);
  let att = List.hd root_post.attachments in
  Alcotest.(check string) "attachment id" att_id att.attachment_id;
  Alcotest.(check bool) "attachment kind image" true
    (Wire_attachment.equal_kind Wire_attachment.Kind_image att.kind);
  Alcotest.(check (option string)) "attachment origin" (Some "user_upload")
    att.origin;
  Alcotest.(check (option string)) "attachment filename" (Some "diagram.gif")
    att.filename;
  Alcotest.(check int) "typed media decoded from metaJson" 1
    (List.length root_post.typed_media);
  Alcotest.(check string) "typed media label" "standup.ogg"
    (List.hd root_post.typed_media).label;
  let ex = List.assoc p_root meta.post_extras in
  Alcotest.(check (option string)) "audience targets" (Some "@bob")
    ex.audience_label;
  Alcotest.(check (option string)) "closed_by" (Some "alice") ex.closed_by;
  Alcotest.(check (option string)) "closed_successor_id" (Some p_next)
    ex.closed_successor_id;
  Alcotest.(check bool) "flair decoded" true (Option.is_some ex.flair_label);
  Alcotest.(check (option string)) "reaction summary" (Some "+1:1")
    ex.reaction_summary

let test_live_board_post_roundtrip_and_unions () =
  with_board_workspace @@ fun ~base_path ~config ->
  let operator = Board_access.Operator in
  let att_id = put_gif_attachment ~base_path ~filename:"comment.gif" in
  let post_id =
    create_post ~author:"alice" ~hearth:"ops" ~title:"Thread root"
      "[flair:insight] Check @bob"
  in
  let c1 =
    add_comment ~reader:operator ~post_id ~author:"bob" ~attachment_ids:[ att_id ]
      "@@all first reply"
  in
  let c2 =
    add_comment ~reader:operator ~post_id ~author:"alice" ~parent_id:c1
      "second reply for @bob"
  in
  (match
     Board_dispatch.vote_comment ~reader:operator ~voter:"alice" ~comment_id:c1
       ~direction:Board.Up
   with
   | Ok (_ : int) -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  let path_page0 =
    Wire_knowledge.board_post_path ~post_id ~comment_offset:0 ~comment_limit:1 ()
  in
  let json0 = ask_path ~config ~board_reader:operator path_page0 in
  let post, comments =
    expect_ok "decode_board_thread"
      (Wire_knowledge.decode_board_thread ~observed_at json0)
  in
  let meta =
    expect_ok "decode_board_thread_meta"
      (Wire_knowledge.decode_board_thread_meta json0)
  in
  Alcotest.(check string) "post id" post_id post.id;
  Alcotest.(check (option int)) "standalone boardPost chain_depth is None" None
    post.chain_depth;
  Alcotest.(check int) "page 0 returns 1 comment" 1 (List.length comments);
  let first_comment = List.hd comments in
  Alcotest.(check string) "first comment id" c1 first_comment.id;
  Alcotest.(check int) "first comment score" 1 first_comment.score;
  Alcotest.(check int) "first comment attachment" 1
    (List.length first_comment.attachments);
  Alcotest.(check string) "meta post_id" post_id meta.post_id;
  (match meta.comment_page with
   | Some cp ->
       Alcotest.(check int) "comment_page offset" 0 cp.offset;
       Alcotest.(check int) "comment_page returned" 1 cp.returned;
       Alcotest.(check int) "comment_page total" 2 cp.total;
       Alcotest.(check (option int)) "comment_page next_offset" (Some 1)
         cp.next_offset
   | None -> Alcotest.fail "expected comment_page");
  Alcotest.(check (option string)) "first comment broadcast audience"
    (Some "@all") (List.assoc_opt c1 meta.comment_audiences);
  let path_page1 =
    Wire_knowledge.board_post_path ~post_id ~comment_offset:1 ~comment_limit:1 ()
  in
  let json1 = ask_path ~config ~board_reader:operator path_page1 in
  let _, comments1 =
    expect_ok "decode_board_thread page 1"
      (Wire_knowledge.decode_board_thread ~observed_at json1)
  in
  let second_comment = List.hd comments1 in
  Alcotest.(check string) "second comment id" c2 second_comment.id;
  Alcotest.(check (option string)) "second comment parent_id" (Some c1)
    second_comment.parent_id;

  (* Live BoardPostNotFound *)
  let missing_json =
    ask_path ~config ~board_reader:operator
      (Wire_knowledge.board_post_path ~post_id:"p-does-not-exist" ())
  in
  ignore
    (expect_err "missing post thread"
       (Wire_knowledge.decode_board_thread ~observed_at missing_json)
      : string);
  ignore
    (expect_err "missing post thread meta"
       (Wire_knowledge.decode_board_thread_meta missing_json)
      : string);

  (* Live BoardPostInvalidPage *)
  let invalid_page_json =
    ask_path ~config ~board_reader:operator
      (Wire_knowledge.board_post_path ~post_id ~comment_offset:99
         ~comment_limit:10 ())
  in
  ignore
    (expect_err "out-of-range comment page thread"
       (Wire_knowledge.decode_board_thread ~observed_at invalid_page_json)
      : string);
  ignore
    (expect_err "out-of-range comment page meta"
       (Wire_knowledge.decode_board_thread_meta invalid_page_json)
      : string)

let test_live_fusion_board_evidence_roundtrip () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let meta_json =
    `Assoc
      [
        ("question", `String "Should we ship GraphQL board reads?");
        ( "judge",
          `Assoc
            [ ("status", `String "decided")
            ; ("decision", `String "ship")
            ; ("synthesis", `String "All invariants hold")
            ] );
        ( "tool_trace",
          `Assoc
            [
              ("status", `String "complete");
              ( "events",
                `List
                  [
                    `Assoc
                      [ ("event", `String "completed")
                      ; ( "output",
                          `Assoc
                            [ ("text", `String "verified ok")
                            ; ("truncated", `Bool false)
                            ] )
                      ]
                  ] );
            ] );
      ]
  in
  let post_id =
    create_post ~author:"fusion-runner" ~meta_json ~title:"Fusion verdict"
      "Verdict body"
  in
  let json =
    ask_path ~config (Wire_runtime.fusion_board_post_path ~post_id)
  in
  let decoded =
    expect_ok "decode_fusion_board_evidence"
      (Wire_runtime.decode_fusion_board_evidence json)
  in
  Alcotest.(check string) "fusion post_id" post_id decoded.post_id;
  Alcotest.(check string) "fusion title" "Fusion verdict" decoded.title;
  Alcotest.(check string) "fusion author" "fusion-runner" decoded.author;
  Alcotest.(check string) "fusion body" "Verdict body" decoded.body;
  Alcotest.(check (option string)) "fusion question"
    (Some "Should we ship GraphQL board reads?") decoded.question;
  Alcotest.(check (option string)) "fusion judge_decision" (Some "ship")
    decoded.judge_decision;
  Alcotest.(check bool) "fusion tool_trace decoded" true
    (Option.is_some decoded.tool_trace);
  let missing_json =
    ask_path ~config
      (Wire_runtime.fusion_board_post_path ~post_id:"p-missing-fusion")
  in
  ignore
    (expect_err "missing fusion board evidence"
       (Wire_runtime.decode_fusion_board_evidence missing_json)
      : string)

let test_unreadable_and_error_envelopes_fail_closed () =
  let graphql_err =
    Yojson.Safe.from_string {|{"data":null,"errors":[{"message":"denied"}]}|}
  in
  ignore
    (expect_err "errors envelope -> decode_board_feed"
       (Wire_knowledge.decode_board_feed ~observed_at graphql_err)
      : string);
  ignore
    (expect_err "errors envelope -> decode_board_feed_meta"
       (Wire_knowledge.decode_board_feed_meta graphql_err)
      : string);
  ignore
    (expect_err "errors envelope -> decode_board_thread"
       (Wire_knowledge.decode_board_thread ~observed_at graphql_err)
      : string);
  ignore
    (expect_err "errors envelope -> decode_board_thread_meta"
       (Wire_knowledge.decode_board_thread_meta graphql_err)
      : string);
  ignore
    (expect_err "errors envelope -> decode_fusion_board_evidence"
       (Wire_runtime.decode_fusion_board_evidence graphql_err)
      : string);
  let unavailable =
    Yojson.Safe.from_string
      {|{"data":{"boardPost":{"__typename":"BoardPostUnavailable","detail":"disk error"}}}|}
  in
  ignore
    (expect_err "BoardPostUnavailable -> decode_board_thread"
       (Wire_knowledge.decode_board_thread ~observed_at unavailable)
      : string);
  ignore
    (expect_err "BoardPostUnavailable -> decode_board_thread_meta"
       (Wire_knowledge.decode_board_thread_meta unavailable)
      : string);
  ignore
    (expect_err "BoardPostUnavailable -> decode_fusion_board_evidence"
       (Wire_runtime.decode_fusion_board_evidence unavailable)
      : string);
  let bad_meta_fusion =
    Yojson.Safe.from_string
      {|{"data":{"boardPost":{"__typename":"BoardPostFound","post":{"postId":"p-1","title":"T","author":"a","body":"b","metaJson":"{not-json"}}}}|}
  in
  ignore
    (expect_err "malformed metaJson -> decode_fusion_board_evidence"
       (Wire_runtime.decode_fusion_board_evidence bad_meta_fusion)
      : string);
  let blank_post_id_feed =
    Yojson.Safe.from_string
      {|{"data":{"boardPosts":{"posts":[{"postId":"   ","author":"a","authorKarma":0,"title":"T","body":"B","postKind":"HUMAN","visibility":"PUBLIC","audience":null,"isSignal":true,"hearth":null,"pinned":false,"votes":0,"replyCount":0,"createdAt":1.0,"updatedAt":1.0,"closed":null,"flair":null,"reactions":[],"attachments":[],"metaJson":null,"successionChainRootId":null,"chainDepth":0}],"count":1,"hasMore":false,"sortBy":"RECENT","signalOnly":true,"filteredOutCount":0,"signalScanTruncated":false}}}|}
  in
  ignore
    (expect_err "blank postId -> decode_board_feed"
       (Wire_knowledge.decode_board_feed ~observed_at blank_post_id_feed)
      : string);
  let bad_kind_feed =
    Yojson.Safe.from_string
      {|{"data":{"boardPosts":{"posts":[{"postId":"p-1","author":"a","authorKarma":0,"title":"T","body":"B","postKind":"UNKNOWN_KIND","visibility":"PUBLIC","audience":null,"isSignal":true,"hearth":null,"pinned":false,"votes":0,"replyCount":0,"createdAt":1.0,"updatedAt":1.0,"closed":null,"flair":null,"reactions":[],"attachments":[],"metaJson":null,"successionChainRootId":null,"chainDepth":0}],"count":1,"hasMore":false,"sortBy":"RECENT","signalOnly":true,"filteredOutCount":0,"signalScanTruncated":false}}}|}
  in
  ignore
    (expect_err "unknown postKind -> decode_board_feed"
       (Wire_knowledge.decode_board_feed ~observed_at bad_kind_feed)
      : string)

let () =
  Alcotest.run "TUI GraphQL board reads"
    [
      ( "contract",
        [
          Alcotest.test_case "paths use GET /graphql within 7500B budget" `Quick
            test_paths_and_get_budget;
          Alcotest.test_case "live Query.boardPosts decodes feed and meta"
            `Quick test_live_board_posts_roundtrip;
          Alcotest.test_case
            "live Query.boardPost decodes thread, meta, and union errors" `Quick
            test_live_board_post_roundtrip_and_unions;
          Alcotest.test_case
            "live Query.boardPost decodes Fusion board evidence" `Quick
            test_live_fusion_board_evidence_roundtrip;
          Alcotest.test_case "errors, unavailable, and malformed answers fail closed"
            `Quick test_unreadable_and_error_envelopes_fail_closed;
        ] );
    ]
