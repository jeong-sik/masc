(* Layer 3 of RFC the-registry-knows-who-reads-each-field (§3.4, "정상 종료"):
   the usage fiber over the real HTTP client. As in the server, the
   connection pool belongs to the switch the fiber runs on, and stopping the
   server fails that switch. The loopback Hive outlives it. *)

module F = Graphql_hive_usage_fiber
module R = Graphql_hive_usage_reporter
module Report = Graphql_hive_usage_report
module P = Graphql_hive_publisher

exception Server_stopped

let post_timeout_seconds = 5.0
let interval_seconds = 60.0
let ints = Alcotest.(list int)

(* A record's timestamp is its id. *)
let record =
  let document = Result.get_ok (Graphql_parser.parse "query Q { ping }") in
  let entry =
    Option.get
      (Report.entry ~request_operation_name:None ~document ~coordinates:[ "Query.ping" ])
  in
  fun id -> Report.record entry ~timestamp_ms:id ~duration_ns:1000 ~errors_total:0 ~client:None ~document_id:None
;;

let ids_of_body body =
  Yojson.Safe.Util.(
    Yojson.Safe.from_string body
    |> member "operations"
    |> convert_each (fun operation -> to_int (member "timestamp" operation)))
;;

(* A Hive on loopback: it notes the ids of each report, waits for [answer],
   and takes every record. *)
type hive =
  { url : string
  ; mutable received : int list list  (** oldest first *)
  ; mutable answer : unit Eio.Promise.t
  ; heard : Eio.Condition.t
  }

let answers_at_once = Eio.Promise.create_resolved ()

let start_hive ~sw ~net =
  let socket =
    Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "the loopback Hive has no TCP address"
  in
  let hive =
    { url = Printf.sprintf "http://127.0.0.1:%d/usage/target" port
    ; received = []
    ; answer = answers_at_once
    ; heard = Eio.Condition.create ()
    }
  in
  let callback _connection _request body =
    let ids = ids_of_body Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    hive.received <- hive.received @ [ ids ];
    Eio.Condition.broadcast hive.heard;
    Eio.Promise.await hive.answer;
    Cohttp_eio.Server.respond_string ~status:`OK
      ~body:
        (Printf.sprintf {|{"id":"r","operations":{"accepted":%d,"rejected":0}}|} (List.length ids))
      ()
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    (* A server that stops mid-report drops its connection; the tests read
       what Hive received, not how the connection ended. *)
    Cohttp_eio.Server.run socket (Cohttp_eio.Server.make ~callback ()) ~on_error:ignore);
  hive
;;

let await_reports hive count =
  Eio.Condition.loop_no_mutex hive.heard (fun () ->
    if List.length hive.received >= count then Some () else None)
;;

type server =
  { reporter : (Report.record, int) R.t
  ; fiber : F.t
  ; ticks : Eio_mock.Clock.t  (** the fiber's interval; the client's clock is the real one *)
  ; add : int list -> unit
  ; post_ids : int list -> unit  (** a request of its own, from the calling fiber *)
  }

let name_of_end = function
  | F.Shut_down -> "shut down"
  | F.Died { Graphql_hive_fiber.at = _; error } -> "died of " ^ error
;;

(* Runs [use] on a server's switch and then stops the server. Gives how the
   fiber ended and how many records it said were not sent. *)
let with_server ?(prepare = Option.some) use =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun outer ->
  let hive = start_hive ~sw:outer ~net:(Eio.Stdenv.net env) in
  let clock = Eio.Stdenv.clock env in
  let ends = ref [] in
  let process = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () -> Eio_context.restore_state process) (fun () ->
    match
      Eio.Switch.run (fun sw ->
        Eio_context.set_env env;
        Eio_context.set_net (Eio.Stdenv.net env);
        Eio_context.set_clock clock;
        Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
        Eio_context.set_switch sw;
        let post ~headers ~body =
          Masc_http_client.request ~clock ~timeout_sec:post_timeout_seconds ~method_:`POST
            ~url:hive.url ~headers ~body ()
        in
        let reporter =
          R.create ~capacity:100 ~max_bytes:1_000_000 ~prepare ~yield:Eio.Fiber.yield
            ~read_token:(fun () -> P.Token { value = "secret"; stamp = 1 })
            ~same_stamp:Int.equal
            ~post
            ~request_id:(fun () -> "req")
            ~now:(fun () -> Eio.Time.now clock)
          |> Result.get_ok
        in
        let ticks = Eio_mock.Clock.make () in
        let fiber =
          F.start ~sw ~clock:ticks ~interval_seconds ~on_mode:ignore
            ~on_end:(fun ended ~not_sent -> ends := (name_of_end ended, not_sent) :: !ends)
            reporter
        in
        let add = List.iter (fun id -> R.add reporter ~bytes:1 (record id)) in
        let post_ids ids =
          match post ~headers:[] ~body:(Report.body (List.map record ids)) with
          | Ok _ -> ()
          | Error failure -> Alcotest.fail (Masc_http_client.failure_to_string failure)
        in
        use hive { reporter; fiber; ticks; add; post_ids };
        raise Server_stopped)
    with
    | () -> ()
    | exception Server_stopped -> ());
  hive.received, !ends
;;

let ended = Alcotest.(list (pair string int))

(* The reported fault: a server that has not sent yet opens its first
   connection for the last report. *)
let test_last_report_opens_a_connection () =
  let received, ends =
    with_server (fun _hive server ->
      server.add [ 1; 2; 3 ];
      F.send_last server.fiber)
  in
  Alcotest.(check (list ints)) "Hive has the last batch" [ [ 1; 2; 3 ] ] received;
  Alcotest.check ended "nothing left" [ "shut down", 0 ] ends
;;

(* And one that has sent keeps an idle connection of the same pool. *)
let test_last_report_after_an_interval () =
  let received, ends =
    with_server (fun hive server ->
      server.add [ 1 ];
      Eio_mock.Clock.advance server.ticks;
      await_reports hive 1;
      server.add [ 2 ];
      F.send_last server.fiber)
  in
  Alcotest.(check (list ints)) "the interval's batch, then the last" [ [ 1 ]; [ 2 ] ] received;
  Alcotest.check ended "nothing left" [ "shut down", 0 ] ends
;;

(* A Keeper turn makes the process's first request and is cancelled, but does
   not end before the shutdown. Its connections are not the ones the last
   report uses. *)
let test_last_report_outlives_a_cancelled_turn () =
  let received, ends =
    with_server (fun hive server ->
      let turn_cancelled, cancelled = Eio.Promise.create () in
      let end_turn, let_turn_end = Eio.Promise.create () in
      Eio.Fiber.both
        (fun () ->
          match
            Eio.Switch.run (fun turn ->
              Eio_context.with_turn_switch turn (fun () ->
                server.post_ids [ 1 ];
                Eio.Switch.fail turn Exit;
                Eio.Cancel.protect (fun () ->
                  Eio.Promise.resolve cancelled ();
                  Eio.Promise.await end_turn)))
          with
          | () -> Alcotest.fail "the turn was cancelled"
          | exception Exit -> ())
        (fun () ->
          Eio.Promise.await turn_cancelled;
          server.add [ 2 ];
          Fun.protect
            ~finally:(fun () -> Eio.Promise.resolve let_turn_end ())
            (fun () -> F.send_last server.fiber));
      await_reports hive 2)
  in
  Alcotest.(check (list ints)) "the turn's request, then the last report" [ [ 1 ]; [ 2 ] ] received;
  Alcotest.check ended "nothing left" [ "shut down", 0 ] ends
;;

let test_records_after_the_last_report () =
  let received, ends =
    with_server (fun _hive server ->
      server.add [ 1 ];
      F.send_last server.fiber;
      server.add [ 2; 3 ];
      F.send_last server.fiber)
  in
  Alcotest.(check (list ints)) "one last report" [ [ 1 ] ] received;
  Alcotest.check ended "the later records are counted" [ "shut down", 2 ] ends
;;

(* The last send does not start while an interval's batch is out: the two
   would share the batch being sent, and one of them would be lost. *)
let test_a_report_in_progress_finishes_first () =
  let received, ends =
    with_server (fun hive server ->
      let answer, resolve = Eio.Promise.create () in
      hive.answer <- answer;
      server.add [ 1; 2 ];
      Eio_mock.Clock.advance server.ticks;
      await_reports hive 1;
      server.add [ 3 ];
      Eio.Fiber.both
        (fun () -> F.send_last server.fiber)
        (fun () ->
          Alcotest.(check int) "the batch out and the new record are held" 3
            (R.buffered server.reporter);
          Eio.Promise.resolve resolve ()))
  in
  Alcotest.(check (list ints)) "each record once, in order" [ [ 1; 2 ]; [ 3 ] ] received;
  Alcotest.check ended "nothing left" [ "shut down", 0 ] ends
;;

(* Hive does not answer. The cleanup phase stops waiting, the switch ends the
   send, and its records count as not sent. *)
let test_no_answer_does_not_hold_the_shutdown () =
  let received, ends =
    with_server (fun hive server ->
      hive.answer <- fst (Eio.Promise.create ());
      server.add [ 1; 2; 3 ];
      (* The report arriving stands for the cleanup phase's timeout. *)
      Eio.Fiber.first
        (fun () ->
          F.send_last server.fiber;
          Alcotest.fail "there was no answer to wait for")
        (fun () -> await_reports hive 1))
  in
  Alcotest.(check (list ints)) "Hive got the report" [ [ 1; 2; 3 ] ] received;
  Alcotest.check ended "no answer: counted as not sent" [ "shut down", 3 ] ends
;;

(* A bug in the preparation ends the fiber while the server runs. The end is
   heard once, and the shutdown does not wait for a send that cannot come. *)
let test_a_raised_fiber_does_not_hold_the_shutdown () =
  let received, ends =
    with_server
      ~prepare:(fun _ -> failwith "bug")
      (fun _hive server ->
        server.add [ 1 ];
        Eio_mock.Clock.advance server.ticks;
        F.send_last server.fiber)
  in
  Alcotest.(check (list ints)) "nothing sent" [] received;
  Alcotest.check ended "died, with its record" [ {|died of Failure("bug")|}, 1 ] ends
;;

let () =
  Alcotest.run "graphql_hive_usage_fiber"
    [ ( "the last report"
      , [ Alcotest.test_case "opens a connection before the switch ends" `Quick
            test_last_report_opens_a_connection
        ; Alcotest.test_case "goes out after an interval's report" `Quick
            test_last_report_after_an_interval
        ; Alcotest.test_case "goes out while a cancelled turn is still ending" `Quick
            test_last_report_outlives_a_cancelled_turn
        ; Alcotest.test_case "is one; later records count as not sent" `Quick
            test_records_after_the_last_report
        ; Alcotest.test_case "waits for the report in progress" `Quick
            test_a_report_in_progress_finishes_first
        ; Alcotest.test_case "without an answer does not hold the shutdown" `Quick
            test_no_answer_does_not_hold_the_shutdown
        ; Alcotest.test_case "does not come from a fiber that raised" `Quick
            test_a_raised_fiber_does_not_hold_the_shutdown
        ] )
    ]
;;
