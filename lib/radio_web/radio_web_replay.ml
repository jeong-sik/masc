module Archive = Radio_store.Replay
module Config = Radio_station.Config
module Laws = Radio_aircheck_laws
module Pages = Radio_web_pages
module Pictures = Radio_web_pictures
module Reply = Radio_web_reply
module Server = Radio_web_server
module Song = Radio_web_song
module Song_page = Radio_store.Song_page
module Text = Radio_station.Text
module Visits = Radio_web_visits
module Voice = Radio_sounds.Voice

open Result.Syntax

type t = {
  archive : Archive.t;
  folder : string;
  notes : Radio_store.Notes.t option;
  config : unit -> Config.t;
  now : unit -> float;
  elapsed : unit -> float;
  warn : string -> unit;
  requests : Visits.t;
  reading : Eio.Mutex.t;
  loading : Eio.Semaphore.t;
}

let with_archive ~state ~mono ~config ~now ~warn ~notes f =
  let* archive = Archive.open_ ~state in
  Fun.protect ~finally:(fun () -> Archive.close archive) (fun () ->
    f { archive; folder = Filename.concat state "audio"; config; now; warn; notes;
        elapsed = (fun () -> Visits.seconds mono); requests = Visits.create ();
        reading = Eio.Mutex.create (); loading = Eio.Semaphore.make 4 })

(* Wait for the single reader before handing long SQLite reads to
   a system thread. The station's own connection remains available. *)
let read t f =
  Eio.Mutex.use_ro t.reading (fun () ->
    let now = t.now () in
    Fs_compat.Systhread_host.run ~label:"radio archive" (fun () -> f t.archive now))

let permitted t channel =
  match Pages.channel (t.config ()) (Some channel) with
  | Ok found -> String.equal channel found.id
  | Error _ -> false

let text value = `String value
let optional f = function None -> `Null | Some value -> f value

let index ~channel ~title entries : Yojson.Safe.t =
  let show (item : Archive.episode) =
    `Assoc [ "id", text item.key; "title", title item.name;
             "started_at", `Float item.first; "seconds", `Float item.duration ] in
  `Assoc [ "channel", text channel; "programmes", `List (List.map show entries) ]

let listing archive ~now ~channel =
  let+ entries = Archive.programmes archive ~now ~channel in
  index ~channel ~title:(optional text) entries

let programmes t (channel : Config.channel) =
  let+ entries = read t (fun db now -> Archive.programmes db ~now ~channel:channel.id) in
  let title = function None | Some "" -> text channel.name | Some name -> text name in
  Reply.json (index ~channel:channel.id ~title entries)

let item covers : Archive.item -> Yojson.Safe.t = function
  | Laws.Speech take ->
    `Assoc [ "id", text take.segment; "kind", text "voice"; "title", optional text take.title;
             "started_at", `Float take.started; "duration", `Float take.seconds;
             "speaker", optional text take.speaker; "is_panel", `Bool take.panel; "text", text take.words;
             "audio_url", text ("/replays/voice/" ^ take.segment ^ ".mp3") ]
  | Laws.Music played ->
    let id = played.piece.piece.pc_id in
    let title, performer = Radio_web_history.names played.credit ~fallback:played.piece.title in
    let cover = match List.assoc_opt id covers with
      | Some url -> [ "cover", text url ]
      | None -> [] in
    `Assoc ([ "id", text id; "kind", text "track"; "title", title; "performer", performer;
              "started_at", `Float played.at; "duration", `Float played.piece.duration;
              "track", optional Song.public played.song ] @ cover)

let transcript_fields ~channel ~covers items : (string * Yojson.Safe.t) list option =
  match items with
  | [] -> None
  | _ :: _ -> Some [ "channel", text channel; "items", `List (List.map (item covers) items) ]

let transcript archive ~now ~channel ~programme =
  let+ items, credits = Archive.lines archive ~now ~channel ~programme in
  Option.map (fun fields -> `Assoc (fields @ [ "videos", Radio_web_history.videos credits ]))
    (transcript_fields ~channel ~covers:[] items)

let lines t programme (channel : Config.channel) =
  let first = t.now () in
  let read_lines () =
    read t (fun db now -> Archive.lines db ~channel:channel.id ~programme ~now:(Float.max first now)) in
  let* items, credits = read_lines () in
  let* items, covers = match t.notes, credits with
    | None, _ | Some _, [] -> Ok (items, [])
    | Some shelf, _ :: _ ->
      let covers =
        match Song_page.covers shelf ~now:(t.now ()) ~path:Pictures.path credits with
        | Ok found -> found
        | Error why -> t.warn why; [] in
      (* Cover lookup uses a different store. Recheck the archive after
         that I/O so expired or withdrawn speech cannot reach the reply. *)
      let+ current, current_credits = read_lines () in
      current, (if current_credits = credits then covers else []) in
  let+ items = Archive.retained ~now:(Float.max first (t.now ())) items in
  match transcript_fields ~channel:channel.id ~covers items with
  | None -> Reply.nothing_here
  | Some fields -> Reply.json (`Assoc fields)

let list_page t respond (asked : Server.asked) =
  if not (Visits.allows t.requests ~most:30 asked.client ~now:(t.elapsed ())) then
    Reply.problem 429 "Slow down"
  else
    match Pages.channel (t.config ()) (asked.query "ch") with
    | Error why -> Reply.problem 400 why
    | Ok channel ->
      match Reply.own ~warn:t.warn (respond channel) with
      | Error reply -> reply
      | Ok reply -> if permitted t channel.id then reply else Reply.nothing_here

let find t segment =
  read t (fun db now -> Archive.recording db ~now segment)

(* A file name can be reused, a segment can be withdrawn, and a
   channel can close during I/O. No one of the three checks suffices. *)
let available t (take : Archive.take) file snapshot =
  let* seen = Voice.look ~folder:t.folder file in
  let+ current = find t take.segment in
  let same_file = match seen with
    | None -> false
    | Some observed -> Fs_compat.equal_owned_regular_file_snapshot snapshot observed in
  Laws.release_sound (permitted t take.channel) (current = Some take) same_file

let load t file =
  Eio.Semaphore.acquire t.loading;
  Fun.protect ~finally:(fun () -> Eio.Semaphore.release t.loading) (fun () ->
    let* before = Voice.look ~folder:t.folder file in
    match before with
    | None -> Ok None
    | Some snapshot ->
      let+ after = Voice.read ~folder:t.folder file ~most:Voice.most_bytes in
      match after with
      | Some data when Fs_compat.equal_owned_regular_file_snapshot data.snapshot snapshot -> after
      | Some _ | None -> None)

let recording t take file range =
  let* loaded = load t file in
  match loaded with
  | None -> Ok Reply.nothing_here
  | Some data ->
    let visible () = match available t take file data.snapshot with
      | Ok allowed -> allowed
      | Error why -> t.warn why; false in
    (* A 416 can reveal the total size. Check even before parsing
       the range. The server reads a first piece for HEAD as well. *)
    if not (visible ()) then Ok Reply.nothing_here
    else
      let bytes ~low ~high =
        if visible () then Some (String.sub data.content low (high - low + 1)) else None in
      Ok (Reply.recording ~range ~total:(String.length data.content) ~mime:"audio/mpeg" bytes)

let voice t segment (asked : Server.asked) =
  Reply.either (Reply.own ~warn:t.warn
    (let* take = find t segment in
     match take with
     | Some take when permitted t take.channel ->
       (match Voice.of_string take.file with
        | None -> Ok Reply.nothing_here
        | Some file -> recording t take file asked.range)
     | Some _ | None -> Ok Reply.nothing_here))

let page t path : Server.page =
  match path with
  | [ "replays" ] -> Shown (list_page t (programmes t))
  | [ "replays"; id ] when Result.is_ok (Text.sha256 id) ->
    Shown (list_page t (lines t id))
  | [ "replays"; "voice"; name ] ->
    (match Filename.chop_suffix_opt ~suffix:".mp3" name with
     | Some id when Result.is_ok (Text.sha256 id) -> Shown (voice t id)
     | Some _ | None -> Nothing)
  | _ -> Nothing
