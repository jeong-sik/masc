open Masc_tui_protocol

type t = {
  name : string;
  effort : Wire_models.effort option;
  size : string option;
  doubtful : string list;
}

let whole name = { name; effort = None; size = None; doubtful = [] }

(* A smaller number is a version, and so is [2507] without a [k] or an [m]. *)
let is_size word =
  let least =
    if String.exists (function 'k' | 'K' | 'm' | 'M' -> true | _ -> false) word then
      Models_words.thousand
    else 10 * Models_words.thousand
  in
  match Models_words.read_tokens word with
  | Some tokens -> tokens >= least
  | None -> false

let effort_of word = Wire_models.effort_of_token (String.lowercase_ascii word)

let readings text =
  (* The words of the name, last to first. With the readings go the words that they
     take off the name. *)
  let rec shorter words typed =
    match words with
    | [] | [ _ ] -> ([], [])
    | last :: (_ :: _ as before) -> (
        let on typed =
          let typed = { typed with name = String.concat " " (List.rev before) } in
          let doubtful, rest = shorter before typed in
          (last :: doubtful, { typed with doubtful } :: rest)
        in
        match typed.effort, effort_of last with
        | None, (Some _ as effort) -> on { typed with effort }
        | (Some _ | None), (Some _ | None) ->
            if Option.is_none typed.size && is_size last then
              on { typed with size = Some last }
            else ([], []))
  in
  let doubtful, rest = shorter (List.rev (Models_words.each_word text)) (whole text) in
  ({ (whole text) with doubtful }, rest)

let can_name { doubtful; _ } model =
  let pieces =
    String.lowercase_ascii model
    |> String.map (function ('a' .. 'z' | '0' .. '9') as letter -> letter | _ -> ' ')
    |> Models_words.each_word
  in
  let is_of_the_name word =
    match effort_of word with
    | Some _ -> List.mem (String.lowercase_ascii word) pieces
    | None -> Models_words.matches ~query:word [ model ]
  in
  List.for_all is_of_the_name doubtful

let tokens typed = Option.bind typed.size Models_words.read_tokens

let text { name; effort; size; doubtful = _ } =
  String.concat " "
    ((name :: Option.to_list (Option.map Wire_models.effort_token effort))
    @ Option.to_list size)
