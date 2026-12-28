module Ask = Radio_store_ask
module Command = Radio_store_command
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Instant = Radio_store_instant
module Laws = Radio_panel_laws
module Piece = Radio_store_piece
module Presenters = Radio_store_presenters
module Script = Radio_store_script
module Panel = Radio_store_panel

open Result.Syntax

type request = { id : string; reason : string }

let request args =
  let reason key value =
    Result.bind (Fields.as_text key value) (Radio_station.Text.plain ~most:160) in
  let parse fields =
    let* () = Fields.only [ "ask_id"; "reason" ] fields in
    let* id = Fields.need Fields.as_token "ask_id" fields in
    let+ reason = Radio_store_script_form.optional reason fields "reason" in
    { id; reason = Option.value ~default:"withdrawn" reason } in
  match Fields.as_object parse "radio_panel_withdraw" args with
  | Ok form -> Ok form
  | Error message -> Command.refused "invalid_input" message

type ending = Cancel_question | Cancel_answer | Skip_answer
type finish = Database.writing -> Piece.kept -> ending -> at:float -> (unit, string) result

type receipt = {
  page : Yojson.Safe.t;
  question : string option;
  stopped : string option;
  audio : string option;
}

(* The station trigger closes the review named by this question and
   removes its private words. Check that link before firing it. *)
let check_review db (item : Ask.kept) =
  let ask = item.ask in
  let* draft = Option.fold item.review ~none:(Ok None) ~some:(Script.find db) in
  match draft with
  | None -> Ok ()
  | Some kept ->
    match kept.version.copy with
    | Answers { about; _ } when String.equal about.ask ask.ak_id &&
        String.equal about.in_thread ask.ak_thread && String.equal kept.channel ask.ak_channel &&
        String.equal kept.script.sc_author ask.ak_guest -> Ok ()
    | Answers _ | Reads _ | Presents _ -> Error "The reply review belongs to a different invitation"

let require_end writer (row : Piece.kept) status =
  let* saved = Piece.find (Database.reading writer) row.piece.pc_id in
  match saved with
  | Some current when current.piece.pc_status = status -> Ok ()
  | None | Some _ -> Error "The recording did not leave the running order"

let retire_question writer ~finish (item : Ask.kept) ~at =
  match item.ask.ak_question, item.question, Laws.question (Ask.exchange item) with
  | None, None, None -> Ok ()
  | Some id, Some row, Some piece when String.equal id piece.pc_id ->
    if not (Laws.cancel_question piece) then Ok ()
    else
      let* () = finish writer row Cancel_question ~at in
      require_end writer row Cancelled
  | _, _, _ -> Error "The question does not belong to this invitation"

let retire_answer writer ~finish (item : Ask.kept) ~at =
  match item.ask.ak_reply, item.reply, Laws.reply (Ask.exchange item) with
  | None, None, None -> Ok (None, None)
  | Some id, Some row, Some piece when String.equal id piece.pc_id ->
    let* status, stopped = match Laws.retire_answer piece.pc_status with
      | Some Cancelled ->
        let+ () = finish writer row Cancel_answer ~at in
        Laws.Cancelled, None
      | Some Skipped ->
        let+ () = finish writer row Skip_answer ~at in
        Laws.Skipped, Some id
      | None -> Ok (piece.pc_status, None)
      | Some (Playing | Finished | Queued | Failed) -> Error "Invalid end for a retracted answer" in
    let* changed = Database.change writer
        "UPDATE segments SET text = NULL, audio_file = NULL WHERE id = ? AND status = ?"
        [ Db.text id; Db.text (Piece.status_to_string status) ] in
    if changed = 1 then Ok (stopped, row.file)
    else Error "The retracted recording could not be cleared"
  | _, _, _ -> Error "The answer does not belong to this invitation"

let page (ask : Laws.ask) ~erase =
  let fields = [ "channel", `String ask.ak_channel; "ask_id", `String ask.ak_id;
                 "thread_id", `String ask.ak_thread; "state", `String (Ask.state_to_string Withdrawn) ] in
  if not erase then `Assoc fields
  else
    let id = Option.fold ask.ak_reply ~none:`Null ~some:(fun id -> `String id) in
    `Assoc (fields @ [ "retracted_segment", id ])

let close writer ~finish ~at ~reason ~erase (item : Ask.kept) =
  let* () = check_review (Database.reading writer) item in
  let ask = { item.ask with ak_state = Laws.Withdrawn; ak_updated = Instant.parts at; ak_callout = None } in
  let* () = Ask.save writer { item with ask; shared = false; reason = Some reason; updated_at = at } in
  let* () = Panel.retire_notices writer ~ask:ask.ak_id in
  let* () = retire_question writer ~finish item ~at in
  if erase then retire_answer writer ~finish item ~at
  else if Option.is_some ask.ak_reply then Error "An undecided question cannot already have a recording"
  else Ok (None, None)

let invoke db ~load ~actor ~now ~finish ~mark_effect ~fits form =
  Command.in_one_piece db ~now (fun writer ~now:at ->
    let db = Database.reading writer in
    let* _ = Command.failed (Instant.exact "panel withdrawal" at) in
    let* station = load db in
    let* () = Presenters.require_participant station ~by:actor in
    let* found = Command.failed (Ask.find db form.id) in
    let denied () = Command.refused "not_authorized" "This invitation cannot be withdrawn by this caller" in
    match found with
    | None -> denied ()
    | Some item ->
      let a = item.ask and same name = Option.equal String.equal actor (Some name) in
      let* erase = match Laws.retract (Option.is_none actor) (same a.ak_host) (same a.ak_guest) a.ak_state with
        | Keep_turn -> denied ()
        | End_question -> Ok false
        | Erase_answer -> Ok true in
      let page = page a ~erase in
      if not (fits page) then Command.refused "response_too_large" "The withdrawal receipt exceeds the reply limit"
      else
        let* stopped, audio = Command.failed (close writer ~finish ~at ~reason:form.reason ~erase item) in
        mark_effect ();
        Ok { page; question = a.ak_question; stopped; audio })
