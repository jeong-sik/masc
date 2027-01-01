module Fields = Radio_store.Fields
module Json = Addon_records.Json
module Laws = Radio_calls_laws
module Letter = Radio_calls_letter
module Line = Radio_calls_line
module Signal = Radio_store.Signal
module Text = Radio_station.Text

open Result.Syntax

let output_id name =
  let first = function 'a' .. 'z' | '0' .. '9' -> true | _ -> false in
  let rest c = first c || Char.equal c '-' || Char.equal c '_' in
  name <> "" && String.length name <= 63 && first name.[0] && String.for_all rest name

let request fields =
  let* () = Fields.only
      [ "workspace"; "port"; "installation"; "binding"; "delivery_id"; "kind"; "payload"; "retry" ] fields in
  let text key = Fields.need Fields.as_text key fields in
  let* workspace = text "workspace" in
  let* port = Fields.need Fields.as_whole "port" fields in
  let* installation = text "installation" in
  let* installation = Text.slug installation in
  let* output = text "binding" in
  let* delivery_id = text "delivery_id" in
  let* name = text "kind" in
  let* kind = Option.to_result (Signal.kind_of_string name) ~none:"unknown radio signal" in
  let* payload = Fields.need (Fields.as_object Result.ok) "payload" fields in
  let* retry = Fields.need Fields.as_choice "retry" fields in
  if Filename.is_relative workspace || String.contains workspace '\000' || port < 1 || port > 65535 ||
     not (output_id output) || delivery_id = "" ||
     not (String.for_all (fun c -> c >= '!' && c <= '~') delivery_id)
  then Error "invalid radio destination or delivery id"
  else
    let+ letter = Letter.reserved ~installation ~output ~delivery_id kind payload in
    { Line.workspace; port; installation }, retry, letter

let decode input =
  let* json = Json.of_string input in
  let* () = Result.map_error Json.describe (Json.writable json) in
  Fields.as_object request "reserved call" json

let answer clock input =
  match decode input with
  | Error _ -> {|{"outcome":"refused"}|}
  | Ok (line, retry, letter) ->
    match Line.send_reserved clock line ~retry letter with
    | Laws.O_arrived ->
      (* The local event name is a fixed prefix and hexadecimal digest.
         Never pass through a value received from HTTP. *)
      Printf.sprintf {|{"outcome":"arrived","event_id":"%s"}|} letter.event
    | Laws.O_taken_for_another -> {|{"outcome":"taken_for_another"}|}
    | Laws.O_refused -> {|{"outcome":"refused"}|}
    | Laws.O_unknown -> {|{"outcome":"unknown"}|}
    | Laws.O_never_left -> {|{"outcome":"never_left"}|}
