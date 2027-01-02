(* Does to the records in a folder what each line of its input says, and answers
   each with a line.
   addons/tests/test_radio_{store,catalog,shifts,signals,panel,listeners,news,scripts}_in_ocaml.py
   have the Python station do the same and compare the answers and the files. *)

module Channels = Radio_store.Channels
module Config = Radio_station.Config
module Database = Radio_store.Database
module Laws = Radio_catalog_laws
module Lineup = Radio_station.Lineup
module Recordings = Radio_store.Recordings
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

let rec toml : Yojson.Safe.t -> (Otoml.t, string) result = function
  | `String value -> Ok (Otoml.TomlString value)
  | `Int value -> Ok (Otoml.TomlInteger value)
  | `Float value -> Ok (Otoml.TomlFloat value)
  | `Bool value -> Ok (Otoml.TomlBoolean value)
  | `List values -> Result.map (fun values -> Otoml.TomlArray values) (Masc_result_list.map toml values)
  | `Assoc fields ->
    let field (key, value) = Result.map (fun value -> key, value) (toml value) in
    Result.map (fun fields -> Otoml.TomlTable fields) (Masc_result_list.map field fields)
  | `Null | `Intlit _ -> Error "a value that no settings file has"

let nothing result = Result.map (fun () -> `Null) result

let whole = function
  | `Int value -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ -> Error "an instant is a whole number"

(* -- Songs. -- *)

let text = function
  | `String value -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Error "a text is missing"

let or_nothing read = function `Null -> Ok None | value -> Result.map Option.some (read value)

let source value =
  let* name = text value in
  Option.to_result (Track.source_of_string name) ~none:(name ^ " is no source")

let track value = Result.bind (text value) Track.of_string
let tracks = Masc_result_list.map track

let field entry name = Option.value (List.assoc_opt name entry) ~default:`Null

let song = function
  | `Assoc entry ->
    let field = field entry in
    let* written = text (field "track") in
    let* place = match Result.bind (Track.of_string written) Track.place, Track.of_link written with
      | Ok place, _ | Error _, Some place -> Ok place
      | Error reason, None -> Error reason in
    let* source = source (field "source") in
    let* de_artist = text (field "artist") in
    let* de_title = text (field "title") in
    let* de_seconds = whole (field "seconds") in
    let* de_channel = or_nothing text (field "channel") in
    let* de_tags = match field "tags" with
      | `List tags -> Masc_result_list.map text tags
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Ok [] in
    let* isrc = or_nothing text (field "isrc") in
    let* de_album = or_nothing text (field "album") in
    let* de_year = or_nothing whole (field "release_year") in
    let* de_file = or_nothing text (field "local_path") in
    if source <> Track.source place.id then Error (written ^ " is a song of another service")
    else
      Tracks.song place
        { de_artist; de_title; de_seconds; de_channel; de_tags; de_album; de_year; de_file;
          de_isrc = Option.bind isrc Radio_recording.isrc_of_string }
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "a song is an object"

let or_null write = function Some value -> write value | None -> `Null
let written value = `String value
let given value = `String (Option.value value ~default:"")

let details (about : Tracks.details) =
  [ "artist", `String about.de_artist; "title", `String about.de_title; "seconds", `Int about.de_seconds;
    "channel", given about.de_channel; "tags", `List (List.map written about.de_tags);
    "isrc", or_null (fun isrc -> `String (Radio_recording.isrc_to_string isrc)) about.de_isrc;
    "album", given about.de_album; "release_year", or_null (fun year -> `Int year) about.de_year;
    "local_path", or_null written about.de_file ]

let kept (kept : Tracks.kept) =
  `Assoc ([ "id", `String (Track.to_string kept.id);
            "source", `String (Track.source_to_string (Track.source kept.id)); "url", `String kept.address;
            "added_by", or_null written kept.added_by; "added_at", `Float kept.added_at ] @ details kept.about)

let ids songs = `List (List.map (fun (song : Tracks.kept) -> `String (Track.to_string song.id)) songs)

let key = function
  | `List [ `String "isrc"; `String code ] ->
    Option.to_result (Radio_recording.isrc_of_string code) ~none:(code ^ " is not an ISRC")
    |> Result.map (fun isrc -> Recordings.By_isrc isrc)
  | `List [ `String "track"; `String id ] -> Result.map (fun id -> Recordings.By_track id) (Track.of_string id)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "not a recording"

let outcome = function
  | "resolved" -> Ok Laws.Linked
  | "single_source" -> Ok Laws.Alone
  | "error" -> Ok Laws.Unanswered
  | other -> Error (other ^ " is no outcome")

let access file current = Result.map (fun station -> Recordings.access station ~current) (Config.load file)

(* A song as the catalog has it, but maybe for another length. *)
let asked db = function
  | `List [ id; seconds ] ->
    let* id = track id in
    let* seconds = or_nothing whole seconds in
    let* found = Tracks.find db id in
    (match found, seconds with
     | None, _ -> Error "it is not in the catalog"
     | Some song, None -> Ok (id, song.about)
     | Some song, Some seconds -> Ok (id, { song.about with de_seconds = seconds }))
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error "not a song"

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "player"; `String folder; `String name; `List steps ] ->
    Radio_player_requests.act ~folder ~name steps
  | `List [ `String "run"; `String sql ] ->
    Result.map (fun rows -> `Int rows) (Database.transaction db (fun db -> Database.change db sql []))
  | `List [ `String "add song"; entry; by; `Float at ] ->
    let* song = song entry in
    let* by = or_nothing text by in
    Result.map kept (Database.transaction db (fun db -> Tracks.add db song ~by ~at))
  | `List [ `String "song"; id ] -> Result.map (or_null kept) (Result.bind (track id) (Tracks.find db))
  | `List [ `String "preview"; `List entries ] ->
    let* songs = Masc_result_list.map song entries in
    Result.map (fun all -> `List (List.map (fun about -> `Assoc (details about)) all)) (Tracks.preview db songs)
  | `List [ `String "link"; name; `List songs; `Float at ] ->
    let* key = key name in
    let* songs = tracks songs in
    Result.map (fun linked -> `Int linked) (Database.transaction db (fun db -> Recordings.link db key songs ~at))
  | `List [ `String "siblings"; id ] -> Result.map ids (Result.bind (track id) (Recordings.siblings db))
  | `List [ `String "same recording"; one; other ] ->
    let* one = Result.bind (track one) (Recordings.recording db) in
    let* other = Result.bind (track other) (Recordings.recording db) in
    Ok (`Bool (Option.is_some one && one = other))
  | `List [ `String "asked"; id; `String status; `Float at ] ->
    let* id = track id in
    let* outcome = outcome status in
    nothing (Database.transaction db (fun db -> Recordings.asked db id outcome ~at))
  | `List [ `String "due"; id; `Float now ] ->
    Result.map (fun due -> `Bool due) (Result.bind (track id) (fun id -> Recordings.due db id ~now))
  | `List [ `String "others"; `String file; `Bool current; id; seconds ] ->
    let* access = access file current in
    let* id = track id in
    let* seconds = whole seconds in
    let* others = Recordings.others db access id ~seconds in
    Ok (`List (List.map (fun (other : Recordings.candidate) ->
        `List [ `String (Track.to_string other.id); or_null written other.pin ]) others))
  | `List [ `String "automatic"; `String file; `Bool current; `Bool ordering; `List songs; `List files ] ->
    let* access = access file current in
    let* songs = Masc_result_list.map (asked db) songs in
    let ready (one : Recordings.candidate) =
      List.mem (`List [ `String (Track.to_string one.id); or_null written one.file; or_null written one.pin ]) files in
    let* sources = Recordings.automatic db access ~ordering ~ready songs in
    Ok (`List (List.map (fun found ->
        `List (List.map (fun source -> `String (Track.source_to_string source)) found)) sources))
  | `List [ `String "recent"; name; `Int most; `List without ] ->
    let* source = or_nothing source name in
    let* without = tracks without in
    Result.map ids (Tracks.recent db ?source ~most ~without ())
  | `List [ `String "search"; name; `String query ] ->
    let* source = or_nothing source name in
    Result.map ids (Radio_store.Search.songs db ?source query)
  | `List [ `String "count" ] -> Result.map (fun songs -> `Int songs) (Tracks.count db)
  | `List [ `String "seed"; library; `Float at ] ->
    Result.map (fun songs -> `Int songs) (Database.transaction db (fun db -> Radio_store.Seed.add db library ~at))
  | `List [ `String "open channel"; channel; `Float at ] ->
    let* channel = Result.bind (toml channel) Lineup.pop_up in
    nothing (Database.transaction db (fun db -> Channels.open_pop_up db channel ~at))
  | `List [ `String "close channel"; `String id ] ->
    Result.map (fun closed -> `Bool closed) (Database.transaction db (fun db -> Channels.close_pop_up db id))
  | `List [ `String "set timetable"; `String id; `List programmes; `Float at ] ->
    let* timetable = Result.bind (Masc_result_list.map toml programmes) (Lineup.timetable id) in
    nothing (Database.transaction db (fun db -> Channels.set_timetable db id timetable ~at))
  | `List [ `String "clear timetable"; `String id ] ->
    Result.map (fun programmes -> `Int programmes) (Database.transaction db (fun db -> Channels.clear_timetable db id))
  | `List [ `String "station"; `String file; `List instants ] ->
    let* station = Result.bind (Config.load file) (Channels.on_air db) in
    let* instants = Masc_result_list.map whole instants in
    Result.map (fun fields -> `Assoc fields) (Radio_station.Inspect.meaning station instants)
  | request -> Radio_web_requests.act db request

let station_at source instant =
  let* at = match instant with
    | `Int seconds -> Ok (float_of_int seconds)
    | `Float seconds -> Ok seconds
    | _ -> Error "An observation needs a Unix time" in
  let+ config = Config.of_toml source in
  config, at

(* An archive session has no access to [act]. Even setup must leave both
   copies as supplied, including a pending stage stop. *)
let observe stage : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "decide"; `String source; `String channel; instant; facts ] ->
    let module Inputs = Radio_clock_requests in
    let module Wire = Radio_clock_wire in
    let* config, at = station_at source instant in
    let* observe = Inputs.read facts in
    let+ decision = Radio_store.Clock.replay stage config ~channel ~at ~observe in
    let request = Wire.request_json { served = decision.served; world = decision.world } in
    `Assoc [ "request", request; "bound", written (Wire.boundary_name decision.reason);
             "deadline", `Float decision.deadline; "action", written (Wire.action_name decision.action);
             "start", or_null written decision.start ]
  | `List [ `String "observe"; `String source; `String channel; instant ] ->
    let* config, at = station_at source instant in
    let+ view = Radio_store.Clock.broadcast stage config ~channel ~at in
    `Assoc [ "channel", `String channel; "at", instant;
             "regime", `String (Radio_clock_wire.regime_name view.regime);
             "slot", `String (Radio_clock_wire.slot_name view.slot);
             "air", `String (Radio_clock_wire.playing_name view.air);
             "segment", or_null written view.segment; "stage_audio", `Bool view.stage_audio;
             "queue", `List (List.map written view.queue) ]
  | _ -> Error "An archive accepts only station observations"

let rec lines send = match In_channel.input_line stdin with
  | None -> ()
  | Some line ->
    print_endline (Yojson.Safe.to_string (send line));
    lines send

let answer process line =
  match Result.bind (Addon_records.Json.of_string line) process with
  | Ok value -> `Assoc [ "ok", value ]
  | Error reason -> `Assoc [ "refused", `String reason ]

let serve opened close process = match opened with
  | Ok station -> Fun.protect ~finally:(fun () -> close station) (fun () -> lines (answer (process station)))
  | Error reason -> prerr_endline reason; exit 1

(* The station supplies real time itself. Only this test driver can place
   a private host exchange at a particular boundary of a programme. *)
let station_host state =
  let connect db () = Ok db in
  let question _ _ = Lane_worker_reply.text ~is_error:true "Not a script test" in
  let run db line =
    let* input = Addon_records.Json.of_string line in
    match input with
    | `List [ `String "at"; clock; `String file; `Int max_reply_bytes; frame ] ->
      let+ now = match clock with
        | `Int at -> Ok (fun () -> float_of_int at)
        | clock -> Radio_rota_requests.clock clock in
      Radio_worker.exchange ~connect:(connect db) ~station:(Some file) ~now ~max_reply_bytes ~question
        (Yojson.Safe.to_string frame)
    | _ -> Error "Expected a station host exchange at a test instant" in
  match Database.open_ ~state with
  | Error reason -> prerr_endline reason; exit 1
  | Ok db ->
    Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
      print_endline (Yojson.Safe.to_string Radio_worker.host_protocol);
      lines (fun line ->
        match run db line with
        | Error reason -> invalid_arg reason
        | Ok reply -> reply))

(* Keep a real discovery session, including its cache. Only this driver
   receives the service responses and returns the outgoing request log. *)
let discovery state =
  let module Search = Radio_search_requests in
  let module Discovery = Radio_web.Discovery in
  let module Services = Radio_search.Services in
  match Database.archive ~state with
  | Error reason -> prerr_endline reason; exit 1
  | Ok db ->
    Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
        Eio_main.run (fun env ->
            let current = ref None in
            let send request = match !current with
              | Some scene -> Search.send scene request
              | None -> invalid_arg "A search ran outside the scripted request" in
            let now () = Radio_web.Visits.seconds (Eio.Stdenv.mono_clock env) in
            let services = Services.create ~send ~yt_dlp:None ~now
                ~apple:(Fun.const None) ~spotify:(Fun.const None) in
            let one line =
              let* input = Addon_records.Json.of_string line in
              match input with
              | `List [ `List replies; `String frame ] ->
                let+ scene = Search.scene replies `Null in
                current := Some scene;
                let result = Discovery.exchange ~report:ignore db services frame in
                current := None;
                `List [ result; Search.asked scene ]
              | _ -> Error "Expected public replies and one discovery request" in
            print_endline (Yojson.Safe.to_string Discovery.protocol);
            lines (fun line -> match one line with Ok answer -> answer | Error why -> invalid_arg why)))

let () = match Sys.argv with
  | [| _; "--discover"; state |] -> discovery state
  | [| _; "--discover" |] -> prerr_endline "name the folder for the catalogue"; exit 2
  | [| _; "--song-desk"; state; directory |] ->
    (match Radio_research_requests.desk ~state ~directory ~lines with
     | Ok () -> ()
     | Error reason -> prerr_endline reason; exit 1)
  | [| _; "--song-desk" |] | [| _; "--song-desk"; _ |] ->
    prerr_endline "name the station state and song notes folders"; exit 2
  | [| _; "--research"; directory |] -> Radio_research_requests.run ~directory
  | [| _; "--research" |] -> prerr_endline "name the folder of the song notes"; exit 2
  | [| _; "--station-host"; state |] -> station_host state
  | [| _; "--station-host" |] -> prerr_endline "name the folder for the test station"; exit 2
  | [| _; "--archive"; state |] ->
    serve (Radio_store.Stage.archive ~state) Radio_store.Stage.close observe
  | [| _; "--archive" |] -> prerr_endline "name the folder of the archived station"; exit 2
  | [| _; state |] ->
    serve (Database.open_ ~state) Database.close act
  | _ -> prerr_endline "name the folder of the records"; exit 2
