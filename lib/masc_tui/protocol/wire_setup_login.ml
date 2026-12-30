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
  match String.lowercase_ascii (String.trim status) with
  | "complete" | "completed" -> Setup_login_complete
  | "failed" -> Setup_login_failed
  | "cancelled" | "canceled" | "interrupted" -> Setup_login_cancelled
  | "pending" | "running" | "started" | "awaiting_input" -> Setup_login_pending
  | other -> Setup_login_other other

let is_terminal_setup_login_status = function
  | Setup_login_complete | Setup_login_failed | Setup_login_cancelled -> true
  | Setup_login_pending | Setup_login_other _ -> false

let decode_setup_login_receipt json =
  let* _, body = unwrap_v2_or_raw json in
  let* login_id = required_nonblank_string body "login_id" in
  let* integration_id = required_nonblank_string body "integration_id" in
  let* account = optional_nonblank_string body "account" in
  let* account_ref = optional_nonblank_string body "account_ref" in
  let* authentication = optional_nonblank_string body "authentication" in
  let* status =
    match optional_nonblank_string body "status" with
    | Ok (Some s) -> Ok s
    | Ok None -> (
        match optional_nonblank_string body "error" with
        | Ok (Some _) -> Ok "failed"
        | Ok None | Error _ ->
            if Option.is_some authentication then Ok "complete" else Ok "running")
    | Error _ as err -> err
  in
  Ok { login_id; integration_id; status; account; account_ref; authentication }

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

let strip_ansi_csi s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec loop i =
    if i >= len then Buffer.contents buf
    else if s.[i] = '\027' && i + 1 < len && s.[i + 1] = '[' then
      let rec skip j =
        if j >= len then len
        else
          let c = s.[j] in
          if c >= '@' && c <= '~' then j + 1 else skip (j + 1)
      in
      loop (skip (i + 2))
    else (
      Buffer.add_char buf s.[i];
      loop (i + 1))
  in
  loop 0

let extract_https_url raw =
  let clean = strip_ansi_csi raw in
  let len = String.length clean in
  let prefix = "https://" in
  let plen = String.length prefix in
  let rec find_start i =
    if i + plen > len then None
    else if String.equal (String.sub clean i plen) prefix then Some i
    else find_start (i + 1)
  in
  let is_url_stop = function
    | ' ' | '\t' | '\n' | '\r' | '"' | '\'' | '<' | '>' | '\027' -> true
    | c when Char.code c < 32 || Char.code c = 127 -> true
    | _ -> false
  in
  let is_trailing_punct = function
    | '.' | ',' | ';' | ')' | ']' | '}' | ':' -> true
    | _ -> false
  in
  match find_start 0 with
  | None -> None
  | Some start ->
      let rec find_end j =
        if j >= len || is_url_stop clean.[j] then j else find_end (j + 1)
      in
      let rec trim_end j =
        if j > start + plen && is_trailing_punct clean.[j - 1] then
          trim_end (j - 1)
        else j
      in
      let stop = trim_end (find_end (start + plen)) in
      if stop > start + plen then Some (String.sub clean start (stop - start))
      else None

let contains_ascii_ci ~needle haystack =
  let h = String.lowercase_ascii haystack in
  let n = String.lowercase_ascii needle in
  let hlen = String.length h in
  let nlen = String.length n in
  if nlen = 0 then true
  else
    let rec loop i =
      if i + nlen > hlen then false
      else if String.equal (String.sub h i nlen) n then true
      else loop (i + 1)
    in
    loop 0

let has_device_code_context s =
  List.exists
    (fun cue -> contains_ascii_ci ~needle:cue s)
    [ "one-time"; "device"; "verify"; "verification"; "enter"; "code"; "oauth" ]

let extract_device_code raw =
  let clean = strip_ansi_csi raw in
  if not (has_device_code_context clean) then None
  else
    let len = String.length clean in
    let is_upper_alpha = function 'A' .. 'Z' -> true | _ -> false in
    let is_upper_alnum = function 'A' .. 'Z' | '0' .. '9' -> true | _ -> false in
    let is_boundary i =
      i < 0 || i >= len
      ||
      match clean.[i] with
      | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '/' | ':' -> false
      | _ -> true
    in
    let has_letter s =
      let slen = String.length s in
      let rec check k =
        if k >= slen then false
        else if is_upper_alpha s.[k] then true
        else check (k + 1)
      in
      check 0
    in
    let rec scan i =
      if i >= len then None
      else if is_upper_alnum clean.[i] && is_boundary (i - 1) then
        let rec take_alnum j =
          if j < len && is_upper_alnum clean.[j] then take_alnum (j + 1) else j
        in
        let j1 = take_alnum i in
        let n1 = j1 - i in
        if n1 >= 4 && n1 <= 6 && j1 < len && clean.[j1] = '-' then
          let j2 = take_alnum (j1 + 1) in
          let n2 = j2 - (j1 + 1) in
          if n2 >= 4 && n2 <= 6 && is_boundary j2 then
            let candidate = String.sub clean i (j2 - i) in
            if has_letter candidate then Some candidate else scan (j2 + 1)
          else scan (j1 + 1)
        else scan (j1 + 1)
      else scan (i + 1)
    in
    scan 0
