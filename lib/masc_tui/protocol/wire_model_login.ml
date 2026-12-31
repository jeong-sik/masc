open Masc_tui_core

type into =
  | New_account of string
  | Account of { account : string; scope_id : string option; revision : string }

type start = { into : into; rows : int; columns : int }

type told =
  | Begun of Wire_setup_login.setup_login_receipt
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
    | Account { account; scope_id; revision } ->
        ("integration_id", `String account)
        :: ("expected_revision", `String revision)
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

let integration_id { into; _ } =
  match into with New_account service -> service | Account { account; _ } -> account

let of_event (event : Wire_setup_login.event) =
  match event with
  | Started receipt -> Begun receipt
  | Completed receipt -> Signed_in { login = receipt.login_id }
  | Login_error (_, message) -> Not_signed_in message
  | Output { is_screen; text } -> Wrote { is_screen; text }
  | Hint { address; code } -> Page { address; code }
  | Input_ready _ -> Input_taken

let state_path ~login = base_path ^ "/" ^ Wire_common.percent_encode login

let decode_state ~started json =
  let* receipt = Wire_setup_login.decode_setup_login_receipt ~scope:Host json in
  if not (Wire_setup_login.same_login ~scope:Host started receipt)
  then Error "Status for a different login"
  else
    match Wire_setup_login.classify_setup_login_status receipt.status with
    | Setup_login_pending -> Ok Still_runs
    | Setup_login_complete -> Ok Somebody_got_in
    | Setup_login_failed -> Ok Nobody_got_in
    | Setup_login_cancelled -> Ok Nobody_knows
    | Setup_login_other _ -> Error "Unknown login status"

let path ~login = function
  | Write _ -> state_path ~login ^ "/input"
  | Stop -> state_path ~login ^ "/cancel"

let body = function
  | Write { input; _ } -> Wire_setup_login.encode_setup_login_input input
  | Stop -> `Assoc []
