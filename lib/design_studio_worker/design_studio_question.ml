module Address = Design_studio_address
module Aspect = Design_studio_aspect
module Decides = Design_studio_decides
module Designs = Design_studio_designs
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

let choice id label : Yojson.Safe.t = `Assoc [ "choice_id", `String id; "label", `String label ]

let question ?hint id ~header ~mode ~choices prompt : Yojson.Safe.t =
  let hint = Option.map (fun hint -> "hint", `String hint) hint in
  `Assoc [ "question_id", `String id; "header", `String header; "prompt", `String prompt; "mode", `String mode;
           "choices", `List choices; "free_text", `Assoc (("kind", `String "allowed") :: Option.to_list hint) ]

let label place = Printf.sprintf "%d번" (place + 1)

(* One draft alone leaves nothing to choose between. *)
let to_decide decides ~lot =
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

(* Unicode numbers the syllables of Korean by their letters. The last letter is
   one of 28, and the first of these is none. *)
let first_syllable = 0xAC00
let last_letters = 28

let last_character text =
  let rec from at found =
    if at >= String.length text then found
    else
      let read = String.get_utf_8_uchar text at in
      from (at + Uchar.utf_decode_length read) (Some (Uchar.to_int (Uchar.utf_decode_uchar read))) in
  from 0 None

(* A particle has one form after a consonant and another after a vowel. *)
let with_particle ~consonant ~vowel name =
  name ^ match last_character name with
  | Some letter when (letter - first_syllable) mod last_letters > 0 -> consonant
  | Some _ | None -> vowel

let rec listed = function
  | [] -> ""
  | [ name ] -> name
  | [ name; last ] -> with_particle name ~consonant:"과" ~vowel:"와" ^ " " ^ last
  | name :: more -> name ^ ", " ^ listed more

(* A person reads the line at a glance. Where there are more names, the first ones
   stand for all, and the reasons below the drafts have every one of them. *)
let most_named = 3
let named_of_more = 2

let these aspects ~particle =
  let names = List.map Aspect.label aspects in
  if List.compare_length_with names most_named <= 0 then particle (listed names)
  else String.concat ", " (List.take named_of_more names) ^ " 등 여러 가지가"

(* What else there is to see, as it was measured. Nothing is said of "the rest":
   some of what a page has nobody measures, such as how it moves. *)
let beside decides ~differ { Rounds.same; near } =
  let in_order aspects = List.filter (fun aspect -> List.mem aspect aspects) Aspect.all in
  let about = Decides.about decides in
  let others aspects = List.filter (fun aspect -> not (List.mem aspect about)) (in_order aspects) in
  let topic = with_particle ~consonant:"은" ~vowel:"는" in
  let subject = with_particle ~consonant:"이" ~vowel:"가" in
  let also names = names ^ "도" in
  let are aspects = if List.exists (fun aspect -> List.mem aspect near) aspects then "비슷합니다" else "같습니다" in
  let shared = others (same @ near) in
  let only what = match others differ, shared with
    | (_ :: _ as differ), _ ->
      [ Printf.sprintf "%s 다르지만, 이번에는 %s만 고릅니다." (these differ ~particle:also) what ]
    | [], _ :: _ -> [ Printf.sprintf "%s %s." (these shared ~particle:topic) (are shared) ]
    | [], [] -> [] in
  (* Whoever is asked about it has to know when what differs is something else. *)
  let of_one aspect what = match List.mem aspect (same @ near), in_order differ with
    | true, (_ :: _ as differ) ->
      [ Printf.sprintf "%s %s, %s 다릅니다." (topic (Aspect.label aspect))
          (if List.mem aspect near then "비슷하고" else "같고") (these differ ~particle:subject) ]
    | true, [] | false, _ -> only what in
  match decides with
  | Decides.Look -> only "모습"
  | Build -> of_one Aspect.Build "배치"
  | Parts -> of_one Aspect.Content "들어갈 것"
  | Words -> of_one Aspect.Content "말"
  | Ready -> []

let above (round : Rounds.t) =
  let lines decides =
    let measured = Option.fold round.common ~none:[] ~some:(beside decides ~differ:round.differ) in
    decides, String.concat " " (to_decide decides ~lot:round.lot :: measured) in
  Option.map lines round.decides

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
          ~choices:(List.map (fun aspect -> choice (Aspect.text aspect) (Aspect.label aspect)) round.differ) ] in
  (question which ~header:"디자인 고르기" ~mode:"single" ~choices:drafts round.question ~hint:"말로 답해도 됩니다" :: reasons)
  @ [ question words ~header:"하고 싶은 말" ~mode:"single" ~choices:[] "더 하고 싶은 말이 있으면 적어 주세요."
        ~hint:"제목은 조금 더 작게요" ]

let request (design : Designs.t) (round : Rounds.t) : Yojson.Safe.t =
  let about = Printf.sprintf "**%s** · %s" design.name (Reply.clipped (Address.one_line design.brief)) in
  let above = Option.map snd (above round) in
  let context = String.concat "\n\n" (
      [ about; "그림은 디자인 화면에서 봅니다." ] @ Option.to_list above @ Option.to_list round.because) in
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
        match List.find_opt (fun aspect -> String.equal id (Aspect.text aspect)) round.differ with
        | Some aspect -> Ok aspect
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
  let* who = Json.optional_string_field responder "actor_id" in
  let* at = Json.required_nullable_float_field result "answered_at" in
  let+ at = Option.to_result at ~none:"the host says no time" in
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
