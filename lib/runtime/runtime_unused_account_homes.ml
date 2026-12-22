(* See the interface. *)

module Layout = Runtime_account_home_layout

open Result.Syntax

type entry =
  { client : Layout.client
  ; account_id : string
  ; home : string
  ; modified : float
  }

let clients = [ Layout.Codex_home; Layout.Claude_home ]
let client_to_string = Layout.client_dir

let client_of_string name =
  List.find_opt (fun client -> String.equal (Layout.client_dir client) name) clients
;;

(* An account that names no home runs on the one its client inherits from the
   environment of this server. *)
let declared (config : Runtime_schema.config) =
  let runs_on client (provider : Runtime_schema.provider) =
    Runtime_official_account.resolve_home ~client ~declaration:provider.account_home
    |> Result.to_list
  in
  List.concat_map
    (fun (provider : Runtime_schema.provider) ->
       Option.to_list provider.account_home
       @
       match Runtime_schema.service_of_provider provider with
       | Codex -> runs_on Runtime_official_account.Codex provider
       | Claude_code -> runs_on Runtime_official_account.Claude_code provider
       | Acp _ | Http _ -> [])
    config.providers
;;

let real_path path =
  match Unix.realpath path with
  | real -> Some real
  | exception Unix.Unix_error _ -> None
;;

(* A provider may spell its home another way than the layout does, through a
   link for one; the real paths then agree. A declared home that is not on
   disk has no real path and is compared as spelled. *)
let declared_by declared home =
  let real_home = real_path home in
  List.exists
    (fun path ->
       String.equal path home
       ||
       match real_home, real_path path with
       | Some home, Some path -> String.equal home path
       | Some _, None | None, (Some _ | None) -> false)
    declared
;;

(* A private directory of this user, read without following a link. A path
   that is not there is none; any other failure to read it is raised. *)
let private_directory path =
  match Runtime_account_home_folder.directory ~private_:true path with
  | Ok () -> true
  | Error (_ : string) -> false
  | exception Unix.Unix_error (Unix.ENOENT, (_ : string), (_ : string)) -> false
;;

(* The client folder, when it and the [official-clients] folder above it are
   what [Runtime_account_home_folder.make] makes: private directories of this
   user, neither a link. A home under a linked folder is no home a login
   made, and removing it would reach outside the runtime root. *)
let client_folder ~runtime_root client =
  let clients = Filename.concat runtime_root Layout.clients_dir in
  let folder = Filename.concat clients (Layout.client_dir client) in
  if private_directory clients && private_directory folder then Some folder else None
;;

(* The home [account_id] names, when a login could have made it: one path
   leaf in the client folder, a private directory of this user, spelled as
   the layout spells it. *)
let entry ~runtime_root client account_id =
  if not (Fs_compat.is_capability_leaf account_id)
  then Ok None
  else
    match client_folder ~runtime_root client with
    | None -> Ok None
    | Some (_ : string) ->
      let* home = Layout.home ~runtime_root client ~account_id in
      if private_directory home
      then Ok (Some { client; account_id; home; modified = (Unix.lstat home).Unix.st_mtime })
      else Ok None
;;

let rec all_ok acc = function
  | [] -> Ok (List.rev acc)
  | f :: rest ->
    let* value = f () in
    all_ok (value :: acc) rest
;;

let list ~runtime_root ~declared =
  try
    let names =
      List.concat_map
        (fun client ->
           match client_folder ~runtime_root client with
           | Some dir -> List.map (fun name -> client, name) (Array.to_list (Sys.readdir dir))
           | None -> [])
        clients
    in
    let* entries =
      all_ok [] (List.map (fun (client, name) () -> entry ~runtime_root client name) names)
    in
    Ok
      (List.filter_map Fun.id entries
       |> List.filter (fun entry -> not (declared_by declared entry.home))
       |> List.sort (fun a b -> Float.compare b.modified a.modified))
  with
  | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | Sys_error detail -> Error detail
;;

type refusal =
  | Not_a_home
  | Declared
  | Unreadable of string

let refusal_message = function
  | Not_a_home -> "No unused account home of this client has this id."
  | Declared -> "runtime.toml declares this account home. Remove its provider first."
  | Unreadable (_ : string) -> "The account homes of this server could not be read."
;;

let unused_home ~runtime_root ~declared client ~account_id =
  match entry ~runtime_root client account_id with
  | exception Unix.Unix_error (error, _, _) -> Error (Unreadable (Unix.error_message error))
  | Error detail -> Error (Unreadable detail)
  | Ok None -> Error Not_a_home
  | Ok (Some { home; _ }) -> if declared_by declared home then Error Declared else Ok home
;;

let remove home =
  match
    Fs_compat.remove_tree home;
    Runtime_account_home_folder.sync_folder (Filename.dirname home)
  with
  | () -> Ok ()
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | exception Sys_error detail -> Error detail
;;
