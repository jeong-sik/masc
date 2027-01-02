module Ask = Radio_store_ask
module Clock = Radio_store_clock
module Command = Radio_store_command
module Copy = Radio_store_copy
module Database = Radio_store_database
module Form = Radio_store_guest_form
module Instant = Radio_store_instant
module Invitation = Radio_store_invitation
module Laws = Radio_panel_laws
module Notices = Radio_store_panel_notices
module Pages = Radio_store_script_pages
module Panel = Radio_store_panel
module Programme = Radio_store_script_programme
module Retraction = Radio_store_retraction
module Script = Radio_store_script
module Talk = Radio_store_talk
module Verdict = Radio_store_script_verdict

open Result.Syntax

type observation = {
  context : Clock.context;
  preparing : bool;
  revision : string option;
  sources : string list;
  can_mix : bool;
  available : string -> (bool, string) result;
}

type desk = {
  current : bool;
  station : Radio_station.Config.t;
  lines : Notices.lines;
  observe : Ask.kept -> event:string option -> (observation option, string) result;
  question : Script.kept -> (Verdict.question, string) result;
  refusal : Script.kept -> string option;
}

type request = Form.t
type recording = {
  form : request;
  actor : string option;
  programme : string;
  item : Ask.kept;
  prepared : bool;
  words : string;
  about : Copy.answer;
  identity : Radio_store_fields.fields option;
}

type outcome =
  | Record of recording
  | Filed of Yojson.Safe.t
  | Repeated of Yojson.Safe.t
  | Declined of Yojson.Safe.t

let request = Form.read
let id (form : request) = form.id
let invalid message = Command.refused "invalid_input" message
let stale () = Command.refused "invitation_changed" "Read the same invitation again before answering"

let locate db desk ~actor ~installation ~at (form : request) =
  let* () = Radio_store_presenters.require_participant desk.station ~by:actor in
  match form.delivery with
  | None ->
    let* found = Command.failed (Ask.find db form.id) in
    (match found with
     | Some item when Option.fold actor ~none:true ~some:(String.equal item.ask.ak_guest) ->
       Ok (item, None)
     | None | Some _ -> stale ())
  | Some (delivery, expected) ->
    let* result = Invitation.read db desk.station ~installation ~actor ~outputs:desk.lines.outputs ~now:at delivery in
    match result with
    | Pending q when String.equal q.item.ask.ak_id form.id -> Ok (q.item, Some (q, expected))
    | Final _ | Pending _ -> stale ()

(* An inbox delivery binds this guest, event, installation, source and
   visible evidence. Do not accept a revision from another invitation. *)
let read db desk ~actor ~installation ~at form =
  let* _ = Command.failed (Instant.exact "guest reply" at) in
  let* item, delivery = locate db desk ~actor ~installation ~at form in
  let* live = Command.failed (Radio_store_mode.on_air db) in
  let* visible =
    if desk.current && live && Laws.undecided item.ask.ak_state then
      let event = Option.map (fun ((q : Invitation.question), _) -> q.event) delivery in
      Command.failed (desk.observe item ~event)
    else Ok None in
  let exchange = Ask.exchange item in
  match visible, Laws.question exchange with
  | Some view, Some source ->
    let ctx = view.context in
    let cutoff = Instant.parts (at -. float_of_int ctx.station.panel_ask_timeout_seconds) in
    let eligible = if view.preparing then Laws.preview_for actor exchange else Laws.began source in
    if not (Float.equal ctx.at at && ctx.station = desk.station && ctx.place.channel.air.ch_enabled &&
            Laws.belongs ctx.place.channel.id ctx.programme source && Laws.named item.ask.ak_question source.pc_id &&
            Laws.usable cutoff exchange && eligible) then stale ()
    else
      let* programme = Option.to_result ctx.programme
          ~none:(Command.Refused { code = "programme_changed"; reason = "The guest's programme has ended" }) in
      (match delivery, view.revision with
       | None, None -> Ok (item, view, programme, None)
       | Some (q, expected), Some seen when String.equal seen expected ->
         let identity = ("question_revision", `String seen) :: q.identity in
         Ok (item, view, programme, Some identity)
       | None, Some _ | Some _, _ -> stale ())
  | None, _ | Some _, None -> stale ()

let callout view (a : Laws.ask) = function
  | None -> Ok ()
  | Some next when String.equal next a.ak_guest || String.equal next a.ak_host ->
    invalid "Name another guest, or leave the next turn to the presenter"
  | Some next ->
    let* available = Command.failed (view.available next) in
    if available then Ok () else invalid "This guest is not available for the next turn"

let stands db ~at sources =
  let* valid = Command.failed (Talk.sources_stand db sources ~now:at) in
  if valid then Ok () else stale ()

let include_delivery identity page =
  match identity, page with
  | None, _ -> Ok page
  | Some fields, `Assoc values -> Ok (`Assoc (("panel_delivery", `Assoc fields) :: values))
  | Some _, _ -> Error "The answer receipt must be an object"

let response (a : Laws.ask) state =
  [ "channel", `String a.ak_channel; "ask_id", `String a.ak_id;
    "thread_id", `String a.ak_thread; "state", `String (Ask.state_to_string state) ]

let receipt t fields =
  include_delivery t.identity (`Assoc (response t.item.ask Laws.Answered @ fields))

let decline writer desk ~at ~finish ~fits ~mark_effect (item : Ask.kept) identity reason =
  let ask = item.ask.ak_id in
  let* page = Command.failed (include_delivery identity (`Assoc (response item.ask Laws.Declined))) in
  if not (fits page) then Command.refused "response_too_large" "The decision receipt exceeds the reply limit"
  else
    let* resolved = Command.failed (Panel.decide writer ask (Declines reason) ~at) in
    if not resolved then stale ()
    else
      let* () = Command.failed (Retraction.retire_question writer ~finish item ~at) in
      let* _ = Command.failed (Notices.answered writer desk.station desk.lines ~ask ~at) in
      mark_effect ();
      Ok (Declined page)

let check_note db (item : Ask.kept) ~at = function
  | None -> Ok ()
  | Some (note : Copy.reflection) ->
    let* previous = Command.failed (Script.last_answer db item ~reader:item.ask.ak_guest ~now:at) in
    match previous with
    | Some advice when String.equal advice.about.piece.pc_id note.heard -> Ok ()
    | Some _ | None -> Command.refused "stale_self_review" "Use the last answer shown with this invitation"

let file writer desk (view : observation) ~fits ~mark_effect ~id (item : Ask.kept) identity copy =
  let db = Database.reading writer and a = item.ask and at = view.context.at in
  let* origin = Command.failed (Programme.of_context view.context) in
  let* programme = Command.failed (Programme.reply origin ~ask:a.ak_id) in
  let page kept =
    let* summary = Command.failed (Pages.summary db ~refusal:desk.refusal kept) in
    let* result = Command.failed (include_delivery identity summary) in
    if fits result then Ok result else Error (Command.Failed "The answer draft exceeds the reply limit") in
  let* existing = Command.failed (Script.find db id) in
  match existing with
  | Some kept when kept.script.sc_state = Radio_scripts_laws.In_review &&
                   String.equal kept.channel a.ak_channel && String.equal kept.script.sc_author a.ak_guest &&
                   String.equal kept.script.sc_programme programme.id && kept.version.copy = copy ->
    let+ receipt = page kept in
    Repeated receipt
  | Some _ -> Command.refused "pending_script" "Use the existing answer and its revision"
  | None ->
    let* wired = Command.failed (Script.guest_wired ~outputs:desk.lines.outputs a.ak_guest) in
    if not wired then Command.refused "review_unavailable" "The guest needs a line of their own"
    else
      let* () = match copy with
        | Copy.Answers { reflection; _ } -> check_note db item ~at reflection
        | Presents _ | Reads _ -> Error (Command.Failed "Expected an answer draft") in
      let* draft = Command.failed (Script.add writer ~id ~channel:a.ak_channel ~author:a.ak_guest
          ~programme:programme.id ~context:programme.context copy ~at) in
      let* question = Command.failed (desk.question draft) in
      let* (_ : Verdict.asked) = Command.failed (Verdict.ask writer draft question ~at) in
      let* found = Command.failed (Script.find db id) in
      let* saved = Option.to_result found ~none:(Command.Failed "The new answer was not stored") in
      let+ result = page saved in
      mark_effect ();
      Filed result

let receive writer desk ~installation ~actor ~at ~finish ~mark_effect ~fits form =
  let db = Database.reading writer in
  let* item, view, programme, identity = read db desk ~actor ~installation ~at form in
  match form.decision with
  | Decline why -> decline writer desk ~at ~finish ~fits ~mark_effect item identity why
  | Accept answer ->
    let invited = Laws.named actor item.ask.ak_guest in
    let mix = Option.is_some answer.aside and note = Option.is_some answer.reflection in
    if not (Laws.guest_options invited mix view.can_mix answer.share note answer.submit) then
      invalid "Only the invited guest may share, add an available aside or reflect on a draft"
    else
      let* () = callout view item.ask answer.callout in
      let sources = if view.preparing then view.sources else [] in
      let* () = stands db ~at sources in
      let about = { Copy.ask = item.ask.ak_id; in_thread = item.ask.ak_thread; callout = answer.callout;
                    aside = answer.aside; shared = Laws.shared_reply view.preparing answer.share; sources } in
      match Laws.guest_route (Option.is_some item.review) view.preparing answer.submit, item.review with
      | File_reply, Some id ->
        let copy = Copy.Answers { words = Some answer.words; reflection = answer.reflection; note = None; about } in
        file writer desk view ~fits ~mark_effect ~id item identity copy
      | Record_reply, None ->
        Ok (Record { form; actor; programme; item; prepared = view.preparing; words = answer.words; about; identity })
      | Reject_reply, _ | Record_reply, Some _ | File_reply, None ->
        Command.refused "review_required" "Check the review requirement and current phase of this question"

(* During synthesis a question may begin. Preserve only the private
   replies actually shown at acceptance, even if the live history grows. *)
let recheck db desk ~installation ~actor ~at t =
  let* current, view, programme, identity = read db desk ~actor ~installation ~at t.form in
  let old = t.item.ask and fresh = current.ask in
  if t.actor <> actor || t.identity <> identity || Option.is_some current.review ||
     not (String.equal programme t.programme && String.equal old.ak_guest fresh.ak_guest &&
          String.equal old.ak_host fresh.ak_host && String.equal old.ak_channel fresh.ak_channel &&
          String.equal old.ak_thread fresh.ak_thread && old.ak_turn = fresh.ak_turn &&
          Laws.both_named old.ak_question fresh.ak_question) ||
     (view.preparing && not t.prepared) || (Option.is_some t.about.aside && not view.can_mix)
  then stale ()
  else
    let* () = callout view fresh t.about.callout in
    let+ () = stands db ~at t.about.sources in
    view.context
