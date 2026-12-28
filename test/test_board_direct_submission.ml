open Masc
open Alcotest

module Send = Board.Direct_submission
module Failure = Board.Post_publication_failure

let () = Mirage_crypto_rng_unix.use_default ()

let agent name = Result.get_ok (Board.Agent_id.parse name)
let alice = agent "alice"
let bob = agent "bob"
let lookup =
  Recipient_lookup.make (fun candidate ->
    Ok (Some (agent (Recipient_lookup.Candidate.to_string candidate))))

let restart ?(recipient_lookup = lookup) base =
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl ~base_path:base ~recipient_lookup ())

let in_board test () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base = Filename.temp_dir "board-send-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    Masc_test_deps.with_workspace base @@ fun () ->
    restart base;
    test base)

let id = Result.get_ok (Send.of_string "019b13d8-d57b-7158-8d8a-9f2a00000001")
let next = Result.get_ok (Send.of_string "019b13d8-d57b-7158-8d8a-9f2a00000002")
let author = "writer"
let body = "@bob @alice original"
let title = "meeting"
let targets = [alice; bob]

let send ?(author = author) ?(title = title) ?(body = body) ?hearth
    ?(confirmed_direct_targets = targets) submission =
  Board_dispatch.create_post_with_unresolved ~author ~title ~content:body
    ~post_kind:Board.Human_post ~visibility:Board.Direct ?hearth
    ~confirmed_direct_targets ~submission ()

let accepted = function
  | Ok value -> value
  | Error failure -> fail (Failure.to_string failure)

let refused = function
  | Ok _ -> fail "unexpected publication"
  | Error failure ->
    check bool "refusal before any write" true
      (Failure.effect_disposition failure = Failure_effect.Proven_pre_effect);
    match Failure.cause failure with
    | Failure.Board_error error -> error
    | Failure.Raised exn -> raise exn

let invalid result =
  match refused result with
  | Board.Validation_error _ -> ()
  | error -> fail (Board.show_board_error error)

let number (creation : Board.post_creation) = Board.Post_id.to_string creation.post.id
let count expected =
  let posts = Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator () in
  check int "posts in the workspace" expected (List.length posts)

let concurrent base =
  let signals = ref 0 and changes = ref [] in
  Board_dispatch.set_board_signal_hook (fun _ -> incr signals);
  Board_dispatch.set_board_sse_hook (fun event -> changes := event :: !changes);
  let submit () = accepted (send (Send.Publish id)) in
  let first, second = Eio.Fiber.pair submit submit in
  check string "same receipt" (number first) (number second);
  check bool "exactly one append" true
    (match first.publication, second.publication with
     | Board.Published, Board.Recovered | Board.Recovered, Board.Published -> true
     | Board.Published, Board.Published | Board.Recovered, Board.Recovered -> false);
  check int "Keeper notified once" 1 !signals;
  check bool "one private invalidation" true (!changes = [Board_dispatch.Board_changed]);
  count 1;
  (* No flush: the append itself has to contain the receipt. *)
  restart base;
  Board_dispatch.set_board_signal_hook (fun _ -> incr signals);
  Board_dispatch.set_board_sse_hook (fun event -> changes := event :: !changes);
  let recovered = accepted (send ~confirmed_direct_targets:[bob; alice; bob]
      ~title:("  " ^ title) ~body:(body ^ " ") (Send.Recover id)) in
  check string "same post after restart" (number first) (number recovered);
  check string "repeat write after restart" (number first) (number (submit ()));
  check int "no wake on lookup or replay" 1 !signals;
  check int "no second invalidation" 1 (List.length !changes);
  count 1

let separate_sends _base =
  invalid (send (Send.Recover id));
  count 0;
  let first = accepted (send (Send.Publish id)) in
  invalid (send ~title:"different" (Send.Publish id));
  invalid (send ~body:"@bob @alice changed" (Send.Recover id));
  invalid (send ~hearth:"elsewhere" (Send.Publish id));
  invalid (send ~confirmed_direct_targets:[bob] (Send.Recover id));
  invalid (send ~body:"@bob only" ~confirmed_direct_targets:[bob] (Send.Publish id));
  invalid (send ~author:"somebody" (Send.Recover id));
  count 1;
  let another = accepted (send ~author:"somebody" (Send.Publish id)) in
  let intended = accepted (send (Send.Publish next)) in
  check bool "another writer owns a separate send" false (number first = number another);
  check bool "same text can be sent again intentionally" false (number first = number intended);
  count 3

let reassigned_name base =
  let signals = ref [] in
  let reopen_for owner =
    let recipient_lookup = Recipient_lookup.make (fun candidate ->
      Ok (if String.equal (Recipient_lookup.Candidate.to_string candidate) "desk"
          then Some owner else None)) in
    restart ~recipient_lookup base;
    Board_dispatch.set_board_signal_hook (fun notice -> signals := notice :: !signals)
  in
  let address owner action = send ~body:"@desk original" ~confirmed_direct_targets:[owner] action in
  let visible name =
    Board_dispatch.list_posts ~reader:(Masc_board_handlers.Board_access.named name) ()
    |> List.map (fun (post : Board.post) -> Board.Post_id.to_string post.id)
  in
  reopen_for alice;
  let first = number (accepted (address alice (Send.Publish id))) in
  reopen_for bob;
  (* The old confirmation no longer matches @desk. The new one matches
     @desk but cannot stand in for the audience on the saved receipt. *)
  invalid (address alice (Send.Recover id));
  invalid (address bob (Send.Recover id));
  let second = number (accepted (address bob (Send.Publish next))) in
  check string "the second receipt finds its own post" second
    (number (accepted (address bob (Send.Recover next))));
  reopen_for alice;
  check string "the original receipt works again" first
    (number (accepted (address alice (Send.Recover id))));
  check (list string) "Alice reads only her delivery" [first] (visible "alice");
  check (list string) "Bob reads only his delivery" [second] (visible "bob");
  let delivery (notice : Board_dispatch.addressed_board_signal) =
    match notice.audience with
    | Board.Targets recipients -> notice.signal.post_id, List.map Board.Agent_id.to_string recipients
    | Board.Broadcast | Board.Thread_participants | Board.Discoverable ->
      fail "a Direct delivery lost its recipients"
  in
  check (list (pair string (list string))) "only the two publications notified their readers"
    [first, ["alice"]; second, ["bob"]] (List.rev_map delivery !signals);
  count 2

let after_edit base =
  let post_id = number (accepted (send (Send.Publish id))) in
  let edited = "@bob @alice revised" in
  ignore (Result.get_ok (Board_dispatch.update_post ~post_id ~editor:author ~title
    ~body:edited ~content:edited ()));
  Board_dispatch.flush ();
  restart base;
  let stored = accepted (send (Send.Recover id)) in
  check string "the original draft identifies the post" post_id (number stored);
  check string "recovery preserves edits" edited stored.post.body;
  invalid (send ~body:edited (Send.Publish id));
  let fields = Yojson.Safe.Util.to_assoc (Board.post_to_yojson stored.post) in
  let refuses_receipt (other : Board.post) =
    check bool "another kind of post cannot claim this send" true
      (Option.is_none (Board.post_of_yojson (Board.post_to_yojson other)))
  in
  refuses_receipt { stored.post with visibility = Board.Internal };
  refuses_receipt { stored.post with post_kind = Board.Automation_post };
  refuses_receipt { stored.post with audience = None };
  let rejects value =
    check bool "invalid receipt refuses the row" true
      (Option.is_none (Board.post_of_yojson (`Assoc (("direct_submission", value) ::
         List.remove_assoc "direct_submission" fields))))
  in
  rejects `Null;
  rejects (`List [`String "key"; `String "request"]);
  check bool "duplicate receipt refuses the row" true
    (Option.is_none (Board.post_of_yojson (`Assoc
      (("direct_submission", List.assoc "direct_submission" fields) :: fields))));
  count 1

let after_delete base =
  let post_id = number (accepted (send (Send.Publish id))) in
  let stale = Board.create_store ~base_path:base () in
  let rows = Result.get_ok (Masc_board_handlers.Board_votes_json.load_persisted_posts stale) in
  check int "a second reader observed the post" 1 rows;
  ignore (Result.get_ok (Board_dispatch.delete_post ~authorization:Board.Operator_deletion ~post_id));
  let old = Board.create_post_with_audience stale ~lookup ~author ~title ~content:body
    ~post_kind:Board.Human_post ~visibility:Board.Direct
    ~confirmed_direct_targets:targets ~submission:(Send.Recover id) () in
  (match refused old with
   | Board.Io_error _ -> ()
   | error -> fail (Board.show_board_error error));
  restart base;
  invalid (send (Send.Recover id));
  count 0

let () =
  run "Direct submissions"
    [ "send", [
        test_case "concurrent sends, alerts and restart" `Quick (in_board concurrent);
        test_case "author, intent and request identity" `Quick (in_board separate_sends);
        test_case "a reassigned name cannot redirect a receipt" `Quick (in_board reassigned_name);
        test_case "edits preserve the original receipt" `Quick (in_board after_edit);
        test_case "a stale reader cannot confirm a deleted post" `Quick (in_board after_delete);
      ] ]
