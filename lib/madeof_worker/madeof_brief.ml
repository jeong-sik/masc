(* What a Keeper hands over of a page, as it is kept and as the questions tell it. *)
module Ideas = Madeof_ideas
module Preset = Madeof_preset

type t = {
  question : string;
  reader : string option;
  goal : string option;
  notes : string option;
  kind : Preset.kind option;
  sheet : Ideas.sheet;
}

let facts { sheet; _ } : string * Yojson.Safe.t = "facts", `String sheet.text

let about { question; reader; goal; notes; _ } : (string * Yojson.Safe.t) list =
  let may key = Option.map (fun words -> key, `String words) in
  ("question", `String question)
  :: List.filter_map Fun.id [ may "reader" reader; may "goal" goal; may "notes" notes ]

let staging { kind; _ } = Option.to_list (Option.map (fun kind -> "staging", Preset.kind_json kind) kind)

let to_json brief : Yojson.Safe.t = `Assoc (about brief @ staging brief @ [ facts brief ])

let shape =
  let open Argument_shape in
  closed (
    let+ question = need "question" text
    and+ reader = may "reader" text
    and+ goal = may "goal" text
    and+ notes = may "notes" text
    and+ kind = may "staging" Preset.kind
    and+ sheet = need "facts" (checked Ideas.sheet text) in
    { question; reader; goal; notes; kind; sheet })
