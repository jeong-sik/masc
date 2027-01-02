module Config = Radio_station.Config
module Database = Radio_store.Database
module Json = Addon_records.Json
module Laws = Radio_web_laws
module Live = Radio_web_live
module Public = Radio_search.Public
module Reply = Radio_web_reply
module Server = Radio_web_server
module Submissions = Radio_web_submissions
module Song = Radio_web_song
module Tally = Radio_store.Tally
module Text = Radio_station.Text
module Track = Radio_station.Track
module Visits = Radio_web_visits

type station = {
  records : Database.t;
  services : Radio_search.Services.t;
  config : unit -> Config.t;
  outputs : unit -> string list;
  wake : unit -> unit;
  now : unit -> float;
  warn : string -> unit;
}

type t = {
  station : station;
  live : Live.t;
  seconds : unit -> float;
  searches : Visits.t;
  requests : Visits.t;
  receipts : Visits.t;
  clicks : Visits.t;
  reports : Visits.t;
  pages : Visits.t;
  notes : Radio_store.Notes.t option;
  pictures : Radio_web_pictures.t;
  searching : Eio.Semaphore.t;
  tally : Tally.t;
}

open Result.Syntax

(* So many listeners' searches ask the music services at once. *)
let most_searching = 2

let create ?notes ~mono station live =
  let pictures = Radio_web_pictures.create ~mono ~now:station.now ~warn:station.warn notes in
  { station; live; notes; pictures; pages = Visits.create ();
    seconds = (fun () -> Visits.seconds mono); searches = Visits.create ();
    requests = Visits.create (); receipts = Visits.create (); clicks = Visits.create (); reports = Visits.create ();
    searching = Eio.Semaphore.make most_searching;
    tally = Tally.create station.records ~config:station.config ~now:station.now }

let tally t = t.tally

let allows t visits ~most (asked : Server.asked) = Visits.allows visits ~most asked.client ~now:(t.seconds ())

(* What went wrong here, and what the listener did wrong. *)
let own t result = Reply.own ~warn:t.station.warn result
let theirs result = Result.map_error (Reply.problem 400) result

(* -- Looking for a song. -- *)

let searches_a_minute = 20
let most_found = 12
let usually_found = 8

(* Strip before either limit. Only a link needs more than the words limit. *)
let searched text =
  if not (String.is_valid_utf_8 text) then Error "q is not UTF-8 text"
  else
    let text = Text.beginning ~most:Submissions.longest_link_text (Json.stripped text) in
    Ok (match Track.of_link text with
      | Some _ -> text
      | None -> Text.beginning ~most:Submissions.longest_words text)

let shown ({ offers; unanswered } : Public.offers) =
  match offers, unanswered with
  | [], _ :: _ -> Reply.problem 503 "A music service did not answer"
  | _, _ -> Reply.json (`Assoc [ "items", `List (List.map Song.offer offers) ])

let discover t (asked : Server.asked) =
  if not (allows t t.searches ~most:searches_a_minute asked) then Reply.problem 429 "Too many discovery requests"
  else
    Reply.either
      (let* text = theirs (searched (Option.value (asked.query "q") ~default:"")) in
       let count = Radio_web_query.count (asked.query "limit") in
       match Laws.discover usually_found most_found (String.equal text "") count with
       | Laws.No_search -> Ok (shown { offers = []; unanswered = [] })
       | Laws.Bad_limit -> Error (Reply.problem 400 "Invalid limit")
       | Laws.Search_for most ->
         let { records; services; config; _ } = t.station in
         let country = (config ()).country in
         Eio.Semaphore.acquire t.searching;
         Fun.protect ~finally:(fun () -> Eio.Semaphore.release t.searching) (fun () ->
           Result.map shown (own t (Public.offers records (Online services) ~country ~most text))))

(* -- Asking for one. -- *)

let requests_a_minute = 10
let inquiries_a_minute = 30
let clicks_a_minute = 30

let ask t _ sent =
  let { records; config; now; warn; outputs; wake; _ } = t.station in
  let load _ = Ok (config ()) in
  let response = Submissions.submit records ~now ~load ~warn ~outputs sent in
  Option.iter wake response.notify;
  Reply.json ~status:response.status response.body

let react t _ sent =
  let { records; config; now; warn; _ } = t.station in
  let load _ = Ok (config ()) in
  let response = Submissions.react records ~now ~load ~warn sent in
  Option.iter (fun (click : Submissions.reaction) ->
    Live.say t.live ~channel:(Some click.channel) ~category:"reaction" ~reason:"reaction"
      [ "reactions", click.counts ] ~at:click.at) response.notify;
  Reply.json ~status:response.status response.body

(* -- Saying that the page plays. -- *)

(* Every page of a home or an office can come from one address. *)
let reports_a_minute (limits : Config.listener_limits) = 2 * limits.tabs

let record tally body =
  let channel config name =
    let+ (channel : Config.channel) = Radio_web_pages.channel config (Some name) in
    channel.id in
  Tally.report tally ~channel body

let report t _ sent =
  Reply.either
    (let+ counted = own t (record t.tally (`Assoc sent)) in
     match counted with
     | Tally.Recorded -> Reply.done_
     | Tally.Full -> Reply.problem 503 "Listener count is full"
     | Tally.Off -> Reply.nothing_here
     | Tally.Bad_report why -> Reply.problem 400 why)

let pages_a_minute = 30

let page t path : Server.page =
  match path with
  | [ "playlist" ] ->
    Shown (fun asked ->
      Radio_web_history.playlist ?notes:t.notes t.station.records (t.station.config ())
        ~now:(t.station.now ()) ~warn:t.station.warn asked)
  | [ "notes"; segment ] when Result.is_ok (Text.sha256 segment) ->
    Shown (fun asked ->
      if not (allows t t.pages ~most:pages_a_minute asked) then Reply.problem 429 "Slow down"
      else Radio_web_history.notes ?shelf:t.notes t.station.records t.station.config
          ~now:t.station.now ~warn:t.station.warn segment)
  | "notes" :: "pictures" :: _ -> Radio_web_pictures.page t.pictures path
  | [ "scripts" ] ->
    Shown (fun asked -> Radio_web_history.scripts t.station.records (t.station.config ()) ~warn:t.station.warn asked)
  | [ "discover" ] -> Shown (discover t)
  | [ "request" ] -> Changed { allows = allows t t.requests ~most:requests_a_minute; take = ask t }
  | [ "request"; "status" ] ->
    Changed
      { allows = allows t t.receipts ~most:inquiries_a_minute;
        take = (fun _ sent ->
          Radio_web_history.request_status t.station.records (t.station.config ()) ~warn:t.station.warn sent) }
  | [ "react" ] -> Changed { allows = allows t t.clicks ~most:clicks_a_minute; take = react t }
  | [ "listening" ] ->
    (match (t.station.config ()).listener_counts with
     | None -> Nothing
     | Some limits -> Changed { allows = allows t t.reports ~most:(reports_a_minute limits); take = report t })
  | _ -> Nothing
