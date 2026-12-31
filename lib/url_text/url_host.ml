type t = string

let equal = String.equal
let to_string host = host

let bytes_are_ascii_name host =
  String.for_all
    (function
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | ':' | '-' -> true
      | _ -> false)
    host
;;

let strip_trailing_dot host =
  let n = String.length host in
  if n > 1 && host.[n - 1] = '.' then String.sub host 0 (n - 1) else host
;;

let no_host = "URL has no host"

let of_uri ~text uri =
  match Uri.userinfo uri, Uri.host uri with
  | Some (_ : string), (Some (_ : string) | None) -> Error "URL userinfo is not fetchable"
  | None, None -> Error no_host
  | None, Some host ->
    let path = Uri.path uri in
    let lowered = strip_trailing_dot (String.lowercase_ascii host) in
    if not (String.equal path "" || String.starts_with ~prefix:"/" path)
    then Error "URL authority was not fully parsed"
    else if String.equal lowered "" || String.equal lowered "."
    then Error no_host
    else if not (bytes_are_ascii_name lowered)
    then Error "host contains bytes outside [A-Za-z0-9.:-]"
    else if Option.is_none (Url_text.read_as_written text)
    then Error ("the server is not read as it is written: " ^ Url_text.readable_server)
    else Ok lowered
;;

let of_http text =
  match Url_text.read text with
  | None -> Error "URL cannot be read"
  | Some uri ->
    (match Uri.scheme uri with
     | Some ("http" | "https") -> of_uri ~text uri
     | Some (_ : string) | None -> Error "only http and https URLs are opened")
;;

let of_name name =
  match of_http ("https://" ^ name) with
  | Ok host when String.equal host (String.lowercase_ascii name) -> Ok host
  | Ok (_ : t) | Error (_ : string) ->
    Error (Printf.sprintf "%S is not a host name on its own, such as docs.example.com" name)
;;
