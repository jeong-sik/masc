module Program = Radio_outside.Program
module Health = Radio_voices_health

open Result.Syntax

type masc = { program : string; workspace : string; port : int }
type preset = { python : string; script : string; model : string }

let masc_seconds = 30.
let say_seconds = 30.
let list_seconds = 10.

let something said = if said = "" then Error "it said nothing" else Ok said

let http_code prefix code =
  let length = String.length prefix in
  if String.length code = length + 3 && String.starts_with ~prefix code then
    match int_of_string_opt (String.sub code length 3) with
    | Some n when (100 <= n && n < 200) || (300 <= n && n <= 599) -> Some n
    | Some _ | None -> None
  else None

let render_issue code =
  match code with
  | "provider_timeout" -> Health.Timeout, code
  | "invalid_audio" | "empty_audio" -> Health.Invalid_audio, code
  | "server_not_running" | "server_unavailable" | "session_unavailable" | "request_failed"
  | "empty_message" | "no_tts_configured" | "invalid_configuration" | "clip_unavailable"
  | "provider_failed" -> Health.Unavailable, code
  | _ ->
    (* A workspace HTTP error alone says nothing about its provider. *)
    match http_code "provider_http_" code, http_code "http_" code with
    | Some n, _ -> Health.Http (n, Unspecified), code
    | None, Some _ -> Health.Unavailable, code
    | None, None -> Health.Unavailable, "unknown"

let masc env { program; workspace; port } ~speaker words =
  let arguments status =
    [ "voice-render"; "--status-fd"; string_of_int status;
      "--base-path"; workspace; "--agent"; speaker; "--port"; string_of_int port ] in
  match Program.feed_with_status env ~words program arguments ~seconds:masc_seconds with
  | Ok "" -> Error (Health.Invalid_audio, "empty_audio")
  | Ok audio -> Ok audio
  | Error (`Refused code) -> Error (render_issue code)
  | Error `Timeout -> Error (Health.Timeout, "command_timeout")
  | Error `Unavailable -> Error (Health.Unavailable, "command_unavailable")

let styles = [| "F1"; "M1"; "F2"; "M2" |]
let stations_own = [ "station"; "default" ]

(* One of the first eight digits of a digest would do. addons/radio reads all of
   them as one number, and a speaker keeps the voice that this gave them. *)
let style speaker =
  if List.mem speaker stations_own then Ok styles.(0)
  else
    let+ digest = Addon_records.Json.digest_of_values [ `String "supertonic-style"; `String speaker ] in
    styles.(int_of_string ("0x" ^ String.sub digest 0 8) mod Array.length styles)

let preset env { python; script; model } ~seconds ~threads ~style ~language words =
  let language = String.lowercase_ascii (String.sub language 0 (min 2 (String.length language))) in
  let threads = match threads with Some count -> [ "--threads"; string_of_int count ] | None -> [] in
  let* said =
    Program.feed env ~words python ~seconds
      ([ script; "--model"; model; "--style"; style; "--lang"; language ] @ threads) in
  something said

(* -- The voice of macOS. -- *)

let voice_and_locale line =
  let line = match String.index_opt line '#' with Some at -> String.sub line 0 at | None -> line in
  let line = String.trim line in
  match String.rindex_opt line ' ' with
  | None -> None
  | Some at ->
    let locale = String.sub line (at + 1) (String.length line - at - 1) in
    Some (String.trim (String.sub line 0 at), String.lowercase_ascii locale)

let language_of locale = match String.index_opt locale '_' with
  | Some at -> String.sub locale 0 at
  | None -> locale

let system_voice listed ~language =
  let wanted = String.map (function '-' -> '_' | other -> other) (String.lowercase_ascii language) in
  let voices = List.filter_map voice_and_locale (String.split_on_char '\n' listed) in
  let first suits = Option.map fst (List.find_opt (fun (_, locale) -> suits locale) voices) in
  match first (String.equal wanted) with
  | Some name -> Some name
  | None -> first (fun locale -> String.equal (language_of locale) (language_of wanted))

let system env ~say ~language words =
  let* listed = Program.run env say [ "-v"; "?" ] ~seconds:list_seconds in
  match system_voice listed ~language with
  | None -> Error ("macOS has no voice for " ^ language)
  | Some name ->
    Radio_voices_master.in_a_folder (fun folder ->
      let path = Filename.concat folder "out.aiff" in
      let* (_ : string) =
        Program.feed env ~words say ~seconds:say_seconds [ "-v"; name; "-o"; path; "-f"; "-" ] in
      match In_channel.with_open_bin path In_channel.input_all with
      | said -> something said
      | exception Sys_error reason -> Error reason)
