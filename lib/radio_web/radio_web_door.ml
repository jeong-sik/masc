module Laws = Radio_web_laws

type t = { page : string; hosts : string list; local : bool }

open Result.Syntax

let names_of_this_computer = [ "127.0.0.1"; "localhost"; "[::1]" ]
let most_port = 65535

let rec without_slashes text =
  if String.ends_with ~suffix:"/" text then without_slashes (String.sub text 0 (String.length text - 1)) else text

let normal origin = without_slashes (String.lowercase_ascii (String.trim origin))

let ports = [ "http://", "80"; "https://", "443" ]

(* The colons of an address in brackets belong to the address. *)
let name_and_port authority =
  match String.rindex_opt authority ':' with
  | Some colon when not (String.contains_from authority colon ']') ->
    String.sub authority 0 colon, Some (String.sub authority (colon + 1) (String.length authority - colon - 1))
  | Some _ | None -> authority, None

let is_port text =
  text <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) text
  && (match int_of_string_opt text with Some port -> 1 <= port && port <= most_port | None -> false)

let is_name text =
  let part = function 'a' .. 'z' | '0' .. '9' | '.' | '-' | ':' | '[' | ']' -> true | _ -> false in
  text <> "" && String.for_all part text

let create ~origin ~local =
  let page = normal origin in
  let after (scheme, port) = Option.map (fun authority -> authority, port) (Radio_station.Text.after scheme page) in
  let* authority, usual =
    Option.to_result ~none:"the page's address starts with http:// or https://" (List.find_map after ports) in
  let name, port = name_and_port authority in
  if not (is_name name && Option.fold port ~none:true ~some:is_port) then
    Error "the page's address is a name and perhaps a port, with nothing after them"
  else
    let numbered name = Option.fold port ~none:name ~some:(fun port -> name ^ ":" ^ port) in
    let usual = if Option.is_none port then [ name ^ ":" ^ usual ] else [] in
    let here = if local then List.map numbered names_of_this_computer else [] in
    Ok { page; hosts = (authority :: usual) @ here; local }

let values name headers =
  List.map (fun value -> String.lowercase_ascii (String.trim value)) (Http_field.values name headers)

let refuses t headers =
  Laws.at_the_door String.equal t.hosts (values "host" headers) (Http_field.values "content-encoding" headers <> [])

let json = "application/json"

(* What follows the type, such as the character set, does not matter. *)
let sends_json headers =
  let kind value = match String.split_on_char ';' value with kind :: _ -> String.trim kind | [] -> "" in
  match values "content-type" headers with
  | [] -> false
  | value :: _ -> String.equal (kind value) json

let refuses_to_change t headers =
  Laws.to_change String.equal t.page (List.map normal (Http_field.values "origin" headers)) (sends_json headers)

let most_name = 64

let client t ~behind_cloudflare ~peer headers =
  match Http_field.value "cf-connecting-ip" headers with
  | None -> peer
  | Some value ->
    let named = String.trim value in
    if Laws.trusts_address t.local behind_cloudflare most_name (String.length named) then named else peer
