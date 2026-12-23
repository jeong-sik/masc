module State = Trpg_state
module Words = Trpg_words

let text value : Yojson.Safe.t = `String value
let retry = "retry" and stop = "end"

let decision_questions ask_id = [ ask_id ^ "-choice" ]
let declaration_questions ask_id = [ ask_id ^ "intent"; ask_id ^ "option" ]

let choices_only : Yojson.Safe.t = `Assoc [ "kind", text "choices_only" ]
let written : Yojson.Safe.t = `Assoc [ "kind", text "allowed"; "hint", `Null ]

let choice id label description : Yojson.Safe.t =
  `Assoc [ "choice_id", text id; "label", text label; "description", Option.fold ~none:`Null ~some:text description ]

let question id ~header ~prompt ~free_text choices : Yojson.Safe.t =
  `Assoc [ "question_id", text id; "header", text header; "prompt", text prompt; "mode", text "single";
           "free_text", free_text; "choices", `List choices ]

let ask ask_id questions : Yojson.Safe.t =
  `Assoc [ "kind", text "ask"; "request_id", text ask_id; "questions", `List questions ]

let decision (table : State.t) =
  match State.decision table, table.stall with
  | Some asked, Some stall ->
    let words = Words.of_language table.opened.language in
    let choices = [ choice retry words.retry None; choice stop words.stop None ] in
    Some (ask asked.ask_id (List.map (fun id ->
        question id ~header:words.refused ~prompt:stall.reason ~free_text:choices_only choices)
        (decision_questions asked.ask_id)))
  | None, (Some _ | None) | Some _, None -> None

let declaration (table : State.t) =
  let member = Option.bind (State.Turns.operator_up table.turns) (fun (up : string State.Turns.member) ->
      State.member table up.who) in
  match State.question table, member, State.scene table with
  | Some asked, Some member, Some scene ->
    let words = Words.of_language table.opened.language in
    let offered = List.mapi (fun place (offered : Trpg_event.choice) ->
        choice (string_of_int (place + 1)) offered.text
          (Some (Words.stakes table.opened.ruleset table.opened.language offered))) scene.choices in
    (match declaration_questions asked.ask_id with
     | [ intent; picks ] ->
       Some (ask asked.ask_id [
           question intent ~header:member.name ~prompt:scene.situation ~free_text:written [];
           question picks ~header:member.name ~prompt:words.which ~free_text:choices_only offered ])
     | [] | [ _ ] | _ :: _ :: _ :: _ -> None)
  | None, (Some _ | None), (Some _ | None) | Some _, None, (Some _ | None) | Some _, Some _, None -> None
