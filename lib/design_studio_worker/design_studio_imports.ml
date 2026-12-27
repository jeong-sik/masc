module Loss = Design_studio_loss
module Protocol = Design_studio_protocol
module Store = Design_studio_store

open Result.Syntax

type t = { source : Protocol.source; bytes : string; told : string list; lost : Loss.t list }

let called = function
  | Protocol.Page -> "a page"
  | Css -> "CSS"
  | Tokens -> "design tokens"
  | Tailwind -> "a Tailwind theme"
  | Design_md -> "a DESIGN.md"

let keep db ~design n { source; bytes; told; lost } =
  Store.add db "INSERT INTO imports(design, draft, source, bytes, told, lost) VALUES (?, ?, ?, ?, ?, ?)"
    [ Store.text design; Store.number n; Store.text (Protocol.source_text source); Store.text bytes; Store.texts told;
      Store.json (`List (List.map Loss.to_json lost)) ]

let of_draft db ~design n =
  Store.first db "SELECT source, bytes, told, lost FROM imports WHERE design = ? AND draft = ?"
    [ Store.text design; Store.number n ] (fun row ->
      let* source = Store.text_at row 0 in
      let* source = Argument_shape.read Protocol.source "what it was read off" (`String source) in
      let* bytes = Store.text_at row 1 in
      let* told = Store.texts_at row 2 in
      let+ lost = Store.json_at Argument_shape.(many Loss.shape) row 3 in
      { source; bytes; told; lost })
