module Json = Addon_records.Json
module Story = Radio_store_story
module Track = Radio_station.Track

open Result.Syntax

type recording = {
  track : Track.t;
  artist : string;
  title : string;
  seconds : int;
}

let of_track (row : Radio_store_tracks.kept) =
  { track = row.id; artist = row.about.de_artist; title = row.about.de_title; seconds = row.about.de_seconds }

let matches (row : Radio_store_tracks.kept) (copy : recording) =
  (* Both id parsers check the source. A catalogue edit must not
     change the identity of an already submitted recording. *)
  of_track row = copy

let in_catalog db (recording : recording) =
  let+ song = Radio_store_tracks.find db recording.track in
  match song with
  | Some row when matches row recording -> Some row
  | Some _ | None -> None

type reflection = {
  heard : string;
  observation : string;
  change : string;
}

type checked = {
  publisher : string;
  checked_on : string;
  url : string;
  fact : string;
}

type report = {
  publisher : string;
  published_on : string;
  url : string;
  fact : string;
}

type proposal = {
  edition : string;
  curator : string;
}

type offer = {
  proposals : proposal list;
  deadline : int;
}

type song = {
  recording : recording;
  listen_for : string option;
  station_music : bool option;
  offer : offer option;
}

type invitation = {
  guest : string;
  question : string option;
}

type presenter = {
  song : song option;
  follows : string option;
  request : string option;
  thread : string option;
  invites : invitation option;
  report : report option;
  checked : checked list;
  excerpt : string option;
  continues : string option;
  repeats : string option;
}

type aside = {
  says : string;
  at_ms : int;
}

type answer = {
  ask : string;
  in_thread : string;
  callout : string option;
  aside : aside option;
  shared : bool;
  sources : string list;
}

type origin =
  | Of_the_desk of { id : string; edition : string option }
  | Private of { created_at : float }

type story = {
  origin : origin;
  channel : string;
  title : string;
  kind : Radio_news_laws.kind;
  author : string;
  priority : int;
}

type t =
  | Presents of { words : string; reflection : reflection option; note : string option; about : presenter }
  | Answers of { words : string option; reflection : reflection option; note : string option; about : answer }
  | Reads of { words : string; note : string option; story : story }

let words = function
  | Presents { words; _ } | Reads { words; _ } -> Some words
  | Answers { words; _ } -> words

let note = function
  | Presents { note; _ } | Answers { note; _ } | Reads { note; _ } -> note

let presenter = function
  | Presents { about; _ } -> Some about
  | Answers _ | Reads _ -> None

let of_presenter read copy = Option.bind (presenter copy) read
let song = of_presenter (fun about -> about.song)
let request = of_presenter (fun about -> about.request)
let follows = of_presenter (fun about -> about.follows)
let report = of_presenter (fun about -> about.report)
let cites about = Option.is_some about.report || not (List.is_empty about.checked)

let sources copy =
  let once urls url = if List.mem url urls then urls else url :: urls in
  match presenter copy with
  | None -> []
  | Some about ->
    Option.to_list (Option.map (fun (report : report) -> report.url) about.report)
    @ List.map (fun (source : checked) -> source.url) about.checked
    |> List.fold_left once [] |> List.rev

let excerpt = of_presenter (fun about -> about.excerpt)

let guest = of_presenter (fun about -> about.invites)

let thread = function
  | Presents { about; _ } -> about.thread
  | Answers { about; _ } -> Some about.in_thread
  | Reads _ -> None

let invitation copy =
  match thread copy, guest copy with
  | Some thread, Some invitation -> Some (thread, invitation)
  | None, _ | _, None -> None

let story = function
  | Reads { story; _ } -> Some story
  | Presents _ | Answers _ -> None

let desk_story copy =
  Option.bind (story copy) (fun story ->
      match story.origin with
      | Of_the_desk { id; _ } -> Some id
      | Private _ -> None)

(* -- As the station writes it. A key that a script does not use is there with
   null, or not there at all, as store.py has it. -- *)

let text value = `String value
let or_null write = Option.fold ~none:`Null ~some:write
let if_there key write = Option.fold ~none:[] ~some:(fun value -> [ key, write value ])

let recording_json { track; artist; title; seconds } =
  `Assoc
    [ "id", text (Track.to_string track); "source", text (Track.source_to_string (Track.source track));
      "artist", text artist; "title", text title; "seconds", `Int seconds ]

let reflection_json { heard; observation; change } =
  `Assoc [ "voice_segment_id", text heard; "observation", text observation; "change", text change ]

let report_to_json { publisher; published_on; url; fact } =
  `Assoc [ "publisher", text publisher; "published_on", text published_on; "url", text url; "fact", text fact ]

let checked_to_json ({ publisher; checked_on; url; fact } : checked) =
  `Assoc [ "publisher", text publisher; "checked_on", text checked_on; "url", text url; "fact", text fact ]

let references about =
  if_there "panel_report" report_to_json about.report
  @ (match about.checked with
     | [] -> []
     | sources -> [ "script_sources", `List (List.map checked_to_json sources) ])

let offer_json { proposals; deadline } =
  let proposal { edition; curator } = `Assoc [ "edition", text edition; "curator", text curator ] in
  `Assoc [ "proposals", `List (List.map proposal proposals); "deadline", `Int deadline ]

let private_note note = if_there "break_note" text note

let presents words reflection note about =
  let of_song read = Option.map read about.song in
  let of_song_or_nothing read = Option.bind about.song read in
  let invited read = Option.bind about.invites read in
  [ "text", text words;
    "track_id", or_null text (of_song (fun song -> Track.to_string song.recording.track));
    "listen_for", or_null text (of_song_or_nothing (fun song -> song.listen_for));
    "ask_guest", or_null text (invited (fun { guest; _ } -> Some guest));
    "question", or_null text (invited (fun { question; _ } -> question));
    "thread_id", or_null text about.thread; "request_id", or_null text about.request ]
  @ references about
  @ if_there "allow_station_music" (fun may -> `Bool may) (of_song_or_nothing (fun song -> song.station_music))
  @ private_note note
  @ if_there "self_review" reflection_json reflection
  @ if_there "excerpt_id" text about.excerpt
  @ if_there "previous_segment_id" text about.follows
  @ if_there "music_offer" offer_json (of_song_or_nothing (fun song -> song.offer))
  @ if_there "repeat_of_ask_id" text about.repeats
  @ [ "recording", or_null recording_json (of_song (fun song -> song.recording)) ]
  @ if_there "panel_reply_id" text about.continues

let without keys = List.map (fun key -> key, `Null) keys

let answers words reflection note about =
  let aside { says; at_ms } = `Assoc [ "text", text says; "at_ms", `Int at_ms ] in
  if_there "text" text words
  @ without [ "track_id"; "recording"; "listen_for"; "ask_guest"; "request_id" ]
  @ [ "thread_id", text about.in_thread ]
  @ private_note note
  @ if_there "self_review" reflection_json reflection
  @ [ "panel_reply",
      `Assoc
        [ "ask_id", text about.ask; "callout_guest", or_null text about.callout;
          "backchannel", or_null aside about.aside; "share_for_review", `Bool about.shared;
          "sources", `List (List.map text about.sources) ] ]

let reads words note story =
  let id, more = match story.origin with
    | Of_the_desk { id; edition } -> [ "id", text id ], if_there "edition" text edition
    | Private { created_at } -> [], [ "created_at", `Float created_at ] in
  (("text", text words) :: without [ "track_id"; "listen_for"; "request_id"; "ask_guest"; "question" ])
  @ [ "newsroom",
      `Assoc
        (id
         @ [ "channel", text story.channel; "title", text story.title; "kind", text (Story.kind_to_string story.kind);
             "author", text story.author; "priority", `Int story.priority ]
         @ more);
      "recording", `Null ]
  @ private_note note

let to_json = function
  | Presents { words; reflection; note; about } -> `Assoc (presents words reflection note about)
  | Answers { words; reflection; note; about } -> `Assoc (answers words reflection note about)
  | Reads { words; note; story } -> `Assoc (reads words note story)

let written copy =
  Result.map_error Json.describe
    (Json.dumps ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false (to_json copy))

(* -- Read back. -- *)

open Radio_store_fields

let recording_of fields =
  let* track = Result.bind (need as_text "id" fields) Track.of_string in
  let* source = need as_text "source" fields in
  let* artist = need as_text "artist" fields in
  let* title = need as_text "title" fields in
  let* seconds = need as_whole "seconds" fields in
  if String.equal source (Track.source_to_string (Track.source track)) then Ok { track; artist; title; seconds }
  else refused "source" "that of the song"

let reflection_of fields =
  let* heard = need as_text "voice_segment_id" fields in
  let* observation = need as_text "observation" fields in
  let* change = need as_text "change" fields in
  Ok { heard; observation; change }

let references_of fields =
  let entry date make row =
    let* () = only [ "publisher"; date; "url"; "fact" ] row in
    let* publisher = need as_text "publisher" row in
    let* stamp = need as_text date row in
    let* url = need as_text "url" row in
    let+ fact = need as_text "fact" row in
    make publisher stamp url fact in
  let published = entry "published_on" (fun publisher published_on url fact ->
      ({ publisher; published_on; url; fact } : report)) in
  let privately = entry "checked_on" (fun publisher checked_on url fact ->
      ({ publisher; checked_on; url; fact } : checked)) in
  let given read key =
    if List.mem_assoc key fields then Result.map Option.some (need read key fields) else Ok None in
  let* report = given (as_object published) "panel_report" in
  let+ checked = given (as_list (as_object privately)) "script_sources" in
  report, checked

let offer_of fields =
  let proposal fields =
    let* edition = need as_text "edition" fields in
    let* curator = need as_text "curator" fields in
    Ok { edition; curator } in
  let* proposals = need (as_list (as_object proposal)) "proposals" fields in
  let* deadline = need as_whole "deadline" fields in
  Ok { proposals; deadline }

let offer_of_json = as_object offer_of "music_offer"

let of_a_song = [ "track_id"; "listen_for"; "allow_station_music"; "music_offer" ]

let song_of (fields : fields) =
  let* recording = may (as_object recording_of) "recording" fields in
  match recording with
  | None ->
    let said key = match List.assoc_opt key fields with None | Some `Null -> false | Some _ -> true in
    (match List.find_opt said of_a_song with
     | Some key -> refused key "with a song"
     | None -> Ok None)
  | Some recording ->
    let* track = need as_text "track_id" fields in
    let* listen_for = may as_text "listen_for" fields in
    let* station_music = may as_choice "allow_station_music" fields in
    let* offer = may (as_object offer_of) "music_offer" fields in
    if String.equal track (Track.to_string recording.track) then
      Ok (Some { recording; listen_for; station_music; offer })
    else refused "track_id" "that of the recording"

let invites_of fields =
  let* guest = may as_text "ask_guest" fields in
  let* question = may as_text "question" fields in
  match guest, question with
  | Some guest, question -> Ok (Some { guest; question })
  | None, None -> Ok None
  | None, Some _ -> refused "question" "for a guest"

let note_of fields = may as_text "break_note" fields

let presenter_of fields =
  let* words = need as_text "text" fields in
  let* note = note_of fields in
  let* reflection = may (as_object reflection_of) "self_review" fields in
  let* song = song_of fields in
  let* follows = may as_text "previous_segment_id" fields in
  let* request = may as_text "request_id" fields in
  let* thread = may as_text "thread_id" fields in
  let* invites = invites_of fields in
  let* report, checked = references_of fields in
  let* excerpt = may as_text "excerpt_id" fields in
  let* continues = may as_text "panel_reply_id" fields in
  let* repeats = may as_text "repeat_of_ask_id" fields in
  Ok (Presents
        { words; reflection; note;
          about = { song; follows; request; thread; invites; report; checked = Option.value checked ~default:[];
                  excerpt; continues; repeats } })

let aside_of fields =
  let* says = need as_text "text" fields in
  let+ at_ms = need as_whole "at_ms" fields in
  { says; at_ms }

let answer_of fields reply =
  let* words = may as_text "text" fields in
  let* note = note_of fields in
  let* reflection = may (as_object reflection_of) "self_review" fields in
  let* in_thread = need as_text "thread_id" fields in
  let* ask = need as_text "ask_id" reply in
  let* callout = may as_text "callout_guest" reply in
  let* aside = may (as_object aside_of) "backchannel" reply in
  let* shared = need as_choice "share_for_review" reply in
  let* sources = need (as_list as_text) "sources" reply in
  Ok (Answers { words; reflection; note; about = { ask; in_thread; callout; aside; shared; sources } })

let as_kind key value =
  let* name = as_text key value in
  match List.find_opt (fun kind -> String.equal (Story.kind_to_string kind) name) Story.kinds with
  | Some kind -> Ok kind
  | None -> refused key "one of a story"

let story_of fields newsroom =
  let* words = need as_text "text" fields in
  let* note = note_of fields in
  let* id = may as_text "id" newsroom in
  let* origin = match id with
    | Some id -> Result.map (fun edition -> Of_the_desk { id; edition }) (may as_text "edition" newsroom)
    | None -> Result.map (fun created_at -> Private { created_at }) (need as_real "created_at" newsroom) in
  let* channel = need as_text "channel" newsroom in
  let* title = need as_text "title" newsroom in
  let* kind = need as_kind "kind" newsroom in
  let* author = need as_text "author" newsroom in
  let* priority = need as_whole "priority" newsroom in
  Ok (Reads { words; note; story = { origin; channel; title; kind; author; priority } })

let of_json : Yojson.Safe.t -> (t, string) result = function
  | `Assoc fields ->
    (match List.assoc_opt "panel_reply" fields, List.assoc_opt "newsroom" fields with
     | None, None -> presenter_of fields
     | (Some _, None | None, Some _) when List.mem_assoc "script_sources" fields ->
       Error "Only a presenter can supply private sources"
     | Some reply, None -> as_object (answer_of fields) "panel_reply" reply
     | None, Some newsroom -> as_object (story_of fields) "newsroom" newsroom
     | Some _, Some _ -> refused "panel_reply" "a story of the newsroom")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "a script is not an object"

let of_string written = Result.bind (Json.of_string written) of_json
