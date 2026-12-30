(* Traffic stays inside the disposable runner. Exercise the production
   private-address refusal before permitting one loopback test upstream
   through the proxy's existing test transport. *)
open Masc
open Firecracker_smoke_support
module Egress = Keeper_egress_lane
module Proxy = Egress_proxy_net

type tap = { gateway : string; address : string }

let loopback = "127.0.0.1"
let payload = "from guest\000" ^ String.init 8192 (fun i -> Char.chr (i mod 256))
let answer = "from host\000" ^ payload

(* Stop the server and all its handlers even if the client fails. *)
let with_echo ?(before_reply = Fun.id) ~net ~host run =
  Eio.Switch.run @@ fun sw ->
  let addr = Ipaddr.of_string_exn host |> Ipaddr.to_octets |> Eio.Net.Ipaddr.of_raw in
  let listener = Eio.Net.listen ~sw ~backlog:4 net (`Tcp (addr, 0)) in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> failwith "expected an IP listener" in
  let handle flow _ =
    let reader = Eio.Buf_read.of_flow flow ~max_size:65536 in
    expect "unexpected HTTP request through guest transport"
      (Eio.Buf_read.line reader = "POST /proof HTTP/1.1");
    let rec headers () =
      match Eio.Buf_read.line reader with
      | "" -> ()
      | header ->
        expect "proxy authorization escaped the CONNECT tunnel"
          (not (String.starts_with ~prefix:"proxy-authorization:" (String.lowercase_ascii header)));
        headers ()
    in
    headers ();
    expect "upstream received different bytes" (Eio.Buf_read.take (String.length payload) reader = payload);
    before_reply ();
    Eio.Flow.copy_string
      (Printf.sprintf "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: %d\r\n\r\n%s"
         (String.length answer) answer) flow
  in
  Eio.Fiber.first (fun () -> Eio.Net.run_server ~on_error:raise listener handle)
    (fun () -> run port)
;;

type route = Direct | Tunnel | Unauthenticated

let post ?(exit = 0) guest route ~host ~port =
  let options = match route with
    | Direct -> ["--noproxy"; "*"]
    | Tunnel -> ["--noproxy"; ""; "--proxytunnel"]
    | Unauthenticated ->
      ["--noproxy"; ""; "--proxytunnel"; "--proxy";
       Printf.sprintf "http://%s:%d" loopback Exec_ssh_protocol.Relay.policy_port] in
  let argv =
    ["curl"; "-q"; "--silent"; "--http1.1"; "--connect-timeout"; "3"; "--max-time"; "10";
     "--data-binary"; "@-"; "--write-out"; "\n%{http_connect}:%{response_code}"]
    @ options @ [Printf.sprintf "http://%s:%d/proof" host port] in
  fst (command ~exit ~stdin_content:payload guest argv)
;;

let check_direct guest ~host ~port =
  expect "guest did not exchange bytes directly over its TAP"
    (post guest Direct ~host ~port = answer ^ "\n000:200")
;;

let check_tap ~net ~start ~stop ~config ~peer ~gateway ~address =
  with_echo ~net ~host:gateway @@ fun port ->
  Masc_test_deps.with_saved_value "MASC_KEEPER_MICROVM_DNS" gateway @@ fun () ->
  let boot () = start Profile.Network_inherit in
  let check guest =
    let open Yojson.Safe.Util in
    let ip args = fst (command guest ("ip" :: "-j" :: args)) |> Yojson.Safe.from_string |> to_list in
    (match ip ["-4"; "address"; "show"; "dev"; "eth0"] with
     | [link] ->
       expect "the TAP guest has an unexpected address"
         (link |> member "addr_info" |> to_list |> List.exists (fun addr ->
              member "local" addr = `String address))
     | [] | _ :: _ :: _ -> failwith "missing eth0");
    (match ip ["-4"; "route"; "show"; "default"] with
     | [route] ->
       expect "the guest has an unexpected default route"
         (member "gateway" route = `String gateway && member "dev" route = `String "eth0")
     | [] | _ :: _ :: _ -> failwith "expected one TAP default route");
    expect "wrong guest resolver"
      (fst (command guest ["cat"; "/etc/resolv.conf"]) = "nameserver " ^ gateway ^ "\n");
    check_direct guest ~host:gateway ~port
  in
  let first = boot () in
  check first;
  expect "a warm TAP changed generation" (Remote.same_endpoint first (boot ()));
  let closed () = require "peer in none" (peer Profile.Network_none) in
  let other = closed () in
  ignore (command other ["sh"; "-ec"; "printf peer > before-tap"]);
  expect "two Keepers acquired the same TAP" (Result.is_error (peer Profile.Network_inherit));
  expect "a busy TAP retired the other Keeper's closed guest"
    (Remote.same_endpoint other (closed ()));
  check_closed_network other;
  check first;
  stop ();
  let admitted = require "peer acquired the released TAP" (peer Profile.Network_inherit) in
  check admitted;
  expect "TAP handover lost the peer's work disk"
    (fst (command admitted ["cat"; "before-tap"]) = "peer");
  stop_guest ~config ~keeper_name:peer_name ();
  require "remove peer disk"
    (remove_disk ~base_path:config.Workspace.base_path ~keeper_name:peer_name ());
  report "busy TAP preserved both guests, another Keeper acquired it only after stop";
  let fresh = boot () in
  expect "TAP reboot reused a stopped generation" (not (Remote.same_endpoint first fresh));
  check fresh;
  report "dedicated TAP, guest address, default route, resolver file and two-way bytes before and after reboot"
;;

let set_policy ~base_path ~port =
  let config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let original = if Sys.file_exists config_path
    then In_channel.with_open_bin config_path In_channel.input_all else "" in
  fun ~allow ->
    Out_channel.with_open_text config_path @@ fun out ->
    Printf.fprintf out "%s\n[egress.keepers.%s]\nallow = [%s]\n" original keeper_name
      (if allow then Printf.sprintf "\"%s:%d\"" loopback port else "")
;;

type upstream = Public_only | Loopback_fixture

let with_proxy ~base_path ~keeper_name ~net ~clock ~slot upstream use =
  let _, rules = Egress.open_rules ~base_path ~keeper_name ~on_unreadable:failwith
    |> require "open the Keeper allowlist" in
  let serve = match upstream with
    | Public_only -> Proxy.serve
    | Loopback_fixture -> Proxy.For_testing.serve_allowing_private_ips in
  let events = Queue.create () in
  let transport = match Keeper_microvm_backend.policy_transport backend with
    | Some transport -> transport
    | None -> failwith "missing Firecracker policy transport" in
  Egress.with_listener ~net ~transport ~slot @@ fun endpoint socket ->
  let change runtime =
    Egress.listener_change ~backend:(Some runtime) ~mode:Network_policy (Atomic.get slot) in
  expect "the active Firecracker proxy would be restarted"
    (change backend = Egress.Keep_listener);
  expect "an Apple guest would reuse a vsock proxy"
    (change Keeper_microvm_backend.Apple_container = Egress.Restart_lane);
  let path = match endpoint, Eio.Net.listening_addr socket with
    | {transport = Guest_vsock; socket = {path; _}; _}, `Unix actual when path = actual -> path
    | _, (`Unix _ | `Tcp _) -> failwith "expected a private vsock proxy" in
  let on_event (event : Proxy.event) =
    expect "request credited to another Keeper" (event.keeper_name = keeper_name);
    (match event.rules_in_force with
     | Some { freshness = Proxy.Fresh; _ } -> ()
     | Some { freshness = Proxy.Serving_last_good; _ } | None ->
       failwith "connection was not judged against the current Keeper allowlist");
    Queue.add event.outcome events in
  Eio.Fiber.first
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       serve ~client_stream:(Egress.client_stream endpoint.transport) ~proxy_auth:(Some endpoint.auth) ~sw ~net ~clock ~keeper_name ~rules ~on_event
         ~socket ~read_timeout_s:Egress.request_line_read_timeout_s)
    (fun () ->
       let result = use path events in
       expect "unaccounted proxy connections" (Queue.is_empty events);
       result)
;;

let denied guest events ~host ~port route status =
  (* curl reports failed CONNECT as CURLE_RECV_ERROR. A missing proxy,
     timeout or refused TCP connection cannot satisfy the HTTP assertion. *)
  let reply = post ~exit:56 guest route ~host ~port in
  expect "proxy did not return the expected CONNECT refusal"
    (reply = Printf.sprintf "\n%d:000" status);
  match Queue.take_opt events with
  | Some (Proxy.Refused _) -> ()
  | Some (Proxy.Admitted _ | Proxy.Upstream_failed _ | Proxy.Unreadable _) | None ->
    failwith "the proxy did not record a policy refusal"
;;

let admitted guest events ~port =
  expect "the authenticated CONNECT tunnel changed the data"
    (post guest Tunnel ~host:loopback ~port = answer ^ "\n200:200");
  match Queue.take_opt events with
  | Some (Proxy.Admitted {host; port=accepted}) when host = loopback && accepted = port -> ()
  | Some (Proxy.Admitted _ | Proxy.Refused _ | Proxy.Upstream_failed _ | Proxy.Unreadable _) | None ->
    failwith "the proxy did not admit the fixture destination"
;;

(* Retained turns and readers do not call launcher ensure. The listener
   can remain registered while the guest link is broken or misdirected. *)
let check_route_loss ~net ~guest ~path ~resume ~attach ~peer ~port =
  let link = Printf.sprintf "%s_%d" (host_socket guest) Exec_ssh_protocol.Relay.policy_port in
  expect "guest route does not name its listener" (Unix.readlink link = path);
  let refused () =
    expect "resumed through a missing or mismatched proxy" (Result.is_error (resume ()));
    expect "reader attached with a broken proxy" (Result.is_error (attach ()))
  in
  let restored () =
    expect "restoring the route lost the running generation"
      (Remote.same_endpoint guest (require "restored route" (resume ()))) in
  let detach name f =
    let saved = name ^ ".detached" in
    Unix.rename name saved;
    Fun.protect ~finally:(fun () -> Unix.rename saved name) f;
    restored ()
  in
  detach link (fun () ->
    refused ();
    peer @@ fun destination events ->
    Unix.symlink destination link;
    refused ();
    (* Commands already attached before a route change still have the
       guest's credential. The other Keeper must reject it before admission. *)
    denied guest events ~host:loopback ~port Tunnel 407;
    report "another Keeper's proxy rejected the running guest's credential with 407");
  detach path (fun () ->
    Eio.Switch.run @@ fun sw ->
    ignore (Eio.Net.listen ~sw ~backlog:1 net (`Unix path));
    refused ());
  report "missing and swapped links, replaced socket inode and restored original route"
;;

let policy ~net ~clock ~(config : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta)
    ~image ~start ~stop =
  let base_path = config.base_path in
  let meta = {meta with network_mode = Profile.Network_policy} in
  let reg = Keeper_registry.register_offline ~base_path keeper_name meta in
  let slot = reg.egress_proxy in
  let unregister () =
    match Keeper_registry.unregister_exact reg with
    | Exact_unregistered -> ()
    | Exact_entry_missing | Exact_entry_replaced | Exact_unregister_lifecycle_reserved _ ->
      failwith "lost the test Keeper registration"
  in
  Eio_guard.protect ~finally:unregister @@ fun () ->
  (* Hold the first admitted reply until a second command has finished.
     A PID 1 that pumps TCP in the command accept loop deadlocks here. *)
  let received, signal_request = Eio.Promise.create () in
  let release, send_reply = Eio.Promise.create () in
  let before_reply () =
    ignore (Eio.Promise.try_resolve signal_request () : bool);
    Eio.Promise.await release
  in
  with_echo ~net ~host:loopback ~before_reply @@ fun port ->
  let update = set_policy ~base_path ~port in
  update ~allow:true;
  let proxy upstream use = with_proxy ~base_path ~keeper_name ~net ~clock ~slot upstream use in
  let peer = with_proxy ~base_path ~keeper_name:peer_name ~net ~clock
      ~slot:(Atomic.make None) Public_only in
  let attach () = Turn.microvm_attached_endpoint ~timeout_sec ~config ~meta () in
  let turn = Turn.create ~config ~meta ~image ~network_mode:meta.network_mode () in
  let resume () = Turn.microvm_remote_endpoint ~timeout_sec turn in
  let previous, path = proxy Public_only @@ fun path events ->
    let guest = require "production policy" (resume ()) in
    check_closed_network guest;
    check_route_loss ~net ~guest ~path ~resume ~attach ~peer ~port;
    denied guest events ~host:loopback ~port Tunnel 403;
    ignore (command guest ["sh"; "-ec"; "printf policy > network-proof"]);
    report "policy guest has only loopback, production proxy refuses an allowlisted private address";
    guest, path in
  expect "proxy listener outlived its lane" (Atomic.get slot = None && not (Sys.file_exists path));
  expect "reader attached after listener shutdown" (Result.is_error (attach ()));
  expect "old turn ran after listener shutdown" (Result.is_error (resume ()));
  proxy Loopback_fixture @@ fun next events ->
  expect "replacement listener reused a reachable socket" (next <> path);
  let boot () = start Profile.Network_policy in
  let check guest =
    check_closed_network guest;
    expect "work disk lost during proxy change or reboot"
      (fst (command guest ["cat"; "network-proof"]) = "policy");
    denied guest events ~host:loopback ~port Unauthenticated 407;
    denied guest events ~host:"blocked.invalid" ~port Tunnel 403;
    admitted guest events ~port
  in
  let current = boot () in
  expect "replacement listener did not replace the previous guest"
    (not (Remote.same_endpoint previous current));
  expect "warm policy route was replaced" (Remote.same_endpoint current (boot ()));
  expect "old turn crossed a listener change" (Result.is_error (resume ()));
  Eio.Fiber.both
    (fun () -> check current)
    (fun () ->
       Eio.Promise.await received;
       expect "command delivery stalled while a policy request was in flight"
         (fst (command current ["cat"; "network-proof"]) = "policy");
       Eio.Promise.resolve send_reply ());
  report "command completed while the guest was waiting for a tunneled response";
  update ~allow:false;
  denied current events ~host:loopback ~port Tunnel 403;
  update ~allow:true;
  admitted current events ~port;
  report "vsock CONNECT exchanged bytes with the local fixture, 407 without auth, 403 off-list, live allowlist edits";
  stop ();
  let restarted = boot () in
  expect "stopped policy guest was reused" (not (Remote.same_endpoint current restarted));
  check restarted;
  report "rebound listener retired the old turn, policy and work bytes survived reboot"
;;

let exercise ~net ~clock ~config ~(meta : Keeper_meta_contract.keeper_meta) ~image ~stop tap =
  let endpoint name network_mode =
    let meta = { meta with name; network_mode } in
    let turn = Turn.create ~config ~meta ~image ~network_mode () in
    Turn.microvm_remote_endpoint ~timeout_sec turn in
  let start mode = endpoint meta.name mode |> require (Profile.network_mode_to_string mode) in
  Option.iter (fun {gateway; address} ->
    check_tap ~net ~start ~stop ~config ~peer:(endpoint peer_name) ~gateway ~address) tap;
  policy ~net ~clock ~config ~meta ~image ~start ~stop;
  let closed = start Profile.Network_none in
  check_closed_network closed;
  ignore (command closed ["sh"; "-ec";
      {|test -z "$http_proxy$https_proxy$HTTP_PROXY$HTTPS_PROXY" && test ! -e /run/masc/policy.env|}]);
  report "returning to none removed proxy settings and all IP routes off the guest"
;;
