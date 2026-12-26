module Address = Design_studio_address
module Foundation = Design_studio_foundation
module Pins = Design_studio_pins
module Question = Design_studio_question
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

let inside lines = List.map (fun line -> "  " ^ line) lines

let came_of (round : Rounds.t) = match round.state with
  | Rounds.Open -> [ "Nobody has answered yet." ]
  | Taken_back why | Ended (Withdrawn why) -> [ "It was taken back: " ^ Address.one_line why ]
  | Ended (Answered { said; because; words; who; at = _ }) ->
    let reasons = match because with
      | [] -> ""
      | _ :: _ -> ", because of " ^ String.concat ", " (List.map Foundation.facet_text because) in
    let answer = Printf.sprintf "%s %s%s" (Option.value who ~default:"Somebody") (chose round said) reasons in
    if String.equal words "" then [ answer ^ "." ] else (answer ^ ":") :: inside (String.split_on_char '\n' words)

let round (asked : Rounds.t) =
  Printf.sprintf "Round %d, asked by %s: %s" asked.round asked.who (Address.one_line asked.question)
  :: inside (as_they_lie asked :: came_of asked)

let rounds asked = String.concat "\n" (List.concat_map round asked)

(* An element is named as other calls take it. *)
let pin ({ design; place = { draft; frame; x; y }; say; there; id = _; at = _ } : Pins.t) =
  let on = match there with
    | Some { mark = Some mark; words } -> [ Address.element design draft mark; Address.one_line words ]
    | Some { mark = None; words } -> [ Address.draft design draft; words ]
    | None -> [ Address.draft design draft ] in
  Printf.sprintf "%s, at %s (%d, %d): %s" (String.concat ", " on) frame x y (Address.one_line say)

let pins all = String.concat "\n" (List.map pin all)
