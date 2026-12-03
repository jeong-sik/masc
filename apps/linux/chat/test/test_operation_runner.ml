(* Operation_runner with a scripted transport: which POSTs and lookups it
   makes, how long it waits, and what it hands to the screen. *)

open Masc_desktop_chat
module C = Chat_operation
module R = Operation_runner

type script = {
  mutable posts : C.input option list list;  (** One list of pulls per POST, in order. *)
  mutable lookups : C.lookup list;
  mutable bodies : string list;
  mutable sleeps : int list;
  mutable pulls : int;
}

let transport script : R.transport =
  {
    with_post =
      (fun ~body k ->
        script.bodies <- script.bodies @ [ body ];
        match script.posts with
        | [] -> Alcotest.fail "a POST nobody scripted"
        | inputs :: rest ->
          script.posts <- rest;
          let remaining = ref inputs in
          k (fun () ->
              script.pulls <- script.pulls + 1;
              match !remaining with
              | [] -> None
              | input :: rest ->
                remaining := rest;
                input));
    look_up =
      (fun ~keeper:_ ~request_id:_ ->
        match script.lookups with
        | [] -> Alcotest.fail "a lookup nobody scripted"
        | answer :: rest ->
          script.lookups <- rest;
          answer);
    sleep_ms = (fun ms -> script.sleeps <- script.sleeps @ [ ms ]);
  }

let record ?(accepted = false) () : C.record =
  { keeper = "imp"; request_id = "op-1"; body = "first"; accepted }

let body = function
  | None -> "first"
  | Some since -> Printf.sprintf "since %d" since

let run script start =
  let events = ref [] in
  R.run (transport script) ~body ~on_event:(fun event -> events := !events @ [ event ]) start;
  !events

let frames_of name = Fixtures.frames ~name (Fixtures.response name)
let as_inputs received = List.map (fun r -> Some (C.Frame r)) received
let take n list = List.filteri (fun index _ -> index < n) list

let shown_count events =
  List.length
    (List.filter
       (function
         | R.Show _ -> true
         | Reload_history | Record_changed _ | Sign_in _ | Ended _ | Interrupted _ -> false)
       events)

let interruption =
  Alcotest.testable
    (fun ppf -> function
      | C.Stream_ended -> Format.pp_print_string ppf "Stream_ended"
      | Went_quiet -> Format.pp_print_string ppf "Went_quiet"
      | Unavailable status -> Format.fprintf ppf "Unavailable %d" status
      | Unreachable message -> Format.fprintf ppf "Unreachable %S" message)
    ( = )

let interruptions events =
  List.filter_map
    (function
      | R.Interrupted why -> Some why
      | Show _ | Reload_history | Record_changed _ | Sign_in _ | Ended _ -> None)
    events

let last events = List.nth events (List.length events - 1)

let ended_with expected events =
  match last events with
  | R.Ended ending -> ending = expected
  | Show _ | Reload_history | Record_changed _ | Sign_in _ | Interrupted _ -> false

let new_script () = { posts = []; lookups = []; bodies = []; sleeps = []; pulls = 0 }

let a_whole_response () =
  let response = frames_of "one_turn.sse" in
  let script = { (new_script ()) with posts = [ as_inputs response @ [ None ] ] } in
  let events = run script (C.submit (record ())) in
  Alcotest.(check (list string)) "one POST" [ "first" ] script.bodies;
  Alcotest.(check int) "every frame shown" (List.length response) (shown_count events);
  Alcotest.(check bool) "ends finished" true (ended_with C.Finished events);
  Alcotest.(check int) "record saved once" 1
    (List.length
       (List.filter
          (function
            | R.Record_changed r -> r.accepted
            | Show _ | Reload_history | Sign_in _ | Ended _ | Interrupted _ -> false)
          events));
  Alcotest.(check int) "stops pulling at the run's end" (List.length response) script.pulls

let a_cut_and_a_resume () =
  let response = frames_of "one_turn.sse" in
  let cut = 6 in
  let head = take cut response in
  let since =
    List.fold_left
      (fun best (r : Received_frame.t) -> Option.fold ~none:best ~some:(fun (p : Received_frame.position) -> max best p.seq) r.position)
      0 head
  in
  let replay =
    List.hd response
    :: List.filter
         (fun (r : Received_frame.t) ->
           match r.position with
           | Some p -> p.seq >= since
           | None -> false)
         response
    @ [ List.nth response (List.length response - 1) ]
  in
  let script = { (new_script ()) with posts = [ as_inputs head @ [ None ]; as_inputs replay ] } in
  let events = run script (C.submit (record ())) in
  Alcotest.(check (list string)) "resumed with since_seq" [ "first"; Printf.sprintf "since %d" since ] script.bodies;
  Alcotest.(check (list int)) "waited the first step" [ 1000 ] script.sleeps;
  Alcotest.(check (list interruption)) "says why" [ C.Stream_ended ] (interruptions events);
  Alcotest.(check bool) "ends finished" true (ended_with C.Finished events)

let refused_token () =
  let response = frames_of "one_turn.sse" in
  let script = { (new_script ()) with posts = [ as_inputs (take 3 response) @ [ Some C.Unauthorized ] ] } in
  let events = run script (C.submit (record ())) in
  (match last events with
   | R.Sign_in (Replay_after_lookup shown) ->
     Alcotest.(check bool) "hands back what was shown" true (not (C.Position_set.is_empty shown.received))
   | Sign_in First_post_refused -> Alcotest.fail "a turn with frames might have been admitted"
   | Show _ | Reload_history | Record_changed _ | Ended _ | Interrupted _ -> Alcotest.fail "no sign-in");
  Alcotest.(check int) "one POST only" 1 (List.length script.bodies)

let restore_with_lookups () =
  let response = frames_of "one_turn.sse" in
  let script =
    {
      (new_script ()) with
      lookups = [ C.No_answer (Unavailable 503); No_answer (Unavailable 503); Known ];
      posts = [ as_inputs response ];
    }
  in
  let events = run script (C.restore (record ~accepted:true ())) in
  Alcotest.(check (list int)) "growing waits" [ 1000; 2000 ] script.sleeps;
  Alcotest.(check (list interruption)) "says why" [ C.Unavailable 503; Unavailable 503 ] (interruptions events);
  Alcotest.(check (list string)) "whole journal" [ "since 0" ] script.bodies;
  Alcotest.(check bool) "ends finished" true (ended_with C.Finished events)

let refusal_then_unknown () =
  let response = frames_of "failed_in_turn.sse" in
  let refusal = List.nth response (List.length response - 1) in
  let script =
    { (new_script ()) with posts = [ [ Some (C.Frame refusal) ] ]; lookups = [ C.Unknown ] }
  in
  let events = run script (C.submit (record ())) in
  Alcotest.(check (list int)) "asked after the first step" [ 1000 ] script.sleeps;
  Alcotest.(check bool) "not sent" true (ended_with C.Not_sent events);
  Alcotest.(check int) "the refusal is shown" 1 (shown_count events)

let () =
  Alcotest.run "operation_runner"
    [
      ( "runs",
        [
          Alcotest.test_case "a whole response" `Quick a_whole_response;
          Alcotest.test_case "a cut and a resume" `Quick a_cut_and_a_resume;
          Alcotest.test_case "refused token" `Quick refused_token;
          Alcotest.test_case "restore with lookups" `Quick restore_with_lookups;
          Alcotest.test_case "refusal then unknown" `Quick refusal_then_unknown;
        ] );
    ]
