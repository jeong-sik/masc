module Actions = Radio_store_script_actions
module Ask = Radio_store_ask
module Changes = Radio_store_script_changes
module Clock = Radio_store_clock
module Command = Radio_store_command
module Config = Radio_station.Config
module Copy = Radio_store_copy
module Database = Radio_store_database
module Instant = Radio_store_instant
module Laws = Radio_scripts_laws
module Pages = Radio_store_script_pages
module Receipts = Radio_store_script_receipts
module Script = Radio_store_script
module Transcript = Radio_store_transcript
module Verdict = Radio_store_script_verdict

open Result.Syntax

type request = Changes.request
let request = Changes.request

type desk = {
  actions : Actions.desk;
  question : Script.kept -> (Verdict.question, string) result;
  context : Script.kept -> (Clock.context, string) result;
  replace : Script.kept -> prior:Copy.recording ->
    Radio_station.Track.t -> (Radio_store_tracks.kept, Command.trouble) result;
  origin : Script.kept -> Copy.song -> (Copy.offer option, string) result;
  invitation : Ask.kept -> (Transcript.t, Command.trouble) result;
}

let stale_script reason = Command.refused "stale_script" reason

let answer db desk (kept : Script.kept) ~at (reply : Copy.answer) =
  let stale () = stale_script "Read radio_inbox again and use the current returned answer to that question" in
  let reader = kept.script.sc_author in
  let* found = Command.failed (Ask.find db reply.ask) in
  match found with
  | Some asked when String.equal asked.ask.ak_channel kept.channel &&
                    String.equal asked.ask.ak_thread reply.in_thread ->
    let* draft = Command.failed (Script.reply_draft db asked ~reader:(Some reader)) in
    (match draft with
     | Some row when row.script = kept.script ->
       let* visible = desk.invitation asked in
       let* valid = Command.failed (Radio_store_talk.sources_stand db reply.sources ~now:at) in
       let* () = if valid then Ok () else stale () in
       let+ last = Command.failed (Script.last_answer db asked ~reader ~now:at) in
       let heard = Option.map (fun (advice : Script.advice) -> advice.about.piece.pc_id) last in
       visible.private_replies, heard
     | None | Some _ -> stale ())
  | None | Some _ -> stale ()

let changes db desk (ctx : Clock.context) (kept : Script.kept) =
  let host = kept.script.sc_author in
  let* today = Command.failed (Radio_store_date.at ctx.station.zone (Instant.second ctx.at)) in
  let choose ~prior track =
    let+ row = desk.replace kept ~prior track in
    Copy.of_track row in
  let heard = Radio_store_aircheck.heard db ctx ~current:desk.actions.current_settings ~host in
  Ok { Changes.today; requires_choice = Config.music_choice_required ctx.station;
       choose; origin = desk.origin kept; heard; answer = answer db desk kept ~at:ctx.at }

let publish writer desk ~installation ~station ~at ~fits ~mark_effect (kept : Script.kept) copy =
  let db = Database.reading writer in
  let id = kept.script.sc_id in
  mark_effect ();
  let* revised = Command.failed (Script.revise writer id ~revision:kept.script.sc_revision copy ~at) in
  let* valid = Command.failed (desk.actions.inputs.usable revised) in
  if not valid then Error (Command.Failed "This revision no longer has its turn")
  else
    let invite () =
      let+ (_ : string) = Command.failed (Script.invite_first writer ~installation ~station
          ~current:desk.actions.current_settings revised ~at) in
      () in
    let retire () =
      let* pending = Command.failed (Script.in_line db ~channel:kept.channel
          ~programme:kept.script.sc_programme ()) in
      Command.failed (desk.actions.retire writer revised pending) in
    let* () = match copy with
      | Copy.Answers _ -> invite ()
      | Copy.Reads _ -> Result.bind (invite ()) retire
      | Copy.Presents _ ->
        let* question = Command.failed (desk.question revised) in
        let* (_ : Verdict.asked) = Command.failed (Verdict.ask writer revised question ~at) in
        retire () in
    let* latest = Command.failed (Script.find db id) in
    let* updated = Option.to_result latest ~none:(Command.Failed "Missing revised script") in
    Pages.after_change db ~fits ~refusal:desk.actions.inputs.refusal updated

let invoke db ~load ~installation ~actor ~now ~mark_effect ~fits request =
  let stale () = stale_script "Use the current revision that came back to you" in
  Command.in_one_piece db ~now (fun writer ~now:at ->
    let db = Database.reading writer in
    let* _ = Command.failed (Instant.exact "script revision" at) in
    let* (station : Config.t), desk = load db ~at in
    let* () = Radio_store_presenters.require_participant station ~by:actor in
    let target = Changes.target request in
    let* kept = Pages.by_id db ~actor target.id in
    if not (Laws.may_rewrite actor target.revision kept.script && desk.actions.current_settings) then stale ()
    else
      let* its_turn = Command.failed (Script.may_be_opened db kept) in
      let* usable = if its_turn then Command.failed (desk.actions.inputs.usable kept) else Ok false in
      if not usable then stale ()
      else
        let* ctx = Command.failed (desk.context kept) in
        if not (Float.equal ctx.at at && ctx.place.channel.air.ch_enabled &&
                String.equal ctx.place.channel.id kept.channel && Option.is_some ctx.programme)
        then stale ()
        else
          let* form = changes db desk ctx kept in
          let* revised = Changes.revise form kept request in
          let author = kept.script.sc_author in
          let* copy = Command.failed (Receipts.bind db ctx ~author revised) in
          let* receipt = Command.failed (Receipts.find db ~usable:desk.actions.inputs.usable
              ~channel:kept.channel ~author ~programme:kept.script.sc_programme ~except:(Some kept.script.sc_id) copy) in
          match receipt with
          | Pending _ | Awaiting_revision | Source_conflict ->
            Command.refused "duplicate_script" "This story already has another pending draft"
          | New ->
            let* () =
              if Laws.unjudged kept.script then
                Radio_store_script_submission.check_song_slot db ctx ~except:kept.script.sc_id copy
              else Ok () in
            publish writer desk ~installation ~station ~at ~fits ~mark_effect kept copy)
