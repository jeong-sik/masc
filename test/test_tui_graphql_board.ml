(** The TUI's Board reads and author writes against the real server.

    Each path is the one the TUI asks for, run through
    [Masc_test_graphql.handle_query], and each answer goes through
    [Wire_board]. *)

module Workspace = Masc.Workspace
module Board = Masc.Board
module Board_dispatch = Masc.Board_dispatch
module Board_access = Masc_board_handlers.Board_access
module Clock = Masc_tui_core.Clock
module Observed = Masc_tui_core.Observed
module Wire_board = Masc_tui_protocol.Wire_board
module Wire_board_mutation = Masc_tui_protocol.Wire_board_mutation
module Wire_attachment = Masc_tui_protocol.Wire_attachment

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

(* Drops the process's Board store and opens [base_path]'s files again. *)
let open_board ~base_path =
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  match
    Board_dispatch.init_jsonl ~base_path ~recipient_lookup:every_name_declared
      ()
  with
  | Ok () -> ()
  | Error
      ( Board_dispatch.Workspace_mismatch _
      | Board_dispatch.Workspace_binding_refused _ ) ->
      Alcotest.fail "Board_dispatch.init_jsonl refused isolated workspace"

(* [check] runs while one of the Board's files ends in a row that does not
   parse, so that the server has not read that file whole. *)
let while_damaged ~base_path path_of check =
  let path = path_of (Board_dispatch.backend ()) in
  let whole = In_channel.with_open_bin path In_channel.input_all in
  let reopen_with text =
    Out_channel.with_open_bin path (fun out -> output_string out text);
    open_board ~base_path
  in
  reopen_with (whole ^ "{malformed-row}\n");
  check ();
  reopen_with whole

let with_board_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      remove_tree base_path)
    (fun () ->
      Masc_test_deps.with_workspace base_path @@ fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None : string);
      open_board ~base_path;
      f ~base_path ~config)

let max_get_path_bytes = 7_500

let ask_path ~config ?(board_reader = Board_access.Operator) path =
  let uri = Uri.of_string path in
  Alcotest.(check string) "Board read endpoint" "/graphql" (Uri.path uri);
  Alcotest.(check bool) "Board request fits the GET budget" true
    (String.length path <= max_get_path_bytes);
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
    Masc_test_graphql.handle_query ~config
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

let feed ~config ?board_reader ?(sort_by = Wire_board.Sort_recent) ?hearth
    ?(signal_only = false) ?(limit = 10) () =
  Wire_board.board_list_path ~limit
    { Wire_board.Feed_filter.sort_by; hearth; signal_only }
  |> ask_path ~config ?board_reader
  |> Wire_board.decode_board_feed ~observed_at
  |> expect_ok "board feed"

let thread ~config post_id =
  Wire_board.board_post_path ~post_id
  |> ask_path ~config
  |> Wire_board.decode_board_thread ~observed_at

let close post_id ~successor =
  match
    Board_dispatch.set_closed ~post_id ~closed_by:"alice"
      ~successor:(Board.Successor successor) ~summary:"continued" ()
  with
  | Ok () -> ()
  | Error err -> Alcotest.fail (Board.show_board_error err)

let react post_id =
  match
    Board_dispatch.toggle_reaction ~reader:Board_access.Operator
      ~target_type:Board.Reaction_post ~target_id:post_id ~user_id:"bob"
      ~emoji:"👍"
  with
  | Ok (_ : Board_dispatch.reaction_write) -> ()
  | Error err -> Alcotest.fail (Board.show_board_error err)

let ids (feed : Wire_board.board_feed) =
  List.map (fun (post : Wire_board.board_post) -> post.id) feed.posts

let place (post : Wire_board.board_post) =
  Option.map
    (fun (line : Wire_board.board_line) ->
      (line.root_id, line.position, line.length))
    post.line

let places = Alcotest.(option (triple string int int))
let labels = Alcotest.(option string)

let extras (post : Wire_board.board_post) =
  match post.extras with
  | Some extras -> extras
  | None -> Alcotest.failf "post %s has no extras" post.id

let test_the_feed_is_the_readers_page () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let first = create_post ~hearth:"ops" ~title:"First" "one" in
  let second = create_post ~hearth:"ops" ~title:"Second" "two" in
  let system =
    create_post ~author:"system" ~post_kind:Board.System_post ~hearth:"ops"
      ~title:"System tick" "noise"
  in
  let direct =
    create_post ~visibility:Board.Direct ~hearth:"ops" ~title:"Private"
      "for @bob"
  in
  let elsewhere = create_post ~hearth:"lab" ~title:"Elsewhere" "three" in
  let charlie =
    Board_access.Workspace_member { actor_id = "charlie"; owned_keeper_ids = [] }
  in
  let page ?hearth ?signal_only ?limit () =
    feed ~config ~board_reader:charlie ?hearth ?signal_only ?limit ()
  in
  Alcotest.(check (list string)) "every post the reader may read"
    [ elsewhere; system; second; first ]
    (ids (page ()));
  Alcotest.(check bool) "nobody else's direct post" false
    (List.mem direct (ids (page ())));
  Alcotest.(check (list string)) "one Hearth, signal only" [ second; first ]
    (ids (page ~hearth:"ops" ~signal_only:true ()));
  let short = page ~limit:1 () in
  Alcotest.(check (list string)) "as many as asked" [ elsewhere ] (ids short);
  Alcotest.(check bool) "and there are more" true short.has_more;
  Alcotest.(check bool) "nothing after the last" false (page ()).has_more

let test_the_sort_order_selects_the_first_post () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let discussed = create_post ~hearth:"ops" ~title:"Question" "How?" in
  ignore
    (add_comment ~reader:Board_access.Operator ~post_id:discussed ~author:"bob"
       "Here is how" : string);
  let recent = create_post ~hearth:"ops" ~title:"Update" "Done" in
  let first (sort_by : Wire_board.board_sort) =
    let page = feed ~config ~sort_by ~hearth:"ops" ~signal_only:true ~limit:1 () in
    Alcotest.(check bool) "the second post is on the next page" true page.has_more;
    ids page
  in
  Alcotest.(check (list string)) "newest first" [ recent ]
    (first Wire_board.Sort_recent);
  Alcotest.(check (list string)) "most replies first" [ discussed ]
    (first Wire_board.Sort_discussed)

(* The rows that were read are listed, and the page names what was not. *)
let test_a_feed_names_what_was_not_read () =
  with_board_workspace @@ fun ~base_path ~config ->
  let reader = Board_access.Operator in
  let post_id = create_post ~title:"Note" "for everyone" in
  ignore (add_comment ~reader ~post_id ~author:"bob" "noted" : string);
  (match
     Board_dispatch.vote ~reader ~voter:"bob" ~post_id ~direction:Board.Up
   with
   | Ok (_ : int) -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  react post_id;
  let listed label unread credits =
    let page = feed ~config () in
    Alcotest.(check (list string)) (label ^ ": the rows") [ post_id ] (ids page);
    Alcotest.(check bool) label true (page.unreadable_sources = unread);
    Alcotest.(check (list (option int))) (label ^ ": author credits") [ credits ]
      (List.map (fun (row : Wire_board.board_post) ->
           Observed.to_option row.author_karma) page.posts)
  in
  listed "a whole Board" [] (Some 1);
  List.iter
    (fun (label, path_of, source, credits) ->
      while_damaged ~base_path path_of (fun () -> listed label [ source ] credits))
    [ ("posts", Board.persist_path, Wire_board.Source_posts, None)
    ; ("comments", Board.comments_path, Wire_board.Source_comments, None)
    ; ("votes", Board.vote_log_path, Wire_board.Source_votes, None)
    ; ("reactions", Board.reactions_path, Wire_board.Source_reactions, Some 1)
    ];
  while_damaged ~base_path Board.vote_log_path (fun () ->
      match expect_ok "thread" (thread ~config post_id) with
      | { author_karma = Observed.Failed _; _ },
        [ { author_karma = Observed.Failed _; _ } ] -> ()
      | _ -> Alcotest.fail "both authors' credits need a complete vote log");
  while_damaged ~base_path Board.reactions_path (fun () ->
      let post, _ = expect_ok "thread" (thread ~config post_id) in
      Alcotest.(check bool) "an open post says its reactions were not read" true
        ((extras post).reactions = Some Wire_board.Reactions_unread))

let test_a_post_brings_the_ones_it_continues () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let v1 = create_post ~title:"Release v1" "one" in
  let v2 = create_post ~title:"Release v2" "two" in
  let v3 = create_post ~title:"Release v3" "three" in
  let alone = create_post ~title:"Alone" "four" in
  close v1 ~successor:v2;
  close v2 ~successor:v3;
  let feed = feed ~config ~limit:2 () in
  Alcotest.(check (list (pair string places)))
    "each line latest first, on one row of the page"
    [ (alone, None)
    ; (v3, Some (v1, 3, 3))
    ; (v2, Some (v1, 2, 3))
    ; (v1, Some (v1, 1, 3))
    ]
    (List.map
       (fun (post : Wire_board.board_post) -> (post.id, place post))
       feed.posts);
  let opened post_id = place (fst (expect_ok "thread" (thread ~config post_id))) in
  Alcotest.check places "the last of a line knows its place"
    (Some (v1, 3, 3)) (opened v3);
  Alcotest.check places "one in the middle does not know the length" None
    (opened v2)

let test_a_post_carries_its_own_marks () =
  with_board_workspace @@ fun ~base_path ~config ->
  let attachment_id = put_gif_attachment ~base_path ~filename:"diagram.gif" in
  let entry fields = `Assoc (List.map (fun (k, v) -> (k, `String v)) fields) in
  let post_id =
    create_post ~title:"Release v1" ~attachment_ids:[ attachment_id ]
      ~meta_json:
        (`Assoc
           [ ( "attachments"
             , `List
                 [ entry
                     [ ("kind", "audio")
                     ; ("url", "https://example.invalid/clip.ogg")
                     ; ("name", "standup.ogg")
                     ]
                 ; entry
                     [ ("kind", "image")
                     ; ("url", "https://example.invalid/shot.png")
                     ]
                 ] )
           ])
      "[flair:insight] First note for @bob"
  in
  let next = create_post ~title:"Release v2" "Second note" in
  close post_id ~successor:next;
  react post_id;
  let post, _ = expect_ok "thread" (thread ~config post_id) in
  let extras = extras post in
  Alcotest.check labels "who it is for" (Some "@bob") extras.audience_label;
  Alcotest.check labels "who closed it" (Some "alice") extras.closed_by;
  Alcotest.check labels "why it closed" (Some "continued") extras.closed_summary;
  Alcotest.(check bool) "a reader cannot act as Alice" true (Option.is_none extras.author_version);
  Alcotest.check labels "for which post" (Some "Release v2")
    extras.closed_successor;
  Alcotest.(check bool) "its flair" true (Option.is_some extras.flair_label);
  Alcotest.(check bool) "its reactions" true
    (extras.reactions = Some (Wire_board.Reactions "+1:1"));
  Alcotest.(check bool) "its author's karma is known" true
    (Option.is_some (Observed.to_option post.author_karma));
  (match post.attachments with
   | [ Wire_board.Given attachment ] ->
       Alcotest.(check string) "its attachment" attachment_id
         attachment.attachment_id;
       Alcotest.(check bool) "which is an image" true
         (Wire_attachment.equal_kind Wire_attachment.Kind_image attachment.kind);
       Alcotest.check labels "with its name" (Some "diagram.gif")
         attachment.filename
   | attachments ->
       Alcotest.failf "expected one given attachment, got %d"
         (List.length attachments));
  Alcotest.(check (list string)) "only what the TUI can name as sound"
    [ "standup.ogg" ]
    (List.map
       (fun (media : Wire_board.board_typed_media) -> media.label)
       post.typed_media)

(* A file that is gone keeps its place on the post, with the reason, and the
   file beside it still comes. *)
let test_a_file_that_cannot_be_given_is_told () =
  with_board_workspace @@ fun ~base_path ~config ->
  let given_id = put_gif_attachment ~base_path ~filename:"diagram.gif" in
  let gone_id = "att_" ^ String.make 64 '0' in
  let attachment_ids = [ gone_id; given_id ] in
  let post_id = create_post ~title:"Files" ~attachment_ids "See both" in
  ignore
    (add_comment ~reader:Board_access.Operator ~post_id ~author:"bob"
       ~attachment_ids "the same files"
      : string);
  let told label = function
    | [ Wire_board.Not_given { attachment_id; detail }; Wire_board.Given given ]
      ->
        Alcotest.(check (pair string string)) label (gone_id, given_id)
          (attachment_id, given.attachment_id);
        Alcotest.(check bool) (label ^ ": the reason") true
          (String.length detail > 0)
    | attachments ->
        Alcotest.failf "%s: expected one of each, got %d attachments" label
          (List.length attachments)
  in
  let post, comments = expect_ok "thread" (thread ~config post_id) in
  told "on a post" post.attachments;
  List.iter
    (fun (comment : Wire_board.board_comment) ->
      told "on a comment" comment.attachments)
    comments;
  Alcotest.(check int) "the comment came" 1 (List.length comments)

let test_a_thread_has_its_latest_comments () =
  with_board_workspace @@ fun ~base_path ~config ->
  let attachment_id = put_gif_attachment ~base_path ~filename:"comment.gif" in
  let post_id = create_post ~title:"Thread" "Check this" in
  let reader = Board_access.Operator in
  let first =
    add_comment ~reader ~post_id ~author:"bob" ~attachment_ids:[ attachment_id ]
      "@@all first reply"
  in
  let reply =
    add_comment ~reader ~post_id ~author:"alice" ~parent_id:first "second reply"
  in
  (match
     Board_dispatch.vote_comment ~reader ~voter:"alice" ~comment_id:first
       ~direction:Board.Up
   with
   | Ok (_ : int) -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  let row (comment : Wire_board.board_comment) =
    ( (comment.id, comment.parent_id, comment.audience_label)
    , ( comment.score
      , List.map
          (fun (attachment : Wire_attachment.t) -> attachment.attachment_id)
          (Wire_board.given_attachments comment.attachments) ) )
  in
  let _, comments = expect_ok "thread" (thread ~config post_id) in
  Alcotest.(
    check
      (list
         (pair
            (triple string (option string) (option string))
            (pair int (list string)))))
    "oldest first, each with its own facts"
    [ ((first, None, Some "@all"), (1, [ attachment_id ]))
    ; ((reply, Some first, Some "@thread"), (0, []))
    ]
    (List.map row comments);
  let later =
    List.init 99 (fun i ->
        add_comment ~reader ~post_id ~author:"bob" (Printf.sprintf "note %d" i))
  in
  let post, comments = expect_ok "long thread" (thread ~config post_id) in
  Alcotest.(check (list string)) "a long thread keeps its latest comments"
    (reply :: later)
    (List.map (fun (comment : Wire_board.board_comment) -> comment.id) comments);
  Alcotest.(check int) "and says how many there are" 101 post.comment_count

let ask_body ~config ~caller ~allow_mutations body =
  let open Yojson.Safe.Util in
  let query = body |> member "query" |> to_string in
  let variables_json = body |> member "variables" in
  let response =
    Masc_test_graphql.handle_query ~config ~caller ~board_reader:Board_access.Operator
      ~allow_mutations ~variables_json ~query ()
  in
  Yojson.Safe.from_string response.body

let test_confirmed_readers () =
  with_board_workspace @@ fun ~base_path ~config ->
  let module D = Wire_board.Direct in
  let post ~allow_mutations request =
    D.post_body request
    |> ask_body ~config ~caller:(Masc_test_deps.operator_caller ()) ~allow_mutations
  in
  let check draft =
    post ~allow_mutations:false (D.Preview draft)
    |> D.decode_preview draft |> expect_ok "recipient preview"
  in
  let draft : D.draft =
    { title = "For @alice"; body = "@bob please check"; hearth = Some "ops" }
  in
  (match check { draft with body = "@@all" } with
   | D.Unavailable _ -> ()
   | D.Readers _ -> Alcotest.fail "preview accepted a broadcast");
  let checked =
    match check draft with
    | D.Unavailable detail -> Alcotest.fail detail
    | D.Readers checked -> checked
  in
  Alcotest.(check (list string)) "readers in both fields" ["alice"; "bob"] checked.targets;
  Alcotest.(check (list string)) "no post while checking" [] (ids (feed ~config ()));
  let receipt request =
    post ~allow_mutations:true request |> D.decode_receipt |> expect_ok "publication"
  in
  let published request =
    match receipt request with
    | D.Created id -> id
    | D.Refused detail | D.Unconfirmed detail -> Alcotest.fail detail
  in
  let submission = D.new_submission checked in
  (match receipt (D.Recover submission) with
   | D.Refused _ -> ()
   | D.Created _ | D.Unconfirmed _ -> Alcotest.fail "a missing receipt must be refused");
  Alcotest.(check (list string)) "a lookup never publishes" [] (ids (feed ~config ()));
  let id = published (D.Publish submission) in
  open_board ~base_path;
  Alcotest.(check string) "recovery after reopening returns the first post"
    id (published (D.Recover submission));
  (match receipt (D.Recover (D.new_submission checked)) with
   | D.Refused _ -> ()
   | D.Created _ | D.Unconfirmed _ -> Alcotest.fail "same text cannot recover another submission");
  let read actor_id =
    let board_reader = Board_access.Workspace_member { actor_id; owned_keeper_ids = [] } in
    feed ~config ~board_reader ~hearth:"ops" ()
  in
  List.iter (fun actor ->
    Alcotest.(check (list string)) "one durable post for this reader" [id] (ids (read actor)))
    ["alice"; "bob"];
  Alcotest.(check (list string)) "not a workspace post" [] (ids (read "carol"));
  let saved, _ = expect_ok "author reads back" (thread ~config id) in
  Alcotest.(check string) "same title" draft.title saved.title;
  Alcotest.(check string) "same body" draft.body saved.body

let test_writing_the_thread_we_read () =
  with_board_workspace @@ fun ~base_path ~config ->
  let operator = Masc_test_deps.operator_caller () in
  let author = Masc.Auth_gate.actor_of_principal operator.principal in
  let post_id = create_post ~author ~title:"Friday" "First count" in
  let later = create_post ~author ~title:"Saturday" "Second count" in
  let read () = expect_ok "read back" (thread ~config post_id) in
  let version post =
    match (extras post).author_version with
    | Some v -> v
    | None -> Alcotest.fail "missing revision on the author's post"
  in
  let send ?(caller = operator) rev change =
    let body = Wire_board.author_body rev change in
    let response = ask_body ~config ~caller ~allow_mutations:true body in
    expect_ok "read mutation receipt"
      (Wire_board.decode_author_change rev change response)
  in
  let saved what = function
    | Wire_board.Post_saved { unresolved_recipients = [] } -> ()
    | Wire_board.Post_refused reason -> Alcotest.failf "%s refused: %s" what reason
    | Wire_board.Post_saved_without_readback | Wire_board.Post_saved _ ->
        Alcotest.failf "%s missing post or recipient" what
  in
  let refused what = function
    | Wire_board.Post_refused _ -> ()
    | Wire_board.Post_saved_without_readback | Wire_board.Post_saved _ ->
        Alcotest.failf "%s changed the post" what
  in
  let original = version (fst (read ())) in
  let edit = Wire_board.Edit_post { title = "Friday result"; body = "Three boxes" } in
  refused "another person"
    (send ~caller:(Masc_test_deps.gate_caller "other-author") original edit);
  let comment_id =
    add_comment ~reader:Board_access.Operator ~post_id ~author:"bob" "Checked"
  in
  saved "a comment does not stale the body" (send original edit);
  let edited, _ = read () in
  Alcotest.(check (pair string string)) "title and body"
    ("Friday result", "Three boxes") (edited.title, edited.body);
  let close successor =
    Wire_board.Close_post { summary = "Counted"; successor }
  in
  refused "close a previous edition" (send original (close None));
  refused "self link" (send (version edited) (close (Some post_id)));
  saved "close" (send (version edited) (close (Some later)));
  let closed = extras (fst (read ())) in
  Alcotest.(check (pair (option string) (option string))) "summary and successor"
    (Some "Counted", Some "Saturday") (closed.closed_summary, closed.closed_successor);
  saved "reopen" (send (version (fst (read ()))) Wire_board.Reopen_post);
  open_board ~base_path;
  refused "stale close after reopening and reloading" (send (version edited) (close None));
  let current, replies = read () in
  Alcotest.(check string) "same public post number" post_id current.id;
  Alcotest.(check (option string)) "still open" None (extras current).closed_by;
  Alcotest.(check (list string)) "same comments" [ comment_id ]
    (List.map (fun (reply : Wire_board.board_comment) -> reply.id) replies)

let test_board_write_receipts () =
  let target = { Wire_board.node_id = "first"; revision = "opened" } in
  let edit id =
    let data = `Assoc [ "editBoardPost",
        `Assoc [ "__typename", `String "BoardPostEdited"; "post", `Assoc [ "id", `String id ];
                 "unresolvedRecipients", `List [ `String "missing" ] ] ] in
    Wire_board.decode_author_change target
      (Wire_board.Edit_post { title = "Count"; body = "Total" }) (`Assoc [ "data", data ])
  in
  let reopen entry =
    let data = `Assoc [ "reopenBoardPost",
        `Assoc [ "__typename", `String "BoardEntryWritten"; "entry", entry ] ] in
    Wire_board.decode_author_change target Wire_board.Reopen_post (`Assoc [ "data", data ])
  in
  Alcotest.(check bool) "a failed notification does not undo the edit" true
    (edit target.node_id = Ok (Wire_board.Post_saved { unresolved_recipients = ["missing"] }));
  Alcotest.(check bool) "do not retry a committed change with no readback" true
    (reopen `Null = Ok Wire_board.Post_saved_without_readback);
  List.iter (fun result ->
    Alcotest.(check bool) "another post cannot confirm this submission" true (Result.is_error result))
    [edit "other"; reopen (`Assoc ["id", `String "other"])]

let test_a_thread_that_is_not_there_is_an_error () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  ignore
    (expect_err "a post that does not exist" (thread ~config "p-missing")
      : string);
  let refused name json =
    ignore
      (expect_err name
         (Wire_board.decode_board_thread ~observed_at
            (Yojson.Safe.from_string json))
        : string)
  in
  refused "a post that cannot be read"
    {|{"data":{"boardPost":{"__typename":"BoardPostUnavailable","detail":"disk error"}}}|};
  refused "a refused request" {|{"data":null,"errors":[{"message":"denied"}]}|}

let test_pin_and_delete_roundtrip () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let operator = Masc_test_deps.operator_caller () in
  let author = Masc.Auth_gate.actor_of_principal operator.principal in
  let post_id = create_post ~author ~title:"Pin and delete" "roundtrip body" in
  let feed_post =
    match (feed ~config ()).posts with
    | [ p ] -> p
    | [] | _ :: _ :: _ -> Alcotest.fail "expected one post in feed"
  in
  let thread_post, _ = expect_ok "read thread" (thread ~config post_id) in
  Alcotest.(check bool) "feed exposes opaque GraphQL node_id" true
    (String.length feed_post.node_id > 0);
  Alcotest.(check string) "feed and thread expose the same node_id"
    feed_post.node_id thread_post.node_id;
  let node_id = thread_post.node_id in
  let send_pin pinned =
    Wire_board.pin_body ~node_id ~pinned
    |> ask_body ~config ~caller:operator ~allow_mutations:true
    |> Wire_board_mutation.pin ~post_id ~node_id ~pinned
    |> expect_ok "decode setBoardPostPinned"
  in
  Alcotest.(check bool) "pin confirms" true
    (send_pin true = Wire_board_mutation.Pin_confirmed);
  let pinned_post, _ = expect_ok "read pinned thread" (thread ~config post_id) in
  Alcotest.(check bool) "post is pinned" true pinned_post.pinned;
  Alcotest.(check bool) "unpin confirms" true
    (send_pin false = Wire_board_mutation.Pin_confirmed);
  let unpinned_post, _ =
    expect_ok "read unpinned thread" (thread ~config post_id)
  in
  Alcotest.(check bool) "post is unpinned" false unpinned_post.pinned;
  let send_delete () =
    Wire_board.delete_body ~node_id
    |> ask_body ~config ~caller:operator ~allow_mutations:true
    |> Wire_board_mutation.delete ~node_id
    |> expect_ok "decode deleteBoardPost"
  in
  Alcotest.(check bool) "delete confirms durable deletion" true
    (send_delete ()
     = Wire_board_mutation.Delete_outcome Wire_board_mutation.Deleted);
  Alcotest.(check (list string)) "deleted post leaves the feed" []
    (ids (feed ~config ()));
  Alcotest.(check bool) "deleting the same post again is refused" true
    (match send_delete () with
     | Wire_board_mutation.Delete_refused _ -> true
     | Wire_board_mutation.Delete_outcome _ -> false);
  Alcotest.(check bool) "pinning a deleted post is refused" true
    (match send_pin true with
     | Wire_board_mutation.Pin_refused _ -> true
     | Wire_board_mutation.Pin_confirmed -> false)

let () =
  let quick name test = Alcotest.test_case name `Quick test in
  Alcotest.run "TUI Board"
    [ ( "feed"
      , [ quick "the page a reader asked for" test_the_feed_is_the_readers_page
        ; quick "the sort order selects the first post"
            test_the_sort_order_selects_the_first_post
        ; quick "a post brings the ones it continues"
            test_a_post_brings_the_ones_it_continues
        ; quick "a feed names what was not read"
            test_a_feed_names_what_was_not_read
        ] )
    ; ( "thread"
      , [ quick "a post carries its own marks" test_a_post_carries_its_own_marks
        ; quick "a file that cannot be given is told"
            test_a_file_that_cannot_be_given_is_told
        ; quick "the latest comments" test_a_thread_has_its_latest_comments
        ; quick "confirm readers before sending a Direct post" test_confirmed_readers
        ; quick "author write round trip and stale closure" test_writing_the_thread_we_read
        ; quick "partial and mismatched write receipts" test_board_write_receipts
        ; quick "pin and delete mutation round trip" test_pin_and_delete_roundtrip
        ; quick "a thread that is not there"
            test_a_thread_that_is_not_there_is_an_error
        ] )
    ]
