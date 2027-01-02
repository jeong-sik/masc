module Config = Radio_station_config
module Edit = Radio_station_edit
module Table = Radio_station_table
module Text = Radio_station_text

open Result.Syntax

type request =
  | Status
  | Save of { revision : string; values : (string * Edit.value) list }
  | Programmes
  | Save_programmes of { revision : string; edits : Edit.edit list }
  | Add_person of { revision : string; name : string; roles : Edit.role list; credit : string option }

let value item =
  let* item = Table.table "a value" item in
  let* key = Table.required Result.ok item "key" in
  let given = function
    | "boolean", value -> Option.map (fun flag -> Edit.Flag flag) (Table.flag_of value)
    | "integer", value -> Option.map (fun number -> Edit.Number number) (Table.whole_of value)
    | "text", value -> Option.map (fun text -> Edit.Text text) (Table.text_of value)
    | _ -> None in
  match List.map given (List.remove_assoc "key" item.fields) with
  | [ Some value ] ->
    (match value with
     | Edit.Number number when not (Edit.exact number) ->
       Table.error "%s is outside the dashboard's safe integer range (-9007199254740991 to 9007199254740991)" key
     | Edit.Number _ | Edit.Flag _ | Edit.Text _ -> Ok (key, value))
  | _ -> Table.error "%s must have one of a boolean, an integer and a text" key

let said item =
  let* item = Table.table "a value" item in
  let* key = Table.required Result.ok item "key" in
  let text = Option.bind (Table.find item "text") Table.text_of in
  let hour = Option.bind (Table.find item "hour") Table.whole_of in
  let* names = match Table.find item "names" with
    | None -> Ok None
    | Some _ -> Result.map Option.some (Table.texts Result.ok item "names") in
  let kind = List.find_opt (fun said -> String.equal (Edit.key said) key) Edit.unsaid in
  let given = match kind with
    | Some (Edit.Start _) -> Option.map (fun hour -> Edit.Start hour) hour
    | Some (End _) -> Option.map (fun hour -> Edit.End hour) hour
    | Some (About (about, _)) -> Option.map (fun text -> Edit.About (about, text)) text
    | Some (Host _) -> Option.map (fun text -> Edit.Host text) text
    | Some (Panel _) -> Option.map (fun names -> Edit.Panel names) names
    | None -> None in
  match given, item.fields with
  | Some said, [ _; _ ] -> Ok said
  | (Some _ | None), _ -> Table.error "%s does not say one thing about a programme" key

(* A start hour is the one in the file. With values it changes that programme,
   and values without one add another. *)
let programme_edit item =
  let* item = Table.table "a programme" item in
  let* () = Table.only [ "channel"; "start_hour"; "values"; "remove" ] item in
  let* channel = Table.required Result.ok item "channel" in
  let* start_hour = match Table.find item "start_hour" with
    | None -> Ok None
    | Some hour -> Result.map Option.some (Option.to_result ~none:"start_hour must be an hour" (Table.whole_of hour)) in
  let values () =
    let* values = Result.bind (Table.items item "values") (Masc_result_list.map said) in
    if values = [] then Error "values must say something about the programme" else Ok values in
  match start_hour, Table.find item "values", Option.map Table.flag_of (Table.find item "remove") with
  | Some start_hour, Some _, None ->
    let+ values = values () in
    Edit.Change { channel; start_hour; values }
  | Some start_hour, None, Some (Some true) -> Ok (Edit.Remove { channel; start_hour })
  | None, Some _, None ->
    let+ values = values () in
    Edit.Add { channel; values }
  | (Some _ | None), (Some _ | None), (Some (Some _ | None) | None) ->
    Error "give a programme values, or its start_hour with values or with remove"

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
  | "save_programmes" ->
    let* () = Table.only [ "action"; "revision"; "programmes" ] asked in
    let* revision = Table.required Text.sha256 asked "revision" in
    let* edits = Result.bind (Table.items asked "programmes") (Masc_result_list.map programme_edit) in
    if edits = [] then Error "the request names no programme" else Ok (Save_programmes { revision; edits })
  | "add_person" ->
    let* () = Table.only [ "action"; "revision"; "name"; "roles"; "credit" ] asked in
    let* revision = Table.required Text.sha256 asked "revision" in
    let* name = Table.required Text.handle asked "name" in
    let role key = Option.to_result ~none:"must be host, panel or newsroom"
        (List.find_opt (fun role -> String.equal (Edit.role_key role) key) Edit.roles) in
    let* roles = Table.texts role asked "roles" in
    let* credit = Table.given Result.ok asked "credit" in
    if roles = [] then Error "the request gives the person no role" else Ok (Add_person { revision; name; roles; credit })
  | _ -> Error "the action must be status, save, programmes, save_programmes or add_person"

let edit = function
  | Status | Programmes -> Radio_worker_laws.No_edit
  | Save _ | Save_programmes _ | Add_person _ -> Radio_worker_laws.Save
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
  let+ settings = Edit.settings text in
  `Assoc [ "revision", `String (revision text); "settings", `List (List.map shown settings) ]

let people (station : Config.t) =
  let named : Edit.role -> string list = function
    | Presenter -> Config.all_hosts station
    | Guest -> Config.all_panelists station
    | Reporter -> station.newsroom in
  let lists = List.map (fun role -> Edit.role_key role, named role) Edit.roles in
  let person name =
    `Assoc ([ "name", `String name; "credit", `String (Config.credit station name) ]
            @ List.map (fun (key, names) -> key, `Bool (List.mem name names)) lists) in
  List.map person (List.sort_uniq String.compare (List.concat_map snd lists))

let programme position (entry : Table.table) =
  let index = Option.value ~default:position (Option.bind (Table.find entry "index") Table.whole_of) in
  let* format = Table.given_or "hosted" Result.ok entry "format" in
  let+ said = Masc_result_list.map (Edit.now entry) Edit.unsaid in
  let value : Edit.said -> Yojson.Safe.t = function
    | Start hour | End hour -> `Int hour
    | About (_, text) | Host text -> `String text
    | Panel names -> `List (List.map (fun name -> `String name) names) in
  let starts = List.find_map (function
    | Edit.Start hour -> Some hour
    | End _ | About _ | Host _ | Panel _ -> None) said in
  starts, `Assoc (("index", `Int index) :: ("format", `String format) :: List.map (fun said -> Edit.key said, value said) said)

let programmes text =
  let* station, channels = Edit.channels text in
  let channel ((channel : Config.channel), entries) =
    let+ programmes = Masc_result_list.mapi programme entries in
    let programmes = List.sort (fun (a, _) (b, _) -> Option.compare Int.compare a b) programmes in
    `Assoc [ "id", `String channel.id; "name", `String channel.name; "enabled", `Bool channel.air.ch_enabled;
             "default_host", `String (Option.value ~default:"" channel.air.ch_default);
             "programmes", `List (List.map snd programmes) ] in
  let+ channels = Masc_result_list.map channel channels in
  let limits = List.map (fun about -> Config.about_key about, `Int (Config.about_most about)) Config.abouts in
  `Assoc [ "revision", `String (revision text); "limits", `Assoc limits; "people", `List (people station);
           "channels", `List channels ]

type problem = Edit.problem = Invalid of string | Private of string

let input result = Result.map_error (fun why -> Invalid why) result
let internal result = Result.map_error (fun why -> Private why) result
let diagnostic = function Invalid why | Private why -> why

let perform ?(on_air = Result.ok) ~fits writes path request =
  let current () =
    let* text = internal (read path) in
    let* station = Result.map_error (fun _ ->
      Invalid "Fix the station configuration before editing settings") (Config.of_toml text) in
    let+ (_ : Config.t) = on_air station in
    text in
  let check_size page =
    if fits page then Ok page else Error (Invalid "the station's settings do not fit in one answer") in
  let show page =
    let* text = current () in
    let* answer = internal (page text) in
    check_size answer in
  let save ~seen change page =
    let* was = current () in
    if not (String.equal (revision was) seen) then Error (Invalid stale)
    else
      let* text = input (change was) in
      let* candidate = input (Config.of_toml text) in
      let* (_ : Config.t) = on_air candidate in
      let* page = internal (page text) in
      let* page = check_size page in
      let+ () = Edit.save writes path ~was text in
      page in
  match request with
  | Status -> show status
  | Programmes -> show programmes
  | Save { revision = seen; values } -> save ~seen (fun text -> Edit.change text values) status
  | Save_programmes { revision = seen; edits } -> save ~seen (fun text -> Edit.programmes text edits) programmes
  | Add_person { revision = seen; name; roles; credit } ->
    save ~seen (fun text -> Edit.add_person text name roles ~credit) programmes

let answer ?(fits = Fun.const true) writes path request =
  Result.map_error diagnostic (perform ~fits writes path request)
