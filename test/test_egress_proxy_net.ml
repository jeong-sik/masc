(* The proxy with a real socket under it, driving the real [serve]. The
   decision is covered without a socket in test_egress_proxy_decision; what
   this suite adds is that the bytes and the events follow the decision --
   a refused request must not open a tunnel, and every request produces
   exactly one event. *)

open Alcotest

let rules raws =
  List.map
    (fun raw ->
      match Egress_host.rule_of_string raw with
      | Ok rule -> rule
      | Error error ->
        failf "rule %S did not parse: %s" raw (Egress_host.parse_error_to_string error))
    raws
;;

(* Most of these describe a lane whose file reads fine; the stale case says
   so explicitly where it is the subject. *)
let fresh rules = { Egress_proxy_net.rules; freshness = Egress_proxy_net.Fresh }

let generation_of (event : Egress_proxy_net.event) =
  Option.map
    (fun (in_force : Egress_proxy_net.rules_in_force) -> in_force.generation)
    event.Egress_proxy_net.rules_in_force
;;

let port_of socket =
  match Eio.Net.listening_addr socket with
  | `Tcp (_, port) -> port
  | `Unix _ -> failwith "expected a TCP listener"
;;

(* One request against a proxy serving [allow], and the events it produced.
   The switch is released as soon as the answer is read, which is what stops
   the accept loop. *)
let one_request ?(proxy_auth = None) ?(headers = []) ~allow ~line () =
  let collected = ref [] in
  let status = ref "" in
  let header_block =
    match headers with
    | [] -> ""
    | hs -> String.concat "\r\n" hs ^ "\r\n"
  in
  (try
     Eio_main.run (fun env ->
       Eio.Switch.run (fun sw ->
         let net = Eio.Stdenv.net env in
         let clock = Eio.Stdenv.clock env in
         let socket =
           Eio.Net.listen net ~sw ~reuse_addr:true ~backlog:4
             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
         in
         let port = port_of socket in
         Eio.Fiber.fork ~sw (fun () ->
           try
             Egress_proxy_net.serve
               ~client_stream:Egress_proxy_net.Raw
               ~proxy_auth
               ~sw
               ~net
               ~clock
               ~keeper_name:"probe"
               ~rules:(fun () -> fresh (rules allow))
               ~on_event:(fun event -> collected := event :: !collected)
               ~socket
               ~read_timeout_s:5.0
           with _ -> ());
         let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
         Eio.Flow.copy_string (line ^ "\r\n" ^ header_block ^ "\r\n") flow;
         let reader = Eio.Buf_read.of_flow flow ~max_size:65536 in
         (status := try Eio.Buf_read.line reader with End_of_file -> "");
         raise Exit))
   with
   | Exit -> ());
  !status, List.rev !collected
;;

(* An admitted request has to actually carry bytes, and nothing pinned that
   until a rule could name a port: a stub upstream binds an ephemeral one, so
   with the port fixed at 443 there was no destination a test could both
   allow and reach. Splicing two flows is exactly the part a refusal test
   cannot check.

   The stub greets, then echoes one line, so a one-way copy is
   distinguishable from a real splice. *)
let admitted_tunnel_exchange ?(proxy_auth = None) ?(headers = []) ~request () =
  let events = ref [] in
  let greeting = "UPSTREAM-HELLO" in
  let transcript = ref [] in
  let header_block =
    match headers with
    | [] -> ""
    | hs -> String.concat "\r\n" hs ^ "\r\n"
  in
  (try
     Eio_main.run (fun env ->
       Eio.Switch.run (fun sw ->
         let net = Eio.Stdenv.net env in
         let clock = Eio.Stdenv.clock env in
         let upstream =
           Eio.Net.listen net ~sw ~reuse_addr:true ~backlog:4
             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
         in
         let upstream_port = port_of upstream in
         Eio.Fiber.fork ~sw (fun () ->
           try
             Eio.Net.accept_fork ~sw upstream ~on_error:(fun _ -> ()) (fun flow _ ->
               Eio.Flow.copy_string (greeting ^ "\n") flow;
               let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
               match Eio.Buf_read.line reader with
               | line -> Eio.Flow.copy_string ("echo:" ^ line ^ "\n") flow
               | exception End_of_file -> ())
           with _ -> ());
         let proxy =
           Eio.Net.listen net ~sw ~reuse_addr:true ~backlog:4
             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
         in
         let proxy_port = port_of proxy in
         Eio.Fiber.fork ~sw (fun () ->
           try
             Egress_proxy_net.For_testing.serve_allowing_private_ips
               ~client_stream:Egress_proxy_net.Raw
               ~proxy_auth
               ~sw
               ~net
               ~clock
               ~keeper_name:"tunnel"
               ~rules:(fun () -> fresh (rules [ Printf.sprintf "127.0.0.1:%d" upstream_port ]))
               ~on_event:(fun event -> events := event :: !events)
               ~socket:proxy
               ~read_timeout_s:5.0
           with _ -> ());
         let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, proxy_port)) in
         Eio.Flow.copy_string
           (Printf.sprintf
              "CONNECT 127.0.0.1:%d HTTP/1.1\r\n%s\r\n"
              upstream_port
              header_block)
           flow;
         let reader = Eio.Buf_read.of_flow flow ~max_size:65536 in
         let read_line () = try Some (Eio.Buf_read.line reader) with End_of_file -> None in
         (* Status line, then the blank line ending the proxy's headers, then
            the upstream's own greeting -- which only arrives if the splice
            runs. *)
         let lines = List.filter_map (fun () -> read_line ()) [ (); (); () ] in
         Eio.Flow.copy_string (request ^ "\n") flow;
         let echoed = read_line () in
         transcript := lines @ (match echoed with None -> [] | Some line -> [ line ]);
         raise Exit))
   with
   | Exit -> ());
  !transcript, List.rev !events
;;

let test_an_admitted_request_tunnels_both_ways () =
  let transcript, events = admitted_tunnel_exchange ~request:"PING" () in
  check bool "the tunnel is opened with a 200" true
    (match transcript with
     | status :: _ -> String_util.contains_substring status "200"
     | [] -> false);
  check bool "the upstream's own greeting arrives through it" true
    (List.exists (fun line -> String_util.contains_substring line "UPSTREAM-HELLO") transcript);
  check bool "and what the client sent came back, so both directions carry" true
    (List.exists (fun line -> String_util.contains_substring line "echo:PING") transcript);
  check bool "recorded as admitted, not as an upstream failure" true
    (match events with
     | [ { Egress_proxy_net.outcome = Egress_proxy_net.Admitted _; _ } ] -> true
     | _ -> false)
;;

(* The allowlist is asked per request, so an operator's edit reaches the next
   connection. Nothing here restarts: the same listener answers both, and the
   thunk returns something different the second time. *)
let test_a_changed_allowlist_applies_to_the_next_request () =
  let answers = ref [] in
  let generation = ref 0 in
  (try
     Eio_main.run (fun env ->
       Eio.Switch.run (fun sw ->
         let net = Eio.Stdenv.net env in
         let clock = Eio.Stdenv.clock env in
         let socket =
           Eio.Net.listen net ~sw ~reuse_addr:true ~backlog:4
             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
         in
         let port = port_of socket in
         Eio.Fiber.fork ~sw (fun () ->
           try
             Egress_proxy_net.serve
               ~client_stream:Egress_proxy_net.Raw
               ~proxy_auth:None
               ~sw
               ~net
               ~clock
               ~keeper_name:"reload"
               ~rules:(fun () ->
                 (* First request: example.com is allowed. Second: it is not. *)
                 incr generation;
                 fresh (if !generation = 1 then rules [ "example.com" ] else rules [ "other.test" ]))
               ~on_event:(fun _ -> ())
               ~socket
               ~read_timeout_s:5.0
           with _ -> ());
         let ask () =
           let flow =
             Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
           in
           Eio.Flow.copy_string "CONNECT example.com:443 HTTP/1.1\r\n\r\n" flow;
           let reader = Eio.Buf_read.of_flow flow ~max_size:65536 in
           let status = try Eio.Buf_read.line reader with End_of_file -> "" in
           (try Eio.Flow.shutdown flow `Send with _ -> ());
           status
         in
         let first = ask () in
         let second = ask () in
         answers := [ first; second ];
         raise Exit))
   with
   | Exit -> ());
  match !answers with
  | [ first; second ] ->
    (* The first is admitted, or fails reaching a real upstream -- either way
       it is not a 403, which is what says the allowlist admitted it. *)
    check bool "the first request is not refused" false
      (String.length first >= 12 && String.equal (String.sub first 0 12) "HTTP/1.1 403");
    check bool "the second is, with no restart in between" true
      (String.length second >= 12 && String.equal (String.sub second 0 12) "HTTP/1.1 403")
  | _ -> failf "expected two answers, got %d" (List.length !answers)
;;

let is_403 status =
  String.length status >= 12 && String.equal (String.sub status 0 12) "HTTP/1.1 403"
;;

let test_cancelled_connection_keeps_listener () =
  let events = ref [] in
  Eio_main.run (fun env ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    Eio.Time.with_timeout_exn clock 5.0 (fun () ->
      Eio.Switch.run (fun sw ->
        let socket =
          Eio.Net.listen net ~sw ~backlog:4 (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
        in
        let request () =
          let flow =
            Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port_of socket))
          in
          Eio.Flow.copy_string "CONNECT example.test:443 HTTP/1.1\r\n\r\n" flow;
          Eio.Buf_read.of_flow flow ~max_size:4096
        in
        let cancel_next = ref true in
        Eio.Fiber.first
          (fun () ->
            Eio.Switch.run (fun listener_sw ->
              Egress_proxy_net.serve ~client_stream:Egress_proxy_net.Raw ~proxy_auth:None ~sw:listener_sw ~net ~clock
                ~keeper_name:"cancelled-connection" ~socket ~read_timeout_s:5.0
                ~rules:(fun () ->
                  if !cancel_next then (
                    cancel_next := false;
                    raise (Eio.Cancel.Cancelled Exit));
                  fresh [])
                ~on_event:(fun event -> events := event :: !events)))
          (fun () ->
            check string "cancelled connection sends no response" ""
              (Eio.Buf_read.take_all (request ()));
            check bool "the next connection is answered by the same listener" true
              (is_403 (Eio.Buf_read.line (request ())))))));
  match List.rev !events with
  | [ { Egress_proxy_net.outcome = Unreadable _; rules_in_force = None; _ }
    ; { Egress_proxy_net.outcome = Refused _; rules_in_force = Some _; _ }
    ] -> ()
  | observed -> failf "expected one outcome per connection, got %d" (List.length observed)
;;

(* An Apple guest's bytes come in blocks: the length, then that many bytes, and
   a zero length for the end of the request. *)
let block text =
  let header = Bytes.create Exec_ssh_protocol.Relay.input_block_header_bytes in
  Bytes.set_uint16_be header 0 (String.length text);
  Bytes.to_string header ^ text
;;

(* An admitted tunnel whose client speaks in blocks: the client past the
   proxy's answer, its reader, and the upstream's end. *)
let with_block_tunnel use =
  Eio_main.run (fun env ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    Eio.Time.with_timeout_exn clock 20.0 (fun () ->
      Eio.Switch.run (fun sw ->
        let listen () =
          Eio.Net.listen net ~sw ~backlog:4 (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
        in
        let upstream = listen () and proxy = listen () in
        Eio.Fiber.first
          (fun () ->
            Eio.Switch.run (fun serve_sw ->
              Egress_proxy_net.For_testing.serve_allowing_private_ips
                ~client_stream:Egress_proxy_net.Blocks ~proxy_auth:None ~sw:serve_sw ~net ~clock
                ~keeper_name:"blocks" ~socket:proxy ~read_timeout_s:5.0
                ~rules:(fun () ->
                  fresh (rules [ Printf.sprintf "127.0.0.1:%d" (port_of upstream) ]))
                ~on_event:ignore))
          (fun () ->
            let client =
              Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port_of proxy))
            in
            let head = Printf.sprintf "CONNECT 127.0.0.1:%d HTTP/1.1\r\n\r\n" (port_of upstream) in
            (* The request line spans two blocks, and the first length arrives
               in two reads. *)
            let framed = block (String.sub head 0 11) ^ block (String.sub head 11 (String.length head - 11)) in
            Eio.Flow.copy_string (String.sub framed 0 1) client;
            Eio.Time.sleep clock 0.05;
            Eio.Flow.copy_string (String.sub framed 1 (String.length framed - 1)) client;
            let reader = Eio.Buf_read.of_flow client ~max_size:(1024 * 1024) in
            check bool "the tunnel is opened with a 200" true
              (String_util.contains_substring (Eio.Buf_read.line reader) "200");
            check string "the answer's head ends" "" (Eio.Buf_read.line reader);
            let server, _ = Eio.Net.accept ~sw upstream in
            use ~client ~reader ~server))))
;;

let test_a_blocks_end_reaches_upstream_and_the_reply_still_arrives () =
  with_block_tunnel (fun ~client ~reader ~server ->
    let body = String.init 200_000 (fun i -> Char.chr (i * 7 mod 256)) in
    let reply = String.init 300_000 (fun i -> Char.chr (i * 11 mod 256)) in
    let size = Exec_ssh_protocol.Relay.input_block_max_bytes in
    let rec upload offset =
      let length = min size (String.length body - offset) in
      Eio.Flow.copy_string (block (String.sub body offset length)) client;
      if length > 0 then upload (offset + length)
    in
    Eio.Fiber.both
      (fun () ->
        upload 0;
        check bool "the whole reply came after the client's end" true
          (String.equal reply (Eio.Buf_read.take_all reader)))
      (fun () ->
        let received = Eio.Buf_read.(of_flow server ~max_size:(1024 * 1024) |> take_all) in
        check bool "upstream read the bytes without the lengths, then the end" true
          (String.equal body received);
        Eio.Flow.copy_string reply server;
        Eio.Resource.close server))
;;

(* Upstream must not take what came before the cut for a whole upload. *)
let test_a_client_gone_before_its_end_resets_upstream () =
  let whole = block (String.make 100 'x') in
  List.iter
    (fun (place, sent) ->
      with_block_tunnel (fun ~client ~reader:_ ~server ->
        Eio.Flow.copy_string sent client;
        Eio.Resource.close client;
        match Eio.Buf_read.(of_flow server ~max_size:4096 |> take_all) with
        | received ->
          failf "cut %s: upstream read an end after %d bytes" place (String.length received)
        | exception Eio.Io _ -> ()))
    [ "inside a block", String.sub whole 0 12
    ; "inside a length", String.sub whole 0 1
    ; "after a block", whole
    ]
;;

(* The guest's relay stops at the end of the reply and sends no end of its own. *)
let test_a_client_gone_after_the_reply_ends_upstream_normally () =
  with_block_tunnel (fun ~client ~reader ~server ->
    Eio.Flow.copy_string (block "request") client;
    let received = Eio.Buf_read.of_flow server ~max_size:4096 in
    check string "upstream reads the request" "request" (Eio.Buf_read.take 7 received);
    Eio.Flow.copy_string "reply" server;
    Eio.Flow.shutdown server `Send;
    check string "the client has the whole reply" "reply" (Eio.Buf_read.take_all reader);
    Eio.Resource.close client;
    check string "upstream reads an end and no reset" "" (Eio.Buf_read.take_all received))
;;

let single_refusal = function
  | [ { Egress_proxy_net.outcome = Egress_proxy_net.Refused _; _ } ] -> true
  | _ -> false
;;

let test_a_refused_request_gets_403_and_no_tunnel () =
  let status, events =
    one_request ~allow:[ "example.com" ] ~line:"CONNECT evil.com:443 HTTP/1.1" ()
  in
  check bool "the status is 403" true (is_403 status);
  check int "exactly one event" 1 (List.length events);
  check bool "and it is a refusal" true (single_refusal events)
;;

let test_a_malformed_line_is_refused_without_a_tunnel () =
  let status, events =
    one_request ~allow:[ "example.com" ] ~line:"GET http://example.com/ HTTP/1.1" ()
  in
  check bool "the status is 403" true (is_403 status);
  check bool "one refusal event" true (single_refusal events)
;;

(* The bypass, end to end: the NUL never reaches a resolver, because the
   request never becomes an admitted destination. An Upstream_failed here
   would mean the name had been handed to getaddrinfo. *)
let test_a_nul_authority_never_opens_a_tunnel () =
  let status, events =
    one_request
      ~allow:[ "*.google.com" ]
      ~line:"CONNECT attacker.com\x00.google.com:443 HTTP/1.1"
      ()
  in
  check bool "the status is 403" true (is_403 status);
  check bool "recorded as a refusal, not an upstream failure" true (single_refusal events)
;;

let test_a_port_outside_the_lane_is_refused () =
  let status, events =
    one_request ~allow:[ "example.com" ] ~line:"CONNECT example.com:22 HTTP/1.1" ()
  in
  check bool "the status is 403" true (is_403 status);
  check bool "one refusal event" true (single_refusal events)
;;

let test_every_request_produces_one_event_naming_its_keeper () =
  let _status, events =
    one_request ~allow:[] ~line:"CONNECT anything.example:443 HTTP/1.1" ()
  in
  check int "one event for one request" 1 (List.length events);
  check string "and it names the keeper" "probe"
    (match events with
     | [ event ] -> event.Egress_proxy_net.keeper_name
     | _ -> "none")
;;

(* A record of "admitted" that cannot say which allowlist admitted it is not
   evidence. The rules are re-read per request, so an operator's edit between
   two connections is otherwise invisible in the log. *)
let test_an_event_names_the_rules_that_judged_it () =
  let allow = [ "github.com" ] in
  let _, events = one_request ~allow ~line:"CONNECT github.com:443 HTTP/1.1" () in
  match events with
  | [ event ] ->
    check
      (option string)
      "the generation is the one those rules hash to"
      (Some (Egress_host.generation (rules allow)))
      (generation_of event);
    (* A refusal is a decision too, and tracing one back to its rules is how
       an operator tells "I never allowed that" from "I allowed it and then
       stopped". *)
    let _, refused = one_request ~allow ~line:"CONNECT evil.com:443 HTTP/1.1" () in
    (match refused with
     | [ refusal ] ->
       check
         (option string)
         "a refusal carries it too"
         (Some (Egress_host.generation (rules allow)))
         (generation_of refusal)
     | other -> failf "expected one refusal event, got %d" (List.length other))
  | other -> failf "expected one event, got %d" (List.length other)
;;

let test_an_edited_allowlist_shows_as_a_new_generation () =
  let before =
    match snd (one_request ~allow:[ "github.com" ] ~line:"CONNECT github.com:443 HTTP/1.1" ()) with
    | [ event ] -> generation_of event
    | other -> failf "expected one event, got %d" (List.length other)
  in
  let after =
    match
      snd
        (one_request
           ~allow:[ "github.com"; "pypi.org" ]
           ~line:"CONNECT github.com:443 HTTP/1.1"
           ())
    with
    | [ event ] -> generation_of event
    | other -> failf "expected one event, got %d" (List.length other)
  in
  check bool "the same request under different rules reads differently" true
    (before <> after);
  check bool "and both actually have one" true
    (Option.is_some before && Option.is_some after)
;;

(* How long a lane takes to stop while a tunnel is still open.

   This is the defect the review found by reading: [serve] forks each
   connection onto the switch it is handed, so handing it the lane's own
   switch left the handlers alive after [Fiber.first] cancelled the accept
   loop, and the enclosing [Switch.run] then joined on them. A keeper's
   shutdown waited on somebody else's connection.

   Both shapes are measured, because "the fix works" means nothing beside no
   number. [give_serve_its_own_switch:false] is the old wiring, kept only for
   that comparison. *)
(* The fixed wiring stops in about 0.03s, measured. The ceiling is fifty
   times that, so a loaded machine does not turn this into a flake, and the
   old wiring's branch -- which never stops -- costs the suite this much
   every run. That cost is the price of the assertion having two sides. *)
let stop_latency_ceiling_s = 1.5

let stop_latency_with_a_tunnel_open ~give_serve_its_own_switch =
  let lane_finished = ref None in
  Eio_main.run (fun env ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun harness_sw ->
      (* An upstream that accepts and holds. Neither end closes, which is
         what an ordinary long-lived connection looks like. *)
      let upstream =
        Eio.Net.listen net ~sw:harness_sw ~reuse_addr:true ~backlog:4
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
      in
      let upstream_port = port_of upstream in
      Eio.Fiber.fork ~sw:harness_sw (fun () ->
        try
          Eio.Net.accept_fork ~sw:harness_sw upstream ~on_error:(fun _ -> ())
            (fun flow _ ->
               ignore
                 (Eio.Buf_read.line (Eio.Buf_read.of_flow flow ~max_size:64) : string))
        with _ -> ());
      (* Bound by the caller, as the lane does it: binding is how the caller
         learns which port the guest must be pointed at. *)
      let socket =
        Eio.Net.listen net ~sw:harness_sw ~reuse_addr:true ~backlog:4
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
      in
      let proxy_port = port_of socket in
      let stop, resolve_stop = Eio.Promise.create () in
      let started = ref 0.0 in
      ignore
        (Eio.Time.with_timeout clock stop_latency_ceiling_s (fun () ->
           Eio.Fiber.both
             (fun () ->
                (* The lane, in the shape keeper_keepalive runs it. *)
                Eio.Switch.run (fun proxy_sw ->
                  Eio.Fiber.first
                    (fun () ->
                       let run_serve serve_sw =
                         Egress_proxy_net.For_testing.serve_allowing_private_ips
                           ~client_stream:Egress_proxy_net.Raw
                           ~proxy_auth:None
                           ~sw:serve_sw
                           ~net
                           ~clock
                           ~keeper_name:"stoplatency"
                           ~rules:(fun () ->
                             fresh (rules [ Printf.sprintf "127.0.0.1:%d" upstream_port ]))
                           ~on_event:(fun _ -> ())
                           ~socket
                           ~read_timeout_s:5.0
                       in
                       if give_serve_its_own_switch
                       then Eio.Switch.run (fun serve_sw -> run_serve serve_sw)
                       else run_serve proxy_sw)
                    (fun () -> Eio.Promise.await stop));
                lane_finished := Some (Eio.Time.now clock -. !started))
             (fun () ->
                let flow =
                  Eio.Net.connect ~sw:harness_sw net
                    (`Tcp (Eio.Net.Ipaddr.V4.loopback, proxy_port))
                in
                Eio.Flow.copy_string
                  (Printf.sprintf "CONNECT 127.0.0.1:%d HTTP/1.1\r\n\r\n" upstream_port)
                  flow;
                let reader = Eio.Buf_read.of_flow flow ~max_size:65536 in
                (* Status line then the blank line. Past this the tunnel is
                   open and nothing closes it. *)
                let _status = Eio.Buf_read.line reader in
                let _blank = Eio.Buf_read.line reader in
                started := Eio.Time.now clock;
                Eio.Promise.resolve resolve_stop ());
           Ok ())
         : (unit, [ `Timeout ]) result);
      (* The harness switch holds the client and the upstream. Releasing it
         here rather than earlier is what keeps the tunnel open across the
         stop. *)
      ()));
  !lane_finished
;;

(* The lane must stop while a tunnel is open, and the old wiring must be seen
   not to. A one-sided assertion here would pass against the defect. *)
let test_a_stop_does_not_wait_on_an_open_tunnel () =
  match stop_latency_with_a_tunnel_open ~give_serve_its_own_switch:true with
  | None ->
    failf "the lane did not stop within %.1fs with a tunnel open" stop_latency_ceiling_s
  | Some seconds ->
    check bool
      (Printf.sprintf "stopped in %.3fs, under the %.1fs ceiling" seconds
         stop_latency_ceiling_s)
      true
      (seconds < stop_latency_ceiling_s);
    (* Serving on the lane's own switch is the defect. If this ever stops
       too, the two shapes are no longer different and this test has stopped
       proving anything. *)
    check
      (option (float 0.001))
      "the old wiring does not stop at all"
      None
      (stop_latency_with_a_tunnel_open ~give_serve_its_own_switch:false)
;;

(* A list of addresses only helps if a failure on one moves to the next, and
   which failures those are is not obvious: [Eio.Net.connect] wraps the
   connect but creates the socket outside that wrapping, so the case this
   list exists for -- an AAAA record leading on a machine with IPv6 off --
   arrives as a bare [Unix.Unix_error]. *)
let test_which_connect_failures_earn_the_next_address () =
  let earns = Egress_proxy_net.For_testing.address_failed_to_answer in
  check bool "a kernel that will not serve the family" true
    (earns (Unix.Unix_error (Unix.EAFNOSUPPORT, "socket", "")));
  check bool "running out of descriptors" true
    (earns (Unix.Unix_error (Unix.EMFILE, "socket", "")));
  (* A real one rather than a hand-built value: what eio actually raises for
     a refused connect is the thing this has to classify, and constructing
     something that merely looks like it would test the construction. *)
  let refused =
    let caught = ref None in
    (try
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           let net = Eio.Stdenv.net env in
           (* Bind and close, so the port is one nothing is listening on. *)
           let port =
             let socket =
               Eio.Net.listen net ~sw ~reuse_addr:true ~backlog:1
                 (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
             in
             let p = port_of socket in
             Eio.Resource.close socket;
             p
           in
           match
             Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
           with
           | _ -> ()
           | exception exn ->
             caught := Some exn;
             raise Exit))
     with
     | Exit -> ());
    !caught
  in
  (match refused with
   | None -> failf "expected a connect to a closed port to fail"
   | Some exn ->
     check bool "an ordinary refusal, as eio actually raises it" true (earns exn));
  (* A defect in this file is not an unreachable destination. Moving on from
     it would bury the report under "no address answered". *)
  check bool "a malformed address" false (earns (Invalid_argument "addr"));
  check bool "the lane going away" false
    (earns (Eio.Cancel.Cancelled (Failure "stop")))
;;

(* A read that fails serves the rules that last parsed. Those rules are real,
   so they hash to an ordinary generation -- and a record that says only that
   answers "when did this reach change" with the file's last good state
   rather than with the fact that the file cannot be read at all. *)
let test_a_stale_ruleset_says_so_in_the_record () =
  let allow = [ "github.com" ] in
  let stale =
    { Egress_proxy_net.rules = rules allow
    ; freshness = Egress_proxy_net.Serving_last_good
    }
  in
  let generation = Egress_host.generation (rules allow) in
  check string "a fresh set renders as its generation"
    generation
    (Egress_proxy_net.rules_in_force_to_string
       { Egress_proxy_net.generation; freshness = Egress_proxy_net.Fresh });
  check string "a stale one carries the mark, and keeps the generation greppable"
    (generation ^ "-stale")
    (Egress_proxy_net.rules_in_force_to_string
       { Egress_proxy_net.generation; freshness = Egress_proxy_net.Serving_last_good });
  (* And the two are different strings, so a log cannot read one as the
     other. *)
  check bool "the two do not render alike" true
    (not
       (String.equal
          (Egress_proxy_net.rules_in_force_to_string
             { Egress_proxy_net.generation; freshness = Egress_proxy_net.Fresh })
          (Egress_proxy_net.rules_in_force_to_string
             { Egress_proxy_net.generation
             ; freshness = Egress_proxy_net.Serving_last_good
             })));
  ignore stale
;;

let test_production_serve_refuses_loopback_upstream () =
  let upstream_accepted = ref false in
  let events = ref [] in
  let status = ref "" in
  (try
     Eio_main.run (fun env ->
       Eio.Switch.run (fun sw ->
         let net = Eio.Stdenv.net env in
         let clock = Eio.Stdenv.clock env in
         let upstream =
           Eio.Net.listen net ~sw ~reuse_addr:true ~backlog:4
             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
         in
         let upstream_port = port_of upstream in
         Eio.Fiber.fork ~sw (fun () ->
           try
             Eio.Net.accept_fork ~sw upstream ~on_error:(fun _ -> ()) (fun _ _ ->
               upstream_accepted := true)
           with _ -> ());
         let proxy =
           Eio.Net.listen net ~sw ~reuse_addr:true ~backlog:4
             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
         in
         let proxy_port = port_of proxy in
         Eio.Fiber.fork ~sw (fun () ->
           try
             Egress_proxy_net.serve
               ~client_stream:Egress_proxy_net.Raw
               ~proxy_auth:None
               ~sw
               ~net
               ~clock
               ~keeper_name:"ssrf-guard"
               ~rules:(fun () ->
                 fresh (rules [ Printf.sprintf "127.0.0.1:%d" upstream_port ]))
               ~on_event:(fun event -> events := event :: !events)
               ~socket:proxy
               ~read_timeout_s:5.0
           with _ -> ());
         let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, proxy_port)) in
         Eio.Flow.copy_string
           (Printf.sprintf "CONNECT 127.0.0.1:%d HTTP/1.1\r\n\r\n" upstream_port)
           flow;
         let reader = Eio.Buf_read.of_flow flow ~max_size:65536 in
         (status := try Eio.Buf_read.line reader with End_of_file -> "");
         raise Exit))
   with
   | Exit -> ());
  check bool "production serve refuses loopback with 403" true (is_403 !status);
  check bool "loopback upstream never receives a connection" false !upstream_accepted;
  check bool "recorded as a refusal" true (single_refusal (List.rev !events))
;;

(* Not knowing the addresses of this computer is not the same as the
   destination having a forbidden one. *)
let test_an_address_that_cannot_be_judged_is_not_called_private () =
  let answer own =
    let refusal = Public_address.refusal_given ~own:(fun () -> own) in
    Egress_proxy_net.address_refusal ~refusal ~host:"site.example"
      (`Tcp (Eio.Net.Ipaddr.of_raw "\008\008\008\008", 443))
    |> Option.map (fun refusal ->
      Egress_proxy_decision.(response_of_decision (Refused refusal)))
  in
  check (option string) "a public address is admitted" None (answer (Ok []));
  match answer (Error ()) with
  | None -> fail "an address nobody could judge was admitted"
  | Some answer ->
    let says = String_util.contains_substring answer in
    check bool "the proxy is at fault" true
      (String.starts_with ~prefix:"HTTP/1.1 503 " answer);
    check bool "it says what it could not do" true
      (says "cannot tell whether site.example is at a public address");
    check bool "it does not call the address non-public" false (says "non-public")
;;

let test_special_purpose_addresses_refused_and_public_admitted () =
  let check_refused ip =
    check bool (ip ^ " is refused") true
      (Option.is_some (Egress_proxy_net.For_testing.ip_refusal_of_string ip))
  in
  let check_admitted ip =
    check (option string) (ip ^ " is admitted") None
      (Egress_proxy_net.For_testing.ip_refusal_of_string ip)
  in
  List.iter
    check_refused
    [ "127.0.0.1"
    ; "127.255.255.254"
    ; "0.0.0.0"
    ; "169.254.169.254"
    ; "10.0.0.1"
    ; "172.16.0.1"
    ; "172.31.255.254"
    ; "192.168.1.1"
    ; "100.64.0.1"
    ; "100.127.255.254"
    ; "224.0.0.1"
    ; "255.255.255.255"
    ; "::1"
    ; "::"
    ; "fe80::1"
    ; "fc00::1"
    ; "fd12:3456:789a::1"
    ; "ff02::1"
    ; "::ffff:127.0.0.1"
    ; "::ffff:169.254.169.254"
    ; "::ffff:10.0.0.1"
    ; "64:ff9b::7f00:1"
    ];
  List.iter
    check_admitted
    [ "140.82.121.6"
    ; "1.1.1.1"
    ; "2606:4700:4700::1111"
    ; "64:ff9b::8c52:7906"
    ]
;;

let test_proxy_auth_blocks_unauthenticated_and_admits_matching_token () =
  let is_407 status =
    String.length status >= 12 && String.equal (String.sub status 0 12) "HTTP/1.1 407"
  in
  let missing_status, missing_events =
    one_request
      ~proxy_auth:(Some "secret-token")
      ~allow:[ "example.com" ]
      ~line:"CONNECT example.com:443 HTTP/1.1"
      ()
  in
  check bool "missing Proxy-Authorization gets 407" true (is_407 missing_status);
  check bool "missing Proxy-Authorization records refusal" true
    (single_refusal missing_events);
  let wrong_status, wrong_events =
    one_request
      ~proxy_auth:(Some "secret-token")
      ~headers:[ "Proxy-Authorization: Basic bWFzYzp3cm9uZw==" ]
      ~allow:[ "example.com" ]
      ~line:"CONNECT example.com:443 HTTP/1.1"
      ()
  in
  check bool "wrong Proxy-Authorization gets 407" true (is_407 wrong_status);
  check bool "wrong Proxy-Authorization records refusal" true
    (single_refusal wrong_events);
  (* "masc:secret-token" -> "bWFzYzpzZWNyZXQtdG9rZW4=" *)
  let transcript, admitted_events =
    admitted_tunnel_exchange
      ~proxy_auth:(Some "secret-token")
      ~headers:[ "Proxy-Authorization: Basic bWFzYzpzZWNyZXQtdG9rZW4=" ]
      ~request:"AUTH-PING"
      ()
  in
  check bool "matching Proxy-Authorization opens tunnel with 200" true
    (match transcript with
     | status :: _ -> String_util.contains_substring status "200"
     | [] -> false);
  check bool "authenticated tunnel carries bytes both ways" true
    (List.exists (fun line -> String_util.contains_substring line "echo:AUTH-PING") transcript);
  check bool "authenticated tunnel records Admitted" true
    (match admitted_events with
     | [ { Egress_proxy_net.outcome = Egress_proxy_net.Admitted _; _ } ] -> true
     | _ -> false)
;;

let test_excessive_header_lines_are_rejected_as_unreadable () =
  let many_headers = List.init 140 (fun i -> Printf.sprintf "X-Pad-%d: a" i) in
  let _status, events =
    one_request
      ~allow:[ "example.com" ]
      ~headers:many_headers
      ~line:"CONNECT example.com:443 HTTP/1.1"
      ()
  in
  check bool "excessive headers fail closed as Unreadable" true
    (match events with
     | [ { Egress_proxy_net.outcome = Egress_proxy_net.Unreadable _; _ } ] -> true
     | _ -> false)
;;

let () =
  run "egress_proxy_net"
    [ ( "refusals"
      , [ test_case "excessive header lines are rejected as unreadable" `Quick
            test_excessive_header_lines_are_rejected_as_unreadable
        ; test_case "a refused request gets 403 and no tunnel" `Quick
            test_a_refused_request_gets_403_and_no_tunnel
        ; test_case "a malformed line is refused without a tunnel" `Quick
            test_a_malformed_line_is_refused_without_a_tunnel
        ; test_case "a NUL authority never opens a tunnel" `Quick
            test_a_nul_authority_never_opens_a_tunnel
        ; test_case "a port outside the lane is refused" `Quick
            test_a_port_outside_the_lane_is_refused
        ; test_case "production serve refuses loopback upstream" `Quick
            test_production_serve_refuses_loopback_upstream
        ; test_case "special-purpose addresses refused and public admitted" `Quick
            test_special_purpose_addresses_refused_and_public_admitted
        ; test_case "an address that cannot be judged is not called private" `Quick
            test_an_address_that_cannot_be_judged_is_not_called_private
        ; test_case "proxy auth blocks unauthenticated and admits matching token" `Quick
            test_proxy_auth_blocks_unauthenticated_and_admits_matching_token
        ] )
    ; ( "reload"
      , [ test_case "a changed allowlist applies to the next request" `Quick
            test_a_changed_allowlist_applies_to_the_next_request
        ; test_case "a cancelled connection keeps the listener" `Quick
            test_cancelled_connection_keeps_listener
        ] )
    ; ( "tunnel"
      , [ test_case "an admitted request tunnels both ways" `Quick
            test_an_admitted_request_tunnels_both_ways
        ; test_case "a block client's end reaches upstream and the reply still arrives" `Quick
            test_a_blocks_end_reaches_upstream_and_the_reply_still_arrives
        ; test_case "a client gone before its end resets upstream" `Quick
            test_a_client_gone_before_its_end_resets_upstream
        ; test_case "a client gone after the reply ends upstream normally" `Quick
            test_a_client_gone_after_the_reply_ends_upstream_normally
        ] )
    ; ( "evidence"
      , [ test_case "every request produces one event naming its keeper" `Quick
            test_every_request_produces_one_event_naming_its_keeper
        ; test_case "an event names the rules that judged it" `Quick
            test_an_event_names_the_rules_that_judged_it
        ; test_case "an edited allowlist shows as a new generation" `Quick
            test_an_edited_allowlist_shows_as_a_new_generation
        ; test_case "a stop does not wait on an open tunnel" `Quick
            test_a_stop_does_not_wait_on_an_open_tunnel
        ; test_case "which connect failures earn the next address" `Quick
            test_which_connect_failures_earn_the_next_address
        ; test_case "a stale ruleset says so in the record" `Quick
            test_a_stale_ruleset_says_so_in_the_record
        ] )
    ]
