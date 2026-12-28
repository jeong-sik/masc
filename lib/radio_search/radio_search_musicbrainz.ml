module Credits = Radio_store.Credits
module Digits = Radio_reports.Digits
module Fields = Radio_store.Fields
module Laws = Radio_credits_laws
module Metadata = Radio_search_metadata
module Mono = Eio.Time.Mono
module Notes = Radio_store.Notes
module Services = Radio_search_services

open Result.Syntax

type t = {
  ask : Services.request -> (Fields.fields option, Metadata.issue) result;
}

let gap = Mtime.Span.of_uint64_ns 1_100_000_000L
let attempts = 4

let create ~mono ~send =
  let gate = Eio.Semaphore.make 1 and next = ref None in
  let once request =
    Eio.Semaphore.acquire gate;
    Fun.protect ~finally:(fun () -> Eio.Semaphore.release gate) (fun () ->
      Option.iter (Mono.sleep_until mono) !next;
      match Mtime.add_span (Mono.now mono) gap with
      | None -> Error (Metadata.Unanswered "MusicBrainz clock exhausted")
      | Some deadline ->
        next := Some deadline;
        Metadata.read send request) in
  let rec attempt left request =
    match once request with
    | Error (Metadata.Unanswered _) when left > 1 -> attempt (left - 1) request
    | (Error (Metadata.Unanswered _ | Metadata.Malformed _) | Ok _) as answer -> answer in
  { ask = attempt attempts }

let ask t path parameters =
  let address = Credits.catalogue ^ "/ws/2/" ^ path in
  t.ask (Metadata.request address (parameters @ [ "fmt", "json" ]))

let words = Fields.need Fields.as_text
let identifier fields = Result.bind (words "id" fields) Notes.entity
let object_fields = Fields.as_object Result.ok
let objects = Fields.as_list object_fields
let optional_list read key fields =
  let+ items = Fields.may (Fields.as_list read) key fields in
  Option.value ~default:[] items

let relations = optional_list object_fields "relations"

(* The request has a single identifier. Do not attach the reply to
   that identifier if the service states a different one. *)
let identifies field wanted fields =
  let* stated = Metadata.decode (Fields.may Fields.as_text field fields) in
  match stated with
  | Some actual when not (String.equal actual wanted) ->
    Error (Metadata.Malformed "The catalogue returned a different identifier")
  | Some _ | None -> Ok ()

(* Each relation carries the catalogue's own role and attributes.
   Deduplicate only when the ordered list is rendered by Credits. *)
let people rows =
  let person fields =
    let* who = Fields.may (Fields.as_object (words "name")) "artist" fields in
    match who with
    | None -> Ok None
    | Some name ->
      let* role = words "type" fields in
      let+ attributes = optional_list Fields.as_text "attributes" fields in
      let detail = String.concat ", " attributes in
      let part = if String.equal detail "" then role else role ^ " (" ^ detail ^ ")" in
      Some (name, [ part ]) in
  let+ parts = Masc_result_list.map person rows in
  List.filter_map Fun.id parts

type wikidata = string
let item (id : wikidata) = id

let linked resource =
  let read prefix =
    let start = String.length prefix in
    if not (String.starts_with ~prefix resource) then None
    else
      let id = String.sub resource start (String.length resource - start) in
      let size = String.length id in
      if size > 1 && Char.equal id.[0] 'Q' && not (Char.equal id.[1] '0')
         && Digits.are ~least:1 ~most:(size - 1) (String.sub id 1 (size - 1))
      then Some id else None in
  List.find_map read [ "https://www.wikidata.org/wiki/"; "http://www.wikidata.org/wiki/" ]

let link rows =
  let active fields =
    let* kind = words "type" fields in
    if not (String.equal kind "wikidata") then Ok None
    else
      let* ended = Fields.need Fields.as_choice "ended" fields in
      if ended then Ok None
      else
        let+ url = Fields.need (Fields.as_object (words "resource")) "url" fields in
        Some url in
  let+ candidates = Masc_result_list.map active rows in
  (* Count all active relations before reading the identifier. An
     invalid second link does not turn the first one into a unique link. *)
  Option.bind (Laws.single (List.filter_map Fun.id candidates)) linked

let first_artist fields =
  let* names = optional_list object_fields "artist-credit" fields in
  match names with
  | [] -> Ok None
  | first :: _ ->
    let+ id = Fields.need (Fields.as_object identifier) "artist" first in
    Some id

let edition fields =
  let* copies = Fields.need objects "recordings" fields in
  let* artists = Masc_result_list.map first_artist copies in
  let* groups = Masc_result_list.map relations copies in
  let rows = List.concat groups in
  let* works = Masc_result_list.map (Fields.may (Fields.as_object identifier) "work") rows in
  let same a b = String.equal (Notes.name a) (Notes.name b) in
  match Laws.recording same (List.filter_map Fun.id artists) (List.filter_map Fun.id works) with
  | None -> Ok Credits.unknown
  | Some (artist, work) ->
    let+ credits = people rows in
    Credits.confirmed ~artist ~work ~credits

let recording t code =
  let code = Radio_recording.isrc_to_string code in
  let* reply = ask t ("isrc/" ^ code)
      [ "inc", "artist-credits+artist-rels+work-rels" ] in
  match reply with
  | None -> Ok Credits.unknown
  | Some fields ->
    let* () = identifies "isrc" code fields in
    Metadata.decode (edition fields)

type work = {
  people : (string * string list) list;
  article : wikidata option;
}

let work t id =
  let* reply = ask t ("work/" ^ Notes.name id) [ "inc", "artist-rels+url-rels" ] in
  match reply with
  | None -> Ok None
  | Some fields ->
    let* () = identifies "id" (Notes.name id) fields in
    let* rows = Metadata.decode (relations fields) in
    let* people = Metadata.decode (people rows) in
    let+ article = Metadata.decode (link rows) in
    Some { people; article }

type album = Credits.album = { title : string; year : int }

let studio fields =
  let* kind = Fields.may Fields.as_text "primary-type" fields in
  let* extra = optional_list Fields.as_text "secondary-types" fields in
  let* when_ = Fields.may Fields.as_text "first-release-date" fields in
  let date = Option.value ~default:"" when_ in
  let year =
    if String.length date < 4 then None
    else Digits.read ~least:4 ~most:4 (String.sub date 0 4) in
  let album = Option.equal String.equal kind (Some "Album") in
  let include_album = Laws.studio album (not (List.is_empty extra)) (Option.is_some year) in
  match year with
  | Some year when include_album ->
    let+ title = words "title" fields in
    Some (date, { title; year })
  | Some _ | None -> Ok None

let catalogue rows =
  let+ records = Masc_result_list.map studio rows in
  List.filter_map Fun.id records
  |> List.stable_sort (fun (a, _) (b, _) -> String.compare a b)
  |> List.map snd

let page_size = 100
let page_limit = 5

module Groups = Set.Make (String)

(* A row without an identifier cannot contribute to the cardinality
   of the set. Its absence invalidates only the list of albums. *)
let add_group seen fields =
  match identifier fields with
  | Ok id -> Groups.add (Notes.name id) seen
  | Error _ -> seen

let albums t artist =
  let rec browse expected offset left seen collected =
    let* reply = ask t "release-group"
        [ "artist", Notes.name artist; "type", "album";
          "limit", string_of_int page_size; "offset", string_of_int offset ] in
    match reply with
    | None -> Ok []
    | Some fields ->
      let* total = Metadata.decode (Fields.need Fields.as_whole "release-group-count" fields) in
      let* start = Metadata.decode (Fields.may Fields.as_whole "release-group-offset" fields) in
      let* groups = Metadata.decode (Fields.need objects "release-groups" fields) in
      let seen = List.fold_left add_group seen groups in
      let size = List.length groups in
      let count = offset + size in
      let consistent =
        total >= 0 && size <= page_size && Groups.cardinal seen = count
        && Option.value ~default:total expected = total
        && Option.value ~default:offset start = offset in
      match Laws.releases consistent count total size (left - 1) with
      | Laws.Omit -> Ok []
      | Laws.Publish -> Metadata.decode (catalogue (List.rev_append collected groups))
      | Laws.Continue -> browse (Some total) count (left - 1) seen (List.rev_append groups collected) in
  browse None 0 page_limit Groups.empty []

type artist = {
  name : string;
  profile : wikidata option;
  albums : album list;
}

let artist t id =
  let* reply = ask t ("artist/" ^ Notes.name id) [ "inc", "url-rels" ] in
  match reply with
  | None -> Ok None
  | Some fields ->
    let* () = identifies "id" (Notes.name id) fields in
    let* name = Metadata.decode (words "name" fields) in
    let* rows = Metadata.decode (relations fields) in
    let* profile = Metadata.decode (link rows) in
    let+ albums = albums t id in
    Some { name; profile; albums }
