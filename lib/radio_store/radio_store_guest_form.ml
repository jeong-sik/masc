module Command = Radio_store_command
module Copy = Radio_store_copy
module Fields = Radio_store_fields
module Form = Radio_store_script_form
module Laws = Radio_panel_laws
module Text = Radio_station.Text

open Result.Syntax

type answer = {
  words : string;
  callout : string option;
  aside : Copy.aside option;
  share : bool;
  submit : bool;
  reflection : Copy.reflection option;
}

type decision = Decline of string | Accept of answer

type t = {
  id : string;
  delivery : (Command.delivery * string) option;
  decision : decision;
}

let text read key value = Result.bind (Fields.as_text key value) read

let cue fields =
  let* () = Fields.only [ "text"; "at_ms" ] fields in
  Copy.aside_of fields

let choice fields name =
  let+ value = Form.optional Fields.as_choice fields name in
  Option.value ~default:false value

let parse fields =
  let* event = Form.optional Fields.as_text fields "webhook_event_id" in
  let extra = match event with
    | Some _ -> [ "webhook_event_id"; "question_revision" ]
    | None -> [ "question_revision"; "self_review"; "share_for_review"; "callout_guest"; "backchannel" ] in
  let* () = Fields.only ([ "ask_id"; "decision"; "text"; "consent"; "reason"; "submit_for_review" ] @ extra) fields in
  let* id = Fields.need Fields.as_token "ask_id" fields in
  let* revision = Form.optional Fields.as_token fields "question_revision" in
  let* decision = Fields.need Fields.as_text "decision" fields in
  let* accept = match decision with
    | "accept" -> Ok true
    | "decline" -> Ok false
    | _ -> Error "Choose accept or decline" in
  let* consent = choice fields "consent" in
  let* words = Form.optional (text Form.guest_words) fields "text" in
  let* reason = Form.optional (text (Text.plain ~most:160)) fields "reason" in
  let* callout = Form.optional (text Text.handle) fields "callout_guest" in
  let* aside = Form.optional (Fields.as_object cue) fields "backchannel" in
  let* share = choice fields "share_for_review" in
  let* submit = choice fields "submit_for_review" in
  let* reflection = Form.optional (Fields.as_object Form.reflection) fields "self_review" in
  let extras = share || submit || Option.is_some callout || Option.is_some aside || Option.is_some reflection in
  if not (Laws.consent_for accept consent (Option.is_some words) extras) then
    Error "Accept with words and explicit consent, or decline without an answer"
  else
    let+ result = match words with
      | None -> Ok (Decline (Option.value ~default:"passed" reason))
      | Some words ->
        let+ aside = match aside with
          | None -> Ok None
          | Some cue -> Result.map Option.some (Form.aside ~words cue) in
        Accept { words; callout; aside; share; submit; reflection } in
    event, revision, id, result

let read ~grant args =
  match Fields.as_object parse "radio_panel_reply" args with
  | Error reason -> Command.refused "invalid_input" reason
  | Ok (requested, revision, id, decision) ->
    let* verified = Command.delivery ~grant ~requested in
    match verified, revision with
    | None, None -> Ok { id; decision; delivery = None }
    | Some key, Some revision -> Ok { id; decision; delivery = Some (key, revision) }
    | Some _, None | None, Some _ ->
      Command.refused "unverified_delivery" "Use the question revision only with its own delivery"
