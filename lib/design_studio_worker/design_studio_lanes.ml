module Address = Design_studio_address
module Drafts = Design_studio_drafts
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

let of_answer ({ design; round; state; _ } as asked : Rounds.t) = match state with
  | Rounds.Ended (Answered { who; at; _ }) ->
    Some (row picks ~id:(name_of asked ^ ":answer") ~title:(Printf.sprintf "%s %d번째 물음의 답" design round) ~design ~at
            ~actor:who [ "round", `Int round ])
  | Open | Taken_back _ | Ended (Withdrawn _) -> None

let observation store =
  Store.read store (fun db ->
      let* drafts = Drafts.newest db ~most:most_rows in
      let* asked = Rounds.newest db ~most:most_rows in
      let+ answered = Rounds.newest_answered db ~most:most_rows in
      let rows = List.map of_draft drafts @ List.map of_round asked @ List.filter_map of_answer answered in
      `Assoc [ "rows", `List rows; "coverage", `List [] ])
