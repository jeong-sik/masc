module Address = Design_studio_address
module Drafts = Design_studio_drafts
module Question = Design_studio_question
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds
module Store = Design_studio_store

open Result.Syntax

let drafts = "design/drafts"
let to_choose = "design/to-choose"
let picks = "design/picks"
let most_rows = 100

let row lane ~id ~title ~design ~at ~actor fields : Yojson.Safe.t =
  `Assoc [
    "id", `String id; "kind", `String "event"; "lane_id", `String lane; "title", `String title;
    "subject_id", `String design; "observed_at", `Float at; "clock", `Null;
    "actor", Option.fold actor ~none:`Null ~some:(fun actor -> `String actor);
    "fields", `Assoc (("design", `String design) :: fields); "evidence", `List []; "related_ids", `List [] ]

let of_draft ({ design; n; parent; who; at; _ } : Drafts.t) =
  let address = Address.draft design n in
  let from = Option.fold parent ~none:`Null ~some:(fun parent -> `String (Address.draft design parent)) in
  row drafts ~id:address ~title:address ~design ~at ~actor:(Some who) [ "draft", `Int n; "from", from ]

let name_of ({ design; round; _ } : Rounds.t) = Printf.sprintf "%s:%d" design round

let of_round ({ design; round; who; at; _ } as asked : Rounds.t) =
  row to_choose ~id:(name_of asked) ~title:(Printf.sprintf "%s %d번째 물음" design round) ~design ~at ~actor:(Some who)
    [ "round", `Int round ]

(* On the screen an empty place would look like a fault. *)
let or_none = function "" -> "없음" | text -> text

let of_choice ({ design; _ } as asked : Rounds.t) =
  Option.map (fun (n, { Rounds.because; words; who; at; said = _ }) ->
      let because = String.concat ", " (List.map Question.facet_label because) in
      row picks ~id:(name_of asked ^ ":answer") ~title:(Address.draft design n) ~design ~at ~actor:who
        [ "draft", `Int n; "because", `String (or_none because); "words", `String (or_none (Reply.clipped words)) ])
    (Rounds.taken asked)

let observation store =
  Store.read store (fun db ->
      let* drafts = Drafts.newest db ~most:most_rows in
      let* asked = Rounds.newest db ~most:most_rows in
      let+ taken = Rounds.newest_taken db ~most:most_rows in
      let rows = List.map of_draft drafts @ List.map of_round asked @ List.filter_map of_choice taken in
      `Assoc [ "rows", `List rows; "coverage", `List [] ])
