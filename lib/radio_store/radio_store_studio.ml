module Admission = Radio_store_admission
module Ask = Radio_store_ask
module Command = Radio_store_command
module Clock = Radio_store_clock
module Copy = Radio_store_copy
module Database = Radio_store_database
module Instant = Radio_store_instant
module Laws = Radio_retakes_laws
module Notices = Radio_store_panel_notices
module Order = Radio_store_recording_order
module Panel = Radio_store_panel
module Piece = Radio_store_piece
module Release = Radio_store_script_release
module Script = Radio_store_script
module Speech = Radio_store_speech
module Talk = Radio_store_talk
module Window = Radio_store_recording_window

open Result.Syntax

type booth = {
  prepare : bool;
  lines : Notices.lines;
  on_duty : Ask.kept -> (bool, string) result;
  ready : Piece.kept -> bool;
  tick : float;
  order : Piece.kept -> (float * Piece.kept list, string) result;
}

type outcome = Published of Script.kept | Postponed of string | Withdrawn

let route_for ~review ~prepare ~outputs copy =
  let invitation = Copy.guest copy in
  let+ wired = match invitation with
    | Some guest when prepare ->
      let+ binding = Radio_station.Text.port "panel" guest.guest in
      List.mem binding outputs
    | Some _ | None -> Ok false in
  Laws.announce (Option.is_some invitation) review wired

let invitation (ctx : Clock.context) ~prepare ~outputs copy =
  route_for ~review:ctx.station.review_prepared_replies ~prepare ~outputs copy

let need db ctx ~feeds copy ~selection =
  match copy, selection with
  | Copy.Reads { story; _ }, None ->
    let* item = Release.publication db ctx ~feeds story in
    if item.permission = May_read then Ok (Window.Finish (Option.map Instant.instant item.deadline))
    else Error "The current bulletin is not available for publication"
  | Presents _, Some song -> Ok (Window.Introduction { song; requested = Option.is_some (Copy.request copy) })
  | Presents _, None ->
    if Option.is_some (Copy.guest copy) then Ok Window.Conversation else Ok (Window.Finish None)
  | Answers _, None -> Ok Window.Conversation
  | (Reads _ | Answers _), Some _ -> Error "Only a presenter can introduce a recording"

(* The answer must belong to this question before queueing changes
   its state. A reassigned invitation cannot borrow an old approval. *)
let answering (approval : Release.approval) booth =
  let db = Database.reading approval.writer and kept = approval.kept in
  match kept.version.copy with
  | Presents _ | Reads _ -> Ok ()
  | Answers { about; _ } ->
    let* found = Ask.find db about.ask in
    let* asked = Option.to_result found ~none:"The invitation is gone" in
    let reader = Some kept.script.sc_author in
    let* draft = if Radio_panel_laws.preview_for reader (Ask.exchange asked)
      then Script.reply_draft db asked ~reader else Ok None in
    match draft with
    | Some same when same.script = kept.script && String.equal asked.ask.ak_thread about.in_thread ->
      let* allowed = booth.on_duty asked in
      if allowed then Talk.check_sources db about.sources ~now:approval.at
      else Error "The invitation has left the programme"
    | None | Some _ -> Error "The approved answer no longer belongs to this invitation"

type notice = Quiet | Question of Ask.kept | Registered of Ask.kept | Answer of string

let link writer (ctx : Clock.context) (voice : Piece.kept) copy (route : Laws.invitation) ~scripted ~review =
  let at = ctx.at and id = voice.piece.pc_id in
  match copy with
  | Copy.Answers { about; _ } ->
    let answer = Panel.Answers { reply = id; callout = about.callout; shared = about.shared } in
    let* saved = Panel.decide writer about.ask answer ~at in
    if not saved then Error "The invitation closed before the answer was queued"
    else
      let+ () = Talk.attach_sources writer ~reply:id about.sources in
      Answer about.ask
  | Reads _ | Presents _ ->
    match Copy.guest copy, route with
    | None, Laws.No_invitation -> Ok Quiet
    | Some guest, (On_start | Prepare_now) when Laws.register_question scripted route ->
      let* words = Option.to_result voice.piece.pc_words ~none:"The recorded question has no words" in
      let prompt = Option.value guest.question ~default:words in
      let* asked = Panel.ask writer ~question:id ~guest:guest.guest ~prompt
          ~review ~at in
      let+ () =
        if route = Prepare_now && Laws.note_return (asked.ask.ak_turn > 1) (ctx.station.panel_buffer_seconds > 0)
             ctx.station.buffer_panel_after_song then
          let* programme = Option.to_result ctx.programme ~none:"No programme for the return" in
          Talk.note_song writer asked ~programme
        else Ok () in
      if route = Prepare_now then Question asked else Registered asked
    | Some _, On_start -> Ok Quiet
    | None, (Prepare_now | On_start) | Some _, (No_invitation | Prepare_now) | _, Missing_route ->
      Error "No route for the question"

(* Link first, then observe the actual order. Only a successful trial
   can post the resulting notice. Never send outside the database here. *)
let notify writer (ctx : Clock.context) booth = function
  | Quiet | Registered _ -> Ok ()
  | Answer ask ->
    Result.map ignore (Notices.answered writer ctx.station booth.lines ~ask ~at:ctx.at)
  | Question asked ->
    let* question = Option.to_result asked.ask.ak_question ~none:"The invitation lost its question" in
    let fits (line : Piece.kept) =
      if String.equal line.piece.pc_id question && booth.ready line then Ok true
      else Error "The prepared question has lost its recording" in
    let on_duty asked =
      let* current = booth.on_duty asked in
      if current then Ok true else Error "The guest is no longer on duty" in
    Result.map ignore (Notices.invite writer booth.lines ~channel:ctx.place.channel.id ~question
        ~prepare:booth.prepare ~on_duty ~fits ~at:ctx.at)

type refusal = No_airtime | Later of string

let reason : Laws.placement -> string = function
  | Guest_booked -> "The guest is booked on another channel"
  | Cuts_request -> "The reply would displace a listener request"
  | Wait_for_queue | Cannot_finish | In_place -> "Waiting for room before handover"

let placement ?introduced db ctx booth (voice : Piece.kept) window =
  let* handoff, order = booth.order voice in
  Order.place ?introduced db ctx ~handoff ~tick:booth.tick ~voice:voice.piece.pc_id window order

let stage (approval : Release.approval) ctx ~desk ~feeds booth audio =
  let writer = approval.writer in
  let db = Database.reading writer in
  let* () = answering approval booth in
  let* route = invitation ctx ~prepare:booth.prepare ~outputs:booth.lines.outputs approval.kept.version.copy in
  let* result = Release.enqueue approval ctx ~desk ~feeds audio in
  let* queued = Option.to_result result ~none:"The approved material changed inside its writer" in
  let* voice = Option.to_result queued.voice ~none:"No queued voice for the approved recording" in
  let copy = queued.version.copy in
  let* message = link writer ctx voice copy route ~scripted:true ~review:ctx.station.review_prepared_replies in
  let* window = need db ctx ~feeds copy ~selection:(Copy.song copy) in
  let* place = placement db ctx booth voice window in
  match Laws.release_action_for place with
  | Keep_recording ->
    let+ () = notify writer ctx booth message in
    Ok queued
  | Postpone_recording -> Ok (Error (Later (reason place)))
  | Withdraw_recording -> Ok (Error No_airtime)

let publish (approval : Release.approval) ctx ~desk ~feeds booth audio =
  let writer = approval.writer in
  let* result = Database.trial writer (fun () -> stage approval ctx ~desk ~feeds booth audio) in
  match result with
  | Ok queued -> Ok (Published queued)
  | Error (Later reason) -> Ok (Postponed reason)
  | Error No_airtime ->
    let* result = Database.trial writer (fun () ->
      let* removed = Script.withdraw writer approval.kept.script.sc_id ~reason:"no_airtime" ~at:approval.at in
      if removed then Ok (Ok Withdrawn) else Error "The approval could not be withdrawn") in
    result

type queued = {
  voice : Piece.kept option;
  song : Piece.kept option;
  ask : Ask.kept option;
}

let stored db id =
  let* found = Piece.find db id in
  Option.to_result found ~none:"Missing piece after admission"

let attach writer listener piece =
  match listener with
  | None -> Ok ()
  | Some id -> Radio_store_requests.attach writer id piece

let standalone writer ctx booth (plan : Speech.plan) track =
  let db = Database.reading writer in
  let* id = Release.song writer ctx ~speaker:plan.speaker ~thread:None ~listen_for:None (Copy.of_track track) in
  let* song = stored db id in
  let* () = attach writer plan.listener song in
  let* handoff, order = booth.order song in
  let* allowed = Order.song ctx ~handoff ~id ~requested:(Option.is_some plan.listener) order in
  if allowed then Ok (Ok { voice = None; song = Some song; ask = None })
  else Ok (Error Laws.Wait_for_queue)

let spoken writer (ctx : Clock.context) booth (plan : Speech.plan) (line : Speech.line) audio =
  let db = Database.reading writer in
  let copy = Speech.copy line in
  let* route = route_for ~review:false ~prepare:booth.prepare ~outputs:booth.lines.outputs copy in
  let* piece = Release.line writer ctx ~feeds:None ~author:plan.speaker copy audio in
  let* words = Admission.admit writer piece ~at:ctx.at in
  let* voice = stored db words in
  let* song = match line.about.song with
    | None -> Ok None
    | Some pick ->
      let* id = Release.song writer ctx ~speaker:plan.speaker ~thread:piece.thread
          ~listen_for:pick.listen_for pick.recording in
      let* () = Admission.introduce writer ~song:id ~words in
      let+ row = stored db id in
      Some row in
  let* () = attach writer plan.listener (Option.value song ~default:voice) in
  let* message = link writer ctx voice copy route ~scripted:false ~review:false in
  let* window = need db ctx ~feeds:None copy ~selection:line.about.song in
  let introduced = match song, line.about.song with
    | Some row, Some pick ->
      let requested = Option.is_some plan.listener || Option.is_some (Copy.request copy) in
      let deadline = Option.map (fun (offer : Copy.offer) -> offer.deadline) pick.offer in
      Some (row.piece.pc_id, requested, deadline)
    | _ -> None in
  let* place = placement ?introduced db ctx booth voice window in
  match place with
  | In_place ->
    let+ () = notify writer ctx booth message in
    let ask = match message with
      | Question asked | Registered asked -> Some asked
      | Answer _ | Quiet -> None in
    Ok { voice = Some voice; song; ask }
  | Wait_for_queue | Cannot_finish | Guest_booked | Cuts_request -> Ok (Error place)

let direct immediate booth ~audio ~mark_effect ~finish =
  Speech.use immediate (fun writer ctx plan ->
    let* result = Command.failed (Database.trial writer (fun () ->
      let* staged = match plan.speech, plan.selected, audio with
        | None, Some track, None -> standalone writer ctx booth plan track
        | Some line, _, Some take -> spoken writer ctx booth plan line take
        | None, None, None | None, _, Some _ | Some _, _, None ->
          Error "The supplied recording does not match the microphone turn" in
      match staged with
      | Error place -> Ok (Error place)
      | Ok queued -> Result.map Result.ok (finish queued))) in
    match result with
    | Ok reply ->
      mark_effect ();
      Ok reply
    | Error place -> Command.refused "no_airtime" (reason place))
