module Config = Radio_station.Config
module Database = Radio_store.Database
module Instant = Radio_store.Instant
module Json = Addon_records.Json
module Laws = Radio_web_laws
module Live = Radio_web_live
module Presenters = Radio_store.Presenters
module Public = Radio_search.Public
module Reactions = Radio_store.Reactions
module Reply = Radio_web_reply
module Requests = Radio_store.Requests
module Schedule = Radio_station.Schedule
module Server = Radio_web_server
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals
module Song = Radio_web_song
module Tally = Radio_store.Tally
module Text = Radio_station.Text
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks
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

(* -- What a page sends. -- *)

type sent = (string * Yojson.Safe.t) list

let one_of (sent : sent) name = List.assoc_opt name sent

let text_of sent name =
  match one_of sent name with
  | None | Some `Null -> Ok None
  | Some (`String text) -> Ok (Some text)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) -> Error (name ^ " must be a text")

let channel config sent =
  let* asked = text_of sent "channel" in
  Radio_web_pages.channel config asked

(* -- Looking for a song. -- *)

let searches_a_minute = 20
let most_found = 12
let usually_found = 8
let longest_words = 160
let longest_link_text = 1024

(* Strip before either limit. Only a link needs more than the words limit. *)
let searched text =
  if not (String.is_valid_utf_8 text) then Error "q is not UTF-8 text"
  else
    let text = Text.beginning ~most:longest_link_text (Json.stripped text) in
    Ok (match Track.of_link text with
      | Some _ -> text
      | None -> Text.beginning ~most:longest_words text)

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
           Result.map shown (own t (Public.offers records services ~country ~most text))))

(* -- Asking for one. -- *)

let requests_a_minute = 10
let inquiries_a_minute = 30
let somebody = "Listener"
let longest_name = 40
let longest_note = 240

let one_line name ~most text = Result.map_error (fun why -> name ^ " " ^ why) (Text.plain ~most text)

let name_of sent =
  match one_of sent "listener" with
  | Some (`String name) when not (Json.is_blank name) -> one_line "listener" ~most:longest_name name
  | Some _ | None -> Ok somebody

(* Missing query and note fields are empty. JSON null is not a string. *)
let optional_text sent key =
  match one_of sent key with
  | None -> Ok ""
  | Some (`String value) -> Ok value
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) -> Error (key ^ " must be a text")

let note_of sent =
  let* note = optional_text sent "note" in
  match Text.one_line ~tabs:true note with
  | "" -> Ok ""
  | words -> one_line "note" ~most:longest_note words

let is_a_video = function
  | Track.Video _ -> true
  | Track.Apple_song _ | Track.Spotify_song _ | Track.Soundcloud_song _ | Track.Local_file _ | Track.Vault_file _ ->
    false

(* Our page can send a video along with what was typed. *)
let video_of sent =
  let+ video = text_of sent "video" in
  match Option.bind video Track.of_link with
  | Some place when is_a_video place.id -> Some place
  | Some _ | None -> None

let picked t sent =
  let* id = theirs (text_of sent "track_id") in
  match Option.map Track.of_string id with
  | Some (Ok id) -> own t (Tracks.find t.station.records id)
  | Some (Error _) | None -> Ok None

(* A presenter's tools find the song again by this text. *)
let written_as (place : Track.place) =
  match place.id with
  | Track.Video _ | Track.Spotify_song _ | Track.Local_file _ | Track.Vault_file _ -> Track.to_string place.id
  | Track.Apple_song _ | Track.Soundcloud_song _ -> place.address

type wanted = { song : string option; query : string }

type address = Pasted of Track.place | Selected of Track.place

let longest_caption = 144

(* Keep the identifying video id in the recorded request even when a page
   also sent a display title. These limits are those of handle_request. *)
let selected_video (place : Track.place) text =
  let id = Track.to_string place.id in
  if String.equal text "" || List.compare_length_with (Text.scalars text) longest_words > 0 then Ok id
  else
    let* caption = one_line "query" ~most:longest_words text in
    if Json.contains caption ~sub:id then Ok id
    else
      let title = Json.stripped (Text.beginning ~most:longest_caption caption) in
      one_line "query" ~most:longest_words (title ^ " (" ^ id ^ ")")

let wanted t sent =
  let* known = picked t sent in
  let* video = theirs (video_of sent) in
  let* typed = theirs (optional_text sent "query") in
  let typed = Json.stripped typed in
  let pasted = Track.of_link typed in
  let footage = Option.fold pasted ~none:false ~some:(fun (place : Track.place) -> is_a_video place.id) in
  let links = Laws.link_order footage (Option.map (fun place -> Pasted place) pasted)
                (Option.map (fun place -> Selected place) video) in
  let asked = Laws.wished known links (if String.equal typed "" then None else Some typed) in
  theirs
    (match asked with
     | None -> Error "Name a song or paste its link"
     | Some (Laws.Our_song (kept : Tracks.kept)) ->
       let label = kept.about.de_artist ^ " - " ^ kept.about.de_title in
       let+ query = one_line "query" ~most:longest_words (Text.beginning ~most:longest_words label) in
       { song = Some (Track.to_string kept.id); query }
     | Some (Laws.Linked _ | Laws.Typed _) when List.compare_length_with (Text.scalars typed) longest_link_text > 0 ->
       Error "query is too long"
     | Some (Laws.Linked (Pasted place)) ->
       let+ query = one_line "query" ~most:longest_note (written_as place) in
       { song = None; query }
     | Some (Laws.Linked (Selected place)) ->
       let+ query = selected_video place typed in
       { song = None; query }
     | Some (Laws.Typed text) ->
       let+ query = one_line "query" ~most:longest_words text in
       { song = None; query })

(* -- Telling the presenter, and whoever else the cables reach. -- *)

let tell t db config (channel : Config.channel) request ~at =
  let* now = Presenters.now (Database.reading db) config channel ~at in
  let outputs = t.station.outputs () in
  let* binding = Signal.presenter_line ~outputs From_listener now.presenter in
  let about = [ "channel", `String channel.id; "request_id", `String request ] in
  let post = Signals.post db Radio_signals_laws.Listener_request
      ~key:(String.concat ":" [ "req"; channel.id; request ]) ~returns:(fun _ -> None) ~at in
  let host = Option.fold now.presenter ~none:`Null ~some:(fun presenter -> `String presenter) in
  let* told = post ~binding ~coalesce:("requests:" ^ channel.id) (about @ [ "host", host ]) () in
  if not (List.mem Signal.request_received outputs) then Ok told.wakes
  else
    (* One signal for each request. Nothing takes its place. *)
    let+ received = post ~binding:Signal.request_received about () in
    told.wakes || received.wakes

let closed_for_a_book =
  Reply.json ~status:409
    (`Assoc
      [ "error", `String "Requests are closed while the station reads a book"; "reason", `String "reading_programme" ])

let reads_a_book ({ show; _ } : Schedule.on_air) =
  match show with Some show -> show.sh_reads | None -> false

let submission_of sent =
  match one_of sent "submission_id" with
  | None -> Ok None
  | Some (`String id) -> Result.map Option.some (Requests.submission id)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) ->
    Error "submission_id must be a text"

let receipt_only sent submission =
  match one_of sent "receipt_only" with
  | None | Some (`Bool false) -> Ok false
  | Some (`Bool true) ->
    if Option.is_some submission then Ok true else Error "receipt_only requires a submission_id"
  | Some (`Assoc _ | `String _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) ->
    Error "receipt_only must be a boolean"

let ask t _ sent =
  let config = t.station.config () and at = t.station.now () in
  Reply.either
    (let* channel = theirs (channel config sent) in
     let* submission = theirs (submission_of sent) in
     let* checking = theirs (receipt_only sent submission) in
     let accepting = not checking && not (reads_a_book (Schedule.at config.zone channel (Instant.second at))) in
     if not accepting && Option.is_none submission then Error closed_for_a_book
     else
       let* listener = theirs (name_of sent) in
       let* note = theirs (note_of sent) in
       let* { song; query } = wanted t sent in
       let* added, wakes =
         own t (Database.transaction t.station.records (fun db ->
           let* added = Requests.add db ~channel:channel.id ~listener ~query ~note ?song ?submission ~accepting ~at () in
           match added with
           | Requests.Full | Requests.Closed | Requests.Submission_mismatch | Requests.Repeated _ ->
             Ok (added, false)
           | Requests.Added { id; _ } ->
             let+ wakes = tell t db config channel id ~at in
             added, wakes)) in
       if wakes then t.station.wake ();
       let receipt ~repeated (kept : Requests.kept) =
         let fields =
           [ "accepted", `Bool true; "request_id", `String kept.id; "channel", `String channel.id;
             "query", `String kept.query ] in
         let fields = if Option.is_some submission then ("repeated", `Bool repeated) :: fields else fields in
         Ok (Reply.json ~status:201 (`Assoc fields)) in
       match added with
       | Requests.Full -> Error (Reply.problem 429 Requests.full_message)
       | Requests.Closed when checking ->
         Error (Reply.json ~status:404
           (`Assoc [ "error", `String "No receipt yet for this submission";
                     "reason", `String "receipt_not_found" ]))
       | Requests.Closed -> Error closed_for_a_book
       | Requests.Submission_mismatch ->
         Error (Reply.json ~status:409
           (`Assoc [ "error", `String "This submission is for another request";
                     "reason", `String "submission_mismatch" ]))
       | Requests.Added kept -> receipt ~repeated:false kept
       | Requests.Repeated kept -> receipt ~repeated:true kept)

(* -- Pressing a button. -- *)

let clicks_a_minute = 30
let pressed = "reaction"

let kind_of sent =
  let* name = text_of sent "kind" in
  let is_it kind = Option.equal String.equal (Some (Reactions.kind_to_string kind)) name in
  Option.to_result ~none:"There is no such button" (List.find_opt is_it Reactions.kinds)

let start_of sent =
  match one_of sent "start" with
  | None | Some `Null -> Ok None
  | Some (`Int start) -> Ok (Some start)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `String _) -> Error "start must be a whole number"

let counts db ~channel ~start =
  let+ counts =
    Masc_result_list.map (fun kind ->
      let+ count = Reactions.count db ~channel ~start kind in
      Reactions.kind_to_string kind, `Int count) Reactions.kinds in
  "reactions", `Assoc counts

let react t _ sent =
  let config = t.station.config () and at = t.station.now () in
  Reply.either
    (let* channel = theirs (channel config sent) in
     let* kind = theirs (kind_of sent) in
     let* shown = theirs (start_of sent) in
     let start = (Schedule.at config.zone channel (Instant.second at)).starts and channel = channel.id in
     let counts_now = Laws.is_for_now shown start in
     let+ counts =
       own t (Database.transaction t.station.records (fun db ->
         let* () = if counts_now then Reactions.add db ~channel ~start kind else Ok () in
         counts (Database.reading db) ~channel ~start)) in
     if counts_now then Live.say t.live ~channel:(Some channel) ~category:pressed ~reason:pressed [ counts ] ~at;
     Reply.json (`Assoc [ "channel", `String channel; counts ]))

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
