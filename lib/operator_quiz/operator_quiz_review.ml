module Event = Operator_quiz_event
module Grading = Operator_quiz_grading
module Session = Operator_quiz_session
module Store = Operator_quiz_store
module Study = Operator_quiz_parts.Study
module Names = Map.Make (String)

open Result.Syntax

(* Skip questions under appeal. A judgment may also have overturned a
   choice key. Reusing that key would teach an answer we now know is wrong. *)
let eligible (session : Session.t) (posed : Event.Posed.t) =
  let question_id = posed.question_id in
  if Option.is_some (Session.outstanding_grade session question_id)
     || Option.is_some (Session.unheard_dispute session question_id)
  then Ok false
  else
    let response = Option.bind (Session.answer session) (fun answer -> Grading.response_to answer question_id) in
    match response with
    | Some response ->
      let* initial = Grading.by_key posed response in
      Ok (match initial with
        | Grading.Correct | Grading.Void -> false
        | Grading.Skipped | Grading.Incorrect | Grading.Awaiting_judgment -> true)
    | None -> Error (`Log_error "the review item has no answer")

let targets store sessions ~session_id ~scopes ~questions =
  let* items = Store.authorized_history scopes sessions in
  let by_id = List.fold_left (fun acc (session : Session.t) ->
      Names.add session.session_id session acc) Names.empty sessions in
  let missed (item : Grading.item) =
    match List.rev item.attempts with
    | latest :: _ when Grading.open_debt item -> Some latest
    | _ :: _ | [] -> None in
  let oldest_first (one : Grading.attempt) (other : Grading.attempt) =
    Float.compare one.answered_at other.answered_at in
  let ordered = List.stable_sort oldest_first (List.filter_map missed items) in
  let rec take pending left selected =
    match pending with
    | [] -> Ok (List.rev selected)
    | _ :: _ when left = 0 -> Ok (List.rev selected)
    | (attempt : Grading.attempt) :: rest ->
      let* session = match Names.find_opt attempt.session_id by_id with
        | Some session -> Ok session
        | None -> Error (`Log_error "the review item has no session") in
      let named (p : Event.Posed.t) = String.equal p.question_id attempt.question_id in
      let* posed = match List.find_opt named session.posed with
        | Some posed -> Ok posed
        | None -> Error (`Log_error "the review item has no question") in
      let* ready = eligible session posed in
      if ready then take rest (left - 1) (posed :: selected)
      else take rest left selected in
  let* selected = take ordered questions [] in
  let repeated = List.mapi (fun index -> Session.repeat ~session_id ~number:(index + 1)) selected in
  let ask = Operator_quiz_bodies.ask ~ask_id:(session_id ^ "-ask") repeated in
  if repeated <> [] && not (Store.fits store ask) then
    Error (`Review_refused "the selected questions exceed the reply frame")
  else
    Ok (List.map (fun (p : Event.Posed.t) -> { Study.ask_id = p.ask_id; question_id = p.question_id }) selected)
