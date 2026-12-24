module Database = Radio_store_database
module Db = Addon_database

type kind =
  | Enjoy
  | Music
  | Talk

let kinds = [ Enjoy; Music; Talk ]

let kind_to_string = function
  | Enjoy -> "enjoy"
  | Music -> "music"
  | Talk -> "talk"

let place ~channel ~start kind = [ Db.text channel; Db.number start; Db.text (kind_to_string kind) ]

let add db ~channel ~start kind =
  Result.map ignore
    (Database.change db
       "INSERT INTO reactions(channel, slot_start, kind, count) VALUES(?, ?, ?, 1) \
        ON CONFLICT(channel, slot_start, kind) DO UPDATE SET count = count + 1" (place ~channel ~start kind))

let count db ~channel ~start kind =
  Result.map (function count :: _ -> count | [] -> 0)
    (Database.rows db "SELECT count FROM reactions WHERE channel = ? AND slot_start = ? AND kind = ?"
       (place ~channel ~start kind) (fun row -> Db.number_at row 0))
