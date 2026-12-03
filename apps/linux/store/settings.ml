let app_folder = "masc-desktop"
let server_file = "server"
let token_file = "worker.token"
let connection_file = "connection.json"
let file_perm = 0o600

let nonblank text =
  match String.trim text with
  | "" -> None
  | trimmed -> Some trimmed

(* XDG Base Directory: the variable when it is absolute, else the
   default under HOME. *)
let xdg_folder ~getenv ~variable ~default_under_home =
  match Option.bind (getenv variable) nonblank with
  | Some base when not (Filename.is_relative base) -> Ok base
  | Some _ | None -> (
    match Option.bind (getenv "HOME") nonblank with
    | Some home -> Ok (Filename.concat home default_under_home)
    | None -> Error (Printf.sprintf "no absolute %s and no HOME are set" variable))

let config_folder ~getenv =
  xdg_folder ~getenv ~variable:"XDG_CONFIG_HOME" ~default_under_home:".config"
  |> Result.map (fun base -> Filename.concat base app_folder)

let state_folder ~getenv =
  xdg_folder ~getenv ~variable:"XDG_STATE_HOME" ~default_under_home:(Filename.concat ".local" "state")
  |> Result.map (fun base -> Filename.concat (Filename.concat base app_folder) "operations")

type t = {
  server : Uri.t;
  token : string;
}

(* A connection is scoped to the destination used on the wire and the exact
   configured Worker credential. A URL or a replacement credential alone
   cannot establish that two connections share a workspace or owner. *)
type destination = string

let destination_of ~server ~token =
  let scheme = Option.value ~default:"" (Uri.scheme server) in
  let host = String.lowercase_ascii (Option.value ~default:"" (Uri.host server)) in
  let port = Option.value ~default:(if scheme = "https" then 443 else 80) (Uri.port server) in
  let prefix = Uri.path server in
  let prefix =
    if String.ends_with ~suffix:"/" prefix then String.sub prefix 0 (String.length prefix - 1) else prefix
  in
  let material = `List [ `String scheme; `String host; `Int port; `String prefix; `String token ] in
  Digest.BLAKE256.to_hex (Digest.BLAKE256.string (Yojson.Safe.to_string material))

let destination t = destination_of ~server:t.server ~token:t.token
let destination_key destination = destination

type problem =
  | No_server
  | Bad_server of string
  | No_token of Uri.t
  | Unreadable of string

let read_contents folder name =
  match Eio.Path.load Eio.Path.(folder / name) with
  | contents -> Ok (Some contents)
  | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Ok None
  | exception (Eio.Io _ as error) -> Error (Unreadable (Printexc.to_string error))

let parse_server text =
  let uri = Uri.of_string text in
  match (Uri.scheme uri, Uri.host uri) with
  | Some ("http" | "https"), Some host when host <> "" -> Ok uri
  | (Some _ | None), (Some _ | None) -> Error (Bad_server text)

let ( let* ) = Result.bind

let load_split ~env_token folder =
  let read_file name = Result.map (fun text -> Option.bind text nonblank) (read_contents folder name) in
  let* server = read_file server_file in
  let* server = match server with Some text -> parse_server text | None -> Error No_server in
  let* token =
    match env_token with
    | Some token -> Ok (Some token)
    | None -> read_file token_file
  in
  match token with
  | Some token -> Ok { server; token }
  | None -> Error (No_token server)

let load_pair ~env_token contents =
  let unreadable = Error (Unreadable "connection.json must contain one server address and one Worker token") in
  match Yojson.Safe.from_string contents with
  | `Assoc [ ("server", `String address); ("token", `String token) ]
  | `Assoc [ ("token", `String token); ("server", `String address) ] ->
    let* server = match nonblank address with Some address -> parse_server address | None -> Error No_server in
    (match (env_token, nonblank token) with
     | Some token, _ | None, Some token -> Ok { server; token }
     | None, None -> Error (No_token server))
  | exception Yojson.Json_error _ -> unreadable
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _ -> unreadable

let load ~getenv folder =
  let env_token = Option.bind (getenv "MASC_TOKEN") nonblank in
  let* saved = read_contents folder connection_file in
  match saved with
  | Some contents -> load_pair ~env_token contents
  | None -> load_split ~env_token folder

let save folder t =
  let contents = `Assoc [ ("server", `String (Uri.to_string t.server)); ("token", `String t.token) ] in
  File_write.replace ~perm:file_perm folder connection_file (Yojson.Safe.to_string contents ^ "\n")
