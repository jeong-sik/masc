open Wire_common
open Result.Syntax

let setup_login_base_path = "/api/v1/setup/accounts/login"
let setup_login_start_path = setup_login_base_path

let setup_login_status_path ~login_id =
  setup_login_base_path ^ "/" ^ percent_encode login_id

let setup_login_input_path ~login_id = setup_login_status_path ~login_id ^ "/input"
let setup_login_cancel_path ~login_id = setup_login_status_path ~login_id ^ "/cancel"

let hint_address ~previous ~address ~code =
  match previous, address, code with
  | _, Some page, Some _ -> Some page
  | None, _, _ -> address
  | Some _, None, _ | Some _, Some _, None -> previous

type control = Input | Cancel

(* A closed three-field receipt. In particular do not accept contradictory
   success and error information or an echo of the submitted value. *)
let decode_control ~login_id control ~status json =
  let* fields =
    Json_decode_fields.object_fields ~context:"login control"
      ~required:[ "login_id"; "action"; "accepted" ] ~optional:[] json
  in
  let action = match control with Input -> "input" | Cancel -> "cancel" in
  match List.assoc_opt "login_id" fields, List.assoc_opt "action" fields,
        List.assoc_opt "accepted" fields with
  | Some (`String id), Some (`String received), Some (`Bool true)
    when status = 202 && String.equal id login_id && not (String.equal id "")
         && String.equal (String.trim id) id && String.equal received action -> Ok ()
  | _ -> Error "Login control was not confirmed for this login and action"

type setup_login_receipt = {
  login_id : string;
  integration_id : string;
  status : string;
  account : string option;
  account_ref : string option;
  authentication : string option;
}

type setup_login_status =
  | Setup_login_complete
  | Setup_login_failed
  | Setup_login_cancelled
  | Setup_login_pending
  | Setup_login_other of string

let classify_setup_login_status status =
  match status with
  | "complete" -> Setup_login_complete
  | "failed" -> Setup_login_failed
  | "cancelled" | "interrupted" -> Setup_login_cancelled
  | "running" -> Setup_login_pending
  | other -> Setup_login_other other

let is_terminal_setup_login_status = function
  | Setup_login_complete | Setup_login_failed | Setup_login_cancelled -> true
  | Setup_login_pending | Setup_login_other _ -> false

type scope = Personal | Host

type event =
  | Started of setup_login_receipt
  | Completed of setup_login_receipt
  | Login_error of setup_login_receipt * string
  | Output of { is_screen : bool; text : string }
  | Hint of { address : Masc_tui_core.External_url.t option; code : string option }
  | Input_ready of string

let same_login ~scope previous current =
  String.equal previous.login_id current.login_id
  && String.equal previous.integration_id current.integration_id
  && match scope with
     | Personal -> true
     | Host ->
         Option.equal String.equal previous.account_ref current.account_ref
         && Option.equal String.equal previous.account current.account

let identifier body key =
  let* value = Json_decode_fields.required_nonempty_string_field body key in
  if String.equal value (String.trim value) && value <> "." && value <> ".."
  then Ok value else Error "Invalid login identifier"

let decode_setup_login_receipt ~scope body =
  let* fields =
    Json_decode_fields.object_fields ~context:"login receipt"
      ~required:["login_id"; "integration_id"; "status"; "invocation_verified"]
      ~optional:["account"; "account_ref"; "authentication"] body
  in
  let* login_id = identifier body "login_id" in
  let* integration_id = identifier body "integration_id" in
  let* status = Json_decode_fields.required_string_field body "status" in
  let* verified = Json_decode_fields.required_bool_field body "invocation_verified" in
  let* authentication =
    match status, List.assoc_opt "authentication" fields with
    | "complete", Some (`String (("authenticated" | "login_completed") as value)) ->
        Ok (Some value)
    | ("running" | "cancelled" | "failed" | "interrupted"), None -> Ok None
    | _ -> Error "Unconfirmed login status"
  in
  let* account, account_ref =
    let reference = List.assoc_opt "account_ref" fields in
    match scope, status, List.assoc_opt "account" fields, reference with
    | Personal, "complete", Some (`String "linked"), None -> Ok (Some "linked", None)
    | Personal, ("running" | "failed" | "interrupted" | "cancelled"), None, None -> Ok (None, None)
    | Host, _, Some (`String "keyring_host"), None -> Ok (Some "keyring_host", None)
    | Host, _, None, Some (`String _) ->
        let* reference = identifier body "account_ref" in
        Ok (None, Some reference)
    | (Host | Personal), _, _, _ -> Error "Login account does not match its scope"
  in
  if verified then Error "A login receipt cannot verify model invocation"
  else Ok { login_id; integration_id; status; account; account_ref; authentication }

let login_address body key =
  let* raw = Json_decode_fields.required_nonempty_string_field body key in
  match Masc_tui_core.External_url.of_string raw with
  | Some url when String.starts_with ~prefix:"https://" raw && String.length raw > String.length "https://" ->
      Ok url
  | None | Some _ -> Error "Invalid login address"

let decode_event ~scope ~integration_id ~started ~event body =
  let no_match = "Login event is not for the active login" in
  let checked body =
    let* receipt = decode_setup_login_receipt ~scope body in
    if String.equal receipt.integration_id integration_id
       && Option.fold ~none:true ~some:(fun prior -> same_login ~scope prior receipt) started
    then Ok receipt else Error no_match
  in
  let current () = Option.to_result ~none:no_match started in
  let addressed () =
    let* prior = current () in
    require_string_value body "login_id" prior.login_id
  in
  match event with
  | "started" ->
      let* receipt = checked body in
      if Option.is_none started && String.equal receipt.status "running"
      then Ok (Started receipt) else Error no_match
  | "complete" ->
      let* _ = current () in
      let* receipt = checked body in
      if String.equal receipt.status "complete" then Ok (Completed receipt) else Error no_match
  | "error" ->
      let* message = required_nonblank_string body "message" in
      let* fields = Json_decode_fields.object_fields ~context:"login error"
        ~required:["login_id"; "integration_id"; "status"; "invocation_verified"; "message"]
        ~optional:["account"; "account_ref"] body in
      let* receipt = checked (`Assoc (List.remove_assoc "message" fields)) in
      (match receipt.status with
       | "failed" | "cancelled" | "interrupted" -> Ok (Login_error (receipt, message))
       | _ -> Error no_match)
  | "output" | "screen" ->
      let* _ = current () in
      let* () = if has_field body "login_id" then addressed () else Ok () in
      let* text = Json_decode_fields.required_string_field body "text" in
      let is_screen = String.equal event "screen" in
      let* () =
        if is_screen then Ok ()
        else
          let* stream = Json_decode_fields.required_string_field body "stream" in
          match stream with "stdout" | "stderr" -> Ok () | _ -> Error "Unknown output stream"
      in
      Ok (Output { is_screen; text })
  | "auth_url" ->
      let* () = addressed () in
      let* address = login_address body "url" in
      Ok (Hint { address = Some address; code = None })
  | "device_code" ->
      let* () = addressed () in
      let* code = required_nonblank_string body "code" in
      let* address =
        if has_field body "verification_uri" then Result.map Option.some (login_address body "verification_uri")
        else Ok None
      in
      Ok (Hint { address; code = Some code })
  | "input_ready" ->
      let* prior = current () in
      (match body with
       | `Assoc [] -> Ok (Input_ready prior.login_id)
       | _ -> Error "Unexpected input delivery event")
  | _ -> Error "Unknown login event"

let clamp_setup_login_terminal_size ~rows ~columns =
  let max_dimension = 65535 in
  let max_cells = 65536 in
  if rows <= 0 || columns <= 0 then None
  else
    let r = Int.min max_dimension rows in
    let c = Int.min max_dimension columns in
    if r <= max_cells / c then Some (r, c)
    else
      let scale =
        Float.sqrt
          (Float.of_int max_cells /. (Float.of_int r *. Float.of_int c))
      in
      let c' =
        Int.max 1
          (Int.min max_dimension (int_of_float (Float.floor (Float.of_int c *. scale))))
      in
      let r_scaled =
        Int.max 1
          (Int.min max_dimension (int_of_float (Float.floor (Float.of_int r *. scale))))
      in
      let r' = Int.max 1 (Int.min r_scaled (max_cells / c')) in
      Some (r', c')

let encode_setup_account_login_start ~integration_id ?terminal_size () =
  let size_fields =
    match
      Option.bind terminal_size (fun (rows, columns) ->
          clamp_setup_login_terminal_size ~rows ~columns)
    with
    | Some (rows, columns) ->
        [ ("terminal_size", `Assoc [ ("rows", `Int rows); ("columns", `Int columns) ]) ]
    | None -> []
  in
  `Assoc (("integration_id", `String integration_id) :: size_fields)

type setup_login_key =
  | Login_key_enter
  | Login_key_up
  | Login_key_down
  | Login_key_tab
  | Login_key_eof

type setup_login_input =
  | Setup_login_text of string
  | Setup_login_key of setup_login_key

let setup_login_key_to_string = function
  | Login_key_enter -> "enter"
  | Login_key_up -> "up"
  | Login_key_down -> "down"
  | Login_key_tab -> "tab"
  | Login_key_eof -> "eof"

let encode_setup_login_input = function
  | Setup_login_text text ->
      `Assoc [ ("kind", `String "text"); ("text", `String text) ]
  | Setup_login_key key ->
      `Assoc
        [
          ("kind", `String "key");
          ("key", `String (setup_login_key_to_string key));
        ]
