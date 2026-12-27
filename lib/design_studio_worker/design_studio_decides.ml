type t = Look | Build | Parts | Words | Ready

let all = [ Look; Build; Parts; Words; Ready ]

let text = function
  | Look -> "look"
  | Build -> "build"
  | Parts -> "parts"
  | Words -> "words"
  | Ready -> "ready"

let words = List.map (fun decides -> text decides, decides) all
let word = Argument_shape.one_of words
let of_text text = Option.to_result (List.assoc_opt text words) ~none:("a round cannot decide " ^ text)
