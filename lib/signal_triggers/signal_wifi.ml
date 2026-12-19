let current_network = "Current Wi-Fi Network:"
let ssid_field = "SSID"
let colon = ':'
let field_separator = String.make 1 colon
let redacted = "<redacted>"
let not_associated = "You are not associated"
let nmcli_active = "yes:"
let escape = '\\'

let non_empty text = if String.length text = 0 then None else Some text

let drop_prefix prefix text =
  if String.starts_with ~prefix text then Some (String.sub text (String.length prefix) (String.length text - String.length prefix))
  else None

(* The regex [\s*(.+?)\s*$] after the colon: some character must
   follow it, and the group stripped is the text stripped. *)
let value rest = if String.length rest = 0 then None else Some (Signal_text.strip rest)

let current_network_line line = Option.bind (drop_prefix current_network (Signal_text.lstrip line)) value

let ssid_line line =
  Option.bind (drop_prefix ssid_field (Signal_text.lstrip line)) (fun rest ->
      Option.bind (drop_prefix field_separator (Signal_text.lstrip rest)) value)

type macos_line = Decides of string option | Names of string | Neither

let read_macos_line line =
  match current_network_line line with
  | Some ssid ->
    Decides
      (if String.length ssid = 0 || String.equal ssid redacted || String.starts_with ~prefix:not_associated ssid then None
       else Some ssid)
  | None -> (
    match ssid_line line with
    | Some ssid when String.length ssid > 0 && not (String.equal ssid redacted) -> Names ssid
    | Some _ | None -> Neither)

let of_macos raw =
  let rec go = function
    | [] -> None
    | line :: rest -> (
      match read_macos_line line with Decides ssid -> ssid | Names ssid -> Some ssid | Neither -> go rest) in
  go (Signal_text.splitlines (Signal_text.decode_replace raw))

type airport = Named of string | Not_associated | Unnamed

let of_networksetup raw =
  if Signal_text.occurs ~sub:not_associated (Signal_text.decode_replace raw) then Not_associated
  else match of_macos raw with Some ssid -> Named ssid | None -> Unnamed

(* nmcli -t escapes the backslash and the colon with a backslash. *)
let escaped_length = 2

let unescape text =
  let buffer = Buffer.create (String.length text) in
  let length = String.length text in
  let rec go index =
    if index < length then
      if Char.equal text.[index] escape && index + 1 < length
         && (Char.equal text.[index + 1] escape || Char.equal text.[index + 1] colon)
      then (Buffer.add_char buffer text.[index + 1]; go (index + escaped_length))
      else (Buffer.add_char buffer text.[index]; go (index + 1)) in
  go 0;
  Buffer.contents buffer

let of_nmcli raw =
  List.find_map
    (fun line -> Option.map (fun rest -> non_empty (Signal_text.strip (unescape rest))) (drop_prefix nmcli_active (Signal_text.strip line)))
    (Signal_text.splitlines (Signal_text.decode_replace raw))
  |> Option.join

let of_iwgetid raw = non_empty (Signal_text.strip (Signal_text.decode_replace raw))
