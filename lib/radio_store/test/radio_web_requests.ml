(* The station's pages, asked by addons/tests/test_radio_web_in_ocaml.py and by
   test_radio_listener_pages_in_ocaml.py there. *)

module Config = Radio_station.Config
module Door = Radio_web.Door
module Listener = Radio_web.Listener
module Live = Radio_web.Live
module Mode = Radio_store.Mode
module Pages = Radio_web.Pages
module Policy = Radio_web.Policy
module Reply = Radio_web.Reply
module Server = Radio_web.Server
module Visits = Radio_web.Visits
open Radio_shift_requests
open Result.Syntax

(* -- Limits and news without a connection. -- *)

let visits asked =
  let visits = Visits.create () in
  let one = function
    | `List [ `Int most; `String who; `Float now ] -> Ok (`Bool (Visits.allows visits ~most who ~now))
    | value -> Error ("not a visit: " ^ Yojson.Safe.to_string value) in
  Result.map (fun answers -> `List answers) (Masc_result_list.map one asked)

let news steps =
  Eio_mock.Backend.run_full (fun env ->
    let clock = env#clock and live = Live.create () and listeners = Hashtbl.create 16 in
    let step = function
      | `List [ `String "join"; `Int number; `String channel; `String client ] ->
        (match Live.join live ~channel ~client with
         | Ok listener -> Hashtbl.replace listeners number listener; Ok (`String "welcome")
         | Error Live.Client_full -> Ok (`String "ip_cap")
         | Error Live.Station_full -> Ok (`String "global_cap"))
      | `List [ `String "leave"; `Int number ] ->
        Option.iter (Live.leave live) (Hashtbl.find_opt listeners number);
        Ok `Null
      | `List [ `String "say"; channel; `String category; `String reason; `Assoc more; `Float at ] ->
        let+ channel = or_nothing channel in
        Live.say live ~channel ~category ~reason more ~at;
        `Null
      | `List [ `String "hear"; `Int number ] ->
        let hear listener = match Live.hear clock listener ~quiet:0.001 with
          | Live.News news -> news
          | Live.Quiet -> `String "quiet"
          | Live.Over -> `String "over" in
        Ok (Option.fold (Hashtbl.find_opt listeners number) ~none:`Null ~some:hear)
      | `List [ `String "close" ] -> Live.close live; Ok `Null
      | value -> Error ("not a step: " ^ Yojson.Safe.to_string value) in
    Result.map (fun answers -> `List answers) (Masc_result_list.map step steps))

(* -- A station that answers. -- *)

type scene = {
  origin : string;
  local : bool;
  token : string option;
  settings : string;
  recording : string;
  mime : string;
  now : float;
  outputs : string list;
  music : Radio_search_requests.scene;
}

let bytes path ~low ~high =
  In_channel.with_open_bin path (fun channel ->
    In_channel.seek channel (Int64.of_int low);
    In_channel.really_input_string channel (high - low + 1))

(* What the test does to the station goes through pages of its own. *)
let pages scene ~mono live ~woken ~stop =
  let reactions = Visits.create () in
  let body_started, begin_body = Eio.Promise.create () in
  let told act = Server.Shown (fun asked -> act asked; Reply.done_) in
  function
  | [ "test"; "woken" ] -> Server.Shown (fun _ -> Reply.json (`Int !woken))
  | [ "test"; "say" ] ->
    told (fun asked ->
      let given name = Option.value (asked.query name) ~default:"" in
      Live.say live ~channel:(asked.query "channel") ~category:(given "category") ~reason:(given "reason")
        [ "more", `String (given "more") ] ~at:scene.now)
  | [ "test"; "close" ] -> told (fun _ -> Live.close live)
  | [ "test"; "reading" ] -> told (fun _ -> Eio.Promise.await body_started)
  | [ "test"; "listeners" ] ->
    Server.Shown (fun _ -> Reply.json (`Assoc [ "sse_subscribers", `Int (Live.count live) ]))
  | [ "test"; "stop" ] ->
    told (fun asked -> Eio.Switch.on_release asked.connection (fun () -> Eio.Promise.resolve stop ()))
  | [ "test"; "recording" ] ->
    Server.Shown (fun asked ->
      let total = Int64.to_int (In_channel.with_open_bin scene.recording In_channel.length) in
      Reply.recording ~range:asked.range ~total ~mime:scene.mime (bytes scene.recording))
  | [ "test"; "react" ] ->
    let allows (asked : Server.asked) =
      if not (Eio.Promise.is_resolved body_started) then Eio.Promise.resolve begin_body ();
      Visits.allows reactions ~most:30 asked.client ~now:(Visits.seconds mono) in
    Server.Changed { allows; take = (fun _ fields -> Reply.json (`Assoc [ "taken", `Assoc fields ])) }
  | _ -> Server.Nothing

(* The address is told once the station answers there. *)
let serve db scene =
  Eio_main.run (fun env ->
    let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env and mono = Eio.Stdenv.mono_clock env in
    let warned = ref [] in
    let warn why = warned := why :: !warned in
    let* first = Config.load scene.settings in
    let current = ref first in
    let config () =
      match Config.load scene.settings with
      | Ok station -> current := station; station
      | Error why -> warn why; !current in
    let live = Live.create () and policy = Policy.create ~apple_token:scene.token in
    let* door = Door.create ~origin:scene.origin ~local:scene.local in
    let* own = Pages.create ~clock ~mono { config; mode = (fun () -> Mode.read db); warn } policy live in
    let stopped, stop = Eio.Promise.create () in
    let woken = ref 0 in
    let listener =
      let nowhere = scene.settings ^ ".none" in
      let services = Radio_search_requests.services scene.music ~apple:nowhere ~spotify:nowhere ~at:scene.now in
      Listener.create ~mono
        { records = db; services; config; outputs = (fun () -> scene.outputs); wake = (fun () -> incr woken);
          now = (fun () -> scene.now); warn } live in
    let page = Server.any_of [ pages scene ~mono live ~woken ~stop; Pages.page own; Listener.page listener ] in
    let behind_cloudflare () = (config ()).trust_cf_headers in
    let max_connections = Live.most + 16 and max_header_bytes = 8192 in
    let server = { Server.door; policy; behind_cloudflare; page; warn } in
    Eio.Switch.run (fun sw ->
      let socket = Eio.Net.listen net ~sw ~backlog:64 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
      (match Eio.Net.listening_addr socket with
       | `Tcp (_, port) ->
         let ready = `Assoc [ "listening", `Int port; "max_header_bytes", `Int max_header_bytes ] in
         print_endline (Yojson.Safe.to_string ready)
       | `Unix _ -> failwith "the test server needs a TCP socket");
      Eio.Fiber.first
        (fun () -> Server.serve clock server ~max_connections ~max_header_bytes socket)
        (fun () -> Eio.Promise.await stopped));
    Ok (names (List.rev !warned)))

let act db request =
  match request with
  | `List [ `String "visits"; `List asked ] -> visits asked
  | `List [ `String "live news"; `List steps ] -> news steps
  | `List [ `String "answer pages"; `String origin; `Bool local; token; `String settings; `String recording;
            `String mime; `Float now; `List outputs; `List replies ] ->
    let* token = or_nothing token in
    let* outputs = Masc_result_list.map text outputs in
    let* music = Radio_search_requests.scene replies `Null in
    serve db { origin; local; token; settings; recording; mime; now; outputs; music }
  | request -> Radio_newsroom_requests.act db request
