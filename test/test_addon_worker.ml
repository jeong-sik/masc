(* A worker that moves from addons/protocol.py to masc.addon_worker keeps
   the ids of the rows it already wrote. The digests below are what
   protocol.py's stable_id gives for the same parts. *)

let python_ids =
  [ [ "project"; "shared-1"; "task-1" ],
    "734e38ad935b4f54c64542968544c5ecf4eb9f90f34fcb7cf004859384839946";
    [ "a\"b\\c"; "line\nbreak\t\001\127" ],
    "897e392328380bd4f05e107c96c4c03af9fb687b23946ea9a7ca1be2c73e41fc";
    [ "한국어"; "🎛️ rack" ],
    "81cae5236f430e9fd760516993525aa9b27cda6dbbf4c716ec38d45e1b0c3b4a";
    [], "4f53cda18c2baa0c0354bb5f9a3ecbe5ed12ab4d8e11ba873c2f11161202b945" ]

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason

let stable_ids () =
  List.iter (fun (parts, expected) ->
    Alcotest.(check string) (String.concat "|" parts) expected (ok (Addon_worker.stable_id parts)))
    python_ids;
  Alcotest.(check bool) "invalid UTF-8 is refused" true
    (Result.is_error (Addon_worker.stable_id [ "\xff" ]))

let source =
  `Assoc [ "source_id", `String "project"; "incarnation", `String "shared-1";
           "cursor", `String "snapshot-1"; "complete", `Bool true; "detail", `Null;
           "observations", `List [ `Assoc [ "id", `String "task-1"; "observed_at", `Int 100;
             "actor", `Null; "evidence", `List [ `Assoc [ "uri", `String "lane://x"; "sha256", `Null ] ] ] ] ]

let row_keeps_the_python_shape () =
  let sources = ok (Addon_worker.sources_of_json (`List [ source ])) in
  let source = List.hd sources in
  let row = ok (Addon_worker.row source (List.hd source.observations) ~lane:"probe" ~subject:"s"
    ~title:"t" ~fields:[ "answer", `String "a" ]) in
  let member key = Yojson.Safe.Util.member key row in
  Alcotest.(check string) "id" "734e38ad935b4f54c64542968544c5ecf4eb9f90f34fcb7cf004859384839946"
    (Yojson.Safe.Util.to_string (member "id"));
  Alcotest.(check string) "fields"
    {|{"source_id":"project","incarnation":"shared-1","source_event_id":"task-1","answer":"a"}|}
    (Yojson.Safe.to_string (member "fields"));
  Alcotest.(check string) "coverage"
    {|{"source_id":"project","incarnation":"shared-1","cursor":"snapshot-1","complete":true,"detail":null}|}
    (Yojson.Safe.to_string (Addon_worker.coverage source));
  Alcotest.(check bool) "a field may not replace the source" true
    (Result.is_error (Addon_worker.row source (List.hd source.observations) ~lane:"probe"
       ~subject:"s" ~title:"t" ~fields:[ "source_id", `String "other" ]));
  Alcotest.(check bool) "nor appear twice" true
    (Result.is_error (Addon_worker.row source (List.hd source.observations) ~lane:"probe"
       ~subject:"s" ~title:"t" ~fields:[ "answer", `String "a"; "answer", `String "b" ]))

let refused_sources () =
  List.iter (fun (name, value, reason) ->
    Alcotest.(check (result reject string)) name (Error reason)
      (Addon_worker.sources_of_json value |> Result.map ignore))
    [ "not an array", `Null, "sources must be an array";
      "no observations", `List [ `Assoc [] ], "source.observations must be an array";
      "empty source id",
      `List [ `Assoc [ "observations", `List []; "source_id", `String "" ] ],
      "source_id must be a nonempty string" ]

module Transport = Mcp_protocol_eio.Stdio_transport
module Client = Mcp_protocol_eio.Generic_client.Make (Transport)
module Sampling = Mcp_protocol.Sampling

(* The worker asks the host model in the middle of a lane_observe call, over
   the same stdio. The host's references come back as the row's evidence. *)
(* The probe manifest's max_reply_bytes. *)
let max_reply_bytes = 4_194_304

let probe_call source =
  let asked = ref [] in
  let answer params =
    asked := params :: !asked;
    Ok { Sampling.role = Assistant; content = Text { type_ = "text"; text = "panel answer" };
         model = "fixture-model"; stop_reason = Some "endTurn";
         _meta = Some (`Assoc [ "masc.lane_sampling", `Assoc [ "request", `String "lane://request" ] ]) } in
  let output =
    Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
        Eio.Switch.run (fun sw ->
          let request_source, request_sink = Eio_unix.pipe sw in
          let response_source, response_sink = Eio_unix.pipe sw in
          Eio.Fiber.first
            (fun () ->
              Addon_worker.run (Addon_sampling_probe.server ())
                ~stdin:request_source ~stdout:response_sink;
              Alcotest.fail "the worker stopped before answering")
            (fun () ->
              let transport =
                (* The worker's model request carries the observation text. *)
                Transport.create ~stdin:response_source ~stdout:request_sink ~max_size:max_int () in
              let client = Client.create ~transport ~clock:(Eio.Stdenv.clock env) ()
                           |> Client.on_sampling answer in
              ignore (ok (Client.initialize client ~client_name:"host-fixture" ~client_version:"1"));
              let result = ok (Client.call_tool client ~name:"lane_observe" ~arguments:(`Assoc [
                "binding", `Assoc [ "prompt", `String "Compare"; "instructions", `String "Qualify";
                                    "max_tokens", `Int 37; "temperature", `Float 0.25 ];
                "sources", `List [ source ] ]) ()) in
              Alcotest.(check (option bool)) "not an error" (Some false) result.is_error;
              Option.get result.structured_content)))) in
  output, !asked

let one_model_call_inside_a_tool_call () =
  let output, asked = probe_call source in
  (match asked with
   | [ params ] ->
     Alcotest.(check int) "max tokens" 37 params.max_tokens;
     Alcotest.(check (option (float 0.))) "temperature" (Some 0.25) params.temperature
   | [] | _ :: _ :: _ -> Alcotest.fail "the worker must ask the host model exactly once");
  let row = Yojson.Safe.Util.(member "rows" output |> to_list |> List.hd |> member "fields") in
  Alcotest.(check string) "answer, model and host evidence"
    {|{"source_id":"project","incarnation":"shared-1","source_event_id":"task-1","text":"panel answer","model":"fixture-model","model_evidence":{"request":"lane://request"}}|}
    (Yojson.Safe.to_string row)

(* The stdio transport reads 1 MiB lines unless told otherwise. The host
   sends sources up to max_reply_bytes with the binding and envelope on top,
   so the worker reads a line past both. *)
let a_long_host_line_is_read () =
  let long_text = String.make (max_reply_bytes + 1024) 'x' in
  let long_source = match source with
    | `Assoc fields ->
      `Assoc (("observations", `List [ `Assoc [ "id", `String "task-1"; "observed_at", `Int 100;
                                                "actor", `Null; "evidence", `List [];
                                                "text", `String long_text ] ])
              :: List.remove_assoc "observations" fields)
    | _ -> Alcotest.fail "the fixture source is an object" in
  let output, asked = probe_call long_source in
  Alcotest.(check int) "the model was asked once" 1 (List.length asked);
  Alcotest.(check int) "one row" 1 Yojson.Safe.Util.(member "rows" output |> to_list |> List.length)

let () =
  Alcotest.run "addon_worker"
    [ "protocol", [ Alcotest.test_case "stable ids match protocol.py" `Quick stable_ids;
                    Alcotest.test_case "rows keep protocol.py's shape" `Quick row_keeps_the_python_shape;
                    Alcotest.test_case "malformed sources are refused" `Quick refused_sources ];
      "server", [ Alcotest.test_case "one model call inside a tool call" `Quick
                    one_model_call_inside_a_tool_call;
                  Alcotest.test_case "a host line past max_reply_bytes is read" `Quick
                    a_long_host_line_is_read ] ]
