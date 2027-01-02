module Catalogue = Radio_search_musicbrainz
module Credits = Radio_store.Credits
module Document = Markup_document
module Excerpts = Radio_search_excerpts
module Fields = Radio_store.Fields
module Json = Addon_records.Json
module Laws = Radio_articles_laws
module Metadata = Radio_search_metadata
module Text = Radio_station.Text

open Result.Syntax

type thumbnail = string
let url (thumbnail : thumbnail) = thumbnail
type illustrate = thumbnail -> (string option, Metadata.issue) result

let text value = `String value
let words = Fields.need Fields.as_text
let object_fields = Fields.as_object Result.ok
let required = Fields.need object_fields
let optional = Fields.may object_fields

let languages language =
  let own = match String.split_on_char '-' language with
    | [] -> ""
    | first :: _ -> String.lowercase_ascii first in
  let letter = function 'a' .. 'z' -> true | _ -> false in
  if String.equal own "en" || not (List.mem (String.length own) [ 2; 3 ] && String.for_all letter own)
  then [ "en" ] else [ own; "en" ]

let origin language = "https://" ^ language ^ ".wikipedia.org"
let licence = "CC BY-SA 4.0"

(* A response can name a page or an image. It never chooses the
   address of the next metadata request. *)
let on origins value =
  match Text.https_url value with
  | Error _ -> None
  | Ok url ->
    if List.exists (fun host -> String.starts_with ~prefix:(host ^ "/") url) origins
       && not (String.contains url '\\')
    then Some url else None

type page = { language : string; title : string }

let titles ~send ~language = function
  | None -> Ok []
  | Some item ->
    let id = Catalogue.item item in
    let site language = language ^ "wiki" in
    let order = languages language in
    let query =
      [ "action", "wbgetentities"; "ids", id; "props", "sitelinks";
        "sitefilter", String.concat "|" (List.map site order); "format", "json" ] in
    let* reply = Metadata.read send (Metadata.request "https://www.wikidata.org/w/api.php" query) in
    match reply with
    | None -> Ok []
    | Some fields ->
      let* entities = Metadata.decode (required "entities" fields) in
      let* entity = Metadata.decode (required id entities) in
      let* links = Metadata.decode (optional "sitelinks" entity) in
      let page language =
        let+ found = Fields.may (Fields.as_object (words "title")) (site language)
            (Option.value ~default:[] links) in
        Option.map (fun title -> { language; title }) found in
      let+ pages = Metadata.decode (Masc_result_list.map page order) in
      List.filter_map Fun.id pages

let query ~send page title parameters =
  let endpoint = origin page.language ^ "/w/api.php" in
  let fields =
    [ "action", "query"; "format", "json"; "formatversion", "2"; "titles", title ] @ parameters in
  let* reply =
    if String.contains title '|' || String.contains title '\031' then
      Error (Metadata.Malformed "Expected one Wikipedia title")
    else Metadata.read send (Metadata.request endpoint fields) in
  match reply with
  | None -> Ok None
  | Some fields ->
    let* answer = Metadata.decode (required "query" fields) in
    let* pages = Metadata.decode (Fields.need (Fields.as_list object_fields) "pages" answer) in
    (match Radio_credits_laws.single pages with
     | Some page -> Ok (Some page)
     | None -> Error (Metadata.Malformed "Expected one Wikipedia page"))

let source page fields =
  let* raw = Metadata.decode (words "fullurl" fields) in
  match on [ origin page.language ] raw with
  | Some url -> Ok url
  | None -> Error (Metadata.Malformed "Invalid article source")

let passage ~send page properties =
  let parameters = [ "explaintext", "1"; "inprop", "url" ] @ properties in
  let* found = query ~send page page.title parameters in
  match found with
  | None -> Ok None
  | Some fields ->
    let* body = Metadata.decode (Fields.may Fields.as_text "extract" fields) in
    match body with
    | Some content when not (Json.is_blank content) ->
      let+ address = source page fields in
      Some (fields, address, content)
    | Some _ | None -> Ok None

(* Fetch in language order. A service failure is never a reason
   to publish a shorter article as if all editions had answered. *)
let article ~send pages =
  let read (page : page) =
    let* found = passage ~send page [ "prop", "extracts|info"; "exsectionformat", "wiki" ] in
    match found with
    | None -> Ok None
    | Some (fields, source, body) ->
      let+ title = Metadata.decode (words "title" fields) in
      Some (Excerpts.length body, (title, page.language, source, body)) in
  let* replies = Masc_result_list.map read pages in
  let choose best ((size, _) as candidate) =
    match best with
    | Some (prior, _) when not (Laws.prefer prior size) -> best
    | None | Some _ -> Some candidate in
  match List.fold_left choose None (List.filter_map Fun.id replies) with
  | None -> Ok `Null
  | Some (_, (title, language, source, body)) ->
    let sections, omitted = Excerpts.sections body in
    Ok (Credits.article_json { title; language; source; licence; sections; omitted })

(* Image credits are small HTML fragments from extmetadata, including
   character references. Never show uninterpreted markup or part of
   a licence string. *)
let credit fields key =
  let* entry = optional key fields in
  match entry with
  | None -> Ok ""
  | Some item ->
    let+ value = Fields.may Fields.as_text "value" item in
    match value with
    | None -> ""
    | Some html when String.length html <= 4096 ->
      List.map Document.text_content (Document.parse_html_text ~context:Body_fragment html)
      |> String.concat " " |> Json.words |> String.concat " "
    | Some _ -> ""

let free fields =
  match List.assoc_opt "NonFree" fields with
  | None -> true
  | Some value ->
    let marked fields =
      match List.assoc_opt "value" fields with
      | Some (`Bool false | `String "") -> Ok true
      | Some (`Bool true | `String _ | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Null)
      | None -> Ok false in
    Result.value ~default:false (Fields.as_object marked "NonFree" value)

let attribution info =
  let* details = optional "extmetadata" info in
  match details with
  | None -> Ok None
  | Some details ->
    let* author = credit details "Artist" in
    let* terms = credit details "LicenseShortName" in
    if Laws.picture (free details) (not (String.equal author "")) (not (String.equal terms "")) then
      let* thumbnail = words "thumburl" info in
      let+ description = words "descriptionurl" info in
      Some (thumbnail, description, Text.beginning ~most:120 author ^ " · " ^ terms)
    else Ok None

let photo ~send ~illustrate page name =
  let request =
    [ "prop", "imageinfo"; "iiprop", "url|extmetadata"; "iiurlwidth", "330";
      "iiextmetadatafilter", "Artist|LicenseShortName|NonFree" ] in
  let* reply = query ~send page ("File:" ^ name) request in
  let* images = Metadata.decode
      (Fields.may (Fields.as_list object_fields) "imageinfo" (Option.value ~default:[] reply)) in
  match Radio_credits_laws.single (Option.value ~default:[] images) with
  | None -> Ok `Null
  | Some image ->
    let* details = Metadata.decode (attribution image) in
    match details with
    | None -> Ok `Null
    | Some (thumbnail, description, by) ->
      let actual = on [ "https://upload.wikimedia.org"; "https://thumb.wikimedia.org" ] thumbnail in
      let source = on [ origin page.language; "https://commons.wikimedia.org" ] description in
      match actual, source with
      | Some address, Some url ->
        let* saved = illustrate address in
        (match saved with
         | None -> Ok `Null
         | Some key ->
           let+ key = Metadata.decode (Text.sha256 key) in
           `Assoc [ "source", text url; "credit", text by; "key", text key ])
      | None, _ | Some _, None -> Ok `Null

let introduction ~send ~illustrate = function
  | [] -> Ok `Null
  | page :: _ ->
    let props =
      [ "prop", "extracts|pageimages|info"; "exintro", "1"; "piprop", "name"; "pilicense", "free" ] in
    let* found = passage ~send page props in
    match found with
    | None -> Ok `Null
    | Some (fields, source, body) ->
      let* name = Metadata.decode (Fields.may Fields.as_text "pageimage" fields) in
      let+ picture = match name with
        | None | Some "" -> Ok `Null
        | Some name -> photo ~send ~illustrate page name in
      `Assoc [ "text", text (Excerpts.opening body); "source", text source;
               "licence", text licence; "photo", picture ]

let work ~send ~language (work : Catalogue.work) =
  let* pages = titles ~send ~language work.article in
  let+ story = article ~send pages in
  `Assoc [ "people", Credits.people_json work.people; "article", story ]

let artist ~send ~language ~illustrate (artist : Catalogue.artist) =
  let* pages = titles ~send ~language artist.profile in
  let* about = introduction ~send ~illustrate pages in
  let+ story = article ~send pages in
  `Assoc [ "name", text artist.name; "about", about; "article", story;
           "albums", `List (List.map Credits.album_json artist.albums) ]
