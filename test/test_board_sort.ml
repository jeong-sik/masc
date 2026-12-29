(** Unit tests for the Board's post orders: the keys of {!Board_sort} and the
    store's indexes. *)

open Masc
module Board_sort = Masc_board_handlers.Board_sort

let post_id_exn s =
  match Board.Post_id.of_string s with
  | Ok id -> id
  | Error _ -> Alcotest.fail (Printf.sprintf "invalid post_id fixture: %s" s)

let agent_id_exn s =
  match Board.Agent_id.of_string s with
  | Ok id -> id
  | Error _ -> Alcotest.fail (Printf.sprintf "invalid agent_id fixture: %s" s)

(** Minimal fixture post. [votes_up]/[votes_down]/[reply_count]/[created_at]
    and the id are the only fields an order reads; everything else is a fixed
    placeholder. *)
let make_post ~id ~created_at ~votes_up ~votes_down ~reply_count () : Board.post =
  { id = post_id_exn id
  ; author = agent_id_exn "sort-test-author"
  ; title = ""
  ; body = "fixture"
  ; post_kind = Board.Human_post
  ; meta_json = None
  ; visibility = Board.Public
  ; audience = None
  ; created_at
  ; content_updated_at = created_at
  ; author_change_id = None
  ; direct_submission = None
  ; updated_at = created_at
  ; expires_at = created_at +. (30.0 *. Masc_time_constants.day)
  ; votes_up
  ; votes_down
  ; reply_count
  ; pinned = false
  ; hearth = None
  ; thread_id = None
  ; origin = None
  ; closed = None
  ; attachment_ids = []
  }

let ids posts =
  List.map (fun (post : Board.post) -> Board.Post_id.to_string post.id) posts

let sort_by_key ~key_of ~compare_key posts =
  List.sort (fun a b -> compare_key (key_of a) (key_of b)) posts

let sort_trending ~now =
  sort_by_key ~key_of:(Board_sort.trending_key ~now)
    ~compare_key:Board_sort.compare_trending_key

(* Regression for the pre-Board_sort formula ((net + reply_count * 2) /
   sqrt(age)), which let a heavily-downvoted, high-reply post outrank a
   cleanly upvoted, low-reply post of the same age (e.g. net -98 with 80
   replies beat net +40 with 0 replies). Trending must rank on net vote
   only. *)
let test_trending_ranks_net_vote_not_reply_count () =
  let now = 1_000_000.0 in
  let hour = Masc_time_constants.hour in
  let downvoted_high_reply =
    make_post ~id:"p-downvoted" ~created_at:(now -. hour) ~votes_up:1 ~votes_down:99
      ~reply_count:80 ()
  in
  let upvoted_low_reply =
    make_post ~id:"p-upvoted" ~created_at:(now -. hour) ~votes_up:40 ~votes_down:0
      ~reply_count:0 ()
  in
  Alcotest.(check (list string))
    "the upvoted post ranks first despite fewer replies"
    [ "p-upvoted"; "p-downvoted" ]
    (ids (sort_trending ~now [ downvoted_high_reply; upvoted_low_reply ]))

let test_trending_ties_fall_to_the_newer_post_then_the_id () =
  let now = 1_000_000.0 in
  let hour = Masc_time_constants.hour in
  (* net_vote / sqrt(age_hours) is 5.0 for every one of them (10/sqrt(4) =
     5/sqrt(1)) despite different ages and net votes. *)
  let older = make_post ~id:"p-older" ~created_at:(now -. (4.0 *. hour)) ~votes_up:10
      ~votes_down:0 ~reply_count:0 ()
  in
  let newer id = make_post ~id ~created_at:(now -. hour) ~votes_up:5 ~votes_down:0
      ~reply_count:3 ()
  in
  let posts = [ older; newer "p-newer-b"; newer "p-newer-a" ] in
  List.iter
    (fun post ->
      Alcotest.(check (float 0.0)) "the scores tie" 5.0
        (Board_sort.trending_key ~now post).score)
    posts;
  Alcotest.(check (list string)) "newer first, then the id"
    [ "p-newer-a"; "p-newer-b"; "p-older" ]
    (ids (sort_trending ~now posts))

let test_discussed_ranks_replies_then_the_newer_post_then_the_id () =
  let post id ~created_at ~reply_count =
    make_post ~id ~created_at ~votes_up:0 ~votes_down:0 ~reply_count ()
  in
  Alcotest.(check (list string)) "replies, then newer, then the id"
    [ "p-most"; "p-newer"; "p-older-a"; "p-older-b" ]
    (ids
       (sort_by_key ~key_of:Board_sort.discussed_key
          ~compare_key:Board_sort.compare_discussed_key
          [ post "p-older-b" ~created_at:10.0 ~reply_count:2
          ; post "p-newer" ~created_at:20.0 ~reply_count:2
          ; post "p-older-a" ~created_at:10.0 ~reply_count:2
          ; post "p-most" ~created_at:1.0 ~reply_count:9
          ]))

let test_post_indexes_hold_total_orders () =
  let now = 1_000_000.0 in
  let post id ~age ~votes_up ~votes_down =
    make_post ~id ~created_at:(now -. age) ~votes_up ~votes_down ~reply_count:0 ()
  in
  let posts =
    [ post "p-tie-c" ~age:50.0 ~votes_up:5 ~votes_down:0
    ; post "p-high" ~age:100.0 ~votes_up:10 ~votes_down:2
    ; post "p-tie-a" ~age:50.0 ~votes_up:5 ~votes_down:0
    ; post "p-tie-b" ~age:10.0 ~votes_up:5 ~votes_down:0
    ]
  in
  Alcotest.(check (list string))
    "Hot is net vote desc, created_at desc, then post_id asc"
    [ "p-high"; "p-tie-b"; "p-tie-a"; "p-tie-c" ]
    (Board.Hot_post_set.of_list (List.map Board.hot_post_key_of_post posts)
     |> Board.Hot_post_set.elements
     |> List.map (fun (key : Board.hot_post_key) -> key.post_id));
  Alcotest.(check (list string))
    "Recent is created_at desc, then post_id asc"
    [ "p-tie-b"; "p-tie-a"; "p-tie-c"; "p-high" ]
    (Board.Recent_post_set.of_list (List.map Board.recent_post_key_of_post posts)
     |> Board.Recent_post_set.elements
     |> List.map (fun (key : Board.recent_post_key) -> key.recent_post_id))

let test_indexed_reads_lifecycle_across_votes_deletions_and_reloads () =
  Eio_main.run @@ fun _env ->
  let base_path = Filename.temp_file "masc-board-sort-" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  let workspace_masc_dir = Filename.concat base_path Common.masc_dirname in
  Unix.mkdir workspace_masc_dir 0o700;
  Fun.protect
    ~finally:(fun () -> Unix.rmdir workspace_masc_dir; Unix.rmdir base_path)
  @@ fun () ->
  let store = Board.create_store ~base_path () in
  let now = 1_000_000.0 in
  let p1 =
    make_post ~id:"p-1" ~created_at:(now -. 30.0) ~votes_up:1 ~votes_down:0
      ~reply_count:0 ()
  in
  let p2 =
    make_post ~id:"p-2" ~created_at:(now -. 20.0) ~votes_up:2 ~votes_down:0
      ~reply_count:0 ()
  in
  let p3 =
    make_post ~id:"p-3" ~created_at:(now -. 10.0) ~votes_up:0 ~votes_down:0
      ~reply_count:0 ()
  in
  Board.put_post store p1;
  Board.put_post store p2;
  Board.put_post store p3;
  let hot_ids ?limit () =
    Board.list_posts store ?limit ()
    |> List.map (fun (p : Board.post) -> Board.Post_id.to_string p.id)
  in
  let recent_ids ~limit =
    Board.search_posts store ~predicate:(fun _ -> true) ~limit
    |> List.map (fun (p : Board.post) -> Board.Post_id.to_string p.id)
  in
  Alcotest.(check (list string))
    "initial hot order is p-2 (net +2), p-1 (net +1), p-3 (net 0)"
    [ "p-2"; "p-1"; "p-3" ]
    (hot_ids ());
  Alcotest.(check (list string))
    "initial limited hot order returns top 2"
    [ "p-2"; "p-1" ]
    (hot_ids ~limit:2 ());
  Alcotest.(check (list string))
    "initial recent search order is newest first"
    [ "p-3"; "p-2"; "p-1" ]
    (recent_ids ~limit:10);
  (* Vote flip: p-3 jumps to net +5, p-2 drops to net -1 without leaving stale keys *)
  Board.put_post store { p3 with votes_up = 5; votes_down = 0 };
  Board.put_post store { p2 with votes_up = 0; votes_down = 1 };
  Alcotest.(check (list string))
    "hot order after vote flip has no duplicates and ranks p-3, p-1, p-2"
    [ "p-3"; "p-1"; "p-2" ]
    (hot_ids ());
  (* Delete p-1 and rebuild index across reload *)
  Hashtbl.remove store.Board.posts "p-1";
  Board.unindex_hot_post store p1;
  Alcotest.(check (list string))
    "hot order after deletion omits p-1"
    [ "p-3"; "p-2" ]
    (hot_ids ());
  Board.rebuild_hot_post_index store;
  Alcotest.(check (list string))
    "hot order after rebuild matches expected table state"
    [ "p-3"; "p-2" ]
    (hot_ids ());
  Alcotest.(check (list string))
    "recent order after rebuild matches expected table state"
    [ "p-3"; "p-2" ]
    (recent_ids ~limit:10)

let test_updated_cursor_range_lifecycle () =
  Eio_main.run @@ fun _env ->
  let base_path = Filename.temp_dir "masc-board-cursor-" "" in
  Fun.protect ~finally:(fun () -> Unix.rmdir base_path) @@ fun () ->
  let store = Board.create_store ~base_path () in
  let post id created updated =
    { (make_post ~id ~created_at:created ~votes_up:0 ~votes_down:0 ~reply_count:0 ())
      with updated_at = updated }
  in
  let older = post "p-old" 1.0 10.0 in
  let tie_a = post "p-a" 2.0 20.0 in
  let tie_b = post "p-b" 3.0 20.0 in
  List.iter (Board.put_post store) [ tie_b; older; tie_a ];
  let ids cursor = Board.posts_after_cursor store cursor
    |> List.map (fun (p : Board.post) -> Board.Post_id.to_string p.id) in
  Alcotest.(check (list string)) "timestamp-only cursor includes all ties" [ "p-a"; "p-b" ] (ids (20.0, None));
  Alcotest.(check (list string)) "exact cursor is exclusive, ID breaks ties" [ "p-b" ] (ids (20.0, Some "p-a"));
  Alcotest.(check (list string)) "end cursor has no suffix" [] (ids (Board.current_post_cursor store));
  let updated = { older with updated_at = 30.0; reply_count = 1 } in
  Board.put_post store updated;
  Alcotest.(check (list string)) "an old post updated after cursor reappears" [ "p-old" ] (ids (20.0, Some "p-b"));
  Alcotest.(check (list string)) "the old index key is removed" [ "p-a"; "p-b"; "p-old" ] (ids (0.0, None));
  Board.put_post store older;
  Alcotest.(check (list string)) "rollback removes the attempted timestamp" [] (ids (20.0, Some "p-b"));
  Board.unindex_hot_post store tie_b;
  Hashtbl.remove store.Board.posts "p-b";
  Board.rebuild_hot_post_index store;
  Alcotest.(check (list string)) "delete and rebuild preserve range order" [ "p-old"; "p-a" ] (ids (0.0, None));
  Alcotest.(check (pair (float 0.0) (option string))) "head follows delete and rebuild"
    (20.0, Some "p-a") (Board.current_post_cursor store)
;;

(* An author's posts are found among that author's, whatever the others wrote,
   and the split follows a new author, a deletion and a rebuild. *)
let test_recent_posts_by_author_lifecycle () =
  Eio_main.run @@ fun _env ->
  let base_path = Filename.temp_dir "masc-board-author-" "" in
  Fun.protect ~finally:(fun () -> Unix.rmdir base_path) @@ fun () ->
  let store = Board.create_store ~base_path () in
  let post ~author id created_at =
    { (make_post ~id ~created_at ~votes_up:0 ~votes_down:0 ~reply_count:0 ())
      with author = agent_id_exn author }
  in
  let ada_old = post ~author:"ada" "p-ada-1" 1.0 in
  let ada_new = post ~author:"ada" "p-ada-2" 5.0 in
  let alias = post ~author:"Ada" "p-alias" 3.0 in
  List.iter (Board.put_post store) [ ada_new; alias; ada_old ];
  for index = 1 to 50 do
    Board.put_post store
      (post ~author:"bea" (Printf.sprintf "p-bea-%d" index) (10.0 +. float_of_int index))
  done;
  let asked = ref 0 in
  let by_ada ?(limit = 10) () =
    asked := 0;
    Board.recent_posts_by_author store ~limit ~author_matches:(fun author ->
      incr asked;
      String.equal "ada" (String.lowercase_ascii (Board.Agent_id.to_string author)))
    |> List.map (fun (p : Board.post) -> Board.Post_id.to_string p.id)
  in
  let ids = Alcotest.(list string) in
  Alcotest.check ids "both spellings, newest first" [ "p-ada-2"; "p-alias"; "p-ada-1" ] (by_ada ());
  Alcotest.(check int) "each author is asked about once" 3 !asked;
  Alcotest.check ids "the limit keeps the newest" [ "p-ada-2"; "p-alias" ] (by_ada ~limit:2 ());
  Alcotest.check ids "a nonpositive limit returns nothing" [] (by_ada ~limit:(-1) ());
  Board.put_post store { alias with author = agent_id_exn "bea" };
  Alcotest.check ids "a post given to another author leaves" [ "p-ada-2"; "p-ada-1" ] (by_ada ());
  Board.put_post store { ada_old with votes_up = 3 };
  Alcotest.check ids "a vote moves nothing" [ "p-ada-2"; "p-ada-1" ] (by_ada ());
  Hashtbl.remove store.Board.posts "p-ada-2";
  Board.unindex_hot_post store ada_new;
  Alcotest.check ids "a deleted post leaves" [ "p-ada-1" ] (by_ada ());
  Board.rebuild_hot_post_index store;
  Alcotest.check ids "a rebuild finds the same" [ "p-ada-1" ] (by_ada ());
  Hashtbl.remove store.Board.posts "p-ada-1";
  Board.unindex_hot_post store ada_old;
  Alcotest.check ids "the last post leaves" [] (by_ada ());
  Alcotest.(check int) "an author with no post is not asked about" 1 !asked
;;

let test_count_posts_in_window_uses_recent_index () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "masc-board-window-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Fs_compat.mkdir_p (Workspace.masc_dir (Workspace.default_config base_path));
  let store = Board.create_store ~base_path () in
  let count () = Board.count_posts_in_window store ~since:0. ~until:500. in
  Alcotest.(check (option int)) "source not loaded" None (count ());
  let load () = Masc_board_handlers.Board_votes_json.load_persisted_posts store in
  Alcotest.(check bool) "empty source loaded" true (load () = Ok 0);
  Alcotest.(check (option int)) "observed empty source" (Some 0) (count ());
  let add id created_at =
    Board.put_post store
      (make_post ~id ~created_at ~votes_up:0 ~votes_down:0 ~reply_count:0 ())
  in
  add "p-zero" 0.0;
  add "p-100" 100.0;
  add "p-200" 200.0;
  add "p-300" 300.0;
  add "p-350-stale" 350.0;
  add "p-400" 400.0;
  add "p-500" 500.0;
  (* Leave a dangling key in [recent_post_index] to verify stale pruning. *)
  Hashtbl.remove store.Board.posts "p-350-stale";
  let stale_key : Board.recent_post_key =
    { recent_created_at = 350.0; recent_post_id = "p-350-stale" }
  in
  Alcotest.(check bool)
    "stale key is present before window count"
    true
    (Board.Recent_post_set.mem stale_key store.Board.recent_post_index);
  Alcotest.(check (option int))
    "counts inclusive bounds and skips stale key"
    (Some 3)
    (Board.count_posts_in_window store ~since:200.0 ~until:400.0);
  Alcotest.(check bool)
    "stale key was pruned from recent_post_index"
    false
    (Board.Recent_post_set.mem stale_key store.Board.recent_post_index);
  Alcotest.(check (option int))
    "historical window skips newer posts cleanly"
    (Some 2)
    (Board.count_posts_in_window store ~since:100.0 ~until:200.0);
  Alcotest.(check (option int))
    "narrow interior window counts only matching post"
    (Some 1)
    (Board.count_posts_in_window store ~since:250.0 ~until:350.0);
  Alcotest.(check (option int))
    "negative-zero upper bound still includes post at +0.0"
    (Some 1)
    (Board.count_posts_in_window store ~since:(-1.0) ~until:(-0.0));
  Alcotest.(check (option int))
    "inverted window is unavailable"
    None
    (Board.count_posts_in_window store ~since:400.0 ~until:200.0);
  Alcotest.(check (option int))
    "NaN since bound is unavailable"
    None
    (Board.count_posts_in_window store ~since:Float.nan ~until:500.0);
  Alcotest.(check (option int))
    "NaN until bound is unavailable"
    None
    (Board.count_posts_in_window store ~since:100.0 ~until:Float.nan);
  let path = Board.persist_path store in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out -> output_string out "{broken\n");
  Alcotest.(check bool) "damaged source fails load" true (Result.is_error (load ()));
  Alcotest.(check (option int)) "partial post table supplies no total" None (count ());
  Out_channel.with_open_bin path (fun _ -> ());
  Alcotest.(check (option int)) "an edit alone is not a successful reload" None (count ());
  Alcotest.(check bool) "reloaded" true (load () = Ok 0);
  Alcotest.(check (option int)) "zero after recovery" (Some 0) (count ())
;;

let () =
  Alcotest.run "Board_sort"
    [ ( "trending"
      , [ Alcotest.test_case "ranks net vote, not reply count" `Quick
            test_trending_ranks_net_vote_not_reply_count
        ; Alcotest.test_case "ties fall to the newer post, then the id" `Quick
            test_trending_ties_fall_to_the_newer_post_then_the_id
        ; Alcotest.test_case "discussed ranks replies, newer posts, then ids" `Quick
            test_discussed_ranks_replies_then_the_newer_post_then_the_id
        ; Alcotest.test_case "the post indexes hold total orders" `Quick
            test_post_indexes_hold_total_orders
        ; Alcotest.test_case "updated cursor range lifecycle" `Quick test_updated_cursor_range_lifecycle
        ; Alcotest.test_case "indexed reads across votes, deletions, and reloads" `Quick
            test_indexed_reads_lifecycle_across_votes_deletions_and_reloads
        ; Alcotest.test_case "an author's recent posts across changes" `Quick
            test_recent_posts_by_author_lifecycle
        ; Alcotest.test_case "count_posts_in_window uses recent index" `Quick
            test_count_posts_in_window_uses_recent_index
        ] )
    ]
