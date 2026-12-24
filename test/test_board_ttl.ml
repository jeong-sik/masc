(** test_board_ttl.ml - Board TTL, permanent post, and post_kind classification tests *)

open Masc.Board

(* The store-level writers ask a recipient lookup; no name is declared here. *)
let get_created = function
  | Ok value -> value
  | Error failure ->
    Alcotest.fail (Masc.Board.Post_publication_failure.to_string failure)

let nobody_declared = Masc.Recipient_lookup.none_declared
let create_post store = create_post store ~lookup:nobody_declared
let add_comment store =
  add_comment store ~reader:Masc_board_handlers.Board_access.Operator
    ~lookup:nobody_declared

(* Every writing fixture loads posts and comments explicitly. Give each case
   its own workspace so that load cannot adopt another case's persisted rows. *)
let () = Mirage_crypto_rng_unix.use_default ()

let with_eio f () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "masc-test-board-ttl-" "" in
  Masc_test_deps.with_workspace base_path f

let load_sources store =
  List.iter (fun load ->
    match load store with
    | Ok _ -> ()
    | Error (path, cause) ->
      Alcotest.failf "board fixture load failed: %s (%s)" path (Printexc.to_string cause))
    [Masc_board_handlers.Board_votes_json.load_persisted_posts;
     Masc_board_handlers.Board_votes_json.load_persisted_comments];
  List.iter (fun reload -> match reload store with
    | Ok _ -> ()
    | Error error -> Alcotest.fail (show_board_error error))
    [reload_votes; reload_reactions];
  (* A scoped post asks the sub-board policy source, and [read_sub_boards] only
     answers once that source has been read. A fixture that loads posts,
     comments, votes and reactions alone leaves the source unobserved, so every
     write with [?hearth] fails with [Io_error "Board data is unavailable."].
     [reload_sub_boards] is what reads it; [read_sub_boards] never does. *)
  (match reload_sub_boards store with
   | Ok _ -> ()
   | Error (path, cause) ->
     Alcotest.failf "board fixture load failed: %s (%s)" path (Printexc.to_string cause))
;;

let test_default_ttl () =
  Alcotest.(check int) "default_ttl_hours is 0" 0 Limits.default_ttl_hours

(* Issue #8449 PR A: Board_dispatch.sort_order schema enum SSOT.
   Witness covers all 5 variants; adding a 6th constructor will fail
   compilation in [sort_order_to_string]. *)
let test_sort_order_witness_in_enum () =
  let module D = Masc.Board_dispatch in
  let witness s =
    let actual = D.sort_order_to_string s in
    if not (List.mem actual D.valid_sort_order_strings) then
      Alcotest.failf "sort_order_to_string %S not in valid_sort_order_strings" actual
  in
  witness D.Hot;
  witness D.Trending;
  witness D.Recent;
  witness D.Updated;
  witness D.Discussed;
  Alcotest.(check int) "count" 5
    (List.length D.valid_sort_order_strings)

let test_permanent_post () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  match
    create_post store ~author:"test-agent" ~content:"Permanent post"
      ~post_kind:Human_post ()
  with
  | Ok post ->
      Alcotest.(check (float 0.0)) "expires_at = 0.0" 0.0 post.expires_at
  | Error e -> Alcotest.fail (Post_publication_failure.to_string e)

let test_expiring_post () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  match
    create_post store ~author:"test-agent" ~content:"Expiring post"
      ~post_kind:Human_post ~ttl_hours:24 ()
  with
  | Ok post ->
      Alcotest.(check bool) "expires_at > 0.0" true (post.expires_at > 0.0)
  | Error e -> Alcotest.fail (Post_publication_failure.to_string e)

let test_sweeper_skips_permanent () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  (match
     create_post store ~author:"test-agent" ~content:"Permanent"
       ~post_kind:Human_post ()
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (Post_publication_failure.to_string e));
  let (removed_posts, _) = sweep store in
  Alcotest.(check int) "sweeper removed 0 permanent posts" 0 removed_posts

(* A sweep walks every post and comment only when one of them can have
   expired. What tells it so follows the rows that are added and loaded. *)
let test_a_sweep_knows_the_earliest_expiry () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let earliest label expected =
    match store.next_expiry with
    | Expires_no_earlier_than at -> Alcotest.(check (float 0.0)) label expected at
    | Expiry_unscanned -> Alcotest.failf "%s: nothing is known" label
  in
  let nothing_known label =
    match store.next_expiry with
    | Expiry_unscanned -> ()
    | Expires_no_earlier_than at -> Alcotest.failf "%s: no row before %f" label at
  in
  let post ?ttl_hours content =
    get_created
      (create_post store ~author:"test-agent" ~content ~post_kind:Human_post ?ttl_hours ())
  in
  let permanent = post "Permanent" in
  nothing_known "before the first sweep";
  Alcotest.(check (pair int int)) "nothing to sweep" (0, 0) (sweep store);
  earliest "a permanent post never expires" infinity;
  let late = post ~ttl_hours:3 "Three hours" in
  earliest "a post that expires is noted" late.expires_at;
  let reply =
    match
      add_comment store ~post_id:(Post_id.to_string permanent.id) ~author:"commenter"
        ~content:"One hour" ~ttl_hours:1 ()
    with
    | Ok comment -> comment
    | Error e -> Alcotest.fail (show_board_error e)
  in
  earliest "an earlier reply takes its place" reply.expires_at;
  let _ : post = post ~ttl_hours:2 "Two hours" in
  earliest "a later post does not" reply.expires_at;
  Alcotest.(check (pair int int)) "nothing has expired yet" (0, 0) (sweep store);
  earliest "and a sweep keeps what it knows" reply.expires_at;
  load_sources store;
  nothing_known "after a load";
  (* A row a full scan finds expired leaves, and the next one is the earliest. *)
  let reply_id = Comment_id.to_string reply.id in
  let loaded = Hashtbl.find store.comments reply_id in
  Hashtbl.replace store.comments reply_id { loaded with expires_at = 1.0 };
  Alcotest.(check (pair int int)) "the expired reply is swept" (0, 1) (sweep store);
  match store.next_expiry with
  | Expires_no_earlier_than at ->
    Alcotest.(check bool) "the two-hour post is next" true (at < late.expires_at)
  | Expiry_unscanned -> Alcotest.fail "the scan was not recorded"

(* A post and its dependent rows leave together, in the pass that expires it. *)
let test_sweep_removes_the_rows_of_an_expired_target () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post_id =
    match
      create_post store ~author:"test-agent"
        ~content:"Post with a reaction and a vote" ~post_kind:Human_post
        ~ttl_hours:1 ()
    with
    | Ok post -> Post_id.to_string post.id
    | Error e -> Alcotest.fail (Post_publication_failure.to_string e)
  in
  (match
     toggle_reaction store ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Reaction_post ~target_id:post_id
       ~user_id:"reactor-agent" ~emoji:"👍"
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (show_board_error e));
  (match vote store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"voter-agent" ~post_id ~direction:Up with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (show_board_error e));
  let post = Hashtbl.find store.posts post_id in
  Hashtbl.replace store.posts post_id { post with expires_at = 1.0 };
  let (removed_posts, _) = sweep store in
  Alcotest.(check int) "the expired post was swept" 1 removed_posts;
  Alcotest.(check int) "its reaction went with it" 0 (Hashtbl.length store.reactions);
  Alcotest.(check int) "its vote went with it" 0 (Hashtbl.length store.vote_log)

let test_same_id_expiry () =
  let base_path = Env_config_core.base_path () in
  let store = create_store ~base_path () in
  load_sources store;
  let reader = Masc_board_handlers.Board_access.Operator in
  let voter = "keeper:two.parts" in
  let parent = get_created (create_post store ~author:"parent" ~content:"thread"
      ~post_kind:Human_post ()) in
  let comment = Result.get_ok (add_comment store ~post_id:(Post_id.to_string parent.id)
      ~author:"reply" ~content:"retained" ()) in
  let comment_id = Comment_id.to_string comment.id in
  (* An imported post can share the raw id of a different thread's comment.
     Persist both before casting, so all writes use real source admission. *)
  let post = { parent with id = Result.get_ok (Post_id.of_string comment_id) } in
  Hashtbl.add store.posts comment_id post;
  Stdlib.incr store.post_count;
  store.rewrites_due <- Rewrites.singleton Posts;
  flush_dirty store;
  ignore (Result.get_ok (vote store ~reader ~voter ~post_id:comment_id ~direction:Down));
  ignore (Result.get_ok (vote_comment store ~reader ~voter ~comment_id ~direction:Up));
  List.iter (fun target_type ->
    ignore (Result.get_ok (toggle_reaction store ~reader ~target_type
      ~target_id:comment_id ~user_id:voter ~emoji:"👍")))
    [Reaction_post; Reaction_comment];
  Hashtbl.replace store.posts comment_id { post with expires_at = 1.0 };
  Alcotest.(check (pair int int)) "only the imported post expires" (1, 0) (sweep store);
  flush_dirty store;
  let reloaded = create_store ~base_path () in
  load_sources reloaded;
  Alcotest.(check bool) "no expired post" false (Hashtbl.mem reloaded.posts comment_id);
  Alcotest.(check int) "one retained vote" 1 (Hashtbl.length reloaded.vote_log);
  Alcotest.(check bool) "the surviving vote belongs to the comment" true
    (current_vote_for_comment reloaded ~voter ~comment_id = Ok (Some Up));
  Alcotest.(check int) "one retained reaction" 1 (Hashtbl.length reloaded.reactions);
  Hashtbl.iter (fun _ (reaction : reaction) ->
    Alcotest.(check bool) "reaction still points to the comment" true
      (reaction_target_equal reaction.target (Reaction_comment_target comment.id)))
    reloaded.reactions
;;

(* A target that is merely not in memory is not a deleted target. Posts load
   before votes and reactions, and a failed or partial post load leaves the
   table empty; reading that as "every vote is orphaned" is what emptied the
   live board on 2026-09-19, because the next snapshot wrote the pruned
   tables to disk. *)
let test_sweep_keeps_rows_whose_target_is_not_loaded () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post_id =
    match
      create_post store ~author:"test-agent" ~content:"Post that fails to load"
        ~post_kind:Human_post ()
    with
    | Ok post -> Post_id.to_string post.id
    | Error e -> Alcotest.fail (Post_publication_failure.to_string e)
  in
  (match
     toggle_reaction store ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Reaction_post ~target_id:post_id
       ~user_id:"reactor-agent" ~emoji:"👍"
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (show_board_error e));
  (match vote store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"voter-agent" ~post_id ~direction:Up with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (show_board_error e));
  Hashtbl.remove store.posts post_id;
  let (removed_posts, _) = sweep store in
  Alcotest.(check int) "nothing expired" 0 removed_posts;
  Alcotest.(check int) "the reaction stayed" 1 (Hashtbl.length store.reactions);
  Alcotest.(check int) "the vote stayed" 1 (Hashtbl.length store.vote_log)

(* A reply the sweeper removes leaves the post's reply count with it, so a
   listing never announces a reply no read can return. *)
let test_sweep_takes_an_expired_reply_out_of_the_post_count () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post_id =
    match
      create_post store ~author:"test-agent"
        ~content:"Post with a permanent and an expiring reply"
        ~post_kind:Human_post ()
    with
    | Ok post -> Post_id.to_string post.id
    | Error e -> Alcotest.fail (Post_publication_failure.to_string e)
  in
  let add_reply ~ttl_hours =
    match
      add_comment store ~post_id ~author:"commenter" ~content:("reply " ^ string_of_int ttl_hours) ~ttl_hours ()
    with
    | Ok comment -> Comment_id.to_string comment.id
    | Error e -> Alcotest.fail (show_board_error e)
  in
  let (_ : string) = add_reply ~ttl_hours:0 in
  let expiring_id = add_reply ~ttl_hours:1 in
  let reply_count () = (Hashtbl.find store.posts post_id).reply_count in
  Alcotest.(check int) "both replies counted" 2 (reply_count ());
  let expiring = Hashtbl.find store.comments expiring_id in
  Hashtbl.replace store.comments expiring_id { expiring with expires_at = 1.0 };
  let (_, removed_comments) = sweep store in
  Alcotest.(check int) "the expired reply was swept" 1 removed_comments;
  Alcotest.(check int) "the count follows the swept reply" 1 (reply_count ());
  Alcotest.(check int) "the count matches the replies a read returns" 1
    (match read_post_and_comments store ~post_id with
     | Ok (_, comments) -> List.length comments
     | Error e -> Alcotest.fail (show_board_read_error e))

(* A swept post takes its comments with it, or they strand with a dangling
   post_id no read can reach. *)
let test_sweep_cascades_an_expired_post_to_its_comments () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let post_id =
    match
      create_post store ~author:"test-agent"
        ~content:"Expiring post with a permanent reply" ~post_kind:Human_post
        ~ttl_hours:1 ()
    with
    | Ok post -> Post_id.to_string post.id
    | Error e -> Alcotest.fail (Post_publication_failure.to_string e)
  in
  let comment_id =
    match
      add_comment store ~post_id ~author:"commenter" ~content:"reply"
        ~ttl_hours:0 ()
    with
    | Ok comment -> Comment_id.to_string comment.id
    | Error e -> Alcotest.fail (show_board_error e)
  in
  (match
     toggle_reaction store ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Reaction_comment
       ~target_id:comment_id ~user_id:"reactor-agent" ~emoji:"👍"
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (show_board_error e));
  let post = Hashtbl.find store.posts post_id in
  Hashtbl.replace store.posts post_id { post with expires_at = 1.0 };
  let (removed_posts, removed_comments) = sweep store in
  Alcotest.(check int) "the expired post was swept" 1 removed_posts;
  Alcotest.(check int) "its reply went with it" 1 removed_comments;
  Alcotest.(check bool) "no dangling comment" false
    (Hashtbl.mem store.comments comment_id);
  Alcotest.(check int) "the reply's reaction went with it" 0
    (Hashtbl.length store.reactions)

(* Retained threads can predate a lower write-time cap. Build their rows
   with the same index and counts as a committed reply. The next flush puts it
   in the file. *)
let insert_filler_comment store (post : post) =
  let post_id = Post_id.to_string post.id in
  let author = Result.get_ok (Agent_id.of_string "commenter") in
  let comment =
    { patchbay_work = None
    ; id = Comment_id.generate ()
    ; post_id = post.id
    ; parent_id = None
    ; author
    ; content = "permanent reply"
    ; audience = None
    ; created_at = Unix.gettimeofday ()
    ; expires_at = 0.0
    ; votes_up = 0
    ; votes_down = 0
    ; attachment_ids = []
    }
  in
  let comment_key = Comment_id.to_string comment.id in
  Hashtbl.add store.comments comment_key comment;
  let existing =
    Hashtbl.find_opt store.comments_by_post post_id
    |> Option.value ~default:[]
  in
  Hashtbl.replace store.comments_by_post post_id (comment_key :: existing);
  let current_post = Hashtbl.find store.posts post_id in
  Hashtbl.replace store.posts post_id
    { current_post with
      reply_count = current_post.reply_count + 1
    ; updated_at = comment.created_at
    };
  store.rewrites_due <- Rewrites.(add Posts (add Comments store.rewrites_due));
  invalidate_post_caches store;
  invalidate_comment_caches store;
  comment_key
;;

let test_shared_expiry_budget () =
  let store = create_store ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let thread content = get_created (create_post store ~author:"writer" ~content
      ~post_kind:Human_post ()) in
  let first = thread "first" and second = thread "second" in
  let empty = thread "empty" and permanent = thread "permanent" in
  let id (post : post) = Post_id.to_string post.id in
  let limit = Limits.sweeper_batch_size in
  List.iter (fun parent ->
    for _ = 1 to limit do ignore (insert_filler_comment store parent) done;
    (* A missing lookup index must not allow an early parent removal. *)
    Hashtbl.remove store.comments_by_post (id parent))
    [first; second];
  let ordinary = insert_filler_comment store permanent in
  let comment = Hashtbl.find store.comments ordinary in
  Hashtbl.replace store.comments ordinary {comment with expires_at = 1.0};
  List.iter (fun parent ->
    let key = id parent in
    let row = Hashtbl.find store.posts key in
    Hashtbl.replace store.posts key {row with expires_at = 1.0})
    [empty; first; second];
  Alcotest.(check (pair int int)) "a childless post and one full batch" (2, limit)
    (sweep store);
  Alcotest.(check bool) "childless post is gone" false (Hashtbl.mem store.posts (id empty));
  Hashtbl.iter (fun _ (c : comment) ->
    Alcotest.(check bool) "every retained reply still has a parent" true
      (Hashtbl.mem store.posts (Post_id.to_string c.post_id))) store.comments;
  Alcotest.(check (pair int int)) "the other thread consumes the next batch" (1, limit)
    (sweep store);
  Alcotest.(check bool) "standalone expiry waits for capacity" true
    (Hashtbl.mem store.comments ordinary);
  Alcotest.(check (pair int int)) "standalone reply expires" (0, 1) (sweep store);
  Alcotest.(check int) "surviving post count follows the primary table" 0
    (Hashtbl.find store.posts (id permanent)).reply_count;
  Alcotest.(check int) "no dangling reply index" 0 (Hashtbl.length store.comments_by_post)
;;

let test_sweep_drains_a_post_larger_than_two_comment_batches () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  let unwrap = function
    | Ok value -> value
    | Error e -> Alcotest.fail (show_board_error e)
  in
  let post =
    get_created (create_post store ~author:"test-agent" ~content:"Large expired thread"
      ~post_kind:Human_post ~ttl_hours:1 ())
  in
  let post_id = Post_id.to_string post.id in
  let comment_count = (2 * Limits.sweeper_batch_size) + 1 in
  (* #39356 caps new writes. A retained thread can exceed the new cap. *)
  let comment_ids =
    List.init comment_count (fun _ -> insert_filler_comment store post)
  in
  (* The large retained thread must exist in canonical Comments before new
     votes/reactions can use it as a target. Keep the cap-bypass setup, then
     persist it once before exercising the real mutation and sweep paths. *)
  flush_dirty store;
  List.iter
    (fun comment_id ->
      ignore (unwrap (toggle_reaction store ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Reaction_comment
        ~target_id:comment_id ~user_id:"reactor-agent" ~emoji:"👍"));
      ignore (unwrap (vote_comment store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"voter-agent" ~comment_id
        ~direction:Up)))
    comment_ids;
  ignore (unwrap (toggle_reaction store ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Reaction_post
    ~target_id:post_id ~user_id:"reactor-agent" ~emoji:"👍"));
  ignore (unwrap (vote store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"voter-agent" ~post_id ~direction:Up));
  let current = Hashtbl.find store.posts post_id in
  Hashtbl.replace store.posts post_id { current with expires_at = 1.0 };
  Alcotest.(check bool) "votes and reactions leave no file due" true
    (Rewrites.is_empty store.rewrites_due);
  let reload () =
    reset_global_for_test ();
    global ()
  in
  let check_partial store expected_remaining =
    let removed_posts, removed_comments = sweep store in
    Alcotest.(check int) "post survives partial cascade" 0 removed_posts;
    Alcotest.(check int) "one comment batch removed" Limits.sweeper_batch_size
      removed_comments;
    Alcotest.(check int) "remaining comment rows" expected_remaining
      (Hashtbl.length store.comments);
    Alcotest.(check int) "surviving reply count" expected_remaining
      (Hashtbl.find store.posts post_id).reply_count;
    Alcotest.(check int) "surviving reply index" expected_remaining
      (List.length (Hashtbl.find store.comments_by_post post_id));
    Alcotest.(check int) "post and surviving reply reactions retained"
      (expected_remaining + 1) (Hashtbl.length store.reactions);
    Alcotest.(check int) "post and surviving reply votes retained"
      (expected_remaining + 1) (Hashtbl.length store.vote_log);
    Alcotest.(check int) "post count retained" 1 !(store.post_count);
    Alcotest.(check bool) "every file that held a removed row is due" true
      (Rewrites.equal store.rewrites_due
         (Rewrites.of_list [ Posts; Comments; Votes; Reactions ]));
    flush_dirty store;
    let resumed = reload () in
    Alcotest.(check int) "restart retains the unfinished expired parent" 1
      (Hashtbl.length resumed.posts);
    Alcotest.(check int) "restart retains only remaining replies" expected_remaining
      (Hashtbl.length resumed.comments);
    Alcotest.(check int) "restart rebuilds remaining reply count" expected_remaining
      (Hashtbl.find resumed.posts post_id).reply_count;
    Alcotest.(check int) "deleted reactions stay deleted after restart"
      (expected_remaining + 1) (Hashtbl.length resumed.reactions);
    Alcotest.(check int) "deleted votes stay deleted after restart"
      (expected_remaining + 1) (Hashtbl.length resumed.vote_log);
    resumed
  in
  let store = check_partial store (Limits.sweeper_batch_size + 1) in
  let store = check_partial store 1 in
  let removed_posts, removed_comments = sweep store in
  Alcotest.(check (pair int int)) "last reply and post leave together" (1, 1)
    (removed_posts, removed_comments);
  Alcotest.(check int) "no remaining comments" 0 (Hashtbl.length store.comments);
  Alcotest.(check int) "no remaining comment index" 0
    (Hashtbl.length store.comments_by_post);
  Alcotest.(check int) "no remaining posts" 0 (Hashtbl.length store.posts);
  Alcotest.(check int) "post count converged" 0 !(store.post_count);
  Alcotest.(check int) "all dependent reactions removed" 0
    (Hashtbl.length store.reactions);
  Alcotest.(check int) "all dependent votes removed" 0
    (Hashtbl.length store.vote_log);
  Alcotest.(check (pair int int)) "next sweep has no work" (0, 0) (sweep store);
  (* The files that could be written are done; the one that could not stays
     due, also when every table is already empty. *)
  let reaction_path = reactions_path store in
  Sys.remove reaction_path;
  Fs_compat.mkdir_p reaction_path;
  let errors_before = persist_error_count () in
  flush_dirty store;
  Alcotest.(check bool) "reaction write failure is observed" true
    (persist_error_count () > errors_before);
  Alcotest.(check bool) "only the reactions file stays due" true
    (Rewrites.equal store.rewrites_due (Rewrites.singleton Reactions));
  Unix.rmdir reaction_path;
  let finished = reload () in
  Alcotest.(check int) "restart has no posts" 0 (Hashtbl.length finished.posts);
  Alcotest.(check int) "restart has no comments" 0 (Hashtbl.length finished.comments);
  Alcotest.(check int) "restart has no reactions" 0 (Hashtbl.length finished.reactions);
  Alcotest.(check int) "restart has no votes" 0 (Hashtbl.length finished.vote_log)

let schedule_reset_timestamp_for_test = 0.0

let reset_sweep_schedule_for_test =
  Masc_board_handlers.Board_core_persist.reset_sweep_schedule_for_test

let sweep_schedule_timestamps_for_test =
  Masc_board_handlers.Board_core_persist.sweep_schedule_timestamps_for_test

let maybe_sweep_for_test = Masc_board_handlers.Board_core_persist.maybe_sweep

let flusher_schedule_dropped_count_for_test =
  Masc_board_handlers.Board_core_persist.flusher_schedule_dropped_count

let drain_flusher_inbox store =
  let rec loop acc =
    match Eio.Stream.take_nonblocking store.flusher_inbox with
    | None -> List.rev acc
    | Some msg -> loop (msg :: acc)
  in
  loop []

let check_one_sweep_and_flush label messages =
  let sweep_count, flush_count =
    List.fold_left
      (fun (sweeps, flushes) msg ->
         match msg with
         | Sweep -> (sweeps + 1, flushes)
         | Flush -> (sweeps, flushes + 1))
      (0, 0)
      messages
  in
  Alcotest.(check int) (label ^ " sweep count") 1 sweep_count;
  Alcotest.(check int) (label ^ " flush count") 1 flush_count

let test_maybe_sweep_updates_schedule_once () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  reset_sweep_schedule_for_test store;
  maybe_sweep_for_test store;
  let first_sweep, first_flush = sweep_schedule_timestamps_for_test store in
  Alcotest.(check bool) "sweep timestamp updated" true (first_sweep > 0.0);
  Alcotest.(check bool) "flush timestamp updated" true (first_flush > 0.0);
  maybe_sweep_for_test store;
  let second_sweep, second_flush = sweep_schedule_timestamps_for_test store in
  Alcotest.(check (float 0.0)) "sweep timestamp unchanged" first_sweep second_sweep;
  Alcotest.(check (float 0.0)) "flush timestamp unchanged" first_flush second_flush;
  check_one_sweep_and_flush "sequential" (drain_flusher_inbox store)

let test_maybe_sweep_concurrent_schedules_once () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  reset_sweep_schedule_for_test store;
  let callers = List.init 32 Fun.id in
  let _ =
    Eio.Fiber.List.map
      ~max_fibers:32
      (fun _ -> maybe_sweep_for_test store)
      callers
  in
  check_one_sweep_and_flush "concurrent" (drain_flusher_inbox store)

let test_maybe_sweep_full_inbox_rolls_back_schedule () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  reset_sweep_schedule_for_test store;
  for _ = 1 to store.flusher_inbox_capacity do
    Eio.Stream.add store.flusher_inbox Flush
  done;
  let dropped_before = flusher_schedule_dropped_count_for_test () in
  maybe_sweep_for_test store;
  let dropped_after = flusher_schedule_dropped_count_for_test () in
  let sweep_ts, flush_ts = sweep_schedule_timestamps_for_test store in
  Alcotest.(check int) "full inbox dropped scheduled messages" 2
    (dropped_after - dropped_before);
  Alcotest.(check (float 0.0))
    "sweep timestamp rolled back"
    schedule_reset_timestamp_for_test
    sweep_ts;
  Alcotest.(check (float 0.0))
    "flush timestamp rolled back"
    schedule_reset_timestamp_for_test
    flush_ts;
  Alcotest.(check int)
    "full inbox length unchanged"
    store.flusher_inbox_capacity
    (Eio.Stream.length store.flusher_inbox)

let test_maybe_sweep_keeps_store_capacity () =
  let key = "MASC_BOARD_FLUSHER_INBOX_CAPACITY" in
  let original = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () ->
      match original with
      | Some value -> Unix.putenv key value
      | None -> Unix.unsetenv key)
  @@ fun () ->
  let create capacity =
    Unix.putenv key (string_of_int capacity);
    let store = create_store ~base_path:(Env_config_core.base_path ()) () in
    reset_sweep_schedule_for_test store;
    Eio.Stream.add store.flusher_inbox Flush;
    Eio.Stream.add store.flusher_inbox Flush;
    store
  in
  let full = create 2 in
  let room = create 4 in
  let before = flusher_schedule_dropped_count_for_test () in
  Eio.Fiber.first
    (fun () -> maybe_sweep_for_test full)
    (fun () -> Eio_unix.sleep 1.0; Alcotest.fail "blocked on the original full inbox");
  Alcotest.(check int) "full store drops the whole batch" 2
    (flusher_schedule_dropped_count_for_test () - before);
  Unix.putenv key "2";
  maybe_sweep_for_test room;
  Alcotest.(check int) "larger store still accepts both messages" 4
    (Eio.Stream.length room.flusher_inbox)

let test_post_kind_direct_default () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  match
    create_post store ~author:"test-agent" ~content:"Human post"
      ~post_kind:Human_post ()
  with
  | Ok post ->
      let json = post_to_yojson post in
      let kind = Yojson.Safe.Util.(json |> member "post_kind" |> to_string) in
      Alcotest.(check string) "kind is direct" "direct" kind
  | Error e -> Alcotest.fail (Post_publication_failure.to_string e)

let test_post_kind_automation_contract () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  match
    create_post store ~author:"dashboard-harness-bot" ~content:"Harness post"
      ~visibility:Internal ~ttl_hours:1 ~hearth:"dashboard-harness"
      ~post_kind:Automation_post ()
  with
  | Ok post ->
      let json = post_to_yojson post in
      let kind = Yojson.Safe.Util.(json |> member "post_kind" |> to_string) in
      Alcotest.(check string) "kind is automation" "automation" kind
  | Error e -> Alcotest.fail (Post_publication_failure.to_string e)

let test_post_kind_system_contract () =
  let store = create_store
      ~base_path:(Env_config_core.base_path ()) () in
  load_sources store;
  match
    create_post store ~author:"operator" ~content:"System post"
      ~post_kind:System_post ()
  with
  | Ok post ->
      let json = post_to_yojson post in
      let kind = Yojson.Safe.Util.(json |> member "post_kind" |> to_string) in
      Alcotest.(check string) "kind is system" "system" kind
  | Error e -> Alcotest.fail (Post_publication_failure.to_string e)

let () =
  Alcotest.run "Board_TTL"
    [
      ( "ttl",
        [
          Alcotest.test_case "default TTL is 0" `Quick test_default_ttl;
          Alcotest.test_case "permanent post" `Quick
            (with_eio test_permanent_post);
          Alcotest.test_case "expiring post" `Quick
            (with_eio test_expiring_post);
          Alcotest.test_case "sweeper skips permanent" `Quick
            (with_eio test_sweeper_skips_permanent);
          Alcotest.test_case "a sweep knows the earliest expiry" `Quick
            (with_eio test_a_sweep_knows_the_earliest_expiry);
          Alcotest.test_case "sweep removes the rows of an expired target"
            `Quick
            (with_eio test_sweep_removes_the_rows_of_an_expired_target);
          Alcotest.test_case "expiry preserves another kind with the same id after reload"
            `Quick (with_eio test_same_id_expiry);
          Alcotest.test_case "sweep keeps rows whose target is not loaded"
            `Quick
            (with_eio test_sweep_keeps_rows_whose_target_is_not_loaded);
          Alcotest.test_case "sweep takes an expired reply out of the post count"
            `Quick
            (with_eio test_sweep_takes_an_expired_reply_out_of_the_post_count);
          Alcotest.test_case "sweep cascades an expired post to its comments"
            `Quick
            (with_eio test_sweep_cascades_an_expired_post_to_its_comments);
          Alcotest.test_case "expired threads share one reply budget without an index"
            `Quick (with_eio test_shared_expiry_budget);
          Alcotest.test_case "sweep drains a post larger than two comment batches"
            `Quick
            (with_eio test_sweep_drains_a_post_larger_than_two_comment_batches);
          Alcotest.test_case "maybe_sweep schedules once" `Quick
            (with_eio test_maybe_sweep_updates_schedule_once);
          Alcotest.test_case "maybe_sweep concurrent schedules once" `Quick
            (with_eio test_maybe_sweep_concurrent_schedules_once);
          Alcotest.test_case "maybe_sweep full inbox rolls back schedule" `Quick
            (with_eio test_maybe_sweep_full_inbox_rolls_back_schedule);
          Alcotest.test_case "maybe_sweep uses each store's original capacity" `Quick
            (with_eio test_maybe_sweep_keeps_store_capacity);
        ] );
      ( "sort_order_ssot",
        [
          Alcotest.test_case "witness covers all 5 variants" `Quick
            test_sort_order_witness_in_enum;
        ] );
      ( "post_kind",
        [
          Alcotest.test_case "direct default" `Quick
            (with_eio test_post_kind_direct_default);
          Alcotest.test_case "automation contract" `Quick
            (with_eio test_post_kind_automation_contract);
          Alcotest.test_case "system contract" `Quick
            (with_eio test_post_kind_system_contract);
        ] );
    ]
