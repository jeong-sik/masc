module Clock = Radio_store_clock
module Command = Radio_store_command
module Config = Radio_station.Config
module Copy = Radio_store_copy
module Database = Radio_store_database
module Date = Radio_store_date
module Form = Radio_store_script_form
module Instant = Radio_store_instant
module Intro = Radio_store_introduction
module Laws = Radio_speech_laws
module Mode = Radio_store_mode
module Piece = Radio_store_piece
module Presenters = Radio_store_presenters
module Request = Radio_store_speech_request
module Submission = Radio_store_script_submission
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

open Result.Syntax

type tool = Request.tool = Speak | Play
type request = Request.t

let request = Request.read
let channel (r : request) = r.channel
let track (r : request) = r.track

type checks = {
  revision : string;
  needs_intro : bool;
  before : unit -> (Piece.kept option * bool, string) result;
  guest : string -> (bool, string) result;
  thread : string -> (bool, string) result;
  excerpt : string -> (bool, string) result;
}

type line = {
  words : string;
  consent : bool;
  intention : Laws.turn;
  delivery : Config.delivery;
  request_choice_id : string option;
  about : Copy.presenter;
  reflection : Copy.reflection option;
}

let copy line = Copy.Presents { words = line.words; reflection = line.reflection; about = line.about }

type plan = {
  channel : string;
  programme : string;
  actor : string option;
  speaker : string;
  listener : string option;
  selected : Tracks.kept option;
  speech : line option;
}

type immediate = {
  writer : Database.writing;
  context : Clock.context;
  plan : plan;
  mutable used : bool;
}

type intake =
  | Preview of plan
  | Record of plan
  | Immediate of immediate
  | Filed of Yojson.Safe.t
  | Repeated of Yojson.Safe.t

let planned current = current.plan

let use current admit =
  if current.used then Error (Command.Failed "This microphone turn has already been used")
  else begin
    current.used <- true;
    admit current.writer current.context current.plan
  end

let invalid message = Command.refused "invalid_input" message
let checked = function Ok value -> Ok value | Error reason -> invalid reason

let require check = function
  | None -> Ok ()
  | Some id ->
    let* allowed = Command.failed (check id) in
    if allowed then Ok () else Command.refused "queue_changed" "Read the current programme and conversation again"

let invitation (ctx : Clock.context) checks ~actor ~speaker (r : request) (said : Request.spoken) =
  let asking = Option.is_some said.guest and continuing = Option.is_some said.thread in
  let choice = Laws.intention ctx.station.explicit_panel_turns continuing asking said.closing
      (Option.is_some said.prompt) in
  let suggestion = Laws.suggestion (Option.is_some actor) (Option.is_some r.revision)
      (Option.is_some r.track) (said.delivery = Some Config.Scripted) choice in
  if choice = Invalid_turn then
    invalid "Name a guest for a question, or use no_reply with the thread for a solo line"
  else if Option.is_some said.reply && not suggestion then
    invalid "Use the suggested thread and queue revision, and scripted delivery for a solo response without a song"
  else if Option.equal String.equal said.guest (Some speaker) then invalid "You cannot invite yourself"
  else
    let* () = require checks.guest said.guest in
    let+ () = require checks.thread said.thread in
    choice, Option.map (fun guest -> { Copy.guest; question = said.prompt }) said.guest

let reference (ctx : Clock.context) ~actor ~scripted (said : Request.spoken) =
  let review = match ctx.place.on_air.show with
    | Some show -> show.sh_about.review_panel_sources
    | None -> false in
  let inviting = Option.is_some said.guest in
  let needs_report = Radio_scripts_laws.needs_report review inviting (Option.is_some said.thread) in
  let* citation = match said.citation with
    | None -> Ok None
    | Some source ->
      let* today = Command.failed (Date.at ctx.station.zone (Instant.second ctx.at)) in
      let+ citation = checked (Form.citation ~today source) in
      Some citation in
  let+ () = checked (Form.eligible ~scripted:(scripted && Option.is_some actor) ~needs_report citation) in
  citation

let introduction (ctx : Clock.context) checks ~actor ~speaker (r : request) selected (said : Request.spoken) =
  let delivery = match said.delivery, actor with
    | Some delivery, _ -> delivery
    | None, Some _ -> ctx.station.script_delivery
    | None, None -> Config.Ad_lib in
  let scripted = delivery = Config.Scripted in
  let* () =
    if Option.is_some said.request_choice_id && (scripted || Option.is_none actor) then
      invalid "Only a presenter's live introduction takes a request choice"
    else Ok () in
  let* intention, invites = invitation ctx checks ~actor ~speaker r said in
  let* citation = reference ctx ~actor ~scripted said in
  let* () =
    if Option.is_some said.excerpt && (not scripted || Option.is_none actor) then
      invalid "An excerpt requires a presenter's scripted introduction"
    else require checks.excerpt said.excerpt in
  let alternative = Laws.substitution scripted (Option.is_some selected) (Option.is_some r.listener) in
  if said.alternative = Some true && not alternative then
    invalid "Station alternatives require a scripted song without a listener request"
  else if not scripted && (Option.is_some said.note || Option.is_some said.reflection) then
    invalid "Use a script to include private observations or a music note"
  else
    let station_music = if Option.is_some r.listener then None else said.alternative in
    let selected = Option.map Copy.of_track selected in
    let song = Option.map (fun recording ->
      { Copy.recording; listen_for = said.cue; station_music; note = said.note; offer = None }) selected in
    let previous () =
      let* last, waiting = Command.failed (checks.before ()) in
      checked (Intro.previous ~channel:ctx.place.channel.id ~waiting last) in
    let+ words, follows = Intro.expand ~selected ~previous said.original in
    let about = { Copy.song; follows; request = r.listener; thread = said.thread; invites; citation;
                  excerpt = said.excerpt; continues = said.reply; repeats = None } in
    { words; consent = said.consent; intention; delivery; request_choice_id = said.request_choice_id;
      about; reflection = said.reflection }

let select db = function
  | None -> Ok None
  | Some id ->
    let* found = Command.failed (Tracks.find db id) in
    if Option.is_some found then Ok found else invalid "Choose a track from the verified catalogue"

let prepare db (ctx : Clock.context) ~checks ~actor (r : request) =
  let station = ctx.station and channel = ctx.place.channel in
  let* _ = Command.failed (Instant.exact "speech request" ctx.at) in
  let* () = Presenters.require_participant station ~by:actor in
  let* () = Presenters.require_authority db station channel ~by:actor ~at:ctx.at in
  if not channel.air.ch_enabled ||
     not (Option.fold ~none:true ~some:(String.equal channel.id) r.channel) then
    invalid "Choose an enabled channel"
  else if not (Option.fold ~none:true ~some:(String.equal checks.revision) r.revision) then
    Command.refused "queue_changed" "Read the current queue before resubmitting"
  else
    let* programme = Option.to_result ctx.programme
        ~none:(Command.Refused { code = "programme_changed"; reason = "The programme has ended" }) in
    let speaker = List.find_map Fun.id [ actor; ctx.place.presenter; station.default_host ]
      |> Option.value ~default:"station" in
    let* selected = select db r.track in
    let* speech = match r.speech with
      | Some said -> Result.map Option.some (introduction ctx checks ~actor ~speaker r selected said)
      | None ->
        let planned = match ctx.place.on_air.show with
          | Some show -> show.sh_about.review_music_breaks
          | None -> false in
        if Laws.unintroduced (Option.is_some actor) checks.needs_intro planned then Ok None
        else Command.refused "introduction_required" "Introduce the track before playing it" in
    let+ () = match r.listener with
      | None -> Ok ()
      | Some request ->
        let song = Option.map Track.to_string r.track in
        Result.map ignore (Radio_store_requests.claimable db request ~channel:channel.id ?song ()) in
    { channel = channel.id; programme; actor; speaker; listener = r.listener; selected; speech }

(* Always compare the actual recording. A replacement file with the
   same artist and title must not inherit an earlier spoken endorsement. *)
let same_track (a : Tracks.kept) (b : Tracks.kept) =
  Copy.matches a (Copy.of_track b) && String.equal a.address b.address && a.about.de_file = b.about.de_file

let confirm old fresh =
  if not (String.equal old.channel fresh.channel && String.equal old.programme fresh.programme &&
          old.actor = fresh.actor && String.equal old.speaker fresh.speaker) then
    Command.refused "programme_changed" "The speaker or programme changed during recording"
  else if not (Option.equal same_track old.selected fresh.selected) then
    Command.refused "recording_changed" "The selected recording changed"
  else if Option.bind old.speech (fun line -> line.about.follows) <>
          Option.bind fresh.speech (fun line -> line.about.follows) then
    Command.refused "previous_song_changed" "Review the new preceding recording before speaking"
  else if old.listener <> fresh.listener || old.speech <> fresh.speech then
    Command.refused "queue_changed" "The introduction or the conversation changed"
  else Ok ()

let receive writer ctx ~checks ~actor ~desk ~mark_effect ~fits ~recorded request =
  let db = Database.reading writer in
  let* plan = prepare db ctx ~checks ~actor request in
  let* () = match recorded with Some first -> confirm first plan | None -> Ok () in
  let* mode = Command.failed (Mode.read db) in
  let desk = desk plan in
  let immediate () =
    let song = match plan.speech with
      | Some line -> line.about.song
      | None -> Option.map (fun row ->
          { Copy.recording = Copy.of_track row; listen_for = None; note = None;
            station_music = None; offer = None }) plan.selected in
    let* () = Submission.unreserved db desk ~channel:plan.channel ~listener:plan.listener in
    let* () = match song with
      | None -> Ok ()
      | Some song -> desk.music song ~reserve:true ~planned:false ~for_request:(Option.is_some plan.listener) in
    match plan.speech, recorded with
    | Some _, None -> Ok (Record plan)
    | Some _, Some _ | None, _ -> Ok (Immediate { writer; context = ctx; plan; used = false }) in
  if mode = Rehearsal then Ok (Preview plan)
  else match plan.speech, actor with
    | None, _ -> immediate ()
    | Some line, None ->
      if line.delivery = Scripted || Option.is_some line.about.citation then
        invalid "Only a presenter can submit a script to the editor"
      else immediate ()
    | Some line, Some author ->
      let* result = Submission.present writer ctx ~desk ~author ~delivery:line.delivery
          ~consent:line.consent ~request_choice_id:line.request_choice_id
          ~mark_effect ~fits ~words:line.words ~reflection:line.reflection line.about in
      match result with
      | No_review -> immediate ()
      | Filed page -> Ok (Filed page)
      | Repeated page -> Ok (Repeated page)
