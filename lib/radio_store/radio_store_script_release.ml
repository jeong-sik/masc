module Admission = Radio_store_admission
module Clock = Radio_store_clock
module Config = Radio_station.Config
module Copy = Radio_store_copy
module Database = Radio_store_database
module Instant = Radio_store_instant
module Laws = Radio_scripts_laws
module Retakes = Radio_store_retakes
module Review = Radio_store_script_review
module Script = Radio_store_script
module Story = Radio_store_story
module Turns = Radio_store_review_turns
module Verdict = Radio_store_script_verdict

open Result.Syntax

type approval = { writer : Database.writing; at : float; kept : Script.kept }

let with_approval attempt ~now work =
  Retakes.commit attempt ~now (fun writer ~at kept -> work { writer; at; kept })

type recording = { speaker : string; words : string; file : string; seconds : float }
type clearance = Withheld | Ready of Copy.song option

let material db (desk : Review.desk) (kept : Script.kept) =
  let copy = kept.version.copy in
  match kept.version.review with
  | None -> Ok Withheld
  | Some review ->
    let* consent = Verdict.recording_consent db kept in
    let authorized = Option.is_some consent in
    let* current = desk.inputs.usable kept in
    if not (authorized && current) then Ok Withheld
    else
      let editor = review.by in
      let* passage = match Copy.excerpt copy with
        | None -> Ok true
        | Some id ->
          let+ found = desk.passage kept id in
          Turns.independent_passage ~id ~editor found in
      let* song, independent = match Copy.song copy with
        | None -> Ok (None, true)
        | Some song ->
          let+ offer = desk.origin kept song in
          Some { song with offer }, Review.independent ~editor offer in
      let writer = Option.map (fun (s : Copy.story) -> s.author) (Copy.story copy) in
      let readable = Laws.read_copy authorized current kept.script editor writer passage in
      let required = Review.needs_note ~prepared:desk.prepared copy in
      let note = Laws.explained required false (Option.is_some review.feedback) in
      if Laws.release kept.script review.decision readable note independent then Ok (Ready song)
      else Ok Withheld

let thread writer copy =
  match Laws.conversation_for (Option.is_some (Copy.guest copy)) (Copy.thread copy) with
  | No_thread -> Ok None
  | Stay_in id -> Ok (Some id)
  | Start_thread -> Result.map Option.some (Database.fresh_id writer)

type publication = {
  headline : string;
  deadline : int option;
  permission : Radio_news_laws.publication;
}

let publication db (ctx : Clock.context) ~feeds (story : Copy.story) =
  let module News = Radio_news_laws in
  let* now = Instant.exact "bulletin clock" ctx.at in
  let channel = ctx.place.channel.id in
  let retired = { headline = story.title; deadline = None; permission = News.Retired_copy } in
  if not (String.equal story.channel channel) then Ok retired
  else
    match story.origin with
    | Private { created_at } ->
      let* first = Instant.exact "original bulletin" created_at in
      let deadline = News.deadline Story.lasts story.kind None first in
      let permission = News.for_script (not (News.over now deadline)) (first <= now) News.Pending in
      Ok { headline = story.title; deadline; permission }
    | Of_the_desk { id; edition } ->
      let* found = Story.find db id in
      match found with
      | None -> Ok retired
      | Some row ->
        let* reviewed = Story.edition row in
        let item = Story.now ~at:ctx.at ~feeds row in
        let same = String.equal item.channel channel && item.kind = story.kind &&
                   String.equal item.author story.author && String.equal item.title story.title &&
                   Option.equal String.equal reviewed edition in
        let headline, published = match item.source with
          | None -> item.title, Option.is_none row.source
          | Some source -> source.credit.cr_publisher, source.published_at <= ctx.at in
        let permission = News.for_script same published item.state in
        Ok { headline; deadline = Option.map Instant.parts (Story.deadline item); permission }

let description db (ctx : Clock.context) ~feeds ~name = function
  | Copy.Presents _ -> Ok (Radio_panel_laws.Voice, false, ctx.place.channel.name)
  | Copy.Answers _ -> Ok (Radio_panel_laws.Voice, true, name)
  | Copy.Reads { story; _ } ->
    let* sort = match story.kind with
      | Bulletin -> Ok Radio_panel_laws.Voice
      | Spot -> Ok Radio_panel_laws.Spot
      | Pitch | Schedule_note -> Error "This newsroom item cannot go on air" in
    let* item = publication db ctx ~feeds story in
    match item.permission with
    | May_read -> Ok (sort, false, item.headline)
    | Not_yet_published -> Error "The approved edition has not been published"
    | Retired_copy -> Error "The approved edition is no longer available"

let line writer (ctx : Clock.context) ~feeds ~author copy (audio : recording) =
  let* words = Option.to_result ~none:"No approved speech" (Copy.words copy) in
  let* programme = Option.to_result ~none:"No programme on air" ctx.programme in
  let* _ = Instant.duration "approved speech" audio.seconds in
  let* stem = Option.to_result ~none:"No voice file" (Filename.chop_suffix_opt ~suffix:".mp3" audio.file) in
  let* _ = Radio_station.Text.sha256 stem in
  if not (String.equal audio.speaker author && String.equal audio.words words)
  then Error "The recording and the approved line differ"
  else
    let name = Config.credit ctx.station author in
    let db = Database.reading writer in
    let* sort, panel, title = description db ctx ~feeds ~name copy in
    let+ thread = thread writer copy in
    { Admission.channel = ctx.place.channel.id; sort; speaker = Some author; speaker_name = Some name;
      panel; words = Some words; title = Some title; file = Some audio.file; track = None;
      thread; programme = Some programme; seconds = audio.seconds }

let song writer (ctx : Clock.context) ~speaker ~thread ~listen_for (track : Copy.recording) =
  let* selected = Copy.in_catalog (Database.reading writer) track in
  let* _ = Option.to_result ~none:"The selected recording changed" selected in
  let* programme = Option.to_result ctx.programme ~none:"No programme for the song" in
  let piece =
    { Admission.channel = ctx.place.channel.id; sort = Track; speaker = Some speaker;
      speaker_name = Some (Config.credit ctx.station speaker); panel = false; words = listen_for;
      file = None; track = Some (Radio_station.Track.to_string track.track);
      title = Some (track.artist ^ " - " ^ track.title); thread;
      programme = Some programme; seconds = float_of_int track.seconds } in
  Admission.admit writer piece ~at:ctx.at

let accompany (approval : approval) ctx (line : Admission.admission) voice = function
  | None -> Ok None
  | Some (choice : Copy.song) ->
    let* () = match Copy.song approval.kept.version.copy with
      | Some original when original.offer = choice.offer -> Ok ()
      | Some _ -> Script.credit approval.writer approval.kept.script.sc_id choice.offer
      | None -> Error "The script has no song" in
    let* id = song approval.writer ctx ~speaker:approval.kept.script.sc_author
        ~thread:line.thread ~listen_for:choice.listen_for choice.recording in
    let+ () = Admission.introduce approval.writer ~song:id ~words:voice in
    Some id

let attach writer (queued : Script.kept) =
  match Copy.request queued.version.copy, Script.promised queued with
  | None, None -> Ok ()
  | Some request, Some (id, piece) when String.equal request id ->
    Radio_store_requests.attach writer id piece
  | None, Some _ | Some _, _ -> Error "The queued recording cannot answer this request"

let enqueue (approval : approval) (ctx : Clock.context) ~feeds ~desk audio =
  let { kept; writer; at } = approval in
  if not (Float.equal at ctx.at && String.equal kept.channel ctx.place.channel.id &&
          ctx.place.channel.air.ch_enabled && Bool.equal desk.Review.prepared ctx.station.review_prepared_replies)
  then Error "The recording needs the current channel and settings"
  else
    let* allowed = material (Database.reading writer) desk kept in
    match allowed with
    | Withheld -> Ok None
    | Ready selection ->
      let* piece = line writer ctx ~feeds ~author:kept.script.sc_author kept.version.copy audio in
      let* voice = Admission.admit writer piece ~at in
      let* song = accompany approval ctx piece voice selection in
      let* queued = Script.queue writer kept.script.sc_id ~revision:kept.version.revision ~voice ?song () in
      let* () = attach writer queued in
      let+ () = Script.tell_the_author writer queued ~queued:true ~at in
      Some queued
