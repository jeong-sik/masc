type length =
  | Whole
  | Half
  | Quarter
  | Eighth
  | Sixteenth

let length_of_digits = function
  | "1" -> Some Whole
  | "2" -> Some Half
  | "4" -> Some Quarter
  | "8" -> Some Eighth
  | "16" -> Some Sixteenth
  | _ -> None

type duration =
  | Plain of length
  | Dotted of length
  | Double_dotted of length
  | Triplet of length
  | Grace

let ticks_of_length = function
  | Whole -> 384
  | Half -> 192
  | Quarter -> 96
  | Eighth -> 48
  | Sixteenth -> 24

let ticks = function
  | Plain length -> ticks_of_length length
  | Dotted length -> ticks_of_length length * 3 / 2
  | Double_dotted length -> ticks_of_length length * 7 / 4
  | Triplet length -> ticks_of_length length * 2 / 3
  | Grace -> 0

type markup =
  | Technique
  | Rhythm of (length -> duration)
  | Unsupported

let changes_length = function "d" | "dd" | "tu" | "gr" -> true | _ -> false

(* Two changes in one group would give one beat two lengths. Of the tuplets,
   only the triplet divides every length into whole ticks: five in the time of
   four would pull each later beat off its count. *)
let markup text =
  let words = Alphatex_text.words text in
  match List.filter changes_length words, words with
  | [], _ -> Technique
  | [ "d" ], _ -> Rhythm (fun length -> Dotted length)
  | [ "dd" ], _ -> Rhythm (fun length -> Double_dotted length)
  | [ "gr" ], _ -> Rhythm (fun _ -> Grace)
  | [ "tu" ], [ "tu"; notes ] when Option.equal Int.equal (int_of_string_opt notes) (Some 3)
    ->
      Rhythm (fun length -> Triplet length)
  | _ :: _, _ -> Unsupported
