open Argument_shape
module Ideas = Madeof_ideas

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

(* Each idea of a page has another way, and a page keeps the three that it was
   dealt. The others come in only where too few suit the question. *)
let deal ~gathering kind ways =
  let seed = gathering ^ "/ways" in
  let wanted = List.length Ideas.slots in
  let suited, others = List.partition (suits kind) ways in
  let first = Ideas.draw ~seed wanted suited in
  List.combine Ideas.slots (first @ Ideas.draw ~seed (wanted - List.length first) others)
