module Cards = Radio_store.Cards
module Catalogue = Radio_search_musicbrainz
module Credits = Radio_store.Credits
module Laws = Radio_notes_laws
module Lookups = Radio_search_lookups
module Metadata = Radio_search_metadata
module Notes = Radio_store.Notes
module Services = Radio_search_services
module Wikipedia = Radio_search_wikipedia

open Result.Syntax

type picture_failure = Too_large of { status : int } | No_reply
type fetch_picture = most:int -> string -> (Services.reply, picture_failure) result

type t = {
  queue : Lookups.t;
  catalogue : Catalogue.t;
  language : unit -> string;
  send : Services.send;
  fetch_picture : fetch_picture;
}

let create shelf ~mono ~language ~send ~fetch_picture =
  { queue = Lookups.create shelf; catalogue = Catalogue.create ~mono ~send; language; send; fetch_picture }

let queue t = t.queue

(* The only callers pass the fixed cover address of a video or a
   thumbnail already validated by the Wikipedia reader. *)
let picture t url =
  match t.fetch_picture ~most:Notes.max_picture_bytes url with
  | Error (Too_large { status = (200 | 404) })
  | Ok { status = 404; _ } -> Ok None
  | Ok { status = 200; body } -> Metadata.decode (Notes.image ~url body)
  | Ok _ | Error (Too_large _ | No_reply) -> Error (Metadata.Unanswered "No complete picture reply")

let cover t video =
  let* url = Metadata.decode (Notes.cover_url video) in
  let+ found = picture t url in
  match found with
  | Some image -> `String image.key, found
  | None -> `Null, None

let work t language id =
  let* found = Catalogue.work t.catalogue id in
  match found with
  | None -> Ok (`Null, None)
  | Some work ->
    let+ value = Wikipedia.work ~send:t.send ~language work in
    value, None

let performer t language id =
  let* found = Catalogue.artist t.catalogue id in
  match found with
  | None -> Ok (`Null, None)
  | Some artist ->
    let photo = ref None in
    let illustrate source =
      let+ found = picture t (Wikipedia.url source) in
      photo := found;
      Option.map (fun (p : Notes.picture) -> p.key) found in
    let+ value = Wikipedia.artist ~send:t.send ~language ~illustrate artist in
    value, !photo

let storage result = Result.map_error (fun reason -> Metadata.Unanswered reason) result

(* A stored JSON null is a completed answer. A service failure
   never writes a null or extends the retention of an older row. *)
let known shelf ~now ~expires key fetch =
  let* prior = storage (Notes.read shelf ~now (fun read -> read key)) in
  match prior with
  | Some entry ->
    expires := Float.min !expires (entry.kept_at +. Notes.lifetime);
    Ok entry.body
  | None ->
    let* body, picture = fetch () in
    let+ () = storage (Notes.keep ?picture shelf key body ~at:now) in
    body

let finding = function
  | Ok _ -> Laws.Collected
  | Error (Metadata.Unanswered why) -> Laws.Deferred why
  | Error (Metadata.Malformed why) -> Laws.Malformed why

let collect t shelf ~now (song : Cards.song) =
  let expires = ref (now +. Notes.lifetime) in
  let known = known shelf ~now ~expires in
  let language = t.language () in
  let recording code =
    let* json = known (Notes.Recording code) (fun () ->
      let+ made = Catalogue.recording t.catalogue code in
      Credits.recording_json made, None) in
    match json with
    | `Null -> Ok Credits.unknown
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      Metadata.decode (Credits.recording_of_json json) in
  let optional lookup = function None -> Laws.Collected | Some id -> finding (lookup id) in
  let material = match song.code with
    | None -> Laws.Collected
    | Some code ->
      match recording code with
      | Error why -> finding (Error why)
      | Ok made ->
        let written = optional (fun id -> known (Notes.Work id) (fun () -> work t language id)) made.work in
        let played = optional (fun id -> known (Notes.Performer id) (fun () -> performer t language id)) made.artist in
        Laws.together written played in
  let artwork = optional (fun id -> known (Notes.Cover id) (fun () -> cover t id)) song.video in
  match Laws.together material artwork with
  | Laws.Collected -> Lookups.Valid_until !expires
  | Laws.Deferred why -> Lookups.Unanswered why
  | Laws.Malformed why -> Lookups.Malformed why

let run t db ~clock ~now ~report =
  Lookups.run t.queue db ~clock ~now ~collect:(collect t) ~report
