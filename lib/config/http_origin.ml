type scheme =
  | Http
  | Https

let scheme_to_string = function
  | Http -> "http"
  | Https -> "https"
;;

let scheme_of_string raw =
  if not (String.equal raw (String.trim raw))
  then None
  else
    match String.lowercase_ascii raw with
    | "http" -> Some Http
    | "https" -> Some Https
    | _ -> None
;;

type host_port =
  { host : string
  ; port : int option
  }

let ascii_is_digit c = c >= '0' && c <= '9'

let ascii_is_hex_digit c =
  ascii_is_digit c
  || (c >= 'a' && c <= 'f')
  || (c >= 'A' && c <= 'F')
;;

let reg_name_char_is_allowed c =
  ascii_is_digit c
  || (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || String.contains "-._~!$&'()*+,;=" c
;;

let reg_name_is_valid host =
  let length = String.length host in
  let rec consume index =
    if index = length
    then true
    else if Char.equal host.[index] '%'
    then
      index + 2 < length
      && ascii_is_hex_digit host.[index + 1]
      && ascii_is_hex_digit host.[index + 2]
      && consume (index + 3)
    else reg_name_char_is_allowed host.[index] && consume (index + 1)
  in
  length > 0 && consume 0
;;

let parse_port_suffix suffix =
  if String.equal suffix ""
  then Ok None
  else if not (Char.equal suffix.[0] ':')
  then Error ()
  else
    let raw_port = String.sub suffix 1 (String.length suffix - 1) in
    if String.equal raw_port "" || not (String.for_all ascii_is_digit raw_port)
    then Error ()
    else
      match int_of_string_opt raw_port with
      | Some port when port <= 65_535 -> Ok (Some port)
      | Some _ | None -> Error ()
;;

let canonical_reg_name host =
  match Ipaddr.V4.of_string host with
  | Ok address -> Ipaddr.V4.to_string address
  | Error _ -> String.lowercase_ascii host
;;

let parse_host_port raw =
  let value = String.trim raw in
  if String.equal value ""
  then None
  else if Char.equal value.[0] '['
  then
    match String.index_opt value ']' with
    | None | Some 1 -> None
    | Some closing_bracket ->
      let raw_host = String.sub value 1 (closing_bracket - 1) in
      let suffix_start = closing_bracket + 1 in
      let suffix =
        String.sub value suffix_start (String.length value - suffix_start)
      in
      (match Ipaddr.V6.of_string raw_host, parse_port_suffix suffix with
       | Ok address, Ok port ->
         Some { host = Ipaddr.V6.to_string address; port }
       | Error _, _ | _, Error () -> None)
  else
    let colon_count =
      String.fold_left
        (fun count char -> if Char.equal char ':' then count + 1 else count)
        0
        value
    in
    if colon_count > 1
    then None
    else
      let raw_host, suffix =
        match String.index_opt value ':' with
        | None -> value, ""
        | Some separator ->
          ( String.sub value 0 separator
          , String.sub value separator (String.length value - separator) )
      in
      if not (reg_name_is_valid raw_host)
      then None
      else
        match parse_port_suffix suffix with
        | Ok port -> Some { host = canonical_reg_name raw_host; port }
        | Error () -> None
;;

let parse_strict_host_port raw =
  if String.equal raw (String.trim raw) then parse_host_port raw else None
;;

type t =
  { authority : host_port
  ; scheme : scheme
  }

let parse raw =
  if String.equal raw "" || not (String.equal raw (String.trim raw))
  then Error `Malformed
  else
    match String.index_opt raw ':' with
    | None | Some 0 -> Error `Malformed
    | Some scheme_end ->
      let scheme_raw = String.sub raw 0 scheme_end in
      let authority_start = scheme_end + 3 in
      if authority_start > String.length raw
         || scheme_end + 2 >= String.length raw
         || not (Char.equal raw.[scheme_end + 1] '/')
         || not (Char.equal raw.[scheme_end + 2] '/')
      then Error `Malformed
      else
        let authority_raw =
          String.sub raw authority_start (String.length raw - authority_start)
        in
        (match scheme_of_string scheme_raw, parse_strict_host_port authority_raw with
         | Some scheme, Some authority ->
           Ok ({ authority; scheme } : t)
         | Some _, None | None, _ -> Error `Malformed)
;;

let parse_csv raw =
  let rec loop parsed = function
    | [] -> Ok (List.rev parsed)
    | entry :: rest ->
      (match parse entry with
       | Ok origin -> loop (origin :: parsed) rest
       | Error `Malformed -> Error (`Malformed entry))
  in
  loop [] (raw |> String.split_on_char ',' |> List.filter_map String_util.trim_nonempty)
;;
