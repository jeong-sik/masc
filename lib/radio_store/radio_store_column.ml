module Db = Addon_database
module Json = Addon_records.Json

let ( let* ) = Result.bind

let texts values =
  let listed = `List (List.map (fun value -> `String value) values) in
  match Json.dumps ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false listed with
  | Ok written -> Ok (Db.text written)
  | Error reason -> Error (Json.describe reason)

let texts_at row column =
  let* written = Db.text_at row column in
  let* read = Json.of_string written in
  let not_texts = Error "a record has something else than a list of texts" in
  let text = function
    | `String value -> Ok value
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> not_texts in
  match read with
  | `List values -> Masc_result_list.map text values
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> not_texts

let flag value = Db.number (Bool.to_int value)
let flag_at row column = Result.map (fun value -> value <> 0) (Db.number_at row column)

let real_or_null = Option.fold ~none:Sqlite3.Data.NULL ~some:Db.real

let real_or_null_at (row : Db.row) column =
  if column < Array.length row && row.(column) = Sqlite3.Data.NULL then Ok None
  else Result.map Option.some (Db.real_at row column)
