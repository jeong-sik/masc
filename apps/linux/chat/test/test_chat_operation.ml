(* The rows of RFC-native-keeper-chat-clients D3 「이어 받기」, run against the
   recorded Keeper chat responses; the cases of
   apps/apple/MascClient/Tests/ChatOperationTests.swift without the
   background ones. The fixtures answer request_id "op-1". *)

open Masc_desktop_chat
module C = Chat_operation

let new_record ?(accepted = false) () : C.record =
  { keeper = "imp"; request_id = "op-1"; body = {|{"message":"hi"}|}; accepted }

let pp_ending ppf = function
  | C.Finished -> Format.pp_print_string ppf "Finished"
  | Not_sent -> Format.pp_print_string ppf "Not_sent"
  | Unconfirmed -> Format.pp_print_string ppf "Unconfirmed"
  | Other_operation id -> Format.fprintf ppf "Other_operation %S" id
  | Malformed error -> Format.fprintf ppf "Malformed (%s)" (Fixtures.stream_error_message error)

let pp_command ppf = function
  | C.Post { since_seq; after_ms } ->
    Format.fprintf ppf "Post(since=%s, after=%d)"
      (Option.fold ~none:"none" ~some:string_of_int since_seq)
      after_ms
  | Look_up { after_ms } -> Format.fprintf ppf "Look_up(after=%d)" after_ms
  | Show frame -> Format.fprintf ppf "Show %s" (Keeper_chat_wire_j.string_of_frame frame)
  | Reload_history -> Format.pp_print_string ppf "Reload_history"
  | Sign_in First_post_refused -> Format.pp_print_string ppf "Sign_in: first POST refused"
  | Sign_in (Replay_after_lookup _) -> Format.pp_print_string ppf "Sign_in: look up the operation"
  | End ending -> Format.fprintf ppf "End %a" pp_ending ending

let command = Alcotest.testable pp_command ( = )
let commands = Alcotest.list command
let check_commands = Alcotest.check commands

let ended =
  Alcotest.testable
    (fun ppf -> function
      | C.Ended ending -> Format.fprintf ppf "Ended %a" pp_ending ending
      | Looking_up { failures } -> Format.fprintf ppf "Looking_up %d" failures
      | Streaming _ -> Format.pp_print_string ppf "Streaming"
      | Signed_out -> Format.pp_print_string ppf "Signed_out")
    ( = )

let frames_of name = Fixtures.frames ~name (Fixtures.response name)
let first_retry = List.hd C.retry_delays_ms

let feed operation received =
  List.fold_left
    (fun (operation, sent) received ->
      let operation, more = C.handle operation (C.Frame received) in
      (operation, sent @ more))
    (operation, []) received

let shown commands =
  List.filter_map
    (function
      | C.Show frame -> Some frame
      | Post _ | Look_up _ | Reload_history | Sign_in _ | End _ -> None)
    commands

let frame_of (received : Received_frame.t) = received.frame
let is_run_started : Keeper_chat_wire_t.frame -> bool = function
  | Run_started _ -> true
  | Run_finished _ | Run_error _ | Text_message_start _ | Text_message_content _ | Text_message_end _
  | Reasoning_start _ | Reasoning_message_start _ | Reasoning_message_content _
  | Reasoning_message_end _ | Reasoning_end _ | Tool_call_start _ | Tool_call_args _ | Tool_call_end _
  | Messages_snapshot _ | Custom _ ->
    false

let without_run_started frames = List.filter (fun frame -> not (is_run_started frame)) frames
let frames = Alcotest.list (Alcotest.testable (fun ppf f -> Format.pp_print_string ppf (Keeper_chat_wire_j.string_of_frame f)) ( = ))

let take n list = List.filteri (fun index _ -> index < n) list
let drop n list = List.filteri (fun index _ -> index >= n) list

let max_seq received =
  List.fold_left
    (fun best (r : Received_frame.t) ->
      match r.position with
      | Some p -> max best p.seq
      | None -> best)
    0 received

(* What the server sends again for a resume with [since]: RUN_STARTED, the
   journal from [since] on (that event included), and the frames without a
   position after the last journal frame. *)
let replay response ~since =
  let indexed = List.mapi (fun index r -> (index, r)) response in
  let last_journal =
    List.fold_left
      (fun last (index, (r : Received_frame.t)) -> if Option.is_some r.position then index else last)
      0 indexed
  in
  let journal =
    List.filter
      (fun (r : Received_frame.t) ->
        match r.position with
        | Some p -> p.seq >= since
        | None -> false)
      response
  in
  let closing =
    List.filter_map
      (fun (index, (r : Received_frame.t)) ->
        if index > last_journal && Option.is_none r.position then Some r else None)
      indexed
  in
  (List.hd response :: journal) @ closing

let each_response_runs_to_its_end () =
  List.iter
    (fun (name, _) ->
      let response = frames_of name in
      let operation, first = C.submit (new_record ()) in
      check_commands (name ^ " first") [ Post { since_seq = None; after_ms = 0 } ] first;
      let operation, sent = feed operation response in
      Alcotest.check frames (name ^ " shows every frame") (List.map frame_of response) (shown sent);
      Alcotest.(check bool) (name ^ " no history reload") false (List.mem C.Reload_history sent);
      Alcotest.check command (name ^ " ends") (End Finished) (List.nth sent (List.length sent - 1));
      Alcotest.(check bool) (name ^ " accepted") true operation.record.accepted;
      Alcotest.check ended (name ^ " phase") (Ended Finished) operation.phase)
    (Fixtures.responses ())

(* Row 1: only the stream broke. Cut every response after every frame but
   the last, resume, and let the server replay. Every frame but RUN_STARTED
   is shown once and in order. *)
let resume_after_any_cut () =
  List.iter
    (fun (name, _) ->
      let response = frames_of name in
      let journal_is_empty =
        not (List.exists (fun (r : Received_frame.t) -> Option.is_some r.position) response)
      in
      for cut = 1 to List.length response - 1 do
        let label = Printf.sprintf "%s cut %d" name cut in
        let operation, _ = C.submit (new_record ()) in
        let head = take cut response in
        let operation, before = feed operation head in
        let since = max_seq head in
        let operation, resumed = C.handle operation (Disconnected Stream_ended) in
        check_commands (label ^ " resume") [ Post { since_seq = Some since; after_ms = first_retry } ] resumed;
        let operation, after = feed operation (replay response ~since) in
        let sent = before @ after in
        Alcotest.check frames (label ^ " each frame once")
          (without_run_started (List.map frame_of response))
          (without_run_started (shown sent));
        Alcotest.check ended (label ^ " phase") (Ended Finished) operation.phase;
        Alcotest.(check int) (label ^ " one end") 1
          (List.length (List.filter (( = ) (C.End Finished)) sent));
        Alcotest.(check bool) (label ^ " history only without a journal") journal_is_empty
          (List.mem C.Reload_history sent)
      done)
    (Fixtures.responses ())

(* A frame the journal missed goes out live only and can come after a larger
   seq. It is new, so it is shown. *)
let frame_after_larger_seq () =
  let response = frames_of "one_turn.sse" in
  let journal = List.filter (fun (r : Received_frame.t) -> Option.is_some r.position) response in
  let late = List.nth journal 4 in
  let reordered = (List.hd response :: take 4 journal) @ drop 5 journal @ [ late ] in
  let operation, sent = feed (fst (C.submit (new_record ()))) reordered in
  Alcotest.(check int) "all shown" (List.length reordered) (List.length (shown sent));
  Alcotest.(check bool) "late position kept" true
    (C.Position_set.mem (Option.get late.position) operation.shown.received)

let frame_already_shown () =
  let response = frames_of "one_turn.sse" in
  let operation, _ = feed (fst (C.submit (new_record ()))) (take 5 response) in
  let _, again = feed operation (drop 1 (take 5 response)) in
  check_commands "nothing again" [] again

let first_post_closed_without_frames () =
  let operation, _ = C.submit (new_record ()) in
  check_commands "sent again" [ Post { since_seq = Some 0; after_ms = first_retry } ]
    (snd (C.handle operation (Disconnected Stream_ended)))

(* A server that is down is tried again with the TUI's steps, and a journal
   frame starts the steps again. *)
let tries_wait_longer () =
  let response = frames_of "one_turn.sse" in
  let operation, _ = C.submit (new_record ()) in
  let operation, delays =
    List.fold_left
      (fun (operation, delays) _ ->
        let operation, sent = C.handle operation (Disconnected Stream_ended) in
        (operation, delays @ [ List.hd sent ]))
      (operation, []) (List.init 7 Fun.id)
  in
  check_commands "steps"
    (List.map (fun s -> C.Post { since_seq = Some 0; after_ms = s * 1000 }) [ 1; 2; 4; 8; 15; 15; 15 ])
    delays;
  let operation, _ = feed operation (take 3 response) in
  let since = C.resume_seq operation in
  let operation, first = C.handle operation (Disconnected Stream_ended) in
  let operation, second = C.handle operation (Disconnected Stream_ended) in
  let _, third = C.handle operation (Disconnected Stream_ended) in
  check_commands "progress starts again"
    [ Post { since_seq = Some since; after_ms = 1000 }; Post { since_seq = Some since; after_ms = 1000 };
      Post { since_seq = Some since; after_ms = 2000 } ]
    (first @ second @ third)

(* Rows 3 and 4: back after the app was quit, with an accepted operation.
   The new screen has shown nothing, so the resume asks for the whole
   journal. *)
let known_operation_after_restart () =
  let response = frames_of "one_turn.sse" in
  let before, _ = feed (fst (C.submit (new_record ()))) (take 6 response) in
  Alcotest.(check bool) "accepted" true before.record.accepted;
  let operation, first = C.restore before.record in
  check_commands "looks up" [ Look_up { after_ms = 0 } ] first;
  let operation, post = C.handle operation (Looked_up Known) in
  check_commands "whole journal" [ Post { since_seq = Some 0; after_ms = 0 } ] post;
  let _, sent = feed operation (replay response ~since:0) in
  Alcotest.check frames "everything shown" (List.map frame_of response) (shown sent)

(* Row 8 with the screen still up: what it showed comes back with the
   sign-in, and the resume goes on from there. *)
let screen_through_sign_in () =
  let response = frames_of "one_turn.sse" in
  let before, head = feed (fst (C.submit (new_record ()))) (take 6 response) in
  let before, sign_in = C.handle before Unauthorized in
  let after_sign_in = C.Replay_after_lookup before.shown in
  check_commands "sign in" [ Sign_in after_sign_in ] sign_in;
  let since = max_seq (take 6 response) in
  let operation, _ = C.restore ~after_sign_in before.record in
  let operation, post = C.handle operation (Looked_up Known) in
  check_commands "resumes where it was" [ Post { since_seq = Some since; after_ms = 0 } ] post;
  let _, rest = feed operation (replay response ~since) in
  Alcotest.check frames "each frame once"
    (without_run_started (List.map frame_of response))
    (without_run_started (shown (head @ rest)))

let lookups () =
  let forgot, _ = C.restore (new_record ~accepted:true ()) in
  check_commands "accepted, forgotten" [ Reload_history; End Unconfirmed ]
    (snd (C.handle forgot (Looked_up Unknown)));
  let known, _ = C.restore (new_record ()) in
  check_commands "never accepted, known" [ Post { since_seq = Some 0; after_ms = 0 } ]
    (snd (C.handle known (Looked_up Known)));
  let unknown, _ = C.restore (new_record ()) in
  check_commands "never accepted, unknown" [ End Not_sent ]
    (snd (C.handle unknown (Looked_up Unknown)));
  let front, _ = C.restore (new_record ~accepted:true ()) in
  let front, a = C.handle front (Looked_up (No_answer (Unavailable 503))) in
  let front, b = C.handle front (Looked_up (No_answer (Unavailable 503))) in
  let front, c = C.handle front (Looked_up (No_answer (Unavailable 503))) in
  let _, d = C.handle front (Looked_up Known) in
  check_commands "asked again with growing waits"
    [ Look_up { after_ms = 1000 }; Look_up { after_ms = 2000 }; Look_up { after_ms = 4000 };
      Post { since_seq = Some 0; after_ms = 0 } ]
    (a @ b @ c @ d);
  List.iter
    (fun accepted ->
      let operation, _ = C.restore (new_record ~accepted ()) in
      check_commands "refused lookup" [ Reload_history; End Unconfirmed ]
        (snd (C.handle operation (Looked_up Lookup_refused))))
    [ false; true ]

(* Row 6: the server answers a resume of a settled operation whose journal
   is gone with RUN_STARTED and the run's end, nothing between. *)
let journal_gone () =
  let response = frames_of "one_turn.sse" in
  let head = List.hd response and run_end = List.nth response (List.length response - 1) in
  let operation, _ = C.restore (new_record ~accepted:true ()) in
  let operation, _ = C.handle operation (Looked_up Known) in
  let operation, a = C.handle operation (Frame head) in
  check_commands "head" [ Show head.frame ] a;
  check_commands "end reloads history" [ Show run_end.frame; Reload_history; End Finished ]
    (snd (C.handle operation (Frame run_end)))

let replay_of_shown_frames_only () =
  let response = frames_of "one_turn.sse" in
  let operation, _ = feed (fst (C.submit (new_record ()))) (take 6 response) in
  let since = C.resume_seq operation in
  let operation, post = C.handle operation (Disconnected Stream_ended) in
  check_commands "resume" [ Post { since_seq = Some since; after_ms = first_retry } ] post;
  let run_end = List.nth response (List.length response - 1) in
  let _, sent = feed operation [ List.hd response; List.nth response 5; run_end ] in
  check_commands "no history needed"
    [ Show (List.hd response).frame; Show run_end.frame; End Finished ]
    sent

let replay_broken_before_first_frame () =
  let operation, _ = C.restore (new_record ~accepted:true ()) in
  let operation, _ = C.handle operation (Looked_up Known) in
  check_commands "sent again" [ Post { since_seq = Some 0; after_ms = first_retry } ]
    (snd (C.handle operation (Disconnected Stream_ended)))

(* The ends the server writes when it closes a run have no position; a cut
   between them and the run's end makes the resume send them again. *)
let item_end_not_shown_again () =
  let response = frames_of "cancelled_after_cut_turn.sse" in
  let cut = List.length response - 1 in
  let operation, before = feed (fst (C.submit (new_record ()))) (take cut response) in
  let operation, _ = C.handle operation (Disconnected Stream_ended) in
  let _, after = feed operation (replay response ~since:(C.resume_seq operation)) in
  let ends frames = List.filter (fun frame -> Option.is_some (C.ended_item frame)) frames in
  let expected = ends (List.map frame_of response) in
  Alcotest.(check bool) "has item ends" true (expected <> []);
  Alcotest.check frames "each end once" expected (ends (shown (before @ after)))

let refusal () =
  let response = frames_of "failed_in_turn.sse" in
  List.nth response (List.length response - 1)

(* Row 7: a refused submit is a RUN_ERROR with no RUN_STARTED before it. *)
let run_error_before_run_started () =
  let refusal = refusal () in
  (match refusal.frame with
   | Keeper_chat_wire_t.Run_error _ -> ()
   | Run_started _ | Run_finished _ | Text_message_start _ | Text_message_content _ | Text_message_end _
   | Reasoning_start _ | Reasoning_message_start _ | Reasoning_message_content _
   | Reasoning_message_end _ | Reasoning_end _ | Tool_call_start _ | Tool_call_args _ | Tool_call_end _
   | Messages_snapshot _ | Custom _ ->
     Alcotest.fail "failed_in_turn.sse does not end with RUN_ERROR");
  let not_taken, _ = C.submit (new_record ()) in
  let not_taken, a = C.handle not_taken (Frame refusal) in
  check_commands "asks" [ Show refusal.frame; Look_up { after_ms = first_retry } ] a;
  let not_taken, b = C.handle not_taken (Disconnected Stream_ended) in
  check_commands "no POST open" [] b;
  check_commands "unknown: not sent" [ End Not_sent ] (snd (C.handle not_taken (Looked_up Unknown)));
  let taken, _ = C.submit (new_record ()) in
  let taken, _ = C.handle taken (Frame refusal) in
  check_commands "known: resumed" [ Post { since_seq = Some 0; after_ms = 0 } ]
    (snd (C.handle taken (Looked_up Known)));
  let resumed, _ = C.restore (new_record ~accepted:true ()) in
  let resumed, _ = C.handle resumed (Looked_up Known) in
  let resumed, c = C.handle resumed (Frame refusal) in
  check_commands "resume refused: asks" [ Show refusal.frame; Look_up { after_ms = first_retry } ] c;
  check_commands "accepted, unknown: unconfirmed" [ Reload_history; End Unconfirmed ]
    (snd (C.handle resumed (Looked_up Unknown)))

let resume_refused_again_and_again () =
  let refusal = refusal () in
  let operation, _ = C.restore (new_record ~accepted:true ()) in
  let operation, _ = C.handle operation (Looked_up Known) in
  let _, waits =
    List.fold_left
      (fun (operation, waits) _ ->
        let operation, sent = C.handle operation (Frame refusal) in
        let looks =
          List.filter
            (function
              | C.Look_up _ -> true
              | Post _ | Show _ | Reload_history | Sign_in _ | End _ -> false)
            sent
        in
        let operation, _ = C.handle operation (Looked_up Known) in
        (operation, waits @ looks))
      (operation, []) (List.init 6 Fun.id)
  in
  check_commands "growing waits"
    (List.map (fun s -> C.Look_up { after_ms = s * 1000 }) [ 1; 2; 4; 8; 15; 15 ])
    waits

let http_refusals () =
  let first, _ = C.submit (new_record ()) in
  check_commands "first POST refused" [ End Not_sent ] (snd (C.handle first Refused));
  let resumed, _ = C.submit (new_record ()) in
  let resumed, _ = C.handle resumed (Disconnected Stream_ended) in
  check_commands "resume refused" [ Look_up { after_ms = 2000 } ] (snd (C.handle resumed Refused))

(* Row 8: a refused token goes to sign-in and keeps the record. *)
let refused_token () =
  let record = new_record () in
  let operation, _ = C.submit record in
  let operation, sent = C.handle operation Unauthorized in
  check_commands "sign in after the first POST got 401" [ Sign_in First_post_refused ] sent;
  Alcotest.check ended "signed out" Signed_out operation.phase;
  Alcotest.(check bool) "record kept" true (operation.record = record);
  let renewed, post = C.restore ~after_sign_in:First_post_refused operation.record in
  check_commands "resubmits through the renewed session" [ Post { since_seq = None; after_ms = 0 } ] post;
  Alcotest.(check bool) "uses the same saved operation" true (renewed.record = record);
  let shared_lookup = C.Replay_after_lookup C.nothing_shown in
  let maybe_sent, _ = C.handle (fst (C.submit record)) (Disconnected Stream_ended) in
  check_commands "401 on a retry after a lost connection requires a lookup"
    [ Sign_in shared_lookup ] (snd (C.handle maybe_sent Unauthorized));
  let lookup, _ = C.restore record in
  check_commands "lookup refused token" [ Sign_in shared_lookup ] (snd (C.handle lookup (Looked_up Token_refused)))

let other_operation () =
  let operation, _ = C.submit (new_record ()) in
  let other =
    Keeper_chat_wire_j.frame_of_string
      {|{"type":"RUN_STARTED","timestamp":1,"threadId":"keeper:imp","runId":"r","protocolVersion":"1.0","metadata":{"masc":{"operationId":"op-2","state":"Succeeded","queuedCount":0}}}|}
  in
  let operation, sent = C.handle operation (Frame { position = None; frame = other }) in
  check_commands "ends" [ End (Other_operation "op-2") ] sent;
  Alcotest.(check bool) "not accepted" false operation.record.accepted

let malformed_event () =
  let operation, _ = C.submit (new_record ()) in
  let error = Received_frame.Bad_position "x" in
  check_commands "ends" [ Reload_history; End (Malformed error) ]
    (snd (C.handle operation (Malformed_event error)))

(* A frame a newer server added draws nothing, yet moves the journal on:
   the resume starts after it, and its replay adds nothing. *)
let unrecognized_frame () =
  let head = take 3 (frames_of "one_turn.sse") in
  let operation, _ = feed (fst (C.submit (new_record ()))) head in
  let seq = max_seq head + 1 in
  let unknown : Received_frame.unrecognized = { position = Some { seq; ordinal = 0 }; name = Kind "STEP_STARTED" } in
  let operation, sent = C.handle operation (Unrecognized_frame unknown) in
  check_commands "draws nothing" [] sent;
  Alcotest.(check int) "the resume starts at it" seq (C.resume_seq operation);
  let operation, again = C.handle operation (Unrecognized_frame unknown) in
  check_commands "its replay adds nothing" [] again;
  check_commands "resumes from it" [ Post { since_seq = Some seq; after_ms = first_retry } ]
    (snd (C.handle operation (Disconnected Stream_ended)))

let () =
  Alcotest.run "chat_operation"
    [
      ( "fixtures",
        [
          Alcotest.test_case "each response to its end" `Quick each_response_runs_to_its_end;
          Alcotest.test_case "resume after any cut" `Quick resume_after_any_cut;
          Alcotest.test_case "frame after a larger seq" `Quick frame_after_larger_seq;
          Alcotest.test_case "frame already shown" `Quick frame_already_shown;
          Alcotest.test_case "item end once" `Quick item_end_not_shown_again;
        ] );
      ( "resume",
        [
          Alcotest.test_case "first POST closed" `Quick first_post_closed_without_frames;
          Alcotest.test_case "growing waits" `Quick tries_wait_longer;
          Alcotest.test_case "known after restart" `Quick known_operation_after_restart;
          Alcotest.test_case "through sign-in" `Quick screen_through_sign_in;
          Alcotest.test_case "lookups" `Quick lookups;
          Alcotest.test_case "journal gone" `Quick journal_gone;
          Alcotest.test_case "replay of shown frames" `Quick replay_of_shown_frames_only;
          Alcotest.test_case "replay broken early" `Quick replay_broken_before_first_frame;
        ] );
      ( "refusals",
        [
          Alcotest.test_case "RUN_ERROR before RUN_STARTED" `Quick run_error_before_run_started;
          Alcotest.test_case "resume refused again" `Quick resume_refused_again_and_again;
          Alcotest.test_case "HTTP refusals" `Quick http_refusals;
          Alcotest.test_case "refused token" `Quick refused_token;
          Alcotest.test_case "other operation" `Quick other_operation;
          Alcotest.test_case "malformed event" `Quick malformed_event;
          Alcotest.test_case "unrecognized frame" `Quick unrecognized_frame;
        ] );
    ]
