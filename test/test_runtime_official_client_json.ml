(* The official-client idle window keeps a line that arrived as it passed.

   [Runtime_official_client_json.Make(E).with_idle_timeout] bounds every
   read of the claude code, codex app-server and antigravity lanes. It raced
   the read against a timer with [Eio.Time.with_timeout], which keeps
   whichever arm finished first: a line that arrived as the window passed
   ended the turn as an idle timeout. The mock clock queues the timer's
   wake-up ahead of the read's on purpose. *)
open Alcotest

module Stderr = Runtime_official_client_json.Stderr

let test_stderr_masks_across_reads_and_lines () =
  List.iter
    (fun (label, chunks, secret) ->
      let captured = Stderr.create ~limit:4096 in
      List.iter (Stderr.append captured) chunks;
      let text = Stderr.contents captured in
      check bool (label ^ ": credential hidden") false
        (Astring.String.is_infix ~affix:secret text);
      check bool (label ^ ": reason retained") true
        (Astring.String.is_infix ~affix:"authentication failed" text);
      check bool (label ^ ": masking is visible") true
        (Astring.String.is_infix ~affix:"[REDACTED]" text))
    [ "bearer", [ "authentication failed: Authorization: be"; "arer fixture-secret" ], "fixture-secret"
    ; "PEM", [ "authentication failed\n-----BEGIN PRIVATE KEY-----\n";
                "PRIVATE-FIXTURE-BODY\n"; "-----END PRIVATE KEY-----" ], "PRIVATE-FIXTURE-BODY"
    ]
;;

let test_stderr_overflow_never_exposes_a_suffix_without_its_prefix () =
  let captured = Stderr.create ~limit:64 in
  Stderr.append captured "Authorization: Bearer ";
  Stderr.append captured (String.make 96 's');
  Stderr.append captured "credential-tail";
  check string "over-limit bytes are discarded, not returned as a raw tail"
    "[stderr omitted: byte limit]" (Stderr.contents captured);
  let pem = Stderr.create ~limit:64 in
  Stderr.append pem "-----BEGIN PRIVATE KEY-----\n";
  Stderr.append pem (String.make 96 'k');
  Stderr.append pem "\n-----END PRIVATE KEY-----";
  check string "multiline overflow is also omitted"
    "[stderr omitted: byte limit]" (Stderr.contents pem)
;;

let test_stderr_preserves_short_diagnostics_without_newline () =
  let captured = Stderr.create ~limit:64 in
  Stderr.append captured "연결 ";
  Stderr.append captured "refused";
  check string "short diagnostic intact" "연결 refused" (Stderr.contents captured);
  let second = Stderr.create ~limit:64 in
  check string "another client starts empty" "" (Stderr.contents second)
;;

module Shared_json = Runtime_official_client_json.Make (struct
    type t = string

    let protocol ~stage ~detail = stage ^ ": " ^ detail
  end)

(* The refusal names the first repeated key a reader meets and where its object
   sits, whatever it sits in. *)
let test_a_repeated_key_is_refused_with_its_place () =
  let judge text =
    Shared_json.validate_unique_object_keys ~stage:"frame" ~path:"$"
      (Yojson.Safe.from_string text)
  in
  let refused label place text =
    check (result unit string) label
      (Error (Printf.sprintf "frame: duplicate object key \"id\" at %s" place))
      (judge text)
  in
  refused "at the root" "$" {|{"id":1,"id":2}|};
  refused "inside members and lists" "$.params.items[1].call"
    {|{"id":1,"params":{"items":[{"id":1},{"call":{"id":1,"name":"x","id":2}}]}}|};
  refused "in a list of lists" "$[0][2]" {|[[1,"a",{"id":1,"id":1}]]|};
  refused "the first of two" "$.a" {|{"a":{"id":1,"id":2},"b":{"id":1,"id":2}}|};
  check (result unit string) "the same key in different objects is accepted" (Ok ())
    (judge {|{"id":1,"a":{"id":1},"b":[{"id":1},{"id":1}]}|})
;;

let window_s = 1.0

let test_a_line_that_arrived_as_the_window_passed_is_the_line () =
  Eio_mock.Backend.run
  @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 0.0;
  Eio.Switch.run
  @@ fun sw ->
  let line, arrive = Eio.Promise.create () in
  let read =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Shared_json.with_idle_timeout clock window_s (fun () -> Eio.Promise.await line))
  in
  Eio_mock.Clock.set_time clock window_s;
  Eio.Promise.resolve arrive {|{"type":"result"}|};
  match Eio.Promise.await read with
  | Ok line -> check string "the line that arrived is the result" {|{"type":"result"}|} line
  | Error (Shared_json.Idle_timeout seconds) ->
    failf "a line that arrived as the %.1fs window passed was dropped" seconds
  | Error exn -> raise exn
;;

let test_a_read_nothing_answers_is_an_idle_timeout () =
  Eio_mock.Backend.run
  @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 0.0;
  Eio.Switch.run
  @@ fun sw ->
  let never, _ = Eio.Promise.create () in
  let read =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Shared_json.with_idle_timeout clock window_s (fun () -> Eio.Promise.await never))
  in
  Eio_mock.Clock.set_time clock window_s;
  match Eio.Promise.await read with
  | Error (Shared_json.Idle_timeout seconds) -> check (float 0.0) "the window it names" window_s seconds
  | Ok () -> fail "nothing arrived, yet the read did not end as an idle timeout"
  | Error exn -> raise exn
;;

let test_unbounded_phase_survives_elapsed_time_and_finishes () =
  Eio_mock.Backend.run @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 0.0;
  Eio.Switch.run @@ fun sw ->
  let line, arrive = Eio.Promise.create () in
  let read = Eio.Fiber.fork_promise ~sw (fun () ->
    Shared_json.with_optional_idle_timeout clock None
      (fun () -> Eio.Promise.await line)) in
  Eio_mock.Clock.set_time clock (24. *. 60. *. 60.);
  Eio.Fiber.yield ();
  check bool "elapsed time does not terminate the vendor-owned phase" false
    (Eio.Promise.is_resolved read);
  Eio.Promise.resolve arrive "tool result";
  check string "the eventual result is preserved" "tool result"
    (Eio.Promise.await_exn read)
;;

let test_unbounded_phase_remains_owner_cancellable () =
  Eio_mock.Backend.run @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  let cleaned = ref false in
  let stopped = Eio.Fiber.first
      (fun () ->
        Fun.protect ~finally:(fun () -> cleaned := true) (fun () ->
          Shared_json.with_optional_idle_timeout clock None
            (fun () -> Eio.Fiber.await_cancel ())))
      (fun () -> Eio.Fiber.yield (); "owner stopped") in
  check string "owner wins" "owner stopped" stopped;
  check bool "the cancelled operation releases its resources" true !cleaned
;;

let decode_line decode line =
  Runtime_official_client_json.decode_line ~name:"test-client-line" decode line
;;

let long_line = String.make Safe_ops.json_parse_offload_min_bytes ' '

let with_pool f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests f
;;

let test_a_long_line_is_decoded_on_the_pool () =
  with_pool
  @@ fun () ->
  let reader = Domain.self () in
  let decoded_here line = decode_line (fun (_ : string) -> Domain.self () = reader) line in
  check bool "a short line stays with its reader" true (decoded_here "{}");
  check bool "a long line does not" false (decoded_here long_line);
  check bool "a malformed long line raises what the parser raised" true
    (match decode_line Yojson.Safe.from_string (long_line ^ "{") with
     | (_ : Yojson.Safe.t) -> false
     | exception Yojson.Json_error _ -> true)
;;

(* The client sent the line once: a cancelled reader still hands it on. *)
let test_a_cancel_does_not_lose_a_line_in_hand () =
  with_pool
  @@ fun () ->
  let reader = Domain.self () in
  let started = Atomic.make false and released = Atomic.make false in
  let decode line =
    Atomic.set started true;
    while Domain.self () <> reader && not (Atomic.get released) do
      Domain.cpu_relax ()
    done;
    String.length line
  in
  let handed_on = ref None in
  Eio.Fiber.first
    (fun () -> handed_on := Some (decode_line decode long_line))
    (fun () ->
      while not (Atomic.get started) do
        Eio.Fiber.yield ()
      done;
      Atomic.set released true);
  check (option int) "the line" (Some (String.length long_line)) !handed_on
;;

let () =
  Alcotest.run
    "runtime official client json"
    [ ( "stderr diagnostics"
      , [ test_case "credentials across reads and lines" `Quick
            test_stderr_masks_across_reads_and_lines
        ; test_case "overflow never exposes a prefixless credential" `Quick
            test_stderr_overflow_never_exposes_a_suffix_without_its_prefix
        ; test_case "short diagnostics need no newline" `Quick
            test_stderr_preserves_short_diagnostics_without_newline ])
    ; ( "a line's decoding"
      , [ test_case "a long line is decoded on the pool" `Quick
            test_a_long_line_is_decoded_on_the_pool
        ; test_case "a cancel does not lose a line in hand" `Quick
            test_a_cancel_does_not_lose_a_line_in_hand
        ] )
    ; ( "the idle window"
      , [ test_case
            "a line that arrived as the window passed is the line"
            `Quick
            test_a_line_that_arrived_as_the_window_passed_is_the_line
        ; test_case
            "a read nothing answers is an idle timeout"
            `Quick
            test_a_read_nothing_answers_is_an_idle_timeout
        ; test_case "an unbounded phase finishes after elapsed time" `Quick
            test_unbounded_phase_survives_elapsed_time_and_finishes
        ; test_case "an unbounded phase remains owner cancellable" `Quick
            test_unbounded_phase_remains_owner_cancellable
        ] )
    ; ( "a client's line"
      , [ test_case "a repeated key is refused with its place" `Quick
            test_a_repeated_key_is_refused_with_its_place
        ] )
    ]
;;
