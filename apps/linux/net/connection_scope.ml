type t = { key : string }

let optional_string = function
  | Some text -> `String text
  | None -> `Null

let optional_int = function
  | Some number -> `Int number
  | None -> `Null

(* A JSON list, so no part can run into the next. *)
let make ~server principal =
  let port =
    match Uri.port server with
    | Some port -> Some port
    | None -> Http_exchange.default_port server
  in
  let written =
    `List
      [
        optional_string (Uri.scheme server);
        optional_string (Option.map String.lowercase_ascii (Uri.host server));
        optional_int port;
        `String (Http_exchange.base_path server);
        `String (Whoami_j.string_of_principal principal);
      ]
  in
  { key = Digest.BLAKE256.to_hex (Digest.BLAKE256.string (Yojson.Safe.to_string written)) }

let equal a b = String.equal a.key b.key
let key t = t.key
