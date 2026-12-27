module Loss = Design_studio_loss
module Shape = Argument_shape
module Wire = Design_studio_wire

(* The engine hands a page back in one line, which may have 4 MiB. *)
let largest = 1024 * 1024

type source = Page | Css | Tokens | Tailwind | Design_md

let source_text = function
  | Page -> "page"
  | Css -> "css"
  | Tokens -> "tokens"
  | Tailwind -> "tailwind"
  | Design_md -> "design.md"

let sources = List.map (fun source -> source_text source, source) [ Page; Css; Tokens; Tailwind; Design_md ]
let source = Shape.one_of sources

type t = { foundation : string; sheet : string option; told : string list; lost : Loss.t list }

let asked what ~bytes ~name ~lang =
  let string text : Yojson.Safe.t = `String text in
  Wire.question Wire.Drawing "lift"
    [ "from", string what; "bytes", string bytes; "name", string name; "lang", string lang ]

let question source ~bytes ~name ~lang =
  asked (source_text source) ~bytes ~name ~lang
    Shape.(closed (
        that (fun lifted -> match source, lifted.sheet with
            | Page, None -> Error "must have a sheet, since a page was read"
            | Page, Some _ | (Css | Tokens | Tailwind | Design_md), (Some _ | None) -> Ok lifted)
          (let+ foundation = need "foundation" text and+ sheet = may "sheet" any_text
           and+ told = need "say" (many any_text) and+ lost = need "lost" (many Loss.shape) in
           { foundation; sheet; told; lost })))

(* The question has a name and a language, whatever it is about. Nothing of a
   picture gets one of them. *)
let colours ~bytes =
  asked "picture" ~bytes ~name:"picture" ~lang:"en"
    Shape.(closed (let+ told = need "say" (many any_text) and+ () = need "lost" nothing_in_it in told))
