module Config = Radio_station.Config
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

let leaf name =
  String.length name > 0 && name.[0] <> '.' &&
  String.for_all (function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | '_' | '-' -> true
    | _ -> false) name

let file routes path =
  let* fields = Otoml.find_result routes (Otoml.get_array (Otoml.get_string ~strict:true)) [ path ] in
  match String.split_on_char '/' path, fields with
  | [ ""; segment ], [ name; mime ]
    when (segment = "" || leaf segment) && leaf name &&
         mime <> "" && String.for_all (fun c -> ' ' <= c && c <= '~') mime ->
    (match Radio_web_files.read name with
     | None -> Error ("the program carries no site/" ^ name)
     | Some text ->
       let headers = [ "Content-Type", mime; "Cache-Control", "no-cache" ] in
       Ok ([ segment ], { Reply.status = 200; headers; body = Whole text }))
  | _ -> Error ("Invalid public radio route " ^ path)

(* Seconds after which a quiet stream gets a sign of life. *)
let quiet = 15.

let create ~clock ~mono station policy live =
  let* routes = Otoml.Parser.from_string_result Radio_data.Site_routes.text in
  let* paths = Otoml.list_table_keys_result routes in
  let* () = if List.mem "/" paths then Ok () else Error "Missing radio front page" in
  let+ files = Masc_result_list.map (file routes) paths in
  { station; policy; live; files; now = (fun () -> Visits.seconds mono);
    hear = (fun listener -> Live.hear clock listener ~quiet); streams = Visits.create (); tokens = Visits.create () }

let is_open (channel : Config.channel) = channel.air.ch_enabled

let channel ?(playlist = false) (config : Config.t) given =
  match given with
  | None | Some "" -> Option.to_result ~none:"No channel is open" (List.find_opt is_open config.channels)
  | Some id ->
    let* id = Radio_station.Text.slug id in
    (match List.find_opt (fun (channel : Config.channel) -> String.equal channel.id id) config.channels with
     | None -> Error "There is no such channel"
     | Some channel when not (Radio_web_laws.may_read playlist (is_open channel)) -> Error "This channel is closed"
     | Some channel -> Ok channel)

let with_mode t answer = Reply.either (Result.map answer (Reply.own ~warn:t.station.warn (t.station.mode ())))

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
        | Error Live.Client_full -> Reply.problem 429 "Too many concurrent streams from this client"
        | Error Live.Station_full -> Reply.problem 503 "Too many event subscribers"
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
