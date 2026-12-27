module Address = Design_studio_address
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

let chose (round : Rounds.t) = function
  | Rounds.This n -> "chose " ^ Address.draft round.design n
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
  | Ended (Answered { said; because; words; who; at = _ }) ->
    with_words
      (Printf.sprintf "%s %s%s" (Option.value who ~default:"Somebody") (chose round said) (reasons because)) words

let round (asked : Rounds.t) =
  Printf.sprintf "Round %d, asked by %s: %s" asked.round asked.who (Address.one_line asked.question)
  :: inside (as_they_lie asked :: came_of asked)

let rounds asked = String.concat "\n" (List.concat_map round asked)

(* The address stands first: whoever goes on from a choice looks for that. *)
let choice (asked : Rounds.t) =
  let told (n, { Rounds.because; words; who; at; said = _ }) =
    with_words
      (Printf.sprintf "%s, chosen by %s at %s%s, when asked \"%s\"" (Address.draft asked.design n)
         (Option.value who ~default:"somebody") (Time_codec.rfc3339_of_unix at) (reasons because)
         (Address.one_line asked.question)) words in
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
