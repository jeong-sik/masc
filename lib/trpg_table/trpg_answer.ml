open Trpg_json

open Result.Syntax

type 'a result_of = Came of 'a | Did_not_come of { status : string; words : string; unfit : bool }

let answered = "answered" and invalid_output = "invalid_output"

let said ~status ~words = if String.equal words "" then status else status ^ ": " ^ words

type response = Chose of string list | Wrote of string | Skipped
type answered = { responses : response list; responder : Trpg_event.responder; at : float }

(* Where the host says more of a status. It sends one of these at most. *)
let explained = [ "detail"; "kind"; "reason" ]
let get fields key = Option.value (List.assoc_opt key fields) ~default:`Null

let words_of fields =
  let said key = match get fields key with
    | `String words -> Some words
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> None in
  Option.value (List.find_map said explained) ~default:""

let when_answered value read =
  let made =
    let* fields = obj value "a result" in
    let* status = text (get fields "status") "status" in
    if String.equal status answered then Result.map (fun it -> Came it) (read fields)
    else Ok (Did_not_come { status; words = words_of fields; unfit = String.equal status invalid_output }) in
  Result.map_error (fun (`Log_error why) -> `Invalid_result why) made

let output value = when_answered value (fun fields ->
    match List.assoc_opt "output" fields with
    | Some output -> Ok output
    | None -> refuse "an answered request has an output")

type kind = It_skipped | It_wrote | It_chose

let response value label =
  let* fields = obj value label in
  let* kind = named [ "skipped", It_skipped; "wrote", It_wrote; "chose", It_chose ] (get fields "kind")
      (label ^ ".kind") in
  match kind with
  | It_skipped -> Ok Skipped
  | It_wrote -> Result.map (fun words -> Wrote words) (text (get fields "text") (label ^ ".text"))
  | It_chose ->
    let* ids = each (get fields "choice_ids") (label ^ ".choice_ids") (fun label id -> text id label) in
    Ok (Chose ids)

let asked ~questions value = when_answered value (fun fields ->
    let* answers = each (get fields "answers") "answers" (fun label answer ->
        let* answer = obj answer label in
        let* question = text (get answer "question_id") (label ^ ".question_id") in
        let* response = response (get answer "response") (label ^ ".response") in
        Ok (question, response)) in
    let named = List.sort String.compare (List.map fst answers) in
    if not (List.equal String.equal named (List.sort String.compare questions)) then
      refuse "the answers name %s, not %s" (String.concat ", " named) (String.concat ", " questions)
    else
      let* responder = obj (get fields "responder") "responder" in
      let* at = real (get fields "answered_at") "answered_at" in
      Ok { responses = List.filter_map (fun question -> List.assoc_opt question answers) questions; responder; at })
