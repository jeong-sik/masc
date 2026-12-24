(** See keeper_shared_login.mli. *)

module Account = Keeper_oauth_account
module Store = Keeper_oauth_client_store
open Result.Syntax

type t =
  { access_token : string
  ; expires_at : float option
  ; refresh_token : string option
  ; client : Store.stored_binding
  }

let identity_dirname = "identity"

let identity_dir ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) identity_dirname
;;

let logins_dir ~base_path = Filename.concat (identity_dir ~base_path) "logins"
let uses_root ~base_path = Filename.concat (identity_dir ~base_path) "uses"

let uses_dir ~base_path ~keeper =
  Filename.concat (uses_root ~base_path) (Common.safe_filename keeper)
;;

let file_suffix = ".json"

let filed_under dir ~provider_id ~account =
  Filename.concat (Account.within account ~dir) (provider_id ^ file_suffix)
;;

let login_path ~base_path = filed_under (logins_dir ~base_path)
let use_path ~base_path ~keeper = filed_under (uses_dir ~base_path ~keeper)

(* ── the login ─────────────────────────────────────────────────────── *)

let of_fields ~path fields =
  let* access_token = Store.required_string ~path fields "access_token" in
  let* expires_at = Store.optional_float ~path fields "expires_at" in
  let* refresh_token = Store.optional_string ~path fields "refresh_token" in
  let* client =
    match List.assoc_opt "client" fields with
    | Some client -> Store.stored_binding_of_json ~path client
    | None -> Error (Printf.sprintf "%s: it does not name the client the login used" path)
  in
  Ok { access_token; expires_at; refresh_token; client }
;;

let to_json login =
  `Assoc
    ([ "access_token", `String login.access_token ]
     @ Option.fold ~none:[] ~some:(fun at -> [ "expires_at", `Float at ]) login.expires_at
     @ Option.fold ~none:[] ~some:(fun token -> [ "refresh_token", `String token ])
         login.refresh_token
     @ [ "client", Store.stored_binding_to_json login.client ])
;;

let load_file path =
  let* fields =
    Store.read_json ~allowed:[ "access_token"; "expires_at"; "refresh_token"; "client" ] path
  in
  match fields with
  | None -> Ok None
  | Some fields -> Result.map Option.some (of_fields ~path fields)
;;

let load ~base_path ~provider_id ~account = load_file (login_path ~base_path ~provider_id ~account)

let save ~base_path ~provider_id ~account login =
  Store.write_whole (login_path ~base_path ~provider_id ~account)
    (Yojson.Safe.to_string (to_json login))
;;

let delete ~base_path ~provider_id ~account =
  Store.remove_file (login_path ~base_path ~provider_id ~account)
;;

let accounts ~base_path ~provider_id =
  Account.filed ~dir:(logins_dir ~base_path) ~file:(provider_id ^ file_suffix)
;;

let every_login ~base_path =
  let dir = logins_dir ~base_path in
  let logins_in folder entries =
    List.filter_map
      (fun entry ->
        if Filename.check_suffix entry file_suffix
        then (
          match load_file (Filename.concat folder entry) with
          | Ok None -> None
          | Ok (Some login) -> Some (Ok login)
          | Error problem -> Some (Error problem))
        else None)
      entries
  in
  let* entries = Account.entries dir in
  List.fold_left
    (fun found entry ->
      let* found = found in
      match Account.of_string entry with
      | Error _ -> Ok found
      | Ok _ ->
        let folder = Filename.concat dir entry in
        let+ inside = Account.entries folder in
        found @ logins_in folder inside)
    (Ok (logins_in dir entries))
    entries
;;

(* ── which Keepers use it ──────────────────────────────────────────── *)

let used_by ~base_path ~keeper ~provider_id ~account =
  Account.presence (use_path ~base_path ~keeper ~provider_id ~account)
;;

let write_use ~base_path ~keeper ~provider_id ~account =
  Store.write_whole
    (use_path ~base_path ~keeper ~provider_id ~account)
    (Yojson.Safe.to_string (`Assoc [ "keeper", `String keeper ]))
;;

let clear_use ~base_path ~keeper ~provider_id ~account =
  Store.remove_file (use_path ~base_path ~keeper ~provider_id ~account)
;;

(* The folder's name is not the Keeper's: [Common.safe_filename] folds two
   names into one. The record carries the name it was written for. *)
let users ~base_path ~provider_id ~account =
  let root = uses_root ~base_path in
  let* folders = Account.entries root in
  let+ found =
    List.fold_left
      (fun found folder ->
        let* found = found in
        let path = filed_under (Filename.concat root folder) ~provider_id ~account in
        let* here = Account.presence path in
        if not here
        then Ok found
        else
          let* fields = Store.read_json ~allowed:[ "keeper" ] path in
          match fields with
          (* Cleared between the look and the read. *)
          | None -> Ok found
          | Some fields ->
            let+ keeper = Store.required_string ~path fields "keeper" in
            keeper :: found)
      (Ok []) folders
  in
  List.sort_uniq String.compare found
;;
