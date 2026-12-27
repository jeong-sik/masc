module Address = Design_studio_address
module Decides = Design_studio_decides
module Designs = Design_studio_designs
module Foundation = Design_studio_foundation
module Json = Json_decode_fields
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Store = Design_studio_store

open Result.Syntax

(* -- What a person is asked. -- *)

let which = "which"
let why = "why"
let words = "words"
let alike = "alike"
let none = "none"

let facet_label = function
  | Foundation.Colour -> "색"
  | Type -> "글자체"
  | Scale -> "글자 크기"
  | Space -> "여백"
  | Shape -> "모양"
  | Motion -> "움직임"

let called who = Option.value who ~default:"이름 없는 사람"

let choice id label : Yojson.Safe.t = `Assoc [ "choice_id", `String id; "label", `String label ]

let question ?hint id ~header ~mode ~choices prompt : Yojson.Safe.t =
  let hint = Option.map (fun hint -> "hint", `String hint) hint in
  `Assoc [ "question_id", `String id; "header", `String header; "prompt", `String prompt; "mode", `String mode;
           "choices", `List choices; "free_text", `Assoc (("kind", `String "allowed") :: Option.to_list hint) ]

let label place = Printf.sprintf "%d번" (place + 1)

(* One draft alone leaves nothing to choose between. *)
let above decides ~lot =
  let several, alone, look_at = match decides with
    | Decides.Look -> "모습을 골라 주세요.", "모습이 괜찮은지 봐 주세요.", " 색과 글자, 모양을 보면 됩니다."
    | Build ->
      "배치를 골라 주세요.", "배치가 괜찮은지 봐 주세요.", " 무엇이 먼저 보이고 어떻게 놓였는지 보면 됩니다."
    | Parts -> "들어갈 것을 골라 주세요.", "빠진 것이 없는지 봐 주세요.", " 무엇이 들어 있는지 보면 됩니다."
    | Words -> "말을 골라 주세요.", "말이 괜찮은지 봐 주세요.", " 무엇이라고 적혀 있는지 보면 됩니다."
    | Ready -> "이대로 내보낼 것을 골라 주세요.", "이대로 내보내도 되는지 봐 주세요.", "" in
  (match lot with
   | [ _ ] -> alone
   | [] | _ :: _ :: _ -> several) ^ look_at

let questions (round : Rounds.t) =
  let draft n label = choice (Address.draft round.design n) label in
  let drafts = match round.lot with
    | [ n ] -> [ draft n "이대로 좋습니다"; choice none "다시 그려 주세요" ]
    | lot ->
      List.mapi (fun place n -> draft n (label place)) lot
      @ [ choice alike "비슷합니다"; choice none "다 별로입니다" ] in
  let reasons = match round.differ with
    | [] -> []
    | _ :: _ ->
      [ question why ~header:"까닭" ~mode:"multi" "무엇 때문인가요? 안 골라도 됩니다."
          ~choices:(List.map (fun facet -> choice (Foundation.facet_text facet) (facet_label facet)) round.differ) ] in
  (question which ~header:"디자인 고르기" ~mode:"single" ~choices:drafts round.question ~hint:"말로 답해도 됩니다" :: reasons)
  @ [ question words ~header:"하고 싶은 말" ~mode:"single" ~choices:[] "더 하고 싶은 말이 있으면 적어 주세요."
        ~hint:"제목은 조금 더 작게요" ]

let request (design : Designs.t) (round : Rounds.t) : Yojson.Safe.t =
  let above = Option.fold round.decides ~none:"" ~some:(fun decides -> "\n\n" ^ above decides ~lot:round.lot) in
  let context = Printf.sprintf "**%s** · %s\n\n그림은 디자인 화면에서 봅니다.%s" design.name
      (Reply.clipped (Address.one_line design.brief)) above in
  `Assoc [ "kind", `String "ask"; "request_id", `String round.ask; "keeper", `String round.who;
           "context", `String context; "questions", `List (questions round) ]

(* -- What a person answered. -- *)

type response =
  | Chose of string list
  | Wrote of string
  | Skipped

let response json =
  let* kind = Json.required_string_field json "kind" in
  match kind with
  | "chose" -> Result.map (fun ids -> Chose ids) (Json.require_string_list json "choice_ids")
  | "wrote" -> Result.map (fun text -> Wrote text) (Json.required_string_field json "text")
  | "skipped" -> Ok Skipped
  | other -> Error ("a question cannot be answered by " ^ other)

let responses result =
  let* answers = Json.required_list_field result "answers" in
  Masc_result_list.map (fun answer ->
      let* id = Json.required_string_field answer "question_id" in
      let* given = Json.required_object_field answer "response" in
      let+ response = response given in
      id, response) answers

let no_choice (round : Rounds.t) id = Error (Printf.sprintf "%s is no choice of %s" id round.ask)

let picked (round : Rounds.t) = function
  | Wrote _ | Skipped -> Ok Rounds.In_words
  | Chose [ id ] when String.equal id alike -> Ok Rounds.Alike
  | Chose [ id ] when String.equal id none -> Ok Rounds.None_of_them
  | Chose [ id ] ->
    (match List.find_opt (fun n -> String.equal id (Address.draft round.design n)) round.lot with
     | Some n -> Ok (Rounds.This n)
     | None -> no_choice round id)
  | Chose ids -> no_choice round (String.concat ", " ids)

let reasons (round : Rounds.t) = function
  | Wrote _ | Skipped -> Ok []
  | Chose ids ->
    Masc_result_list.map (fun id ->
        match List.find_opt (fun facet -> String.equal id (Foundation.facet_text facet)) round.differ with
        | Some facet -> Ok facet
        | None -> no_choice round id) ids

(* Under [words] there is nothing to choose. *)
let was_asked (id, response) = match response with
  | Chose _ -> List.mem id [ which; why ]
  | Wrote _ | Skipped -> List.mem id [ which; why; words ]

(* Whatever was written counts, wherever it was written. *)
let written responses =
  String.concat "\n" (List.filter_map (fun (_, response) -> match response with
      | Wrote text -> Some text
      | Chose _ | Skipped -> None) responses)

let answer (round : Rounds.t) result =
  let* responses = responses result in
  let* () = match List.find_opt (fun given -> not (was_asked given)) responses with
    | None -> Ok ()
    | Some (id, _) -> Error (Printf.sprintf "%s asks nothing that is answered like this under %s" round.ask id) in
  let to_question id = Option.value (List.assoc_opt id responses) ~default:Skipped in
  let* said = picked round (to_question which) in
  let* because = reasons round (to_question why) in
  let* responder = Json.required_object_field result "responder" in
  let* name = Json.optional_string_field responder "display_name" in
  let* id = Json.optional_string_field responder "actor_id" in
  let* at = Json.required_nullable_float_field result "answered_at" in
  let+ at = Option.to_result at ~none:"the host says no time" in
  let is_there name = not (String.equal (String.trim name) "") in
  let who = List.find_opt is_there (List.concat_map Option.to_list [ name; id ]) in
  { Rounds.said; because; words = written responses; who; at }

(* -- What the host is asked, and what it answers. -- *)

type request = {
  id : string;
  asks : Yojson.Safe.t;
  round : Rounds.t;
  reads : Yojson.Safe.t -> (Rounds.ending option, string) result;  (* [None]: it comes under the other name. *)
}

let ended_as status = Error ("a question cannot end as " ^ status)

let of_the_question round result =
  let* status = Json.required_string_field result "status" in
  let because say = Result.map (fun why -> Some (say why)) (Json.required_string_field result "reason") in
  match status with
  | "answered" -> Result.map (fun answer -> Some (Rounds.Answered answer)) (answer round result)
  | "withdrawn" -> because (fun why -> Rounds.Withdrawn why)
  | "not_allowed" -> because (fun why -> Rounds.Reached_nobody why)
  | "request_id_reused" -> Ok (Some (Rounds.Reached_nobody "it knows another question by this name"))
  | other -> ended_as other

let of_the_withdrawal why result =
  let* status = Json.required_string_field result "status" in
  match status with
  | "withdrawn" | "not_allowed" -> Ok (Some (Rounds.Withdrawn why))
  | "already_answered" -> Ok None
  | other -> ended_as other

(* [too_late] has the names of withdrawals that came after an answer. The host
   looks here again as soon as it has said so, and stops at a request that it has
   settled already. The answer comes when it looks the next time. *)
type t = { store : Store.t; too_late : (string, unit) Hashtbl.t }

let create store = { store; too_late = Hashtbl.create 1 }

(* The name of a withdrawal comes right after the name of its question, so the
   host knows the question by then. *)
let requests ((round : Rounds.t), asked) =
  let question = { id = round.ask; asks = asked; round; reads = of_the_question round } in
  match round.state with
  | Rounds.Open -> [ question ]
  | Taken_back why ->
    let id = round.ask ^ ":withdraw" in
    let asks = `Assoc [ "kind", `String "withdraw_ask"; "request_id", `String id; "ask_id", `String round.ask;
                        "reason", `String why ] in
    [ question; { id; asks; round; reads = of_the_withdrawal why } ]
  | Ended _ -> []

let waiting { store; too_late } =
  let+ rounds = Store.read store Rounds.waiting in
  List.filter (fun { id; _ } -> not (Hashtbl.mem too_late id)) (List.concat_map requests rounds)

let most_on_a_page = 100

let listing questions ~after =
  let is_further { id; _ } = Option.fold after ~none:true ~some:(fun after -> String.compare id after > 0) in
  let+ waiting = waiting questions in
  let in_order = List.sort (fun one other -> String.compare one.id other.id) (List.filter is_further waiting) in
  `Assoc [ "requests", `List (List.map (fun { asks; _ } -> asks) (List.take most_on_a_page in_order)) ]

(* The board says only that nobody was asked. *)
let note_down (round : Rounds.t) = function
  | Rounds.Reached_nobody why ->
    prerr_endline (Printf.sprintf "Design Studio could not ask round %d of %s: %s" round.round round.design why)
  | Answered _ | Withdrawn _ -> ()

let delivered questions ~now id result =
  let* waiting = waiting questions in
  let accepted taken : Yojson.Safe.t = `Assoc [ "accepted", `Bool taken ] in
  match List.find_opt (fun request -> String.equal request.id id) waiting with
  | None -> Ok (accepted false)
  | Some { round; reads; _ } ->
    let* ending = reads result in
    Option.iter (note_down round) ending;
    let+ () = match ending with
      | Some ending -> Rounds.finish questions.store round ending ~now
      | None -> Hashtbl.replace questions.too_late id (); Ok () in
    accepted true
