module Address = Signal_bridge_address
module Config = Signal_bridge_config
module Doors = Signal_bridge_doors
module Lines = Signal_bridge_lines
module Readings = Signal_bridge_readings
module Run = Signal_bridge_run
module Send = Signal_bridge_send
module Source = Signal_bridge_source
module Trouble = Signal_bridge_trouble
module Web = Signal_bridge_web

let ( let* ) = Result.bind

let usage = "usage: masc-addon-worker signal-hub (--config FILE | --routes JSON) [--dry-run]"

type given = File of string | Standard_input | Written of string

let read env = function
  | Written text -> Ok text
  | File path -> Trouble.attempt (fun () -> In_channel.with_open_bin path In_channel.input_all)
  | Standard_input ->
    Trouble.attempt (fun () -> Eio.Buf_read.(take_all (of_flow ~max_size:max_int (Eio.Stdenv.stdin env))))

let routes env given =
  let* text = read env given in
  let* routes = Config.of_text ~env:Sys.getenv_opt text in
  match given with
  | Standard_input when List.exists Config.reads_input routes ->
    Error "a route on the standard input needs its configuration from a file or from --routes"
  | Standard_input | File _ | Written _ -> Ok routes

let exit_status ~on_error = function
  | Ok () -> 0
  | Error why -> prerr_endline why; on_error

let start env ~dry_run given = match routes env given with
  | Error why -> prerr_endline why; 2
  | Ok routes when dry_run ->
    print_endline (Yojson.Safe.to_string (`Assoc [
        "valid", `Bool true; "route_count", `Int (List.length routes);
        "routes", `List (List.map (fun (route : Config.route) -> `String route.id) routes) ]));
    0
  | Ok routes -> exit_status ~on_error:1 (Run.run env routes)

let hub env arguments =
  let dry_run, others = List.partition (String.equal "--dry-run") arguments in
  let start = start env ~dry_run:(not (List.is_empty dry_run)) in
  match others with
  | [ "--config"; "-" ] -> start Standard_input
  | [ "--config"; path ] -> start (File path)
  | [ "--routes"; text ] -> start (Written text)
  | _ -> prerr_endline usage; 2

let token_env = "MASC_SIGNAL_HTTP_TOKEN"
let send env arguments = exit_status ~on_error:1 (Send.run env ~token:(Sys.getenv_opt token_env) arguments)
