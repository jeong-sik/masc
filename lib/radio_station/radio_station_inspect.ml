module Config = Radio_station_config
module Document = Radio_station_document
module Laws = Radio_schedule_laws
module Schedule = Radio_station_schedule

type files = { files : string list; instants : int list }
type request = Files of files | Read | Protocol

let protocol : Yojson.Safe.t = `Assoc [ "radio_settings", `Int 1 ]

(* The years 1 to 9999, which are all that a calendar here can show. *)
let first_instant = -62_135_596_800
let last_instant = 253_402_300_799

let request_of_args arguments =
  let not_an_instant = Error "--at takes whole seconds since the epoch, in the years 1 to 9999" in
  let rec read request = function
    | "--at" :: value :: rest ->
      (match int_of_string_opt value with
       | Some instant when first_instant <= instant && instant <= last_instant ->
         read { request with instants = instant :: request.instants } rest
       | Some _ | None -> not_an_instant)
    | [ "--at" ] -> not_an_instant
    | ("--read" | "--protocol") :: _ -> Error "Use --read or --protocol on its own"
    | option :: _ when String.starts_with ~prefix:"--" option -> Error (option ^ " is not an option")
    | file :: rest -> read { request with files = file :: request.files } rest
    | [] when List.is_empty request.files -> Error "name the station.toml to read"
    | [] -> Ok (Files { files = List.rev request.files; instants = List.rev request.instants }) in
  match arguments with
  | [ "--read" ] -> Ok Read
  | [ "--protocol" ] -> Ok Protocol
  | _ -> read { files = []; instants = [] } arguments

let name = function Some name -> `String name | None -> `Null

let occurrence (occurrence : Schedule.occurrence) =
  `Assoc [ "title", `String occurrence.programme.sh_about.title; "start", `Int occurrence.first;
           "end", `Int occurrence.past ]

let occurrence_or_null = function Some found -> occurrence found | None -> `Null

let channel (station : Config.t) instant (channel : Config.channel) =
  let zone = station.zone in
  let on = Schedule.at zone channel instant in
  let title = Option.map (fun (show : Config.programme Laws.show) -> show.sh_about.title) on.show in
  `Assoc
    [ "channel", `String channel.id; "title", name title; "start", `Int on.starts; "end", `Int on.ends;
      "host", name (Schedule.host channel on);
      "panel", `List (List.map (fun guest -> `String guest) (Schedule.panel station channel on));
      "previous", occurrence_or_null (Schedule.previous zone channel ~before:on.starts);
      "next", occurrence_or_null (Schedule.next zone channel ~after:instant);
      "today", `List (List.map occurrence (Schedule.today zone channel instant)) ]

let instant station at =
  `Assoc [ "at", `Int at; "channels", `List (List.map (channel station at) station.Config.channels) ]

let settings station =
  Result.map (fun revision -> [ "revision", `String revision; "settings", Document.to_json station ])
    (Document.revision station)

let meaning station instants =
  Result.map (fun fields -> fields @ [ "instants", `List (List.map (instant station) instants) ])
    (settings station)

let read input =
  (* Keep one extra byte so Config can reject an oversized input even when
     its first [most_bytes] bytes alone are a complete, valid document. *)
  let capacity = Config.most_bytes + 1 in
  let buffer = Buffer.create capacity in
  (try Buffer.add_channel buffer input capacity with End_of_file -> ());
  match Result.bind (Config.of_toml (Buffer.contents buffer)) settings with
  | Ok fields -> `Assoc fields
  | Error reason -> `Assoc [ "refused", `String reason ]

let file instants path =
  match Result.bind (Config.load path) (fun station -> meaning station instants) with
  | Ok fields -> `Assoc (("file", `String path) :: fields), true
  | Error reason -> `Assoc [ "file", `String path; "refused", `String reason ], false

let files request write =
  let refused = List.fold_left (fun refused path ->
    let line, accepted = file request.instants path in
    write line;
    if accepted then refused else refused + 1) 0 request.files in
  if refused = 0 then Ok ()
  else Error (Printf.sprintf "%d of %d settings files were refused" refused (List.length request.files))

let run ~input request out =
  let write line =
    output_string out (Yojson.Safe.to_string line);
    output_char out '\n' in
  try
    let result = match request with
      | Protocol -> write protocol; Ok ()
      | Read -> write (read input); Ok ()
      | Files requested -> files requested write in
    flush out;
    result
  with Sys_error _ -> Error "Could not transfer the station settings"
