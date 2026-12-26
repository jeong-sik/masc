(* uri 4.4.0 first tries a host as an IPv4 address and gives each run of
   digits to [int_of_string]. That [Failure] is the one exception it lets
   out. *)
let read text =
  match Uri.of_string text with
  | uri -> Some uri
  | exception Failure _ -> None
;;

(* The host and the port as the text holds them: what stands between "//" and
   the next "/", "?" or "#", without a user name. *)
let written_server ~scheme text =
  let length = String.length text in
  let start = String.length scheme + String.length "://" in
  let rec stop index =
    if index >= length then index
    else match text.[index] with '/' | '?' | '#' -> index | _ -> stop (index + 1)
  in
  let authority = String.sub text start (stop start - start) in
  match String.rindex_opt authority '@' with
  | None -> authority
  | Some at -> String.sub authority (at + 1) (String.length authority - at - 1)
;;

let max_port = 65535

let read_as_written text =
  match read text with
  | None -> None
  | Some uri ->
    (match Uri.scheme uri, Uri.host uri with
     | Some scheme, Some host when not (String.equal host "") ->
       let name = String.lowercase_ascii host in
       let name = if String.contains name ':' then "[" ^ name ^ "]" else name in
       let written = String.lowercase_ascii (written_server ~scheme text) in
       let same_server =
         match Uri.port uri with
         | None -> String.equal written name || String.equal written (name ^ ":")
         | Some port ->
           (* [Uri] reads the digits after the colon and gives what follows
              them to the path. *)
           let digits = String.length name + 1 in
           port >= 1
           && port <= max_port
           && String.starts_with ~prefix:(name ^ ":") written
           && String.for_all
                Char.Ascii.is_digit
                (String.sub written digits (String.length written - digits))
       in
       if same_server then Some uri else None
     | (Some _ | None), (Some _ | None) -> None)
;;

(* A text such as "//host/path" leaves the scheme to [base]. *)
let resolve ~base text =
  let whole =
    match Uri.scheme base with
    | Some scheme when String.starts_with ~prefix:"//" text -> scheme ^ ":" ^ text
    | Some _ | None -> text
  in
  let target =
    match read whole with
    | Some target when Option.is_none (Uri.host target) -> Some target
    | Some _ | None -> read_as_written whole
  in
  Option.map (Uri.resolve "" base) target
;;

let readable_server =
  "a host name is made of ASCII letters, digits, dots and hyphens, it cannot start with an \
   IPv4 address, and a port is from 1 to 65535"
;;
