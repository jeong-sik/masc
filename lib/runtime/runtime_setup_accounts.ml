type reference = Reference of string
type error = Invalid_reference | Private_storage_unavailable | Scope_mismatch
let error_message = function
  | Invalid_reference -> "Select an imported account again."
  | Private_storage_unavailable -> "Private account storage could not be read or prepared."
  | Scope_mismatch -> "This account reference belongs to another workspace or CLI. Import the account explicitly here."
open Result.Syntax
let reference_to_string (Reference value) = value
let reference_of_string value = if Auth.is_generated_token_shape value then Ok (Reference value) else Error Invalid_reference
type binding =
  | Native_home of { account_home:string }
let filesystem action = try action () with Unix.Unix_error _ | Sys_error _ -> Error Private_storage_unavailable
let directory ~create path =
  if create then (try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST,_,_) -> ());
  let info=Unix.lstat path in
  if info.st_kind=Unix.S_DIR && info.st_uid=Unix.geteuid () && info.st_perm land 0o077=0
  then Ok () else Error Private_storage_unavailable
(* The parent of the base-path record, its credentials directory and the
   registry in it, as spelled; nothing is read. *)
let registry_dirs () =
  match Env_config_core.default_base_path_record_path_opt () with
  | None -> None
  | Some record ->
    let parent=Filename.dirname record in
    if Filename.is_relative parent then None else
    let credentials=Filename.concat parent "credentials" in
    Some (parent, credentials, Filename.concat credentials "setup-accounts")
let root ~create () =
  match registry_dirs () with
  | None -> Error Private_storage_unavailable
  | Some (parent, credentials, accounts) ->
    if create then Fs_compat.mkdir_p parent;
    let* ()=directory ~create credentials in
    let* ()=directory ~create accounts in Ok (Unix.realpath accounts)
let owned_read root path =
  match Fs_compat.load_owned_regular_file_with_snapshot ~ownership_root:root path with
  | Ok (Some file) when file.snapshot.owner_uid=Unix.geteuid () && file.snapshot.permissions land 0o077=0 -> Ok file.content
  | Ok (None) | Error _ | Ok (Some _) -> Error Private_storage_unavailable
let manifest directory = Filename.concat directory "reference.json"
let with_native_reference_lock root action =
  match File_lock_eio.with_durable_lock
      ~lock_path:(Filename.concat root ".native-home-references.lock") action with
  | Ok result -> result
  | Error _ -> Error Private_storage_unavailable
let existing_native_reference root contents =
  Sys.readdir root |> Array.to_list |> List.find_map (fun leaf ->
    if not (Auth.is_generated_token_shape leaf) then None else
    let path = Filename.concat root leaf in
    match directory ~create:false path with
    | Error _ -> None
    | Ok () ->
      match owned_read path (manifest path) with
      | Ok existing when String.equal existing contents -> Some (Reference leaf)
      | Ok _ | Error _ -> None)
let validate_native_home account_home =
  let* account_home = Runtime_account_home.of_string account_home
    |> Result.map_error (fun _ -> Invalid_reference) in
  let info = Unix.stat account_home in
  if info.st_kind = Unix.S_DIR && info.st_uid = Unix.geteuid ()
  then Ok account_home else Error Invalid_reference
let register_home ~workspace ~integration_id ~cli_path ~account_home = filesystem (fun () ->
  let* account_home = validate_native_home account_home in
  let workspace = Unix.realpath workspace in
  let* root = root ~create:true () in
  let data = `Assoc ["schema", `String "masc.setup_native_home_reference.v1";
    "workspace", `String workspace; "integration_id", `String integration_id;
    "cli_path", `String cli_path; "account_home", `String account_home]
    |> Yojson.Safe.to_string in
  with_native_reference_lock root (fun () ->
  match existing_native_reference root data with
  | Some reference -> Ok reference
  | None ->
  Eio.Switch.run (fun sw ->
    let reference = Reference (Auth.generate_token ()) in
    let directory_path = Filename.concat root (reference_to_string reference) in
    let retained = ref false in
    Eio.Cancel.protect (fun () ->
      Unix.mkdir directory_path 0o700;
      Eio.Switch.on_release sw (fun () -> if not !retained then Fs_compat.remove_tree directory_path));
    Auth.save_private_text_file (manifest directory_path) data;
    retained := true;
    Ok reference)))

let resolve ~workspace ~integration_id ~cli_path (Reference reference) = filesystem (fun () ->
  let workspace=Unix.realpath workspace in
  let* root=root ~create:false () in
  let directory_path=Filename.concat root reference in
  let* ()=directory ~create:false directory_path in
  let* contents=owned_read directory_path (manifest directory_path) in
  let decoded=try Some (Yojson.Safe.from_string contents) with Yojson.Json_error _ -> None in
  match decoded with
  | Some (`Assoc fields) when List.sort String.compare (List.map fst fields)=
      List.sort String.compare ["schema";"workspace";"integration_id";"cli_path";"account_home"] ->
    let value key=List.assoc key fields in
    if value "schema"<>`String "masc.setup_native_home_reference.v1" then Error Invalid_reference
    else if value "workspace"<>`String workspace || value "integration_id"<>`String integration_id
      || value "cli_path"<>`String cli_path then Error Scope_mismatch
    else (match value "account_home" with
      | `String account_home ->
        let* account_home = validate_native_home account_home in
        Ok (Native_home {account_home})
      | _ -> Error Invalid_reference)
  | _ -> Error Invalid_reference)

let same_home a b =
  String.equal a b
  || (match Unix.realpath a, Unix.realpath b with
      | real_a, real_b -> String.equal real_a real_b
      | exception Unix.Unix_error _ -> false)

let forget_home ~account_home = filesystem (fun () ->
  match registry_dirs () with
  | Some (_, _, accounts) when not (Sys.file_exists accounts) -> Ok ()
  | None -> Ok ()
  | Some _ ->
    let* root = root ~create:false () in
    with_native_reference_lock root (fun () ->
      Sys.readdir root |> Array.iter (fun leaf ->
        if Auth.is_generated_token_shape leaf then
          let path = Filename.concat root leaf in
          match directory ~create:false path with
          | Error _ -> ()
          | Ok () ->
            match owned_read path (manifest path) with
            | Error _ -> ()
            | Ok contents ->
              match Yojson.Safe.from_string contents with
              | exception Yojson.Json_error _ -> ()
              | `Assoc fields ->
                (match List.assoc_opt "account_home" fields with
                 | Some (`String home) when same_home home account_home -> Fs_compat.remove_tree path
                 | Some _ | None -> ())
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ());
      Ok ()))
