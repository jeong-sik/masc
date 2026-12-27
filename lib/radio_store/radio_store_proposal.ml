module Clock = Radio_store_clock
module Column = Radio_store_column
module Copy = Radio_store_copy
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_reserve_laws
module Reserve = Radio_store_reserve
module Schedule = Radio_station.Schedule
module Signal = Radio_store_signal
module Talk = Radio_store_talk
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

open Result.Syntax

type recording = { song : Copy.recording; note : string }
type t = {
  edition : string;
  opportunity : string;
  channel : string;
  curator : string;
  host : string;
  deadline : int;
}

(* One opening survives a change of curator or minimum. A track start
   advances it, even across a clock rollback. *)
let opening db (ctx : Clock.context) ~host ~programme =
  let channel = ctx.place.channel.id in
  let day, midnight = Schedule.broadcast_day ctx.station.zone (Instant.second ctx.at) in
  let* last = Talk.last_track db ~channel in
  let+ opportunity = Signal.digest
      [ `String "radio-reserve"; `String channel; `String programme; `String host; `Int day;
        Option.fold ~none:`Null ~some:(fun id -> `String id) last ] in
  let deadline = if List.is_empty ctx.place.channel.air.ch_shows
    then midnight else min ctx.place.on_air.ends midnight in
  opportunity, deadline

let assignment db (ctx : Clock.context) ~host ~programme ~curator ~minimum =
  let* opportunity, deadline = opening db ctx ~host ~programme in
  let+ edition = Signal.digest [ `String opportunity; `String curator; `Int minimum ] in
  { edition; opportunity; channel = ctx.place.channel.id; curator; host; deadline }

let read row =
  let* encoded = Db.text_at row 0 in
  let* parsed = Json.of_string encoded in
  let read fields =
    let* () = Fields.only [ "id"; "source"; "artist"; "title"; "seconds" ] fields in
    Copy.recording_of fields in
  let* song = Fields.as_object read "offered recording" parsed in
  let+ note = Db.text_at row 1 in
  { song; note }

let find db key =
  let* records = Database.rows db
      "SELECT recording_json,note FROM radio_music_offers WHERE edition=? AND opportunity=? \
       AND channel=? AND curator=? AND host=? AND deadline=?"
      [ Db.text key.edition; Db.text key.opportunity; Db.text key.channel;
        Db.text key.curator; Db.text key.host; Db.number key.deadline ] read in
  Ok (List.nth_opt records 0)

let present db ctx ~host ~programme =
  let* opportunity, _ = opening db ctx ~host ~programme in
  let+ rows = Database.rows db "SELECT 1 FROM radio_music_offers WHERE opportunity=? LIMIT 1"
      [ Db.text opportunity ] (fun _ -> Ok ()) in
  not (List.is_empty rows)

let save writer key value ~links ~at =
  let* encoded = Result.map_error Json.describe
      (Json.dumps ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false (Copy.recording_json value.song)) in
  let* ids = Column.texts (List.sort_uniq String.compare (Track.to_string value.song.track :: links)) in
  let+ (_ : int) = Database.change writer
      "INSERT INTO radio_music_offers(edition,opportunity,channel,curator,host,deadline, \
       recording_json,recording_ids_json,note,offered_at) VALUES(?,?,?,?,?,?,?,?,?,?)"
      [ Db.text key.edition; Db.text key.opportunity; Db.text key.channel; Db.text key.curator;
        Db.text key.host; Db.number key.deadline; Db.text encoded; ids; Db.text value.note; Db.real at ] in
  ()

let recording (track : Tracks.kept) =
  { Copy.track = track.id; artist = track.about.de_artist; title = track.about.de_title;
    seconds = track.about.de_seconds }

(* Keep the first appearance of each edition, across revisions. The
   earliest deadline follows the script even if its curator changed. *)
let combine (prior : Copy.offer option) additions =
  let add (prior : Copy.offer option) ((credit : Copy.proposal), deadline) =
    match prior with
    | None -> Some { Copy.proposals = [ credit ]; deadline }
    | Some known ->
      let same (p : Copy.proposal) = String.equal p.edition credit.edition in
      let proposals = if List.exists same known.proposals then
          List.map (fun item -> if same item then credit else item) known.proposals
        else known.proposals @ [ credit ] in
      Some { Copy.proposals; deadline = min known.deadline deadline } in
  List.fold_left add prior additions

let origin db (ctx : Clock.context) ~current ~host ~programme ~(track : Tracks.kept) ~links ~prior =
  let* opportunity, _ = opening db ctx ~host ~programme in
  let* offers = Database.rows db
      "SELECT recording_json,note,edition,curator,deadline,recording_ids_json \
       FROM radio_music_offers WHERE opportunity=? ORDER BY rowid"
      [ Db.text opportunity ] (fun row ->
        let* saved = read row in
        let* edition = Db.text_at row 2 in
        let* curator = Db.text_at row 3 in
        let* deadline = Db.number_at row 4 in
        let+ ids = Column.texts_at row 5 in
        saved.song, ids, ({ Copy.edition; curator }, deadline)) in
  match offers with
  | [] -> Ok prior
  | _ :: _ ->
    let id = Track.to_string track.id and now = recording track in
    let* linked = links track.id in
    let check ((song : Copy.recording), ids, credit) =
      let same = Track.to_string song.track in
      match Laws.attribute (List.mem id ids) (List.mem same (id :: linked)) (String.equal id same)
              (Int.equal now.seconds song.seconds) (now = song) with
      | Unrelated -> Ok None
      | Recording_changed -> Error "the offered recording changed"
      | Credit_curator -> Ok (Some credit) in
    let* results = Masc_result_list.map check offers in
    match List.filter_map Fun.id results with
    | [] -> Ok prior
    | _ :: _ as credits ->
      let* playable = Reserve.playable db ctx.station ~current [ track.id ] in
      if List.is_empty playable then Error "the offered recording is no longer playable"
      else Ok (combine prior credits)
