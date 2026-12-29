module Address = Design_studio_address
module Decides = Design_studio_decides
module Foundation = Design_studio_foundation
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
  | _ :: _ as because -> ", because of " ^ String.concat ", " (List.map Foundation.facet_text because)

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

let without_a_reason (round : Rounds.t) = match round.state with
  | Rounds.Ended (Answered { said = None_of_them; because = []; words = ""; _ }) ->
    [ "They gave no reason. One question to them costs less than two more drafts." ]
  | Ended (Answered { said = This _ | Alike | None_of_them | In_words; _ } | Withdrawn _ | Reached_nobody _)
  | Taken_back _ | Open -> []

(* Whoever asked has gone on from the older ones already. *)
let rounds = function
  | [] -> ""
  | newest :: older ->
    String.concat "\n" (lines newest @ inside (without_a_reason newest) @ List.concat_map lines older)

(* The address stands first: whoever goes on from a choice looks for that. *)
let choice (asked : Rounds.t) =
  let told (n, { Rounds.because; words; at; who = _; said = _ }) =
    with_words
      (Printf.sprintf "%s, chosen at %s%s%s, when asked \"%s\"" (Address.draft asked.design n)
         (Time_codec.rfc3339_of_unix at) (for_what asked) (reasons because) (Address.one_line asked.question)) words in
  Option.fold (Rounds.taken asked) ~none:[] ~some:told

let choices asked = String.concat "\n" (List.concat_map choice asked)

(* An element is named as other calls take it. What a person picked is known also where nobody can say what it is. *)
let pin ({ design; by; place = { draft; frame; x; y }; picked; say; there; id = _; at = _; picture = _ } : Pins.t) =
  let draft = Address.draft design draft in
  let on = match there, picked with
    | Some { mark = Some mark; words }, (Some _ | None) -> [ Address.element draft mark; Address.one_line words ]
    | Some { mark = None; words }, (Some _ | None) -> [ draft; words ]
    | None, Some mark -> [ Address.element draft mark ]
    | None, None -> [ draft ] in
  let by = match by with A_person -> "" | A_keeper name -> ", said by the Keeper " ^ name in
  Printf.sprintf "%s, at %s (%d, %d)%s: %s" (String.concat ", " on) frame x y by (Address.one_line say)

let pins all = String.concat "\n" (List.map pin all)

let left_at = Printf.sprintf "What was said at places of %s, in px from the left and the top of the page, by a person \
                              where no Keeper is named"

let left_there whose all ~call = match all with
  | [] -> []
  | _ :: _ ->
    [ Reply.Long { title = Some (left_at whose ^ ":"); text = pins all; from = 0; call } ]
