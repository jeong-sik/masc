module Address = Design_studio_address
module Drafts = Design_studio_drafts
module Store = Design_studio_store

let lane = "design/drafts"
let most_rows = 100

let row (draft : Drafts.t) : Yojson.Safe.t =
  let address = Address.draft draft.design draft.n in
  let from = match draft.parent with
    | Some parent -> `String (Address.draft draft.design parent)
    | None -> `Null in
  `Assoc [
    "id", `String address; "kind", `String "event"; "lane_id", `String lane; "title", `String address;
    "subject_id", `String draft.design; "observed_at", `Float draft.at; "clock", `Null; "actor", `String draft.who;
    "fields", `Assoc [ "design", `String draft.design; "draft", `Int draft.n; "from", from ];
    "evidence", `List []; "related_ids", `List [] ]

let observation store =
  Result.map (fun drafts -> `Assoc [ "rows", `List (List.map row drafts); "coverage", `List [] ])
    (Store.read store (Drafts.newest ~most:most_rows))
