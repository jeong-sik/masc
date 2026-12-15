type t =
  { name : string
  ; url : string
  }

let name server = server.name
let url server = server.url
let masc_server_name = "masc"
let tool_name_separator = "__"

let name_character = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
  | _ -> false
;;

let contains_tool_name_separator name =
  let width = String.length tool_name_separator in
  let rec from index =
    index + width <= String.length name
    && (String.equal (String.sub name index width) tool_name_separator
        || from (index + 1))
  in
  from 0
;;

let check_name name =
  if String.equal name ""
  then Error "server name is empty"
  else if not (String.for_all name_character name)
  then
    Error
      (Printf.sprintf "server name %S may hold only letters, digits, '_' and '-'" name)
  else if contains_tool_name_separator name
  then Error (Printf.sprintf "server name %S may not hold %S" name tool_name_separator)
  else if String.starts_with name ~prefix:"_" || String.ends_with name ~suffix:"_"
  then Error (Printf.sprintf "server name %S may not start or end with '_'" name)
  else if String.equal name masc_server_name
  then Error (Printf.sprintf "server name %S is taken by masc's own server" name)
  else Ok ()
;;

let check_url url =
  let uri = Uri.of_string url in
  match Uri.scheme uri, Uri.host uri, Uri.userinfo uri with
  | Some ("http" | "https"), Some host, None when not (String.equal host "") -> Ok ()
  | Some ("http" | "https"), Some _, Some _ ->
    Error "server URL may not carry user info"
  | _ -> Error (Printf.sprintf "server URL %S is not an absolute http or https URL" url)
;;

let declare ~name ~url =
  let open Result.Syntax in
  let* () = check_name name in
  let* () = check_url url in
  Ok { name; url }
;;
