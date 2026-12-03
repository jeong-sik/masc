let app_folder = "masc-desktop"
let server_file = "server"
let token_file = "worker.token"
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

type problem =
  | No_server
  | Bad_server of string
  | No_token of Uri.t
  | Unreadable of string

let read_file folder name =
  match Eio.Path.load Eio.Path.(folder / name) with
  | contents -> Ok (nonblank contents)
  | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Ok None
  | exception (Eio.Io _ as error) -> Error (Unreadable (Printexc.to_string error))

let parse_server text =
  let uri = Uri.of_string text in
  match (Uri.scheme uri, Uri.host uri) with
  | Some ("http" | "https"), Some host when host <> "" -> Ok uri
  | (Some _ | None), (Some _ | None) -> Error (Bad_server text)

let ( let* ) = Result.bind

let load ~getenv folder =
  let* server = read_file folder server_file in
  let* server = match server with Some text -> parse_server text | None -> Error No_server in
  let* token =
    match Option.bind (getenv "MASC_TOKEN") nonblank with
    | Some token -> Ok (Some token)
    | None -> read_file folder token_file
  in
  match token with
  | Some token -> Ok { server; token }
  | None -> Error (No_token server)

let save folder t =
  let* () = File_write.replace ~perm:file_perm folder server_file (Uri.to_string t.server ^ "\n") in
  File_write.replace ~perm:file_perm folder token_file (t.token ^ "\n")
