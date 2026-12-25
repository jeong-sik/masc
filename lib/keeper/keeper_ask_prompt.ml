let choice_line (choice : Keeper_ask.choice) =
  match choice.description with
  | None -> "- " ^ choice.label
  | Some description -> Printf.sprintf "- %s — %s" choice.label description

type format = Markdown | Plain

let title format header =
  match format with
  | Markdown -> Printf.sprintf "**%s**" header
  | Plain -> header

let question_paragraphs format (question : Keeper_ask.question) =
  let choices =
    match question.choices with
    | [] -> []
    | choices ->
        let lines = List.map choice_line choices in
        let lines =
          match question.mode with
          | Keeper_ask.Single -> lines
          | Keeper_ask.Multi -> lines @ [ "- (여러 개를 선택할 수 있습니다)" ]
        in
        [ String.concat "\n" lines ]
  in
  (title format question.header :: question.prompt :: choices)

let fallback (ask : Keeper_ask.ask) =
  ("질문이 있습니다. 대시보드에서 답변해 주세요." :: Option.to_list ask.context)
  @ List.concat_map (question_paragraphs Markdown) ask.questions
  |> String.concat "\n\n"

type question = {
  labels : string list;
  multiple : bool;
  free_text : bool;
  content : string;
}

let single ~redaction ~format (ask : Keeper_ask.ask) =
  match ask.questions with
  | [ q ] ->
    let labels = List.map (fun (c : Keeper_ask.choice) -> c.label) q.choices in
    let redact s = Keeper_secret_redaction.redact_text redaction s |> Observability_redact.redact_text in
    if List.exists (fun s -> not (String.equal (redact s) s)) labels then None
    else
      let content =
        Option.to_list ask.context @ question_paragraphs format q |> String.concat "\n\n" |> redact
      in
      let free_text = match q.free_text with Free_text_allowed _ -> true | Choices_only -> false in
      Some { labels; multiple = q.mode = Multi; free_text; content }
  | [] | _ :: _ :: _ -> None
;;
