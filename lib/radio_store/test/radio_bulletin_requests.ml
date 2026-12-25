(* The part of radio-store-driver that addons/tests/test_radio_bulletins_in_ocaml.py
   asks. One request is a day at the station. The test keeps the time and what the
   station does in files, which its programs can change in the middle of a recording. *)

module Clip = Radio_bulletins.Clip
module Regions = Radio_bulletins.Regions
module Requests = Radio_voice_requests
module Traffic = Radio_bulletins.Traffic
module Voice = Radio_sounds.Voice
module Weather = Radio_bulletins.Weather

open Result.Syntax

type day = {
  files : string;
  recordings : string;  (** The folder of the station's sounds. *)
  weather : Weather.t;
  traffic : Traffic.t;
  limits : Radio_voices.Reading.limits;
  mutable played : (string * string * float) list;  (** The report, the channel, and the instant that counts. *)
  mutable recorded : Voice.t list;  (** The weather, in the order in which it was published. *)
}

let kept day name = match Yojson.Safe.from_file (Filename.concat day.files name) with
  | value -> value
  | exception (Sys_error reason | Yojson.Json_error reason) -> failwith (name ^ ": " ^ reason)

let now day () = match kept day "clock" with
  | `Float at -> at
  | `Int at -> Float.of_int at
  | _ -> failwith "no time"

let names field value = match Requests.field field value with
  | Ok (`List names) -> List.filter_map Yojson.Safe.Util.to_string_option names
  | Ok _ | Error _ -> failwith field

let live value = Requests.field "live" value = Ok (`Bool true)

let on_air day channels =
  let station = kept day "station" in
  live station && List.exists (fun channel -> List.mem channel (names "enabled" station)) channels

let free day channel = on_air day [ channel ] && List.mem channel (names "free" (kept day "station"))

let weather_told day ~channel ~until =
  Ok (List.exists (fun (report, at, held) -> report = "weather" && at = channel && held >= until) day.played)

let traffic_told day ~channel ~since =
  Ok (List.exists (fun (report, at, began) -> report = "traffic" && at = channel && began > since) day.played)

let clip ({ title; words; file; seconds; from; until } : Clip.t) : Yojson.Safe.t =
  `Assoc
    [ "title", `String title; "words", `String words; "file", `String (file :> string); "seconds", `Float seconds;
      "from", `Float from; "until", `Float until ]

let offered found = Result.map (Option.fold ~none:`Null ~some:clip) found

let texts names : Yojson.Safe.t = `List (List.map (fun name -> `String name) names)
let digest sound : Yojson.Safe.t = `String Digestif.SHA256.(to_hex (digest_string sound))

(* What a listener gets of it, with the first and the last ending and with one that
   nobody made. *)
let page day channel file : Yojson.Safe.t =
  let now = now day () in
  let readings = Option.value (Weather.readings day.weather ~channel ~now) ~default:`Null in
  match Weather.playing day.weather ~channel file ~now with
  | None -> `List [ readings ]
  | Some recording ->
    let named = List.map (fun (ending : Regions.ending) -> (ending.file :> string)) recording.endings in
    let few = match named with
      | [] -> []
      | first :: _ -> [ first; List.nth named (List.length named - 1) ] in
    let sound name = Option.fold ~none:`Null ~some:digest (Weather.sound recording name) in
    `List [ readings; Weather.endings recording; `List (List.map sound (few @ [ "weather-nobody.mp3" ])) ]

(* The program that speaks the endings goes on when it reads the next line. *)
let published day said channels =
  let channel = match channels with
    | first :: _ -> first
    | [] -> failwith "nobody has the weather" in
  let now = now day () in
  match Weather.offer day.weather ~told:(fun ~until:_ -> Ok false) ~channel ~now ~room:None with
  | Error reason -> failwith reason
  | Ok None -> said := `Null :: !said
  | Ok (Some made) ->
    if not (List.mem made.file day.recorded) then day.recorded <- day.recorded @ [ made.file ];
    let news = `List [ texts channels; clip made; page day channel made.file ] in
    said := news :: !said;
    Requests.write (Filename.concat day.files "published") channel

let maybe_text = function
  | `String text -> Ok text
  | _ -> Error "nobody answers"

let step day = function
  | `List [ `String "weather"; answer ] ->
    let said = ref [] in
    let fetch () =
      let* page = maybe_text answer in
      Radio_reports.Weather.parse page ~now:(now day ()) in
    let refreshed =
      Weather.refresh day.weather day.limits ~fetch ~now:(now day) ~on_air:(on_air day) ~changed:(published day said) in
    let ended = match refreshed with
      | Ok asked -> `Bool asked
      | Error _ -> `String "refused" in
    Ok (`List (ended :: List.rev !said))
  | `List [ `String "traffic"; answer; `String date; `String age ] ->
    let fetch () =
      let* body = maybe_text answer in
      Radio_reports.Traffic.parse body ~date ~age ~now:(now day ()) in
    let told ~channel ~since = traffic_told day ~channel ~since in
    let refreshed = Traffic.refresh day.traffic day.limits ~fetch ~now:(now day) ~told ~free:(free day) in
    Ok (match refreshed with
      | Ok channels -> `List [ texts channels; `Float (Traffic.pause day.traffic) ]
      | Error _ -> `List [ `String "refused"; `Float (Traffic.pause day.traffic) ])
  | `List [ `String "ask"; `String channel; `Float room ] ->
    let told ~channel ~since = traffic_told day ~channel ~since in
    Result.map (fun () -> `Null) (Traffic.ask day.traffic ~told ~channel ~now:(now day ()) ~room)
  | `List [ `String "offer"; `String channel; room ] ->
    let* room = match room with
      | `Null -> Ok None
      | `Float room -> Ok (Some room)
      | _ -> Error "no room" in
    let now = now day () in
    let* weather =
      offered (Weather.offer day.weather ~told:(fun ~until -> weather_told day ~channel ~until) ~channel ~now ~room) in
    let told ~channel ~since = traffic_told day ~channel ~since in
    let+ traffic = offered (Traffic.offer day.traffic ~told ~channel ~now ~room) in
    `List [ weather; traffic ]
  | `List [ `String "page"; `String channel; `Int which ] ->
    let+ file = match List.nth_opt day.recorded which with
      | Some file -> Ok file
      | None -> Option.to_result ~none:"no name" (Voice.of_string "weather-nobody.mp3") in
    page day channel file
  | `List [ `String "plays"; `String report; `String channel; `Float at ] ->
    day.played <- (report, channel, at) :: day.played;
    Ok `Null
  | `List [ `String "write"; `String path; `String text ] ->
    Out_channel.with_open_bin (Filename.concat day.files path) (fun to_ -> output_string to_ text);
    Ok `Null
  | `String "lose" ->
    let path file = Filename.concat day.recordings (file : Voice.t :> string) in
    List.iter Sys.remove (List.filter Sys.file_exists (List.map path day.recorded));
    Ok `Null
  | _ -> Error "nothing that happens at a station"

let day env settings steps =
  let* files = Requests.text "files" settings in
  let* script = Requests.text "endings" settings in
  let* first = Requests.number "soon" settings in
  let* again = Requests.number "again" settings in
  let* limits = Requests.limits settings in
  let* voices = Requests.voices settings (ref `Null) in
  let reading = Radio_voices.Reading.create env voices in
  let endings =
    Option.map (fun (preset : Radio_voices.Machine.preset) -> { preset with Radio_voices.Machine.script }) voices.preset in
  let warnings = ref [] in
  let warn why = warnings := `String why :: !warnings in
  let weather =
    Weather.create env reading ~endings { Regions.first; again } ~settings:(Filename.concat files "weather.json") ~warn in
  let traffic = Traffic.create reading ~settings:(Filename.concat files "traffic.json") in
  let day = { files; recordings = voices.folder; weather; traffic; limits; played = []; recorded = [] } in
  let+ answers = Masc_result_list.map (step day) steps in
  `List [ `List answers; `List (List.rev !warnings) ]

let act db = function
  | `List [ `String "a day"; settings; `List steps ] ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Masc_http_client.with_scoped_pool ~sw ~env (fun () -> day env settings steps)))
  | `List [ `String "pauses"; `Int failures ] ->
    Ok (`List (List.init failures (fun failures -> `Float (Weather.pause ~failures))))
  | request -> Radio_desk_requests.act db request
