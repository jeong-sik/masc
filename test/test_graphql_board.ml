(** Contract tests for standalone Board GraphQL queries
    ([Query.boardSubBoards], [Query.boardPost], [Query.boardPosts]).

    Covers [Board_access.reader] Direct-post privacy, human-member authorization
    (denying [Player], [Service] and narrowed workers),
    sub-board reader-scoped counts, comment pagination/ancestry, filtering, and
    succession chain projection. *)

module Graphql_field_permissions = Masc.Graphql_field_permissions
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

let make_worker_caller ~narrowing () : Auth_gate.authenticated =
  let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string "user-board-1") in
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

let is_uppercase_enum_name s =
  String.length s > 0
  && String.for_all
       (fun c ->
         (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_')
       s

let test_field_permissions_and_uppercase_enums () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name)
        true
        (List.exists
           (fun (parent, field, gate) ->
             String.equal parent "Query"
             && String.equal field field_name
             && gate = Graphql_field_permissions.Holds Masc_domain.CanReadState)
           Graphql_field_permissions.field_permissions))
    [ "boardSubBoards"; "boardPost"; "boardPosts"; "boardPostMemories" ];
  let expected_enums =
    [ ("BoardSubBoardAccess", [ "OPEN"; "MEMBERS_ONLY"; "OWNER_ONLY" ])
    ; ("BoardVisibility", [ "PUBLIC"; "UNLISTED"; "INTERNAL"; "DIRECT" ])
    ; ("BoardPostKind", [ "HUMAN"; "AUTOMATION"; "SYSTEM" ])
    ; ( "BoardSortOrder"
      , [ "HOT"; "TRENDING"; "RECENT"; "UPDATED"; "DISCUSSED" ] )
    ; ("BoardVoteDirection", [ "UP"; "DOWN" ])
    ; ("AttachmentMediaKind", [ "IMAGE"; "AUDIO"; "VIDEO"; "DOCUMENT" ])
    ; ( "AttachmentOrigin"
      , [ "USER_UPLOAD"; "TOOL_CAPTURE"; "MODEL_GENERATED"; "CONNECTOR_INBOUND" ] )
    ; ("BoardSuccessionChainScope", [ "FULL"; "BOUNDED" ])
    ]
  in
  let open Yojson.Safe.Util in
  List.iter
    (fun (enum_name, expected_values) ->
      let query =
        Printf.sprintf
          {|{ __type(name: %S) { kind enumValues { name } } }|} enum_name
      in
      let json = exec_ok ~config query in
      let typ = json |> member "data" |> member "__type" in
      Alcotest.(check string)
        (enum_name ^ " kind") "ENUM"
        (typ |> member "kind" |> to_string);
      let actual_values =
        typ |> member "enumValues" |> to_list
        |> List.map (fun ev -> ev |> member "name" |> to_string)
      in
      List.iter
        (fun v ->
          Alcotest.(check bool)
            (enum_name ^ "." ^ v ^ " uppercase")
            true (is_uppercase_enum_name v))
        actual_values;
      Alcotest.(check (list string))
        (enum_name ^ " values") expected_values actual_values)
    expected_enums

(* The callers every Board root refuses, whatever Board reader the request
   carries: a Player, a Service and a caller whose permission set has no
   read. *)
let refused_callers () =
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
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

let test_authorization_denials () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let queries =
    [ ("boardSubBoards", "{ boardSubBoards { __typename } }")
    ; ("boardPost", {|{ boardPost(id: "p-missing") { __typename } }|})
    ; ("boardPosts", "{ boardPosts { count } }")
    ; ("boardPostMemories", "{ boardPostMemories { unreadableKeepers } }")
    ]
  in
  List.iter
    (fun (name, q) ->
      List.iter
        (fun (label, caller) ->
          Alcotest.(check bool)
            (Printf.sprintf "%s denied on Query.%s" label name)
            true
            (error_messages
               (exec_ok ~config ~caller ~board_reader:Board_access.Operator q)
             <> []))
        (refused_callers ()))
    queries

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

let sub_board_fields =
  "id subBoardId slug name description owner members access createdAt \
   postCount"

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
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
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
            (row |> member "subBoardId" |> to_string)
            (Board.Sub_board_id.to_string id))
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

(* Every field of [BoardPost]. *)
let post_fields =
  "id postId author authorKarma title body postKind visibility isSignal "
  ^ audience_fields
  ^ " classificationReason hearth threadId pinned votesUp votesDown votes \
     currentVote replyCount createdAt createdAtIso contentUpdatedAt updatedAt \
     updatedAtIso expiresAt origin { turnRef source } \
     closed { closedBy closedAt closedAtIso successorId \
     summary } flair { name emoji label } reactions { emoji count reacted \
     recentUserIds } supportedReactionEmojis attachmentIds attachments { \
     attachmentId } metaJson successionChainRootId chainDepth"

let read_post_root ~config ~caller ~board_reader ~fields post_id =
  exec_ok ~config ~caller ~board_reader
    (Printf.sprintf
       "{ boardPost(id: %S) { __typename ... on BoardPostFound { %s } ... on \
        BoardPostUnavailable { detail } } }"
       post_id fields)
  |> fun response ->
  Yojson.Safe.Util.(response |> member "data" |> member "boardPost")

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
         boardPosts(sortBy: RECENT) { count posts { %s } } \
         boardPost(id: %S) { ... on BoardPostFound { post { %s } comments { content \
         reactions { emoji } } } } }"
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
   The post has a vote and a reaction of the caller and stands second in a
   chain, so those values are not the ones a post without them has
   (RFC every-entity-is-a-node §3.1 point 4). *)
let test_post_node_is_the_listed_post () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let ok = function
    | Ok value -> value
    | Error err -> Alcotest.fail (Board.show_board_error err)
  in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let operator = Board_access.Operator in
  let first = create_post ~author:"alice" ~title:"Plan v1" "first" in
  let post_id =
    create_post ~author:"alice" ~hearth:"ops"
      ~meta_json:(`Assoc [ ("tag", `String "v2") ])
      ~title:"Plan v2" "[flair:insight] Hello @bob"
  in
  let direct =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Private"
      "for @bob only"
  in
  ok
    (Board_dispatch.set_closed ~post_id:first ~closed_by:"alice"
       ~successor:(Board.Successor post_id) ~summary:"continued" ());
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
  let read board_reader id =
    read_node ~config ~caller:worker ~board_reader ~on:"BoardPost"
      ~fields:post_fields (post_node_ref id)
  in
  let rows =
    exec_ok ~config ~caller:worker ~board_reader:(member_reader "bob")
      (Printf.sprintf
         "{ boardPosts(sortBy: RECENT) { posts { __typename %s } } }"
         post_fields)
    |> member "data" |> member "boardPosts" |> member "posts" |> to_list
  in
  Alcotest.(check int) "bob is listed every post" 3 (List.length rows);
  List.iter
    (fun row ->
      let id = row |> member "postId" |> to_string in
      let response = read (member_reader "bob") id in
      Alcotest.(check (list string)) "no error" [] (error_messages response);
      Alcotest.(check string) "node gives the listed row"
        (Yojson.Safe.to_string row)
        (Yojson.Safe.to_string (node_of response));
      Alcotest.(check string) "boardPost gives the listed row"
        (Yojson.Safe.to_string row)
        (Yojson.Safe.to_string
           (read_post_root ~config ~caller:worker ~board_reader:(member_reader "bob")
              ~fields:(Printf.sprintf "post { __typename %s }" post_fields)
              id
           |> member "post")))
    rows;
  let lock_waits ~limit fields =
    let module Hooks = Masc_board_handlers.Board_metrics_hooks in
    let quiet : Hooks.observer =
      { observe_persist_lock_acquire_sec = ignore
      ; observe_persist_lock_held_sec = ignore
      ; inc_dispatch_flusher_start_outcome = (fun () -> ())
      }
    in
    let taken = ref 0 in
    Hooks.set_observer { quiet with observe_persist_lock_held_sec = (fun _ -> incr taken) };
    Fun.protect ~finally:(fun () -> Hooks.set_observer quiet) (fun () ->
      let response =
        exec_ok ~config ~caller:worker ~board_reader:(member_reader "bob")
          (Printf.sprintf "{ boardPosts(sortBy: RECENT, limit: %d) { posts { %s } } }"
             limit fields)
      in
      Alcotest.(check (list string)) "no error" [] (error_messages response));
    !taken
  in
  let listed = lock_waits ~limit:3 "postId title body author replyCount" in
  Alcotest.(check int) "votes take the write lock once for the page" (listed + 1)
    (lock_waits ~limit:3 "currentVote");
  Alcotest.(check int) "and once for a page of one post" (listed + 1)
    (lock_waits ~limit:1 "currentVote");
  Alcotest.(check int) "reactions take it once for the page" (listed + 1)
    (lock_waits ~limit:3 "reactions { emoji }");
  let node = node_of (read (member_reader "bob") post_id) in
  Alcotest.(check string) "the caller's vote" "UP"
    (node |> member "currentVote" |> to_string);
  Alcotest.(check (list bool)) "the caller's reaction" [ true ]
    (node |> member "reactions" |> to_list
    |> List.map (fun r -> r |> member "reacted" |> to_bool));
  Alcotest.(check int) "the author's karma" 1
    (node |> member "authorKarma" |> to_int);
  Alcotest.(check int) "the reply" 1 (node |> member "replyCount" |> to_int);
  Alcotest.(check int) "the place in the chain" 1
    (node |> member "chainDepth" |> to_int);
  let hidden = read (member_reader "charlie") direct in
  Alcotest.(check (list string)) "a hidden Direct post is no error" []
    (error_messages hidden);
  Alcotest.(check bool) "a hidden Direct post is null" true
    (node_of hidden = `Null);
  let root_detail () =
    let root =
      read_post_root ~config ~caller:worker ~board_reader:operator
        ~fields:"post { id }" post_id
    in
    Alcotest.(check string) "boardPost is unavailable" "BoardPostUnavailable"
      (root |> member "__typename" |> to_string);
    root |> member "detail" |> to_string
  in
  damage_file ~base_path Board.comments_path;
  ignore (root_detail () : string);
  Alcotest.(check string) "a post needs no comments" "BoardPost"
    (node_of (read operator post_id) |> member "__typename" |> to_string);
  damage_file ~base_path Board.persist_path;
  let unreadable = read operator post_id in
  Alcotest.(check (list string)) "node names the failure boardPost names"
    [ root_detail () ] (error_messages unreadable);
  Alcotest.(check bool) "an unread post is null" true
    (node_of unreadable = `Null)

let comment_node_ref comment_id =
  match Board.Comment_id.of_string comment_id with
  | Ok id -> Graphql_node_ref.Board (Graphql_node_ref.Comment id)
  | Error err -> Alcotest.fail (Board.show_board_error err)

(* Every field of [BoardComment]. *)
let comment_fields =
  "id commentId postId parentId author content " ^ audience_fields
  ^ " createdAt createdAtIso expiresAt votesUp votesDown votes currentVote \
     reactions { emoji count reacted recentUserIds } supportedReactionEmojis \
     attachmentIds attachments { attachmentId }"

(* [node(id:)] gives a comment as its post's thread does, and only to a reader
   of that post (RFC every-entity-is-a-node §3.1 point 4). *)
let test_comment_node_is_the_thread_comment () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let ok = function
    | Ok value -> value
    | Error err -> Alcotest.fail (Board.show_board_error err)
  in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let operator = Board_access.Operator in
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
    read_post_root ~config ~caller:worker ~board_reader:(member_reader "bob")
      ~fields:(Printf.sprintf "comments { __typename %s }" comment_fields)
      direct
    |> member "comments" |> to_list
  in
  Alcotest.(check (list string)) "the thread has both comments" [ root; reply ]
    (List.map (fun row -> row |> member "commentId" |> to_string) thread);
  List.iter
    (fun row ->
      let response = read (member_reader "bob") (row |> member "commentId" |> to_string) in
      Alcotest.(check (list string)) "no error" [] (error_messages response);
      Alcotest.(check string) "node gives the thread's row"
        (Yojson.Safe.to_string row)
        (Yojson.Safe.to_string (node_of response)))
    thread;
  let node = node_of (read (member_reader "bob") reply) in
  Alcotest.(check string) "the caller's vote" "DOWN"
    (node |> member "currentVote" |> to_string);
  Alcotest.(check (list bool)) "the caller's reaction" [ true ]
    (node |> member "reactions" |> to_list
    |> List.map (fun r -> r |> member "reacted" |> to_bool));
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
  is_absent "a comment deleted with its post" (read (member_reader "bob") reply);
  let fails_as_boardPost_does () =
    let detail =
      read_post_root ~config ~caller:worker ~board_reader:operator
        ~fields:"post { id }" kept
      |> member "detail" |> to_string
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
    "BoardComment"
    (node_of (read operator kept_comment) |> member "__typename" |> to_string)

let attachment_fields =
  "id attachmentId sha256 url mimeType kind bytes width height filename origin \
   createdAtUnix retention"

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
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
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
  let read ?(allow = true) id =
    read_node ~config ~caller:worker ~board_reader:(member_reader "bob")
      ~reads_attachment:(fun _ (meta : Attachment_store.meta) ->
        judged := meta.id :: !judged;
        Ok allow)
      ~on:"Attachment" ~fields:attachment_fields
      (Graphql_node_ref.Attachment id)
  in
  let on_post =
    read_post_root ~config ~caller:worker ~board_reader:(member_reader "bob")
      ~fields:(Printf.sprintf "post { attachments { __typename %s } }" attachment_fields)
      post_id
    |> member "post" |> member "attachments" |> to_list
  in
  let answer = read meta.id in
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
    read_post_root ~config ~caller:worker ~board_reader:(member_reader "bob")
      ~fields:
        (Printf.sprintf "comments { attachments { __typename %s } }" attachment_fields)
      post_id
    |> member "comments" |> to_list
    |> List.concat_map (fun comment -> comment |> member "attachments" |> to_list)
  in
  Alcotest.(check (list string)) "a comment gives the same attachment"
    (List.map Yojson.Safe.to_string on_post)
    (List.map Yojson.Safe.to_string on_comment);
  Alcotest.(check (list string)) "the judge saw this attachment" [ meta.id ] !judged;
  let refused label messages answer =
    Alcotest.(check (list string)) label messages (error_messages answer);
    Alcotest.(check bool) (label ^ ": null") true (node_of answer = `Null)
  in
  refused "no such attachment" [] (read ("att_" ^ String.make 64 '0'));
  refused "the judge refuses"
    [ "ephemeral attachment belongs to another keeper" ]
    (read ~allow:false meta.id);
  let sidecar =
    let store = Attachment_store.create ~base_path in
    let rec find dir =
      Sys.readdir dir |> Array.to_list
      |> List.concat_map (fun name ->
        let path = Filename.concat dir name in
        if Sys.is_directory path then find path
        else if String.starts_with ~prefix:meta.sha256 name
                && Filename.check_suffix name ".json" then [ path ]
        else [])
    in
    match find (Attachment_store.root_dir store) with
    | [ path ] -> path
    | paths -> Alcotest.failf "one metadata file, got %d" (List.length paths)
  in
  Fs_compat.save_file sidecar "{broken";
  refused "a damaged file" [ "attachment unreadable" ] (read meta.id)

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
      , Graphql_node_ref.Attachment attachment.id )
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

let test_board_sub_boards_and_reader_counts () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let operator = Board_access.Operator in
  let create_sb ~slug ~name ~access =
    match
      Board_dispatch.create_sub_board ~reader:operator ~slug ~name
        ~description:(name ^ " desc") ~owner:"owner-a" ~members:[ "member-b" ]
        ~access ()
    with
    | Ok sb -> Board.Sub_board_id.to_string sb.Board.id
    | Error err -> Alcotest.fail (Board.show_board_error err)
  in
  let sb_open = create_sb ~slug:"general" ~name:"General" ~access:Board.Open in
  let _sb_members =
    create_sb ~slug:"secret-room" ~name:"Secret Room" ~access:Board.Members_only
  in
  let _sb_owner =
    create_sb ~slug:"owner-desk" ~name:"Owner Desk" ~access:Board.Owner_only
  in
  ignore (create_post ~hearth:"general" ~title:"Public note" "visible to all");
  ignore
    (create_post ~author:"member-b" ~visibility:Board.Direct
       ~hearth:"secret-room" ~title:"Private DM" "for @bob only");
  let q =
    {|{
        boardSubBoards {
          __typename
          ... on BoardSubBoardsReady {
            subBoards { subBoardId slug name description owner members access postCount }
          }
        }
      }|}
  in
  let query_for reader =
    let resp = exec_ok ~config ~caller:worker ~board_reader:reader q in
    Alcotest.(check bool) "no errors" true (member "errors" resp = `Null);
    let node = resp |> member "data" |> member "boardSubBoards" in
    Alcotest.(check string)
      "ready union" "BoardSubBoardsReady"
      (node |> member "__typename" |> to_string);
    node |> member "subBoards" |> to_list
  in
  let outsider =
    Board_access.Workspace_member
      { actor_id = "charlie"; owned_keeper_ids = [] }
  in
  let outsider_rows = query_for outsider in
  Alcotest.(check int) "3 sub-boards" 3 (List.length outsider_rows);
  let find_by_slug slug rows =
    List.find (fun r -> String.equal (r |> member "slug" |> to_string) slug) rows
  in
  let gen = find_by_slug "general" outsider_rows in
  Alcotest.(check string) "subBoardId" sb_open (gen |> member "subBoardId" |> to_string);
  Alcotest.(check string) "OPEN enum" "OPEN" (gen |> member "access" |> to_string);
  Alcotest.(check int) "general count" 1 (gen |> member "postCount" |> to_int);
  let sec_outsider = find_by_slug "secret-room" outsider_rows in
  Alcotest.(check string)
    "MEMBERS_ONLY enum" "MEMBERS_ONLY"
    (sec_outsider |> member "access" |> to_string);
  Alcotest.(check int)
    "outsider cannot see Direct post in sub-board count" 0
    (sec_outsider |> member "postCount" |> to_int);
  let own_row = find_by_slug "owner-desk" outsider_rows in
  Alcotest.(check string)
    "OWNER_ONLY enum" "OWNER_ONLY"
    (own_row |> member "access" |> to_string);
  let bob_reader =
    Board_access.Workspace_member { actor_id = "bob"; owned_keeper_ids = [] }
  in
  let bob_rows = query_for bob_reader in
  let sec_bob = find_by_slug "secret-room" bob_rows in
  Alcotest.(check int)
    "addressed recipient sees Direct post in sub-board count" 1
    (sec_bob |> member "postCount" |> to_int)

let test_board_post_detail_and_direct_privacy () =
  with_board_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = Masc_test_deps.operator_caller () in
  let operator = Board_access.Operator in
  let post_id =
    create_post ~author:"alice" ~hearth:"ops"
      ~meta_json:(`Assoc [ ("tag", `String "v1") ])
      ~title:"Incident note" "[flair:insight] Hello @bob"
  in
  let c1 = add_comment ~reader:operator ~post_id ~author:"bob" "root comment" in
  let c2 =
    add_comment ~reader:operator ~post_id ~author:"alice" ~parent_id:c1
      "nested reply"
  in
  (match
     Board_dispatch.toggle_reaction ~reader:operator
       ~target_type:Board.Reaction_post ~target_id:post_id
       ~user_id:"user-board-1" ~emoji:"👍"
   with
   | Ok (_ : Board_dispatch.reaction_write) -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  (match
     Board_dispatch.vote ~reader:operator ~voter:"user-board-1" ~post_id
       ~direction:Board.Up
   with
   | Ok (_ : int) -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  let detail_q =
    Printf.sprintf
      {|{
          boardPost(id: %S, commentOffset: 1, commentLimit: 1) {
            __typename
            ... on BoardPostFound {
              post {
                postId author title body postKind visibility isSignal hearth
                votes currentVote metaJson
                flair { name emoji label }
                audience {
                  __typename
                  ... on BoardAudienceTargets { targets }
                  ... on BoardAudienceBroadcast { broadcast }
                }
                reactions { emoji count reacted }
              }
              comments { commentId parentId content }
              commentPage { offset returned total hasMore nextOffset }
              commentContext { threadOffset comment { commentId parentId } }
              commentRevision
              commentIntake {
                __typename
                ... on BoardCommentIntakeOpen { open }
                ... on BoardCommentIntakeClosed { closed { closedBy summary successorId } }
              }
            }
            ... on BoardPostNotFound { postId }
            ... on BoardPostInvalidPage { detail }
          }
        }|}
      post_id
  in
  let bob_reader =
    Board_access.Workspace_member { actor_id = "bob"; owned_keeper_ids = [] }
  in
  let resp = exec_ok ~config ~caller:worker ~board_reader:bob_reader detail_q in
  Alcotest.(check bool) "no errors" true (member "errors" resp = `Null);
  let node = resp |> member "data" |> member "boardPost" in
  Alcotest.(check string)
    "BoardPostFound" "BoardPostFound"
    (node |> member "__typename" |> to_string);
  let post = node |> member "post" in
  Alcotest.(check string) "postId" post_id (post |> member "postId" |> to_string);
  Alcotest.(check int) "votes 1" 1 (post |> member "votes" |> to_int);
  Alcotest.(check string) "currentVote UP" "UP" (post |> member "currentVote" |> to_string);
  let reactions = post |> member "reactions" |> to_list in
  Alcotest.(check int) "1 reaction summary" 1 (List.length reactions);
  Alcotest.(check string) "reaction emoji" "👍" (List.hd reactions |> member "emoji" |> to_string);
  Alcotest.(check int) "reaction count" 1 (List.hd reactions |> member "count" |> to_int);
  Alcotest.(check bool) "reaction reacted true" true (List.hd reactions |> member "reacted" |> to_bool);
  Alcotest.(check string) "flair" "insight" (post |> member "flair" |> member "name" |> to_string);
  Alcotest.(check string)
    "audience union" "BoardAudienceTargets"
    (post |> member "audience" |> member "__typename" |> to_string);
  Alcotest.(check (list string))
    "audience targets" [ "bob" ]
    (post |> member "audience" |> member "targets" |> to_list |> List.map to_string);
  let comments = node |> member "comments" |> to_list in
  Alcotest.(check int) "page size 1" 1 (List.length comments);
  Alcotest.(check string)
    "second comment returned" c2
    (List.hd comments |> member "commentId" |> to_string);
  let ctx = node |> member "commentContext" |> to_list in
  Alcotest.(check int)
    "commentContext includes parent ancestry + page item" 2 (List.length ctx);
  Alcotest.(check (list int))
    "threadOffsets" [ 0; 1 ]
    (List.map (fun r -> r |> member "threadOffset" |> to_int) ctx);
  let cp = node |> member "commentPage" in
  Alcotest.(check int) "offset" 1 (cp |> member "offset" |> to_int);
  Alcotest.(check int) "total" 2 (cp |> member "total" |> to_int);
  Alcotest.(check bool) "hasMore false" false (cp |> member "hasMore" |> to_bool);
  Alcotest.(check string)
    "intake open" "BoardCommentIntakeOpen"
    (node |> member "commentIntake" |> member "__typename" |> to_string);

  (* Invalid comment page returns BoardPostInvalidPage *)
  let bad_page_q =
    Printf.sprintf
      {|{ boardPost(id: %S, commentOffset: 99, commentLimit: 10) { __typename ... on BoardPostInvalidPage { detail } } }|}
      post_id
  in
  let bad_resp =
    exec_ok ~config ~caller:worker ~board_reader:bob_reader bad_page_q
  in
  Alcotest.(check string)
    "out-of-range offset -> BoardPostInvalidPage" "BoardPostInvalidPage"
    (bad_resp |> member "data" |> member "boardPost" |> member "__typename"
     |> to_string);

  (* Direct post privacy: non-addressed Workspace_member (even Admin!) gets BoardPostNotFound *)
  let dm_id =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Secret"
      "Private note for @keeper-bob"
  in
  let dm_q =
    Printf.sprintf
      {|{ boardPost(id: %S) { __typename ... on BoardPostFound { post { postId visibility } } ... on BoardPostNotFound { postId } } }|}
      dm_id
  in
  let non_addressed_admin =
    Board_access.Workspace_member
      { actor_id = "admin-other"; owned_keeper_ids = [ "keeper-other" ] }
  in
  let denied_dm =
    exec_ok ~config ~caller:admin ~board_reader:non_addressed_admin dm_q
  in
  Alcotest.(check string)
    "non-addressed Admin gets BoardPostNotFound on Direct post"
    "BoardPostNotFound"
    (denied_dm |> member "data" |> member "boardPost" |> member "__typename"
     |> to_string);
  let dm_oob_q =
    Printf.sprintf
      {|{ boardPost(id: %S, commentOffset: 99, commentLimit: 10) { __typename ... on BoardPostNotFound { postId } ... on BoardPostInvalidPage { detail } } }|}
      dm_id
  in
  let denied_dm_oob =
    exec_ok ~config ~caller:admin ~board_reader:non_addressed_admin dm_oob_q
  in
  Alcotest.(check string)
    "non-addressed Admin with out-of-range offset still gets BoardPostNotFound (no comment-count leak)"
    "BoardPostNotFound"
    (denied_dm_oob |> member "data" |> member "boardPost" |> member "__typename"
     |> to_string);
  let keeper_owner_reader =
    Board_access.Workspace_member
      { actor_id = "bob"; owned_keeper_ids = [ "keeper-bob" ] }
  in
  let allowed_dm =
    exec_ok ~config ~caller:worker ~board_reader:keeper_owner_reader dm_q
  in
  Alcotest.(check string)
    "keeper owner gets BoardPostFound on Direct post" "BoardPostFound"
    (allowed_dm |> member "data" |> member "boardPost" |> member "__typename"
     |> to_string);

  (* Comments that were not all read make a readable thread unavailable. A
     hidden post still answers as an absent one does. *)
  damage_file ~base_path Board.comments_path;
  let answer board_reader id =
    let node =
      exec_ok ~config ~caller:worker ~board_reader
        (Printf.sprintf
           {|{ boardPost(id: %S) { __typename ... on BoardPostUnavailable { detail } } }|}
           id)
      |> member "data" |> member "boardPost"
    in
    ( node |> member "__typename" |> to_string
    , node |> member "detail" |> to_string_option )
  in
  let answered = Alcotest.(pair string (option string)) in
  let unavailable =
    ("BoardPostUnavailable", Some "I/O error: Board data is unavailable.")
  in
  Alcotest.check answered "a readable thread names no file and no row"
    unavailable (answer bob_reader post_id);
  Alcotest.check answered "a hidden post stays not found"
    ("BoardPostNotFound", None) (answer non_addressed_admin dm_id);
  Alcotest.check answered "an absent post is not found"
    ("BoardPostNotFound", None)
    (answer bob_reader Board.Post_id.(to_string (generate ())));
  Alcotest.check answered "whoever may read it is told" unavailable
    (answer operator dm_id)

(* [commentContext] carries what a page's replies answer to, and the comment a
   link names, however far back they are. [commentRevision] changes with the
   thread's shape, not with its votes. *)
let test_board_post_comment_context_and_revision () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let reader = Board_access.Operator in
  let post_id = create_post ~author:"alice" ~title:"Long thread" "current state" in
  let add ?parent_id content =
    add_comment ~reader ~post_id ~author:"alice" ?parent_id content
  in
  let root = add "root" in
  let old_reply = add ~parent_id:root "old reply" in
  for n = 1 to 20 do
    ignore (add (string_of_int n) : string)
  done;
  let newest_reply = add ~parent_id:root "newest reply" in
  let read ?focus () =
    let focus =
      match focus with
      | None -> ""
      | Some id -> Printf.sprintf ", commentFocus: %S" id
    in
    let node =
      exec_ok ~config ~caller:worker ~board_reader:reader
        (Printf.sprintf
           {|{ boardPost(id: %S%s) { ... on BoardPostFound {
                comments { commentId } commentContext { comment { commentId } } commentRevision } } }|}
           post_id focus)
      |> member "data" |> member "boardPost"
    in
    let id row = row |> member "commentId" |> to_string in
    ( node |> member "comments" |> to_list |> List.map id
    , node |> member "commentContext" |> to_list
      |> List.map (fun row -> id (member "comment" row))
    , node |> member "commentRevision" |> to_string )
  in
  let page, context, revision = read () in
  Alcotest.(check (pair bool bool)) "the page holds the reply, not its old parent"
    (true, false)
    (List.mem newest_reply page, List.mem root page);
  Alcotest.(check (list string)) "the context adds the parent" (root :: page) context;
  let _, focused, _ = read ~focus:old_reply () in
  Alcotest.(check (list string)) "a focused comment joins it"
    (root :: old_reply :: page) focused;
  let _, absent, _ = read ~focus:"deleted-comment" () in
  Alcotest.(check (list string)) "an absent one changes nothing" context absent;
  (match
     Board_dispatch.vote_comment ~reader ~comment_id:newest_reply ~voter:"bob"
       ~direction:Board.Up
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  let _, _, after_vote = read () in
  Alcotest.(check string) "a vote keeps the revision" revision after_vote;
  ignore (add "one more" : string);
  let _, _, after_comment = read () in
  Alcotest.(check bool) "a comment changes it" false
    (String.equal revision after_comment)

(* A reader who names no page gets the end of the thread. *)
let test_board_post_opens_on_the_newest_comments () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let board_reader =
    Board_access.Workspace_member { actor_id = "bob"; owned_keeper_ids = [] }
  in
  let post_id = create_post ~author:"alice" ~title:"Long thread" "current state" in
  for n = 1 to 25 do
    ignore
      (add_comment ~reader:Board_access.Operator ~post_id ~author:"alice"
         (Printf.sprintf "comment %02d" n)
        : string)
  done;
  let read args =
    let node =
      exec_ok ~config ~caller:worker ~board_reader
        (Printf.sprintf
           {|{ boardPost(id: %S%s) { ... on BoardPostFound { comments { content } commentPage { offset total nextOffset } } } }|}
           post_id args)
      |> member "data" |> member "boardPost"
    in
    ( node |> member "comments" |> to_list |> List.map (fun c -> c |> member "content" |> to_string)
    , node |> member "commentPage" )
  in
  let numbered first last =
    List.init (last - first + 1) (fun i -> Printf.sprintf "comment %02d" (first + i))
  in
  let newest, page = read "" in
  Alcotest.(check (list string)) "the newest twenty" (numbered 6 25) newest;
  Alcotest.(check int) "they start at the sixth" 5 (page |> member "offset" |> to_int);
  Alcotest.(check int) "the whole thread is counted" 25 (page |> member "total" |> to_int);
  let oldest, page = read ", commentOffset: 0" in
  Alcotest.(check (list string)) "offset zero reads the oldest" (numbered 1 20) oldest;
  Alcotest.(check int) "and names the next page" 20 (page |> member "nextOffset" |> to_int);
  Alcotest.(check (list string)) "the end of the thread is an empty page" []
    (fst (read ", commentOffset: 25"))

let test_two_closed_posts_with_one_successor_are_one_chain () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let first = create_post ~author:"alice" ~title:"First" "one plan" in
  let second = create_post ~author:"alice" ~title:"Second" "another plan" in
  let joined = create_post ~author:"alice" ~title:"Joined" "both plans" in
  List.iter
    (fun post_id ->
      match
        Board_dispatch.set_closed ~post_id ~closed_by:"alice"
          ~successor:(Board.Successor joined) ~summary:"continued together" ()
      with
      | Ok () -> ()
      | Error err -> Alcotest.fail (Board.show_board_error err))
    [ first; second ];
  let page =
    exec_ok ~config
      ~caller:(make_worker_caller ~narrowing:Auth.Unnarrowed ())
      ~board_reader:Board_access.Operator
      {|{ boardPosts(sortBy: RECENT) { posts { postId successionChainRootId chainDepth } } }|}
  in
  let rows =
    page |> member "data" |> member "boardPosts" |> member "posts" |> to_list
    |> List.map (fun row ->
           ( row |> member "postId" |> to_string,
             ( row |> member "successionChainRootId" |> to_string_option,
               row |> member "chainDepth" |> to_int ) ))
  in
  let position = Alcotest.(option (pair (option string) int)) in
  List.iter
    (fun (label, post_id, depth) ->
      Alcotest.check position label
        (Some (Some first, depth))
        (List.assoc_opt post_id rows))
    [ ("first", first, 0); ("second", second, 0); ("joined", joined, 1) ]

let test_board_posts_filters_chains_and_direct_privacy () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let operator = Board_access.Operator in
  let sb_id =
    match
      Board_dispatch.create_sub_board ~reader:operator ~slug:"release"
        ~name:"Release" ~description:"Releases" ~owner:"alice" ~members:[]
        ~access:Board.Open ()
    with
    | Ok sb -> Board.Sub_board_id.to_string sb.Board.id
    | Error err -> Alcotest.fail (Board.show_board_error err)
  in
  let p_root =
    create_post ~author:"alice" ~hearth:"release" ~title:"Release v1"
      "Initial release plan"
  in
  let p_next =
    create_post ~author:"alice" ~hearth:"release" ~title:"Release v2"
      "Follow-up release plan"
  in
  (match
     Board_dispatch.set_closed ~post_id:p_root ~closed_by:"alice"
       ~successor:(Board.Successor p_next) ~summary:"continued in v2" ()
   with
   | Ok () -> ()
   | Error err -> Alcotest.fail (Board.show_board_error err));
  let _p_sys =
    create_post ~author:"system" ~post_kind:Board.System_post ~hearth:"release"
      ~title:"System tick" "noise"
  in
  let p_dm =
    create_post ~author:"alice" ~visibility:Board.Direct ~hearth:"release"
      ~title:"Secret release DM" "only for @bob"
  in
  let feed_q ~args =
    Printf.sprintf
      {|{
          boardPosts(%s) {
            count limit offset hasMore total sortBy signalOnly
            filteredOutCount signalScanTruncated successionChainScope
            posts { postId title successionChainRootId chainDepth }
          }
        }|}
      args
  in
  let charlie_reader =
    Board_access.Workspace_member
      { actor_id = "charlie"; owned_keeper_ids = [] }
  in
  (* 1. subBoard filter by subBoardId + signalOnly filters out System_post and hides Direct post *)
  let by_sb_id =
    exec_ok ~config ~caller:worker ~board_reader:charlie_reader
      (feed_q
         ~args:
           (Printf.sprintf {|subBoard: %S, signalOnly: true, sortBy: RECENT|}
              sb_id))
  in
  Alcotest.(check bool) "no errors" true (member "errors" by_sb_id = `Null);
  let page = by_sb_id |> member "data" |> member "boardPosts" in
  let ids =
    page |> member "posts" |> to_list
    |> List.map (fun p -> p |> member "postId" |> to_string)
  in
  Alcotest.(check bool) "Direct post hidden from outsider feed" false (List.mem p_dm ids);
  Alcotest.(check int) "only 2 human release posts visible" 2 (List.length ids);
  Alcotest.(check int)
    "system post counted in filteredOutCount" 1
    (page |> member "filteredOutCount" |> to_int);
  Alcotest.(check string)
    "successionChainScope FULL" "FULL"
    (page |> member "successionChainScope" |> to_string);
  let next_row =
    List.find
      (fun p -> String.equal (p |> member "postId" |> to_string) p_next)
      (page |> member "posts" |> to_list)
  in
  Alcotest.(check string)
    "successionChainRootId points to root" p_root
    (next_row |> member "successionChainRootId" |> to_string);
  Alcotest.(check int) "chainDepth 1" 1 (next_row |> member "chainDepth" |> to_int);
  (* The single read gives each chain post the position the list gives it
     (RFC every-entity-is-a-node §3.2 row 1). *)
  let chain_position json =
    ( json |> member "successionChainRootId" |> to_string_option,
      json |> member "chainDepth" |> to_int )
  in
  List.iter
    (fun post_id ->
      let list_row =
        List.find
          (fun p -> String.equal (p |> member "postId" |> to_string) post_id)
          (page |> member "posts" |> to_list)
      in
      let single =
        exec_ok ~config ~caller:worker ~board_reader:charlie_reader
          (Printf.sprintf
             {|{ boardPost(id: %S) { ... on BoardPostFound { post { successionChainRootId chainDepth } } } }|}
             post_id)
      in
      Alcotest.(check (pair (option string) int))
        (post_id ^ ": boardPost gives the list's chain position")
        (chain_position list_row)
        (chain_position
           (single |> member "data" |> member "boardPost" |> member "post")))
    [ p_root; p_next ];

  (* 2. Addressed recipient sees the Direct post in boardPosts *)
  let bob_reader =
    Board_access.Workspace_member { actor_id = "bob"; owned_keeper_ids = [] }
  in
  let bob_resp =
    exec_ok ~config ~caller:worker ~board_reader:bob_reader
      (feed_q ~args:{|subBoard: "release", excludeSystem: true, sortBy: RECENT|})
  in
  let bob_ids =
    bob_resp |> member "data" |> member "boardPosts" |> member "posts" |> to_list
    |> List.map (fun p -> p |> member "postId" |> to_string)
  in
  Alcotest.(check bool) "recipient sees Direct post" true (List.mem p_dm bob_ids);

  (* A hearth only a Direct post uses is a name, and names leak. *)
  ignore
    (create_post ~author:"alice" ~visibility:Board.Direct ~hearth:"acquisition"
       ~title:"Unannounced" "only for @bob" : string);
  let hearths board_reader =
    exec_ok ~config ~caller:worker ~board_reader "{ boardHearths { name } }"
    |> member "data" |> member "boardHearths" |> to_list
    |> List.map (fun h -> h |> member "name" |> to_string)
  in
  Alcotest.(check bool) "an outsider is not told the hearth" false
    (List.mem "acquisition" (hearths charlie_reader));
  Alcotest.(check bool) "the recipient is" true
    (List.mem "acquisition" (hearths bob_reader));

  (* 3. Unknown subBoard returns clean empty page *)
  let empty_resp =
    exec_ok ~config ~caller:worker ~board_reader:charlie_reader
      (feed_q ~args:{|subBoard: "sb-does-not-exist"|})
  in
  Alcotest.(check int)
    "unknown subBoard -> 0 posts" 0
    (empty_resp |> member "data" |> member "boardPosts" |> member "count"
     |> to_int);

  (* 5. Closed post reports BoardCommentIntakeClosed with successorId *)
  let closed_q =
    Printf.sprintf
      {|{
          boardPost(id: %S) {
            __typename
            ... on BoardPostFound {
              commentIntake {
                __typename
                ... on BoardCommentIntakeClosed { closed { closedBy successorId summary } }
              }
            }
          }
        }|}
      p_root
  in
  let closed_resp =
    exec_ok ~config ~caller:worker ~board_reader:charlie_reader closed_q
  in
  let intake =
    closed_resp |> member "data" |> member "boardPost" |> member "commentIntake"
  in
  Alcotest.(check string)
    "closed post intake union" "BoardCommentIntakeClosed"
    (intake |> member "__typename" |> to_string);
  Alcotest.(check string)
    "closed post successorId" p_next
    (intake |> member "closed" |> member "successorId" |> to_string);

  (* 4. Conflicting subBoard + hearth fails closed with GraphQL error *)
  let conflict_resp =
    exec_ok ~config ~caller:worker ~board_reader:charlie_reader
      (feed_q ~args:{|subBoard: "release", hearth: "ops"|})
  in
  Alcotest.(check bool)
    "conflicting subBoard + hearth returns error" true
    (List.length (conflict_resp |> member "errors" |> to_list) >= 1)

let test_signal_feed_judges_a_post_by_its_kind () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let by_a_person =
    create_post ~title:"Verify: login fix on staging" "please try it"
  in
  let by_a_keeper =
    create_post ~author:"keeper-a" ~post_kind:Board.Automation_post
      ~meta_json:(`Assoc [ ("kind", `String "verification") ])
      ~title:"[verify] login fix" "it works"
  in
  let (_ : string) =
    create_post ~author:"system" ~post_kind:Board.System_post
      ~title:"Login fix" "verification requested"
  in
  let feed =
    exec_ok ~config
      ~caller:(make_worker_caller ~narrowing:Auth.Unnarrowed ())
      ~board_reader:Board_access.Operator
      {|{ boardPosts(signalOnly: true, sortBy: RECENT) { filteredOutCount posts { postId } } }|}
    |> member "data" |> member "boardPosts"
  in
  Alcotest.(check (list string)) "people's and Keepers' posts are in the feed"
    (List.sort String.compare [ by_a_person; by_a_keeper ])
    (feed |> member "posts" |> to_list
     |> List.map (fun post -> post |> member "postId" |> to_string)
     |> List.sort String.compare);
  Alcotest.(check int) "MASC's own post is not" 1
    (feed |> member "filteredOutCount" |> to_int)

(* A chain through a Direct post the reader cannot see: the reader's chains
   stop at the hidden post, and boardPost and boardPosts give each visible
   post the same position (RFC every-entity-is-a-node §3.2 row 1). *)
let test_board_post_chain_matches_the_list_for_the_reader () =
  with_board_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let first = create_post ~author:"alice" ~title:"Plan v1" "first" in
  let hidden =
    create_post ~author:"alice" ~visibility:Board.Direct ~title:"Plan v2"
      "only for @bob"
  in
  let last = create_post ~author:"alice" ~title:"Plan v3" "last" in
  List.iter
    (fun (post_id, successor) ->
      match
        Board_dispatch.set_closed ~post_id ~closed_by:"alice"
          ~successor:(Board.Successor successor) ~summary:"continued" ()
      with
      | Ok () -> ()
      | Error err -> Alcotest.fail (Board.show_board_error err))
    [ (first, hidden); (hidden, last) ];
  let charlie =
    Board_access.Workspace_member { actor_id = "charlie"; owned_keeper_ids = [] }
  in
  let chain_position json =
    ( json |> member "successionChainRootId" |> to_string_option,
      json |> member "chainDepth" |> to_int )
  in
  let list_rows =
    exec_ok ~config ~caller:worker ~board_reader:charlie
      {|{ boardPosts(sortBy: RECENT) { posts { postId successionChainRootId chainDepth } } }|}
    |> member "data" |> member "boardPosts" |> member "posts" |> to_list
  in
  Alcotest.(check bool) "the reader does not see the Direct post" false
    (List.exists
       (fun row -> String.equal (row |> member "postId" |> to_string) hidden)
       list_rows);
  List.iter
    (fun (post_id, expected) ->
      let list_row =
        List.find
          (fun row -> String.equal (row |> member "postId" |> to_string) post_id)
          list_rows
      in
      let single =
        exec_ok ~config ~caller:worker ~board_reader:charlie
          (Printf.sprintf
             {|{ boardPost(id: %S) { ... on BoardPostFound { post { successionChainRootId chainDepth } } } }|}
             post_id)
        |> member "data" |> member "boardPost" |> member "post"
      in
      Alcotest.(check (pair (option string) int))
        (post_id ^ ": the list's position for this reader") expected
        (chain_position list_row);
      Alcotest.(check (pair (option string) int))
        (post_id ^ ": boardPost gives the same position") expected
        (chain_position single))
    [ (first, (Some first, 0)); (last, (None, 0)) ]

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
  Alcotest.run "graphql_board"
    [ ( "schema_and_auth"
      , [ Alcotest.test_case "field_permissions and uppercase enums" `Quick
            test_field_permissions_and_uppercase_enums
        ; Alcotest.test_case "Player, Service and narrowed worker denied" `Quick
            test_authorization_denials
        ; Alcotest.test_case "a Board Node refuses whom its root refuses" `Quick
            test_board_nodes_refuse_whom_their_roots_refuse
        ] )
    ; ( "board_reads"
      , [ Alcotest.test_case "Query.boardSubBoards reader-scoped postCount and access enum"
            `Quick test_board_sub_boards_and_reader_counts
        ; Alcotest.test_case "Query.boardPost comments, ancestry, invalid page, and Direct privacy"
            `Quick test_board_post_detail_and_direct_privacy
        ; Alcotest.test_case "Query.boardPost opens on the newest comments" `Quick
            test_board_post_opens_on_the_newest_comments
        ; Alcotest.test_case "Query.boardPost keeps a comment's ancestors and revision" `Quick
            test_board_post_comment_context_and_revision
        ; Alcotest.test_case "Query.boardPosts filters, subBoard, chains, and Direct privacy"
            `Quick test_board_posts_filters_chains_and_direct_privacy
        ; Alcotest.test_case "the signal feed judges a post by its kind" `Quick
            test_signal_feed_judges_a_post_by_its_kind
        ; Alcotest.test_case "two closed posts with one successor are one chain"
            `Quick test_two_closed_posts_with_one_successor_are_one_chain
        ; Alcotest.test_case "boardPost and boardPosts agree on a chain the reader sees in part"
            `Quick test_board_post_chain_matches_the_list_for_the_reader
        ; Alcotest.test_case "a Board query is answered on a worker" `Quick
            test_a_board_query_is_answered_on_a_worker
        ; Alcotest.test_case "a BoardPost Node is the listed post" `Quick
            test_post_node_is_the_listed_post
        ; Alcotest.test_case "a BoardComment Node is the thread's comment" `Quick
            test_comment_node_is_the_thread_comment
        ; Alcotest.test_case "a BoardSubBoard Node is the listed sub-board" `Quick
            test_sub_board_node_is_the_listed_sub_board
        ; Alcotest.test_case "an Attachment Node is the post's attachment" `Quick
            test_attachment_node_is_the_posts_attachment
        ; Alcotest.test_case "memories of one post are put together" `Quick
            test_memories_of_one_post_are_put_together
        ; Alcotest.test_case "memories are decoded once for a request" `Quick
            test_memories_are_decoded_once_for_a_request
        ] )
    ]
