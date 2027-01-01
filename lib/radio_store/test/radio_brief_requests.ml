(* The part of radio-store-driver that addons/tests/test_radio_briefs_in_ocaml.py
   asks. The station draws the edition of each request to an editor, so nobody
   knows a revision in advance: an edit names the one that was read last. *)

module Briefs = Radio_store.Briefs
module Commissions = Radio_store.Commissions
module Config = Radio_station.Config
module Database = Radio_store.Database
module Date = Radio_store.Date
module Excerpt = Radio_store.Excerpt
module Json = Addon_records.Json
module Laws = Radio_briefs_laws
module Research = Radio_store.Research
module Schedule = Radio_station.Schedule

let ( let* ) = Result.bind
let nothing = Radio_shift_requests.nothing
let or_null = Radio_shift_requests.or_null
let or_nothing = Radio_shift_requests.or_nothing
let instant_or_nothing = Radio_shift_requests.instant_or_nothing
let returns = Radio_signal_requests.returns
let text value = `String value

(* -- What a request names. -- *)

let slot (station : Config.t) = function
  | `List [ `String channel; `Int start; `String host; booking ] ->
    let* booking = or_nothing booking in
    let* there =
      Option.to_result ~none:"no such channel"
        (List.find_opt (fun (one : Config.channel) -> String.equal one.id channel) station.channels) in
    (match Schedule.at station.zone there start with
     | { show = Some programme; starts; ends } when starts = start ->
       Briefs.slot station ~channel { programme; first = starts; past = ends } ~host ~booking
     | { show = Some _ | None; _ } -> Error "no programme starts then")
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "not a slot"

let desk station = function
  | `List [ place; `String editor; `String binding ] ->
    Result.map (fun slot -> { Commissions.slot; editor; binding }) (slot station place)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "not a desk"

let desk_or_nothing station = function
  | `Null -> Ok None
  | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as named ->
    Result.map Option.some (desk station named)

let coming station = function
  | `List [ `String channel; `List desks ] ->
    Result.map (fun desks -> channel, desks) (Masc_result_list.map (desk_or_nothing station) desks)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "not a channel"

let day (station : Config.t) = function
  | `List [ `String channel; `String editor; `Int first; `Int past ] ->
    Commissions.day station.zone ~channel ~editor ~first ~past
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "not a day"

let slots station = Masc_result_list.map (slot station)

let number_or_nothing = function
  | `Int number -> Ok (Some number)
  | `Null -> Ok None
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `String _ -> Error "a whole number or nothing"

(* -- What it answers. -- *)

let window ({ broadcast_month; archive_month; years_ago } : Research.window) =
  `Assoc
    [ "broadcast_month", text broadcast_month; "archive_month", text archive_month; "years_ago", `Int years_ago ]

let excerpt_said slot note excerpt = match Excerpt.to_json excerpt with
  | `Assoc fields -> Result.map (fun id -> `Assoc (fields @ [ "id", text id ])) (Briefs.excerpt_id slot note excerpt)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "an excerpt is an object"

let note_said rights slot (note : Briefs.note) =
  let* excerpt = match note.excerpt with
    | Some excerpt when Excerpt.still_allowed rights excerpt -> excerpt_said slot note excerpt
    | Some _ | None -> Ok `Null in
  Ok
    (`Assoc
       [ "author", text note.author; "prepared_at", `Float note.written_at; "body", text note.words;
         "story_after_songs", `Int note.songs_first; "music_research", or_null Research.to_json note.research;
         "excerpt", excerpt ])

let asked db = function
  | None -> Ok None
  | Some desk -> Commissions.asked db desk

let view db (station : Config.t) rights slot desk (notes : Briefs.notes) ~years_ago =
  let* asked = asked db desk in
  let* revision = Briefs.revision db slot notes asked in
  let* months = Briefs.window station.zone slot notes ~years_ago in
  let* note = match notes.now with
    | None -> Ok `Null
    | Some note -> note_said rights slot note in
  Ok
    ( revision,
      `Assoc
        [ "revision", text revision;
          "editor", or_null text (Option.map (fun ({ editor; _ } : Briefs.asked) -> editor) asked);
          "end", `Int slot.Briefs.past; "window", window months; "note", note ] )

(* The revisions that were read, by their channel and hour. *)
let read : (string * int, string) Hashtbl.t = Hashtbl.create 16

let excerpt_refused = function
  | Excerpt.Unreadable reason -> "unreadable: " ^ reason
  | Excerpt.Not_a_passage | Excerpt.Not_published_yet -> "invalid_excerpt"
  | Excerpt.Not_an_article _ | Excerpt.Only_one_source -> "invalid_reference"
  | Excerpt.Unknown_publisher -> "unknown_publisher"
  | Excerpt.On_another_channel -> "unconfirmed_channel"

let passage rights ~today asked ~channel =
  Result.map_error excerpt_refused
    (Result.bind (Excerpt.request rights ~today asked) (Excerpt.confirmed ~channel))

let refused = function
  | Briefs.Not_done reason -> "invalid_input: " ^ reason
  | Briefs.Changed_meanwhile -> "stale_brief"
  | Briefs.Of_another_month -> "wrong_chart_month"
  | Briefs.Guests_wait_for_no_song -> "invalid_input"
  | Briefs.Not_saved Laws.Nothing_to_withdraw -> "no_brief"
  | Briefs.Not_saved Laws.Not_the_editor -> "no_music_assignment"
  | Briefs.Not_saved Laws.Needs_a_mark -> "missing_music_check"

let field name fields = Option.value (List.assoc_opt name fields) ~default:`Null

let sources fields ~years_ago = match List.assoc_opt "music_sources" fields with
  | None -> Ok Briefs.Unchanged
  | Some said ->
    let* sources = Research.sources said in
    let* check = match List.assoc_opt "music_check" fields with
      | None -> Ok None
      | Some said -> Result.map Option.some (Research.check said) in
    Ok (match sources with
      | None -> Briefs.Called_off
      | Some sources -> Briefs.New { sources; check; years_ago })

let edit rights ~today = function
  | `Null -> Ok Briefs.Take_back
  | `Assoc fields ->
    let* words = Radio_shift_requests.text (field "body" fields) in
    let* songs_first = number_or_nothing (field "story_after_songs" fields) in
    let* years_ago = number_or_nothing (field "years_ago" fields) in
    let* sources = sources fields ~years_ago in
    let* channel = or_nothing (field "channel" fields) in
    let* excerpt = match List.assoc_opt "excerpt" fields with
      | None -> Ok None
      | Some asked -> Result.map Option.some (passage rights ~today asked ~channel) in
    Ok (Briefs.Write { words; songs_first; sources; excerpt })
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ -> Error "not an edit"

let entry = function
  | Commissions.Prepared -> `Assoc [ "status", text "prepared" ]
  | Commissions.Withdrawn -> `Assoc [ "status", text "withdrawn" ]
  | Commissions.Missing edition -> `Assoc [ "status", text "missing"; "edition", text edition ]

(* The newest call but so many of its kind, with other fields. *)
let call db reason nth changes =
  let read row =
    let* binding = Addon_database.text_at row 0 in
    let* payload = Result.bind (Addon_database.text_at row 1) Json.of_string in
    match payload with
    | `Assoc fields -> Ok (binding, fields)
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "a payload is an object" in
  let* found =
    Database.rows db
      "SELECT binding, payload_json FROM signals WHERE json_extract(payload_json, '$.reason') = ? \
       ORDER BY rowid DESC LIMIT 1 OFFSET ?" [ Addon_database.text reason; Addon_database.number nth ] read in
  let* binding, fields = Option.to_result (List.nth_opt found 0) ~none:"no such call" in
  Ok (binding, List.map (fun (name, value) -> name, Option.value (List.assoc_opt name changes) ~default:value) fields)

(* -- Requests. -- *)

let requests_kept db =
  let* written = Database.meta db "music_assignments" in
  Json.of_string (Option.value written ~default:"{}")

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "brief"; `String file; `String sources; place; now; years_ago ] ->
    let* station = Config.load file in
    let* rights = Excerpt.rights ~file:sources in
    let* slot = slot station place in
    let* desk = desk_or_nothing station now in
    let* years_ago = number_or_nothing years_ago in
    let* notes = Briefs.notes db slot in
    let* revision, said = view db station rights slot desk notes ~years_ago in
    Hashtbl.replace read (slot.channel, slot.start) revision;
    Ok said
  | `List [ `String "edit"; `String file; `String rights; place; now; author; said; `Float at ] ->
    let* station = Config.load file in
    let* rights = Excerpt.rights ~file:rights in
    let* slot = slot station place in
    let* desk = desk_or_nothing station now in
    let* author = or_nothing author in
    let* today = Date.at station.zone (int_of_float at) in
    let* edit = edit rights ~today said in
    let revision = Option.value (Hashtbl.find_opt read (slot.channel, slot.start)) ~default:"nothing was read" in
    let* asked = asked db desk in
    (match Database.transaction db (fun db ->
       Ok (Briefs.save db station.zone slot ~asked ~author ~revision edit ~at)) with
     | Error reason -> Error reason
     | Ok (Error why) -> Error (refused why)
     | Ok (Ok notes) -> Result.map snd (view db station rights slot desk notes ~years_ago:None))
  | `List [ `String "ask editors"; `String file; `List channels; `Assoc wired; `Float at ] ->
    let* station = Config.load file in
    let* lineup = Masc_result_list.map (coming station) channels in
    let* () =
      Database.transaction db (fun db -> Commissions.ask_editors db lineup ~returns:(returns wired) ~at) in
    requests_kept db
  | `List [ `String "still asks"; `String file; now; `Int nth; `Assoc changes; other ] ->
    let* station = Config.load file in
    let* desk = desk_or_nothing station now in
    let* other = or_nothing other in
    let* binding, payload = call db "music_research" nth changes in
    Result.map (fun right -> `Bool right)
      (Commissions.still_asks db desk ~binding:(Option.value other ~default:binding) payload)
  | `List [ `String "begin day"; `Int first ] ->
    nothing (Database.transaction db (fun db -> Commissions.begin_day db first))
  | `List [ `String "plan"; `String file; coming; heartbeat; `List shows ] ->
    let* station = Config.load file in
    let* day = day station coming in
    let* heartbeat = instant_or_nothing heartbeat in
    let* shows = slots station shows in
    let* ahead = Commissions.is_ahead db day ~heartbeat in
    if not ahead then Ok `Null
    else
      let* entries = Masc_result_list.map (Commissions.entry db day) shows in
      Ok (`Assoc [ "id", text day.id; "shows", `List (List.map entry entries) ])
  | `List [ `String "ask for plan"; `String file; coming; heartbeat; `String binding; `List shows; `Assoc wired;
            `Float at ] ->
    let* station = Config.load file in
    let* day = day station coming in
    let* heartbeat = instant_or_nothing heartbeat in
    let* shows = slots station shows in
    nothing
      (Database.transaction db (fun db ->
         let* ahead = Commissions.is_ahead (Database.reading db) day ~heartbeat in
         if ahead then Commissions.ask_for_plan db day ~binding shows ~returns:(returns wired) ~at else Ok ()))
  | `List [ `String "plan still asked"; `String file; coming; heartbeat; `List shows; `Int nth; `Assoc changes ] ->
    let* station = Config.load file in
    let* day = day station coming in
    let* heartbeat = instant_or_nothing heartbeat in
    let* shows = slots station shows in
    let* _, payload = call db "day_plan" nth changes in
    let* ahead = Commissions.is_ahead db day ~heartbeat in
    let* asked = Commissions.plan_still_asked db day shows payload in
    Ok (`Bool (ahead && asked))
  | `List [ `String "sources"; said ] ->
    let window : Research.window = { broadcast_month = "2026-12"; archive_month = "2006-12"; years_ago = 20 } in
    let kept sources = Research.to_json { author = "x"; prepared_at = 0.0; window; sources; check = None } in
    Result.map (or_null kept) (Research.sources said)
  | `List [ `String "passage"; `String rights; `String today; said; channel ] ->
    let* rights = Excerpt.rights ~file:rights in
    let* today = Date.of_string today in
    let* channel = or_nothing channel in
    Result.map Excerpt.to_json (passage rights ~today said ~channel)
  | `List [ `String "rights"; `String file ] ->
    let* rights = Excerpt.rights ~file in
    let publisher (host, ({ channel_url; credit } : Excerpt.publisher)) =
      host, `Assoc [ "channel_url", text channel_url; "credit", text credit ] in
    Ok (`List [ `Assoc (List.map publisher rights.publishers); `Bool rights.for_listeners ])
  | request -> Radio_edit_requests.act db request
