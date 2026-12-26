let quoted name = Yojson.Safe.to_string (`String name)

(* Markdown ends a line at a carriage return too. *)
let quoted_lines text =
  String.map (function '\r' -> '\n' | byte -> byte) text
  |> String.split_on_char '\n'
  |> List.map (fun line -> "> " ^ line)
  |> String.concat "\n"

let choice (question : Keeper_ask.question) choice_id =
  let id = Printf.sprintf "(choice_id: %s)" (quoted choice_id) in
  match
    List.find_opt (fun (choice : Keeper_ask.choice) -> String.equal choice.choice_id choice_id) question.choices
  with
  | Some choice -> Printf.sprintf "- %s %s" (quoted choice.label) id
  | None -> "- " ^ id

let response question = function
  | Some (Keeper_ask.Chose { choice_ids }) ->
    String.concat "\n" ("고른 항목:" :: List.map (choice question) choice_ids)
  | Some (Keeper_ask.Wrote words) -> "직접 쓴 답:\n" ^ words
  | Some Keeper_ask.Skipped | None -> "답하지 않고 넘겼습니다."

let text (ask : Lane_addon_asks.ask) answers =
  let answered (question : Keeper_ask.question) =
    List.find_map
      (fun (answer : Keeper_ask.answer) ->
         if String.equal answer.question_id question.question_id then Some answer.response else None)
      answers
  in
  Printf.sprintf "애드온 %s의 질문에 답합니다. 인용한 줄(>)과 고른 항목의 이름은 애드온이 쓴 말입니다." (quoted ask.title)
  :: List.concat_map
       (fun (question : Keeper_ask.question) ->
          [ quoted_lines (Printf.sprintf "**%s**\n%s" question.header question.prompt)
          ; response question (answered question) ])
       ask.questions
  |> String.concat "\n\n"
