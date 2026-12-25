module Config = Radio_station.Config
module Laws = Radio_web_laws
module Live = Radio_web_live
module Mode = Radio_store.Mode
module Policy = Radio_web_policy
module Reply = Radio_web_reply
module Server = Radio_web_server
module Visits = Radio_web_visits

type station = {
  config : unit -> Config.t;
  mode : unit -> (Mode.t, string) result;
  warn : string -> unit;
}

type t = {
  station : station;
  policy : Policy.t;
  live : Live.t;
  now : unit -> float;
  hear : Live.listener -> Live.heard;
  files : (string list * Reply.t) list;
  streams : Visits.t;
  tokens : Visits.t;
}

open Result.Syntax

(* -- The page itself. -- *)

let script = "application/javascript; charset=utf-8"
let page_text = "text/html; charset=utf-8"

let names =
  [ "", "index.html", page_text; "index.html", "index.html", page_text;
    "dial.css", "dial.css", "text/css; charset=utf-8"; "mark.svg", "mark.svg", "image/svg+xml" ]
  @ List.map (fun name -> name, name, script)
      [ "app.js"; "report.js"; "listening.js"; "mixer.js"; "weather.js"; "player.js" ]

(* A browser asks again each time, so nobody keeps the page of an older
   station. *)
let file (path, name, mime) =
  match Radio_web_files.read name with
  | None -> Error ("the program carries no site/" ^ name)
  | Some text ->
    let headers = [ "Content-Type", mime; "Cache-Control", "no-cache" ] in
    Ok ([ path ], { Reply.status = 200; headers; body = Whole text })

(* Seconds after which a quiet stream gets a sign of life. *)
let quiet = 15.

let nanoseconds = 1e9

let create ~clock ~mono station policy live =
  let+ files = Masc_result_list.map file names in
  let now () = Int64.to_float (Mtime.to_uint64_ns (Eio.Time.Mono.now mono)) /. nanoseconds in
  { station; policy; live; files; now; hear = (fun listener -> Live.hear clock listener ~quiet);
    streams = Visits.create (); tokens = Visits.create () }

let seconds t = t.now ()
let is_open (channel : Config.channel) = channel.air.ch_enabled

let channel (config : Config.t) given =
  match given with
  | None | Some "" -> Option.to_result ~none:"No channel is open" (List.find_opt is_open config.channels)
  | Some id ->
    let* id = Radio_station.Text.slug id in
    (match List.find_opt (fun (channel : Config.channel) -> String.equal channel.id id) config.channels with
     | None -> Error "There is no such channel"
     | Some channel when not (is_open channel) -> Error "This channel is closed"
     | Some channel -> Ok channel)

let with_mode t answer =
  match t.station.mode () with
  | Ok mode -> answer mode
  | Error why ->
    t.station.warn why;
    Reply.problem 500 "Something went wrong here"

(* -- Live news. -- *)

let event name (value : Yojson.Safe.t) = Printf.sprintf "event: %s\ndata: %s\n\n" name (Yojson.Safe.to_string value)
let cue = event "cue"
let sign_of_life = ": keepalive\n\n"

let closed channel =
  cue (`Assoc [ "channel", `String channel; "category", `String "config"; "reason", `String "channel_disabled" ])

let rec follow t listener id send =
  let heard = t.hear listener in
  let still_open = Result.is_ok (channel (t.station.config ()) (Some id)) in
  match heard with
  | Live.Over -> ()
  | Live.News _ | Live.Quiet when not still_open -> send (closed id)
  | Live.News news -> send (cue news); follow t listener id send
  | Live.Quiet -> send sign_of_life; follow t listener id send

let streams_a_minute = 30

let events t (asked : Server.asked) =
  if not (Visits.allows t.streams ~most:streams_a_minute asked.client ~now:(t.now ())) then
    Reply.problem 429 "Too many event stream connections"
  else
    match channel (t.station.config ()) (asked.query "ch") with
    | Error why -> Reply.problem 400 why
    | Ok { id; _ } ->
      with_mode t (fun mode ->
        match Live.join t.live ~channel:id ~client:asked.client with
        | Error Laws.Enough -> Reply.problem 429 "Too many concurrent streams from this client"
        | Error (Laws.Full | Laws.Welcome) -> Reply.problem 503 "Too many event subscribers"
        | Ok listener ->
          Eio.Switch.on_release asked.connection (fun () -> Live.leave t.live listener);
          let hello = event "hello" (`Assoc [ "channel", `String id; "mode", `String (Mode.to_string mode) ]) in
          { status = 200;
            headers =
              [ "Content-Type", "text/event-stream; charset=utf-8"; "Cache-Control", "no-cache, no-store, no-transform";
                "X-Accel-Buffering", "no" ];
            body = Stream (fun send -> send hello; follow t listener id send) })

(* -- Apple's player. -- *)

let tokens_a_minute = 30

let apple_token t (asked : Server.asked) =
  with_mode t (function
    | Mode.Rehearsal | Mode.Off -> Reply.nothing_here
    | Mode.Live ->
      if not (Visits.allows t.tokens ~most:tokens_a_minute asked.client ~now:(t.now ())) then
        Reply.problem 429 "rate_limited"
      else
        match Policy.apple_token t.policy with
        | None -> Reply.nothing_here
        | Some token -> Reply.json (`Assoc [ "token", `String token ]))

let page t path : Server.page =
  match path, List.assoc_opt path t.files with
  | _, Some file -> Shown (fun _ -> file)
  | [ "events" ], None -> Followed (events t)
  | [ "apple-token" ], None -> Shown (apple_token t)
  | _, None -> Nothing
