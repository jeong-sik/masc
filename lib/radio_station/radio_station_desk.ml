module Config = Radio_station_config
module Edit = Radio_station_edit
module Table = Radio_station_table
module Text = Radio_station_text

open Result.Syntax

type request = Status | Save of { revision : string; values : (string * Edit.value) list }

let value item =
  let* item = Table.table "a value" item in
  let* key = Table.required Result.ok item "key" in
  let given = function
    | "boolean", value -> Option.map (fun flag -> Edit.Flag flag) (Table.flag_of value)
    | "integer", value -> Option.map (fun number -> Edit.Number number) (Table.whole_of value)
    | "text", value -> Option.map (fun text -> Edit.Text text) (Table.text_of value)
    | _ -> None in
  match List.map given (List.remove_assoc "key" item.fields) with
  | [ Some value ] -> Ok (key, value)
  | _ -> Table.error "%s must have one of a boolean, an integer and a text" key

let request asked =
  let* asked = Table.of_json asked in
  let* asked = Table.table "the request" asked in
  let* action = Table.required Result.ok asked "action" in
  match action with
  | "status" ->
    let+ () = Table.only [ "action" ] asked in
    Status
  | "save" ->
    let* () = Table.only [ "action"; "revision"; "values" ] asked in
    let* revision = Table.required Text.sha256 asked "revision" in
    let* values = Result.bind (Table.items asked "values") (Masc_result_list.map value) in
    if values = [] then Error "the request changes no setting" else Ok (Save { revision; values })
  | _ -> Error "the action must be status or save"

let edit = function Status -> Radio_worker_laws.No_edit | Save _ -> Radio_worker_laws.Save
let reads_only request = Radio_worker_laws.after_edit (edit request) = Radio_worker_laws.Reads_only

let stale = "The station's settings changed meanwhile. Read them again before you save."

let read path =
  let* text = Radio_station_file.read path ~most:Config.most_bytes in
  Option.to_result ~none:(path ^ " is not there") text

let revision text = Digestif.SHA256.(to_hex (digest_string text))

let shown (key, (value : Edit.value)) =
  let kind, value = match value with
    | Flag flag -> "boolean", `Bool flag
    | Number number -> "integer", `Int number
    | Text text -> "text", `String text in
  `Assoc [ "key", `String key; "kind", `String kind; "value", value ]

let status text =
  let* (_ : Config.t) = Config.of_toml text in
  let+ settings = Edit.settings text in
  `Assoc [ "revision", `String (revision text); "settings", `List (List.map shown settings) ]

type problem = Invalid of string | Private of string

let input result = Result.map_error (fun why -> Invalid why) result
let internal result = Result.map_error (fun why -> Private why) result
let diagnostic = function Invalid why | Private why -> why

let perform ~fits writes path = function
  | Status -> internal (Result.bind (read path) status)
  | Save { revision = seen; values } ->
    let* was = internal (read path) in
    if not (String.equal (revision was) seen) then Error (Invalid stale)
    else
      let* (_ : Config.t) = internal (Config.of_toml was) in
      let* text = input (Edit.change was values) in
      let* page = internal (status text) in
      if not (fits page) then Error (Invalid "the station's settings do not fit in one answer")
      else
        let+ () = internal (Edit.save writes path ~was text) in
        page

let answer ?(fits = Fun.const true) writes path request =
  Result.map_error diagnostic (perform ~fits writes path request)
