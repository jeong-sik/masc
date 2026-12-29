module Json = Addon_records.Json

open Result.Syntax

type line = { send : string -> unit; hear : unit -> string option }
type connect = url:string -> closed:(int -> unit) -> (line -> (string, string) result) -> (string, string) result

let address = "wss://api.elevenlabs.io"
let model = Radio_station.Config.route_name (Eleven_turbo None)

let messages ~key ~voice words : Yojson.Safe.t list =
  [ `Assoc [ "voices", `List [ `String voice ]; "xi_api_key", `String key ];
    `Assoc [ "inputs", `List [ `Assoc [ "voice_id", `String voice; "text", `String words; "new_turn", `Bool false ] ] ];
    `Assoc [ "close_socket", `Bool true ] ]

type message = { sound : string; last : bool }

let read text =
  match Json.of_string text with
  | Ok (`Assoc said) ->
    (match List.assoc_opt "error" said, List.assoc_opt "audio" said with
     | (None | Some `Null), sound ->
       let+ sound = match sound with
         | None | Some `Null -> Ok ""
         | Some (`String digits) -> Result.map_error (fun (`Msg reason) -> reason) (Base64.decode digits)
         | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) -> Error "the sound is no text" in
       { sound; last = List.assoc_opt "is_final" said = Some (`Bool true) }
     | Some _, _ -> Error "the voice service refused the line")
  | Ok (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | Error _ ->
    Error "the voice service said something else"

let rec gather line kept ~heard =
  match line.hear () with
  | None -> Error "the voice service stopped before the end"
  | Some text ->
    let* { sound; last } = read text in
    if sound <> "" && Buffer.length kept = 0 then heard ();
    Buffer.add_string kept sound;
    if Buffer.length kept > Radio_sounds.Voice.most_bytes then Error "the recording is too long"
    else if last then Ok (Buffer.contents kept)
    else gather line kept ~heard

let ask connect ~address ~key ~voice words ~heard ~closed =
  let url =
    Printf.sprintf "%s/v1/text-to-dialogue/stream-input?model_id=%s&output_format=mp3_44100_128" address model in
  connect ~url ~closed (fun line ->
    List.iter (fun message -> line.send (Yojson.Safe.to_string message)) (messages ~key ~voice words);
    gather line (Buffer.create 65_536) ~heard)
