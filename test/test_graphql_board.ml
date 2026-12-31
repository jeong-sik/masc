(** What each reader gets of the Board over GraphQL: its lists page by page,
    one post with its thread, its Nodes, and the object each write changed. *)

module Graphql_node_ref = Masc.Graphql_node_ref
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate
module Board = Masc.Board
module Board_dispatch = Masc.Board_dispatch
module Board_access = Masc_board_handlers.Board_access
module Memory = Masc.Keeper_memory_os_types
module Memory_store = Masc.Keeper_memory_os_current

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_board_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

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

let id_or_fail label = function
  | Ok v -> v
  | Error (err : Authz_id.error) ->
      Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let make_worker_caller ?(actor = "user-board-1") ~narrowing () : Auth_gate.authenticated =
  let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string actor) in
  let session_id =
    id_or_fail "session_id" (Authz_types.Session_id.of_string "sess-board-1")
  in
  {
    principal = Authz_types.Principal.Human user_id;
    binding = Auth_gate.Session session_id;
    pat_binding = Authz_types.Pat_binding.Not_pat;
    role = Masc_domain.Worker;
    narrowing;
  }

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

(* Leaves a row that does not parse in one of the Board's files and opens the
   Board again, so that the store has not read that file whole. *)
let damage_file ~base_path path_of =
  Out_channel.with_open_gen
    [ Open_append; Open_binary ] 0o600
    (path_of (Board_dispatch.backend ()))
    (fun out -> output_string out "{malformed-row}\n");
  open_board ~base_path

(* [check] runs while only this file is damaged. The Board is whole again
   afterwards. *)
let while_damaged ~base_path path_of check =
  let path = path_of (Board_dispatch.backend ()) in
  let whole = In_channel.with_open_bin path In_channel.input_all in
  damage_file ~base_path path_of;
  check ();
  Out_channel.with_open_bin path (fun out -> output_string out whole);
  open_board ~base_path

let with_board_workspace_env f =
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
      ignore (Workspace.init config ~agent_name:None);
      open_board ~base_path;
      f ~env ~base_path ~config)

let with_board_workspace f = with_board_workspace_env (fun ~env:_ -> f)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?board_reader ?reads_attachment ?reads_keeper query =
  let response =
    Masc_test_graphql.handle_query ~config ~caller ?board_reader ?reads_attachment
      ?reads_keeper ~query ()
  in
  (match response.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400 Bad Request: %s"
         response.body);
  Yojson.Safe.from_string response.body

let create_post ?(author = "author-a") ?(post_kind = Board.Human_post)
    ?visibility ?hearth ?meta_json ~title content =
  match
    Board_dispatch.create_post ~author ~title ~content ~post_kind ?visibility
      ?hearth ?meta_json ()
  with
  | Ok post -> Board.Post_id.to_string post.Board.id
  | Error failure ->
      Alcotest.fail (Board.Post_publication_failure.to_string failure)

let add_comment ~reader ~post_id ~author ?parent_id content =
  match
    Board_dispatch.add_comment ~reader ~post_id ~author ?parent_id ~content ()
  with
  | Ok comment -> Board.Comment_id.to_string comment.Board.id
  | Error err -> Alcotest.fail (Board.show_board_error err)

let ok = function
  | Ok value -> value
  | Error err -> Alcotest.fail (Board.show_board_error err)

(* A member of the workspace, with the actor name [user-board-1]. *)
let a_worker () = make_worker_caller ~narrowing:Auth.Unnarrowed ()

(* The callers every Board field refuses, whatever Board reader the request
   carries: a Player, a Service and a caller whose permission set has no
   read. *)
let refused_callers () =
  let worker = a_worker () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let service =
    {
      worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id"
             (Authz_types.Service_id.of_string "svc-board-1"));
    }
  in
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-board-no-read")
  in
  let narrowed_no_read =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "no-read";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanVote ];
           })
      ()
  in
  [ ("Player", player)
  ; ("Service", service)
  ; ("narrowed worker", narrowed_no_read)
  ]

(* A workspace member who owns no Keeper. *)
let member_reader actor_id =
  Board_access.Workspace_member { actor_id; owned_keeper_ids = [] }

let error_messages response =
  let open Yojson.Safe.Util in
  match member "errors" response with
  | `Null -> []
  | errors ->
      to_list errors |> List.map (fun e -> e |> member "message" |> to_string)

(* [field] of the answer to a request that nothing in it refuses. *)
let ask ~config ?(caller = a_worker ()) ?(board_reader = Board_access.Operator)
    query field =
  let response = exec_ok ~config ~caller ~board_reader query in
  Alcotest.(check (list string)) "no error" [] (error_messages response);
  Yojson.Safe.Util.(response |> member "data" |> member field)

let refusal ~config ?(caller = a_worker ()) query =
  match
    error_messages
      (exec_ok ~config ~caller ~board_reader:Board_access.Operator query)
  with
  | [ message ] -> message
  | messages ->
      Alcotest.failf "one refusal, got %d" (List.length messages)

let text field json = Yojson.Safe.Util.(json |> member field |> to_string)
let number field json = Yojson.Safe.Util.(json |> member field |> to_int)
let flag field json = Yojson.Safe.Util.(json |> member field |> to_bool)
let rows field json = Yojson.Safe.Util.(json |> member field |> to_list)
let texts field json = List.map (text field) json

let nodes connection =
  List.map (Yojson.Safe.Util.member "node") (rows "edges" connection)

let page_info connection = Yojson.Safe.Util.member "pageInfo" connection

(* How often a query waits for the Board's write lock. *)
let lock_waits query =
  let module Hooks = Masc_board_handlers.Board_metrics_hooks in
  let quiet : Hooks.observer =
    { observe_persist_lock_acquire_sec = ignore
    ; observe_persist_lock_held_sec = ignore
    ; inc_dispatch_flusher_start_outcome = (fun () -> ())
    }
  in
  let taken = ref 0 in
  Hooks.set_observer
    { quiet with observe_persist_lock_held_sec = (fun _ -> incr taken) };
  Fun.protect
    ~finally:(fun () -> Hooks.set_observer quiet)
    (fun () -> ignore (query () : Yojson.Safe.t));
  !taken

let create_sub_board ~slug ~access =
  match
    Board_dispatch.create_sub_board ~reader:Board_access.Operator ~slug
      ~name:(String.capitalize_ascii slug) ~description:(slug ^ " desc")
      ~owner:"owner-a" ~members:[ "member-b" ] ~access ()
  with
  | Ok sub_board -> sub_board.Board.id
  | Error err -> Alcotest.fail (Board.show_board_error err)

(* [node(id:)] for an object of the type [on]. The answer picks [__typename],
   then [fields]. *)
let read_node ~config ~caller ?board_reader ?reads_attachment ~on ~fields node_ref =
  exec_ok ~config ~caller ?board_reader ?reads_attachment
    (Printf.sprintf "{ node(id: %S) { __typename ... on %s { %s } } }"
       (Graphql_node_ref.encode node_ref) on fields)

let node_of response =
  Yojson.Safe.Util.(response |> member "data" |> member "node")

let sub_board_fields = "id slug name description postCount"

let sub_boards_query =
  Printf.sprintf
    "{ boardSubBoards { __typename ... on BoardSubBoardsReady { subBoards { \
     __typename %s } } ... on BoardSubBoardsUnavailable { detail } } }"
    sub_board_fields

(* [node(id:)] gives the sub-board [boardSubBoards] lists for the same reader,
   down to a post count without the Direct posts that reader cannot see
   (RFC every-entity-is-a-node §3.1 point 4). *)
let test_sub_board_node_is_the_listed_sub_board () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let worker = a_worker () in
  let general = create_sub_board ~slug:"general" ~access:Board.Open in
  let secret = create_sub_board ~slug:"secret-room" ~access:Board.Members_only in
  ignore (create_post ~hearth:"general" ~title:"Public note" "visible to all");
  ignore
    (create_post ~author:"member-b" ~visibility:Board.Direct
       ~hearth:"secret-room" ~title:"Private note" "for @bob only");
  let read_sub_board board_reader id =
    read_node ~config ~caller:worker ~board_reader ~on:"BoardSubBoard"
      ~fields:sub_board_fields
      (Graphql_node_ref.Board (Graphql_node_ref.Sub_board id))
  in
  let secret_count reader =
    let rows =
      exec_ok ~config ~caller:worker ~board_reader:reader sub_boards_query
      |> member "data" |> member "boardSubBoards" |> member "subBoards"
      |> to_list
    in
    let row_of id =
      List.find
        (fun row ->
          String.equal
            (row |> member "id" |> to_string)
            (Graphql_node_ref.encode
               (Graphql_node_ref.Board (Graphql_node_ref.Sub_board id))))
        rows
    in
    List.iter
      (fun id ->
        let response = read_sub_board reader id in
        Alcotest.(check (list string)) "no error" [] (error_messages response);
        Alcotest.(check string)
          "node gives the listed row"
          (Yojson.Safe.to_string (row_of id))
          (Yojson.Safe.to_string (node_of response)))
      [ general; secret ];
    row_of secret |> member "postCount" |> to_int
  in
  Alcotest.(check int) "an outsider's count leaves the Direct post out" 0
    (secret_count (member_reader "charlie"));
  Alcotest.(check int) "the addressed reader's count has it" 1
    (secret_count (member_reader "bob"));
  let by_slug =
    match Board.Sub_board_id.of_string "general" with
    | Ok id -> read_sub_board Board_access.Operator id
    | Error err -> Alcotest.fail (Board.show_board_error err)
  in
  Alcotest.(check (list string)) "a slug is no error" [] (error_messages by_slug);
  Alcotest.(check bool) "a slug is not a second id" true
    (node_of by_slug = `Null);
  damage_file ~base_path Board.sub_boards_path;
  let detail =
    exec_ok ~config ~caller:worker ~board_reader:Board_access.Operator
      sub_boards_query
    |> member "data" |> member "boardSubBoards" |> member "detail" |> to_string
  in
  let unreadable = read_sub_board Board_access.Operator general in
  Alcotest.(check (list string)) "node names the failure the root names"
    [ detail ] (error_messages unreadable);
  Alcotest.(check bool) "an unread sub-board is null" true
    (node_of unreadable = `Null)

let post_node_ref post_id =
  match Board.Post_id.of_string post_id with
  | Ok id -> Graphql_node_ref.Board (Graphql_node_ref.Post id)
  | Error err -> Alcotest.fail (Board.show_board_error err)

let audience_fields =
  "audience { __typename ... on BoardAudienceTargets { targets } }"

let entry_fields =
  "authorKarma unreadableKarmaSources votes currentVote reactions { emoji count \
   reacted } supportedReactionEmojis"

(* Every field of [BoardPost] but [comment]. *)
let post_fields =
  "id postId author title body flair { name emoji label } postKind \
   visibility "
  ^ audience_fields
  ^ " origin { turnRef } hearth pinned createdAt createdAtIso updatedAt \
     updatedAtIso closed { closedBy summary } predecessors { postId } \
     predecessorCount successor { postId } attachments { __typename } \
     attachmentCount media { __typename } replyCount \
     comments(last: 2) { edges { cursor node { commentId } } pageInfo { \
     hasPreviousPage } } "
  ^ entry_fields

let read_post_root ~config ?caller ~board_reader ~fields post_id =
  ask ~config ?caller ~board_reader
    (Printf.sprintf
       "{ boardPost(id: %S) { __typename ... on BoardPost { %s } ... on \
        BoardPostUnavailable { detail } } }"
       post_id fields)
    "boardPost"

let close ~successor post_id =
  ok
    (Board_dispatch.set_closed ~post_id ~closed_by:"alice"
       ~successor:(Board.Successor successor) ~summary:"continued" ())

let pool_jobs name =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane ->
    lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.equal name (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

let graphql_pool_jobs () = pool_jobs "Graphql_api.execute"

(* The roots read the Board, and a row reads its reactions, the karma and the
   chains when a field asks for them. All of it is one job on a worker. *)
let test_a_board_query_is_answered_on_a_worker () =
  with_board_workspace_env @@ fun ~env ~base_path:_ ~config ->
  let (_ : Board.Sub_board_id.t) = create_sub_board ~slug:"ops" ~access:Board.Open in
  let post_id = create_post ~author:"alice" ~hearth:"ops" ~title:"Plan" "Hello @bob" in
  let (_ : string) =
    add_comment ~reader:Board_access.Operator ~post_id ~author:"bob" "a reply"
  in
  let query =
    Printf.sprintf
      "{ boardSubBoards { ... on BoardSubBoardsReady { subBoards { slug postCount } } } \
         boardHearths { name count } \
         boardPosts(first: 10, sortBy: RECENT) { edges { node { %s } } } \
         boardPost(id: %S) { ... on BoardPost { %s thread: comments(first: 10) { \
         edges { node { content reactions { emoji } } } } } } }"
      post_fields post_id post_fields
  in
  let answer () =
    let json = exec_ok ~config query in
    Alcotest.(check (list string)) "no error" [] (error_messages json);
    Yojson.Safe.to_string json
  in
  let expected = answer () in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let jobs = graphql_pool_jobs () in
  Alcotest.(check string) "a worker gives the same answer" expected (answer ());
  Alcotest.(check int) "in one job" 1 (graphql_pool_jobs () - jobs)

(* [boardPosts], [boardPost] and [node(id:)] give one post the same values.
   The post has a vote and a reaction of the caller and continues another, so
   those values are not the ones a post without them has
   (RFC every-entity-is-a-node §3.1 point 4). *)
let test_post_node_is_the_listed_post () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let worker = a_worker () in
  let operator = Board_access.Operator in
  let bob = member_reader "bob" in
  let first = create_post ~author:"alice" ~title:"Plan v1" "first" in
  let post_id =
    create_post ~author:"alice" ~hearth:"ops" ~title:"Plan v2"
      "[flair:insight] Hello @bob"
  in
  let direct =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Private"
      "for @bob only"
  in
  close first ~successor:post_id;
  ignore (add_comment ~reader:operator ~post_id ~author:"bob" "a reply");
  ignore
    (ok
       (Board_dispatch.vote ~reader:operator ~voter:"user-board-1" ~post_id
          ~direction:Board.Up)
      : int);
  ignore
    (ok
       (Board_dispatch.toggle_reaction ~reader:operator
          ~target_type:Board.Reaction_post ~target_id:post_id
          ~user_id:"user-board-1" ~emoji:"👍")
      : Board_dispatch.reaction_write);
  let read ?(fields = post_fields) board_reader id =
    read_node ~config ~caller:worker ~board_reader ~on:"BoardPost" ~fields
      (post_node_ref id)
  in
  let listed =
    ask ~config ~board_reader:bob
      (Printf.sprintf
         "{ boardPosts(first: 3, sortBy: RECENT) { edges { node { __typename \
          %s } } } }"
         post_fields)
      "boardPosts"
    |> nodes
  in
  Alcotest.(check int) "bob is listed every post" 3 (List.length listed);
  List.iter
    (fun row ->
      let id = text "postId" row in
      let response = read bob id in
      Alcotest.(check (list string)) "no error" [] (error_messages response);
      Alcotest.(check string) "node gives the listed row"
        (Yojson.Safe.to_string row)
        (Yojson.Safe.to_string (node_of response));
      Alcotest.(check string) "boardPost gives the listed row"
        (Yojson.Safe.to_string row)
        (Yojson.Safe.to_string
           (read_post_root ~config ~board_reader:bob ~fields:post_fields id)))
    listed;
  let waits ~first fields =
    lock_waits (fun () ->
        ask ~config ~board_reader:bob
          (Printf.sprintf
             "{ boardPosts(first: %d, sortBy: RECENT) { edges { node { %s } } } }"
             first fields)
          "boardPosts")
  in
  let plain = waits ~first:3 "postId title body author replyCount" in
  Alcotest.(check int) "votes take the write lock once for the page" (plain + 1)
    (waits ~first:3 "currentVote");
  Alcotest.(check int) "and once for a page of one post" (plain + 1)
    (waits ~first:1 "currentVote");
  Alcotest.(check int) "reactions take it once for the page" (plain + 1)
    (waits ~first:3 "reactions { emoji }");
  let node = node_of (read bob post_id) in
  Alcotest.(check string) "the caller's vote" "UP" (text "currentVote" node);
  Alcotest.(check (list bool)) "the caller's reaction" [ true ]
    (List.map (flag "reacted") (rows "reactions" node));
  Alcotest.(check int) "the author's karma" 1 (number "authorKarma" node);
  Alcotest.(check int) "the reply" 1 (number "replyCount" node);
  Alcotest.(check string) "the flair" "insight"
    (text "name" (member "flair" node));
  Alcotest.(check (list string)) "whom it names" [ "bob" ]
    (rows "targets" (member "audience" node) |> List.map to_string);
  Alcotest.(check (pair (list string) int)) "the post it continues" ([ first ], 1)
    (texts "postId" (rows "predecessors" node), number "predecessorCount" node);
  let hidden = read (member_reader "charlie") direct in
  Alcotest.(check (list string)) "a hidden Direct post is no error" []
    (error_messages hidden);
  Alcotest.(check bool) "a hidden Direct post is null" true
    (node_of hidden = `Null);
  let root_detail () =
    let root =
      read_post_root ~config ~board_reader:operator ~fields:"id" post_id
    in
    Alcotest.(check string) "boardPost is unavailable" "BoardPostUnavailable"
      (text "__typename" root);
    text "detail" root
  in
  damage_file ~base_path Board.comments_path;
  Alcotest.(check string) "a post needs no comments" post_id
    (text "postId" (node_of (read ~fields:"postId" operator post_id)));
  Alcotest.(check (list string)) "its thread names the failure boardPost names"
    [ root_detail () ]
    (error_messages
       (read ~fields:"comments(last: 1) { edges { cursor } }" operator post_id));
  damage_file ~base_path Board.persist_path;
  let unreadable = read operator post_id in
  Alcotest.(check (list string)) "node names the failure boardPost names"
    [ root_detail () ] (error_messages unreadable);
  Alcotest.(check bool) "an unread post is null" true
    (node_of unreadable = `Null)

(* A post that somebody voted on, reacted to and commented on, so that each of
   the Board's files has a row. *)
let post_with_everything () =
  let reader = Board_access.Operator in
  let post_id = create_post ~title:"Note" "for everyone" in
  ignore (add_comment ~reader ~post_id ~author:"bob" "noted" : string);
  ignore
    (ok
       (Board_dispatch.vote ~reader ~voter:"user-board-1" ~post_id
          ~direction:Board.Up)
      : int);
  ignore
    (ok
       (Board_dispatch.toggle_reaction ~reader
          ~target_type:Board.Reaction_post ~target_id:post_id
          ~user_id:"user-board-1" ~emoji:"👍")
      : Board_dispatch.reaction_write);
  post_id

(* Votes that were not all read are not "no vote", and so with reactions. *)
let test_unread_marks_are_null () =
  with_board_workspace @@ fun ~base_path ~config ->
  let post_id = post_with_everything () in
  let quiet = create_post ~title:"Quiet" "nobody voted" in
  let mark field id =
    read_post_root ~config ~board_reader:Board_access.Operator
      ~fields:"currentVote reactions { emoji }" id
    |> Yojson.Safe.Util.member field
  in
  Alcotest.(check string) "no vote has its own word" "NONE"
    (Yojson.Safe.Util.to_string (mark "currentVote" quiet));
  List.iter
    (fun (path_of, unread, whole) ->
      while_damaged ~base_path path_of (fun () ->
          Alcotest.(check (pair bool bool)) (unread ^ " alone") (true, false)
            (mark unread post_id = `Null, mark whole post_id = `Null)))
    [ (Board.vote_log_path, "currentVote", "reactions")
    ; (Board.reactions_path, "reactions", "currentVote")
    ]

let comment_node_ref comment_id =
  Graphql_node_ref.Board
    (Graphql_node_ref.Comment (ok (Board.Comment_id.of_string comment_id)))

let test_author_karma_for_each_reader () =
  with_board_workspace @@ fun ~base_path ~config ->
  let reader = Board_access.Operator in
  let post_id = create_post ~author:"alice" ~title:"Plan" "everyone" in
  let parent = add_comment ~reader ~post_id ~author:"bob" "first" in
  let reply =
    add_comment ~reader ~post_id ~parent_id:parent ~author:"alice" "second"
  in
  let direct =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Private"
      "for @bob only"
  in
  let private_reply = add_comment ~reader ~post_id:direct ~author:"bob" "private" in
  let vote comment_id direction =
    ignore (ok (Board_dispatch.vote_comment ~reader ~voter:"alice"
                  ~comment_id ~direction) : int)
  in
  ignore (ok (Board_dispatch.vote ~reader ~post_id ~voter:"bob"
                ~direction:Board.Up) : int);
  vote parent Board.Up;
  vote private_reply Board.Up;
  let check label actor ~bob ~alice ~score =
    let board_reader = member_reader actor in
    let response =
      read_node ~config ~caller:(a_worker ()) ~board_reader ~on:"BoardComment"
        ~fields:"authorKarma unreadableKarmaSources \
                 post { authorKarma unreadableKarmaSources } \
                 parent { votes authorKarma unreadableKarmaSources }"
        (comment_node_ref reply)
    in
    Alcotest.(check (list string)) label [] (error_messages response);
    let row = node_of response in
    let check_karma name expected row =
      let credits = number "authorKarma" row in
      let unread = List.map Yojson.Safe.Util.to_string (rows "unreadableKarmaSources" row) in
      let what = label ^ " " ^ name in
      match expected with
      | Some total ->
          Alcotest.(check (list string)) what [] unread;
          Alcotest.(check int) what total credits
      | None -> Alcotest.(check (list string)) what [ "VOTES" ] unread
    in
    check_karma "reply author" alice row;
    check_karma "post author" alice (Yojson.Safe.Util.member "post" row);
    let root = Yojson.Safe.Util.member "parent" row in
    check_karma "comment-only author" bob root;
    Option.iter (fun expected ->
        Alcotest.(check int) "votes on this comment alone" expected
          (number "votes" root)) score;
    let post =
      read_post_root ~config ~board_reader ~fields:
        "comments(first: 2) { edges { node { authorKarma unreadableKarmaSources } } }"
        post_id
    in
    match nodes (Yojson.Safe.Util.member "comments" post) with
    | [ first; second ] ->
        check_karma "parent in the thread" bob first;
        check_karma "reply in the thread" alice second
    | _ -> Alcotest.fail "the open post has two comments"
  in
  check "recipient" "bob" ~bob:(Some 2) ~alice:(Some 1) ~score:(Some 1);
  check "outsider" "charlie" ~bob:(Some 1) ~alice:(Some 1) ~score:(Some 1);
  vote parent Board.Down;
  check "changed vote" "charlie" ~bob:(Some 0) ~alice:(Some 1) ~score:(Some (-1));
  check "private credit remains" "bob" ~bob:(Some 1) ~alice:(Some 1) ~score:(Some (-1));
  while_damaged ~base_path Board.vote_log_path (fun () ->
      check "incomplete votes" "bob" ~bob:None ~alice:None ~score:None)

(* Every field of [BoardComment]. *)
let comment_fields =
  "id commentId post { postId } parent { commentId } ancestors { commentId } \
   author content "
  ^ audience_fields
  ^ " createdAt createdAtIso attachments { __typename } " ^ entry_fields

(* [node(id:)] gives a comment as its post's thread does, and only to a reader
   of that post (RFC every-entity-is-a-node §3.1 point 4). *)
let test_comment_node_is_the_thread_comment () =
  with_board_workspace @@ fun ~base_path ~config ->
  let worker = a_worker () in
  let operator = Board_access.Operator in
  let bob = member_reader "bob" in
  let read board_reader id =
    read_node ~config ~caller:worker ~board_reader ~on:"BoardComment"
      ~fields:comment_fields (comment_node_ref id)
  in
  let direct =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Private"
      "for @bob only"
  in
  let root = add_comment ~reader:operator ~post_id:direct ~author:"bob" "root" in
  let reply =
    add_comment ~reader:operator ~post_id:direct ~author:"alice"
      ~parent_id:root "a reply to @bob"
  in
  ignore
    (ok
       (Board_dispatch.vote_comment ~reader:operator ~voter:"user-board-1"
          ~comment_id:reply ~direction:Board.Down)
      : int);
  ignore
    (ok
       (Board_dispatch.toggle_reaction ~reader:operator
          ~target_type:Board.Reaction_comment ~target_id:reply
          ~user_id:"user-board-1" ~emoji:"👍")
      : Board_dispatch.reaction_write);
  let thread =
    read_post_root ~config ~board_reader:bob
      ~fields:
        (Printf.sprintf
           "comments(first: 10) { edges { node { __typename %s } } }"
           comment_fields)
      direct
    |> Yojson.Safe.Util.member "comments"
    |> nodes
  in
  Alcotest.(check (list string)) "the thread has both comments" [ root; reply ]
    (texts "commentId" thread);
  List.iter
    (fun row ->
      let id = text "commentId" row in
      let response = read bob id in
      Alcotest.(check (list string)) "no error" [] (error_messages response);
      Alcotest.(check string) "node gives the thread's row"
        (Yojson.Safe.to_string row)
        (Yojson.Safe.to_string (node_of response));
      Alcotest.(check string) "comment(id:) gives the thread's row"
        (Yojson.Safe.to_string row)
        (Yojson.Safe.to_string
           (read_post_root ~config ~board_reader:bob
              ~fields:
                (Printf.sprintf "comment(id: %S) { __typename %s }" id
                   comment_fields)
              direct
           |> Yojson.Safe.Util.member "comment")))
    thread;
  let node = node_of (read bob reply) in
  Alcotest.(check string) "the caller's vote" "DOWN" (text "currentVote" node);
  Alcotest.(check (list bool)) "the caller's reaction" [ true ]
    (List.map (flag "reacted") (rows "reactions" node));
  let is_absent label response =
    Alcotest.(check (list string)) (label ^ ": no error") []
      (error_messages response);
    Alcotest.(check bool) (label ^ ": null") true (node_of response = `Null)
  in
  is_absent "a comment on a hidden Direct post" (read (member_reader "charlie") reply);
  let kept = create_post ~title:"Kept" "stays" in
  let kept_comment = add_comment ~reader:operator ~post_id:kept ~author:"bob" "kept" in
  (match
     ok
       (Board_dispatch.delete_post ~authorization:Board.Operator_deletion
          ~post_id:direct)
   with
   | Board.Durable_deletion -> ()
   | Board.Deletion_decision_pending detail
   | Board.Deletion_persistence_pending detail ->
       Alcotest.fail detail);
  is_absent "a comment deleted with its post" (read bob reply);
  let fails_as_boardPost_does () =
    let detail =
      text "detail"
        (read_post_root ~config ~board_reader:operator ~fields:"id" kept)
    in
    List.iter
      (fun (label, comment_id) ->
        let response = read operator comment_id in
        Alcotest.(check (list string))
          (label ^ ": node names the failure boardPost names")
          [ detail ] (error_messages response);
        Alcotest.(check bool) (label ^ ": null") true
          (node_of response = `Null))
      [ ("a comment", kept_comment)
      ; ( "an id that names no comment"
        , Board.Comment_id.to_string (Board.Comment_id.generate ()) )
      ]
  in
  while_damaged ~base_path Board.persist_path fails_as_boardPost_does;
  while_damaged ~base_path Board.comments_path fails_as_boardPost_does;
  Alcotest.(check string) "the comment reads again once both files are whole"
    kept_comment
    (text "commentId" (node_of (read operator kept_comment)))

let attachment_fields =
  "id attachmentId sha256 url mimeType kind bytes width height filename origin \
   retention"

let put_attachment ~base_path ~retention bytes =
  let store = Attachment_store.create ~base_path in
  match
    Attachment_store.put ~origin:Attachment_store.User_upload
      ~created_by:"user:alice" ~filename:"note.txt" ~declared_mime:"text/plain"
      ~retention store ~bytes
  with
  | Ok meta -> meta
  | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error)

(* [node(id:)] gives an attachment as its post does, and answers as
   [GET /api/v1/attachments/<id>] when there is none, when the judge refuses
   and when the store cannot be read. *)
let test_attachment_node_is_the_posts_attachment () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let worker = a_worker () in
  let meta = put_attachment ~base_path ~retention:Attachment_store.Durable "a note" in
  let post_id =
    match
      Board_dispatch.create_post ~author:"alice"
        ~title:"With a file" ~body:"see the file" ~content:"see the file"
        ~post_kind:Board.Human_post ~attachment_ids:[ meta.id ] ()
    with
    | Ok post -> Board.Post_id.to_string post.id
    | Error failure ->
        Alcotest.fail (Board.Post_publication_failure.to_string failure)
  in
  let judged = ref [] in
  let read ?(allow = true) sha256 =
    read_node ~config ~caller:worker ~board_reader:(member_reader "bob")
      ~reads_attachment:(fun _ (meta : Attachment_store.meta) ->
        judged := meta.id :: !judged;
        Ok allow)
      ~on:"Attachment" ~fields:attachment_fields
      (Graphql_node_ref.Attachment sha256)
  in
  let on_post =
    read_post_root ~config ~board_reader:(member_reader "bob")
      ~fields:
        (Printf.sprintf "attachments { __typename ... on Attachment { %s } }"
           attachment_fields)
      post_id
    |> rows "attachments"
  in
  let answer = read meta.sha256 in
  Alcotest.(check (list string)) "no error" [] (error_messages answer);
  Alcotest.(check (list string)) "node gives the post's attachment"
    (List.map Yojson.Safe.to_string on_post)
    [ Yojson.Safe.to_string (node_of answer) ];
  (match
     Board_dispatch.add_comment ~reader:Board_access.Operator ~post_id ~author:"bob"
       ~content:"the same file" ~attachment_ids:[ meta.id ] ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  let on_comment =
    read_post_root ~config ~board_reader:(member_reader "bob")
      ~fields:
        (Printf.sprintf
           "comments(last: 1) { edges { node { attachments { __typename ... on \
            Attachment { %s } } } } }"
           attachment_fields)
      post_id
    |> member "comments" |> nodes
    |> List.concat_map (rows "attachments")
  in
  Alcotest.(check (list string)) "a comment gives the same attachment"
    (List.map Yojson.Safe.to_string on_post)
    (List.map Yojson.Safe.to_string on_comment);
  Alcotest.(check (list string)) "the judge saw this attachment" [ meta.id ] !judged;
  let refused label messages answer =
    Alcotest.(check (list string)) label messages (error_messages answer);
    Alcotest.(check bool) (label ^ ": null") true (node_of answer = `Null)
  in
  refused "no such attachment" [] (read (Agent_core_sha256.digest_string "no such file"));
  refused "the judge refuses"
    [ "ephemeral attachment belongs to another keeper" ]
    (read ~allow:false meta.sha256);
  let sidecar =
    let store = Attachment_store.create ~base_path in
    let rec find dir =
      Sys.readdir dir |> Array.to_list
      |> List.concat_map (fun name ->
        let path = Filename.concat dir name in
        if Sys.is_directory path then find path
        else if String.starts_with ~prefix:(Agent_core_sha256.to_hex meta.sha256) name
                && Filename.check_suffix name ".json" then [ path ]
        else [])
    in
    match find (Attachment_store.root_dir store) with
    | [ path ] -> path
    | paths -> Alcotest.failf "one metadata file, got %d" (List.length paths)
  in
  (* The post keeps the id of a file it cannot give. *)
  let not_given () =
    let post =
      read_post_root ~config ~board_reader:(member_reader "bob") post_id
        ~fields:
          "attachmentCount attachments { ... on AttachmentUnavailable { \
           attachmentId } }"
    in
    Alcotest.(check int) "it still counts" 1 (number "attachmentCount" post);
    texts "attachmentId" (rows "attachments" post)
  in
  Fs_compat.save_file sidecar "{broken";
  refused "a damaged file" [ "attachment unreadable" ] (read meta.sha256);
  Alcotest.(check (list string)) "a damaged file on its post" [ meta.id ]
    (not_given ());
  Sys.remove sidecar;
  Alcotest.(check (list string)) "a file that is gone" [ meta.id ] (not_given ())

(* A Board Node makes the check of its root field, so the callers that root
   refuses get its message for an object that exists. *)
let test_board_nodes_refuse_whom_their_roots_refuse () =
  with_board_workspace @@ fun ~base_path ~config ->
  let sub_board = create_sub_board ~slug:"general" ~access:Board.Open in
  let post_id = create_post ~title:"Note" "for everyone" in
  let comment_id =
    add_comment ~reader:Board_access.Operator ~post_id ~author:"bob" "noted"
  in
  let attachment =
    put_attachment ~base_path ~retention:Attachment_store.Durable "a note"
  in
  let nodes =
    [ ( "Attachment"
      , Printf.sprintf "{ boardPost(id: %S) { __typename } }" post_id
      , Graphql_node_ref.Attachment attachment.sha256 )
    ; ( "BoardPost"
      , Printf.sprintf "{ boardPost(id: %S) { __typename } }" post_id
      , post_node_ref post_id )
    ; ( "BoardComment"
      , Printf.sprintf "{ boardPost(id: %S) { __typename } }" post_id
      , comment_node_ref comment_id )
    ; ( "BoardSubBoard"
      , "{ boardSubBoards { __typename } }"
      , Graphql_node_ref.Board (Graphql_node_ref.Sub_board sub_board) )
    ]
  in
  List.iter
    (fun (type_name, root_query, node_ref) ->
      List.iter
        (fun (caller_label, caller) ->
          let board_reader = Board_access.Operator in
          let label = Printf.sprintf "%s, %s" type_name caller_label in
          let refusal =
            error_messages (exec_ok ~config ~caller ~board_reader root_query)
          in
          let response =
            read_node ~config ~caller ~board_reader ~on:type_name ~fields:"id"
              node_ref
          in
          Alcotest.(check bool) (label ^ ": the root refuses") true
            (refusal <> []);
          Alcotest.(check (list string)) (label ^ ": node refuses the same way")
            refusal (error_messages response);
          Alcotest.(check bool) (label ^ ": a refused node is null") true
            (node_of response = `Null))
        (refused_callers ()))
    nodes

let test_who_reads_a_direct_post () =
  with_board_workspace @@ fun ~base_path ~config ->
  let bob = member_reader "bob" in
  let note = create_post ~author:"alice" ~title:"Note" "Hello @bob" in
  let direct =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Secret"
      "Private note for @keeper-bob"
  in
  (* The comments file is there once something was written in it. *)
  ignore
    (add_comment ~reader:Board_access.Operator ~post_id:note ~author:"alice" "Seen"
      : string);
  let answer ?caller board_reader id =
    let post = read_post_root ~config ?caller ~board_reader ~fields:"postId" id in
    ( text "__typename" post
    , Yojson.Safe.Util.(member "detail" post |> to_string_option) )
  in
  let answered = Alcotest.(pair string (option string)) in
  let not_found = ("BoardPostNotFound", None) in
  let other_admin =
    Board_access.Workspace_member
      { actor_id = "admin-other"; owned_keeper_ids = [ "keeper-other" ] }
  in
  Alcotest.check answered "an Admin it does not name" not_found
    (answer ~caller:(Masc_test_deps.operator_caller ()) other_admin direct);
  Alcotest.check answered "the owner of the Keeper it names" ("BoardPost", None)
    (answer
       (Board_access.Workspace_member
          { actor_id = "bob"; owned_keeper_ids = [ "keeper-bob" ] })
       direct);
  (* Comments that were not all read make a readable thread unavailable. A
     hidden post still answers as an absent one does. *)
  damage_file ~base_path Board.comments_path;
  let unavailable =
    ("BoardPostUnavailable", Some "I/O error: Board data is unavailable.")
  in
  Alcotest.check answered "a readable thread names no file and no row"
    unavailable (answer bob note);
  Alcotest.check answered "a hidden post stays not found" not_found
    (answer other_admin direct);
  Alcotest.check answered "an absent post is not found" not_found
    (answer bob Board.Post_id.(to_string (generate ())));
  Alcotest.check answered "whoever may read it is told" unavailable
    (answer Board_access.Operator direct)

let test_a_thread_is_paged_from_either_end () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let post_id = create_post ~author:"alice" ~title:"Long thread" "current state" in
  for n = 1 to 25 do
    ignore
      (add_comment ~reader:Board_access.Operator ~post_id ~author:"alice"
         (Printf.sprintf "comment %02d" n)
        : string)
  done;
  let thread args =
    read_post_root ~config ~board_reader:(member_reader "bob") post_id
      ~fields:
        (Printf.sprintf
           "comments(%s) { edges { node { content } } pageInfo { hasNextPage \
            hasPreviousPage startCursor endCursor } }"
           args)
    |> Yojson.Safe.Util.member "comments"
  in
  let numbered first last =
    List.init (last - first + 1) (fun i -> Printf.sprintf "comment %02d" (first + i))
  in
  let more page =
    (flag "hasPreviousPage" (page_info page), flag "hasNextPage" (page_info page))
  in
  let holds label page (first, last) sides =
    Alcotest.(check (list string)) label (numbered first last)
      (texts "content" (nodes page));
    Alcotest.(check (pair bool bool)) (label ^ ": is there more") sides (more page)
  in
  let newest = thread "last: 20" in
  holds "the newest" newest (6, 25) (true, false);
  holds "what comes before them"
    (thread
       (Printf.sprintf "last: 20, before: %S"
          (text "startCursor" (page_info newest))))
    (1, 5) (false, true);
  let oldest = thread "first: 20" in
  holds "the oldest" oldest (1, 20) (false, true);
  holds "what comes after them"
    (thread
       (Printf.sprintf "first: 20, after: %S"
          (text "endCursor" (page_info oldest))))
    (21, 25) (true, false);
  List.iter
    (fun args ->
      ignore
        (refusal ~config
           (Printf.sprintf
              "{ boardPost(id: %S) { ... on BoardPost { comments%s { edges { \
               cursor } } } } }"
              post_id args)
          : string))
    [ ""; "(first: 0)"; "(last: 1001)"; "(first: 5, after: \"x\")" ]

(* A page carries the end of a thread, so a reply on it can answer a comment
   from long before. *)
let test_a_comment_leads_to_what_it_answers () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let post_id = create_post ~author:"alice" ~title:"Long thread" "current state" in
  let add ?parent_id content =
    add_comment ~reader:Board_access.Operator ~post_id ~author:"alice" ?parent_id
      content
  in
  let root = add "root" in
  let old_reply = add ~parent_id:root "old reply" in
  for n = 1 to 20 do
    ignore (add (string_of_int n) : string)
  done;
  let newest = add ~parent_id:old_reply "newest reply" in
  let post =
    read_post_root ~config ~board_reader:Board_access.Operator post_id
      ~fields:
        (Printf.sprintf
           "comments(last: 1) { edges { node { commentId parent { commentId } \
            ancestors { commentId } } } } named: comment(id: %S) { commentId \
            ancestors { commentId } } deleted: comment(id: \"deleted-comment\") \
            { commentId }"
           old_reply)
  in
  let open Yojson.Safe.Util in
  let lead comment = texts "commentId" (rows "ancestors" comment) in
  let page = nodes (member "comments" post) in
  Alcotest.(check (list string)) "the page" [ newest ] (texts "commentId" page);
  Alcotest.(check (list string)) "what the newest answers" [ old_reply ]
    (List.map (fun comment -> text "commentId" (member "parent" comment)) page);
  Alcotest.(check (list (list string))) "from the first of the thread down"
    [ [ root; old_reply ] ]
    (List.map lead page);
  Alcotest.(check (pair string (list string))) "the comment a link names"
    (old_reply, [ root ])
    (text "commentId" (member "named" post), lead (member "named" post));
  Alcotest.(check bool) "a comment that is gone" true
    (member "deleted" post = `Null);
  let waits fields =
    lock_waits (fun () ->
        read_post_root ~config ~board_reader:Board_access.Operator post_id
          ~fields:
            (Printf.sprintf "comments(last: 1) { edges { node { %s } } }" fields))
  in
  Alcotest.(check int) "its vote and those of what it answers are one read"
    (waits "currentVote")
    (waits
       "currentVote parent { currentVote } ancestors { currentVote post { \
        postId } }")

(* A reader who may not see the later post is not told which it is. *)
let test_a_closed_post_leads_to_the_later_one () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let first = create_post ~author:"alice" ~title:"Plan v1" "first" in
  let later =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Plan v2"
      "for @bob only"
  in
  close first ~successor:later;
  let successor reader =
    read_post_root ~config ~board_reader:(member_reader reader) first
      ~fields:"successor { postId predecessors { postId } }"
    |> Yojson.Safe.Util.member "successor"
  in
  let seen = successor "bob" in
  Alcotest.(check (pair string (list string))) "which leads back" (later, [ first ])
    (text "postId" seen, texts "postId" (rows "predecessors" seen));
  Alcotest.(check bool) "a later post out of sight" true
    (successor "charlie" = `Null)

let posts_page ~config ?board_reader args =
  ask ~config ?board_reader
    (Printf.sprintf
       "{ boardPosts(%s) { edges { cursor node { postId } } pageInfo { \
        hasNextPage endCursor } } }"
       args)
    "boardPosts"

let post_ids page = texts "postId" (nodes page)

let test_posts_are_paged_in_every_order () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let reader = Board_access.Operator in
  let posts =
    List.init 7 (fun n ->
        create_post
          ~author:(Printf.sprintf "author-%d" n)
          ~title:(Printf.sprintf "Post %d" n)
          (Printf.sprintf "text %d" n))
  in
  List.iteri
    (fun n post_id ->
      if n mod 3 = 0 then
        ignore
          (ok (Board_dispatch.vote ~reader ~voter:"bob" ~post_id ~direction:Board.Up)
            : int);
      if n mod 2 = 0 then
        ignore (add_comment ~reader ~post_id ~author:"bob" "noted" : string))
    posts;
  let after page = Printf.sprintf ", after: %S" (text "endCursor" (page_info page)) in
  let rec walk args from =
    let page = posts_page ~config (args ^ from) in
    if flag "hasNextPage" (page_info page) then
      post_ids page @ walk args (after page)
    else post_ids page
  in
  let sorted = List.sort String.compare in
  List.iter
    (fun order ->
      let whole =
        post_ids (posts_page ~config ("first: 500, sortBy: " ^ order))
      in
      Alcotest.(check (list string)) (order ^ " has every post once")
        (sorted posts) (sorted whole);
      Alcotest.(check (list string)) (order ^ " is the same page by page") whole
        (walk ("first: 2, sortBy: " ^ order) ""))
    [ "HOT"; "TRENDING"; "RECENT"; "UPDATED"; "DISCUSSED" ];
  let first_page = posts_page ~config "first: 2, sortBy: RECENT" in
  let whole = post_ids (posts_page ~config "first: 500, sortBy: RECENT") in
  ignore (create_post ~title:"Late" "written between two pages" : string);
  Alcotest.(check (list string)) "a new post does not move the next page"
    (List.take 2 (List.drop 2 whole))
    (post_ids (posts_page ~config ("first: 2, sortBy: RECENT" ^ after first_page)));
  List.iter
    (fun args ->
      ignore
        (refusal ~config
           (Printf.sprintf
              "{ boardPosts(%s) { pageInfo { hasNextPage } } }" args)
          : string))
    [ "first: 2, sortBy: HOT" ^ after first_page
    ; "first: 0, sortBy: HOT"
    ; "first: 1001, sortBy: HOT"
    ]

(* The rows that were read are listed, and what was not read is named beside
   them. *)
let test_a_page_names_what_was_not_read () =
  with_board_workspace @@ fun ~base_path ~config ->
  let post_id = post_with_everything () in
  let listed label unread =
    let page =
      ask ~config
        "{ boardPosts(first: 5, sortBy: HOT) { edges { node { postId } } \
         unreadableSources } }"
        "boardPosts"
    in
    Alcotest.(check (pair (list string) (list string)))
      label ([ post_id ], unread)
      ( post_ids page
      , List.map Yojson.Safe.Util.to_string (rows "unreadableSources" page) )
  in
  listed "a whole Board" [];
  List.iter
    (fun (path_of, name) ->
      while_damaged ~base_path path_of (fun () -> listed name [ name ]))
    [ (Board.persist_path, "POSTS")
    ; (Board.comments_path, "COMMENTS")
    ; (Board.vote_log_path, "VOTES")
    ; (Board.reactions_path, "REACTIONS")
    ]

(* A page of comments counts by the size a query asks for, and the posts before
   one count each. [comment], [ancestors] and [successor] count as one. *)
let test_a_request_reads_only_so_much () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let reader = Board_access.Operator in
  let node_id node_ref = Graphql_node_ref.encode node_ref in
  let post_id = create_post ~author:"alice" ~title:"Plan" "on Friday" in
  let post = node_id (post_node_ref post_id) in
  let comment_id = add_comment ~reader ~post_id ~author:"alice" "noted" in
  let reply =
    add_comment ~reader ~post_id ~author:"alice" ~parent_id:comment_id "thanks"
  in
  let next = create_post ~title:"Next" "goes on here" in
  List.iter
    (close ~successor:next)
    [ post_id; create_post ~title:"Another start" "also goes on there" ];
  let refusals ~before (target, selection) =
    exec_ok ~config ~caller:(a_worker ()) ~board_reader:reader
      (Printf.sprintf
         "{ before: node(id: %S) { ... on BoardPost { all: comments(first: \
          1000) { edges { cursor } } more: comments(first: %d) { edges { \
          cursor } } } } last: node(id: %S) { %s } }"
         post (before - 1000) target selection)
    |> error_messages |> List.length
  in
  List.iter
    (fun (label, rows, edge) ->
      Alcotest.(check (pair int int)) label (0, 1)
        (refusals ~before:(2000 - rows) edge, refusals ~before:(2001 - rows) edge))
    [ ( "a page of one comment"
      , 1
      , (post, "... on BoardPost { comments(first: 1) { edges { cursor } } }") )
    ; ( "one comment"
      , 1
      , ( post
        , Printf.sprintf "... on BoardPost { comment(id: %S) { id } }"
            comment_id ) )
    ; ( "what a comment answers"
      , 1
      , ( node_id (comment_node_ref reply)
        , "... on BoardComment { ancestors { id } }" ) )
    ; ("the later post", 1, (post, "... on BoardPost { successor { id } }"))
    ; ( "both posts a later one continues"
      , 2
      , ( node_id (post_node_ref next)
        , "... on BoardPost { predecessors { id } }" ) )
    ]

(* A post the filters or the reader leave out takes no place on a page. *)
let test_a_page_holds_only_what_was_asked_for () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let bob = member_reader "bob" in
  let charlie = member_reader "charlie" in
  (* Both name a verification, and neither is a post of MASC itself. *)
  let plan =
    create_post ~author:"alice" ~hearth:"release" ~title:"Verify: release plan"
      "on Friday"
  in
  let lunch =
    create_post ~author:"keeper-a" ~post_kind:Board.Automation_post
      ~meta_json:(`Assoc [ ("kind", `String "verification") ])
      ~title:"Lunch" "noodles"
  in
  let tick =
    create_post ~author:"system" ~post_kind:Board.System_post ~hearth:"release"
      ~title:"System tick" "noise"
  in
  let direct =
    create_post ~author:"alice" ~visibility:Board.Direct ~hearth:"acquisition"
      ~title:"Unannounced" "only for @bob"
  in
  let listed ?(board_reader = bob) args =
    let page =
      posts_page ~config ~board_reader ("sortBy: RECENT, " ^ args)
    in
    (post_ids page, flag "hasNextPage" (page_info page))
  in
  let page = Alcotest.(pair (list string) bool) in
  Alcotest.check page "whom a Direct post names" ([ direct; tick ], true)
    (listed "first: 2");
  Alcotest.check page "anyone else" ([ tick; lunch ], true)
    (listed ~board_reader:charlie "first: 2");
  Alcotest.check page "no System posts" ([ direct; lunch; plan ], false)
    (listed "first: 3, excludeSystem: true");
  Alcotest.check page "one hearth" ([ tick; plan ], false)
    (listed "first: 2, hearth: \" Release \"");
  Alcotest.check page "a text" ([ plan ], false)
    (listed "first: 1, query: \"friday\"");
  (* A hearth only a Direct post uses is a name, and names leak. *)
  let hearths board_reader =
    match ask ~config ~board_reader "{ boardHearths { name } }" "boardHearths" with
    | `List hearths -> texts "name" hearths
    | _ -> Alcotest.fail "boardHearths is a list"
  in
  Alcotest.(check (pair bool bool)) "who is told the hearth" (false, true)
    ( List.mem "acquisition" (hearths charlie)
    , List.mem "acquisition" (hearths bob) )

let test_listed_posts_fill_the_page () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let post visibility title body = create_post ~author:"alice" ~visibility ~title body in
  let public = post Board.Public "Opening" "Old notice" in
  let internal = post Board.Internal "Schedule" "Today's schedule" in
  let unlisted = post Board.Unlisted "By link" "Read on request" in
  let direct = post Board.Direct "Delivery" "A follow-up for @bob" in
  close public ~successor:direct;
  let page reader args = posts_page ~config ~board_reader:(member_reader reader) args in
  let ordinary = page "bob" "first: 2, sortBy: RECENT, excludeSuperseded: true" in
  Alcotest.(check (list string)) "the addressed reader keeps both posts in the ordinary feed"
    [direct; unlisted] (post_ids ordinary);
  let shared = "listedOnly: true, excludeSystem: true, excludeSuperseded: true" in
  let read reader =
    page reader ("first: 2, sortBy: UPDATED, " ^ shared)
  in
  List.iter (fun reader ->
    let visible = read reader in
    Alcotest.(check (list string)) "a directed successor cannot suppress the public notice"
      (List.sort String.compare [internal; public]) (List.sort String.compare (post_ids visible));
    Alcotest.(check bool) "hidden posts never create an extra page"
      false (flag "hasNextPage" (page_info visible))) ["bob"; "charlie"];
  let recent = "first: 1, sortBy: RECENT, " ^ shared in
  let first = page "bob" recent in
  Alcotest.(check (list string)) "the first slot belongs to the latest listed post"
    [internal] (post_ids first);
  Alcotest.(check bool) "a second listed post remains" true (flag "hasNextPage" (page_info first));
  let cursor = text "endCursor" (page_info first) in
  let last = page "bob" (Printf.sprintf "%s, after: %S" recent cursor) in
  Alcotest.(check (list string)) "the cursor advances to the retained public notice"
    [public] (post_ids last);
  Alcotest.(check bool) "the last page is complete" false (flag "hasNextPage" (page_info last))

(* The posts listed for one reader when a post gives way to the one that
   continues it: each with the posts before it, and those with theirs. *)
let lines ~config ?(args = "") name =
  ask ~config ~board_reader:(member_reader name)
    (Printf.sprintf
       "{ boardPosts(first: 10, sortBy: RECENT, excludeSuperseded: true%s) { \
        edges { node { postId predecessors { postId predecessors { postId } } } \
        } } }"
       args)
    "boardPosts"
  |> nodes
  |> List.map (fun post ->
         ( text "postId" post
         , rows "predecessors" post
           |> List.map (fun before ->
                  (text "postId" before, texts "postId" (rows "predecessors" before)))
         ))

let line = Alcotest.(list (pair string (list (pair string (list string)))))

let test_the_latest_of_a_line_of_posts_has_the_rest () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let first = create_post ~author:"alice" ~title:"First" "one plan" in
  let second = create_post ~author:"alice" ~title:"Second" "another plan" in
  let joined =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Joined"
      "both plans, for @bob"
  in
  let last = create_post ~author:"alice" ~title:"Last" "the outcome" in
  close first ~successor:joined;
  close second ~successor:joined;
  close joined ~successor:last;
  Alcotest.check line "newest first, each with what came before it"
    [ (last, [ (joined, [ second; first ]); (second, []); (first, []) ]) ]
    (lines ~config "bob");
  Alcotest.check line "a post the reader cannot see is passed over"
    [ (last, [ (second, []); (first, []) ]) ]
    (lines ~config "charlie");
  Alcotest.check line "a post gives way only to one that is listed"
    [ (second, []); (first, []) ]
    (lines ~config ~args:", query: \"plan\"" "charlie")

(* Posts closed for each other have no latest one. *)
let test_posts_that_continue_each_other_both_stay () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let day = create_post ~title:"Day" "goes on at night" in
  let night = create_post ~title:"Night" "goes on by day" in
  close day ~successor:night;
  close night ~successor:day;
  Alcotest.check line "both, each after the other"
    [ (night, [ (day, [ night ]) ]); (day, [ (night, [ day ]) ]) ]
    (lines ~config "bob")

let test_media_a_post_carries () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let sha256 = Agent_core_sha256.digest_string "a song's notes" in
  let reference =
    match
      Tool_output.make_artifact_ref ~sha256 ~bytes:42 ~preview:""
        ~mime:"audio/midi"
    with
    | Ok reference -> reference
    | Error error -> Alcotest.fail (Tool_output.make_error_to_string error)
  in
  let post_id =
    create_post ~title:"A song" "listen"
      ~meta_json:
        (`Assoc
          [ ( "attachments"
            , `List
                (List.map Board_tool_attachment.to_json
                   [ Board_tool_attachment.Url
                       { kind = Board_tool_attachment.Audio
                       ; url = "https://example.com/song.mp3"
                       ; name = Some "song.mp3"
                       }
                   ; Board_tool_attachment.Artifact
                       { kind = Board_tool_attachment.Midi
                       ; reference
                       ; name = None
                       }
                   ]) )
          ])
  in
  let media =
    read_post_root ~config ~board_reader:Board_access.Operator post_id
      ~fields:
        "media { __typename ... on BoardPostMediaUrl { kind name url } ... on \
         BoardPostMediaArtifact { kind name sha256 bytes } }"
    |> rows "media"
  in
  Alcotest.(check (list string)) "each with where it is kept"
    (List.map Yojson.Safe.to_string
       [ `Assoc
           [ ("__typename", `String "BoardPostMediaUrl")
           ; ("kind", `String "AUDIO")
           ; ("name", `String "song.mp3")
           ; ("url", `String "https://example.com/song.mp3")
           ]
       ; `Assoc
           [ ("__typename", `String "BoardPostMediaArtifact")
           ; ("kind", `String "MIDI")
           ; ("name", `Null)
           ; ("sha256", `String (Agent_core_sha256.to_hex sha256))
           ; ("bytes", `Int 42)
           ]
       ])
    (List.map Yojson.Safe.to_string media)

(* What one mutation answers for the member [user-board-1]. *)
let write ~config ?caller ?(board_reader = member_reader "user-board-1") name
    input selection =
  ask ~config ?caller ~board_reader
    (Printf.sprintf
       "mutation { %s(input: { %s }) { __typename ... on BoardWriteFailed { \
        detail } %s } }"
       name input selection)
    name

let fails label answer =
  Alcotest.(check string) label "BoardWriteFailed" (text "__typename" answer)

let post_ref post_id = Graphql_node_ref.encode (post_node_ref post_id)

let comment_ref comment_id =
  Graphql_node_ref.encode (comment_node_ref comment_id)

let a_direct_post () =
  create_post ~author:"alice" ~visibility:Board.Direct ~title:"Private"
    "for @bob only"

let preview_recipients =
  {|{ boardDirectRecipients(title: "For @alice", body: "@bob please check") {
       __typename ... on BoardAudienceTargets { targets }
       ... on BoardDirectRecipientsUnavailable { detail }
     } }|}

let test_confirming_direct_readers () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let targets row = rows "targets" row |> List.map to_string in
  let writer = member_reader "user-board-1" in
  let preview =
    ask ~config ~board_reader:writer preview_recipients "boardDirectRecipients"
  in
  let expected = ["alice"; "bob"] in
  Alcotest.(check (list string)) "both the title and the body"
    expected (targets preview);
  let submit targets =
    write ~config "createDirectBoardPost"
      (Printf.sprintf
         {|title: "For @alice", body: "@bob please check", hearth: "ops", confirmedTargets: [%s]|}
         (String.concat ", " (List.map (Printf.sprintf "%S") targets)))
      "... on BoardPostCreated { post { postId visibility } }"
  in
  fails "no confirmed reader" (submit []);
  fails "a new name in the body" (submit ["alice"]);
  fails "another person's confirmation" (submit ["alice"; "carol"]);
  fails "the audience cannot be a broadcast"
    (write ~config "createDirectBoardPost"
       {|title: "For @alice", body: "@@all", confirmedTargets: ["alice"]|} "");
  let feed reader =
    posts_page ~config ~board_reader:reader "first: 10, sortBy: RECENT" |> post_ids
  in
  Alcotest.(check (list string)) "no preview or refusal published a post" [] (feed writer);
  let created = submit expected |> member "post" in
  let id = text "postId" created in
  Alcotest.(check string) "a Direct post" "DIRECT" (text "visibility" created);
  open_board ~base_path;
  let read ?caller board_reader =
    read_post_root ~config ?caller ~board_reader
      ~fields:("title visibility author hearth " ^ audience_fields) id
  in
  let owner =
    Board_access.Workspace_member { actor_id = "other-member"; owned_keeper_ids = ["bob"] }
  in
  List.iter (fun reader ->
      let post = read reader in
      Alcotest.(check (triple string string string)) "same author, visibility and hearth"
        ("user-board-1", "DIRECT", "ops") (text "author" post, text "visibility" post, text "hearth" post);
      Alcotest.(check (list string)) "confirmed targets persisted"
        expected (targets (member "audience" post));
      Alcotest.(check (list string)) "the post is in this feed" [id] (feed reader))
    [writer; member_reader "alice"; owner];
  let outside = member_reader "carol" in
  Alcotest.(check (list string)) "other feed" [] (feed outside);
  Alcotest.(check string) "a link gives no access" "BoardPostNotFound"
    (text "__typename" (read outside));
  Alcotest.(check string) "admin rights do not grant access" "BoardPostNotFound"
    (text "__typename" (read ~caller:(Masc_test_deps.operator_caller ()) outside))

let test_direct_submission () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Alcotest in
  let submission = "019b13d8-d57b-7158-aeb4-9b2a00000001" in
  let writer = member_reader "user-board-1" in
  let publish ?caller ?(board_reader = writer) ?(id = submission)
      ?(body = "@bob please check") mode =
    write ~config ?caller ~board_reader "createDirectBoardPost"
      (Printf.sprintf
         {|title: "For @alice", body: %S, hearth: "ops", confirmedTargets: ["alice","bob"],
           submission: { id: %S, mode: %s }|}
         body id mode)
      "... on BoardPostCreated { post { postId } } ... on BoardPostCreationUnconfirmed { detail }"
  in
  let feed () =
    posts_page ~config ~board_reader:writer "first: 10, sortBy: RECENT" |> post_ids
  in
  let post answer =
    check string "author received the post" "BoardPostCreated" (text "__typename" answer);
    text "postId" (Yojson.Safe.Util.member "post" answer)
  in
  fails "reading a missing send never publishes" (publish "RECOVER");
  fails "a malformed id does not become an unkeyed post" (publish ~id:"bad" "PUBLISH");
  check (list string) "no posts yet" [] (feed ());
  let original = post (publish "PUBLISH") in
  open_board ~base_path;
  check string "recover after losing the reply" original (post (publish "RECOVER"));
  check string "repeated publish" original (post (publish "PUBLISH"));
  fails "same id and different text" (publish ~body:"@bob changed" "PUBLISH");
  fails "an unrelated reader cannot get the post"
    (publish ~board_reader:(member_reader "carol") "RECOVER");
  let second = "user-board-2" in
  let caller = make_worker_caller ~actor:second ~narrowing:Auth.Unnarrowed () in
  fails "another authenticated author cannot recover this send"
    (publish ~caller ~board_reader:(member_reader second) "RECOVER");
  check (list string) "exactly the original post" [original] (feed ());
  damage_file ~base_path Board.persist_path;
  check string "an incomplete file does not disprove an earlier write"
    "BoardPostCreationUnconfirmed" (text "__typename" (publish "RECOVER"))

let test_creating_a_sub_board () =
  with_board_workspace @@ fun ~base_path ~config ->
  let create ?(title = " Packing ") slug access members =
    let input =
      Printf.sprintf
        {|slug: %S, name: %S, description: " Outgoing ", access: %s, members: [%s]|}
        slug title access (String.concat ", " (List.map (Printf.sprintf "%S") members))
    in
    write ~config "createBoardSubBoard" input
      "... on BoardSubBoard { id slug name description postCount } \
       ... on BoardSubBoardCreationUnconfirmed { detail }"
  in
  let previous = create_post ~hearth:"ops" ~title:"Friday" "Start at 9" in
  ignore (create_post ~author:"alice" ~hearth:"ops" ~visibility:Board.Direct
            ~title:"Only for Bob" "for @bob");
  let staff = "user-staff" and visitor = "user-visitor" in
  let created = create " Ops " "MEMBERS_ONLY" [staff; staff] in
  Alcotest.(check (list string)) "created with the canonical address"
    ["BoardSubBoard"; "ops"; "Packing"; "Outgoing"]
    (List.map (fun field -> text field created) ["__typename"; "slug"; "name"; "description"]);
  Alcotest.(check int) "only posts readable by this caller" 1 (number "postCount" created);
  fails "same address cannot replace the policy" (create "OPS" "OPEN" []);
  fails "a different title cannot claim an existing short name"
    (create ~title:"Receiving" " ops " "OPEN" []);
  fails "missing display name"
    (write ~config "createBoardSubBoard"
       {|slug: "nameless", name: " ", access: OPEN, members: []|} "");
  fails "invalid address" (create "bad address" "OPEN" []);
  fails "invalid member" (create "bad-member" "MEMBERS_ONLY" [""]);
  fails "empty list" (create "empty" "MEMBERS_ONLY" []);
  fails "members would be ignored" (create "wrong" "OWNER_ONLY" [staff]);
  let owner_board = create "announcements" "OWNER_ONLY" [] in
  let open_board_reply = create "general" "OPEN" [] in
  List.iter (fun entry ->
    Alcotest.(check string) "created" "BoardSubBoard" (text "__typename" entry))
    [owner_board; open_board_reply];
  open_board ~base_path;
  let as_actor actor =
    write ~config ~caller:(make_worker_caller ~actor ~narrowing:Auth.Unnarrowed ())
      ~board_reader:(member_reader actor)
  in
  let post actor hearth =
    as_actor actor "createBoardPost"
      (Printf.sprintf {|title: "Boxes", body: "Ready", hearth: %S|} hearth)
      "... on BoardPostCreated { post { author hearth } }"
  in
  let accepts actor hearth =
    let row = Yojson.Safe.Util.member "post" (post actor hearth) in
    Alcotest.(check (pair string string)) "post reached its destination"
      (actor, hearth) (text "author" row, text "hearth" row)
  in
  let comment actor =
    as_actor actor "addBoardComment"
      (Printf.sprintf {|postId: %S, content: "Checked"|} (post_ref previous)) ""
  in
  accepts "user-board-1" "announcements";
  fails "only the creator" (post staff "announcements");
  accepts visitor "general";
  accepts staff "ops";
  fails "outside the group" (post visitor "ops");
  fails "also covers comments on an older post" (comment visitor);
  Alcotest.(check string) "member may comment" "BoardCommentAdded"
    (text "__typename" (comment staff));
  let stored =
    ask ~config ~board_reader:(member_reader visitor) sub_boards_query "boardSubBoards"
    |> rows "subBoards"
  in
  Alcotest.(check (list string)) "only the three creations survived"
    ["announcements"; "general"; "ops"] (List.sort String.compare (texts "slug" stored));
  Alcotest.(check (list string)) "distinct short names may share a title"
    ["Packing"] (List.sort_uniq String.compare (texts "name" stored));
  let saved = List.find (fun row -> String.equal (text "slug" row) "ops") stored in
  Alcotest.(check string) "same node after reopening" (text "id" created) (text "id" saved);
  Alcotest.(check int) "writing restrictions did not hide the posts" 2 (number "postCount" saved);
  damage_file ~base_path Board.sub_boards_path;
  Alcotest.(check string) "do not confirm a write on an unreadable store"
    "BoardSubBoardCreationUnconfirmed" (text "__typename" (create "broken" "OPEN" []))

let test_a_written_post_and_comment_come_back () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let create input =
    write ~config "createBoardPost" input
      "... on BoardPostCreated { post { id postId author title body hearth } }"
  in
  let post =
    member "post"
      (create {|title: " Plan ", body: "on Friday", hearth: "release"|})
  in
  let post_id = text "postId" post in
  Alcotest.(check string) "the post" (post_ref post_id) (text "id" post);
  Alcotest.(check (list string)) "by the caller, as it was written"
    [ "user-board-1"; "on Friday"; "release" ]
    (List.map (fun field -> text field post) [ "author"; "body"; "hearth" ]);
  Alcotest.(check (list string)) "it is on the Board" [ post_id ]
    (post_ids (posts_page ~config "first: 5, sortBy: RECENT"));
  let comment input =
    write ~config "addBoardComment" input
      "... on BoardCommentAdded { comment { id author parent { id } post { id \
       replyCount } } }"
  in
  let on_post = Printf.sprintf "postId: %S, " (post_ref post_id) in
  let first = comment (on_post ^ {|content: "noted"|}) in
  let first_id = text "id" (member "comment" first) in
  Alcotest.(check string) "the comment is the caller's" "user-board-1"
    (text "author" (member "comment" first));
  let changed = member "post" (member "comment" first) in
  Alcotest.(check (pair string int)) "with the post it changed"
    (post_ref post_id, 1)
    (text "id" changed, number "replyCount" changed);
  let reply =
    comment
      (on_post ^ Printf.sprintf {|parentId: %S, content: "thanks"|} first_id)
  in
  Alcotest.(check string) "a reply leads to what it answers" first_id
    (text "id" (member "parent" (member "comment" reply)));
  fails "a post without a title" (create {|title: "  ", body: "text"|});
  fails "an empty comment" (comment (on_post ^ {|content: "  "|}));
  fails "a comment on a post the caller cannot see"
    (comment
       (Printf.sprintf {|postId: %S, content: "hello"|}
          (post_ref (a_direct_post ()))));
  let late () = comment (on_post ^ {|content: "late"|}) in
  close post_id ~successor:(create_post ~title:"Next" "goes on here");
  fails "a comment on a closed post" (late ());
  let private_id = a_direct_post () in
  close post_id ~successor:private_id;
  Alcotest.(check bool) "which does not name a later post they cannot see"
    false
    (String_util.contains_substring (text "detail" (late ())) private_id);
  Alcotest.(check int) "none of them was written" 2
    (number "replyCount"
       (read_post_root ~config ~board_reader:Board_access.Operator
          ~fields:"replyCount" post_id));
  ignore
    (refusal ~config
       (Printf.sprintf
          {|mutation { addBoardComment(input: { postId: %S, content: "x" }) { __typename } }|}
          first_id)
      : string)

let test_uploads_stay_with_what_names_them () =
  with_board_workspace @@ fun ~base_path ~config ->
  let store = Attachment_store.create ~base_path in
  let held_by keeper bytes =
    (put_attachment ~base_path ~retention:(Attachment_store.Ephemeral { keeper })
       bytes)
      .id
  in
  let upload = held_by "user-board-1" in
  let is_kept id =
    let sha256 = Result.get_ok (Attachment_store.parse_id id) in
    match Attachment_store.get_meta_by_sha256 store ~sha256 with
    | Ok (Some { retention = Attachment_store.Durable; _ }) -> true
    | Ok (Some { retention = Attachment_store.Ephemeral _; _ }) -> false
    | Ok None -> Alcotest.fail "the attachment is gone"
    | Error error -> Alcotest.fail (Attachment_store.get_error_to_string error)
  in
  let id_list ids = String.concat ", " (List.map (Printf.sprintf "%S") ids) in
  let create ids =
    write ~config "createBoardPost"
      (Printf.sprintf {|title: "With files", body: "see them", attachmentIds: [%s]|}
         (id_list ids))
      "... on BoardPostCreated { post { postId attachments { ... on \
       Attachment { attachmentId } } } }"
  in
  let posted = upload "a note" in
  let post = Yojson.Safe.Util.member "post" (create [ posted; posted ]) in
  Alcotest.(check (list string)) "the post has the upload once" [ posted ]
    (texts "attachmentId" (rows "attachments" post));
  Alcotest.(check bool) "and it is kept" true (is_kept posted);
  fails "an upload the store does not have"
    (create [ "att_" ^ String.make 64 '0' ]);
  let own = upload "a third note" in
  let alice = held_by "alice" "a note of another" in
  fails "an upload the caller cannot read" (create [ own; alice ]);
  Alcotest.(check (list bool)) "neither of the two is kept" [ false; false ]
    (List.map is_kept [ own; alice ]);
  Alcotest.(check (list string)) "no post without it" [ text "postId" post ]
    (post_ids (posts_page ~config "first: 5, sortBy: RECENT"));
  (* The target is readable. Only the member's own names may make an
     ephemeral upload durable, and a refusal must leave the whole batch alone. *)
  let board_reader =
    Board_access.Workspace_member
      { actor_id = "user-board-1"; owned_keeper_ids = [ "alice" ] }
  in
  let post_id = text "postId" post in
  let comment ids =
    write ~config ~board_reader "addBoardComment"
      (Printf.sprintf {|postId: %S, content: "reply", attachmentIds: [%s]|}
         (post_ref post_id) (id_list ids))
      "... on BoardCommentAdded { comment { author attachments { ... on \
       Attachment { attachmentId } } } }"
  in
  let replies () =
    number "replyCount" (read_post_root ~config ~board_reader ~fields:"replyCount" post_id)
  in
  let outside = held_by "bob" "a note outside this membership" in
  fails "one unreadable upload prevents the comment" (comment [ alice; outside ]);
  Alcotest.(check int) "no reply was written" 0 (replies ());
  Alcotest.(check (list bool)) "even the owned Keeper's upload is still temporary"
    [ false; false ] (List.map is_kept [ alice; outside ]);
  let reply = Yojson.Safe.Util.member "comment" (comment [ own; alice; own ]) in
  Alcotest.(check int) "one reply after retrying with readable files" 1 (replies ());
  Alcotest.(check string) "the member remains the author" "user-board-1" (text "author" reply);
  Alcotest.(check (list string)) "member and owned Keeper, once each" [ own; alice ]
    (texts "attachmentId" (rows "attachments" reply));
  Alcotest.(check (list bool)) "only the attached uploads are durable"
    [ true; true; false ] (List.map is_kept [ own; alice; outside ]);
  let unused = upload "another note" in
  fails "a comment on a post the caller cannot see"
    (write ~config "addBoardComment"
       (Printf.sprintf {|postId: %S, content: "hello", attachmentIds: [%S]|}
          (post_ref (a_direct_post ()))
          unused)
       "");
  Alcotest.(check bool) "its upload is not kept" false (is_kept unused);
  let direct = create_post ~author:"user-board-1" ~visibility:Board.Direct
                 ~title:"Personal" "for @bob only" in
  let reply uploads =
    write ~config "addBoardComment"
      (Printf.sprintf {|postId: %S, content: "hello", attachmentIds: [%s]|}
         (post_ref direct) (id_list uploads)) ""
  in
  fails "even the Direct author cannot make an upload workspace-readable" (reply [unused]);
  Alcotest.(check bool) "no promotion before refusal" false (is_kept unused);
  Alcotest.(check string) "can still send text" "BoardCommentAdded" (text "__typename" (reply []))

let test_votes_and_reactions_come_back () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let post_id = create_post ~author:"alice" ~title:"Plan" "on Friday" in
  let comment_id =
    add_comment ~reader:Board_access.Operator ~post_id ~author:"alice" "or later"
  in
  let on_entry name target input =
    write ~config name
      (Printf.sprintf "targetId: %S, %s" target input)
      "... on BoardEntryWritten { entry { id votes currentVote reactions { \
       emoji count reacted } } }"
  in
  let vote target direction =
    on_entry "castBoardVote" target ("direction: " ^ direction)
  in
  let react target = on_entry "toggleBoardReaction" target {|emoji: "👍"|} in
  let set_react target active =
    on_entry "setBoardReaction" target
      (Printf.sprintf {|emoji: "👍", active: %b|} active)
  in
  List.iter
    (fun (label, target) ->
      let voted direction =
        let entry = member "entry" (vote target direction) in
        Alcotest.(check string) (label ^ " comes back") target (text "id" entry);
        (number "votes" entry, text "currentVote" entry)
      in
      let vote_of = Alcotest.(pair int string) in
      Alcotest.check vote_of (label ^ ": a vote") (1, "UP") (voted "UP");
      Alcotest.check vote_of (label ^ ": the same vote again") (1, "UP")
        (voted "UP");
      Alcotest.check vote_of (label ^ ": the other way") (-1, "DOWN")
        (voted "DOWN");
      let reactions () =
        rows "reactions" (member "entry" (react target))
        |> List.map (fun reaction ->
               ( text "emoji" reaction
               , number "count" reaction
               , flag "reacted" reaction ))
      in
      let set_reactions active =
        rows "reactions" (member "entry" (set_react target active))
        |> List.map (fun reaction ->
               ( text "emoji" reaction
               , number "count" reaction
               , flag "reacted" reaction ))
      in
      let shown = Alcotest.(list (triple string int bool)) in
      Alcotest.check shown (label ^ ": a reaction") [ ("👍", 1, true) ]
        (reactions ());
      Alcotest.check shown (label ^ ": taken back") [] (reactions ());
      Alcotest.check shown (label ^ ": set active=true") [ ("👍", 1, true) ]
        (set_reactions true);
      Alcotest.check shown (label ^ ": set active=true again is idempotent")
        [ ("👍", 1, true) ] (set_reactions true);
      Alcotest.check shown (label ^ ": set active=false") []
        (set_reactions false);
      Alcotest.check shown (label ^ ": set active=false again is idempotent") []
        (set_reactions false))
    [ ("a post", post_ref post_id); ("a comment", comment_ref comment_id) ];
  fails "an emoji the Board does not have"
    (on_entry "toggleBoardReaction" (post_ref post_id) {|emoji: "🦀"|});
  fails "setBoardReaction rejects an emoji the Board does not have"
    (on_entry "setBoardReaction" (post_ref post_id) {|emoji: "🦀", active: true|});
  fails "a vote on one's own post"
    (vote
       (post_ref (create_post ~author:"user-board-1" ~title:"Mine" "a thought"))
       "UP");
  let hidden = post_ref (a_direct_post ()) in
  fails "a vote on a post the caller cannot see" (vote hidden "UP");
  fails "a reaction to it" (react hidden);
  fails "setBoardReaction active=true on a post the caller cannot see"
    (set_react hidden true);
  fails "setBoardReaction active=false on a post the caller cannot see"
    (set_react hidden false);
  let sub_board = create_sub_board ~slug:"general" ~access:Board.Open in
  ignore
    (refusal ~config
       (Printf.sprintf
          "mutation { castBoardVote(input: { targetId: %S, direction: UP }) { \
           __typename } }"
          (Graphql_node_ref.encode
             (Graphql_node_ref.Board (Graphql_node_ref.Sub_board sub_board))))
      : string)

let test_an_author_edits_the_post_they_read () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let author = "user-board-1" in
  let reader = member_reader author in
  let file = put_attachment ~base_path ~retention:Attachment_store.Durable "the notes" in
  let post_id =
    match Board_dispatch.create_post ~author ~title:"Steps" ~content:"original"
            ~post_kind:Board.Human_post ~attachment_ids:[file.id] () with
    | Ok post -> Board.Post_id.to_string post.id
    | Error failure -> Alcotest.fail (Board.Post_publication_failure.to_string failure)
  in
  let fields =
    "postId author title body authorRevision replyCount pinned closed { summary } \
     attachments { ... on Attachment { attachmentId } }"
  in
  let read = read_post_root ~config ~board_reader:reader ~fields in
  let revision = text "authorRevision" in
  let edit ?caller id expected title body =
    write ~config ?caller "editBoardPost"
      (Printf.sprintf "postId: %S, expectedAuthorRevision: %S, title: %S, body: %S"
         (post_ref id) expected title body)
      ("... on BoardPostEdited { unresolvedRecipients post { " ^ fields ^ " } }")
  in
  let before = revision (read post_id) in
  fails "the author cannot erase the title" (edit post_id before " " "body");
  fails "the author cannot erase the body" (edit post_id before "title" "  ");
  fails "an Admin cannot edit someone else's post even with its revision"
    (edit ~caller:(Masc_test_deps.operator_caller ()) post_id before "override" "body");
  fails "a hidden post cannot be edited" (edit (a_direct_post ()) before "hidden" "body");
  ignore (add_comment ~reader ~post_id ~author "keep this");
  ok (Board_dispatch.set_pinned ~post_id ~pinned:true);
  let saved = edit post_id before " Revised " " first change " in
  Alcotest.(check int) "no addressee is missing" 0 (List.length (rows "unresolvedRecipients" saved));
  let post = member "post" saved in
  Alcotest.(check (list string)) "same post and author with the normalized title and body"
    [post_id; author; "Revised"; "first change"]
    (List.map (fun field -> text field post) ["postId"; "author"; "title"; "body"]);
  Alcotest.(check bool) "the pin survived" true (flag "pinned" post);
  Alcotest.(check int) "the comment survived" 1 (number "replyCount" post);
  Alcotest.(check (list string)) "the attachment survived" [file.id]
    (texts "attachmentId" (rows "attachments" post));
  fails "cannot overwrite a newer edit" (edit post_id before "stale" "older tab");
  ok (Board_dispatch.set_closed ~post_id ~closed_by:author
        ~successor:Board.No_successor ~summary:"resolved" ());
  fails "a close also invalidates an editor" (edit post_id (revision post) "late" "decision lost");
  let closed = read post_id in
  ignore (edit post_id (revision closed) "Final" "typo fixed");
  open_board ~base_path;
  let final = read post_id in
  Alcotest.(check (pair string string)) "editing a closed post does not reopen it"
    ("typo fixed", "resolved") (text "body" final, text "summary" (member "closed" final));
  let direct = create_post ~author ~visibility:Board.Direct ~title:"Private" "for @bob only" in
  let original = read direct in
  fails "cannot redirect a private post"
    (edit direct (revision original) "Private" "for @alice instead");
  Alcotest.(check string) "the direct post did not change"
    (revision original) (revision (read direct))

let test_an_author_closes_and_reopens () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let author = "user-board-1" in
  let post_id = create_post ~author ~title:"Plan" "on Friday" in
  let later = create_post ~title:"Next" "next week" in
  let fields =
    "postId authorRevision closed { closedBy summary } successor { postId }"
  in
  let read id = read_post_root ~config ~board_reader:(member_reader author) ~fields id in
  let revision = text "authorRevision" in
  let change ?caller name id expected extra =
    write ~config ?caller name
      (Printf.sprintf "postId: %S, expectedAuthorRevision: %S%s"
         (post_ref id) expected extra)
      ("... on BoardEntryWritten { entry { ... on BoardPost { " ^ fields ^ " } } }")
  in
  let close ?next id expected summary =
    let successor = Option.fold ~none:""
      ~some:(Printf.sprintf ", successorPostId: %S") next in
    change "closeBoardPost" id expected (Printf.sprintf ", summary: %S%s" summary successor)
  in
  let reopen id expected = change "reopenBoardPost" id expected "" in
  let comment () =
    write ~config "addBoardComment"
      (Printf.sprintf {|postId: %S, content: "after"|} (post_ref post_id))
      "... on BoardCommentAdded { comment { post { replyCount } } }"
  in
  let initial = revision (read post_id) in
  let admin = Masc_test_deps.operator_caller () in
  fails "an Admin with the current revision cannot close for the author"
    (change ~caller:admin "closeBoardPost" post_id initial {|, summary: "admin"|});
  Alcotest.(check bool) "another author's revision stays private" true
    (member "authorRevision" (read later) = `Null);
  fails "cannot close for the other author" (close later initial "done");
  fails "a summary cannot be blank" (close post_id initial "  ");
  fails "cannot link the post to itself" (close ~next:post_id post_id initial "self");
  fails "cannot name an unreadable successor"
    (close ~next:(a_direct_post ()) post_id initial "private");
  fails "cannot reopen a post which accepts comments" (reopen post_id initial);
  ignore (ok (Board_dispatch.update_post ~post_id ~editor:author ~content:"on Monday" ()));
  fails "the author saw an older text" (close post_id initial "Friday");
  let current = revision (read post_id) in
  ok (Board_dispatch.set_pinned ~post_id ~pinned:true);
  let closed = member "entry" (close ~next:later post_id current "  moved  ") in
  Alcotest.(check (triple string string string)) "author, reason and continuation"
    (author, "moved", later)
    (text "closedBy" (member "closed" closed),
     text "summary" (member "closed" closed), text "postId" (member "successor" closed));
  fails "a late second tab cannot replace the summary" (close post_id current "stale");
  fails "an Admin with the current revision cannot reopen for the author"
    (change ~caller:admin "reopenBoardPost" post_id (revision closed) "");
  fails "closing again is not an edit" (close post_id (revision closed) "replace");
  fails "cannot comment after closure" (comment ());
  Alcotest.(check string) "original summary survived" "moved"
    (text "summary" (member "closed" (read post_id)));
  ok (Board_dispatch.set_closed ~post_id ~closed_by:author
        ~successor:Board.No_successor ~summary:"changed elsewhere" ());
  fails "the old reopen would erase someone else's decision"
    (reopen post_id (revision closed));
  let latest = read post_id in
  Alcotest.(check string) "the newer decision survived" "changed elsewhere"
    (text "summary" (member "closed" latest));
  let opened = member "entry" (reopen post_id (revision latest)) in
  Alcotest.(check string) "same post reopened" post_id (text "postId" opened);
  Alcotest.(check bool) "closure cleared" true (member "closed" opened = `Null);
  fails "a close submitted before the reopen cannot close the post again"
    (close post_id current "stale after reopen");
  ignore (ok (Board_dispatch.vote ~reader:Masc_board_handlers.Board_access.Operator
                ~voter:"other" ~post_id ~direction:Board.Up));
  Alcotest.(check int) "a new comment is accepted" 1
    (number "replyCount" (member "post" (member "comment" (comment ()))));
  Alcotest.(check string) "votes and comments keep the reopened revision"
    (revision opened) (revision (read post_id));
  let fresh = member "entry" (close post_id (revision opened) "after review") in
  Alcotest.(check string) "the author can close again after reading the reopened post"
    "after review" (text "summary" (member "closed" fresh))

let test_an_admin_pins_and_deletes () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let caller = Masc_test_deps.operator_caller () in
  let post_id = create_post ~author:"alice" ~title:"Plan" "on Friday" in
  let id = post_ref post_id in
  let pin pinned =
    write ~config ~caller "setBoardPostPinned"
      (Printf.sprintf "postId: %S, pinned: %b" id pinned)
      "... on BoardEntryWritten { entry { id ... on BoardPost { pinned } } }"
    |> Yojson.Safe.Util.member "entry"
    |> flag "pinned"
  in
  let pinned = pin true in
  Alcotest.(check (pair bool bool)) "pinned, then not" (true, false)
    (pinned, pin false);
  let delete () =
    write ~config ~caller "deleteBoardPost"
      (Printf.sprintf "postId: %S" id)
      "... on BoardPostDeleted { deletedId }"
  in
  Alcotest.(check string) "the id of what is gone" id (text "deletedId" (delete ()));
  Alcotest.(check (list string)) "it is off the Board" []
    (post_ids (posts_page ~config "first: 5, sortBy: RECENT"));
  fails "a post that is gone" (delete ());
  let hidden = a_direct_post () in
  let on_hidden name input =
    write ~config ~caller name
      (Printf.sprintf "postId: %S%s" (post_ref hidden) input)
      ""
  in
  fails "a pin on a post the Admin cannot see"
    (on_hidden "setBoardPostPinned" ", pinned: true");
  fails "its deletion" (on_hidden "deleteBoardPost" "");
  Alcotest.(check bool) "it stays as it was" false
    (flag "pinned"
       (read_post_root ~config ~board_reader:Board_access.Operator
          ~fields:"pinned" hidden))

let test_who_may_ask () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let id = post_ref (create_post ~title:"Note" "for everyone") in
  let on_post name field input =
    Printf.sprintf "mutation { %s(input: { %s: %S%s }) { __typename } }" name
      field id input
  in
  let for_an_admin =
    [ on_post "setBoardPostPinned" "postId" ", pinned: true"
    ; on_post "deleteBoardPost" "postId" ""
    ]
  in
  let create_sub_board =
    {|mutation { createBoardSubBoard(input: { slug: "room", name: "Room", access: OPEN, members: [] }) { __typename } }|}
  in
  let create_direct =
    {|mutation { createDirectBoardPost(input: { title: "For @bob", body: "Notes", confirmedTargets: ["bob"] }) { __typename } }|}
  in
  let for_members =
    [ "{ boardSubBoards { __typename } }"
    ; create_sub_board
    ; preview_recipients
    ; create_direct
    ; {|mutation { createDirectBoardPost(input: {
        title: "For @bob", body: "Notes", confirmedTargets: ["bob"],
        submission: { id: "019b13d8-d57b-7158-aeb4-9b2a00000001", mode: RECOVER }
      }) { __typename } }|}
    ; {|{ boardPost(id: "p-missing") { __typename } }|}
    ; "{ boardPosts(first: 1, sortBy: RECENT) { pageInfo { hasNextPage } } }"
    ; "{ boardPostMemories { unreadableKeepers } }"
    ; {|mutation { createBoardPost(input: { title: "t", body: "b" }) { __typename } }|}
    ; on_post "addBoardComment" "postId" {|, content: "c"|}
    ; on_post "editBoardPost" "postId" {|, expectedAuthorRevision: "r", title: "t", body: "b"|}
    ; on_post "castBoardVote" "targetId" ", direction: UP"
    ; on_post "toggleBoardReaction" "targetId" {|, emoji: "👍"|}
    ; on_post "setBoardReaction" "targetId" {|, emoji: "👍", active: true|}
    ; on_post "closeBoardPost" "postId" {|, expectedAuthorRevision: "r", summary: "done"|}
    ; on_post "reopenBoardPost" "postId" {|, expectedAuthorRevision: "r"|}
    ]
  in
  let refuses (label, caller) request =
    Alcotest.(check bool)
      (Printf.sprintf "%s: %s" label request)
      true
      (error_messages
         (exec_ok ~config ~caller ~board_reader:Board_access.Operator request)
       <> [])
  in
  List.iter
    (fun caller -> List.iter (refuses caller) (for_members @ for_an_admin))
    (refused_callers ());
  List.iter (refuses ("a Worker", a_worker ())) for_an_admin;
  let permission_set_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-board-read-only")
  in
  let reader =
    make_worker_caller ~narrowing:(Auth.Narrowed_by {
      permission_set_id; name = "read-only";
      permissions = Authz_permission_set_event.Permissions.of_list [Masc_domain.CanReadState] }) ()
  in
  List.iter (refuses ("read-only worker", reader))
    [create_sub_board; preview_recipients; create_direct];
  Alcotest.(check (list string)) "can read, could not create" []
    (ask ~config ~caller:reader sub_boards_query "boardSubBoards"
     |> rows "subBoards" |> texts "slug");
  let left =
    read_post_root ~config ~board_reader:Board_access.Operator
      ~fields:"votes pinned replyCount"
      (match posts_page ~config "first: 5, sortBy: RECENT" |> post_ids with
       | [ post_id ] -> post_id
       | ids -> Alcotest.failf "one post, got %d" (List.length ids))
  in
  Alcotest.(check (triple int bool int)) "nothing was written" (0, false, 0)
    (number "votes" left, flag "pinned" left, number "replyCount" left)

let write_memory ~base_path ~keeper text =
  let path =
    Memory_store.path_for_keepers_dir
      ~keepers_dir:(Masc.Keeper_memory_writers.binding ~base_path).keepers_dir
      ~keeper_id:keeper
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out -> output_string out text)

(* What one Keeper remembers: each claim with the post it was read from, or
   with no post when it came from the Keeper's own turns. *)
let remember ~base_path ~keeper claims =
  let facts =
    List.map
      (fun (claim, post_id) ->
        let fact =
          Memory.observed ~claim ~category:Memory.Fact ~now:100.0
            ~origin:{ kind = Memory.Authored; trace_id = "trace" }
        in
        match post_id with
        | None -> fact
        | Some post_id -> (
            match Memory.board_ref_of_ids ~post_id ~comment_id:None with
            | Ok post -> { fact with basis = Memory.Observed (Memory.Board post) }
            | Error error -> Alcotest.fail (Memory.wire_error_to_string error)))
      claims
  in
  let snapshot : Memory_store.t =
    { revision = 1
    ; updated_at = 200.0
    ; source = { kind = Memory_store.Librarian; trace_id = "trace" }
    ; facts
    ; change = { added = facts; removed = []; retained = 0; invalidated = [] }
    }
  in
  write_memory ~base_path ~keeper
    (Yojson.Safe.to_string (Memory_store.to_json snapshot))

let test_memories_of_one_post_are_put_together () =
  with_board_workspace @@ fun ~base_path ~config ->
  let shared = create_post ~author:"alice" ~title:"Release plan" "v2 on Friday" in
  let alone = create_post ~author:"alice" ~title:"Lunch" "noodles" in
  let direct =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Private"
      "for @bob only"
  in
  remember ~base_path ~keeper:"alice"
    [ ("the release is on Friday", Some shared)
    ; ("alice wrote the plan", Some shared)
    ; ("bob was told in private", Some direct)
    ; ("the build is slow", None)
    ];
  remember ~base_path ~keeper:"bob"
    [ ("v2 ships this week", Some shared)
    ; ("alice asked me to wait", Some direct)
    ; ("the build is slow", None)
    ];
  remember ~base_path ~keeper:"carol"
    [ ("noodles today", Some alone); ("noodles again", Some alone) ];
  write_memory ~base_path ~keeper:"dave" "{not a snapshot";
  let read ?(board_reader = Board_access.Operator) reads_keeper =
    let response =
      exec_ok ~config ~board_reader ~reads_keeper
        "{ boardPostMemories { unreadableKeepers groups { postId title memories \
         { keeper claim } } } }"
    in
    Alcotest.(check (list string)) "no error" [] (error_messages response);
    let open Yojson.Safe.Util in
    let answer = response |> member "data" |> member "boardPostMemories" in
    let text field json = json |> member field |> to_string in
    ( answer |> member "groups" |> to_list
      |> List.map (fun group ->
             ( text "postId" group
             , group |> member "memories" |> to_list
               |> List.map (fun m -> (text "keeper" m, text "claim" m)) ))
      |> List.sort compare
    , answer |> member "unreadableKeepers" |> to_list |> List.map to_string )
  in
  let about_release =
    ( shared
    , [ ("alice", "the release is on Friday")
      ; ("alice", "alice wrote the plan")
      ; ("bob", "v2 ships this week")
      ] )
  in
  let about_private =
    ( direct
    , [ ("alice", "bob was told in private"); ("bob", "alice asked me to wait") ] )
  in
  let answer = Alcotest.(pair (list (pair string (list (pair string string)))) (list string)) in
  Alcotest.check answer
    "a post two Keepers remember is a group, a post one Keeper remembers is not"
    (List.sort compare [ about_release; about_private ], [ "dave" ])
    (read (fun _ -> true));
  Alcotest.check answer "a reader who cannot see the Direct post gets no group of it"
    ([ about_release ], [ "dave" ])
    (read ~board_reader:(member_reader "charlie") (fun _ -> true));
  Alcotest.check answer "a Keeper the caller may not read adds nothing and is not named"
    ([], [])
    (read (fun keeper -> keeper = "alice" || keeper = "carol"))

(* Every asked name reads one answer: the request's own fiber has the memories
   decoded, once, and the job that names them finds them there. *)
let test_memories_are_decoded_once_for_a_request () =
  with_board_workspace_env @@ fun ~env ~base_path ~config ->
  let shared = create_post ~author:"alice" ~title:"Release plan" "v2 on Friday" in
  remember ~base_path ~keeper:"alice" [ ("the release is on Friday", Some shared) ];
  remember ~base_path ~keeper:"bob" [ ("v2 ships this week", Some shared) ];
  let answer () =
    let json =
      exec_ok ~config ~board_reader:Board_access.Operator ~reads_keeper:(fun _ -> true)
        "{ first: boardPostMemories { groups { postId memories { keeper memoryId } } } \
         second: boardPostMemories { unreadableKeepers groups { title } } }"
    in
    Alcotest.(check (list string)) "no error" [] (error_messages json);
    Yojson.Safe.to_string json
  in
  let expected = answer () in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let decodes = pool_jobs "Graphql_api.board_post_memories" in
  let jobs = graphql_pool_jobs () in
  Alcotest.(check string) "a worker gives the same answer" expected (answer ());
  Alcotest.(check int) "the memories are decoded once" 1
    (pool_jobs "Graphql_api.board_post_memories" - decodes);
  Alcotest.(check int) "one job makes the answer" 1 (graphql_pool_jobs () - jobs)

let () =
  let quick name test = Alcotest.test_case name `Quick test in
  Alcotest.run "graphql_board"
    [ ( "who may ask"
      , [ quick "a Board field refuses whom it is not for" test_who_may_ask
        ; quick "a Board Node refuses whom its root refuses"
            test_board_nodes_refuse_whom_their_roots_refuse
        ; quick "a Direct post is read by whom it names" test_who_reads_a_direct_post
        ] )
    ; ( "one object, one answer"
      , [ quick "a BoardPost Node is the listed post"
            test_post_node_is_the_listed_post
        ; quick "a BoardComment Node is the thread's comment"
            test_comment_node_is_the_thread_comment
        ; quick "karma follows the reader even for a comment-only author"
            test_author_karma_for_each_reader
        ; quick "a BoardSubBoard Node is the listed sub-board"
            test_sub_board_node_is_the_listed_sub_board
        ; quick "an Attachment Node is the post's attachment"
            test_attachment_node_is_the_posts_attachment
        ; quick "unread votes and reactions are null" test_unread_marks_are_null
        ; quick "media keep their kind and place" test_media_a_post_carries
        ] )
    ; ( "lists"
      , [ quick "posts are paged in every order" test_posts_are_paged_in_every_order
        ; quick "a page holds only what was asked for"
            test_a_page_holds_only_what_was_asked_for
        ; quick "shared Board pages count only listed posts"
            test_listed_posts_fill_the_page
        ; quick "a page names what was not read"
            test_a_page_names_what_was_not_read
        ; quick "a request reads only so much"
            test_a_request_reads_only_so_much
        ; quick "a post has the posts it continues"
            test_the_latest_of_a_line_of_posts_has_the_rest
        ; quick "a closed post leads to the later one"
            test_a_closed_post_leads_to_the_later_one
        ; quick "posts that continue each other both stay"
            test_posts_that_continue_each_other_both_stay
        ; quick "a thread is paged from either end"
            test_a_thread_is_paged_from_either_end
        ; quick "a comment leads to what it answers"
            test_a_comment_leads_to_what_it_answers
        ; quick "memories of one post are put together"
            test_memories_of_one_post_are_put_together
        ; quick "memories are decoded once for a request"
            test_memories_are_decoded_once_for_a_request
        ; quick "a Board query is answered on a worker"
            test_a_board_query_is_answered_on_a_worker
        ] )
    ; ( "writes"
      , [ quick "a written post and comment come back"
            test_a_written_post_and_comment_come_back
        ; quick "create a sub-board and enforce its writers after reload"
            test_creating_a_sub_board
        ; quick "confirm Direct readers and recheck access after restart"
            test_confirming_direct_readers
        ; quick "recover a lost Direct response without publishing again" test_direct_submission
        ; quick "uploads stay with what names them"
            test_uploads_stay_with_what_names_them
        ; quick "votes and reactions come back" test_votes_and_reactions_come_back
        ; quick "the author closes the version they saw and can reopen it"
            test_an_author_closes_and_reopens
        ; quick "only the author can edit the revision they read"
            test_an_author_edits_the_post_they_read
        ; quick "an Admin pins and deletes" test_an_admin_pins_and_deletes
        ] )
    ]
