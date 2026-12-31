open Masc

let () = Mirage_crypto_rng_unix.use_default ()

let require = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Board.show_board_error error)

(* The bytes a snapshot holds, copied out for comparison with the file. *)
let content_string content =
  let length = Fs_compat.Private_jsonl_content.length content in
  let bytes = Bytes.create length in
  Fs_compat.Private_jsonl_content.blit content ~src_offset:0 bytes ~dst_offset:0 ~len:length;
  Bytes.unsafe_to_string bytes

let require_io_error = function
  | Error (Board.Io_error _) -> ()
  | Error error -> Alcotest.fail (Board.show_board_error error)
  | Ok _ -> Alcotest.fail "unavailable reaction source granted authority"

let fresh_store base_path =
  Board_dispatch.reset_for_test ();
  Board.reset_global_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl ~base_path
    ~recipient_lookup:Recipient_lookup.none_declared ());
  Board_dispatch.backend ()

let post store content =
  match Board.create_post store ~lookup:Recipient_lookup.none_declared
      ~author:"reaction-source-owner" ~content ~post_kind:Board.Human_post
      ~ttl_hours:0 () with
  | Ok value -> value
  | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)

let toggle store (parent : Board.post) user emoji =
  Board.toggle_reaction store ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
    ~target_id:(Board.Post_id.to_string parent.id) ~user_id:user ~emoji

let read_reactions store ?user_id (parent : Board.post) =
  Board.list_reactions_batch store ?user_id
    ~targets:[Board.Reaction_post, Board.Post_id.to_string parent.id] ()

let summaries store parent user =
  match require (read_reactions store ~user_id:user parent) with
  | [ _, summaries ] -> summaries
  | [] | _ :: _ :: _ -> Alcotest.fail "one target must answer once"

(* The next flush writes the reactions file again, as after a removal. *)
let rewrite_at_next_flush store =
  store.Board.rewrites_due <- Board.Rewrites.singleton Reactions

let reaction_cursor store =
  match store.Board.reactions_source with
  | Board.Reactions_readable observed ->
    Fs_compat.Private_jsonl_cursor.fingerprint observed.reaction_snapshot.cursor
  | Reactions_unobserved | Reactions_publishing _ | Reactions_refused _ | Reactions_unsettled _ ->
    Alcotest.fail "expected a fully observed reaction source"

let with_fixture f () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "masc-board-reactions-source-" "" in
  Fun.protect ~finally:(fun () ->
    Board_dispatch.reset_for_test ();
    Board.reset_global_for_test ();
    let module Paths = Masc_board_handlers.Board_paths in
    let workspace_masc_dir = Common.masc_dir_from_base_path ~base_path in
    List.iter (fun kind -> Fs_compat.invalidate_cached_writer
      (Paths.file_path ~workspace_masc_dir kind))
      [Paths.Posts; Comments; Votes; Reactions; Sub_boards];
    Fs_compat.remove_tree base_path)
    (fun () -> Masc_test_deps.with_workspace base_path (fun () -> f base_path))

let test_stale_toggle_preserves_accepted_reaction base_path =
  let stale = fresh_store base_path in
  let parent = post stale "a stale toggle cannot replace another accepted reaction" in
  let other = fresh_store base_path in
  ignore (require (toggle other parent "foreign-reactor" "🔥"));
  let path = Board.reactions_path stale in
  let accepted = Fs_compat.load_file path in
  require_io_error (toggle stale parent "stale-reactor" "👍");
  Alcotest.(check string) "refused rewrite preserves exact accepted bytes" accepted
    (Fs_compat.load_file path);
  Alcotest.(check int) "refused rewrite publishes no new model row" 0
    (Hashtbl.length stale.Board.reactions);
  require_io_error (read_reactions stale parent);
  let restarted = fresh_store base_path in
  match summaries restarted parent "foreign-reactor" with
  | [summary] ->
    Alcotest.(check string) "accepted emoji survives a fresh load" "🔥" summary.emoji;
    Alcotest.(check int) "only the accepted row exists" 1 summary.count;
    Alcotest.(check bool) "accepted reactor remains selected" true summary.reacted
  | _ -> Alcotest.fail "a stale toggle lost or replayed a reaction"

let emoji_counts store parent user =
  summaries store parent user
  |> List.map (fun (summary : Board.reaction_summary) -> summary.emoji, summary.count)
  |> List.sort (fun (left, _) (right, _) -> String.compare left right)

(* #55449: the refusal above lasted until a restart, for reads as well.
   [Board.reobserve] reads the table again. A stale cursor is a cause it reads
   again for at every call. When it reads again for the other causes is in
   test_board_persistence_load_contract (#55465). *)
let test_stale_toggle_is_reobserved base_path =
  let stale = fresh_store base_path in
  let parent = post stale "a stale reaction source is read again before the next operation" in
  ignore (require (toggle stale parent "first-reactor" "👍"));
  let other = fresh_store base_path in
  ignore (require (toggle other parent "foreign-reactor" "🔥"));
  require_io_error (toggle stale parent "stale-reactor" "👍");
  require_io_error (read_reactions stale parent);
  (match Board.reobserve stale with
   | [] -> ()
   | (_, error) :: _ -> Alcotest.fail (Board.show_board_error error));
  Alcotest.(check (list (pair string int))) "the fresh read installs both writers' reactions"
    ["👍", 1; "🔥", 1] (emoji_counts stale parent "stale-reactor");
  ignore (require (toggle stale parent "stale-reactor" "👍"));
  let restarted = fresh_store base_path in
  Alcotest.(check (list (pair string int))) "a fresh load holds every writer's reaction once"
    ["👍", 2; "🔥", 1] (emoji_counts restarted parent "stale-reactor")

(* The Board operations reach [Board.reobserve] at entry: after the refusal a
   read and a write through Dispatch both answer without a restart. *)
let test_dispatch_entries_reobserve base_path =
  let store = fresh_store base_path in
  let parent = post store "Dispatch reads a stale reaction source again at entry" in
  let target_id = Board.Post_id.to_string parent.id in
  let reader = Masc_board_handlers.Board_access.Operator in
  ignore (require (toggle store parent "first-reactor" "👍"));
  let another_writer_toggles user =
    let other = Board.create_store ~base_path () in
    require (Board.initialize_store other);
    ignore (require (toggle other parent user "🔥")) in
  another_writer_toggles "foreign-one";
  require_io_error (toggle store parent "stale-reactor" "👍");
  Alcotest.(check int) "a read through Dispatch answers with both emoji" 2
    (List.length (List.concat_map snd (require (Board_dispatch.list_reactions_batch ~reader
       ~targets:[Board.Reaction_post, target_id] ()))));
  another_writer_toggles "foreign-two";
  require_io_error (toggle store parent "stale-reactor" "👍");
  ignore (require (Board_dispatch.toggle_reaction ~reader ~target_type:Board.Reaction_post
    ~target_id ~user_id:"stale-reactor" ~emoji:"👍"));
  let restarted = fresh_store base_path in
  Alcotest.(check (list (pair string int))) "a fresh load holds every writer's reaction once"
    ["👍", 2; "🔥", 2] (emoji_counts restarted parent "stale-reactor")

(* Every Dispatch operation takes the store through [Board_dispatch.backend].
   The first call after the refusal is the check a comment vote and a comment
   reaction make before their handler runs: it took the store without reading
   again while operations were listed one by one, so those two tools stayed
   refused whatever they retried. The comment read the Keeper's world
   observation makes then answers with both writers' comments. *)
let test_dispatch_comment_read_reobserves base_path =
  let store = fresh_store base_path in
  let parent = post store "Dispatch reads a stale comments source again" in
  let post_id = Board.Post_id.to_string parent.id in
  let comment store content =
    Board.add_comment ~reader:Masc_board_handlers.Board_access.Operator store
      ~lookup:Recipient_lookup.none_declared ~post_id ~author:"comment-writer"
      ~content ~ttl_hours:0 () in
  let own : Board.comment = require (comment store "this store's comment") in
  let other = Board.create_store ~base_path () in
  require (Board.initialize_store other);
  ignore (require (comment other "another writer's comment"));
  require_io_error (comment store "refused against the stale cursor");
  (match Board_dispatch.require_readable_target
           ~reader:Masc_board_handlers.Board_access.Operator
           ~target_type:Board.Reaction_comment
           ~target_id:(Board.Comment_id.to_string own.id) with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Board.show_board_error error));
  match Board_dispatch.read_comments_unchecked ~post_id with
  | Ok comments ->
    Alcotest.(check int) "the read answers with both writers' comments" 2 (List.length comments)
  | Error error -> Alcotest.fail (Board.show_board_read_error error)

(* A read again that met the other writer's lock leaves that cause in place of
   the stale one, and the table is still read again. One process cannot
   contend with its own lock, so the test writes the state that read leaves. *)
let test_contended_read_is_tried_again base_path =
  let stale = fresh_store base_path in
  let parent = post stale "a reaction source whose read again met a lock" in
  ignore (require (toggle stale parent "first-reactor" "👍"));
  let other = fresh_store base_path in
  ignore (require (toggle other parent "foreign-reactor" "🔥"));
  require_io_error (toggle stale parent "stale-reactor" "👍");
  (match stale.Board.reactions_source with
   | Board.Reactions_refused refused ->
     stale.Board.reactions_source <- Board.Reactions_refused { refused with
       reaction_failure = Board.Reactions_transaction_failed
           (Fs_compat.Stable_lock_contended { lock_path = "reactions.lock" }) }
   | Board.Reactions_unobserved | Board.Reactions_readable _ | Board.Reactions_publishing _
   | Board.Reactions_unsettled _ ->
     Alcotest.fail "the stale toggle did not refuse the reaction source");
  (match Board.reobserve stale with
   | [] -> ()
   | (_, error) :: _ -> Alcotest.fail (Board.show_board_error error));
  ignore (require (toggle stale parent "stale-reactor" "👍"))

let test_stale_flush_preserves_accepted_reaction base_path =
  let stale = fresh_store base_path in
  let parent = post stale "a stale ordinary flush cannot compact away another reaction" in
  ignore (require (toggle stale parent "first-reactor" "👍"));
  rewrite_at_next_flush stale;
  let other = fresh_store base_path in
  ignore (require (toggle other parent "foreign-reactor" "🔥"));
  let path = Board.reactions_path stale in
  let accepted = Fs_compat.load_file path in
  Board.flush_dirty stale;
  (match stale.Board.reactions_source with
   | Board.Reactions_refused { reaction_failure = Reactions_transaction_failed _; _ } -> ()
   | Reactions_unobserved | Reactions_readable _ | Reactions_publishing _
   | Reactions_unsettled _ | Reactions_refused _ ->
     Alcotest.fail "ordinary flush did not reach the stale reaction transaction");
  Alcotest.(check string) "stale compaction leaves both accepted rows intact" accepted
    (Fs_compat.load_file path);
  let restarted = fresh_store base_path in
  let rows = summaries restarted parent "foreign-reactor" in
  Alcotest.(check int) "both accepted reactions survive a fresh store" 2 (List.length rows);
  List.iter (fun (summary : Board.reaction_summary) ->
    Alcotest.(check int) "each accepted identity occurs once" 1 summary.count) rows;
  match List.find_opt (fun (summary : Board.reaction_summary) -> String.equal summary.emoji "🔥") rows with
  | Some summary -> Alcotest.(check bool) "foreign reaction remains selected" true summary.reacted
  | None -> Alcotest.fail "foreign reaction disappeared after stale flush"

let test_valid_orphan_survives_compaction base_path =
  let seeded = fresh_store base_path in
  let reaction : Board.reaction =
    { target =
        Board.Reaction_post_target
          (Result.get_ok (Board.Post_id.of_string "p-retained-orphan"))
    ; user_id = Result.get_ok (Board.Agent_id.of_string "orphan-reactor")
    ; emoji = "🔥"; created_at = 1.0 } in
  let path = Board.reactions_path seeded in
  let accepted = Yojson.Safe.to_string (Board.reaction_to_yojson reaction) ^ "\n" in
  Fs_compat.save_file path accepted;
  let loaded = fresh_store base_path in
  Alcotest.(check int) "a missing target does not invalidate a valid row" 1
    (require (Board.reload_reactions loaded));
  rewrite_at_next_flush loaded;
  let before = reaction_cursor loaded in
  Board.flush_dirty loaded;
  Alcotest.(check bool) "the real reaction rewrite published a fresh file receipt" false
    (String.equal before (reaction_cursor loaded));
  Alcotest.(check string) "compaction preserves the orphan and its original timestamp" accepted
    (Fs_compat.load_file path);
  let restarted = fresh_store base_path in
  match require (Board.list_reactions_batch restarted
    ~targets:[Board.Reaction_post, Board.reaction_target_id_to_string reaction.target] ~user_id:"orphan-reactor" ()) with
  | [(_, [summary])] ->
    Alcotest.(check int) "the retained orphan remains a source row" 1 summary.count;
    Alcotest.(check bool) "its actor identity is preserved" true summary.reacted
  | _ -> Alcotest.fail "valid orphan rows were garbage-collected"

let test_public_target_spelling_survives_restart base_path =
  let store = fresh_store base_path in
  let parent = post store "public raw target spelling must share the persisted identity" in
  let canonical = Board.Post_id.to_string parent.id in
  let raw = " " ^ canonical ^ " " in
  let accepted = (require (Board_dispatch.toggle_reaction
    ~reader:Masc_board_handlers.Board_access.Operator ~target_type:Board.Reaction_post
    ~target_id:raw ~user_id:"public-reactor" ~emoji:"🔥")).reaction in
  Alcotest.(check string) "accepted public receipt uses the canonical target" canonical (Board.reaction_target_id_to_string accepted.target);
  let restarted = fresh_store base_path in
  Alcotest.(check int) "the strict decoder accepts the row after restart" 1
    (require (Board.reload_reactions restarted));
  match require (Board.list_reactions_batch restarted
    ~targets:[Board.Reaction_post, raw] ~user_id:"public-reactor" ()) with
  | [(target, [summary])] ->
    Alcotest.(check string) "batch result uses the same canonical identity" canonical
      (Board.reaction_target_id_to_string target);
    Alcotest.(check int) "the accepted row occurs once" 1 summary.count;
    Alcotest.(check bool) "the reactor finds their own reaction" true summary.reacted
  | _ -> Alcotest.fail "batch query disagrees with the accepted target identity"

let reaction_fault_store base_path io =
  let store = Board.create_store_with_reactions_io_for_testing ~base_path ~io () in
  List.iter (fun load -> match load store with
    | Ok _ -> ()
    | Error (path, error) ->
      Alcotest.failf "load %s: %s" path (Printexc.to_string error))
    [Masc_board_handlers.Board_votes_json.load_persisted_posts;
     Masc_board_handlers.Board_votes_json.load_persisted_comments];
  ignore (require (Board.reload_votes store));
  ignore (require (Board.reload_reactions store));
  store

let test_partial_source_is_not_empty_wire_state base_path =
  let seeded = fresh_store base_path in
  let parent = post seeded "partial reaction input stays visible without write authority" in
  ignore (require (toggle seeded parent "retained-reactor" "👍"));
  let path = Board.reactions_path seeded in
  let damaged = Fs_compat.load_file path ^ "{invalid reaction json\n" in
  Fs_compat.save_file path damaged;
  let partial = fresh_store base_path in
  require_io_error (Board.reload_reactions partial);
  Alcotest.(check int) "valid partial rows remain available for display" 1
    (Hashtbl.length partial.Board.reactions);
  require_io_error (read_reactions partial ~user_id:"retained-reactor" parent);
  Alcotest.(check bool) "the reaction lookup answers None, not an empty page" true
    (Option.is_none (Server_utils.board_reactions_batch
       ~reader:Masc_board_handlers.Board_access.Operator ~voter:"retained-reactor"
       ~targets:[Board.Reaction_post, Board.Post_id.to_string parent.id]));
  require_io_error (toggle partial parent "refused-reactor" "🔥");
  rewrite_at_next_flush partial;
  Board.flush_dirty partial;
  Alcotest.(check string) "reload, toggle and flush retain the damaged source" damaged
    (Fs_compat.load_file path)

let test_unknown_rewrite_retains_exact_bytes_without_replay base_path =
  let seeded = fresh_store base_path in
  let parent = post seeded "an uncertain reaction removal is not replayed" in
  let armed = ref false and calls = ref 0 in
  let io : Fs_compat.private_jsonl_transaction_io_for_testing =
    { before_sync_parent = (fun _ ->
        incr calls;
        if !armed then (armed := false; raise (Failure "reaction parent sync")))
    ; close_fd = (fun fd -> incr calls; Unix.close fd) } in
  let store = reaction_fault_store base_path io in
  ignore (require (toggle store parent "uncertain-reactor" "👍"));
  let path = Board.reactions_path store in
  let accepted = Fs_compat.load_file path in
  armed := true;
  require_io_error (toggle store parent "uncertain-reactor" "👍");
  Alcotest.(check bool) "the actual post-rename parent sync fault was reached" false !armed;
  Alcotest.(check string) "the rename is visible without a durability proof" ""
    (Fs_compat.load_file path);
  Alcotest.(check int) "uncertain removal leaves the prior model for display" 1
    (Hashtbl.length store.Board.reactions);
  let check_retained () = match store.Board.reactions_source with
    | Board.Reactions_unsettled { reaction_pending; _ } ->
      Alcotest.(check string) "the complete before observation stays owned" accepted
        (content_string reaction_pending.reaction_before.reaction_snapshot.content);
      Alcotest.(check string) "the exact intended removal stays owned" ""
        (content_string reaction_pending.reaction_intended_content)
    | Reactions_unobserved | Reactions_readable _ | Reactions_publishing _ | Reactions_refused _ ->
      Alcotest.fail "the uncertain rewrite lost its pending evidence" in
  check_retained ();
  let before = !calls in
  require_io_error (read_reactions store parent);
  require_io_error (Board.reload_reactions store);
  require_io_error (toggle store parent "not-replayed" "🔥");
  rewrite_at_next_flush store;
  Board.flush_dirty store;
  Alcotest.(check int) "ordinary operations perform no reaction IO replay" before !calls;
  check_retained ();
  let restarted = fresh_store base_path in
  Alcotest.(check int) "a fresh store can observe the currently empty file" 0
    (require (Board.reload_reactions restarted));
  Alcotest.(check int) "fresh observation sees no remaining reaction" 0
    (List.length (summaries restarted parent "uncertain-reactor"));
  check_retained ()

let test_known_rewrite_publishes_before_reserved_cleanup base_path =
  let seeded = fresh_store base_path in
  let parent = post seeded "accepted reactions survive reserved cleanup" in
  let armed = ref false and lock_path = ref None in
  let io : Fs_compat.private_jsonl_transaction_io_for_testing =
    { before_sync_parent = (fun _ -> ())
    ; close_fd = (fun fd ->
        let stat = Unix.fstat fd in
        let target = Option.map Unix.lstat !lock_path in
        Unix.close fd;
        match !armed, target with
        | true, Some lock when stat.Unix.st_dev = lock.Unix.st_dev
                               && stat.Unix.st_ino = lock.Unix.st_ino ->
          armed := false;
          raise Eio.Time.Timeout
        | false, (None | Some _) | true, None | true, Some _ -> ()) } in
  let store = reaction_fault_store base_path io in
  lock_path := Some (Fs_compat.private_jsonl_lock_path (Board.reactions_path store));
  armed := true;
  (match toggle store parent "cleanup-reactor" "👍" with
   | _ -> Alcotest.fail "the original reserved cleanup cause was swallowed"
   | exception Eio.Time.Timeout -> ());
  Alcotest.(check bool) "the actual stable-lock descriptor close failed" false !armed;
  ignore (reaction_cursor store);
  (match summaries store parent "cleanup-reactor" with
   | [summary] ->
     Alcotest.(check bool) "known success publishes before its cleanup cause escapes" true summary.reacted;
     Alcotest.(check int) "the accepted model changed once" 1 summary.count
   | _ -> Alcotest.fail "the known write did not publish its model");
  ignore (require (toggle store parent "next-reactor" "🔥"));
  let restarted = fresh_store base_path in
  Alcotest.(check int) "accepted write and subsequent toggle survive a fresh store" 2
    (List.length (summaries restarted parent "cleanup-reactor"))

let test_stale_noop_set_reaction_refuses_without_claiming_ok base_path =
  let stale = fresh_store base_path in
  let parent = post stale "an idempotent no-op set_reaction still guards current file snapshots" in
  let post_id = Board.Post_id.to_string parent.id in
  let reader = Masc_board_handlers.Board_access.Operator in
  (match
     require
       (Board.set_reaction stale ~reader ~target_type:Board.Reaction_post
          ~target_id:post_id ~user_id:"first-reactor" ~emoji:"👍" ~active:true)
   with
   | Board.Reaction_updated result ->
     Alcotest.(check bool) "initial set_reaction persisted" true result.reacted
   | Board.Reaction_unchanged _ ->
     Alcotest.fail "initial set_reaction should report Reaction_updated");
  let cursor_before_noop = reaction_cursor stale in
  (match
     require
       (Board.set_reaction stale ~reader ~target_type:Board.Reaction_post
          ~target_id:post_id ~user_id:"first-reactor" ~emoji:"👍" ~active:true)
   with
   | Board.Reaction_unchanged result ->
     Alcotest.(check bool) "repeat set_reaction stays reacted" true result.reacted
   | Board.Reaction_updated _ ->
     Alcotest.fail "repeat set_reaction should report Reaction_unchanged");
  Alcotest.(check string) "current no-op does not rewrite reactions file"
    cursor_before_noop (reaction_cursor stale);
  (* Another writer removes the reaction on disk; stale store must not claim Ok. *)
  let other = fresh_store base_path in
  (match
     require
       (Board.set_reaction other ~reader ~target_type:Board.Reaction_post
          ~target_id:post_id ~user_id:"first-reactor" ~emoji:"👍" ~active:false)
   with
   | Board.Reaction_updated result ->
     Alcotest.(check bool) "other writer removed reaction" false result.reacted
   | Board.Reaction_unchanged _ ->
     Alcotest.fail "other writer should have observed existing reaction");
  require_io_error
    (Board.set_reaction stale ~reader ~target_type:Board.Reaction_post
       ~target_id:post_id ~user_id:"first-reactor" ~emoji:"👍" ~active:true)

let () =
  Alcotest.run "board_reactions_source"
    ["actual writers and fresh loads",
      [Alcotest.test_case "stale toggle retains another writer's reaction" `Quick
         (with_fixture test_stale_toggle_preserves_accepted_reaction);
       Alcotest.test_case "stale toggle is read again once" `Quick
         (with_fixture test_stale_toggle_is_reobserved);
       Alcotest.test_case "Dispatch reads and writes read a stale source again" `Quick
         (with_fixture test_dispatch_entries_reobserve);
       Alcotest.test_case "Dispatch comment read reads a stale source again" `Quick
         (with_fixture test_dispatch_comment_read_reobserves);
       Alcotest.test_case "a read that met a lock is tried again" `Quick
         (with_fixture test_contended_read_is_tried_again);
       Alcotest.test_case "stale compaction retains another writer's reaction" `Quick
         (with_fixture test_stale_flush_preserves_accepted_reaction);
       Alcotest.test_case "valid orphan survives compaction and restart" `Quick
         (with_fixture test_valid_orphan_survives_compaction);
       Alcotest.test_case "public target spelling remains valid after restart" `Quick
         (with_fixture test_public_target_spelling_survives_restart)];
     "actual partial source and transaction settlement",
      [Alcotest.test_case "partial source is not empty Dashboard or HTTP state" `Quick
         (with_fixture test_partial_source_is_not_empty_wire_state);
       Alcotest.test_case "unknown rewrite retains exact bytes without replay" `Quick
         (with_fixture test_unknown_rewrite_retains_exact_bytes_without_replay);
       Alcotest.test_case "known rewrite publishes before reserved cleanup escapes" `Quick
         (with_fixture test_known_rewrite_publishes_before_reserved_cleanup);
       Alcotest.test_case "stale no-op set_reaction refuses via read-only admission check" `Quick
         (with_fixture test_stale_noop_set_reaction_refuses_without_claiming_ok)]]
