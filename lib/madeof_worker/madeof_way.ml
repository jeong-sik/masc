open Argument_shape
module Ideas = Madeof_ideas
module Laws = Madeof_ideas_laws

(* A way to draw a page, told by scenes that were drawn well in it. [kinds] are
   the questions that it suits; without them it suits every one. *)
type t = { name : string; shows : string; scenes : string list; trap : string; kinds : string list option }

let shape =
  closed (
    let+ name = need "name" text
    and+ shows = need "shows" text
    and+ scenes = need "scenes" (many ~least:1 text)
    and+ trap = need "trap" text
    and+ kinds = may "kinds" (many ~least:1 text) in
    { name; shows; scenes; trap; kinds })

let to_json { name; shows; scenes; trap; _ } : Yojson.Safe.t =
  `Assoc [ "name", `String name; "shows", `String shows;
           "scenes", `List (List.map (fun scene -> `String scene) scenes); "trap", `String trap ]

let suits kind { kinds; _ } = match kind, kinds with
  | Some kind, Some kinds -> List.exists (String.equal kind) kinds
  | None, _ | _, None -> true

(* A page is always dealt the same. *)
let deal ~gathering kind = Laws.deal (Ideas.roll ~seed:(gathering ^ "/ways")) (suits kind)
