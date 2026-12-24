(** See keeper_oauth_client_store.mli. *)

module App = struct
  type t = {
    client_id : string;
    client_secret : string option;
    scopes : string list;
  }
end

module Registered = struct
  type t = {
    client_id : string;
    client_secret : string option;
    secret_expires_at : float option;
  }
end

type filed_app = {
  account : Keeper_oauth_account.t;
  app : App.t;
}

type login_client =
  | Operator_app of filed_app
  | Metadata_document of { client_id : string }
  | Registered of Registered.t

let login_client_id = function
  | Operator_app filed -> filed.app.App.client_id
  | Metadata_document { client_id } -> client_id
  | Registered registered -> registered.Registered.client_id
;;

let login_client_secret = function
  | Operator_app filed -> filed.app.App.client_secret
  | Metadata_document _ -> None
  | Registered registered -> registered.Registered.client_secret
;;

type binding =
  | Bound_to_app of { client_id : string; app_account : Keeper_oauth_account.t }
  | Bound_to_metadata_document of { client_id : string }
  | Bound_to_registered of Registered.t

type stored_binding = {
  binding : binding;
  issuer : string option;
}

let binding_of_login_client = function
  | Operator_app filed ->
    Bound_to_app { client_id = filed.app.App.client_id; app_account = filed.account }
  | Metadata_document { client_id } -> Bound_to_metadata_document { client_id }
  | Registered registered -> Bound_to_registered registered
;;

open Result.Syntax

let rec ensure_dir path =
  if String.equal path "" || String.equal path "." || String.equal path "/"
     || Sys.file_exists path
  then ()
  else (
    let parent = Filename.dirname path in
    if not (String.equal parent path) then ensure_dir parent;
    try Unix.mkdir path 0o700 with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
;;

let guard_io f =
  try f () with
  | Unix.Unix_error (err, fn, arg) ->
    Error (Printf.sprintf "%s: %s %s" (Unix.error_message err) fn arg)
  | Sys_error message -> Error message
;;

(* Written to a temp file of its own and renamed over the target, so a reader
   finds the previous contents or these, and two writers never share a temp
   file. [Filename.temp_file] creates it 0600. *)
let write_whole path contents =
  guard_io (fun () ->
    let dir = Filename.dirname path in
    ensure_dir dir;
    let temp = Filename.temp_file ~temp_dir:dir (Filename.basename path) ".tmp" in
    match
      Out_channel.with_open_bin temp (fun oc -> Out_channel.output_string oc contents);
      Unix.rename temp path
    with
    | () -> Ok ()
    | exception exn ->
      (try Sys.remove temp with Sys_error _ -> ());
      raise exn)
;;

(* Only a path that does not exist is no file. One that cannot be
   reached -- a directory on the way that is a file, or that this user may
   not enter -- is an error: reading it as no app would log an account in
   with the default account's app. *)
let read_document path =
  match In_channel.with_open_bin path In_channel.input_all with
  | exception Sys_error message ->
    (match Unix.stat path with
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
     | exception Unix.Unix_error (err, _, _) ->
       Error (Printf.sprintf "%s: %s" path (Unix.error_message err))
     | (_ : Unix.stats) -> Error message)
  | contents ->
    (match Yojson.Safe.from_string contents with
     | exception Yojson.Json_error detail -> Error (Printf.sprintf "%s: %s" path detail)
     | json -> Ok (Some json))
;;

(* An object whose keys are all in [allowed]. A key outside it is a refusal:
   a hand-edited "clientSecret" read past would make a confidential client a
   public one. *)
let object_fields ~allowed ~path = function
  | `Assoc fields ->
    (match List.find_opt (fun (key, _) -> not (List.mem key allowed)) fields with
     | Some (key, _) -> Error (Printf.sprintf "%s: unknown field %S" path key)
     | None -> Ok fields)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error (Printf.sprintf "%s: not an object" path)
;;

let read_json ~allowed path =
  let* json = read_document path in
  match json with
  | None -> Ok None
  | Some json -> Result.map Option.some (object_fields ~allowed ~path json)
;;

(* Strict field readers. An absent optional field is [None]; a present field
   of the wrong type, [null] included, is a refusal, because reading it as
   absent would turn a confidential client into a public one, or an expiring
   secret into one that never lapses. The writers never emit [null]. *)
let required_string ~path fields key =
  match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok (String.trim value)
  | Some _ | None -> Error (Printf.sprintf "%s: %s must be a non-empty string" path key)
;;

let optional_string ~path fields key =
  match List.assoc_opt key fields with
  | None -> Ok None
  | Some (`String value) when String.trim value <> "" -> Ok (Some (String.trim value))
  | Some _ -> Error (Printf.sprintf "%s: %s must be a non-empty string when present" path key)
;;

let optional_float ~path fields key =
  match List.assoc_opt key fields with
  | None -> Ok None
  | Some (`Float value) -> Ok (Some value)
  | Some (`Int value) -> Ok (Some (float_of_int value))
  | Some _ -> Error (Printf.sprintf "%s: %s must be a number when present" path key)
;;

let string_list ~path fields key =
  match List.assoc_opt key fields with
  | None -> Ok []
  | Some (`List items) ->
    List.fold_right
      (fun item acc ->
        let* acc = acc in
        match item with
        | `String value when String.trim value <> "" -> Ok (String.trim value :: acc)
        | _ -> Error (Printf.sprintf "%s: %s must list non-empty strings" path key))
      items (Ok [])
  | Some _ -> Error (Printf.sprintf "%s: %s must be a list" path key)
;;

let optional_member name = function
  | None -> []
  | Some value -> [ name, value ]
;;

(* ── operator apps ──────────────────────────────────────────────────── *)

let apps_dir ~identity_dir = Filename.concat identity_dir "apps"

let app_file (provider : Keeper_oauth_provider.t) =
  provider.Keeper_oauth_provider.client_group ^ ".json"
;;

let app_path ~identity_dir ~provider ~account =
  Filename.concat
    (Keeper_oauth_account.within account ~dir:(apps_dir ~identity_dir))
    (app_file provider)
;;

let app_accounts ~identity_dir ~provider =
  Keeper_oauth_account.filed ~dir:(apps_dir ~identity_dir) ~file:(app_file provider)
;;

let load_app ~identity_dir ~provider ~account =
  let path = app_path ~identity_dir ~provider ~account in
  let* fields = read_json ~allowed:[ "client_id"; "client_secret"; "scopes" ] path in
  match fields with
  | None -> Ok None
  | Some fields ->
    let* client_id = required_string ~path fields "client_id" in
    let* client_secret = optional_string ~path fields "client_secret" in
    let* scopes = string_list ~path fields "scopes" in
    Ok (Some { App.client_id; client_secret; scopes })
;;

(* Only an absent file falls through to the default account's app. An
   unreadable one stops the login: logging in with another app than the one
   the operator filed would bind the Keeper to it without saying so. *)
let app_for_login ~identity_dir ~provider ~account =
  let filed_under account =
    Result.map
      (Option.map (fun app -> { account; app }))
      (load_app ~identity_dir ~provider ~account)
  in
  let* own = filed_under account in
  match own with
  | Some _ -> Ok own
  | None when Keeper_oauth_account.is_default account -> Ok None
  | None -> filed_under Keeper_oauth_account.default
;;

let save_app ~identity_dir ~provider ~account (app : App.t) =
  write_whole
    (app_path ~identity_dir ~provider ~account)
    (Yojson.Safe.to_string
       (`Assoc
         ([ "client_id", `String app.App.client_id ]
          @ optional_member "client_secret"
              (Option.map (fun secret -> `String secret) app.App.client_secret)
          @ [ "scopes", `List (List.map (fun scope -> `String scope) app.App.scopes) ])))
;;

(* ── the client a login used ───────────────────────────────────────── *)

(* The wire names of the binding kinds. Decoded into the variant at this
   boundary and nowhere else; an unknown kind is a refusal. *)
let kind_app = "operator_app"
let kind_metadata_document = "client_id_metadata_document"
let kind_registered = "registered"

let normalized_issuer = function
  | Some value ->
    let trimmed = String.trim value in
    if String.equal trimmed "" then None else Some trimmed
  | None -> None
;;

(* A record of the default account's app has no [app_account]; any other
   account's names it. One spelling each, so the reader refuses an explicit
   "default". *)
let binding_to_json ?issuer binding =
  let issuer_member =
    optional_member "issuer" (Option.map (fun value -> `String value) (normalized_issuer issuer))
  in
  match binding with
  | Bound_to_app { client_id; app_account } ->
    `Assoc
      ([ "kind", `String kind_app; "client_id", `String client_id ]
       @
       (if Keeper_oauth_account.is_default app_account
        then []
        else [ "app_account", `String (Keeper_oauth_account.to_string app_account) ])
       @ issuer_member)
  | Bound_to_metadata_document { client_id } ->
    `Assoc ([ "kind", `String kind_metadata_document; "client_id", `String client_id ] @ issuer_member)
  | Bound_to_registered registered ->
    `Assoc
      ([ "kind", `String kind_registered
       ; "client_id", `String registered.Registered.client_id
       ]
       @ optional_member "client_secret"
           (Option.map (fun secret -> `String secret) registered.Registered.client_secret)
       @ optional_member "secret_expires_at"
           (Option.map (fun seconds -> `Float seconds)
              registered.Registered.secret_expires_at)
       @ issuer_member)
;;

let stored_binding_to_json stored = binding_to_json ?issuer:stored.issuer stored.binding

let binding_fields =
  [ "kind"; "client_id"; "client_secret"; "secret_expires_at"; "app_account"; "issuer" ]
;;

let stored_binding_of_json ~path json =
  let* fields = object_fields ~allowed:binding_fields ~path json in
  let* client_id = required_string ~path fields "client_id" in
  let* issuer = optional_string ~path fields "issuer" in
  (match List.assoc_opt "kind" fields with
   | Some (`String kind) when String.equal kind kind_app ->
     let* app_account =
       match List.assoc_opt "app_account" fields with
       | None -> Ok Keeper_oauth_account.default
       | Some (`String name) ->
         (match Keeper_oauth_account.of_string name with
          | Error problem -> Error (Printf.sprintf "%s: app_account: %s" path problem)
          | Ok account when Keeper_oauth_account.is_default account ->
            Error
              (Printf.sprintf "%s: app_account is written only for an account other than default"
                 path)
          | Ok account -> Ok account)
       | Some _ -> Error (Printf.sprintf "%s: app_account must be a string" path)
     in
     Ok { binding = Bound_to_app { client_id; app_account }; issuer }
   | Some (`String kind) when String.equal kind kind_metadata_document ->
     let only_metadata_fields =
       List.for_all
         (fun (key, _) ->
           String.equal key "kind" || String.equal key "client_id" || String.equal key "issuer")
         fields
     in
     if not only_metadata_fields
     then
       Error
         (Printf.sprintf "%s: a public metadata client only stores its kind, id and optional issuer"
            path)
     else Ok { binding = Bound_to_metadata_document { client_id }; issuer }
   | Some (`String kind) when String.equal kind kind_registered ->
     let* client_secret = optional_string ~path fields "client_secret" in
     let* secret_expires_at = optional_float ~path fields "secret_expires_at" in
     Ok
       { binding = Bound_to_registered { Registered.client_id; client_secret; secret_expires_at }
       ; issuer
       }
   | Some _ | None ->
     Error
       (Printf.sprintf "%s: kind must be %S, %S or %S" path kind_app kind_metadata_document kind_registered))
;;

let load_binding_record ~path =
  let* json = read_document path in
  match json with
  | None -> Ok None
  | Some json -> Result.map Option.some (stored_binding_of_json ~path json)
;;

let load_binding ~path =
  Result.map (Option.map (fun stored -> stored.binding)) (load_binding_record ~path)
;;

let save_binding ?issuer ~path binding =
  write_whole path (Yojson.Safe.to_string (binding_to_json ?issuer binding))
;;

let remove_file path =
  guard_io (fun () ->
    (try Sys.remove path with
     | Sys_error _ when not (Sys.file_exists path) -> ());
    Ok ())
;;

let delete_binding ~path = remove_file path

(* ── per-provider CIMD rejection tracking ────────────────────────────── *)

let cimd_rejected_path ~identity_dir ~(provider : Keeper_oauth_provider.t) =
  Filename.concat
    (Filename.concat identity_dir "cimd-rejected")
    (provider.Keeper_oauth_provider.id ^ ".json")
;;

let cimd_rejected ~identity_dir ~provider ~client_id =
  let wanted = String.trim client_id in
  if String.equal wanted "" then false
  else
    let path = cimd_rejected_path ~identity_dir ~provider in
    match read_json ~allowed:[ "client_id"; "rejected_at" ] path with
    | Ok (Some fields) ->
      (match required_string ~path fields "client_id" with
       | Ok stored_id -> String.equal stored_id wanted
       | Error _ -> false)
    | Ok None | Error _ -> false
;;

let mark_cimd_rejected ~identity_dir ~provider ~client_id ~now =
  let trimmed = String.trim client_id in
  if String.equal trimmed "" then Ok ()
  else
    let path = cimd_rejected_path ~identity_dir ~provider in
    write_whole path
      (Yojson.Safe.to_string
         (`Assoc [ "client_id", `String trimmed; "rejected_at", `Float now ]))
;;

let clear_cimd_rejected ~identity_dir ~provider =
  delete_binding ~path:(cimd_rejected_path ~identity_dir ~provider)
;;

let secret_expired (registered : Registered.t) ~now =
  match registered.Registered.client_secret, registered.Registered.secret_expires_at with
  | None, _ -> false
  (* No stated deadline. Measured on the live install 2026-11-02, monday and
     neon issue a secret without one; reading that as lapsed would refuse
     every renewal for them. The provider answers a forgotten secret itself. *)
  | Some _, None -> false
  | Some _, Some seconds when Float.equal seconds 0. -> false
  | Some _, Some seconds -> seconds <= now
;;

type redeem_error =
  | Not_bound
  | Binding_unreadable of string
  | App_unreadable of string
  | App_gone of { client_id : string }
  | App_replaced of { bound : string; current : string }
  | Registration_lapsed of { client_id : string }
  | Issuer_changed of { bound : string; current : string }

let needs_a_new_login = function
  | Not_bound | App_gone _ | App_replaced _ | Registration_lapsed _ | Issuer_changed _ -> true
  | Binding_unreadable _ | App_unreadable _ -> false
;;

let redeem_error_to_string = function
  | Not_bound ->
    "this keeper has no record of the client its login used; attach it to the \
     provider again"
  | Binding_unreadable problem ->
    Printf.sprintf "the record of the client this keeper's login used cannot be read: %s"
      problem
  | App_unreadable problem ->
    Printf.sprintf "the app on file for this provider cannot be read: %s" problem
  | App_gone { client_id } ->
    Printf.sprintf
      "this keeper logged in with app %s, which is no longer on file; attach it \
       to the provider again"
      client_id
  | App_replaced { bound; current } ->
    Printf.sprintf
      "this keeper logged in with app %s, and the app on file is now %s; attach \
       it to the provider again"
      bound current
  | Registration_lapsed { client_id } ->
    Printf.sprintf
      "the client %s this keeper's login registered has an expired secret; \
       attach it to the provider again"
      client_id
  | Issuer_changed { bound; current } ->
    Printf.sprintf
      "this keeper logged in with authorization server %s, but discovery now \
       names %s; refusing to present stored credentials to a different issuer \
       — attach the provider again"
      bound current
;;

let redeeming_client ~identity_dir ~provider ~binding ~now =
  match binding with
  | Bound_to_metadata_document { client_id } -> Ok (client_id, None)
  | Bound_to_registered registered ->
    if secret_expired registered ~now
    then Error (Registration_lapsed { client_id = registered.Registered.client_id })
    else Ok (registered.Registered.client_id, registered.Registered.client_secret)
  (* The app the login recorded, not the one a login would pick now: a work
     account that logged in with the default app before its own was filed
     keeps renewing with the default app until it logs in again. *)
  | Bound_to_app { client_id = bound; app_account } ->
    (match load_app ~identity_dir ~provider ~account:app_account with
     | Error problem -> Error (App_unreadable problem)
     | Ok None -> Error (App_gone { client_id = bound })
     | Ok (Some app) when String.equal app.App.client_id bound ->
       Ok (app.App.client_id, app.App.client_secret)
     | Ok (Some app) -> Error (App_replaced { bound; current = app.App.client_id }))
;;

let redeeming_client_for_issuer ~identity_dir ~provider ~stored ~expected_issuer ~now =
  match stored.issuer with
  | Some bound
    when not (Keeper_oauth_discovery.issuers_equal ~expected:bound ~actual:expected_issuer) ->
    Error (Issuer_changed { bound; current = expected_issuer })
  | Some _ | None ->
    redeeming_client ~identity_dir ~provider ~binding:stored.binding ~now
;;
