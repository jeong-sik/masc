module Options = Radio_install_options
module Table = Radio_station.Table
module Sha = Digestif.SHA256

open Result.Syntax

let protocol = `Assoc [ "radio_controller", `Int 2 ]
let service = "radio-service.toml"
let settings = "station-link.toml"

let load directory name =
  let path = Filename.concat directory name in
  let* contents = Radio_install_publish.installed_text path in
  let* text = Option.to_result ~none:("Missing " ^ name) contents in
  let* root = Otoml_strings.parse text in
  Table.table name root

let timing directory =
  let* table = load directory settings in
  let* () = Table.only [ "handshake_seconds"; "connect_retry_seconds" ] table in
  let seconds key =
    match Option.bind (Table.find table key) Table.number_of with
    | Some value when Float.is_finite value && value > 0. -> Ok value
    | Some _ | None -> Table.error "%s needs a positive duration for %s" settings key in
  let* timeout = seconds "handshake_seconds" in
  let+ retry = seconds "connect_retry_seconds" in
  timeout, retry

let service_command worker =
  let argv = worker @ [ "--published-service" ] in
  let text = "command = [" ^ String.concat ", " (List.map Otoml_strings.quote argv) ^ "]\n" in
  let* parsed = Otoml_strings.parse text in
  let* doc = Table.table service parsed in
  let* checked = Table.texts Result.ok doc "command" in
  if List.equal String.equal checked argv then Ok (service, text)
  else Error "The service command changed when written as TOML"

let launch ~directory ~socket ~worker =
  match socket with
  | None -> Ok (worker, None)
  | Some path ->
    let* _ = timing directory in
    let+ document = service_command worker in
    [ "./" ^ Options.companion; "radio-controller"; "--state-dir"; "{state_dir}";
      "--max-reply-bytes"; "{max_reply_bytes}"; "--station-socket"; path ],
    Some document

(* Bind the greeting to the published launcher and the arguments passed
   to execv. Framework launchers can replace argv[0]. NUL cannot occur in
   a Unix argument. The controller never starts the station itself. *)
let greeting ~directory ~state ~limit ~socket_path =
  let* doc = load directory service in
  let* () = Table.only [ "command" ] doc in
  let* command = Table.texts Result.ok doc "command" in
  let* socket = Options.installed_socket command in
  let good word = word <> "" && not (String.contains word '\000') in
  if not (List.for_all good command && Option.equal String.equal socket (Some socket_path)) then
    Error "The separate service and the radio controller need one matching socket"
  else
    let expand = function
      | "{state_dir}" -> state
      | "{max_reply_bytes}" -> limit
      | arg -> arg in
    let values = directory :: state :: limit :: socket_path :: List.map expand command in
    let digest = Sha.to_hex (Sha.digest_string (String.concat "\000" values)) in
    Ok ("radio/2 " ^ digest ^ "\n")

let run env = function
  | [ "--protocol" ] -> print_endline (Yojson.Safe.to_string protocol); Ok ()
  | [ "--state-dir"; state; "--max-reply-bytes"; limit; "--station-socket"; socket_path ]
    when not (Filename.is_relative state) && not (Filename.is_relative socket_path)
         && Option.fold ~none:false ~some:(fun n -> n > 0 && string_of_int n = limit) (int_of_string_opt limit) ->
    let directory = Unix.realpath (Sys.getcwd ()) in
    let* timeout, retry = timing directory in
    let* greeting = greeting ~directory ~state ~limit ~socket_path in
    Radio_controller.run env ~socket_path ~greeting ~timeout ~retry
  | _ -> Error "Use the radio-controller command from the station's published lane.toml"

let main env args =
  let refuse message = prerr_endline message; 2 in
  match run env args with
  | Ok () -> 0
  | Error message -> refuse message
  | exception Unix.Unix_error (error, operation, path) ->
    refuse (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error))
  | exception Sys_error message -> refuse message
