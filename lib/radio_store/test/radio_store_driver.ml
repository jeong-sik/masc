(* Does to the records in a folder what each line of its input says, and answers
   each with a line. addons/tests/test_radio_store_in_ocaml.py has the Python
   station do the same and compares the answers and the files. *)

module Channels = Radio_store.Channels
module Config = Radio_station.Config
module Database = Radio_store.Database
module Lineup = Radio_station.Lineup

let ( let* ) = Result.bind

let rec toml : Yojson.Safe.t -> (Otoml.t, string) result = function
  | `String value -> Ok (Otoml.TomlString value)
  | `Int value -> Ok (Otoml.TomlInteger value)
  | `Float value -> Ok (Otoml.TomlFloat value)
  | `Bool value -> Ok (Otoml.TomlBoolean value)
  | `List values -> Result.map (fun values -> Otoml.TomlArray values) (Masc_result_list.map toml values)
  | `Assoc fields ->
    let field (key, value) = Result.map (fun value -> key, value) (toml value) in
    Result.map (fun fields -> Otoml.TomlTable fields) (Masc_result_list.map field fields)
  | `Null | `Intlit _ -> Error "a value that no settings file has"

let nothing result = Result.map (fun () -> `Null) result

let whole = function
  | `Int value -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ -> Error "an instant is a whole number"

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "open channel"; channel; `Float at ] ->
    let* channel = Result.bind (toml channel) Lineup.pop_up in
    nothing (Database.transaction db (fun db -> Channels.open_pop_up db channel ~at))
  | `List [ `String "close channel"; `String id ] ->
    Result.map (fun closed -> `Bool closed) (Database.transaction db (fun db -> Channels.close_pop_up db id))
  | `List [ `String "set timetable"; `String id; `List programmes; `Float at ] ->
    let* timetable = Result.bind (Masc_result_list.map toml programmes) (Lineup.timetable id) in
    nothing (Database.transaction db (fun db -> Channels.set_timetable db id timetable ~at))
  | `List [ `String "clear timetable"; `String id ] ->
    Result.map (fun programmes -> `Int programmes) (Database.transaction db (fun db -> Channels.clear_timetable db id))
  | `List [ `String "station"; `String file; `List instants ] ->
    let* station = Result.bind (Config.load file) (Channels.on_air db) in
    let* instants = Masc_result_list.map whole instants in
    Result.map (fun fields -> `Assoc fields) (Radio_station.Inspect.meaning station instants)
  | request -> failwith ("not a request: " ^ Yojson.Safe.to_string request)

let rec answer db = match In_channel.input_line stdin with
  | None -> ()
  | Some line ->
    let request = match Addon_records.Json.of_string line with Ok value -> value | Error reason -> failwith reason in
    let reply = match act db request with
      | Ok value -> `Assoc [ "ok", value ]
      | Error reason -> `Assoc [ "refused", `String reason ] in
    print_endline (Yojson.Safe.to_string reply);
    answer db

let () = match Sys.argv with
  | [| _; state |] ->
    (match Database.open_ ~state with
     | Ok db -> Fun.protect ~finally:(fun () -> Database.close db) (fun () -> answer db)
     | Error reason -> prerr_endline reason; exit 1)
  | _ -> prerr_endline "name the folder of the records"; exit 2
