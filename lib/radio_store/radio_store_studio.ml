module Ask = Radio_store_ask
module Clock = Radio_store_clock
module Copy = Radio_store_copy
module Database = Radio_store_database
module Instant = Radio_store_instant
module Laws = Radio_retakes_laws
module Notices = Radio_store_panel_notices
module Panel = Radio_store_panel
module Piece = Radio_store_piece
module Release = Radio_store_script_release
module Script = Radio_store_script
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

let invitation (ctx : Clock.context) ~prepare ~outputs copy =
  let invitation = Copy.guest copy in
  let+ wired = match invitation with
    | Some guest when prepare ->
      let+ binding = Radio_station.Text.port "panel" guest.guest in
      List.mem binding outputs
    | Some _ | None -> Ok false in
  Laws.announce (Option.is_some invitation) ctx.station.review_prepared_replies wired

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

type notice = Quiet | Question of string | Answer of string

let link writer (ctx : Clock.context) (voice : Piece.kept) copy (route : Laws.invitation) =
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
    | None, Laws.No_invitation | Some _, On_start -> Ok Quiet
    | Some guest, Prepare_now ->
      let* words = Option.to_result voice.piece.pc_words ~none:"The recorded question has no words" in
      let prompt = Option.value guest.question ~default:words in
      let* asked = Panel.ask writer ~question:id ~guest:guest.guest ~prompt
          ~review:ctx.station.review_prepared_replies ~at in
      let+ () =
        if Laws.note_return (asked.ask.ak_turn > 1) (ctx.station.panel_buffer_seconds > 0)
             ctx.station.buffer_panel_after_song then
          let* programme = Option.to_result ctx.programme ~none:"No programme for the return" in
          Talk.note_song writer asked ~programme
        else Ok () in
      Question id
    | None, (Prepare_now | On_start) | Some _, No_invitation | _, Missing_route ->
      Error "No route for the approved question"

(* Link first, then observe the actual order. Only a successful trial
   can post the resulting notice. Never send outside the database here. *)
let notify writer (ctx : Clock.context) booth = function
  | Quiet -> Ok ()
  | Answer ask ->
    Result.map ignore (Notices.answered writer ctx.station booth.lines ~ask ~at:ctx.at)
  | Question question ->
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

let stage (approval : Release.approval) ctx ~desk ~feeds booth audio =
  let writer = approval.writer in
  let db = Database.reading writer in
  let* () = answering approval booth in
  let* route = invitation ctx ~prepare:booth.prepare ~outputs:booth.lines.outputs approval.kept.version.copy in
  let* result = Release.enqueue approval ctx ~desk ~feeds audio in
  let* queued = Option.to_result result ~none:"The approved material changed inside its writer" in
  let* voice = Option.to_result queued.voice ~none:"No queued voice for the approved recording" in
  let copy = queued.version.copy in
  let* message = link writer ctx voice copy route in
  let* window = need db ctx ~feeds copy ~selection:(Copy.song copy) in
  let* handoff, order = booth.order voice in
  let* place = Radio_store_recording_order.place db ctx ~handoff ~tick:booth.tick ~voice:voice.piece.pc_id
      window order in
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
