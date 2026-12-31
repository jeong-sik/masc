module Command = Radio_store_command
module Config = Radio_station.Config
module Database = Radio_store_database
module Fields = Radio_store_fields
module Form = Radio_store_script_form
module Instant = Radio_store_instant
module Laws = Radio_scripts_laws
module Mode = Radio_store_mode
module Pages = Radio_store_script_pages
module Presenters = Radio_store_presenters
module Script = Radio_store_script

open Result.Syntax

type action = Cancel | Redispatch
type request = { target : Form.target; message : string option }

let request action args =
  let tool, extra = match action with
    | Cancel -> "radio_script_cancel", []
    | Redispatch -> "radio_script_redispatch", [ "delivery_id" ] in
  let parse fields =
    let* () = Fields.only ("script_id" :: "revision" :: extra) fields in
    let* target = Form.target fields in
    let+ message = match action with
      | Cancel -> Ok None
      | Redispatch -> Result.map Option.some (Fields.need Fields.as_token "delivery_id" fields) in
    { target; message } in
  match Fields.as_object parse tool args with
  | Ok form -> Ok form
  | Error why -> Command.refused "invalid_input" why

type desk = {
  inputs : Pages.inputs;
  current_settings : bool;
  retire : Database.writing -> Script.kept -> Script.kept list -> (unit, string) result;
}

let stale () = Command.refused "stale_script" "The revision or invitation changed. Read radio_scripts again."

(* An author's withdrawal can uncover another speaker's turn. A presenter's
   script was asked about when it was filed. Of the others the first of the
   very same programme can receive a new invitation, also from behind a
   presenter's script. *)
let advance writer ~installation ~station (desk : desk) ~at (former : Script.kept) =
  let db = Database.reading writer in
  let* pending = Script.in_line db ~channel:former.channel ~programme:former.script.sc_programme () in
  let invited next =
    let* first = Script.for_the_editor db next in
    if not first || Option.is_some next.version.event then Ok false
    else
      let* valid = desk.inputs.usable next in
      if not valid then Ok false
      else
        let+ (_ : string) = Script.invite_first writer ~installation ~station
            ~current:desk.current_settings next ~at in
        true in
  let* invitation = match List.find_opt (fun kept -> not (Script.is_presenters kept)) pending with
    | None -> Ok false
    | Some next -> invited next in
  match pending with
  | [] -> Ok ()
  | front :: _ ->
    let* its_turn = if Script.is_presenters front then desk.inputs.usable front else Ok invitation in
    if its_turn then desk.retire writer front pending else Ok ()

let cancel writer ~installation ~station ~at ~mark_effect desk (kept : Script.kept) =
  mark_effect ();
  let* removed = Script.withdraw writer kept.script.sc_id ~reason:"withdrawn" ~at in
  if removed then advance writer ~installation ~station desk ~at kept
  else Error "The open revision could not be withdrawn"

let redispatch writer ~installation ~at ~mark_effect desk (kept : Script.kept) message =
  let db = Database.reading writer in
  let* live = Command.failed (Mode.on_air db) in
  let* eligible = Command.failed (Script.replaceable db ~installation kept ~message) in
  let* usable = if live && eligible then Command.failed (desk.inputs.usable kept) else Ok false in
  if not (Laws.may_redispatch live usable eligible) then stale ()
  else begin
    mark_effect ();
    let* (_ : string) =
      Command.failed (Script.invite_the_editor writer ~installation kept ~instead_of:message ~at ()) in
    let* pending = Command.failed (Script.in_line db ~channel:kept.channel ~programme:kept.script.sc_programme ()) in
    Command.failed (desk.retire writer kept pending)
  end

let invoke db ~load ~installation ~actor ~now ~mark_effect ~fits request =
  Command.in_one_piece db ~now (fun writer ~now:at ->
    let db = Database.reading writer in
    let* _ = Command.failed (Instant.exact "script action" at) in
    let* (config : Config.t), desk = load db ~at in
    let* () = Presenters.require_participant config ~by:actor in
    let* kept = Pages.by_id db ~actor request.target.id in
    if not (Laws.may_change actor request.target.revision kept.script) then stale ()
    else
      let* () = match request.message with
        | Some message -> redispatch writer ~installation ~at ~mark_effect desk kept message
        | None ->
          Command.failed (cancel writer ~installation ~station:config ~at ~mark_effect desk kept) in
      (* Every failure past the first write, including a reply too large
         for this request id, must roll back the entire handoff. *)
      let* found = Command.failed (Script.find db request.target.id) in
      let* updated = Option.to_result ~none:(Command.Failed "The changed script is missing") found in
      Pages.after_change db ~fits ~refusal:desk.inputs.refusal updated)
