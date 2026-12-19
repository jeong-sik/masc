(* The signal-triggers worker over the stdio the host uses. An operator's
   bridge posts each signal to the host's signed ingress; the worker must not
   take a signal any other way, and a direct send must fail before an effect
   without repeating what it was asked. *)

module Transport = Mcp_protocol_eio.Stdio_transport
module Client = Mcp_protocol_eio.Generic_client.Make (Transport)

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let member = Yojson.Safe.Util.member
let to_string = Yojson.Safe.Util.to_string
let context = `Assoc [ "instance_id", `String "fixture"; "incarnation", `String "fixture-1" ]

(* A source the library reads, so a refusal comes from the signal rule. *)
let source =
  `Assoc [ "source_id", `String "udp"; "incarnation", `String "1"; "cursor", `Null;
           "complete", `Bool true; "detail", `Null; "observations", `List [] ]

let with_worker f =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
      Eio.Switch.run (fun sw ->
        let request_source, request_sink = Eio_unix.pipe sw in
        let response_source, response_sink = Eio_unix.pipe sw in
        Eio.Fiber.first
          (fun () ->
            Addon_worker.run (Signal_triggers_worker.server ()) ~stdin:request_source ~stdout:response_sink;
            Alcotest.fail "the worker stopped before answering")
          (fun () ->
            let transport = Transport.create ~stdin:response_source ~stdout:request_sink () in
            let client = Client.create ~transport ~clock:(Eio.Stdenv.clock env) () in
            ignore (ok (Client.initialize client ~client_name:"host-fixture" ~client_version:"1"));
            f client))))

let call client name arguments =
  let result = ok (Client.call_tool client ~name ~arguments ()) in
  result.Mcp_protocol.Mcp_types.is_error, result.structured_content

let refused client name arguments =
  Alcotest.(check (option bool)) (name ^ " is refused") (Some true) (fst (call client name arguments))

(* The host shows each description to the operator as the port's purpose. *)
let ports () = with_worker (fun client ->
  let tools = ok (Client.list_tools client) in
  Alcotest.(check (list (pair string (option string)))) "observe, then the act port"
    [ "lane_observe", Some "Report host-owned signal-trigger coverage";
      "send", Some "Host-bound outbound signal port; direct calls fail before effect" ]
    (List.map (fun (tool : Mcp_protocol.Mcp_types.tool) -> tool.name, tool.description) tools))

let a_direct_send_fails_before_effect () = with_worker (fun client ->
  let is_error, answer = call client "send" (`Assoc [
    "context", context; "request_id", `String "same-request";
    "action", `Assoc [ "destination", `String "udp://untrusted.example:9";
                       "secret", `String "synthetic-only" ] ]) in
  Alcotest.(check (option bool)) "an answer, not an error" (Some false) is_error;
  let answer = Option.get answer in
  Alcotest.(check bool) "the host reads failed_before_effect" true
    (Lane_action_wire.status_of_json (member "status" answer)
     = Ok Lane_action_wire.Package_failed_before_effect);
  Alcotest.(check string) "it names the request" "same-request"
    (to_string (member "request_id" (member "result" answer)));
  Alcotest.(check string) "and says a cable is missing"
    "No host outbound grant: wire a Patchbay cable to a declared outbound port"
    (to_string (member "reason" (member "result" answer)));
  Alcotest.(check string) "and writes no output" {|{"rows":[],"coverage":[]}|}
    (Yojson.Safe.to_string (member "output" answer));
  let text = Yojson.Safe.to_string answer in
  Alcotest.(check bool) "the action's contents are not repeated" false
    (List.exists (fun needle ->
         let n = String.length needle and t = String.length text in
         let rec at i = i + n <= t && (String.sub text i n = needle || at (i + 1)) in at 0)
       [ "synthetic-only"; "untrusted.example" ]))

let the_host_admits_the_signals () = with_worker (fun client ->
  let is_error, output = call client "lane_observe" (`Assoc [
    "context", context; "binding", `Assoc [ "sources", `List [] ]; "sources", `List [] ]) in
  Alcotest.(check (option bool)) "an observation" (Some false) is_error;
  let output = Option.get output in
  Alcotest.(check int) "no rows" 0 (List.length (Yojson.Safe.Util.to_list (member "rows" output)));
  match Yojson.Safe.Util.to_list (member "coverage" output) with
  | [ coverage ] ->
    Alcotest.(check string) "the host is the source" "signal-triggers/host"
      (to_string (member "source_id" coverage));
    Alcotest.(check string) "for this incarnation" "fixture-1" (to_string (member "incarnation" coverage));
    Alcotest.(check bool) "no cursor" true (member "cursor" coverage = `Null);
    Alcotest.(check bool) "never complete" false (Yojson.Safe.Util.to_bool (member "complete" coverage));
    Alcotest.(check string) "and says where the signals enter"
      "UDP/OSC/TCP/Unix/Audio/Bluetooth/Thunderbolt/FS/Call signals are admitted by the authenticated MASC host ingress"
      (to_string (member "detail" coverage))
  | [] | _ :: _ :: _ -> Alcotest.fail "one coverage entry")

let a_signal_from_anywhere_else_is_refused () = with_worker (fun client ->
  refused client "lane_observe" (`Assoc [
    "context", context; "binding", `Assoc [ "sources", `List [] ]; "sources", `List [ source ] ]);
  refused client "lane_observe" (`Assoc [
    "context", context; "binding", `Assoc [ "sources", `List [ `Assoc [] ] ]; "sources", `List [] ]);
  refused client "lane_observe" (`Assoc [
    "context", context; "binding", `Assoc [ "sources", `List []; "udp", `String "0.0.0.0:9" ];
    "sources", `List [] ]);
  refused client "lane_observe" (`Assoc [ "binding", `Assoc [ "sources", `List [] ]; "sources", `List [] ]);
  refused client "send" (`Assoc [
    "context", context; "request_id", `String "r"; "action", `Assoc []; "secret", `String "s" ]);
  refused client "send" (`Assoc [ "context", `Assoc [ "instance_id", `String "fixture" ];
                                  "request_id", `String "r"; "action", `Assoc [] ]))

let () =
  Alcotest.run "signal_triggers_worker"
    [ "ports",
      [ Alcotest.test_case "observe and send, in that order" `Quick ports;
        Alcotest.test_case "a direct send fails before effect" `Quick a_direct_send_fails_before_effect;
        Alcotest.test_case "the host admits the signals" `Quick the_host_admits_the_signals;
        Alcotest.test_case "a signal from anywhere else is refused" `Quick a_signal_from_anywhere_else_is_refused ] ]
