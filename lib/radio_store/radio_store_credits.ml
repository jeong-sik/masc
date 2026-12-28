module Fields = Radio_store_fields
module Laws = Radio_notes_laws
module Notes = Radio_store_notes
module Text = Radio_station.Text

open Result.Syntax

(* Keep only fields the presenter may read. An artist's picture,
   the short biography and the storage keys belong to the receiver. *)
let text value = `String value
let words = Fields.need Fields.as_text
let texts = Fields.need (Fields.as_list Fields.as_text)

let nullable read key = function
  | `Null -> Ok None
  | value -> Result.map Option.some (read key value)

let entity key value = Result.bind (Fields.as_text key value) Notes.entity

type section = { heading : string; body : string; whole : bool }
type article = {
  title : string;
  language : string;
  source : string;
  licence : string;
  sections : section list;
  omitted : string list;
}

type album = { title : string; year : int }

let article_json (value : article) =
  let section (part : section) =
    `Assoc [ "heading", text part.heading; "text", text part.body; "whole", `Bool part.whole ] in
  `Assoc [ "title", text value.title; "language", text value.language; "source", text value.source;
           "licence", text value.licence; "sections", `List (List.map section value.sections);
           "left_out", `List (List.map text value.omitted) ]

let album_json value = `Assoc [ "title", text value.title; "year", `Int value.year ]

let section fields =
  let* heading = words "heading" fields in
  let* body = words "text" fields in
  let+ whole = Fields.need Fields.as_choice "whole" fields in
  { heading; body; whole }

let article fields =
  let* title = words "title" fields in
  let* language = words "language" fields in
  let* source = Result.bind (words "source" fields) Text.https_url in
  let* licence = words "licence" fields in
  let* sections = Fields.need (Fields.as_list (Fields.as_object section)) "sections" fields in
  let+ omitted = texts "left_out" fields in
  article_json { title; language; source; licence; sections; omitted }

let album fields =
  let* title = words "title" fields in
  let+ year = Fields.need Fields.as_whole "year" fields in
  album_json { title; year }

let optional_article = Fields.need (nullable (Fields.as_object article)) "article"

let catalogue = "https://musicbrainz.org"

let performer id ~include_article fields =
  let* name = words "name" fields in
  let* albums = Fields.need (Fields.as_list (Fields.as_object album)) "albums" fields in
  let+ article = if include_article then optional_article fields else Ok None in
  let source = catalogue ^ "/artist/" ^ Notes.name id in
  let extra = Option.fold ~none:[] ~some:(fun value -> [ "article", value ]) article in
  `Assoc ([ "name", text name; "albums", `List albums; "source", text source ] @ extra)

let person fields =
  let* name = words "name" fields in
  let+ roles = texts "parts" fields in
  name, roles

let people = Fields.need (Fields.as_list (Fields.as_object person)) "people"

(* Credits are in first appearance order, including each person's
   different roles on the recording and the underlying work. *)
let people_json credits =
  let names = Queue.create () and parts = Hashtbl.create 16 in
  let remember (name, roles) =
    let seen, ordered = match Hashtbl.find_opt parts name with
      | Some previous -> previous
      | None ->
        let entry = Hashtbl.create 4, Queue.create () in
        Hashtbl.add parts name entry;
        Queue.add name names;
        entry in
    List.iter (fun role ->
      if not (Hashtbl.mem seen role) then (
        Hashtbl.add seen role ();
        Queue.add (text role) ordered)) roles in
  List.iter remember credits;
  let show name =
    let _, roles = Hashtbl.find parts name in
    `Assoc [ "name", text name; "parts", `List (List.of_seq (Queue.to_seq roles)) ] in
  `List (List.map show (List.of_seq (Queue.to_seq names)))

let byline sources =
  let sources = List.filter (fun (_, group) -> not (List.is_empty group)) sources in
  match sources with
  | [] -> []
  | _ :: _ ->
    let names = List.map (fun (source, _) -> text source) sources in
    [ "made_by", `Assoc [ "people", people_json (List.concat_map snd sources); "sources", `List names ] ]

type recording = {
  artist : Notes.entity option;
  work : Notes.entity option;
  credits : (string * string list) list;
}

let recording fields =
  let* artist = Fields.need (nullable entity) "artist" fields in
  let* work = Fields.need (nullable entity) "work" fields in
  let* credits = people fields in
  match artist, work, credits with
  | None, Some _, _ | None, None, _ :: _ -> Error "Credits without a unique recording artist"
  | Some _, _, _ | None, None, [] -> Ok { artist; work; credits }

let unknown = { artist = None; work = None; credits = [] }
let confirmed ~artist ~work ~credits = { artist = Some artist; work; credits }

let recording_json made =
  let id = Option.fold ~none:`Null ~some:(fun id -> text (Notes.name id)) in
  `Assoc [ "artist", id made.artist; "work", id made.work; "people", people_json made.credits ]

let recording_of_json = Fields.as_object recording "recording"

let story id fields =
  let* credits = people fields in
  let+ article = optional_article fields in
  (catalogue ^ "/work/" ^ Notes.name id, credits), article

(* None for an unrequested dependency and a missing row must not
   collapse into one another. A stored null is a completed lookup. *)
let related ask key decode = function
  | None -> Ok (false, None)
  | Some id ->
    let* entry = ask (key id) in
    match entry with
    | None -> Ok (true, None)
    | Some { Notes.body = `Null; _ } -> Ok (false, None)
    | Some (entry : Notes.entry) ->
      let+ result = Fields.as_object (decode id) "song material" entry.body in
      false, Some result

let read ~whole code ask =
  let* entry = ask (Notes.Recording code) in
  match entry with
  | None -> Ok (true, [])
  | Some { Notes.body = `Null; _ } -> Ok (false, [])
  | Some (entry : Notes.entry) ->
    let* made = recording_of_json entry.body in
    let* needs_work, work = related ask (fun id -> Notes.Work id) story made.work in
    let recording = catalogue ^ "/isrc/" ^ Radio_recording.isrc_to_string code, made.credits in
    let sources, article = match work with
      | None -> [ recording ], None
      | Some (work, article) -> [ recording; work ], article in
    let artist id = performer id ~include_article:(Laws.include_artist whole (Option.is_some article)) in
    let+ needs_artist, profile = related ask (fun id -> Notes.Performer id) artist made.artist in
    let item name = Option.fold ~none:[] ~some:(fun value -> [ name, value ]) in
    needs_work || needs_artist, byline sources @ item "song_article" article @ item "performer" profile

(* The public page shows only the introduction and a credited
   portrait. Article extracts and internal keys stay on the desk. *)
let biography ask ~path code =
  let photo fields =
    let* key = words "key" fields in
    let* source = Result.bind (words "source" fields) Text.https_url in
    let* credit = words "credit" fields in
    let+ address = if Addon_records.Json.is_blank credit then Ok None else path key in
    match address with
    | None -> `Null
    | Some url -> `Assoc [ "url", text url; "source", text source; "credit", text credit ] in
  let about fields =
    let* intro = words "text" fields in
    let* source = Result.bind (words "source" fields) Text.https_url in
    let* licence = words "licence" fields in
    let+ portrait = Fields.may (Fields.as_object photo) "photo" fields in
    `Assoc [ "text", text intro; "source", text source; "licence", text licence;
             "photo", Option.value ~default:`Null portrait ] in
  let public _id fields =
    let* name = words "name" fields in
    let* intro = Fields.may (Fields.as_object about) "about" fields in
    let+ records = Fields.need (Fields.as_list (Fields.as_object album)) "albums" fields in
    `Assoc [ "name", text name; "about", Option.value ~default:`Null intro; "albums", `List records ] in
  let* answer = ask (Notes.Recording code) in
  match answer with
  | None | Some { Notes.body = `Null; _ } -> Ok None
  | Some entry ->
    let* made = Fields.as_object recording "recording" entry.body in
    let+ _, profile = related ask (fun id -> Notes.Performer id) public made.artist in
    profile
