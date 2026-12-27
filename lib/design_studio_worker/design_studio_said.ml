module Address = Design_studio_address
module Aspect = Design_studio_aspect
module Decides = Design_studio_decides
module Pins = Design_studio_pins
module Question = Design_studio_question
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds

let as_they_lie (round : Rounds.t) = match round.lot with
  | [ n ] -> Address.draft round.design n
  | lot ->
    String.concat ", " (List.mapi (fun place n ->
        Printf.sprintf "%s %s" (Question.label place) (Address.draft round.design n)) lot)

let for_what (round : Rounds.t) = match round.decides with
  | None -> ""
  | Some Decides.Ready -> " to go out as it is"
  | Some (Look | Build | Parts | Words as decides) -> " for its " ^ Decides.text decides

let chose (round : Rounds.t) = function
  | Rounds.This n -> Printf.sprintf "chose %s%s" (Address.draft round.design n) (for_what round)
  | Alike -> "found them alike"
  | None_of_them ->
    (match round.lot with
     | [ _ ] -> "wants it drawn again"
     | [] | _ :: _ -> "wants none of them")
  | In_words -> "picked no draft"

let reasons = function
  | [] -> ""
  | _ :: _ as because -> ", because of " ^ String.concat ", " (List.map Aspect.text because)

let inside lines = List.map (fun line -> "  " ^ line) lines

(* Their words stand under it as they wrote them. *)
let with_words line words =
  if String.equal words "" then [ line ^ "." ] else (line ^ ":") :: inside (String.split_on_char '\n' words)

let reached_nobody why =
  Printf.sprintf "reached nobody, since masc says: %s. %s" (Address.one_line why) Reply.for_the_operator

let came_of (round : Rounds.t) = match round.state with
  | Rounds.Open -> [ "Nobody has answered yet." ]
  | Taken_back why | Ended (Withdrawn why) -> [ "It was taken back: " ^ Address.one_line why ]
  | Ended (Reached_nobody why) -> [ "It " ^ reached_nobody why ]
  | Ended (Answered { said; because; words; who = _; at = _ }) ->
    with_words (Printf.sprintf "Somebody %s%s" (chose round said) (reasons because)) words

let lines (asked : Rounds.t) =
  let decides = Option.fold asked.decides ~none:"" ~some:(fun decides -> ", decides " ^ Decides.text decides) in
  let because = Option.map (fun because -> "It was asked because: " ^ Address.one_line because) asked.because in
  Printf.sprintf "Round %d, asked by %s%s: %s" asked.round asked.who decides (Address.one_line asked.question)
  :: inside (Option.to_list because @ (as_they_lie asked :: came_of asked))

let round asked = String.concat "\n" (lines asked)

(* What came along with the one thing that they chose a draft for. *)
let not_asked (round : Rounds.t) because =
  let unasked decides =
    let is_told aspect = List.mem aspect (Decides.about decides) || List.mem aspect because in
    List.filter (fun aspect -> not (is_told aspect)) round.differ in
  let differed aspects were =
    [ Printf.sprintf "%s differed too and %s not asked." (String.capitalize_ascii (Aspect.in_words aspects)) were ] in
  match round.decides with
  | None | Some Decides.Ready -> []
  | Some (Look | Build | Parts | Words as decides) ->
    (match unasked decides with
     | [] -> []
     | [ _ ] as one -> differed one "was"
     | _ :: _ :: _ as several -> differed several "were")

let more_of_it (round : Rounds.t) = match round.state with
  | Rounds.Ended (Answered { said = This _; because; _ }) -> not_asked round because
  | Ended (Answered { said = None_of_them; because; words; _ }) ->
    let differed = match round.differ with
      | [] -> []
      | _ :: _ as aspects -> [ Printf.sprintf "They differed in %s." (Aspect.in_words aspects) ] in
    (match because, words with
     | [], "" -> differed @ [ "They gave no reason. One question to them costs less than two more drafts." ]
     | _ :: _, _ | [], _ -> differed)
  | Ended (Answered { said = Alike | In_words; _ } | Withdrawn _ | Reached_nobody _) | Taken_back _ | Open -> []

(* Whoever asked has gone on from the older ones already. *)
let rounds = function
  | [] -> ""
  | newest :: older ->
    String.concat "\n" (lines newest @ inside (more_of_it newest) @ List.concat_map lines older)

(* The address stands first: whoever goes on from a choice looks for that. *)
let choice (asked : Rounds.t) =
  let told (n, { Rounds.because; words; at; who = _; said = _ }) =
    with_words
      (Printf.sprintf "%s, chosen at %s%s%s, when asked \"%s\"" (Address.draft asked.design n)
         (Time_codec.rfc3339_of_unix at) (for_what asked) (reasons because) (Address.one_line asked.question)) words in
  Option.fold (Rounds.taken asked) ~none:[] ~some:told

let choices asked = String.concat "\n" (List.concat_map choice asked)

(* An element is named as other calls take it. *)
let pin ({ design; place = { draft; frame; x; y }; say; there; id = _; at = _; picture = _ } : Pins.t) =
  let on = match there with
    | Some { mark = Some mark; words } ->
      [ Address.element (Address.draft design draft) mark; Address.one_line words ]
    | Some { mark = None; words } -> [ Address.draft design draft; words ]
    | None -> [ Address.draft design draft ] in
  Printf.sprintf "%s, at %s (%d, %d): %s" (String.concat ", " on) frame x y (Address.one_line say)

let pins all = String.concat "\n" (List.map pin all)

let where_words_lie = "in px from the left and the top of the page"

let left_there whose all ~call = match all with
  | [] -> []
  | _ :: _ ->
    let title = Printf.sprintf "What people said at places of %s, %s:" whose where_words_lie in
    [ Reply.Long { title = Some title; text = pins all; from = 0; call } ]
