module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Document = Radio_station.Document
module Excerpt = Radio_store_excerpt
module Json = Addon_records.Json
module Laws = Radio_briefs_laws
module Research = Radio_store_research
module Schedule = Radio_station.Schedule
module Text = Radio_station.Text

let ( let* ) = Result.bind
let digest = Radio_store_signal.digest

(* -- The programme. -- *)

type slot = { channel : string; start : int; past : int; name : string; alone : bool }

let or_null = Option.fold ~none:`Null ~some:(fun value -> `String value)

(* The panel's sources are reviewed more strictly from one day to the next. That is
   no other programme. *)
let not_in_its_name = "review_panel_sources"

let slot (station : Config.t) ~channel (on : Schedule.occurrence) ~host ~booking =
  let programme =
    List.remove_assoc not_in_its_name (Document.for_a_presenter station on.programme ~first:on.first ~past:on.past) in
  let* name =
    digest
      [ `String "radio-brief-v1"; `String channel; `Assoc programme; `String station.language; `String host;
        or_null booking ] in
  Ok { channel; start = on.first; past = on.past; name; alone = List.is_empty on.programme.sh_panel }

(* -- Notes. -- *)

type note = {
  number : int;
  author : string;
  written_at : float;
  words : string;
  songs_first : int;
  research : Research.t option;
  excerpt : Excerpt.t option;
}

type notes = { last : int; now : note option }

let place slot = [ Db.text slot.channel; Db.number slot.start ]
let still_working = "working"

let version row =
  let* vr_for = Db.text_at row 0 in
  let* vr_number = Db.number_at row 1 in
  let* written = Db.number_at row 2 in
  let* has_research = Db.number_at row 3 in
  let* state = Db.text_or_null_at row 4 in
  let* called_off = Db.number_at row 5 in
  let vr_research =
    if called_off <> 0 then Laws.Called_off
    else if has_research = 0 then Laws.Nothing_yet
    else if state = Some still_working then Laws.Working
    else Laws.Ready in
  Ok { Laws.vr_for; vr_number; vr_written = written <> 0; vr_research }

let versions db slot =
  Database.rows db
    "SELECT programme, version, body IS NOT NULL, music_research_json IS NOT NULL, \
     json_extract(music_research_json, '$.check.state'), research_cancelled FROM programme_briefs \
     WHERE channel = ? AND slot_start = ? ORDER BY version DESC" (place slot) version

let read_with what of_json = function
  | None -> Ok None
  | Some written ->
    let read = Result.bind (Json.of_string written) of_json in
    Result.map_error (fun reason -> Printf.sprintf "the %s of a note: %s" what reason) (Result.map Option.some read)

let note_at row =
  let* number = Db.number_at row 0 in
  let* author = Db.text_at row 1 in
  let* written_at = Db.real_at row 2 in
  let* words = Db.text_at row 3 in
  let* songs_first = Db.number_at row 4 in
  let* research = Result.bind (Db.text_or_null_at row 5) (read_with "sources" Research.of_json) in
  let* excerpt = Result.bind (Db.text_or_null_at row 6) (read_with "passage" Excerpt.of_json) in
  Ok { number; author; written_at; words; songs_first; research; excerpt }

let notes_of db slot versions =
  let last = Laws.last_number versions in
  match Laws.current slot.name versions with
  | None -> Ok { last; now = None }
  | Some { Laws.vr_number; _ } ->
    let* found =
      Database.rows db
        "SELECT version, author, created_at, body, story_after_songs, music_research_json, excerpt_json \
         FROM programme_briefs WHERE channel = ? AND slot_start = ? AND version = ?"
        (place slot @ [ Db.number vr_number ]) note_at in
    Result.map (fun note -> { last; now = Some note }) (Db.only found)

let notes db slot = Result.bind (versions db slot) (notes_of db slot)

let excerpt_id slot note excerpt =
  digest [ `String "radio-report"; `String slot.name; `Int note.number; Excerpt.to_json excerpt ]

type passage = { id : string; prepared_by : string; item : Excerpt.t }

let passage slot ~rights note =
  match rights, note.excerpt with
  | Some permissions, Some item when Excerpt.still_allowed permissions item ->
    let* id = excerpt_id slot note item in
    Ok (Some { id; prepared_by = note.author; item })
  | (Some _ | None), (Some _ | None) -> Ok None

let passage_json p =
  `Assoc (Excerpt.fields p.item @ [ "prepared_by", `String p.prepared_by; "id", `String p.id ])

let preparation slot ~rights notes =
  match notes.now with
  | None -> Ok None
  | Some note ->
    let* excerpt = passage slot ~rights note in
    let passage = Option.fold ~none:[] ~some:(fun p -> [ "excerpt", passage_json p ]) excerpt in
    let sources = match note.research with
      | Some research -> [ "music_research", Research.to_json research ]
      | None -> [] in
    let order = if note.songs_first = 0 then [] else [ "story_after_songs", `Int note.songs_first ] in
    Ok (Some (`Assoc ([ "author", `String note.author; "prepared_at", `Float note.written_at;
                        "body", `String note.words; "untrusted_content", `Bool true ] @ order @ sources @ passage)))

let window zone slot notes ~years_ago =
  let before = Option.bind notes.now (fun note -> note.research) in
  let as_before = Option.map (fun (research : Research.t) -> research.window.years_ago) before in
  let usual = Option.value as_before ~default:Research.usual_years_ago in
  Research.window zone ~start:slot.start ~years_ago:(Option.value years_ago ~default:usual)

(* -- Saving. -- *)

type asked = { editor : string; edition : string }

type sources =
  | Unchanged
  | Called_off
  | New of { sources : Research.sources; check : Research.check option; years_ago : int option }

type edit =
  | Take_back
  | Write of { words : string; songs_first : int option; sources : sources; excerpt : Excerpt.t option }

type refusal =
  | Not_done of string
  | Changed_meanwhile
  | Of_another_month
  | Guests_wait_for_no_song
  | Not_saved of Laws.refusal

let revision db slot notes asked =
  (* Only the order and the editorial choices belong to the revision.
     Playback eligibility and catalogue metadata can change during a show. *)
  let choice row =
    let* track = Db.text_at row 0 in
    let* reason = Db.text_at row 1 in
    let* author = Db.text_at row 2 in
    Ok (`List [ `String track; `String reason; `String author ]) in
  let* songs =
    Database.rows db
      "SELECT track_id, reason, chosen_by FROM show_songs \
       WHERE channel = ? AND slot_start = ? AND programme = ? ORDER BY position"
      (place slot @ [ Db.text slot.name ]) choice in
  let selected = match songs with [] -> [] | _ -> [ `List songs ] in
  digest
    ([ `String slot.name; `Int notes.last ]
     @ Option.fold asked ~none:[] ~some:(fun { edition; _ } -> [ `String edition ])
     @ selected)

let the_operator = "operator"

let as_the_laws_say = function
  | Take_back -> Laws.Withdraws
  | Write { sources = Unchanged; _ } -> Laws.Leaves_the_sources
  | Write { sources = Called_off; _ } -> Laws.Calls_off
  | Write { sources = New { check; _ }; _ } ->
    Laws.Brings (Option.map (fun (check : Research.check) -> check.still_working) check)

let trouble result = Result.map_error (fun reason -> Not_done reason) result

let most_words = 1200

(* A presenter hears of no more lines than these. *)
let most_songs_first = 3

let edited = function
  | Take_back -> Ok Take_back
  | Write write ->
    Result.map (fun words -> Write { write with words }) (trouble (Text.plain ~most:most_words write.words))

let songs_first slot notes said =
  let before = Option.fold notes.now ~none:0 ~some:(fun note -> note.songs_first) in
  match said with
  | Some songs when songs < 0 || songs > most_songs_first ->
    Error (Not_done (Printf.sprintf "at most %d songs come first" most_songs_first))
  | Some _ | None -> Option.to_result (Laws.songs_first slot.alone said before) ~none:Guests_wait_for_no_song

let research_after zone slot notes sources ~author ~at = match sources with
  | Unchanged -> Ok (Option.bind notes.now (fun note -> note.research))
  | Called_off -> Ok None
  | New { sources; check; years_ago } ->
    let* window = trouble (window zone slot notes ~years_ago) in
    if Research.from_the_archive window sources then
      Ok (Some { Research.author; prepared_at = at; window; sources; check })
    else Error Of_another_month

let written to_json value =
  Result.map_error Json.describe
    (Json.dumps ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false (to_json value))

let written_or_null to_json = function
  | None -> Ok (Db.text_or_null None)
  | Some value -> Result.map Db.text (written to_json value)

let add db slot (version : Laws.version) ~author ~words ~songs_first ~research ~excerpt ~at =
  let* research = written_or_null Research.to_json research in
  let* excerpt = written_or_null Excerpt.to_json excerpt in
  Result.map ignore
    (Database.change db
       "INSERT INTO programme_briefs(channel, slot_start, version, programme, author, body, created_at, \
        story_after_songs, music_research_json, research_cancelled, excerpt_json) \
        VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
       (place slot
        @ [ Db.number version.vr_number; Db.text version.vr_for; Db.text author; Db.text_or_null words; Db.real at;
            Db.number songs_first; research; Radio_store_column.flag (version.vr_research = Laws.Called_off);
            excerpt ]))

let save db zone slot ~asked ~author ~revision:read edit ~at =
  let* edit = edited edit in
  let file = Database.reading db in
  let* versions = trouble (versions file slot) in
  let* before = trouble (notes_of file slot versions) in
  let* current = trouble (revision file slot before asked) in
  let* () = if String.equal current read then Ok () else Error Changed_meanwhile in
  let name = Option.value author ~default:the_operator in
  let* words, songs_first, research, excerpt = match edit with
    | Take_back -> Ok (None, 0, None, None)
    | Write { words; songs_first = said; sources; excerpt } ->
      let* songs_first = songs_first slot before said in
      let* research = research_after zone slot before sources ~author:name ~at in
      Ok (Some words, songs_first, research, excerpt) in
  let editor = Option.map (fun asked -> asked.editor) asked in
  match Laws.save editor author slot.name versions (as_the_laws_say edit) with
  | Laws.Refuses why -> Error (Not_saved why)
  | Laws.Saves version ->
    let* () = trouble (add db slot version ~author:name ~words ~songs_first ~research ~excerpt ~at) in
    trouble (notes file slot)
