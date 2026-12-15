open Alcotest
module Tools = Masc.Keeper_identity_tools
module Watch = Masc.Keeper_catalog_watch
module Listen = Mcp_client_listen
module Wire = Mcp_transport_protocol
module Server = Mcp_subscriptions

type fixture = {
  prepare : authorized:(unit -> bool) -> discovered_at:float ->
    send:(url:string -> headers:(string * string) list -> body:string ->
      (Masc_http_client.response, Mcp_client.send_error) result) ->
    (Tools.catalog_watch, Tools.catalog_watch_error) result;
  disable : unit -> unit;
  retire : unit -> unit;
  rotate : unit -> unit;
  restore : unit -> unit;
  expires : float -> unit;
  now : float ref;
  republish : unit -> unit;
}

let offered = { Wire.empty_subscription_filter with tools_list_changed = true }
let sent_time = 1786000000.

let prepare ?(during=Fun.id) ?(authorized=fun () -> true) ?(discovered_at=sent_time) env =
  let send ~url:_ ~headers ~body =
    let open Yojson.Safe.Util in
    check (option string) "only host credential" (Some "Bearer the-keepers-token")
      (List.assoc_opt "Authorization" headers);
    let request = Yojson.Safe.from_string body in
    check string "discovery only" "server/discover" (member "method" request |> to_string);
    during ();
    let caps = `Assoc ["tools", `Assoc ["listChanged", `Bool true]] in
    let result = `Assoc ["supportedVersions", `List [`String Wire.protocol_version_2026_07_28];
                         "capabilities", caps] in
    Ok { Masc_http_client.status=200; headers=["Content-Type","application/json"];
         body=Yojson.Safe.to_string (Wire.make_response ~id:(member "id" request) result) }
  in
  env.prepare ~authorized ~discovered_at ~send

let stream ?(acknowledge=true) ?(cancel=false) ?(close=`Change) f =
  let stream ~url:_ ~headers:_ ~body ~on_response ~on_chunk =
    let id = Yojson.Safe.from_string body |> Yojson.Safe.Util.member "id" in
    let send json = on_chunk ("data: " ^ Yojson.Safe.to_string json ^ "\n\n") in
    on_response ~status:200 ~headers:["content-type","text/event-stream"];
    if acknowledge then send (Server.acknowledgement ~subscription_id:id offered);
    if cancel then send (Server.cancellation ~subscription_id:id ~reason:"retiring");
    f ();
    match close with
    | `Complete -> send (Server.completion ~subscription_id:id)
    | `Disconnect -> ()
    | `Change -> send (Wire.tag_notification_with_subscription ~subscription_id:id
          (Wire.jsonrpc_notification "notifications/tools/list_changed"))
  in { Listen.stream }

let refuses_obsolete fixture () =
  let env = fixture () in
  let no_send () = fail "inactive account contacted the service" in
  check bool "no authority" true
    (prepare ~authorized:(fun () -> false) ~during:no_send env = Error Tools.Watch_unavailable);
  check bool "stale catalog selection" true
    (prepare ~discovered_at:0. ~during:no_send env = Error Tools.Watch_changed);
  check bool "disconnect during discovery" true
    (prepare ~during:env.retire env = Error Tools.Watch_changed);
  let expired = fixture () in
  expired.expires sent_time;
  check bool "expired login never opens the stream" true
    (prepare ~during:no_send expired = Error Tools.Watch_login_required);
  let near = fixture () in
  near.expires (sent_time +. 1.);
  let feed = prepare near |> Result.get_ok in
  check bool "no implicit renewal in the renewal window" true (feed.current ());
  near.now := sent_time +. 1.;
  check bool "expiry stops the stream" false (feed.current ());
  let rotated = fixture () in
  rotated.rotate ();
  check bool "a login replaced outside MASC cannot reuse the original selection" true
    (prepare ~during:no_send rotated = Error Tools.Watch_changed);
  rotated.restore ();
  check bool "an observed external change retires the previous selection" true
    (prepare ~during:no_send rotated = Error Tools.Watch_changed);
  let changed = fixture () in
  changed.republish ();
  check bool "new attachment cannot reuse prior selection" true
    (prepare ~during:no_send changed = Error Tools.Watch_changed)

let revocation fixture () =
  List.iter (fun (name, action) ->
    let env = fixture () in
    let allowed = ref true in
    let watch = prepare ~authorized:(fun () -> !allowed) env |> Result.get_ok in
    let transport = stream (fun () -> action env allowed) in
    let seen = ref [] in
    let result = watch.listen ~transport ~on_closing:ignore ~resources:[] ~max_frame_bytes:4096
        ~on_event:(fun event -> seen := event :: !seen; true) in
    check bool (name ^ " ends the observation") true (result = Listen.Stopped);
    check bool "no event after retirement" true (!seen = [Listen.Acknowledged offered]);
    check bool "lease no longer current" false (watch.current ()))
    ["logout", (fun _ current -> current := false);
     "operator switch", (fun env _ -> env.disable ());
     "same credential republished", (fun env _ -> env.republish ());
     "external credential change", (fun env _ -> env.rotate ());
     "disconnect", (fun env _ -> env.retire ())]

let retired_at_close fixture () =
  Eio_main.run @@ fun env ->
  List.iter (fun close ->
    let state = fixture () in
    let ending = Watch.run ~clock:(Eio.Stdenv.clock env) ~heartbeat_s:30. ~opening_timeout_s:30.
        ~authorized:(fun () -> true) ~heartbeat:(fun () -> true)
        ~prepare:(fun () -> prepare state) ~transport:(stream ~close state.retire)
        ~max_frame_bytes:4096 ~resources:[] ~on_event:(fun _ -> true) in
    check bool "retirement supersedes remote ending" true (ending = Watch.Access_changed))
    [`Complete; `Disconnect]

let refusals fixture () =
  List.iter (fun (status, reason) ->
    let state = fixture () in
    let send ~url:_ ~headers:_ ~body:_ =
      Ok { Masc_http_client.status; headers=[]; body="" } in
    check bool "distinguish expired login from refused access" true
      (state.prepare ~authorized:(fun () -> true) ~discovered_at:sent_time ~send = Error reason))
    [401, Tools.Watch_login_required; 403, Tools.Watch_refused]

let cancelling fixture () =
  Eio_main.run @@ fun _ ->
  List.iter (fun (complete, expected) ->
    let state = fixture () in
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.;
    Eio.Switch.run @@ fun sw ->
    let entered, notify = Eio.Promise.create () and cleaned = ref false in
    let transport = stream ~cancel:true ~close:`Complete (fun () ->
        Eio.Promise.resolve notify ();
        Fun.protect ~finally:(fun () -> cleaned := true) (fun () ->
          if complete then Eio.Fiber.yield () else Eio.Fiber.await_cancel ())) in
    let work = Eio.Fiber.fork_promise ~sw (fun () ->
        Watch.run ~clock ~heartbeat_s:2. ~opening_timeout_s:1.
          ~authorized:(fun () -> true) ~heartbeat:(fun () -> true)
          ~prepare:(fun () -> prepare state) ~transport ~max_frame_bytes:4096
          ~resources:[] ~on_event:(fun _ -> true)) in
    Eio.Promise.await entered;
    Eio.Fiber.yield ();
    if not complete then Eio_mock.Clock.set_time clock 2.;
    check bool "closing deadline or matching completion" true (Eio.Promise.await_exn work = Watch.Remote expected);
    check bool "cancelled peer released" true !cleaned)
    [false, Listen.Cancelled; true, Listen.Completed]

let silent fixture () =
  Eio_main.run @@ fun _ ->
  List.iter (fun (acknowledge, revoke, expected) ->
    let env = fixture () in
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.;
    Eio.Switch.run @@ fun sw ->
    let allowed = ref true in
    let entered, notify = Eio.Promise.create () in
    let cancelled = ref false in
    let transport = stream ~acknowledge (fun () ->
        Eio.Promise.resolve notify ();
        Fun.protect ~finally:(fun () -> cancelled := true) Eio.Fiber.await_cancel) in
    let authorized () = !allowed in
    let work = Eio.Fiber.fork_promise ~sw (fun () ->
        Watch.run ~clock ~heartbeat_s:2. ~opening_timeout_s:1. ~authorized
          ~heartbeat:(fun () -> false) ~prepare:(fun () -> prepare ~authorized env)
          ~transport ~max_frame_bytes:4096 ~resources:[] ~on_event:(fun _ -> true)) in
    Eio.Promise.await entered;
    if revoke then allowed := false;
    Eio_mock.Clock.set_time clock 1.;
    Eio.Fiber.yield ();
    if acknowledge then Eio_mock.Clock.set_time clock 2.;
    check bool "correct terminal reason" true (Eio.Promise.await_exn work = expected);
    check bool "quiet connection closed" true !cancelled)
    [false, false, Watch.Opening_timeout;
     true, false, Watch.Viewer_closed;
     true, true, Watch.Access_changed]

let cases fixture = "live catalog watch", [
  test_case "sends only for a current, authorized selection" `Quick (refuses_obsolete fixture);
  test_case "switch, credential, disconnect and logout invalidate a stream" `Quick (revocation fixture);
  test_case "recheck access on remote completion" `Quick (retired_at_close fixture);
  test_case "a cancellation has a bounded wait for completion" `Quick (cancelling fixture);
  test_case "discovery authentication and permission failures" `Quick (refusals fixture);
  test_case "silent opening and idle disconnection cancel the request" `Quick (silent fixture);
]
