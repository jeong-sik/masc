(* The order of overlapping tool calls and the demand for frames. A scripted
   reader stands for the client; nothing here starts a process. The mock
   backend raises [Deadlock_detected] when every fiber waits, so calls that
   wrongly wait for each other fail the case instead of hanging it. *)

module Overlap = Runtime_tool_overlap

let check = Alcotest.check
let strings = Alcotest.(list string)

(* A client whose frames are given up front. [reads] counts how many were asked
   for. *)
let scripted frames =
  let left = ref frames and reads = ref 0 in
  let read () =
    incr reads;
    match !left with
    | [] -> Error "closed"
    | frame :: rest ->
      left := rest;
      Ok frame
  in
  read, reads
;;

let with_overlap frames f =
  Eio_mock.Backend.run (fun () ->
    Eio.Switch.run (fun sw ->
      let read, reads = scripted frames in
      f (Overlap.create ~sw ~read) reads))
;;

let rec answers overlap =
  match Overlap.next_answer overlap with
  | None -> []
  | Some answer -> answer :: answers overlap
;;

let test_concurrent_calls_overlap () =
  with_overlap [] (fun overlap _ ->
    let second_ran, tell = Eio.Promise.create () in
    Overlap.admit overlap Concurrent (fun () -> Eio.Promise.await second_ran; "first");
    Overlap.admit overlap Concurrent (fun () -> Eio.Promise.resolve tell (); "second");
    check strings "the first call finishes only because the second ran beside it"
      [ "second"; "first" ] (answers overlap))
;;

let test_a_serial_call_fences_both_sides () =
  with_overlap [] (fun overlap _ ->
    let started = ref [] in
    let release, let_go = Eio.Promise.create () in
    let call name ~wait () =
      started := name :: !started;
      if wait then Eio.Promise.await release;
      name
    in
    Overlap.admit overlap Concurrent (call "read-1" ~wait:true);
    Overlap.admit overlap Concurrent (call "read-2" ~wait:false);
    Overlap.admit overlap Serial (call "write" ~wait:false);
    Overlap.admit overlap Concurrent (call "read-3" ~wait:false);
    check Alcotest.(option string) "the call beside the held one answers" (Some "read-2")
      (Overlap.next_answer overlap);
    check strings "neither the write nor the read after it has started" [ "read-1"; "read-2" ]
      (List.rev !started);
    Eio.Promise.resolve let_go ();
    check strings "then they run in the order they were admitted" [ "read-1"; "write"; "read-3" ]
      (answers overlap))
;;

let event : (string, string, string) Overlap.event Alcotest.testable =
  Alcotest.testable
    (fun ppf -> function
      | Overlap.Frame frame -> Fmt.pf ppf "Frame %s" frame
      | Reading_ended error -> Fmt.pf ppf "Reading_ended %s" error
      | Answer answer -> Fmt.pf ppf "Answer %s" answer)
    ( = )
;;

let test_frames_are_read_on_demand () =
  with_overlap [ "one"; "two" ] (fun overlap reads ->
    check event "the first frame" (Overlap.Frame "one") (Overlap.next overlap);
    Eio.Fiber.yield ();
    check Alcotest.int "nothing is read past the frame that was asked for" 1 !reads)
;;

let test_a_client_that_left_still_gets_its_calls_settled () =
  with_overlap [ "one" ] (fun overlap reads ->
    let release, let_go = Eio.Promise.create () in
    check event "the frame" (Overlap.Frame "one") (Overlap.next overlap);
    Overlap.admit overlap Serial (fun () -> Eio.Promise.await release; "held");
    check event "the end of reading does not wait for the call" (Overlap.Reading_ended "closed")
      (Overlap.next overlap);
    Eio.Promise.resolve let_go ();
    check event "its answer comes next" (Overlap.Answer "held") (Overlap.next overlap);
    check event "then the end again, without another read" (Overlap.Reading_ended "closed")
      (Overlap.next overlap);
    check Alcotest.int "two reads" 2 !reads)
;;

let test_settling_drops_a_frame_that_was_being_read () =
  Eio_mock.Backend.run (fun () ->
    Eio.Switch.run (fun sw ->
      let frame, send = Eio.Promise.create () in
      let reads = ref 0 in
      let overlap =
        Overlap.create ~sw ~read:(fun () -> incr reads; Ok (Eio.Promise.await frame))
      in
      let release, let_go = Eio.Promise.create () in
      Overlap.admit overlap Concurrent (fun () -> "quick");
      Overlap.admit overlap Concurrent (fun () -> Eio.Promise.await release; "slow");
      check event "an answer comes while a read is under way" (Overlap.Answer "quick")
        (Overlap.next overlap);
      Eio.Promise.resolve send "late";
      Eio.Fiber.yield ();
      Eio.Promise.resolve let_go ();
      check strings "only the answers are left" [ "slow" ] (answers overlap);
      check Alcotest.int "no further read was started" 1 !reads))
;;

let () =
  Alcotest.run
    "runtime_tool_overlap"
    [ ( "order"
      , [ Alcotest.test_case "concurrent calls overlap" `Quick test_concurrent_calls_overlap
        ; Alcotest.test_case "a serial call fences both sides" `Quick
            test_a_serial_call_fences_both_sides
        ] )
    ; ( "frames"
      , [ Alcotest.test_case "frames are read on demand" `Quick test_frames_are_read_on_demand
        ; Alcotest.test_case "a client that left still gets its calls settled" `Quick
            test_a_client_that_left_still_gets_its_calls_settled
        ; Alcotest.test_case "settling drops a frame that was being read" `Quick
            test_settling_drops_a_frame_that_was_being_read
        ] )
    ]
;;
