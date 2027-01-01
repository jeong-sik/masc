module Config = Radio_station_config
module Edit = Radio_station_edit
module Table = Radio_station_table
module Text = Radio_station_text

open Result.Syntax

type request =
  | Status
  | Save of { revision : string; values : (string * Edit.value) list }
  | Programmes
  | Save_programme of { revision : string; channel : string; start_hour : int; values : Edit.said list }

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

let said item =
  let* item = Table.table "a value" item in
  let* key = Table.required Result.ok item "key" in
  let text = Option.bind (Table.find item "text") Table.text_of in
  let names = match Table.find item "names" with
    | None -> Ok None
    | Some _ -> Result.map Option.some (Table.texts Result.ok item "names") in
  let* names = names in
  let kind = List.find_opt (fun said -> String.equal (Edit.key said) key) Edit.unsaid in
  match kind, text, names, item.fields with
  | Some (Edit.About (about, _)), Some text, None, [ _; _ ] -> Ok (Edit.About (about, text))
  | Some (Host _), Some text, None, [ _; _ ] -> Ok (Edit.Host text)
  | Some (Panel _), None, Some names, [ _; _ ] -> Ok (Edit.Panel names)
  | (Some (About _ | Host _ | Panel _) | None), _, _, _ ->
    Table.error "%s does not say one thing about a programme" key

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
  | "programmes" ->
    let+ () = Table.only [ "action" ] asked in
    Programmes
  | "save_programme" ->
    let* () = Table.only [ "action"; "revision"; "channel"; "start_hour"; "values" ] asked in
    let* revision = Table.required Text.sha256 asked "revision" in
    let* channel = Table.required Result.ok asked "channel" in
    let* start_hour = Option.to_result ~none:"start_hour must be an hour"
      (Option.bind (Table.find asked "start_hour") Table.whole_of) in
    let* values = Result.bind (Table.items asked "values") (Masc_result_list.map said) in
    if values = [] then Error "the request changes nothing about the programme"
    else Ok (Save_programme { revision; channel; start_hour; values })
  | _ -> Error "the action must be status, save, programmes or save_programme"

let edit = function
  | Status | Programmes -> Radio_worker_laws.No_edit
  | Save _ | Save_programme _ -> Radio_worker_laws.Save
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

let people (station : Config.t) =
  let hosts = Config.all_hosts station and panel = Config.all_panelists station in
  let person name =
    `Assoc [ "name", `String name; "credit", `String (Option.value ~default:name (List.assoc_opt name station.credits));
             "host", `Bool (List.mem name hosts); "panel", `Bool (List.mem name panel) ] in
  List.map person (List.sort_uniq String.compare (hosts @ panel))

let programme (entry : Table.table) =
  let* starts = Table.whole ~most:24 ~default:0 entry "start_hour" in
  let* ends = Table.whole ~most:24 ~default:0 entry "end_hour" in
  let* format = Table.given_or "hosted" Result.ok entry "format" in
  let+ said = Masc_result_list.map (fun said ->
    let+ said = Edit.now entry said in
    let value = match (said : Edit.said) with
      | About (_, text) | Host text -> `String text
      | Panel names -> `List (List.map (fun name -> `String name) names) in
    Edit.key said, value) Edit.unsaid in
  starts, `Assoc ([ "start_hour", `Int starts; "end_hour", `Int ends; "format", `String format ] @ said)

let programmes text =
  let* station, channels = Edit.channels text in
  let channel ((channel : Config.channel), _, entries) =
    let+ programmes = Masc_result_list.map programme entries in
    let programmes = List.sort (fun (a, _) (b, _) -> Int.compare a b) programmes in
    `Assoc [ "id", `String channel.id; "name", `String channel.name;
             "default_host", `String (Option.value ~default:"" channel.air.ch_default);
             "programmes", `List (List.map snd programmes) ] in
  let+ channels = Masc_result_list.map channel channels in
  let limits = List.map (fun about -> Config.about_key about, `Int (Config.about_most about)) Config.abouts in
  `Assoc [ "revision", `String (revision text); "limits", `Assoc limits; "people", `List (people station);
           "channels", `List channels ]

type problem = Invalid of string | Private of string

let input result = Result.map_error (fun why -> Invalid why) result
let internal result = Result.map_error (fun why -> Private why) result
let diagnostic = function Invalid why | Private why -> why

let perform ~fits writes path request =
  let show page = internal (Result.bind (read path) page) in
  let save ~seen change page =
    let* was = internal (read path) in
    if not (String.equal (revision was) seen) then Error (Invalid stale)
    else
      let* (_ : Config.t) = internal (Config.of_toml was) in
      let* text = input (change was) in
      let* page = internal (page text) in
      if not (fits page) then Error (Invalid "the station's settings do not fit in one answer")
      else
        let+ () = internal (Edit.save writes path ~was text) in
        page in
  match request with
  | Status -> show status
  | Programmes -> show programmes
  | Save { revision = seen; values } -> save ~seen (fun text -> Edit.change text values) status
  | Save_programme { revision = seen; channel; start_hour; values } ->
    save ~seen (fun text -> Edit.programme text ~channel ~start_hour values) programmes

let answer ?(fits = Fun.const true) writes path request =
  Result.map_error diagnostic (perform ~fits writes path request)
