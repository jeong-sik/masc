module Aspect = Design_studio_aspect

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

(* What is largest is seen first, so another build has letters of other sizes.
   What is put in or left out moves the rest. *)
let about = function
  | Look -> Aspect.[ Facet Colour; Facet Type; Facet Scale; Facet Shape ]
  | Build -> Aspect.[ Build; Facet Scale ]
  | Parts -> Aspect.[ Content; Build; Facet Scale ]
  | Words -> [ Aspect.Content ]
  | Ready -> []
