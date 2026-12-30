open Json_decode_fields
open Masc_tui_core

type into =
  | New_account of string
  | Account of { account : string; scope_id : string option }

type start = { into : into; rows : int; columns : int }

type told =
  | Begun of { login : string }
  | Wrote of { is_screen : bool; text : string }
  | Page of { address : External_url.t option; code : string option }
  | Input_taken
  | Signed_in of { login : string }
  | Not_signed_in of string

type state = Still_runs | Somebody_got_in | Nobody_got_in | Nobody_knows
type request = Write of { sequence : int; input : Wire_setup_login.setup_login_input } | Stop

open Result.Syntax
let base_path = "/api/v1/setup/host-accounts/login"
let start_path = base_path

let start_body { into; rows; columns } =
  let into =
    match into with
    | New_account service -> [ ("service", `String service) ]
    | Account { account; scope_id } ->
        ("integration_id", `String account)
        :: List.map
             (fun id -> ("expected_scope_id", `String id))
             (Option.to_list scope_id)
  in
  let size =
    match Wire_setup_login.clamp_setup_login_terminal_size ~rows ~columns with
    | None -> []
    | Some (rows, columns) ->
        [ ("terminal_size", `Assoc [ ("rows", `Int rows); ("columns", `Int columns) ]) ]
  in
  `Assoc (into @ size)

let decode ~event json =
  let login wrap =
    let* login = required_nonempty_string_field json "login_id" in
    Ok (wrap login)
  in
  let wrote ~is_screen =
    let* text = required_string_field json "text" in
    Ok (Wrote { is_screen; text })
  in
  match event with
  | "started" -> login (fun login -> Begun { login })
  | "output" -> wrote ~is_screen:false
  | "screen" -> wrote ~is_screen:true
  | "auth_url" ->
      let* address = required_nonempty_string_field json "url" in
      Ok (Page { address = External_url.of_string address; code = None })
  | "device_code" ->
      let* code = required_nonempty_string_field json "code" in
      let* address = optional_string_field json "verification_uri" in
      Ok (Page { address = Option.bind address External_url.of_string; code = Some code })
  | "input_ready" ->
      (match json with
       | `Assoc [] -> Ok Input_taken
       | _ -> Error "Unexpected login input delivery event")
  | "complete" -> login (fun login -> Signed_in { login })
  | "error" ->
      let* why = required_string_field json "message" in
      Ok (Not_signed_in why)
  | other -> Error (Printf.sprintf "event: unknown value %S" other)

let state_path ~login = base_path ^ "/" ^ Wire_common.percent_encode login

let decode_state ~login json =
  let* id = required_nonempty_string_field json "login_id" in
  let* () =
    if String.equal login id then Ok () else Error "Status for a different login"
  in
  let* status = required_nonempty_string_field json "status" in
  match status with
  | "running" -> Ok Still_runs
  | "complete" -> Ok Somebody_got_in
  | "failed" -> Ok Nobody_got_in
  | "cancelled" | "interrupted" -> Ok Nobody_knows
  | other -> Error (Printf.sprintf "status: unknown value %S" other)

let path ~login = function
  | Write _ -> state_path ~login ^ "/input"
  | Stop -> state_path ~login ^ "/cancel"

let body = function
  | Write { input; _ } -> Wire_setup_login.encode_setup_login_input input
  | Stop -> `Assoc []
