(** See keeper_shared_login.mli. *)

module Account = Keeper_oauth_account
module Store = Keeper_oauth_client_store
open Result.Syntax

type t =
  { access_token : string
  ; expires_at : float option
  ; refresh_token : string option
  ; client : Store.stored_binding
  ; moving : bool
  }

let identity_dirname = Masc_entry.(name Identity)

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

let fields_of_a_login = [ "access_token"; "expires_at"; "refresh_token"; "client"; "moving" ]

let of_fields ~path fields =
  let* access_token = Store.required_string ~path fields "access_token" in
  let* expires_at = Store.optional_float ~path fields "expires_at" in
  let* refresh_token = Store.optional_string ~path fields "refresh_token" in
  let* client =
    match List.assoc_opt "client" fields with
    | Some client -> Store.stored_binding_of_json ~path client
    | None -> Error (Printf.sprintf "%s: it does not name the client the login used" path)
  in
  let+ moving =
    match List.assoc_opt "moving" fields with
    | None -> Ok false
    | Some (`Bool moving) -> Ok moving
    | Some _ -> Error (Printf.sprintf "%s: moving is neither true nor false" path)
  in
  { access_token; expires_at; refresh_token; client; moving }
;;

let to_json login =
  `Assoc
    ([ "access_token", `String login.access_token ]
     @ Option.fold ~none:[] ~some:(fun at -> [ "expires_at", `Float at ]) login.expires_at
     @ Option.fold ~none:[] ~some:(fun token -> [ "refresh_token", `String token ])
         login.refresh_token
     @ [ "client", Store.stored_binding_to_json login.client ]
     @ if login.moving then [ "moving", `Bool true ] else [])
;;

let load_at path =
  let* fields = Store.read_json ~allowed:fields_of_a_login path in
  match fields with
  | None -> Ok None
  | Some fields -> Result.map Option.some (of_fields ~path fields)
;;

let load ~base_path ~provider_id ~account = load_at (login_path ~base_path ~provider_id ~account)

let moved_here ~users found =
  match found, users with
  | Ok (Some { moving = true; _ }), Ok [] -> Ok None
  | Ok (Some { moving = true; _ }), Error problem -> Error problem
  | Ok (Some { moving = true; _ }), Ok (_ :: _)
  | (Ok (Some { moving = false; _ } | None) | Error _), (Ok _ | Error _) -> found
;;

let save_at path login = Store.write_whole path (Yojson.Safe.to_string (to_json login))

let save ~base_path ~provider_id ~account =
  save_at (login_path ~base_path ~provider_id ~account)
;;

(* A login that does not read cannot be told from a copy, and is not taken
   for one, so it needs no change here. *)
let end_move_at path =
  match load_at path with
  | Ok (Some ({ moving = true; _ } as login)) -> save_at path { login with moving = false }
  | Ok (Some { moving = false; _ } | None) | Error _ -> Ok ()
;;

let end_move ~base_path ~provider_id ~account =
  end_move_at (login_path ~base_path ~provider_id ~account)
;;

let delete ~base_path ~provider_id ~account =
  Store.remove_file (login_path ~base_path ~provider_id ~account)
;;

let accounts ~base_path ~provider_id =
  Account.filed ~dir:(logins_dir ~base_path) ~file:(provider_id ^ file_suffix)
;;

(* What {!filed_under} files in [dir], as paths from there. A folder that does
   not list has none. *)
let filed_in dir =
  let names folder = Result.value (Account.entries folder) ~default:[] in
  let files = List.filter (fun name -> Filename.check_suffix name file_suffix) in
  let here = names dir in
  files here
  @ List.concat_map
      (fun name ->
        if Result.is_ok (Account.of_string name)
        then List.map (Filename.concat name) (files (names (Filename.concat dir name)))
        else [])
      here
;;

let login_files ~base_path =
  let dir = logins_dir ~base_path in
  List.map (Filename.concat dir) (filed_in dir)
;;

(* A record is filed as the login it is about. *)
let end_moves_of ~base_path ~keeper =
  List.fold_left
    (fun so_far filed ->
      let* () = so_far in
      end_move_at (Filename.concat (logins_dir ~base_path) filed))
    (Ok ())
    (filed_in (uses_dir ~base_path ~keeper))
;;

let rec strings_in : Yojson.Safe.t -> string list = function
  | `String text -> [ text ]
  | `Assoc fields -> List.concat_map (fun (_, value) -> strings_in value) fields
  | `List items -> List.concat_map strings_in items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ -> []
;;

(* A login names its issuer and its client id too, which are not secrets. *)
let secret_values text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error _ -> [ text ]
  | json ->
    let login =
      let* fields = Store.object_fields ~allowed:fields_of_a_login ~path:"" json in
      of_fields ~path:"" fields
    in
    (match login with
     | Error _ -> strings_in json
     | Ok login ->
       let client_secret =
         match login.client.Store.binding with
         | Store.Bound_to_registered client -> client.Store.Registered.client_secret
         | Store.Bound_to_app _ | Store.Bound_to_metadata_document _ -> None
       in
       (login.access_token :: Option.to_list login.refresh_token) @ Option.to_list client_secret)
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
