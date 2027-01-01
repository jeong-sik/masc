module Actions = Radio_store_script_actions
module Clock = Radio_store_clock
module Command = Radio_store_command
module Config = Radio_station.Config
module Copy = Radio_store_copy
module Database = Radio_store_database
module Form = Radio_store_script_form
module Laws = Radio_scripts_laws
module Pages = Radio_store_script_pages
module Presenters = Radio_store_presenters
module Programme = Radio_store_script_programme
module Receipts = Radio_store_script_receipts
module Requests = Radio_store_requests
module Script = Radio_store_script
module Track = Radio_station.Track
module Verdict = Radio_store_script_verdict

open Result.Syntax

type desk = {
  actions : Actions.desk;
  outputs : string list;
  limits : bool;
  question : Script.kept -> (Verdict.question, string) result;
  origin : Copy.song -> (Copy.offer option, string) result;
  follow : Copy.presenter -> reply:string -> (unit, Command.trouble) result;
  music : Copy.song -> reserve:bool -> planned:bool -> for_request:bool -> (unit, Command.trouble) result;
}

type outcome = No_review | Repeated of Yojson.Safe.t | Filed of Yojson.Safe.t

let invalid reason = Command.refused "invalid_input" reason

let unreserved db (desk : desk) ~channel ~listener =
  match listener with
  | None -> Ok ()
  | Some id ->
    let* held = Command.failed (Script.requests_kept db ~channel ~request:id ()) in
    let rec free = function
      | [] -> Ok ()
      | other :: rest ->
        let* current = Command.failed (desk.actions.inputs.current other) in
        if current then invalid "Another draft is already answering this listener" else free rest in
    free held

let request db desk ~channel (about : Copy.presenter) =
  match about.request with
  | None -> Ok ()
  | Some id ->
    let song = Option.map (fun (s : Copy.song) -> Track.to_string s.recording.track) about.song in
    let* _ = Requests.claimable db id ~channel ?song () in
    unreserved db desk ~channel ~listener:about.request

let music db (ctx : Clock.context) desk ~scripted ~planned (about : Copy.presenter) =
  match about.song with
  | None -> Ok ()
  | Some song ->
    let station = ctx.station in
    let choice = Laws.asks_permission scripted (Config.music_choice_required station)
        (Option.is_some about.request) in
    if choice && Option.is_none song.station_music then
      Command.refused "station_music_choice_required" "Say whether the station may substitute a recording"
    else
      let* live = Command.failed (Radio_store_mode.on_air db) in
      let reserve = Laws.check_reservation desk.limits station.one_song_ahead live in
      desk.music song ~reserve ~planned ~for_request:(Option.is_some about.request)

let check_note db ctx ~current ~author = function
  | None -> Ok ()
  | Some (note : Copy.reflection) ->
    let* current = Command.failed (Radio_store_aircheck.heard db ctx ~current ~host:author note.heard) in
    if current then Ok ()
    else Command.refused "stale_self_review" "Choose one of your own recently completed lines"

(* The copy answers the call that waits for its presenter, whatever a patch
   makes of it later. *)
let filed writer desk (draft : Script.kept) =
  let db = Database.reading writer in
  let* pending = Script.in_line db ~channel:draft.channel ~programme:draft.script.sc_programme () in
  let* () = match List.find_opt Script.is_presenters pending with
    | Some front when String.equal front.script.sc_id draft.script.sc_id -> desk.actions.retire writer front pending
    | None | Some _ -> Ok () in
  let* saved = Script.find db draft.script.sc_id in
  Option.to_result saved ~none:"The submitted script disappeared"

let first writer ~author (ctx : Clock.context) desk (programme : Programme.t) copy ~mark_effect =
  let at = ctx.at and channel = ctx.place.channel.id in
  let* id = Database.fresh_id writer in
  mark_effect ();
  let* draft = Script.add writer ~id ~channel ~author ~programme:programme.id ~context:programme.context copy ~at in
  let* usable = desk.actions.inputs.usable draft in
  if not usable then Error "The submitted copy lost its turn inside the writer"
  else
    let* question = desk.question draft in
    let* (_ : Verdict.asked) = Verdict.ask writer draft question ~at in
    filed writer desk draft

let again writer desk kept ~at ~mark_effect =
  mark_effect ();
  let* question = desk.question kept in
  let* (_ : Verdict.asked) = Verdict.ask_again writer kept question ~at in
  filed writer desk kept

let check_song_slot db (ctx : Clock.context) ?except copy =
  let planned = match ctx.place.on_air.show with
    | Some show -> show.sh_about.review_music_breaks
    | None -> false in
  let for_request = Option.is_some (Copy.request copy) in
  if Option.is_none (Copy.song copy) || not (ctx.station.one_song_ahead || (planned && for_request))
  then Ok ()
  else
    let channel = ctx.place.channel.id in
    let* live = Command.failed (Radio_store_mode.on_air db) in
    if not live then Ok ()
    else
      let station_songs = List.is_empty ctx.station.timed_minutes in
      let* queued = Command.failed (Script.queued_song db ~channel ~station_songs ~for_request) in
      let* taken = if queued then Ok true else
        Command.failed (Script.next_song_kept db ~channel ?but:except ~stand_in:false ~for_request ()) in
      if taken then Command.refused "next_song_reserved" "Wait for the booked song to start or be withdrawn"
      else Ok ()

let check_follow desk (about : Copy.presenter) =
  match about.continues with
  | None -> Ok ()
  | Some reply -> desk.follow about ~reply

let submit writer (ctx : Clock.context) ~desk ~author ~scripted ~planned ~mark_effect ~fits
    (about : Copy.presenter) ~reflection ~words =
  let copy = Copy.Presents { about; words; reflection } in
  let db = Database.reading writer and channel = ctx.place.channel.id in
  let* assigned = Command.failed (Programme.assigned db ctx ~outputs:desk.outputs ~reader:false author) in
  if not assigned then Command.refused "not_authorized" "This programme cannot accept a draft from this presenter"
  else
    let* programme = Command.failed (Programme.of_context ctx) in
    let* prior = Command.failed (Receipts.find db ~usable:desk.actions.inputs.usable
        ~channel ~author ~programme:programme.id ~except:None copy) in
    let page = Pages.after_change db ~fits ~refusal:desk.actions.inputs.refusal in
    match prior with
    (* Nobody judged these words, and their author stands by them. *)
    | Pending kept when Laws.unjudged kept.script ->
      let* () = check_song_slot db ctx ~except:kept.script.sc_id kept.version.copy in
      let* kept = Command.failed (again writer desk kept ~at:ctx.at ~mark_effect) in
      Result.map (fun result -> Filed result) (page kept)
    | Pending kept -> Result.map (fun result -> Repeated result) (page kept)
    | Source_conflict ->
      Command.refused "pending_script" "These words have different source details on file. Revise after feedback."
    | Awaiting_revision ->
      Command.refused "pending_script" "Revise the returned introduction with drop_track and new consent"
    | New ->
      let* () = check_follow desk about in
      let* () = check_note db ctx ~current:desk.actions.current_settings ~author reflection in
      let* () = check_song_slot db ctx copy in
      let* () = music db ctx desk ~scripted ~planned about in
      let* () = request db desk ~channel about in
      let* kept = Command.failed (first writer ~author ctx desk programme copy ~mark_effect) in
      Result.map (fun result -> Filed result) (page kept)

let credit db desk (about : Copy.presenter) =
  match about.song with
  | None -> Ok about
  | Some song ->
    let* track = Command.failed (Copy.in_catalog db song.recording) in
    if Option.is_none track then invalid "This recording is no longer in the verified catalogue"
    else
      let* offer = Command.failed (desk.origin { song with offer = None }) in
      Ok { about with song = Some { song with offer } }

(* A listener's selection is authoritative. For a written request the host
   explicitly returns one delivered choice. Search ranking is not evidence. *)
let check_break db (ctx : Clock.context) ~author ~scripted ~has_note ~question
    ~request_choice_id (about : Copy.presenter) =
  match about.song, about.request with
  | _ when Option.is_some request_choice_id &&
           (scripted || question || Option.is_none about.song || Option.is_none about.request) ->
    invalid "A request choice belongs to a live song introduction for a written request"
  | None, _ -> Ok ()
  | Some _, _ when Laws.planned_break scripted has_note question -> Ok ()
  | Some song, Some id when not question ->
    let channel = ctx.place.channel.id in
    let selected = Track.to_string song.recording.track in
    let* request = Requests.claimable db id ~channel ~song:selected () in
    (match scripted, request.request.rq_song, ctx.programme with
     | true, _, _ -> Ok ()
     | false, Some _, _ ->
       if Option.is_some request_choice_id then invalid "Use the listener's own selection" else Ok ()
     | false, None, None -> invalid "This request needs a current programme"
     | false, None, Some programme ->
       Requests.require_choice db request ~presenter:author ~programme ~choice_id:request_choice_id song.recording.track)
  | Some _, _ ->
    invalid "Submit a planned music break with a script and a private reason, after the guest has answered"

let present writer (ctx : Clock.context) ~desk ~author ~delivery ~consent ~request_choice_id ~mark_effect ~fits
    ~words ~reflection (about : Copy.presenter) =
  let db = Database.reading writer and station = ctx.station in
  let scripted = delivery = Config.Scripted in
  let by = Some author in
  let* () = Presenters.require_participant station ~by in
  let* () = Presenters.require_authority db station ctx.place.channel ~by ~at:ctx.at in
  let* _ = Command.failed (Radio_store_instant.exact "script submission" ctx.at) in
  let planned, review = match ctx.place.on_air.show with
    | Some show -> show.sh_about.review_music_breaks, show.sh_about.review_panel_sources
    | None -> false, false in
  let question = Option.is_some about.invites in
  let needs_report = Laws.needs_report review question (Option.is_some about.thread) in
  let has_note = Option.is_some (Option.bind about.song (fun song -> song.note)) in
  if not consent then invalid "Explicit consent is required for spoken audio"
  else if not (desk.actions.current_settings && ctx.place.channel.air.ch_enabled && Option.is_some ctx.programme) then
    Command.refused "queue_changed" "Read the current station and programme again"
  else if not scripted && (has_note || Option.is_some reflection || Option.is_some about.excerpt) then
    invalid "Notes, excerpts and personal observations belong to scripted delivery"
  else
    let* () = if planned || Option.is_some request_choice_id then
        check_break db ctx ~author ~scripted ~has_note ~question ~request_choice_id about
      else Ok () in
    let* () = match Form.eligible ~scripted ~needs_report about.citation with
      | Error why -> invalid why
      | Ok () -> Ok () in
    let* about = credit db desk about in
    let offered = Option.is_some (Option.bind about.song (fun song -> song.offer)) in
    let draft = Copy.Presents { about; words; reflection } in
    let* words = Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason })
        (Form.spoken draft words) in
    let* about = Command.failed (Receipts.prepare db ctx ~author ~words ~reflection about) in
    match Laws.destination_for scripted offered (Option.is_some about.citation) (Option.is_some about.repeats) with
    | Microphone ->
      let+ () = check_follow desk about in
      No_review
    | Needs_script -> Command.refused "review_required" "An offered recording needs independent review"
    | Editor -> submit writer ctx ~desk ~author ~scripted ~planned ~mark_effect ~fits
        about ~reflection ~words
