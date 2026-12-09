(** Actual posts-source admission, all-writer CAS, and unknown-write refusal.
    Fixtures load real files and use the public Board producers. No fabricated
    load result or cursor grants write authority. *)

open Masc

module Rows = Masc_board_handlers.Board_votes_json
module Paths = Masc_board_handlers.Board_paths
let () = Mirage_crypto_rng_unix.use_default ()

let rec remove_tree path =
  if Sys.file_exists path then
    if Sys.is_directory path then (
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path

let with_workspace test () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base = Filename.temp_dir "board-posts-source-" "" in
  let previous = Sys.getenv_opt "MASC_BASE_PATH" in
  Fun.protect
    ~finally:(fun () ->
      (match previous with
       | Some value -> Unix.putenv "MASC_BASE_PATH" value
       | None -> Unix.unsetenv "MASC_BASE_PATH");
      remove_tree base)
    (fun () ->
      Unix.putenv "MASC_BASE_PATH" base;
      test base (Common.masc_dir_from_base_path ~base_path:base))

let make_store base_path =
  Board.create_store ~base_path:base_path ()

let read_bytes path = In_channel.with_open_bin path In_channel.input_all
let write_bytes path bytes =
  Out_channel.with_open_bin path (fun out -> output_string out bytes)

(* The empty Present posts file most tests start from. Live loads need nothing
   else; a test that starts from an absent posts file skips this. *)
let present_empty_posts base_path =
  let workspace = Common.masc_dir_from_base_path ~base_path in
  if not (Sys.file_exists workspace) then Unix.mkdir workspace 0o700;
  Out_channel.with_open_gen [Open_wronly; Open_creat; Open_trunc; Open_binary] 0o600
    (Paths.posts_file ~workspace_masc_dir:workspace) (fun _ -> ())

let require_board = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Board.show_board_error error)

let require_post = function
  | Ok post -> post
  | Error error ->
    Alcotest.fail (Board.Post_publication_failure.to_string error)

let load_posts store expected =
  match Rows.load_persisted_posts store with
  | Ok count -> Alcotest.(check int) "actual rows loaded" expected count
  | Error (path, error) ->
    Alcotest.failf "load %s: %s" path (Printexc.to_string error)

let refuse_load store =
  match Rows.load_persisted_posts store with
  | Error _ -> ()
  | Ok count -> Alcotest.failf "unavailable source was admitted (%d rows)" count

let load_comments store expected =
  match Rows.load_persisted_comments store with
  | Ok count -> Alcotest.(check int) "actual comments loaded" expected count
  | Error (path, error) ->
    Alcotest.failf "load %s: %s" path (Printexc.to_string error)

let load_policy store = match Board.reload_sub_boards store with
  | Ok _ -> ()
  | Error (path, error) -> Alcotest.failf "load %s: %s" path (Printexc.to_string error)

let load_votes store = ignore (require_board (Board.reload_votes store))

let load_reactions store = ignore (require_board (Board.reload_reactions store))

let create ?hearth store body =
  Board.create_post store ~lookup:Recipient_lookup.none_declared
    ~author:"source-writer" ~content:body ~title:"source title" ~body
    ~post_kind:Board.Human_post ~ttl_hours:0 ?hearth ()

let edit store (post : Board.post) body =
  Board.update_post_with_outcome store
    ~lookup:Recipient_lookup.none_declared
    ~post_id:(Board.Post_id.to_string post.id) ~editor:"source-writer"
    ~content:body ~title:post.title ~body ()

let current store (post : Board.post) =
  match Board.read_post store ~post_id:(Board.Post_id.to_string post.id) with
  | Ok value -> value
  | Error _ -> Alcotest.fail "the expected public post is missing"

let require_pre_effect = function
  | Ok _ -> Alcotest.fail "unadmitted create succeeded"
  | Error failure ->
    (match Board.Post_publication_failure.effect_disposition failure with
     | Failure_effect.Proven_pre_effect -> ()
     | Failure_effect.Proven_post_effect | Failure_effect.Effect_outcome_unknown ->
       Alcotest.fail "refused source did not prove create was before effect");
    Alcotest.(check bool) "no committed creation receipt" true
      (Option.is_none (Board.Post_publication_failure.committed failure))

let require_io_refusal = function
  | Error (Board.Io_error _) -> ()
  | Error error -> Alcotest.fail (Board.show_board_error error)
  | Ok _ -> Alcotest.fail "unavailable source allowed a mutation"

let readable_observation store =
  match store.Board.posts_source with
  | Board.Posts_readable { observation; _ } -> observation
  | Board.Posts_unobserved | Board.Posts_refused _ | Board.Posts_unsettled _ ->
    Alcotest.fail "the source is not readable"

(* The bytes a snapshot holds, copied out for comparison with the file. *)
let content_string content =
  let length = Fs_compat.Private_jsonl_content.length content in
  let bytes = Bytes.create length in
  Fs_compat.Private_jsonl_content.blit content ~src_offset:0 bytes ~dst_offset:0 ~len:length;
  Bytes.unsafe_to_string bytes

let check_observed_bytes store =
  let observation = readable_observation store in
  Alcotest.(check string) "retained source is the actual complete file"
    (read_bytes (Board.persist_path store)) (content_string observation.snapshot.content);
  Alcotest.(check string) "source owns the captured path"
    (Board.persist_path store) observation.source_path

let reloaded base_path expected =
  let store = make_store base_path in
  load_posts store expected;
  store

let test_explicit_load_before_create base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  let path = Board.persist_path store in
  let empty = read_bytes path in
  require_pre_effect (create store "unobserved request");
  Alcotest.(check string) "refused create preserves the empty payload" empty
    (read_bytes path);
  Alcotest.(check int) "refused create published no row" 0
    (List.length (Board.list_posts store ()));
  load_posts store 0;
  Alcotest.(check string) "explicit load preserves the actual empty bytes" empty
    (read_bytes path);
  let post = require_post (create store "admitted request") in
  check_observed_bytes store;
  let fresh = reloaded base_path 1 in
  Alcotest.(check string) "only the admitted body was persisted"
    "admitted request" (current fresh post).body

let test_failed_root_capture_stays_refused base_path _workspace =
  let missing = Filename.concat base_path "not-created" in
  let store = make_store missing in
  refuse_load store;
  require_pre_effect (create store "missing root has no publication authority");
  require_io_refusal (Board.create_sub_board store ~slug:"no-root" ~name:"No root"
    ~description:"must not create a root" ~owner:"source-writer" ());
  Alcotest.(check bool) "failed capture creates no BasePath" false (Sys.file_exists missing);
  Unix.mkdir missing 0o700;
  refuse_load store;
  Alcotest.(check bool) "later root creation cannot heal this capture" false
    (Sys.file_exists (Common.masc_dir_from_base_path ~base_path:missing));
  present_empty_posts missing;
  let fresh = reloaded missing 0 in
  ignore (require_post (create fresh "new explicit capture can use the prepared root"))

let test_directory_replacement_stays_refused ~replace_root base_path workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  let original_post = require_post (create store "actual Present source before replacement") in
  let original = if replace_root then base_path else workspace in
  let backup = original ^ ".captured-backup" in
  Unix.rename original backup;
  Unix.mkdir original 0o700;
  Fun.protect
    ~finally:(fun () -> remove_tree original; Unix.rename backup original)
    (fun () ->
      refuse_load store;
      require_pre_effect (create store "replacement directory cannot replace authority");
      (match Rows.load_persisted_comments store with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "auxiliary load accepted a replacement directory");
      require_io_refusal (Board.create_sub_board store ~slug:"replaced" ~name:"Replaced"
        ~description:"must stay unwritten" ~owner:"source-writer" ());
      Alcotest.(check int) "refused reads and writers leave replacement empty" 0
        (Array.length (Sys.readdir original)));
  load_posts store 1;
  Alcotest.(check string) "restored source retains the original actual post"
    original_post.body (current store original_post).body;
  ignore (require_post (create store "restored physical identity remains usable"))

let test_sub_board_only_retains_the_state_directory base_path workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_policy store;
  let create_topic slug = Board.create_sub_board store ~slug ~name:slug
      ~description:"actual sub-board-only publication" ~owner:"source-writer" () in
  ignore (require_board (create_topic "first"));
  (match store.Board.posts_source with
   | Board.Posts_unobserved -> ()
   | Posts_readable _ | Posts_refused _ | Posts_unsettled _ ->
     Alcotest.fail "sub-board-only fixture must not manufacture a posts observation");
  require_io_refusal (Board.with_persist_lock store
    (fun () -> Board.require_posts_source_readable store));
  require_pre_effect (create store "a sub-board publication never authorizes posts");
  let path = Board.sub_boards_path store in
  let original_bytes = read_bytes path in
  let backup = workspace ^ ".sub-board-backup" in
  Unix.rename workspace backup;
  Unix.mkdir workspace 0o700;
  Fun.protect
    ~finally:(fun () -> remove_tree workspace; Unix.rename backup workspace)
    (fun () ->
      require_io_refusal (create_topic "second");
      Alcotest.(check int) "replacement remains empty without posts loading" 0
        (Array.length (Sys.readdir workspace));
      Alcotest.(check int) "refused sub-board was not published in memory" 1
        (List.length (Board.list_sub_boards store));
      Alcotest.(check string) "refused publication preserves the original actual rows"
        original_bytes (read_bytes (Filename.concat backup (Filename.basename path))));
  load_policy store;
  ignore (require_board (create_topic "second"));
  Alcotest.(check int) "restoring the actual directory permits a new publication" 2
    (List.length (Board.list_sub_boards store));
  let slugs = read_bytes path |> String.split_on_char '\n'
    |> List.filter (fun line -> not (String.equal line ""))
    |> List.map (fun line -> Yojson.Safe.(Util.(from_string line |> member "slug" |> to_string)))
    |> List.sort String.compare in
  Alcotest.(check (list string)) "both actual sub-board rows survive restoration"
    ["first"; "second"] slugs

let test_base_path_alias base_path _workspace =
  present_empty_posts base_path;
  let alias = Filename.concat base_path "root-alias" in
  Unix.symlink base_path alias;
  Fun.protect ~finally:(fun () -> Unix.unlink alias) (fun () ->
    let store = reloaded alias 0 in
    let post = require_post (create store "physical BasePath alias is allowed") in
    let fresh = reloaded base_path 1 in
    Alcotest.(check string) "alias and canonical BasePath share the real source"
      post.body (current fresh post).body)

let test_two_empty_present_observations base_path _workspace =
  present_empty_posts base_path;
  let first = make_store base_path and second = make_store base_path in
  load_posts first 0;
  load_posts second 0;
  let post = require_post (create first "first actual append") in
  let before = read_bytes (Board.persist_path first) in
  require_pre_effect (create second "stale empty Present request");
  Alcotest.(check string) "stale peer did not append or rewrite" before
    (read_bytes (Board.persist_path first));
  Alcotest.(check int) "stale peer did not silently adopt the other writer" 0
    (List.length (Board.list_posts second ()));
  load_posts second 1;
  Alcotest.(check string) "reload projects the actual other writer first"
    post.body (current second post).body;
  let next = require_post (create second "explicitly reloaded request") in
  let fresh = reloaded base_path 2 in
  Alcotest.(check string) "reloaded authority preserved the first post"
    post.body (current fresh post).body;
  Alcotest.(check string) "reloaded authority admitted the next post"
    next.body (current fresh next).body

let with_dangling_posts store test =
  let path = Board.persist_path store in
  let backup = path ^ ".original-source" in
  let target = Filename.concat (Filename.dirname path) "absent-posts-target.jsonl" in
  Unix.rename path backup;
  Unix.symlink target path;
  let binding = Unix.lstat path in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists backup then (
        (match Unix.lstat path with
         | _ -> Unix.unlink path
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ());
        Unix.rename backup path))
    (fun () -> test ~path ~target ~binding ~backup)

let check_dangling_posts ~path ~target ~binding =
  let current = Unix.lstat path in
  Alcotest.(check bool) "actual dangling source remains a symlink" true
    (current.Unix.st_kind = Unix.S_LNK);
  Alcotest.(check (pair int int)) "source link identity is preserved"
    (binding.Unix.st_dev, binding.Unix.st_ino) (current.Unix.st_dev, current.Unix.st_ino);
  Alcotest.(check string) "source link target is preserved" target (Unix.readlink path);
  (match Unix.lstat target with
   | _ -> Alcotest.fail "the absent external target gained a directory entry"
   | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ());
  Alcotest.(check bool) "no rewrite stage remains" false
    (Sys.readdir (Filename.dirname path) |> Array.exists (fun name ->
       String.starts_with ~prefix:".private_jsonl_" name))

let test_present_then_dangling_source base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  with_dangling_posts store (fun ~path ~target ~binding ~backup ->
    require_pre_effect (create store "must not replace an existing dangling source");
    check_dangling_posts ~path ~target ~binding;
    Alcotest.(check int) "refused source published no in-memory post" 0
      (List.length (Board.list_posts store ()));
    (* Restore the actual original Present leaf and cursor before retry. *)
    Unix.unlink path;
    Unix.rename backup path;
    let post = require_post (create store "retry after actual alias removal") in
    check_observed_bytes store;
    let fresh = reloaded base_path 1 in
    Alcotest.(check string) "only the later explicit publication survives"
      post.body (current fresh post).body)

let test_initial_dangling_source base_path workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  Fs_compat.mkdir_p workspace;
  with_dangling_posts store (fun ~path ~target ~binding ~backup:_ ->
    refuse_load store;
    (match store.Board.posts_source with
     | Board.Posts_refused {
         failure = Posts_transaction_failed
           (Fs_compat.Unexpected_transaction_file_kind Unix.S_LNK); _ } -> ()
     | _ -> Alcotest.fail "dangling source did not retain its actual typed refusal");
    require_pre_effect (create store "an existing alias is not initial absence");
    check_dangling_posts ~path ~target ~binding)

let tamper_same_cursor store (post : Board.post) =
  let path = Board.persist_path store in
  let before = read_bytes path in
  let tampered = { post with body = "body-bbbb" } in
  let bytes = Yojson.Safe.to_string (Board.post_to_yojson tampered) ^ "\n" in
  Alcotest.(check int) "tamper keeps the source length" (String.length before)
    (String.length bytes);
  let stat_before = Unix.stat path in
  Out_channel.with_open_gen [Open_wronly; Open_binary] 0o600 path
    (fun out -> output_string out bytes);
  let stat_after = Unix.stat path in
  Alcotest.(check (pair int int)) "tamper keeps the exact inode"
    (stat_before.Unix.st_dev, stat_before.Unix.st_ino)
    (stat_after.Unix.st_dev, stat_after.Unix.st_ino);
  Alcotest.(check int) "tamper keeps the file length"
    stat_before.Unix.st_size stat_after.Unix.st_size;
  bytes

let test_same_cursor_changed_bytes base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  let post = require_post (create store "body-aaaa") in
  let path = Board.persist_path store in
  let bytes = tamper_same_cursor store post in
  require_io_refusal (edit store post "must not replace changed bytes");
  Alcotest.(check string) "refused CAS preserves the external bytes" bytes
    (read_bytes path);
  Alcotest.(check string) "refused edit preserves prior published memory"
    post.body (current store post).body;
  load_posts store 1;
  Alcotest.(check string) "explicit reload projects the new actual bytes"
    "body-bbbb" (current store post).body;
  ignore (require_board (edit store post "authorized after explicit reload"));
  check_observed_bytes store

let test_same_cursor_append_refused base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  let post = require_post (create store "body-aaaa") in
  let bytes = tamper_same_cursor store post in
  require_pre_effect (create store "cannot append to unobserved changed bytes");
  Alcotest.(check string) "append compares the full source, not just its cursor"
    bytes (read_bytes (Board.persist_path store));
  Alcotest.(check string) "refused append does not adopt external content"
    post.body (current store post).body

let test_partial_then_missing base_path _workspace =
  present_empty_posts base_path;
  let writer = make_store base_path in
  load_posts writer 0;
  let first = require_post (create writer "accepted before malformed row") in
  let second = require_post (create writer "accepted after first row") in
  let path = Board.persist_path writer in
  let bytes = read_bytes path ^ "{}\n" in
  write_bytes path bytes;
  let reader = make_store base_path in
  refuse_load reader;
  Alcotest.(check string) "first valid display row retained"
    first.body (current reader first).body;
  Alcotest.(check string) "second valid display row retained"
    second.body (current reader second).body;
  require_pre_effect (create reader "partial load must not append");
  require_io_refusal (edit reader first "partial load must not overwrite");
  require_io_refusal
    (Board.delete_post reader ~authorization:Board.Operator_deletion ~post_id:(Board.Post_id.to_string first.id));
  Alcotest.(check string) "partial source is not cleaned or rewritten" bytes
    (read_bytes path);
  Sys.remove path;
  refuse_load reader;
  require_pre_effect (create reader "missing does not erase partial history");
  Alcotest.(check bool) "missing after refusal never recreates a payload" false
    (Sys.file_exists path)

let test_torn_tail_is_not_recovered base_path _workspace =
  present_empty_posts base_path;
  let writer = make_store base_path in
  load_posts writer 0;
  ignore (require_post (create writer "complete row before a torn tail"));
  let path = Board.persist_path writer in
  let bytes = read_bytes path ^ "{\"id\":\"unfinished" in
  write_bytes path bytes;
  let reader = make_store base_path in
  refuse_load reader;
  require_pre_effect (create reader "a normal request cannot recover a tail");
  Alcotest.(check string) "ordinary admission leaves every torn-tail byte" bytes
    (read_bytes path);
  refuse_load reader;
  Alcotest.(check string) "re-reading is not startup tail repair" bytes
    (read_bytes path)

let test_present_disappearance_is_retained base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  let post = require_post (create store "established present source") in
  load_posts store 1;
  let path = Board.persist_path store in
  Sys.remove path;
  require_io_refusal (edit store post "cannot overwrite missing source");
  refuse_load store;
  refuse_load store;
  require_pre_effect (create store "repeated Missing is not fresh authority");
  Alcotest.(check bool) "no payload was recreated" false (Sys.file_exists path)

let pieces content =
  List.rev (Fs_compat.Private_jsonl_content.fold_pieces content ~init:[]
    ~f:(fun acc ~offset:_ piece -> piece :: acc))

(* RFC a-board-ledger-snapshot-holds-pieces T3: the file grows by exactly the
   appended row, and the next snapshot is the previous pieces, as the same
   strings, plus that row. *)
let check_one_row_appended ~label ~path (before : Fs_compat.private_jsonl_snapshot)
    (after : Fs_compat.private_jsonl_snapshot) =
  let file = read_bytes path in
  let old = content_string before.content in
  Alcotest.(check string) (label ^ ": earlier rows are untouched") old
    (String.sub file 0 (String.length old));
  let row = String.sub file (String.length old) (String.length file - String.length old) in
  Alcotest.(check int) (label ^ ": the file grew by one row") 1
    (List.length (String.split_on_char '\n' row) - 1);
  Alcotest.(check string) (label ^ ": the snapshot holds the file") file (content_string after.content);
  let earlier = pieces before.content and now = pieces after.content in
  Alcotest.(check int) (label ^ ": one more piece") (List.length earlier + 1) (List.length now);
  Alcotest.(check bool) (label ^ ": earlier pieces are the same strings") true
    (List.for_all2 ( == ) earlier (List.filteri (fun index _ -> index < List.length earlier) now));
  Alcotest.(check string) (label ^ ": the new piece is the row") row (List.nth now (List.length earlier))

(* T3 for posts, and T4: a post appended after the read is found in the
   two-piece snapshot by the comment admission that reads it. *)
let test_post_append_adds_one_piece base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  load_comments store 0;
  let append label =
    let before = (readable_observation store).snapshot in
    let post = require_post (create store label) in
    check_one_row_appended ~label ~path:(Board.persist_path store) before
      (readable_observation store).snapshot;
    post in
  ignore (append "first post");
  let second = append "second post" in
  ignore (append "third post");
  ignore (require_board (Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store
    ~lookup:Recipient_lookup.none_declared ~post_id:(Board.Post_id.to_string second.id)
    ~author:"source-writer" ~content:"the admission finds the appended post" ~ttl_hours:0 ()))

let test_retained_snapshot_is_stale base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  let post = require_post (create store "before captured snapshot") in
  let snapshot = Board.with_persist_lock store (fun () ->
    Board.with_lock store (fun () -> Board.capture_posts_snapshot store)) in
  ignore (require_board (edit store post "newer actual edit"));
  let before = read_bytes (Board.persist_path store) in
  (match Board.with_persist_lock store (fun () ->
     Board.save_posts_snapshot store snapshot) with
   | Board.Posts_not_written { failure = Board.Posts_snapshot_stale; _ } -> ()
   | Board.Posts_not_written _ | Board.Posts_write_unknown _ | Board.Posts_written _ ->
     Alcotest.fail "old captured rows were not refused as stale");
  Alcotest.(check string) "stale capture never replaces the current source"
    before (read_bytes (Board.persist_path store));
  Alcotest.(check string) "stale capture preserves current published memory"
    "newer actual edit" (current store post).body;
  ignore (require_post (create store "still authorized after stale capture"));
  check_observed_bytes store

let durable_delete store (post : Board.post) =
  match Board.delete_post store ~authorization:Board.Operator_deletion ~post_id:(Board.Post_id.to_string post.id) with
  | Ok Board.Durable_deletion -> ()
  | Ok (Board.Deletion_decision_pending detail) -> Alcotest.fail detail
  | Ok (Board.Deletion_persistence_pending detail) -> Alcotest.fail detail
  | Error error -> Alcotest.fail (Board.show_board_error error)

let test_cross_writer_projection base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  load_comments store 0;
  load_votes store;
  load_reactions store;
  load_policy store;
  let topic = require_board (Board.create_sub_board store ~slug:"source-topic"
    ~name:"Source topic" ~description:"real policy source" ~owner:"source-writer" ()) in
  let first = require_post (create ~hearth:topic.slug store "first post") in
  let second = require_post (create store "second preserved post") in
  let first_id = Board.Post_id.to_string first.id in
  ignore (require_board (edit store first "edited first post"));
  require_board (Board.set_pinned store ~post_id:first_id ~pinned:true);
  require_board (Board.set_thread_id store ~post_id:first_id ~thread_id:"source-thread");
  require_board (Board.set_closed store ~post_id:first_id ~closed_by:"source-writer"
    ~successor:(Board.Successor (Board.Post_id.to_string second.id))
    ~summary:"continued by the second post" ());
  let closed = current store first in
  Alcotest.(check bool) "close was actually published" true (Option.is_some closed.closed);
  require_board (Board.reopen store ~post_id:first_id);
  let comment = require_board (Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store
    ~lookup:Recipient_lookup.none_declared ~post_id:first_id ~author:"source-reader"
    ~content:"persisted comment" ~ttl_hours:0 ()) in
  ignore (require_board (Board.vote store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"source-voter" ~post_id:first_id
    ~direction:Board.Up));
  ignore (require_board (Board.vote_comment store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"comment-voter"
    ~comment_id:(Board.Comment_id.to_string comment.id) ~direction:Board.Up));
  Board.flush_dirty store;
  (match require_board (Board.delete_sub_board ~authorization:Board.Operator_sub_board_deletion store
    ~sub_board_id:(Board.Sub_board_id.to_string topic.id)) with
   | Board.Durable_deletion -> ()
   | Board.Deletion_decision_pending detail | Board.Deletion_persistence_pending detail -> Alcotest.fail detail);
  Board.flush_dirty store;
  let order store = Board.list_posts store ()
    |> List.map (fun (post : Board.post) -> Board.Post_id.to_string post.id) in
  let expected_order = order store in
  let fresh = reloaded base_path 2 in
  load_comments fresh 1;
  let saved = current fresh first in
  Alcotest.(check string) "edit body survives every writer" "edited first post" saved.body;
  Alcotest.(check string) "post identity survives every writer" first_id
    (Board.Post_id.to_string saved.id);
  Alcotest.(check string) "author remains bound" "source-writer"
    (Board.Agent_id.to_string saved.author);
  Alcotest.(check bool) "pin persists" true saved.pinned;
  Alcotest.(check bool) "reopen persists" true (Option.is_none saved.closed);
  Alcotest.(check (option string)) "thread persists" (Some "source-thread") saved.thread_id;
  Alcotest.(check (option string)) "sub-board removal projects its posts" None saved.hearth;
  Alcotest.(check (pair int int)) "flushed counters persist" (1, 1)
    (saved.votes_up, saved.reply_count);
  Alcotest.(check (list string)) "public feed order survives reload" expected_order (order fresh);
  let saved_comment = require_board (Board.get_comment fresh
    ~comment_id:(Board.Comment_id.to_string comment.id)) in
  Alcotest.(check (pair string int)) "comment and its vote survive reload"
    (comment.content, 1) (saved_comment.content, saved_comment.votes_up);
  Alcotest.(check string) "second post remains unchanged" second.body (current fresh second).body;
  durable_delete store first;
  let after_first_delete = reloaded base_path 1 in
  Alcotest.(check string) "first delete preserves the second row"
    second.body (current after_first_delete second).body;
  durable_delete store second;
  Alcotest.(check string) "last delete persists the empty snapshot" ""
    (read_bytes (Board.persist_path store));
  let empty = reloaded base_path 0 in
  ignore (require_post (create empty "write after a real empty snapshot"));
  check_observed_bytes empty

type cleanup_fault = Ordinary_close | Timeout_close | Allocation_close

let fault_store ?(only_after_empty = false) base_path =
  present_empty_posts base_path;
  let workspace = Common.masc_dir_from_base_path ~base_path in
  let lock_path = Fs_compat.private_jsonl_lock_path
    (Paths.posts_file ~workspace_masc_dir:workspace) in
  let close_fault = ref None and sync_fault = ref false in
  let close_failures = ref 0 and sync_failures = ref 0 in
  let io : Fs_compat.private_jsonl_transaction_io_for_testing =
    { before_sync_parent = (fun _ ->
        if !sync_fault then (
          sync_fault := false;
          incr sync_failures;
          raise (Failure "injected actual rewrite-parent sync")))
    ; close_fd = (fun fd ->
        let actual = Unix.fstat fd and expected = Unix.stat lock_path in
        let stable_lock = actual.Unix.st_dev = expected.Unix.st_dev
          && actual.Unix.st_ino = expected.Unix.st_ino in
        Unix.close fd;
        let eligible = stable_lock && (not only_after_empty
          || String.equal "" (read_bytes (Paths.posts_file ~workspace_masc_dir:workspace))) in
        match eligible, !close_fault with
        | true, Some fault ->
          close_fault := None;
          incr close_failures;
          (match fault with
           | Ordinary_close -> raise (Failure "injected post-primary lock close")
           | Timeout_close -> raise Eio.Time.Timeout
           | Allocation_close -> raise Out_of_memory)
        | false, (Some _ | None) | true, None -> ())
    } in
  let store = Board.create_store_with_source_io_for_testing
    ~base_path ~io:{ posts = Some io } () in
  store, close_fault, sync_fault, close_failures, sync_failures

let expect_reserved fault operation =
  match operation () with
  | () -> Alcotest.fail "reserved descriptor cleanup was swallowed"
  | exception Eio.Time.Timeout ->
    (match fault with
     | Timeout_close -> ()
     | Ordinary_close | Allocation_close -> Alcotest.fail "wrong reserved exception")
  | exception Out_of_memory ->
    (match fault with
     | Allocation_close -> ()
     | Ordinary_close | Timeout_close -> Alcotest.fail "wrong reserved exception")

let check_known_settlement store =
  match store.Board.posts_source with
  | Board.Posts_readable { diagnostics; _ } when List.exists (function
      | Board.File_diagnostic { file = Posts_file;
          error = Fs_compat.Transaction_settlement_failed {
            primary = Fs_compat.Transaction_succeeded _; _ } } -> true
      | File_diagnostic _ | Workspace_diagnostic _ | Posts_guard_diagnostic _
      | Raised_diagnostic _ -> false)
      diagnostics -> ()
  | Board.Posts_readable _ | Posts_unobserved
  | Posts_refused _ | Posts_unsettled _ ->
    Alcotest.fail "known success lost its actual posts cleanup diagnostic"

let test_missing_read_preserves_reserved_cleanup base_path _workspace =
  let store, armed, _, fired, _ = fault_store base_path in
  load_posts store 0;
  ignore (require_post (create store "actual Present before disappearance"));
  Unix.unlink (Board.persist_path store);
  armed := Some Timeout_close;
  expect_reserved Timeout_close (fun () -> ignore (Rows.load_persisted_posts store));
  Alcotest.(check int) "Missing read settled the actual failing descriptor" 1 !fired;
  (match store.Board.posts_source with
   | Board.Posts_refused {
       last_observed = Posts_observed _; failure = Posts_missing; diagnostics } ->
     Alcotest.(check bool) "actual Missing read retains reserved posts cleanup" true
       (List.exists (function
          | Board.File_diagnostic { file = Posts_file;
              error = Fs_compat.Transaction_settlement_failed _ } -> true
          | File_diagnostic _ | Workspace_diagnostic _ | Posts_guard_diagnostic _
          | Raised_diagnostic _ -> false)
          diagnostics)
   | Posts_unobserved | Posts_readable _ | Posts_refused _ | Posts_unsettled _ ->
     Alcotest.fail "Missing refusal lost the actual read cleanup diagnostic");
  require_io_refusal (Board.with_persist_lock store
    (fun () -> Board.require_posts_source_readable store));
  Alcotest.(check bool) "reserved read refusal does not recreate payload" false
    (Sys.file_exists (Board.persist_path store))

let test_append_cleanup fault base_path _workspace =
  let store, armed, _, fired, _ = fault_store base_path in
  load_posts store 0;
  let before_errors = Board.persist_error_count () in
  armed := Some fault;
  (match fault with
   | Ordinary_close -> ignore (require_post (create store "committed before close failure"))
   | Timeout_close | Allocation_close ->
     expect_reserved fault (fun () -> ignore (create store "committed before close failure")));
  Alcotest.(check int) "known append counts its actual cleanup once"
    (before_errors + 1) (Board.persist_error_count ());
  Alcotest.(check int) "actual stable-lock descriptor failed once" 1 !fired;
  check_known_settlement store;
  check_observed_bytes store;
  let post = match Board.list_posts store () with
    | [post] -> post
    | [] | _ :: _ -> Alcotest.fail "known append was not published exactly once" in
  let fresh = reloaded base_path 1 in
  Alcotest.(check string) "fresh reload sees the committed append"
    post.body (current fresh post).body;
  ignore (require_post (create store "next append without replay"));
  ignore (reloaded base_path 2);
  Alcotest.(check int) "one-shot seam is no longer armed" 1 !fired

let test_rewrite_cleanup fault base_path _workspace =
  let store, armed, _, fired, _ = fault_store base_path in
  load_posts store 0;
  let post = require_post (create store "before committed rewrite") in
  armed := Some fault;
  (match fault with
   | Ordinary_close -> ignore (require_board (edit store post "committed rewrite"))
   | Timeout_close | Allocation_close ->
     expect_reserved fault (fun () -> ignore (edit store post "committed rewrite")));
  Alcotest.(check int) "actual stable-lock descriptor failed once" 1 !fired;
  check_known_settlement store;
  check_observed_bytes store;
  Alcotest.(check string) "known rewrite published before reserved rethrow"
    "committed rewrite" (current store post).body;
  let fresh = reloaded base_path 1 in
  Alcotest.(check string) "fresh reload sees exactly one rewritten row"
    "committed rewrite" (current fresh post).body;
  ignore (require_board (edit store post "next rewrite without replay"));
  ignore (require_post (create store "append after rewrite settlement"));
  let next = reloaded base_path 2 in
  Alcotest.(check string) "persistence mutex remains usable"
    "next rewrite without replay" (current next post).body;
  Alcotest.(check int) "cleanup injection stayed one-shot" 1 !fired

let require_unknown_parent_sync store =
  match store.Board.posts_source with
  | Board.Posts_unsettled {
      failure = Board.Posts_transaction_failed
        (Fs_compat.Rewrite_published_durability_unknown {
          failure = { operation = Fs_compat.Sync_rewrite_parent; _ }; _ }); _ } -> ()
  | Board.Posts_unobserved | Board.Posts_readable _ | Board.Posts_refused _
  | Board.Posts_unsettled _ ->
    Alcotest.fail "rename followed by parent-sync failure lost its unknown outcome"

let test_unknown_rewrite_cannot_be_read_clear base_path _workspace =
  let store, _, armed, _, fired = fault_store base_path in
  load_posts store 0;
  let post = require_post (create store "before unknown rewrite") in
  let post_id = Board.Post_id.to_string post.id in
  require_board (Board.set_thread_id store ~post_id ~thread_id:"pending-memory-canary");
  load_votes store;
  ignore (require_board (Board.vote store ~reader:Masc_board_handlers.Board_access.Operator
    ~voter:"pending-memory-voter" ~post_id ~direction:Board.Up));
  Alcotest.(check bool) "actual vote leaves a dirty parent snapshot" true
    (Board.with_lock store (fun () -> store.dirty_posts));
  armed := true;
  require_io_refusal (edit store post "published but durability unknown");
  Alcotest.(check int) "actual post-rename parent-sync hook failed once" 1 !fired;
  require_unknown_parent_sync store;
  let bytes = read_bytes (Board.persist_path store) in
  let disk_view = reloaded base_path 1 in
  Alcotest.(check string) "rename published the new bytes, not durable proof"
    "published but durability unknown" (current disk_view post).body;
  refuse_load store;
  require_unknown_parent_sync store;
  require_pre_effect (create store "ordinary reload cannot authorize another write");
  require_io_refusal (edit store post "cannot overwrite an unsettled effect");
  Alcotest.(check string) "display retains the old row without write authority"
    "before unknown rewrite" (current store post).body;
  Alcotest.(check bool) "unknown edit retains the pending dirty snapshot" true
    (Board.with_lock store (fun () -> store.dirty_posts));
  Board.flush_dirty store;
  Alcotest.(check string) "unknown source cannot be overwritten or cleaned" bytes
    (read_bytes (Board.persist_path store));
  require_unknown_parent_sync store;
  Alcotest.(check bool) "refused flush keeps the pending snapshot dirty" true
    (Board.with_lock store (fun () -> store.dirty_posts));
  Alcotest.(check string) "fresh load keeps the actual new body after refused flush"
    "published but durability unknown" (current (reloaded base_path 1) post).body

let jsonl_row_count path =
  read_bytes path |> String.split_on_char '\n'
  |> List.filter (fun line -> not (String.equal (String.trim line) ""))
  |> List.length

let test_flush_cleanup_preserves_later_work base_path _workspace =
  let store, armed, _, fired, _ = fault_store base_path in
  load_posts store 0;
  load_comments store 0;
  load_votes store;
  load_reactions store;
  let post = require_post (create store "flush batch source") in
  let post_id = Board.Post_id.to_string post.id in
  let comment = require_board (Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store
    ~lookup:Recipient_lookup.none_declared ~post_id ~author:"batch-reader"
    ~content:"comment awaiting its counter snapshot" ~ttl_hours:0 ()) in
  let comment_id = Board.Comment_id.to_string comment.id in
  List.iter (fun direction ->
    ignore (require_board (Board.vote store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"batch-voter" ~post_id ~direction));
    ignore (require_board (Board.vote_comment store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"batch-comment-voter"
      ~comment_id ~direction))) [Board.Up; Board.Down; Board.Up];
  require_board (Board.set_thread_id store ~post_id ~thread_id:"flush-batch-thread");
  let before = reloaded base_path 1 in
  load_comments before 1;
  let old_comment = require_board (Board.get_comment before ~comment_id) in
  Alcotest.(check int) "comment counter is not yet in its on-disk snapshot"
    0 old_comment.votes_up;
  let votes_path = Paths.store_file_path store Paths.Votes in
  Alcotest.(check int) "actual flips leave six append-only vote rows" 6
    (jsonl_row_count votes_path);
  let comments_before = read_bytes (Board.comments_path store) in
  armed := Some Timeout_close;
  expect_reserved Timeout_close (fun () -> Board.flush_dirty store);
  Alcotest.(check int) "posts settlement failed exactly once" 1 !fired;
  check_known_settlement store;
  check_observed_bytes store;
  let known_posts = content_string (readable_observation store).snapshot.content in
  Alcotest.(check string) "reserved posts cleanup stops before the comment snapshot"
    comments_before (read_bytes (Board.comments_path store));
  Alcotest.(check int) "reserved posts cleanup stops before votes compaction" 6
    (jsonl_row_count votes_path);
  (* Pending ledgers use the existing posts retry group. A separate retry may
     exact-CAS rewrite the known posts bytes while completing that work. *)
  Board.flush_dirty store;
  check_observed_bytes store;
  Alcotest.(check string) "separate grouped retry preserves exact known post bytes"
    known_posts (read_bytes (Board.persist_path store));
  Alcotest.(check (list string)) "retry neither duplicates nor recreates a post"
    [post_id] (List.map (fun (post : Board.post) -> Board.Post_id.to_string post.id)
      (Board.list_posts store ()));
  let fresh = reloaded base_path 1 in
  load_comments fresh 1;
  let saved_post = current fresh post in
  Alcotest.(check (pair int int)) "posts counters survive interrupted batch"
    (1, 1) (saved_post.votes_up, saved_post.reply_count);
  Alcotest.(check (option string)) "dirty thread projection was written"
    (Some "flush-batch-thread") saved_post.thread_id;
  let saved_comment = require_board (Board.get_comment fresh ~comment_id) in
  Alcotest.(check (pair string int)) "later comment snapshot was not lost"
    (comment.content, 1) (saved_comment.content, saved_comment.votes_up);
  Alcotest.(check int) "later votes compaction was not lost" 2
    (jsonl_row_count votes_path);
  Alcotest.(check int) "cleanup injection stayed one-shot" 1 !fired

let test_delete_cleanup_preserves_dependents base_path _workspace =
  let store, armed, _, fired, _ = fault_store ~only_after_empty:true base_path in
  load_posts store 0;
  load_comments store 0;
  load_votes store;
  load_reactions store;
  let post = require_post (create store "delete batch source") in
  let post_id = Board.Post_id.to_string post.id in
  let comment = require_board (Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store
    ~lookup:Recipient_lookup.none_declared ~post_id ~author:"delete-reader"
    ~content:"dependent comment on disk" ~ttl_hours:0 ()) in
  let comment_id = Board.Comment_id.to_string comment.id in
  ignore (require_board (Board.vote store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"delete-voter" ~post_id
    ~direction:Board.Up));
  ignore (require_board (Board.vote_comment store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"delete-comment-voter"
    ~comment_id ~direction:Board.Up));
  ignore (require_board (Board.toggle_reaction store ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
    ~target_id:post_id ~user_id:"delete-reactor" ~emoji:"👍"));
  ignore (require_board (Board.toggle_reaction store ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_comment
    ~target_id:comment_id ~user_id:"delete-comment-reactor" ~emoji:"👍"));
  Board.flush_dirty store;
  let dependents =
    [ Board.comments_path store
    ; Paths.store_file_path store Paths.Votes
    ; Board.reactions_path store ] in
  List.iter (fun path ->
    Alcotest.(check bool) "actual dependent payload exists before delete" true
      (String.length (read_bytes path) > 0)) dependents;
  let dependent_bytes = List.map (fun path -> path, read_bytes path) dependents in
  armed := Some Timeout_close;
  expect_reserved Timeout_close (fun () ->
    ignore (Board.delete_post store ~authorization:Board.Operator_deletion ~post_id));
  Alcotest.(check int) "delete posts settlement failed once" 1 !fired;
  check_known_settlement store;
  check_observed_bytes store;
  Alcotest.(check string) "known posts deletion is already on disk" ""
    (read_bytes (Board.persist_path store));
  Alcotest.(check int) "known deletion is already published" 0
    (List.length (Board.list_posts store ()));
  List.iter (fun (path, bytes) ->
    Alcotest.(check string) "reserved delete settlement stops all later dependent writes"
      bytes (read_bytes path)) dependent_bytes;
  Board.flush_dirty store;
  check_observed_bytes store;
  Alcotest.(check string) "separate grouped retry preserves the exact deleted posts state" ""
    (read_bytes (Board.persist_path store));
  Alcotest.(check int) "separate retry does not resurrect the deleted model" 0
    (List.length (Board.list_posts store ()));
  List.iter (fun path ->
    Alcotest.(check string) "dependent deletion was completed or retried" ""
      (read_bytes path)) dependents;
  let fresh = reloaded base_path 0 in
  load_comments fresh 0;
  Alcotest.(check int) "fresh reload has no orphan comments" 0
    (List.length (Board.list_comments fresh ()));
  ignore (require_post (create store "next write after settled deletion"));
  ignore (reloaded base_path 1)

let test_nonwrite_cleanup_preserves_reload base_path _workspace =
  let store, armed, _, fired, _ = fault_store base_path in
  load_posts store 0;
  let post = require_post (create store "body-aaaa") in
  let bytes = tamper_same_cursor store post in
  armed := Some Timeout_close;
  expect_reserved Timeout_close (fun () ->
    ignore (create store "known stale nonwrite before cleanup"));
  Alcotest.(check int) "nonwrite cleanup failed exactly once" 1 !fired;
  (match store.Board.posts_source with
   | Board.Posts_refused {
       failure = Board.Posts_transaction_failed
         (Fs_compat.Transaction_settlement_failed {
           primary = Fs_compat.Transaction_failed
             (Fs_compat.Transaction_content_changed _); _ }); _ } -> ()
   | Board.Posts_unobserved | Board.Posts_readable _ | Board.Posts_unsettled _
   | Board.Posts_refused _ ->
     Alcotest.fail "known pre-effect mismatch was not retained as a refusal");
  Alcotest.(check string) "nonwrite and cleanup preserve actual baseline" bytes
    (read_bytes (Board.persist_path store));
  Alcotest.(check int) "failed create published no phantom row" 1
    (List.length (Board.list_posts store ()));
  Alcotest.(check string) "failed create did not adopt the tampered row"
    post.body (current store post).body;
  load_posts store 1;
  Alcotest.(check string) "healthy reload projects the actual changed row"
    "body-bbbb" (current store post).body;
  ignore (require_post (create store "new write after nonwrite cleanup"));
  check_observed_bytes store;
  ignore (reloaded base_path 2)

let create_fusion_once store run_id =
  let origin : Board.post_origin =
    { turn_ref = Some (Ids.Turn_ref.make ~trace_id:run_id ~absolute_turn:1)
    ; source = Some "fusion"
    ; fusion_run_id = Some run_id
    ; fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "source-writer")) } in
  Board.create_post_once_by_fusion_run_id store ~lookup:Recipient_lookup.none_declared
    ~fusion_run_id:run_id ~author:"source-writer" ~content:("exact fusion request " ^ run_id)
    ~post_kind:Board.Human_post ~visibility:Board.Internal ~ttl_hours:0 ~origin ()

let test_fusion_cleanup_preserves_origin_mutex base_path _workspace =
  let store, armed, _, fired, _ = fault_store base_path in
  load_posts store 0;
  let create_once = create_fusion_once store in
  let run_id = "b1-cleanup-original" in
  armed := Some Timeout_close;
  expect_reserved Timeout_close (fun () -> ignore (create_once run_id));
  Alcotest.(check int) "Fusion cleanup failed once" 1 !fired;
  check_known_settlement store;
  check_observed_bytes store;
  let post = match Board.find_post_by_run_id store ~run_id with
    | Some post -> post
    | None -> Alcotest.fail "committed Fusion post lost its typed origin index" in
  let bytes = read_bytes (Board.persist_path store) in
  (match require_post (create_once run_id) with
   | Board.Post_already_present replay ->
     Alcotest.(check string) "exact Fusion replay returns the original identity"
       (Board.Post_id.to_string post.id) (Board.Post_id.to_string replay.id)
   | Board.Post_created _ -> Alcotest.fail "exact Fusion replay created another post");
  Alcotest.(check string) "exact replay adds no persisted row" bytes
    (read_bytes (Board.persist_path store));
  let next = match require_post (create_once "b1-cleanup-next") with
    | Board.Post_created creation -> creation.post
    | Board.Post_already_present _ -> Alcotest.fail "new Fusion run reused the old post" in
  let fresh = reloaded base_path 2 in
  Alcotest.(check string) "original Fusion post survives the next run"
    post.body (current fresh post).body;
  Alcotest.(check string) "new Fusion run commits after reserved cleanup"
    next.body (current fresh next).body;
  Alcotest.(check int) "Fusion cleanup remains one-shot" 1 !fired

let counting_io calls : Fs_compat.private_jsonl_transaction_io_for_testing =
  { before_sync_parent = (fun _ -> incr calls)
  ; close_fd = (fun fd -> incr calls; Unix.close fd) }

let test_fresh_workspace_accepts_every_writer base_path _workspace =
  let store = make_store base_path in
  load_posts store 0;
  load_comments store 0;
  load_votes store;
  load_reactions store;
  let post = require_post (create store "first post in a fresh workspace") in
  let post_id = Board.Post_id.to_string post.id in
  ignore (require_board (Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store ~lookup:Recipient_lookup.none_declared
    ~post_id ~author:"fresh-reader" ~content:"first comment" ~ttl_hours:0 ()));
  ignore (require_board (Board.vote store ~reader:Masc_board_handlers.Board_access.Operator ~voter:"fresh-voter" ~post_id ~direction:Board.Up));
  load_policy store;
  ignore (require_board (Board.create_sub_board store ~slug:"fresh" ~name:"fresh"
    ~description:"first topic in a fresh workspace" ~owner:"source-writer" ()));
  Board.flush_dirty store;
  let fresh = reloaded base_path 1 in
  load_comments fresh 1;
  Alcotest.(check string) "the first post persisted" post.body (current fresh post).body;
  Alcotest.(check (pair int int)) "the first vote and comment persisted" (1, 1)
    ((current fresh post).votes_up, (current fresh post).reply_count)

let test_auxiliary_writes_never_read_posts base_path _workspace =
  present_empty_posts base_path;
  let posts_calls = ref 0 in
  let store = Board.create_store_with_source_io_for_testing ~base_path
    ~io:{ posts = Some (counting_io posts_calls) } () in
  load_policy store;
  let create_topic slug = Board.create_sub_board store ~slug ~name:slug
    ~description:"auxiliary source without a posts load" ~owner:"source-writer" () in
  ignore (require_board (create_topic "auxiliary-only"));
  Alcotest.(check int) "auxiliary write never loads posts" 0 !posts_calls;
  require_io_refusal (Board.with_persist_lock store (fun () ->
    Board.require_posts_source_readable store));
  write_bytes (Board.persist_path store) "{}\n";
  refuse_load store;
  let before = !posts_calls in
  ignore (require_board (create_topic "posts-refused"));
  Alcotest.(check int) "auxiliary retry still does not load posts" before !posts_calls;
  (match store.Board.posts_source with
   | Board.Posts_refused { failure = Posts_rows_rejected [_]; _ } -> ()
   | _ -> Alcotest.fail "auxiliary success cleared the actual posts refusal");
  require_pre_effect (create store "auxiliary success grants no posts authority")

let test_unknown_stops_posts_source base_path workspace =
  present_empty_posts base_path;
  let posts_calls = ref 0 and armed = ref false in
  let posts_io : Fs_compat.private_jsonl_transaction_io_for_testing =
    { before_sync_parent = (fun _ ->
        incr posts_calls;
        if !armed then (
          armed := false;
          raise (Failure "actual unknown rewrite-parent sync")))
    ; close_fd = (fun fd -> incr posts_calls; Unix.close fd) } in
  let store = Board.create_store_with_source_io_for_testing ~base_path
    ~io:{ posts = Some posts_io } () in
  load_posts store 0;
  let post = require_post (create store "before unknown effect") in
  armed := true;
  require_io_refusal (edit store post "actual rename with unknown durability");
  require_unknown_parent_sync store;
  let retained = store.Board.posts_source in
  let before_posts = !posts_calls in
  let backup = workspace ^ ".unknown-original" in
  Unix.rename workspace backup;
  Unix.mkdir workspace 0o700;
  Fun.protect
    ~finally:(fun () -> Unix.rmdir workspace; Unix.rename backup workspace)
    (fun () ->
      refuse_load store;
      require_pre_effect (create store "unknown never rearms append");
      require_io_refusal (edit store post "unknown never rearms rewrite");
      require_io_refusal (Board.create_sub_board store ~slug:"unknown"
        ~name:"Unknown" ~description:"must remain absent" ~owner:"source-writer" ());
      Alcotest.(check int) "unsettled operations perform no posts IO" before_posts !posts_calls;
      Alcotest.(check bool) "unknown keeps the original immutable state value" true
        (store.Board.posts_source == retained);
      Alcotest.(check int) "replacement remains completely empty" 0
        (Array.length (Sys.readdir workspace)));
  refuse_load store;
  require_unknown_parent_sync store;
  Alcotest.(check int) "restoration still cannot clear unknown by posts IO" before_posts !posts_calls

let test_non_eio_source_inspection () =
  let base = Filename.temp_dir "board-posts-inspection-" "" in
  let workspace = Common.masc_dir_from_base_path ~base_path:base in
  Fun.protect ~finally:(fun () -> remove_tree base) (fun () ->
    let path = Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
        present_empty_posts base;
        let store = make_store base in
        load_posts store 0;
        ignore (require_post (create store "actual preflight row"));
        Board.persist_path store)) in
    (* Keeper's deploy preflight can run outside an Eio main scope. Read the
       real source there through the same lower-shell entrypoint it uses. *)
    let bytes = read_bytes path in
    (match Masc_board_handlers.Board_core.inspect_posts_source ~workspace_masc_dir:workspace with
     | Masc_board_handlers.Board_core.Inspected {
         observation = Observed_present {
           accepted_rows = 1; errors = []; framing = Complete_rows };
         settlement_diagnostic = None } -> ()
     | Masc_board_handlers.Board_core.Inspected _ | Masc_board_handlers.Board_core.Inspection_failed _ ->
       Alcotest.fail "non-Eio inspection did not read the complete source");
    Alcotest.(check string) "preflight preserves the actual producer bytes"
      bytes (read_bytes path);
    let partial = bytes ^ "{}\n" in
    write_bytes path partial;
    (match Masc_board_handlers.Board_core.inspect_posts_source ~workspace_masc_dir:workspace with
     | Masc_board_handlers.Board_core.Inspected {
         observation = Observed_present {
           accepted_rows = 1; errors = [_]; framing = Complete_rows };
         settlement_diagnostic = None } -> ()
     | Masc_board_handlers.Board_core.Inspected _ | Masc_board_handlers.Board_core.Inspection_failed _ ->
       Alcotest.fail "preflight lost the actual malformed-row refusal");
    Alcotest.(check string) "partial preflight preserves rejected-source bytes"
      partial (read_bytes path);
    let torn = bytes ^ "{" in
    write_bytes path torn;
    (match Masc_board_handlers.Board_core.inspect_posts_source ~workspace_masc_dir:workspace with
     | Masc_board_handlers.Board_core.Inspected {
         observation = Observed_present {
           accepted_rows = 1; errors = []; framing = Torn_tail { rows_end; end_offset } };
         settlement_diagnostic = None } ->
       Alcotest.(check int) "only complete producer bytes were decoded"
         (String.length bytes) rows_end;
       Alcotest.(check int) "torn observation retains the actual end offset"
         (String.length torn) end_offset
     | Masc_board_handlers.Board_core.Inspected _ | Masc_board_handlers.Board_core.Inspection_failed _ ->
       Alcotest.fail "preflight lost the incomplete-tail observation");
    Alcotest.(check string) "preflight never repairs the torn source"
      torn (read_bytes path))

let test_unknown_reserved_keeps_mutex_usable base_path _workspace =
  present_empty_posts base_path;
  let armed = ref false and fired = ref 0 in
  let io : Fs_compat.private_jsonl_transaction_io_for_testing =
    { before_sync_parent = (fun _ ->
        if !armed then (armed := false; incr fired; raise Eio.Time.Timeout))
    ; close_fd = Unix.close } in
  let store = Board.create_store_with_source_io_for_testing ~base_path
    ~io:{ posts = Some io } () in
  load_posts store 0;
  let post = require_post (create store "before reserved unknown") in
  armed := true;
  (match edit store post "reserved rename published" with
   | _ -> Alcotest.fail "reserved unknown did not rethrow"
   | exception Eio.Time.Timeout -> ());
  Alcotest.(check int) "reserved parent-sync hook failed once" 1 !fired;
  (match store.Board.posts_source with
   | Board.Posts_unsettled {
       failure = Board.Posts_transaction_failed
         (Fs_compat.Rewrite_published_durability_unknown {
            failure = { operation = Fs_compat.Sync_rewrite_parent;
                        exception_ = Eio.Time.Timeout; _ }; _ }); _ } -> ()
   | Board.Posts_unobserved | Board.Posts_readable _
   | Board.Posts_refused _ | Board.Posts_unsettled _ ->
     Alcotest.fail "reserved rename lost its unknown outcome");
  let file_before = read_bytes (Board.persist_path store) in
  ignore (Board.with_persist_lock store (fun () -> ()));
  ignore (Board.with_lock store (fun () -> "state lock usable"));
  require_io_refusal (edit store post "same-store retry remains refused");
  Board.flush_dirty store;
  require_unknown_parent_sync store;
  Alcotest.(check string) "unknown retry and flush keep the published bytes"
    file_before (read_bytes (Board.persist_path store));
  let next = reloaded base_path 1 in
  Alcotest.(check string) "fresh load observes the published reserved rewrite"
    "reserved rename published" (current next post).body;
  ignore (require_board (edit next post "edit through the fresh store"));
  Alcotest.(check string) "fresh store accepts a new edit without rearming the old one"
    "edit through the fresh store" (current (reloaded base_path 1) post).body

let test_explicit_raise_poisons_persist_only base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  let post = require_post (create store "before explicit poison") in
  let retained = store.Board.posts_source in
  (match Board.with_persist_lock store (fun () -> raise (Failure "explicit test raise")) with
   | _ -> Alcotest.fail "explicit raise did not propagate"
   | exception Failure message ->
     Alcotest.(check string) "explicit raise propagated" "explicit test raise" message);
  (match Board.with_persist_lock store (fun () -> ()) with
   | _ -> Alcotest.fail "poisoned persist mutex admitted a call"
   | exception Eio.Mutex.Poisoned _ -> ());
  Alcotest.(check bool) "poison changed no source state" true
    (store.Board.posts_source == retained);
  ignore (Board.with_lock store (fun () -> "state lock still usable"));
  Alcotest.(check string) "state reads still work"
    "before explicit poison" (current store post).body

(* task-4036: another writer's append left this store's observation stale.
   The append refusal froze that stale expectation, so every later post and
   comment returned the same cursor-mismatch pair until a restart. One
   reobservation must re-read the file, adopt the other writer's rows and
   accept the next write. *)
let require_stale_cursor_refusal store =
  match store.Board.posts_source with
  | Board.Posts_refused { failure = Board.Posts_transaction_failed (Fs_compat.Cursor_mismatch _); _ } -> ()
  | Board.Posts_unobserved | Board.Posts_readable _ | Board.Posts_refused _
  | Board.Posts_unsettled _ ->
    Alcotest.fail "another writer's append did not refuse the stale observation"

let comment store (post : Board.post) content =
  Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store
    ~lookup:Recipient_lookup.none_declared ~post_id:(Board.Post_id.to_string post.id)
    ~author:"source-writer" ~content ~ttl_hours:0 ()

let test_stale_observation_is_reobserved base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  load_comments store 0;
  let first = require_post (create store "first from this store") in
  let other = reloaded base_path 1 in
  let external_ = require_post (create other "appended by another writer") in
  let disk = read_bytes (Board.persist_path store) in
  require_pre_effect (create store "refused against the stale cursor");
  require_stale_cursor_refusal store;
  (* The frozen state: before reobservation every write keeps refusing. *)
  require_pre_effect (create store "still refused without a fresh read");
  require_io_refusal (comment store first "comment gated on posts authority");
  require_stale_cursor_refusal store;
  Alcotest.(check string) "refusals wrote nothing" disk (read_bytes (Board.persist_path store));
  require_board (Board.reobserve_posts store);
  check_observed_bytes store;
  Alcotest.(check string) "reobservation adopts the other writer's row"
    external_.body (current store external_).body;
  Alcotest.(check string) "reobservation keeps this store's row"
    first.body (current store first).body;
  let retained = store.Board.posts_source in
  require_board (Board.reobserve_posts store);
  Alcotest.(check bool) "a readable source is not read again" true
    (store.Board.posts_source == retained);
  let third = require_post (create store "accepted after reobservation") in
  ignore (require_board (comment store first "comment accepted after reobservation"));
  let fresh = reloaded base_path 3 in
  Alcotest.(check (list string)) "the file holds every writer's post exactly once"
    [ first.body; external_.body; third.body ]
    (List.map (fun (post : Board.post) -> (current fresh post).body) [ first; external_; third ])

let test_dispatch_writes_reobserve base_path _workspace =
  present_empty_posts base_path;
  Fun.protect
    ~finally:(fun () ->
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ())
    (fun () ->
      Result.get_ok (Board_dispatch.init_jsonl ~base_path
        ~recipient_lookup:Recipient_lookup.none_declared ());
      let store = Board_dispatch.backend () in
      let first = require_post (create store "post managed by Dispatch") in
      let post_id = Board.Post_id.to_string first.id in
      let cause_stale () =
        require_pre_effect (create store "refused against the stale cursor");
        require_stale_cursor_refusal store
      in
      let other = reloaded base_path 1 in
      let external_ = require_post (create other "external append before pin") in
      cause_stale ();
      require_board (Board_dispatch.set_pinned ~post_id ~pinned:true);
      (* Rows, not posts: the pin appended a third row for the first post. *)
      let other = reloaded base_path 3 in
      let new_author = "new-source-owner" in
      ignore (require_board (Board.update_post_with_outcome other
        ~lookup:Recipient_lookup.none_declared ~post_id ~editor:"source-writer"
        ~content:first.body ~new_author ()));
      cause_stale ();
      let authorize (post : Board.post) =
        if String.equal (Board.Agent_id.to_string post.author) "source-writer" then Ok ()
        else Error (Board.Unauthorized "post author changed")
      in
      (match Board_dispatch.set_closed ~authorize ~post_id ~closed_by:"source-writer"
         ~successor:Board.No_successor ~summary:"close by the previous owner" () with
       | Error (Board.Unauthorized _) -> ()
       | Error error -> Alcotest.fail (Board.show_board_error error)
       | Ok () -> Alcotest.fail "close accepted the previous owner after reobservation");
      let fresh = reloaded base_path 2 in
      let updated = current fresh first in
      Alcotest.(check bool) "pin survived concurrent edit" true updated.pinned;
      Alcotest.(check bool) "unauthorized close did not persist" true (Option.is_none updated.closed);
      Alcotest.(check string) "transferred owner kept" new_author
        (Board.Agent_id.to_string updated.author);
      Alcotest.(check string) "external append kept" external_.body (current fresh external_).body)

(* A vote, a reaction and a thread link each gate on a readable posts source.
   Reached first after another writer's append, each must reobserve on its
   own instead of refusing until some other entry point happens to run. *)
let test_dispatch_vote_reaction_thread_reobserve base_path _workspace =
  present_empty_posts base_path;
  Fun.protect
    ~finally:(fun () ->
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ())
    (fun () ->
      Result.get_ok (Board_dispatch.init_jsonl ~base_path
        ~recipient_lookup:Recipient_lookup.none_declared ());
      let store = Board_dispatch.backend () in
      let first = require_post (create store "post voted through Dispatch") in
      let post_id = Board.Post_id.to_string first.id in
      let reader = Masc_board_handlers.Board_access.Operator in
      let readable (store : Board.store) =
        match store.Board.posts_source with
        | Board.Posts_readable _ -> true
        | Board.Posts_unobserved | Board.Posts_refused _ | Board.Posts_unsettled _ -> false
      in
      let reload_complete () =
        let other = make_store base_path in
        (match Rows.load_persisted_posts other with
         | Ok _ -> ()
         | Error (path, error) -> Alcotest.failf "load %s: %s" path (Printexc.to_string error));
        other
      in
      let cause_stale () =
        ignore (require_post (create (reload_complete ()) "external append"));
        require_pre_effect (create store "refused against the stale cursor");
        require_stale_cursor_refusal store
      in
      cause_stale ();
      ignore (require_board (Board_dispatch.vote ~reader ~voter:"peer" ~post_id
        ~direction:Board.Up));
      Alcotest.(check bool) "vote reobserved the source" true (readable store);
      cause_stale ();
      ignore (require_board (Board_dispatch.toggle_reaction ~reader
        ~target_type:Board.Reaction_post ~target_id:post_id ~user_id:"peer" ~emoji:"👍"));
      Alcotest.(check bool) "reaction reobserved the source" true (readable store);
      cause_stale ();
      (* [set_thread_id] stays in memory until the flusher writes it, so the
         check is that the shared [write_post] entry reobserved first. *)
      require_board (Board_dispatch.set_thread_id ~post_id ~thread_id:"thread-4036");
      Alcotest.(check bool) "write_post reobserved the source" true (readable store);
      Alcotest.(check (option string)) "thread link applied" (Some "thread-4036")
        (current store first).thread_id;
      ignore (require_post (create store "a post after every entry point recovered")))

(* #55449: posts ask the predicate every source asks, so a read again that met
   another writer's lock is tried again. One process cannot contend with its
   own lock; the test writes the state that read leaves.

   A deletion that is pending forbids replacing the model. That is answered
   from the store's fields, without persistence, and asked again once
   persistence is held, so a deletion that began while the call waited is
   seen before the file is read. *)
let test_contended_posts_read_waits_for_no_deletion base_path _workspace =
  present_empty_posts base_path;
  let store = make_store base_path in
  load_posts store 0;
  load_comments store 0;
  ignore (require_post (create store "first from this store"));
  let other = reloaded base_path 1 in
  let external_ = require_post (create other "appended by another writer") in
  require_pre_effect (create store "refused against the stale cursor");
  (match store.Board.posts_source with
   | Board.Posts_refused refused ->
     store.Board.posts_source <- Board.Posts_refused { refused with
       failure = Board.Posts_transaction_failed
           (Fs_compat.Stable_lock_contended { lock_path = "posts.lock" }) }
   | Board.Posts_unobserved | Board.Posts_readable _ | Board.Posts_unsettled _ ->
     Alcotest.fail "the stale write did not refuse the posts source");
  let refused = store.Board.posts_source in
  let settled = store.Board.deletion_state in
  let pending =
    Board.Deletion_refused
      { last_observed = None; read_entries = None;
        failure = Board.Deletion_marker_missing; diagnostics = [] }
  in
  let require_reported name = function
    | [ Paths.Posts, Board.Io_error _ ] -> ()
    | [] -> Alcotest.fail name
    | (_, error) :: _ -> Alcotest.fail (Board.show_board_error error)
  in
  (* Pending before the call: answered while this fiber holds persistence. *)
  store.Board.deletion_state <- pending;
  let answered_while_held, reported =
    Eio.Switch.run (fun sw ->
      let reported, resolve = Eio.Promise.create () in
      let answered =
        Board.with_persist_lock store (fun () ->
          Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve resolve (Board.reobserve store));
          Eio.Promise.is_resolved reported)
      in
      answered, Eio.Promise.await reported)
  in
  Alcotest.(check bool) "a pending deletion is answered without persistence" true
    answered_while_held;
  require_reported "a due source behind a pending deletion was not reported" reported;
  (* Pending only once the call waits for persistence: seen under it. *)
  store.Board.deletion_state <- settled;
  let after_waiting =
    Eio.Switch.run (fun sw ->
      let reported, resolve = Eio.Promise.create () in
      Board.with_persist_lock store (fun () ->
        Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve resolve (Board.reobserve store));
        store.Board.deletion_state <- pending);
      Eio.Promise.await reported)
  in
  require_reported "the read replaced the model while a deletion was pending" after_waiting;
  Alcotest.(check bool) "neither call read the posts again" true
    (store.Board.posts_source == refused);
  (* Nothing in the way: the contended refusal is read again. *)
  store.Board.deletion_state <- settled;
  (match Board.reobserve store with
   | [] -> ()
   | (_, error) :: _ -> Alcotest.fail (Board.show_board_error error));
  Alcotest.(check string) "the read adopts the other writer's row"
    external_.body (current store external_).body;
  ignore (require_post (create store "accepted after the contended read was tried again"))

(* An unknown earlier write is not read clear: reobservation performs no read,
   keeps the evidence and names the cause and the needed restart. *)
let test_unsettled_reobservation_names_restart base_path _workspace =
  let store, _, armed, _, fired = fault_store base_path in
  load_posts store 0;
  let post = require_post (create store "before unknown rewrite") in
  armed := true;
  require_io_refusal (edit store post "published but durability unknown");
  Alcotest.(check int) "actual post-rename parent-sync hook failed once" 1 !fired;
  require_unknown_parent_sync store;
  let retained = store.Board.posts_source in
  (match Board.reobserve_posts store with
   | Ok () -> Alcotest.fail "an unknown write was treated as settled"
   | Error (Board.Io_error detail) ->
     let mentions needle =
       let n = String.length needle and m = String.length detail in
       let rec at i = i + n <= m && (String.equal (String.sub detail i n) needle || at (i + 1)) in
       at 0 in
     Alcotest.(check bool) "the refusal names the unknown write" true
       (mentions "outcome is unknown");
     Alcotest.(check bool) "the refusal names the needed restart" true
       (mentions "Restart the server")
   | Error error -> Alcotest.fail (Board.show_board_error error));
  (* #55449: the read every Board operation starts from reports it too, from
     the store's fields: an operation that only reads does not queue behind a
     write's file I/O to be told. The report is asked here while this fiber
     holds persistence, and it has answered before persistence is released. *)
  let answered_while_held, reported =
    Eio.Switch.run (fun sw ->
      let reported, resolve = Eio.Promise.create () in
      let answered =
        Board.with_persist_lock store (fun () ->
          Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve resolve (Board.reobserve store));
          Eio.Promise.is_resolved reported)
      in
      answered, Eio.Promise.await reported)
  in
  Alcotest.(check bool) "the report does not wait for persistence" true answered_while_held;
  (match reported with
   | [ Paths.Posts, Board.Io_error _ ] -> ()
   | [] -> Alcotest.fail "the needed restart is no longer reported at each operation"
   | (_, error) :: _ -> Alcotest.fail (Board.show_board_error error));
  Alcotest.(check bool) "unsettled evidence is retained unchanged" true
    (store.Board.posts_source == retained);
  require_pre_effect (create store "still refused while unsettled")

let () =
  let case name test = Alcotest.test_case name `Quick (with_workspace test) in
  Alcotest.run "board_posts_source_authority"
    [ "standalone inspection",
        [ Alcotest.test_case "durable preflight reads outside Eio" `Quick
            test_non_eio_source_inspection ]
    ; "source admission",
        [ case "explicit posts load precedes publication" test_explicit_load_before_create
        ; case "failed BasePath capture never heals" test_failed_root_capture_stays_refused
        ; case "replaced BasePath cannot rearm a store"
            (test_directory_replacement_stays_refused ~replace_root:true)
        ; case "replaced state directory cannot rearm a store"
            (test_directory_replacement_stays_refused ~replace_root:false)
        ; case "sub-board-only stores retain the state directory"
            test_sub_board_only_retains_the_state_directory
        ; case "BasePath aliases preserve actual source identity" test_base_path_alias
        ; case "two empty Present observations cannot auto-adopt" test_two_empty_present_observations
        ; case "Present cannot replace a later dangling source" test_present_then_dangling_source
        ; case "initial dangling source is never Missing" test_initial_dangling_source
        ; case "same inode and length still require exact bytes" test_same_cursor_changed_bytes
        ; case "append also compares same-cursor source bytes" test_same_cursor_append_refused
        ; case "partial then Missing never grants empty authority" test_partial_then_missing
        ; case "ordinary reads never recover torn tails" test_torn_tail_is_not_recovered
        ; case "Present disappearance is retained" test_present_disappearance_is_retained
        ; case "retained typed snapshot cannot overwrite a newer edit" test_retained_snapshot_is_stale
        ; case "a post append adds one piece (T3, T4)" test_post_append_adds_one_piece
        ; case "all actual writers preserve one posts source" test_cross_writer_projection
        ; case "a fresh workspace starts empty and accepts every writer"
            test_fresh_workspace_accepts_every_writer
        ; case "auxiliary writers neither read nor admit posts"
            test_auxiliary_writes_never_read_posts ]
    ; "descriptor settlement",
        [ case "unsettled source stops posts IO before replacement checks"
            test_unknown_stops_posts_source
        ; case "Missing read refusal preserves reserved cleanup" test_missing_read_preserves_reserved_cleanup
        ; case "append ordinary cleanup preserves success" (test_append_cleanup Ordinary_close)
        ; case "append timeout publishes before rethrow" (test_append_cleanup Timeout_close)
        ; case "append allocation failure publishes before rethrow" (test_append_cleanup Allocation_close)
        ; case "rewrite ordinary cleanup preserves success" (test_rewrite_cleanup Ordinary_close)
        ; case "rewrite timeout publishes before rethrow" (test_rewrite_cleanup Timeout_close)
        ; case "rewrite allocation failure publishes before rethrow" (test_rewrite_cleanup Allocation_close)
        ; case "parent-sync unknown cannot be cleared by reading" test_unknown_rewrite_cannot_be_read_clear
        ; case "flush cleanup preserves all later batch work" test_flush_cleanup_preserves_later_work
        ; case "delete cleanup preserves dependent deletion" test_delete_cleanup_preserves_dependents
        ; case "known nonwrite cleanup leaves reload usable" test_nonwrite_cleanup_preserves_reload
        ; case "Fusion cleanup leaves the origin mutex usable" test_fusion_cleanup_preserves_origin_mutex ]
    ; "stale observation recovery",
        [ case "another writer's append is reobserved once" test_stale_observation_is_reobserved
        ; case "Dispatch reobserves before pinning and checks the current author"
            test_dispatch_writes_reobserve
        ; case "Dispatch votes, reactions and thread links reobserve"
            test_dispatch_vote_reaction_thread_reobserve
        ; case "unsettled reobservation names the restart"
            test_unsettled_reobservation_names_restart
        ; case "a contended posts read is tried again once no deletion is pending"
            test_contended_posts_read_waits_for_no_deletion ]
    ; "unknown writes",
        [ case "reserved unknown keeps the persistence mutex usable"
            test_unknown_reserved_keeps_mutex_usable
        ; case "explicit raise poisons only the persistence mutex"
            test_explicit_raise_poisons_persist_only ] ]
