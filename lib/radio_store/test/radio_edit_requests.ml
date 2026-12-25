(* The part of radio-store-driver that addons/tests/test_radio_edits_in_ocaml.py
   asks. It has nothing to do with the records. *)

module Config = Radio_station.Config
module Edit = Radio_station.Edit
module Table = Radio_station.Table

let ( let* ) = Result.bind
let words text = `String text

let value : Yojson.Safe.t -> (Edit.value, string) result = function
  | `Bool flag -> Ok (Flag flag)
  | `Int number -> Ok (Number number)
  | `String text -> Ok (Text text)
  | _ -> Error "not a value"

let shown : Edit.value -> Yojson.Safe.t = function
  | Flag flag -> `Bool flag
  | Number number -> `Int number
  | Text text -> `String text

(* [profile] holds the table under the key "speech". *)
let speech text profile =
  let* station = Config.of_toml text in
  let* document = Otoml_strings.parse profile in
  let* document = Table.table "the request" document in
  let* table = Option.to_result ~none:"no speech" (Table.find document "speech") in
  Config.speech station.local_voices "speech" table

let act db = function
  | `List [ `String "settings"; `String text ] ->
    Result.map (fun settings -> `Assoc (List.map (fun (key, value) -> key, shown value) settings)) (Edit.settings text)
  | `List [ `String "change settings"; `String text; `Assoc values ] ->
    let one (key, item) = Result.map (fun value -> key, value) (value item) in
    let* values = Masc_result_list.map one values in
    Result.map words (Edit.change text values)
  | `List [ `String "change speaker"; `String text; `String name; `String profile ] ->
    let* speech = speech text profile in
    Result.map words (Edit.speaker text name speech)
  | `List [ `String "save settings"; `String path; `String was; `String text ] ->
    Result.map (fun () -> `Null) (Edit.save None path ~was text)
  | request -> Radio_outside_requests.act db request
