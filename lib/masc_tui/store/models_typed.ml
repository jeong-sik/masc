open Masc_tui_protocol

type t = { name : string; effort : Wire_models.effort option; size : string option }

let whole name = { name; effort = None; size = None }

(* A smaller number is a version. *)
let is_size word =
  match Models_words.read_tokens word with
  | Some tokens -> tokens >= Models_words.thousand
  | None -> false

let readings text =
  (* The words of the name, last to first. *)
  let rec shorter words typed =
    match words with
    | [] | [ _ ] -> []
    | last :: (_ :: _ as before) -> (
        let on typed =
          let typed = { typed with name = String.concat " " (List.rev before) } in
          typed :: shorter before typed
        in
        match typed.effort, Wire_models.effort_of_token (String.lowercase_ascii last) with
        | None, (Some _ as effort) -> on { typed with effort }
        | (Some _ | None), (Some _ | None) ->
            if Option.is_none typed.size && is_size last then
              on { typed with size = Some last }
            else [])
  in
  let words =
    List.filter (fun word -> not (String.equal word "")) (String.split_on_char ' ' text)
  in
  (whole text, shorter (List.rev words) (whole text))

let tokens typed = Option.bind typed.size Models_words.read_tokens

let text { name; effort; size } =
  String.concat " "
    ((name :: Option.to_list (Option.map Wire_models.effort_token effort))
    @ Option.to_list size)
