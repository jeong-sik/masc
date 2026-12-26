module Clip = Radio_bulletins_clip
module Config = Radio_station.Config
module Database = Radio_store.Database
module Instant = Radio_store.Instant
module Laws = Radio_news_laws
module Reading = Radio_voices.Reading
module Script = Radio_store.Script
module Story = Radio_store.Story
module Voice = Radio_sounds.Voice

open Result.Syntax

type request = {
  id : string;
  channel : string;
  author : string;
  title : string;
  words : string;
  created : float;
  until : float;
  language : string;
  speech : Config.speech option;
}

type bulletin = {
  request : request;
  clip : Clip.t;
  checked : Fs_compat.owned_regular_file_snapshot;
}

type offer = Ready of bulletin | Unrecorded of request | Nothing

(* One reader for the station. Only in-memory changes take this mutex.
   No file, SQL query or call to a voice service runs inside it. *)
type t = {
  reading : Reading.t;
  lock : Mutex.t;
  recordings : (string, bulletin) Hashtbl.t;
  retry : (string, float) Hashtbl.t;
  active : (string, unit) Hashtbl.t;
}

let create reading =
  { reading; lock = Mutex.create (); recordings = Hashtbl.create 16;
    retry = Hashtbl.create 16; active = Hashtbl.create 2 }

let clip bulletin = bulletin.clip
let speaker = "station"
let retry_seconds = 60.

let request db (station : Config.t) (story : Story.kept) =
  let staff = List.mem story.author station.newsroom in
  let words held = Laws.station_words (Story.law story) staff held story.spoken in
  (* Most incoming stories are publishers' leads. They do not need
     a script lookup, and a reserved story still gets the final check. *)
  let* held = match words false with
    | None -> Ok false
    | Some _ -> Result.map Option.is_some (Script.of_story db story.id) in
  match words held with
  | None -> Ok None
  | Some words ->
    let+ until = Option.to_result (Story.deadline story) ~none:"a newsroom bulletin has no expiry" in
    Some { id = story.id; channel = story.channel; author = story.author; title = story.title;
           words; created = story.created_at; until; language = station.language;
           speech = List.assoc_opt speaker station.speech }

let same_copy left right =
  String.equal left.id right.id && String.equal left.channel right.channel &&
  String.equal left.author right.author && String.equal left.title right.title &&
  String.equal left.words right.words && Float.equal left.created right.created &&
  Float.equal left.until right.until && String.equal left.language right.language &&
  Option.equal ( = ) left.speech right.speech

let current db station expected now =
  let* found = Story.find db expected.id in
  match found with
  | None -> Ok false
  | Some row ->
    let+ fresh = request db station (Story.now ~at:now ~feeds:None row) in
    Option.equal same_copy fresh (Some expected)

let snapshot t file = Voice.look ~folder:(Reading.voices t.reading).folder file

let present t bulletin =
  match snapshot t bulletin.clip.file with
  | Ok (Some stamp) -> Fs_compat.equal_owned_regular_file_snapshot stamp bulletin.checked
  | Ok None | Error _ -> false

let idle t id now =
  not (Hashtbl.mem t.active id) &&
  Option.fold ~none:true ~some:(fun at -> at <= now) (Hashtbl.find_opt t.retry id)

let recording t request ~now ~room =
  let saved, may_record = Mutex.protect t.lock (fun () ->
    Hashtbl.find_opt t.recordings request.id, idle t request.id now) in
  let ready = match saved with
    | Some bulletin when same_copy bulletin.request request && present t bulletin -> Some bulletin
    | Some _ | None -> None in
  let fits = Option.fold ~none:false ~some:(fun b -> Clip.fits b.clip ~now ~room) ready in
  match Laws.reading_for (Option.is_some ready) fits may_record, ready with
  | Read_now, Some bulletin -> Ok (Ready bulletin)
  | Record_again, None -> Ok (Unrecorded request)
  | Leave_out, _ -> Ok Nothing
  | Read_now, None | Record_again, Some _ -> Error "inconsistent newsroom recording choice"

let offer t db station ~channel ~now ~room =
  let* stories = Story.list db ~channel ~kind:Bulletin ~state:Approved ~at:now ~feeds:None () in
  let rec first pending = function
    | [] -> Ok pending
    | row :: rest ->
      let* words = request db station row in
      let* found = match words with
        | None -> Ok Nothing
        | Some request -> recording t request ~now ~room in
      match found, pending with
      | Ready _, _ -> Ok found
      | Unrecorded _, Nothing -> first found rest
      | (Unrecorded _ | Nothing), _ -> first pending rest in
  first Nothing stories

(* Discard cooled-down entries here, never in a forecast. A very slow
   voice still owns its request even when its retry time has passed. *)
let take t id now =
  Mutex.protect t.lock (fun () ->
    Hashtbl.filter_map_inplace (fun _ at -> if at > now then Some at else None) t.retry;
    Hashtbl.filter_map_inplace (fun _ b -> if b.clip.until > now then Some b else None) t.recordings;
    if not (idle t id now) then false
    else (
      Hashtbl.add t.active id ();
      Hashtbl.replace t.retry id (now +. retry_seconds);
      true))

let inspect db load expected now =
  let* base = load () in
  Database.snapshot db (fun view ->
    let* station = Radio_store.Channels.on_air view base in
    let enabled (channel : Config.channel) =
      String.equal channel.id expected.channel && channel.air.ch_enabled in
    if not (List.exists enabled station.channels) then Ok None
    else
      let+ wanted = current view station expected (now ()) in
      if wanted then Some station else None)

let voice t request station ~check ~now =
  let line : Reading.line =
    { speaker; words = request.words; about = "newsroom:" ^ request.id ^ ":" ^ speaker;
      language = request.language; timing = Normal } in
  let wanted () = Result.map Option.is_some (check ()) in
  let* outcome = Reading.read_checked t.reading (Reading.limits station) Recorded line ~wanted in
  match outcome with
  | Withdrawn, _ -> Ok false
  | Unvoiced, failures ->
    Error (String.concat "; " (List.map (fun (failure : Reading.failure) -> failure.why) failures))
  | Read { file; seconds }, _ ->
    let* stamp = snapshot t file in
    let* checked = Option.to_result stamp ~none:"the newsroom recording is missing" in
    let* after = check () in
    let clip : Clip.t =
      { title = request.title; words = request.words; file; seconds;
        from = request.created; until = request.until } in
    let bulletin = { request; clip; checked } in
    if Option.is_none after || not (Clip.fits clip ~now:(now ()) ~room:None && present t bulletin)
    then Ok false
    else (
      Mutex.protect t.lock (fun () -> Hashtbl.replace t.recordings request.id bulletin);
      Ok true)

let record t db request ~load ~now =
  let at = now () in
  if not (take t request.id at) then Ok false
  else
    Fun.protect
      ~finally:(fun () -> Mutex.protect t.lock (fun () -> Hashtbl.remove t.active request.id))
      (fun () ->
        let check () =
          match inspect db load request now with
          | Ok _ as status -> status
          | Error _ as failure ->
            (* The request stays active until [finally]. A failed lookup
               must not consume the next chance to record these words. *)
            Mutex.protect t.lock (fun () -> Hashtbl.remove t.retry request.id);
            failure in
        let* station = check () in
        match station with
        | None -> Ok false
        | Some station ->
          let* existing = recording t request ~now:(now ()) ~room:None in
          match existing with
          | Ready _ -> Ok false
          | Nothing | Unrecorded _ -> voice t request station ~check ~now)

let started t writer station bulletin ~piece ~at =
  let db = Database.reading writer in
  let expected = bulletin.request in
  let* fresh = current db station expected at in
  let* started = Radio_store.Piece.find db piece in
  let same (kept : Radio_store.Piece.kept) =
    let line = kept.piece in
    line.pc_status = Playing && line.pc_sort = Spot && not line.pc_panel &&
    String.equal line.pc_channel expected.channel &&
    Option.equal String.equal line.pc_speaker (Some speaker) &&
    Option.equal String.equal line.pc_words (Some expected.words) &&
    Option.equal String.equal kept.title (Some expected.title) &&
    Option.equal String.equal kept.file (Some (bulletin.clip.file :> string)) &&
    Option.equal Float.equal kept.started_at (Some at) in
  if not (fresh && Option.fold ~none:false ~some:same started &&
          Clip.fits bulletin.clip ~now:at ~room:None && present t bulletin)
  then Error "the selected newsroom story is no longer available"
  else
    let* changed = Story.decide writer expected.id Aired ~by:speaker ~piece ~at () in
    if changed then Ok () else Error "the selected newsroom story was already taken"
