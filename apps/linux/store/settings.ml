let app_folder = "masc-desktop"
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

type credential = Connection_t.credential =
  | Workspace of string
  | Token of string

type t = {
  server : Uri.t;
  credential : credential;
}

let same_credential a b =
  match (a, b) with
  | Workspace a, Workspace b | Token a, Token b -> String.equal a b
  | Workspace _, Token _ | Token _, Workspace _ -> false

let same a b = Uri.equal a.server b.server && same_credential a.credential b.credential

type credential_problem =
  | Blank_workspace
  | Relative_workspace of string
  | Blank_token

type problem =
  | No_server
  | Bad_server of string
  | Bad_credential of {
      server : Uri.t;
      problem : credential_problem;
    }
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

let parse_credential = function
  | Workspace folder -> (
    match nonblank folder with
    | None -> Error Blank_workspace
    | Some folder when Filename.is_relative folder -> Error (Relative_workspace folder)
    | Some folder -> Ok (Workspace folder))
  | Token token -> (
    match nonblank token with
    | None -> Error Blank_token
    | Some token -> Ok (Token token))

let ( let* ) = Result.bind

(* With -j-strict-fields the generated reader reports a key it does not
   know with failwith, not Oj_run.Error; nothing else runs inside it. *)
let decoded contents =
  match Connection_j.connection_of_string contents with
  | connection -> Ok connection
  | exception (Atdgen_runtime.Oj_run.Error message | Yojson.Json_error message | Failure message) ->
    Error (Unreadable message)

let load ~getenv folder =
  let env_token = Option.bind (getenv "MASC_TOKEN") nonblank in
  let* saved = read_contents folder connection_file in
  match saved with
  | None -> Error No_server
  | Some contents -> (
    let* (connection : Connection_t.connection) = decoded contents in
    let* server =
      match nonblank connection.server with
      | Some address -> parse_server address
      | None -> Error No_server
    in
    match env_token with
    | Some token -> Ok { server; credential = Token token }
    | None -> (
      match parse_credential connection.credential with
      | Ok credential -> Ok { server; credential }
      | Error problem -> Error (Bad_credential { server; problem })))

let save folder t =
  let connection : Connection_t.connection = { server = Uri.to_string t.server; credential = t.credential } in
  File_write.replace ~perm:file_perm folder connection_file (Connection_j.string_of_connection connection ^ "\n")
