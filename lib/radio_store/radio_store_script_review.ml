module Briefs = Radio_store_briefs
module Command = Radio_store_command
module Copy = Radio_store_copy
module Database = Radio_store_database
module Fields = Radio_store_fields
module Form = Radio_store_script_form
module Instant = Radio_store_instant
module Laws = Radio_scripts_laws
module Mode = Radio_store_mode
module Pages = Radio_store_script_pages
module Script = Radio_store_script
module Turns = Radio_store_review_turns

open Result.Syntax

type 'a form = {
  target : Form.target;
  delivery : 'a;
  decision : Laws.decision;
  feedback : string option;
  suggestion : string option;
  confirmed : string option;
  source : bool;
}

type request = Command.delivery form

let parse fields =
  let* () = Fields.only [ "script_id"; "revision"; "webhook_event_id"; "decision";
                          "feedback"; "suggestion"; "verified_excerpt_id"; "verified_source" ] fields in
  let* target = Form.target fields in
  let* delivery = Fields.need Fields.as_text "webhook_event_id" fields in
  let* name = Fields.need Fields.as_text "decision" fields in
  let* decision = Option.to_result ~none:"Use approve, revise or reselect" (Script.decision_of_string name) in
  let note key value =
    let* text = Fields.as_text key value in
    Form.private_note text in
  let* feedback = Form.optional note fields "feedback" in
  let* suggestion = Form.optional Fields.as_text fields "suggestion" in
  let* confirmed = Form.optional Fields.as_token fields "verified_excerpt_id" in
  let+ checked = Form.optional Fields.as_choice fields "verified_source" in
  { target; delivery; decision; feedback; suggestion; confirmed; source = Option.value checked ~default:false }

let request ~grant args =
  match Fields.as_object parse "radio_script_review" args with
  | Error why -> Command.refused "invalid_input" why
  | Ok form ->
    let* verified = Command.delivery ~grant ~requested:(Some form.delivery) in
    match verified with
    | None -> Command.refused "unverified_delivery" "Use the verified script invitation"
    | Some delivery -> Ok { form with delivery }

type desk = {
  inputs : Pages.inputs;
  prepared : bool;
  passage : Script.kept -> string -> (Briefs.passage option, string) result;
  origin : Script.kept -> Copy.song -> (Copy.offer option, string) result;
}

let stale () = Command.refused "stale_script" "Use the verified invitation to the current revision"

let verdict copy request =
  match request.decision, request.feedback, request.suggestion with
  | Approve, feedback, None -> Ok (Script.Accepts { feedback })
  | Approve, _, Some _ -> Error "Suggested wording requires a revision with the author's consent"
  | (Revise | Reselect), None, _ -> Error "Give the author a reason for the rewrite"
  | (Revise | Reselect), Some feedback, example ->
    let+ suggestion = match example with
      | None -> Ok None
      | Some text -> Result.map Option.some (Form.spoken copy text) in
    Script.Wants_changes { other_song = request.decision = Reselect; feedback; suggestion }

let needs_note ~prepared copy = match copy with
  | Copy.Presents _ -> Laws.needs_note false (Option.is_some (Copy.guest copy)) prepared
  | Copy.Answers _ -> Laws.needs_note true false prepared
  | Copy.Reads _ -> false

let source_checked copy ~decision ~verified ~feedback =
  let cited = match copy with
    | Copy.Presents { about; _ } -> Option.is_some about.citation
    | Copy.Reads { story = { origin = Of_the_desk { edition; _ }; _ }; _ } -> Option.is_some edition
    | Copy.Reads { story = { origin = Private _; _ }; _ } | Copy.Answers _ -> false in
  Laws.source_checked decision cited verified (Option.is_some feedback)

let explain desk (kept : Script.kept) request =
  let copy = kept.version.copy in
  let required = needs_note ~prepared:desk.prepared copy in
  let fresh = Option.is_some request.feedback in
  let saved = Option.bind kept.version.review (fun (r : Script.review) -> r.feedback) in
  if not (Laws.explained required fresh (Option.is_some saved)) then
    Command.refused "missing_feedback" "Explain what the question opens or what the answer adds"
  else if not (source_checked copy ~decision:request.decision ~verified:request.source ~feedback:request.feedback) then
    Command.refused "source_check" "Approve a cited script with verified_source=true and fresh feedback"
  else Ok ()

let excerpt desk (kept : Script.kept) ~editor request =
  let cited = Copy.excerpt kept.version.copy in
  if not (Laws.confirms request.decision cited request.confirmed) then
    Command.refused "excerpt_check" "Confirm the exact excerpt only when approving the script"
  else
    match request.confirmed with
    | None -> Ok ()
    | Some id ->
      let* passage = Command.failed (desk.passage kept id) in
      if Turns.independent_passage ~id ~editor passage then Ok ()
      else Command.refused "excerpt_check" "The current passage needs an editor other than its producer"

(* Follow links to the same recording, including offers made since
   submission. The final attribution must be checked again at queue time. *)
let independent ~editor offer =
  let curators = match offer with
    | None -> []
    | Some (offer : Copy.offer) -> List.map (fun (p : Copy.proposal) -> p.curator) offer.proposals in
  Laws.other_picker editor curators

let selection desk (kept : Script.kept) ~editor =
  match Copy.song kept.version.copy with
  | None -> Ok ()
  | Some song ->
    let* offer = Command.failed (desk.origin kept song) in
    if independent ~editor offer then Ok ()
    else Command.refused "own_selection" "A curator cannot judge their own selection"

let assess db desk ~editor request =
  let* found = Pages.invitation db desk.inputs ~actor:editor request.delivery in
  match found with
  | None -> stale ()
  | Some kept ->
    let event = Command.event request.delivery in
    let s = kept.script in
    if not (String.equal s.sc_id request.target.id && Int.equal s.sc_revision request.target.revision)
    then stale ()
    else
      let* verdict = match verdict kept.version.copy request with
        | Ok v -> Ok v
        | Error why -> Command.refused "invalid_input" why in
      match Script.assess kept verdict ~by:editor ~event with
      | Error why -> Command.refused "invalid_review" why
      | Ok _ ->
        let* () = selection desk kept ~editor in
        let* () = explain desk kept request in
        let* () = excerpt desk kept ~editor request in
        let* () = match verdict with
          | Script.Wants_changes _ -> Ok ()
          | Script.Accepts _ ->
            let* live = Command.failed (Mode.on_air db) in
            if live then Ok () else Command.refused "not_live" "The station is not live" in
        Ok (event, verdict)

let invoke db ~load ~actor ~now ~mark_effect ~fits request =
  match actor with
  | None -> Command.refused "missing_editor" "Use the named recipient of the script invitation"
  | Some editor ->
    Command.in_one_piece db ~now (fun writer ~now:at ->
      let db = Database.reading writer in
      let* _ = Command.failed (Instant.exact "script review" at) in
      let* desk = load db ~at in
      let* event, verdict = assess db desk ~editor request in
      mark_effect ();
      let* kept = Command.failed (Script.decide writer request.target.id
          ~revision:request.target.revision verdict ~by:editor ~event ~at) in
      let* () = match verdict with
        | Script.Accepts _ -> Ok ()
        | Script.Wants_changes _ -> Command.failed (Script.tell_the_author writer kept ~queued:false ~at) in
      (* An approval, including one repeated without new words, is
         immediately due. No refusal from the earlier attempt survives. *)
      let+ page = Pages.after_change db ~fits ~refusal:(Fun.const None) kept in
      page, kept)
