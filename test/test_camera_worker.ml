(* The camera worker exchanges connection state, never browser media. A
   request asks the operator on this computer; only the local page starts
   the camera, and only the page's own origin can read or change the state. *)

module Preview = Camera_worker.Preview
module Controls = Camera_worker.Controls
module Changes = Camera_worker.Changes
module Transport = Mcp_protocol_eio.Stdio_transport
module Client = Mcp_protocol_eio.Generic_client.Make (Transport)

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let member = Yojson.Safe.Util.member
let contains text needle =
  let n = String.length needle and t = String.length text in
  let rec at i = i + n <= t && (String.equal (String.sub text i n) needle || at (i + 1)) in
  at 0

(* A preview on a clock the test moves. Tokens count up, so two previews
   never share an epoch. *)
let tokens = ref 0
let token bytes = incr tokens; Printf.sprintf "%0*d" (2 * bytes) !tokens

let preview () =
  let now = ref 901. in
  Preview.create ~port:9999 ~monotonic_ms:(fun () -> int_of_float (!now *. 1000.)) ~wall:(fun () -> !now) ~token
    ~on_change:ignore, now

let state camera = Preview.state_name (Preview.snapshot camera).state
let check_state camera expected = Alcotest.(check string) "state" expected (state camera)
let asked = function Preview.Asked s -> Preview.state_name s | Preview.Stale_row -> "stale row"
let check_asked expected answer = Alcotest.(check string) "asked" expected (asked answer)

let start camera (consent : Preview.snapshot) =
  Preview.event camera (Start { epoch = consent.epoch; revision = consent.revision })

let lease = function
  | Ok answer -> Yojson.Safe.Util.to_string (member "lease" answer)
  | Error (Preview.Conflict _) -> Alcotest.fail "the page's start was refused"

let report camera lease report = Preview.event camera (Report { lease; report })
let reported = function
  | Ok answer -> Yojson.Safe.Util.to_string (member "state" answer)
  | Error (Preview.Conflict _) -> "conflict"
let conflict = function Ok _ -> false | Error (Preview.Conflict _) -> true

let a_request_expires_without_a_permission_or_device () =
  let camera, now = preview () in
  check_asked "requested" (Preview.ask camera Request_preview ~revision:None);
  let consent = Preview.snapshot camera in
  now := !now +. 119.;
  check_asked "requested" (Preview.ask camera Request_preview ~revision:None);
  Alcotest.(check int) "a second request does not extend the first" consent.revision
    (Preview.snapshot camera).revision;
  now := !now +. 1.;
  check_state camera "expired";
  Alcotest.(check bool) "a late click is refused" true (conflict (start camera consent))

let cancel_decline_and_a_new_worker_invalidate_a_stale_click () =
  List.iter (fun cause ->
    let camera, _ = preview () in
    ignore (Preview.ask camera Request_preview ~revision:None);
    let consent = Preview.snapshot camera in
    let camera = match cause with
      | `Restart ->
        let fresh, _ = preview () in
        ignore (Preview.ask fresh Request_preview ~revision:None);
        Alcotest.(check int) "the same revision" consent.revision (Preview.snapshot fresh).revision;
        fresh
      | `Disconnect -> check_asked "cancelled" (Preview.ask camera Disconnect ~revision:None); camera
      | `Decline ->
        Alcotest.(check string) "declined" "declined"
          (reported (Preview.event camera (Decline { epoch = consent.epoch; revision = consent.revision })));
        camera in
    Alcotest.(check bool) "the old click is refused" true (conflict (start camera consent)))
    [ `Disconnect; `Decline; `Restart ]

let only_one_preview_can_claim_the_same_request () =
  let camera, now = preview () in
  let consent = Preview.snapshot camera in
  let leases = List.filter_map (fun _ ->
      match start camera consent with Ok _ as answer -> Some (lease answer) | Error _ -> None)
      (List.init 16 Fun.id) in
  let owner = match leases with [ owner ] -> owner | _ -> Alcotest.fail "exactly one lease" in
  check_state camera "opening";
  Alcotest.(check bool) "the state never shows the lease" false
    (contains (Yojson.Safe.to_string (Preview.snapshot_json (Preview.snapshot camera))) owner);
  Alcotest.(check string) "live" "live" (reported (report camera owner Playing));
  let rows = Yojson.Safe.to_string (`List (Preview.rows camera)) in
  Alcotest.(check bool) "the row never shows the lease" false (contains rows owner);
  check_asked "live" (Preview.ask camera Request_preview ~revision:None);
  for _ = 1 to 4 do
    now := !now +. 10.;
    ignore (report camera owner Keep);
    Alcotest.(check string) "a heartbeat changes no row" rows
      (Yojson.Safe.to_string (`List (Preview.rows camera)))
  done

let disconnection_waits_for_the_tab_and_never_confirms_a_late_grant () =
  let camera, now = preview () in
  let first = lease (start camera (Preview.snapshot camera)) in
  check_asked "stopping" (Preview.ask camera Disconnect ~revision:None);
  Alcotest.(check string) "a late grant stays stopping" "stopping" (reported (report camera first Playing));
  Alcotest.(check string) "stopped" "stopped" (reported (report camera first Stopped_report));
  let other = lease (start camera (Preview.snapshot camera)) in
  Alcotest.(check bool) "the old lease is gone" true (conflict (report camera first Playing));
  ignore (report camera other Playing);
  ignore (Preview.ask camera Disconnect ~revision:None);
  now := !now +. 15.;
  check_state camera "unconfirmed";
  Alcotest.(check bool) "a silent page loses its lease" true (conflict (report camera other Keep))

let no_device_metadata_or_camera_payload () =
  let camera, _ = preview () in
  let owner = lease (start camera (Preview.snapshot camera)) in
  List.iter (fun key ->
    let event = `Assoc [ "event", `String "playing"; "lease", `String owner; key, `String "data" ] in
    Alcotest.(check bool) (key ^ " is refused") true (Result.is_error (Preview.event_of_json event)))
    [ "frame"; "audio"; "deviceId"; "label"; "user" ];
  check_state camera "opening";
  ignore (report camera owner Denied_report);
  check_state camera "denied"

(* One HTTP/1.1 exchange on its own connection, headers exactly as given. *)
let exchange net ~port ?(meth = "GET") ?(body = "") ?host path headers =
  Eio.Switch.run (fun sw ->
    let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
    let host = Option.value host ~default:(Printf.sprintf "127.0.0.1:%d" port) in
    let lines =
      (Printf.sprintf "%s %s HTTP/1.1" meth path :: ("Host: " ^ host) :: "Connection: close"
       :: (if meth = "POST" then [ "Content-Type: application/json";
                                   Printf.sprintf "Content-Length: %d" (String.length body) ] else []))
      @ List.map (fun (name, value) -> name ^ ": " ^ value) headers in
    Eio.Flow.copy_string (String.concat "\r\n" lines ^ "\r\n\r\n" ^ body) flow;
    let reader = Eio.Buf_read.of_flow flow ~max_size:1_000_000 in
    let status = int_of_string (List.nth (String.split_on_char ' ' (Eio.Buf_read.line reader)) 1) in
    let rec read_headers acc =
      match Eio.Buf_read.line reader with
      | "" -> List.rev acc
      | line ->
        let at = String.index line ':' in
        read_headers ((String.lowercase_ascii (String.sub line 0 at),
                       String.trim (String.sub line (at + 1) (String.length line - at - 1))) :: acc) in
    let headers = read_headers [] in
    let length = int_of_string (List.assoc "content-length" headers) in
    status, headers, Eio.Buf_read.take length reader)

let only_the_local_page_protocol_and_origin () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let net = Eio.Stdenv.net env in
      let socket = Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
      let port = match Eio.Net.listening_addr socket with `Tcp (_, port) -> port | `Unix _ -> 0 in
      let camera, _ = preview () in
      Eio.Fiber.first
        (fun () -> Controls.serve camera ~port socket)
        (fun () ->
          let request ?meth ?body ?host path expected headers =
            let status, answer, body = exchange net ~port ?meth ?body ?host path headers in
            Alcotest.(check int) (path ^ " status") expected status;
            Alcotest.(check (option string)) "never cached" (Some "no-store") (List.assoc_opt "cache-control" answer);
            Alcotest.(check bool) "no microphone" true (contains (List.assoc "permissions-policy" answer) "microphone=()");
            Alcotest.(check bool) "never framed" true
              (contains (List.assoc "content-security-policy" answer) "frame-ancestors 'none'");
            body in
          List.iter (fun path -> ignore (request path 200 [])) [ "/"; "/camera.js"; "/camera.css" ];
          ignore (request "/server.py" 404 []);
          ignore (request ~host:"other.invalid" "/state" 403 []);
          ignore (request "/state" 403 [ "Sec-Fetch-Site", "cross-site" ]);
          let click = [ "Sec-Fetch-Site", "cross-site"; "Sec-Fetch-Mode", "navigate";
                        "Sec-Fetch-Dest", "document"; "Sec-Fetch-User", "?1" ] in
          ignore (request "/" 200 click);
          ignore (request "/state" 403 click);
          ignore (request "/" 403 (List.map (fun (name, value) ->
              name, if name = "Sec-Fetch-Dest" then "iframe" else value) click));
          let snapshot = Yojson.Safe.from_string (request "/state" 200 []) in
          let body = Yojson.Safe.to_string (`Assoc [
              "event", `String "start"; "revision", member "revision" snapshot; "epoch", member "epoch" snapshot ]) in
          let origin = [ "Origin", Printf.sprintf "http://127.0.0.1:%d" port ] in
          ignore (request ~meth:"POST" ~body "/event" 403 []);
          ignore (request ~meth:"POST" ~body "/event" 403 [ "Origin", "https://other.invalid" ]);
          ignore (request ~meth:"POST" ~body:(String.make 257 'x') "/event" 413 origin);
          ignore (request ~meth:"POST" ~body:{|{"event":"frame"}|} "/event" 400 origin);
          ignore (request ~meth:"POST" ~body "/event" 200 origin);
          ignore (request ~meth:"POST" ~body "/event" 409 origin);
          Alcotest.(check bool) "the state never shows the lease" false
            (contains (request "/state" 200 []) "lease");
          (* A refused post's body is never answered as a second request. *)
          Eio.Switch.run (fun sw ->
            let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
            let inner = Printf.sprintf "GET /state HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n\r\n" port in
            Eio.Flow.copy_string
              (Printf.sprintf "POST /event HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nContent-Type: application/json\r\n\
                               Content-Length: %d\r\n\r\n%s" port (String.length inner) inner) flow;
            let answer = Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
                Eio.Buf_read.(take_all (of_flow ~max_size:100_000 flow))) in
            Alcotest.(check (list string)) "one refusal, then the connection ends" [ "HTTP/1.1 403 Forbidden\r" ]
              (List.filter (String.starts_with ~prefix:"HTTP/") (String.split_on_char '\n' answer))))))

(* An installation's id is free text. *)
let installation = "거실 카메라"

(* A key folder the way the host writes it: private folders, a private key. *)
let with_key_folder f =
  let root = Filename.temp_dir "camera-changes" "" in
  let folder = List.fold_left (fun parent name ->
      let path = Filename.concat parent name in
      Unix.mkdir path 0o700; path) root [ "lane-webhooks"; installation; "report" ] in
  let key = Filename.concat folder "signing" in
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_excl ] 0o600 key (fun channel ->
    output_string channel (String.make 64 'k'));
  f ~root:(Filename.concat root "lane-webhooks") ~key

let identifiers_match_the_hosts_webhook_components () =
  with_key_folder (fun ~root ~key:_ ->
    let key installation binding = String.concat "/" [ root; installation; binding; "signing" ] in
    List.iter (fun (installation, binding) ->
      Alcotest.(check bool) (installation ^ "/" ^ binding) true
        (Result.is_ok (Changes.port ~key:(key installation binding) ~masc_port:9000)))
      [ "camera_2", "changes.v1"; "camera", "Changes"; "Camera-Studio", "active-1"; "camera", "input_1";
        "camera#two", "status"; "camera.two", "status"; "ca m", "port"; installation, "port" ];
    List.iter (fun (installation, binding) ->
      Alcotest.(check bool) (installation ^ "/" ^ binding ^ " is refused") true
        (Result.is_error (Changes.port ~key:(key installation binding) ~masc_port:9000)))
      [ "..", "change"; "a", ".."; "camera", "a?b" ];
    Alcotest.(check bool) "a key outside an installation" true
      (Result.is_error (Changes.port ~key:"/lane-webhooks/signing" ~masc_port:9000)))

let only_a_private_key_file () =
  with_key_folder (fun ~root:_ ~key ->
    let port = ok (Changes.port ~key ~masc_port:9000) in
    Alcotest.(check bool) "the private key reads" true (Result.is_ok (Changes.read_key port));
    Unix.chmod key 0o644;
    Alcotest.(check bool) "a readable key is refused" true (Result.is_error (Changes.read_key port));
    Unix.unlink key;
    Unix.symlink (Filename.dirname key) key;
    Alcotest.(check bool) "a link is refused" true (Result.is_error (Changes.read_key port)))

(* A host that checks each signature and acknowledges all but the first
   post, so the first state is sent twice. *)
let signed_changes_reach_the_installation_binding () =
  with_key_folder (fun ~root:_ ~key ->
    let secret = String.make 64 'k' in
    Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
        Eio.Switch.run (fun sw ->
          let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
          let socket = Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
          let masc_port = match Eio.Net.listening_addr socket with `Tcp (_, port) -> port | `Unix _ -> 0 in
          let seen = Eio.Stream.create 16 in
          let first = ref true in
          let callback _conn request body =
            let raw = Eio.Flow.read_all body in
            let signature = Http.Header.get (Http.Request.headers request) "x-masc-signature" in
            let expected = "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key:secret raw)) in
            Eio.Stream.add seen (Http.Request.resource request, signature = Some expected, raw);
            let delivery = Yojson.Safe.Util.to_string (member "delivery_id" (Yojson.Safe.from_string raw)) in
            let event_id =
              if !first then (first := false; "different-receipt")
              else Webhook_protocol.named_event_id ~installation_id:installation ~binding_id:"report"
                  ~delivery_id:delivery in
            Cohttp_eio.Server.respond_string ~status:`Accepted
              ~body:(Yojson.Safe.to_string (`Assoc [ "state", `String "already_retained"; "event_id", `String event_id ])) () in
          Eio.Fiber.fork_daemon ~sw (fun () ->
            Cohttp_eio.Server.run socket (Cohttp_eio.Server.make ~callback ()) ~on_error:raise);
          (* The sender waits on the real clock; [skipped] moves the
             preview's deadlines without waiting for them. *)
          let mono = Eio.Stdenv.mono_clock env and skipped = ref 0. in
          let monotonic_ms () =
            int_of_float (Int64.to_float (Mtime.to_uint64_ns (Eio.Time.Mono.now mono)) /. 1e6 +. (!skipped *. 1000.)) in
          let signal = Changes.signal () in
          let camera = Preview.create ~port:19473 ~monotonic_ms ~wall:(fun () -> Eio.Time.now clock) ~token
              ~on_change:(fun () -> Changes.notify signal) in
          let target = ok (Changes.port ~key ~masc_port) in
          Eio.Fiber.first
            (fun () -> Changes.publish ~clock ~net target camera signal)
            (fun () ->
              let receive expected revision =
                let path, signed, raw = Eio.Stream.take seen in
                Alcotest.(check bool) "signed with the key" true signed;
                Alcotest.(check string) "to this binding"
                  "/api/v1/lane-webhooks/%EA%B1%B0%EC%8B%A4%20%EC%B9%B4%EB%A9%94%EB%9D%BC/report" path;
                let decoded = Yojson.Safe.from_string raw in
                Alcotest.(check (list string)) "two fields" [ "delivery_id"; "payload" ]
                  (List.sort String.compare (Yojson.Safe.Util.keys decoded));
                Alcotest.(check string) "the state" (Printf.sprintf {|{"state":"%s","revision":%d}|} expected revision)
                  (Yojson.Safe.to_string (member "payload" decoded));
                Alcotest.(check bool) "never the epoch" false (contains raw (Preview.snapshot camera).epoch);
                raw in
              Alcotest.(check string) "an unacknowledged post is sent again" (receive "idle" 0) (receive "idle" 0);
              ignore (Preview.ask camera Request_preview ~revision:None);
              ignore (receive "requested" 1);
              let epoch = (Preview.snapshot camera).epoch in
              ignore (Preview.event camera (Decline { epoch; revision = 1 }));
              ignore (receive "declined" 2);
              let owner = lease (Preview.event camera (Start { epoch; revision = 2 })) in
              ignore (receive "opening" 3);
              ignore (report camera owner Playing);
              Alcotest.(check bool) "never the lease" false (contains (receive "live" 4) owner);
              ignore (report camera owner Keep);
              ignore (Preview.ask camera Disconnect ~revision:None);
              ignore (receive "stopping" 5);
              ignore (report camera owner Stopped_report);
              ignore (receive "stopped" 6);
              ignore (Preview.ask camera Request_preview ~revision:None);
              (* 0.3 s of the two minutes are left when the sender reads the
                 deadline, so the expiry ends its wait. *)
              skipped := !skipped +. 119.7;
              ignore (receive "requested" 7);
              ignore (receive "expired" 8))))))

(* The MCP ports over the stdio the host uses. *)
let with_worker f =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
      Eio.Switch.run (fun sw ->
        let request_source, request_sink = Eio_unix.pipe sw in
        let response_source, response_sink = Eio_unix.pipe sw in
        let camera, _ = preview () in
        Eio.Fiber.first
          (fun () ->
            Addon_worker.run (Camera_worker.server camera) ~stdin:request_source ~stdout:response_sink;
            Alcotest.fail "the worker stopped before answering")
          (fun () ->
            let transport = Transport.create ~stdin:response_source ~stdout:request_sink () in
            let client = Client.create ~transport ~clock:(Eio.Stdenv.clock env) () in
            let info = ok (Client.initialize client ~client_name:"host-fixture" ~client_version:"1") in
            f client info))))

let manifest = lazy (ok (Otoml.Parser.from_file_result "../addons/camera/lane.toml"))
let manifest_string path = Otoml.find (Lazy.force manifest) Otoml.get_string path

let status_and_patchbay_action_envelope () = with_worker (fun client info ->
  let tool = manifest_string [ "world"; "actions"; "tool" ] in
  Alcotest.(check string) "the manifest's revision" (manifest_string [ "revision" ])
    info.Mcp_protocol.Mcp_types.server_info.version;
  let tools = ok (Client.list_tools client) in
  Alcotest.(check (list string)) "observe, then the act port" [ "lane_observe"; tool ]
    (List.map (fun (t : Mcp_protocol.Mcp_types.tool) -> t.name) tools);
  let schema = (List.nth tools 1).input_schema in
  let branches = Yojson.Safe.Util.to_list (member "oneOf" (member "action" (member "properties" schema))) in
  Alcotest.(check (list string)) "one status lane" [ "camera/status" ]
    (Otoml.find (Lazy.force manifest) (Otoml.get_array Otoml.get_string) [ "world"; "outputs"; "connection"; "lanes" ]);
  Alcotest.(check string) "the binding names its sources" {|["sources"]|}
    (Yojson.Safe.to_string (member "required" (Yojson.Safe.from_string (manifest_string [ "interface"; "binding_schema" ]))));
  let presentation = Yojson.Safe.from_string (manifest_string [ "interface"; "presentation" ]) in
  List.iter (fun row ->
    let supplied = Yojson.Safe.Util.(keys (member "fixed" row) @ keys (member "from_row" row)) in
    let fits branch = List.for_all (fun key -> member key (member "properties" branch) <> `Null) supplied in
    Alcotest.(check string) "a row action sends the row's revision" {|{"revision":["revision"]}|}
      (Yojson.Safe.to_string (member "from_row" row));
    Alcotest.(check int) "a row action fits one branch" 1 (List.length (List.filter fits branches)))
    (Yojson.Safe.Util.to_list (member "actions" presentation));
  let context = `Assoc [ "instance_id", `String "test"; "incarnation", `String "test" ] in
  let cable = [ "action_id", `String tool; "subject_key", `String "slot"; "source_event_id", `String "cue";
                "refs", `List [ `Assoc [ "id", `String "origin"; "kind", `String "addon_output";
                                         "revision_digest", `String "version" ] ];
                "cable_id", `String "cable"; "patch_id", `String "patch" ] in
  let call ?(context = context) name fields =
    let result = ok (Client.call_tool client ~name ~arguments:(`Assoc (("context", context) :: fields)) ()) in
    Alcotest.(check bool) "nothing private in the text" false
      (List.exists (contains (Yojson.Safe.to_string (Mcp_protocol.Mcp_types.tool_result_to_yojson result)))
         [ "origin"; "unexpected"; "lease"; "epoch"; "slot"; "deviceId" ]);
    result.is_error, result.structured_content in
  let answer name fields = match call name fields with
    | Some false, Some answer -> answer
    | _ -> Alcotest.fail (name ^ " answered with an error") in
  let observe () = answer "lane_observe" [ "binding", `Assoc [ "sources", `List [] ]; "sources", `List [] ] in
  let act request_id action = answer tool [ "request_id", `String request_id; "action", `Assoc action ] in
  let result_state reply = Yojson.Safe.Util.to_string (member "state" (member "result" reply)) in
  let receipt reply = Yojson.Safe.Util.to_string (member "status" reply) in
  let failed reply =
    Alcotest.(check string) "fails before effect" "failed_before_effect" (receipt reply) in
  let row_state observed =
    Yojson.Safe.Util.(to_string (member "state" (member "fields" (List.hd (to_list (member "rows" observed)))))) in
  Alcotest.(check string) "idle" "idle" (row_state (observe ()));
  let asked = act "ask" cable in
  Alcotest.(check string) "requested" "requested" (result_state asked);
  Alcotest.(check string) "a request that was taken is confirmed" "confirmed" (receipt asked);
  Alcotest.(check string) "the act's output is the next observation"
    (Yojson.Safe.to_string (observe ())) (Yojson.Safe.to_string (member "output" asked));
  failed (act "bad" (("image", `String "unexpected") :: cable));
  Alcotest.(check (option bool)) "another incarnation is refused" (Some true)
    (fst (call ~context:(`Assoc [ "instance_id", `String "a"; "incarnation", `String "b" ]) tool
            [ "request_id", `String "other"; "action", `Assoc cable ]));
  let stopped = act "stop" [ "action_id", `String "disconnect"; "revision", `Int 1 ] in
  Alcotest.(check string) "cancelled" "cancelled" (result_state stopped);
  Alcotest.(check (option bool)) "the camera has no sources" (Some true)
    (fst (call "lane_observe" [ "binding", `Assoc [ "sources", `List [ `String "a" ] ]; "sources", `List [] ]));
  List.iter (fun (request_id, action) ->
    let reply = act request_id action in
    failed reply;
    Alcotest.(check string) "the rows stay" (Yojson.Safe.to_string (member "output" stopped))
      (Yojson.Safe.to_string (member "output" reply)))
    [ "late", [ "action_id", `String "request_preview"; "revision", `Int 1 ];
      "missing", [ "action_id", `String "request_preview" ];
      "invalid", [ "action_id", `String "request_preview"; "revision", `Bool false ] ];
  Alcotest.(check string) "the current row asks again" "requested"
    (result_state (act "current" [ "action_id", `String "request_preview"; "revision", `Int 2 ])))

let worker_options () =
  let accepted args = Result.is_ok (Camera_worker.options_of_args args) in
  let key = "/workspace/lane-webhooks/camera/changes/signing" in
  Alcotest.(check bool) "no option" true (accepted []);
  Alcotest.(check bool) "a port" true (accepted [ "--port"; "0" ]);
  Alcotest.(check bool) "a port is a number" false (accepted [ "--port"; "x" ]);
  Alcotest.(check bool) "a key needs the MASC port" false (accepted [ "--webhook-key"; key ]);
  Alcotest.(check bool) "the MASC port needs a key" false (accepted [ "--masc-port"; "8935" ]);
  Alcotest.(check bool) "both together" true (accepted [ "--masc-port"; "8935"; "--webhook-key"; key ]);
  Alcotest.(check bool) "an unknown option" false (accepted [ "--image"; "x" ])

let () =
  Alcotest.run "camera_worker"
    [ "preview",
      [ Alcotest.test_case "a request expires" `Quick a_request_expires_without_a_permission_or_device;
        Alcotest.test_case "a stale click is refused" `Quick cancel_decline_and_a_new_worker_invalidate_a_stale_click;
        Alcotest.test_case "one page claims a request" `Quick only_one_preview_can_claim_the_same_request;
        Alcotest.test_case "a disconnect waits for the page" `Quick
          disconnection_waits_for_the_tab_and_never_confirms_a_late_grant;
        Alcotest.test_case "no device data" `Quick no_device_metadata_or_camera_payload ];
      "controls", [ Alcotest.test_case "only the local page" `Quick only_the_local_page_protocol_and_origin ];
      "changes",
      [ Alcotest.test_case "the host's identifiers" `Quick identifiers_match_the_hosts_webhook_components;
        Alcotest.test_case "only a private key" `Quick only_a_private_key_file;
        Alcotest.test_case "signed changes" `Quick signed_changes_reach_the_installation_binding ];
      "ports",
      [ Alcotest.test_case "status and action envelope" `Quick status_and_patchbay_action_envelope;
        Alcotest.test_case "worker options" `Quick worker_options ] ]
