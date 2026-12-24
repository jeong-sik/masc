open Json_decode_fields

type into =
  | New_account of string
  | Account of { account : string; scope_id : string option }

type start = { into : into; rows : int; columns : int }

type told =
  | Begun of { login : string }
  | Wrote of { is_screen : bool; text : string }
  | Page of { address : string option; code : string option }
  | Input_taken
  | Signed_in of { login : string }
  | Not_signed_in of string

type state = Still_runs | Somebody_got_in | Nobody_got_in | Nobody_knows
type request = Write of Wire_runtime.setup_login_input | Stop

let ( let* ) = Result.bind
let owner = Wire_runtime.Setup_login_operator
let start_path = Wire_runtime.setup_login_start_path owner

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
    match Wire_runtime.clamp_setup_login_terminal_size ~rows ~columns with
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
      Ok (Page { address = Some address; code = None })
  | "device_code" ->
      let* code = required_nonempty_string_field json "code" in
      let* address = optional_string_field json "verification_uri" in
      Ok (Page { address; code = Some code })
  | "input_ready" -> Ok Input_taken
  | "complete" -> login (fun login -> Signed_in { login })
  | "error" ->
      let* why = required_string_field json "message" in
      Ok (Not_signed_in why)
  | other -> Error (Printf.sprintf "event: unknown value %S" other)

let state_path ~login = Wire_runtime.setup_login_status_path owner ~login_id:login

let decode_state json =
  let* status = required_nonempty_string_field json "status" in
  match status with
  | "running" -> Ok Still_runs
  | "complete" -> Ok Somebody_got_in
  | "failed" | "cancelled" -> Ok Nobody_got_in
  | "interrupted" -> Ok Nobody_knows
  | other -> Error (Printf.sprintf "status: unknown value %S" other)

let path ~login = function
  | Write _ -> Wire_runtime.setup_login_input_path owner ~login_id:login
  | Stop -> Wire_runtime.setup_login_cancel_path owner ~login_id:login

let body = function
  | Write input -> Wire_runtime.encode_setup_login_input input
  | Stop -> `Assoc []
