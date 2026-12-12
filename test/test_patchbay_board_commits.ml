module Board = Masc_board_handlers.Board
module Work = Masc_board_handlers.Board_work
module Dispatch = Masc_board_handlers.Board_dispatch
module Recipient = Masc_board_handlers.Recipient_lookup
module Engine = Patchbay_engine

let check = Alcotest.(check bool)
let turn = Ids.Turn_ref.make ~trace_id:"patchbay-board-worker" ~absolute_turn:7
let prior_root : Patchbay_task_input.causal_root =
  {root_event_id="admitted-occurrence"; revision_digest="incoming-v1";
   visits=[{patch_id="patch"; cable_id="wake"; recipient=Keeper_visit "worker"}]}

let stamp ~author ~content =
  let json = `List (List.map (fun s -> `String s) content) in
  let revision = Agent_core_sha256.(digest_string (Yojson.Safe.to_string json) |> to_hex) in
  Some {Board_types.producer=author; source_turn=turn; content_revision=revision; prior_roots=[prior_root]}

let require = function Ok x -> x | Error e -> failwith (Board.show_board_error e)
let store base =
  let store = Board.create_store ~base_path:base () in
  require (Board.initialize_store store); store

let post s content = match Board.create_post s ~lookup:Recipient.none_declared ~author:"worker"
  ~content ~post_kind:Board.Human_post ~ttl_hours:0 () with
  | Ok p -> p | Error e -> failwith (Board.Post_publication_failure.to_string e)
let comment s (p : Board.post) body =
  Board.add_comment s ~reader:Masc_board_handlers.Board_access.Operator ~lookup:Recipient.none_declared
    ~post_id:(Board.Post_id.to_string p.id) ~author:"worker" ~content:body ~ttl_hours:0 ()

let witness row = Option.get (Work.reference row)
let save_ref base w = Yojson.Safe.to_file (Filename.concat base "witness.json") (Board_work_ref.to_yojson w)
let get_ref base = Yojson.Safe.from_file (Filename.concat base "witness.json") |> Board_work_ref.of_yojson |> Result.get_ok

let run_eio f = Eio_main.run (fun env -> Fs_compat.set_fs (Eio.Stdenv.fs env); f ())
let child mode base =
  Mirage_crypto_rng_unix.use_default ();
  run_eio (fun () ->
    let s = store base in
    let parent = post s "canonical parent" in
    Dispatch.set_work_capture stamp;
    Dispatch.set_work_resolution_observer (fun w state -> match state with
      | Work.Awaiting_confirmation ->
        save_ref base w;
        if mode = "provisional" then Unix._exit 23
      | Work.Rejected | Work.Confirmed -> ());
    Dispatch.set_content_creation_observer (fun row ->
      let w = witness row in save_ref base w;
      match row, mode with
      | Work.New_post _, "post" | Work.New_comment _, "comment" -> Unix._exit 25
      | _ -> failwith "unexpected confirmed creation");
    if mode = "post" then ignore (post s "committed post")
    else ignore (require (comment s parent "from a single admitted turn"));
    failwith "the production creation never reached the requested cut")

let mkbase () = Filename.temp_dir "masc-board-work-" ""
let check_exit expected child =
  match snd (Safe_ops.waitpid_nointr child) with
  | Unix.WEXITED code -> Alcotest.(check int) "child stopped at the exact writer cut" expected code
  | _ -> Alcotest.fail "child did not exit normally"

let start_child mode base output =
  let path = Sys.executable_name in
  Unix.create_process path [|path;"--board-commit-cut";mode;base|] Unix.stdin output Unix.stderr

let launch mode expected base = check_exit expected (start_child mode base Unix.stdout)

let rejected_input_path base = Filename.concat base "captured-source.json"

let capture_close base required_board =
  let path = rejected_input_path base in
  if not (Sys.file_exists path) then begin
    let event = Patchbay_producer.envelope (Keeper_turn_closed {event_id="overlapping-close";keeper_name="worker"}) in
    let state = Engine.enqueue_source ~required_board Engine.empty_state ~now:1.
        ~owner:Engine.Owner_in_backlog {event with causes=[prior_root]} in
    Fs_compat.save_file_atomic path (Yojson.Safe.to_string (Engine.state_to_yojson state))
    |> Result.fold ~ok:Fun.id ~error:failwith
  end

let rejected_child base =
  Mirage_crypto_rng_unix.use_default ();
  run_eio (fun () ->
    let initial = store base in
    let parent = post initial "parent open when the submission began" in
    ignore (require (comment initial parent "seed the existing comments file"));
    let target = Unix.stat (Board.comments_path initial) in
    let after_append = ref (fun () -> ()) in
    let io : Fs_compat.private_jsonl_transaction_io_for_testing = {
      before_sync_parent = (fun _ -> ());
      close_fd = (fun fd ->
        let st = Unix.fstat fd in
        Unix.close fd;
        if st.st_dev = target.st_dev && st.st_ino = target.st_ino then (!after_append) ()) } in
    let s = Board.create_store_with_comments_io_for_testing ~base_path:base ~io () in
    require (Board.initialize_store s);
    let changed = Atomic.make false in
    after_append := (fun () ->
      if Atomic.compare_and_set changed false true then begin
        (* The writer is paused in its actual append. The validation which
           follows it must see the closed model and clean up its own bytes. *)
        let closed = {Board.closed_by=parent.author; closed_at=parent.created_at;
          successor_id=None; summary=Some "closed during the append"} in
        Hashtbl.replace s.posts (Board.Post_id.to_string parent.id) {parent with closed=Some closed}
      end);
    Dispatch.set_work_capture stamp;
    Dispatch.set_work_resolution_observer (fun w -> function
      | Work.Awaiting_confirmation -> capture_close base [w]
      | Work.Rejected -> save_ref base w; capture_close base []
      | Work.Confirmed -> failwith "a rejected Board write was counted as progress");
    (match comment s parent "must really be rejected by the Board" with
     | Error (Board.Validation_error detail) ->
         Alcotest.(check string) "the post-append admission refused the closed parent"
           ("Post " ^ Board.Post_id.to_string parent.id ^ " is closed") detail
     | Error e -> failwith (Board.show_board_error e)
     | Ok _ -> failwith "comment unexpectedly accepted");
    check "the fault ran after the real append" true (Atomic.get changed);
    Unix._exit 24)

let verify_rejected_cleanup () =
  let base = mkbase () in
  launch "refused" 24 base;
  run_eio (fun () ->
    let w = get_ref base in
    (match w.target with
     | Board_work_ref.Post _ -> Alcotest.fail "expected a comment witness"
     | Comment id ->
         let comment_id = Board.Comment_id.to_string id in
         match Board.get_comment (store base) ~comment_id with
         | Error (Board.Comment_not_found missing) ->
             Alcotest.(check string) "restart confirms removal of this exact comment" comment_id missing
         | Error error -> Alcotest.fail (Board.show_board_error error)
         | Ok _ -> Alcotest.fail "the rejected comment survived cleanup");
    let state = Yojson.Safe.from_file (rejected_input_path base) |> Engine.state_of_yojson |> Result.get_ok in
    check "a definitive rejection leaves no pending Board reference" true (Engine.board_witnesses state = []);
    let ready = Option.get (Engine.first_ready_source state) in
    Alcotest.(check string) "the original source is ready after restart" "overlapping-close" ready.envelope.event_id;
    check "the rejected comment contributed no progress" true (ready.envelope.causes = [prior_root]))

let value base w = match Dispatch.read_work ~base_path:base [w] with
  | [actual, Ok v] when w = actual -> v
  | [_, Error e] -> Alcotest.fail e
  | _ -> Alcotest.fail "expected one exact source lookup"

let rejection_path s = Filename.concat (Board.workspace_masc_dir s) "board_comment_rejections.jsonl"

let add_receipt path w =
  let line = Yojson.Safe.to_string (Board_work_ref.to_yojson w) ^ "\n" in
  ignore (Result.get_ok (Fs_compat.append_private_jsonl_durable_stable_result path line))

let competing_writer_child cut base =
  Mirage_crypto_rng_unix.use_default ();
  run_eio (fun () ->
    let s = store base in
    let parent = post s "parent" in
    let competing_commit, committed = Eio.Promise.create () in
    Dispatch.set_work_capture stamp;
    Dispatch.set_work_resolution_observer (fun w -> function
      | Work.Awaiting_confirmation ->
          save_ref base w;
          capture_close base [w];
          (* A different Board store publishes a real row between this
             comment's provisional append and its exact-cursor confirmation. *)
          Dispatch.set_work_capture (fun ~author:_ ~content:_ -> None);
          let other = require (comment (store base) parent "independent reply") in
          if cut = `Blocked then Unix.mkdir (rejection_path s) 0o700;
          Yojson.Safe.to_file (Filename.concat base "other.json")
            (`String (Board.Comment_id.to_string other.id));
          Eio.Promise.resolve committed ()
      | Work.Rejected when w = get_ref base -> Unix._exit 26
      | Work.Rejected | Work.Confirmed -> failwith "unexpected Board resolution");
    let confirm () =
      match comment s parent "must not count as progress" with
      | Error (Board.Io_error _) when cut = `Blocked -> Unix._exit 27
      | Error _ | Ok _ -> failwith "confirmation did not report its rejection" in
    if cut <> `Contended then confirm () else
      (* A sibling fiber can run while the filesystem worker waits. Signal
         the parent only once that worker owns the actual path mutex. *)
      let path = rejection_path s in
      let rec signal_wait () =
        if Fs_compat.Owned_private_jsonl_for_testing.path_mutex_available path
        then (Eio.Fiber.yield (); signal_wait ())
        else print_endline "W" in
      Eio.Fiber.both confirm (fun () ->
        (* The rejection is impossible before the competing commit. Repeated
           path probes during setup keep the Eio run queue busy while the
           filesystem worker is returning the earlier transactions. *)
        Eio.Promise.await competing_commit;
        signal_wait ()))

let wait_for_writer read =
  (* The pipe controls the cut. Bound only a deadlock in the test. *)
  let deadline = Unix.gettimeofday () +. 10. in
  let signal = Bytes.create 1 in
  let rec wait () =
    let remaining = deadline -. Unix.gettimeofday () in
    if remaining <= 0. then false else
      try
        let ready, _, _ = Unix.select [read] [] [] remaining in
        ready <> [] && Unix.read read signal 0 1 = 1 && Bytes.get signal 0 = 'W'
      with Unix.Unix_error (Unix.EINTR, _, _) -> wait () in
  wait ()

let launch_contended base =
  let path = Filename.concat base ".masc/board_comment_rejections.jsonl" in
  ignore (Result.get_ok (Fs_compat.read_private_jsonl_durable_locked_result path ~after:None));
  let lock = Unix.openfile (Fs_compat.private_jsonl_lock_path path) [Unix.O_RDWR; Unix.O_CLOEXEC] 0 in
  let child, waiting = Fun.protect ~finally:(fun () -> Unix.close lock) (fun () ->
    Unix.lockf lock Unix.F_TLOCK 0;
    let read, write = Unix.pipe ~cloexec:true () in
    Fun.protect ~finally:(fun () -> Unix.close read) (fun () ->
      let child = Fun.protect ~finally:(fun () -> Unix.close write) (fun () ->
        start_child "contended" base write) in
      let waiting = wait_for_writer read in
      (* The ledger holder must still be able to read the other store's
         provisional row before releasing its own lock. *)
      if waiting then run_eio (fun () ->
        let w = get_ref base in
        let comment_id = Board_work_ref.event_id w in
        let row = Work.New_comment (require (Board.get_comment (store base) ~comment_id)) in
        check "the comments lock was already released" true
          (Work.reference row = Some w && Work.committed row = None));
      child, waiting)) in
  check_exit 26 child;
  check "the writer yielded while waiting for the ledger" true waiting

let verify_overlapping_close ~contended () =
  let base = mkbase () in
  if contended then launch_contended base else launch "competing-writer" 26 base;
  run_eio (fun () ->
    let w = get_ref base in
    let state = Yojson.Safe.from_file (rejected_input_path base) |> Engine.state_of_yojson |> Result.get_ok in
    check "the close was saved while the comment was provisional" true
      (Engine.board_witnesses state = [w] && Engine.first_ready_source state = None);
    let comment_id = Yojson.Safe.from_file (Filename.concat base "other.json") |> Yojson.Safe.Util.to_string in
    let s = store base in
    let other = require (Board.get_comment s ~comment_id) in
    Alcotest.(check string) "the other writer's row survives" "independent reply" other.content;
    let receipts = Result.get_ok (Fs_compat.read_private_jsonl_durable_locked_result
      (rejection_path s) ~after:None) in
    Alcotest.(check string) "one exact rejection was committed"
      (Yojson.Safe.to_string (Board_work_ref.to_yojson w) ^ "\n") receipts.bytes;
    check "restart recovers the exact rejection" true (value base w = Work.Rejected);
    let changed = {w with revision="other-content"} in
    check "the rejection cannot release a different revision" true
      (match Dispatch.read_work ~base_path:base [changed] with [_,Error _] -> true | _ -> false);
    let ready = Engine.resolve_board_witness state w ~confirmed:false |> Engine.first_ready_source |> Option.get in
    Alcotest.(check string) "the waiting close can now run" "overlapping-close" ready.envelope.event_id;
    check "the refusal adds no work" true (ready.envelope.causes = [prior_root]))

let verify_removed_comment () =
  let base = mkbase () in
  launch "competing-writer" 26 base;
  run_eio (fun () ->
    let w = get_ref base in
    let s = store base in
    let comment_id = Board_work_ref.event_id w in
    let own = require (Board.get_comment s ~comment_id) in
    let other_id = Yojson.Safe.from_file (Filename.concat base "other.json") |> Yojson.Safe.Util.to_string in
    let other = require (Board.get_comment s ~comment_id:other_id) in
    let unresolved witness = match Dispatch.read_work ~base_path:base [witness] with
      | [_, Error _] -> true | _ -> false in
    List.iter (fun witness ->
      add_receipt (rejection_path s) witness;
      check "a receipt cannot override conflicting or unattributed rows" true (unresolved witness))
      [{w with revision="conflict"}; {w with target=Comment other.id}];
    let post_id = Board.Post_id.to_string own.post_id in
    (match require (Board.delete_post s ~authorization:Board.Operator_deletion ~post_id) with
     | Board.Durable_deletion -> ()
     | Deletion_decision_pending why | Deletion_persistence_pending why -> Alcotest.fail why);
    check "removing the post removed its provisional comment" true
      (match Board.get_comment (store base) ~comment_id with
       | Error (Board.Comment_not_found _) -> true | _ -> false);
    check "the exact rejection survives parent removal" true (value base w = Work.Rejected);
    check "absence alone cannot settle work" true (unresolved {w with revision="missing"});
    ignore (Result.get_ok (Fs_compat.append_private_jsonl_durable_stable_result
      (Board.comments_path s) "invalid comment\n"));
    check "an unreadable comments source cannot certify absence" true (unresolved w))

let verify_missing_rejection () =
  let base = mkbase () in
  launch "blocked-receipt" 27 base;
  run_eio (fun () ->
    let w = get_ref base in
    let path = rejection_path (store base) in
    check "an unreadable receipt cannot release the close" true
      (match Dispatch.read_work ~base_path:base [w] with [_,Error _] -> true | _ -> false);
    Unix.rmdir path;
    add_receipt path {w with revision="different-revision"};
    check "a different revision's rejection cannot release this witness" true
      (value base w = Work.Awaiting_confirmation))

let verify_pending mode code () =
  let base = mkbase () in launch mode code base;
  run_eio (fun () ->
    let w = get_ref base in
    check "an old unconfirmed row is visible as pending" true (value base w = Work.Awaiting_confirmation);
    let event id = Patchbay_producer.envelope (Keeper_turn_closed {event_id=id; keeper_name="worker"}) in
    let state = Engine.enqueue_source ~required_board:[w] Engine.empty_state ~now:1.
        ~owner:Engine.Owner_in_backlog (event "original-turn") in
    let state = Engine.enqueue_source state ~now:2. ~owner:Engine.Owner_in_backlog (event "independent-turn") in
    let module Task = Patchbay_task_input in
    let task_id = "unrelated-task" and event_id = "unrelated-claim" in
    let work = Task.Claimed and actor = Some "another-keeper" in
    let action = Option.get (Task.action work) in
    let details = `Assoc ["from_status", `String "todo"; "to_status", `String "claimed"] in
    let revision_digest = Task.Revision.task_transition_revision_digest ~task_id
        ~action_tag:(Task.Action.to_string action) ~details in
    let _, row = Task.record ~sequence:1 {event_id; task_id; observed_at=3.; work; actor; owner=actor;
        goal_ids=Known []; revision_digest; canonical_details=Some (Yojson.Safe.to_string details);
        causes=[]; turn_ref=None} Task.empty in
    let claim = Patchbay_producer.envelope (Task_moved {event_id;task_id;actor;goal_ids=[];
        revision_digest;move=Patchbay_producer.task_move_of_action action}) in
    let state = Engine.accept_task_input state row claim |> Result.get_ok in
    let state = Engine.enqueue_source ~order:(Engine.Follows_task row.sequence) state ~now:4.
        ~owner:Engine.Owner_in_backlog (event "claimant-close") in
    let restored = Engine.state_of_yojson (Engine.state_to_yojson state) |> Result.get_ok in
    let ready = Option.get (Engine.first_ready_source restored) in
    Alcotest.(check string) "an unrelated event passes" "independent-turn" ready.envelope.event_id;
    let remaining = Option.get (Engine.take_source restored ready.sequence) in
    let claim = Option.get (Engine.first_ready_source remaining) in
    Alcotest.(check string) "a committed Task passes the provisional Board row" event_id claim.envelope.event_id;
    let remaining = Option.get (Engine.take_source remaining claim.sequence) in
    let close = Option.get (Engine.first_ready_source remaining) in
    Alcotest.(check string) "that Task advances its own closure watermark" "claimant-close" close.envelope.event_id;
    let remaining = Option.get (Engine.take_source remaining close.sequence) in
    check "the original source is still parked after restart" true (Engine.first_ready_source remaining = None);
    check "the exact witness survives" true (Engine.board_witnesses remaining = [w]))

let verify_confirmed mode () =
  let base = mkbase () in launch mode 25 base;
  run_eio (fun () ->
    let w = get_ref base in
    (match w.target with
     | Board_work_ref.Comment _ -> add_receipt (rejection_path (store base)) w
     | Post _ -> ());
    check "fresh reader recovers the original committed publication" true (value base w = Work.Confirmed);
    let changed = {w with turn=Ids.Turn_ref.make ~trace_id:"patchbay-board-worker" ~absolute_turn:8} in
    check "a later turn of the same Keeper cannot claim it" true
      (match Dispatch.read_work ~base_path:base [changed] with [_,Error _] -> true | _ -> false);
    let s = store base in
    let row, public = match w.target with
      | Board_work_ref.Post p -> let p = Hashtbl.find s.posts (Board.Post_id.to_string p) in Work.New_post p, Board.post_to_yojson p
      | Comment c -> let c = Hashtbl.find s.comments (Board.Comment_id.to_string c) in Work.New_comment c, Board.comment_to_yojson c in
    check "Board public response excludes causal receipts" true (Yojson.Safe.Util.member "patchbay_work" public = `Null);
    let recovered = Option.get (Work.committed row) in
    check "actual cause and visits survived the crash" true (recovered.origin.prior_roots = [prior_root]);
    let event = Patchbay_producer.envelope (Keeper_turn_closed {event_id="original-turn";keeper_name="worker"}) in
    let state = Engine.enqueue_source ~required_board:[w] Engine.empty_state ~now:1.
        ~owner:Engine.Owner_in_backlog {event with causes=[prior_root]} in
    let state = Engine.resolve_board_witness state w ~confirmed:true in
    let actual = (Option.get (Engine.first_ready_source state)).envelope in
    check "one exact revision joins the original admitted root" true
      (List.mem prior_root actual.causes && List.exists (fun (r : Patchbay_signal.causal_root) ->
          r.root_event_id=Board_work_ref.event_id w && r.revision_digest=w.revision) actual.causes))

let () = match Array.to_list Sys.argv with
  | [_;"--board-commit-cut";"refused";base] -> rejected_child base
  | [_;"--board-commit-cut";"competing-writer";base] -> competing_writer_child `Normal base
  | [_;"--board-commit-cut";"contended";base] -> competing_writer_child `Contended base
  | [_;"--board-commit-cut";"blocked-receipt";base] -> competing_writer_child `Blocked base
  | [_;"--board-commit-cut";mode;base] -> child mode base
  | _ -> Alcotest.run "Patchbay Board work" ["commit and restart",
      [ Alcotest.test_case "post committed before callback exits" `Quick (verify_confirmed "post");
        Alcotest.test_case "comment final confirmation before callback exits" `Quick (verify_confirmed "comment");
        Alcotest.test_case "provisional comment never counts as work" `Quick (verify_pending "provisional" 23);
        Alcotest.test_case "rejected comment cleanup releases the original source on restart" `Quick verify_rejected_cleanup;
        Alcotest.test_case "refused confirmation releases an overlapping close on restart" `Quick
          (verify_overlapping_close ~contended:false);
        Alcotest.test_case "a competing ledger lock delays one rejection through restart" `Quick
          (verify_overlapping_close ~contended:true);
        Alcotest.test_case "only a durable matching rejection releases a provisional row" `Quick verify_missing_rejection;
        Alcotest.test_case "an exact rejection survives removal of the parent" `Quick verify_removed_comment ]]
