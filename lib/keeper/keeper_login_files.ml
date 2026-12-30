(** See keeper_login_files.mli. *)

module Provider = Keeper_oauth_provider
module Pending = Keeper_oauth_pending
module Shared = Keeper_shared_login
module Store = Keeper_oauth_client_store
module Secrets = Keeper_secret_projection
open Result.Syntax

let provider_file_suffix = ".json"
let clients_dirname = "clients"

let keeper_dir ~base_path ~keeper_name ~under =
  Filename.concat
    (Filename.concat (Shared.identity_dir ~base_path) under)
    (Workspace_utils.safe_filename keeper_name)
;;

let keeper_file ~base_path ~keeper_name ~provider_id ~account ~under =
  Filename.concat
    (Keeper_oauth_account.within account ~dir:(keeper_dir ~base_path ~keeper_name ~under))
    (provider_id ^ provider_file_suffix)
;;

let clients_dir ~base_path ~keeper_name =
  keeper_dir ~base_path ~keeper_name ~under:clients_dirname
;;

let client_binding_path ~base_path ~keeper_name ~provider_id ~account =
  keeper_file ~base_path ~keeper_name ~provider_id ~account ~under:clients_dirname
;;

(* Kept to [name]: the one value this reads. A reference the scope names for
   another name is neither looked up nor refused here. *)
let own_env_value_opt ~base_path ~keeper_name ~name =
  let+ entries = Secrets.env_entries_named ~base_path ~keeper_name ~names:[ name ] in
  match List.assoc_opt name entries with
  | Some value when String.trim value <> "" -> Some value
  | Some _ | None -> None
;;

let own_env_value ~base_path ~keeper_name ~name =
  let* value = own_env_value_opt ~base_path ~keeper_name ~name in
  Option.to_result value
    ~none:(Printf.sprintf "this keeper has no %s; attach it to the provider first" name)
;;

let shared_login ~(provider : Provider.t) (scope : Pending.scope) =
  let* login =
    Shared.load ~base_path:scope.base_path ~provider_id:provider.id ~account:scope.account
  in
  Option.to_result login
    ~none:
      (Printf.sprintf "the shared login %S of %s is not there; log in to it again"
         (Keeper_oauth_account.to_string scope.account)
         provider.label)
;;

let place_unread problem = "masc cannot read which login this keeper uses: " ^ problem

let access_token ~(provider : Provider.t) attachment =
  let scope = Pending.attachment_scope attachment in
  match Pending.attachment_place attachment with
  | Pending.Its_own ->
    own_env_value ~base_path:scope.base_path ~keeper_name:scope.keeper
      ~name:(Provider.places provider ~account:scope.account).Provider.token_env
  | Pending.Shared_login ->
    let+ login = shared_login ~provider scope in
    login.Shared.access_token
  | Pending.Unreadable_place problem -> Error (place_unread problem)
;;

let token_now ~base_path ~keeper_name ~(provider : Provider.t) ~account =
  let attachment =
    Pending.capture_attachment (Pending.for_base_path base_path) ~keeper:keeper_name
      ~provider_id:provider.id ~account
  in
  match Pending.attachment_place attachment with
  | Pending.Its_own ->
    own_env_value_opt ~base_path ~keeper_name
      ~name:(Provider.places provider ~account).Provider.token_env
  | Pending.Shared_login | Pending.Unreadable_place _ ->
    access_token ~provider attachment |> Result.map Option.some
;;

let moment_of_text value = float_of_string_opt (String.trim value)

(* A file with nothing in it holds no token to renew with. *)
let own_refresh_token ~base_path ~keeper_name ~container_path =
  let+ on_file =
    Secrets.read_file_entry ~base_path ~keeper_name ~scope:Secrets.Keeper_secret ~container_path
  in
  match Option.map String.trim on_file with
  | None | Some "" -> None
  | Some token -> Some token
;;

let its_own_login ~base_path ~keeper_name ~(provider : Provider.t) ~account =
  let places = Provider.places provider ~account in
  let { Provider.token_env; expiry_env; refresh_file } = places in
  let* entries =
    Secrets.env_entries_named ~base_path ~keeper_name ~names:[ token_env; expiry_env ]
  in
  let written name =
    match List.assoc_opt name entries with
    | Some value when String.trim value <> "" -> Some value
    | Some _ | None -> None
  in
  match written token_env with
  | None -> Ok None
  | Some access_token ->
    let* refresh_token = own_refresh_token ~base_path ~keeper_name ~container_path:refresh_file in
    let* client =
      Store.load_binding_record
        ~path:(client_binding_path ~base_path ~keeper_name ~provider_id:provider.id ~account)
    in
    let+ client =
      Option.to_result client
        ~none:
          (Printf.sprintf
             "there is no record of the client that %s's login used, so it could not be renewed; \
              log in again"
             keeper_name)
    in
    Some
      { Shared.access_token
      ; expires_at = Option.bind (written expiry_env) moment_of_text
      ; refresh_token
      ; client
      ; moving = false
      }
;;

let expires_at ~(provider : Provider.t) attachment =
  let scope = Pending.attachment_scope attachment in
  match Pending.attachment_place attachment with
  | Pending.Its_own ->
    (match
       own_env_value ~base_path:scope.base_path ~keeper_name:scope.keeper
         ~name:(Provider.places provider ~account:scope.account).Provider.expiry_env
     with
     | Error _ -> None
     | Ok value -> moment_of_text value)
  | Pending.Shared_login ->
    (match shared_login ~provider scope with
     | Error _ -> None
     | Ok login -> login.Shared.expires_at)
  | Pending.Unreadable_place _ -> None
;;

let refresh_token ~(provider : Provider.t) attachment =
  let scope = Pending.attachment_scope attachment in
  match Pending.attachment_place attachment with
  | Pending.Its_own ->
    own_refresh_token ~base_path:scope.base_path ~keeper_name:scope.keeper
      ~container_path:(Provider.places provider ~account:scope.account).Provider.refresh_file
  | Pending.Shared_login ->
    let+ login = shared_login ~provider scope in
    login.Shared.refresh_token
  | Pending.Unreadable_place problem -> Error (place_unread problem)
;;

let client ~(provider : Provider.t) attachment =
  let scope = Pending.attachment_scope attachment in
  match Pending.attachment_place attachment with
  | Pending.Its_own ->
    Store.load_binding_record
      ~path:
        (client_binding_path ~base_path:scope.base_path ~keeper_name:scope.keeper
           ~provider_id:provider.id ~account:scope.account)
  | Pending.Shared_login ->
    let+ login = shared_login ~provider scope in
    Some login.Shared.client
  | Pending.Unreadable_place problem -> Error (place_unread problem)
;;

let one_login_for_all ~(provider : Provider.t) attachment =
  let scope = Pending.attachment_scope attachment in
  match Pending.attachment_place attachment with
  | Pending.Its_own | Pending.Unreadable_place _ -> None
  | Pending.Shared_login ->
    (match
       Shared.users ~base_path:scope.base_path ~provider_id:provider.id ~account:scope.account
     with
     | Ok ([] | [ _ ]) | Error _ -> None
     | Ok (_ :: _ :: _ as users) ->
       Some
         (Printf.sprintf
            "%d keepers share this login (%S of %s); the operator logs in to it once, on any of \
             them, and it works again for all"
            (List.length users)
            (Keeper_oauth_account.to_string scope.account)
            provider.label))
;;

let store_its_own ~(provider : Provider.t) (scope : Pending.scope)
      (tokens : Keeper_oauth_flow.tokens) =
  let base_path = scope.base_path and keeper_name = scope.keeper in
  let places = Provider.places provider ~account:scope.account in
  let set_env ~name ~value =
    Secrets.set_env_entry ~base_path ~keeper_name ~scope:Secrets.Keeper_secret ~name ~value
  in
  (* The refresh token first, and only when the provider rotated it. A
     provider that returns none kept the one already on disk, and writing
     nothing is what keeps it. *)
  let* () =
    match tokens.refresh_token with
    | None -> Ok ()
    | Some refresh_token ->
      Secrets.set_file_entry ~base_path ~keeper_name ~scope:Secrets.Keeper_secret
        ~container_path:places.Provider.refresh_file ~value:refresh_token
  in
  let* () = set_env ~name:places.Provider.token_env ~value:tokens.access_token in
  (* A renewal that names no new expiry has not told us this credential is
     younger than the one it replaced. Keeping the old moment would put the
     renewal check against a clock that already ran out and send it back
     every turn; empty says the moment is unknown, which is what stops it. *)
  set_env ~name:places.Provider.expiry_env
    ~value:
      (match tokens.expires_at with
       | None -> ""
       | Some expires_at -> Printf.sprintf "%.0f" expires_at)
;;

let store_renewed ~(provider : Provider.t) attachment (tokens : Keeper_oauth_flow.tokens) =
  let scope = Pending.attachment_scope attachment in
  match Pending.attachment_place attachment with
  | Pending.Its_own -> store_its_own ~provider scope tokens
  | Pending.Shared_login ->
    let* login = shared_login ~provider scope in
    Shared.save ~base_path:scope.base_path ~provider_id:provider.id ~account:scope.account
      { login with
        Shared.access_token = tokens.access_token
      ; expires_at = tokens.expires_at
      ; refresh_token =
          (match tokens.refresh_token with
           | Some _ as rotated -> rotated
           | None -> login.Shared.refresh_token)
      ; moving = false
      }
  | Pending.Unreadable_place problem -> Error (place_unread problem)
;;

let cleared_env_names ~(provider : Provider.t) ~account =
  let places = Provider.places provider ~account in
  match provider.credential_source with
  | Provider.Operator_bearer -> [ places.Provider.expiry_env ]
  | Provider.Oauth_exchange | Provider.Github_cli _ | Provider.No_credential ->
      [ places.Provider.token_env; places.Provider.expiry_env ]
;;

let clear_its_own ~base_path ~keeper_name ~(provider : Provider.t) ~account =
  let places = Provider.places provider ~account in
  let scope = Secrets.Keeper_secret in
  let* () =
    Secrets.delete_file_entry ~base_path ~keeper_name ~scope
      ~container_path:places.Provider.refresh_file
  in
  let* () =
    List.fold_left
      (fun cleared name ->
        let* () = cleared in
        Secrets.delete_env_entry ~base_path ~keeper_name ~scope ~name)
      (Ok ()) (cleared_env_names ~provider ~account)
  in
  Store.delete_binding
    ~path:(client_binding_path ~base_path ~keeper_name ~provider_id:provider.id ~account)
;;

let perform ~base_path ~(provider : Provider.t) ~account ~write_login step =
  let provider_id = provider.id in
  match step with
  | Login_sharing_laws.Write_login -> write_login ()
  | Login_sharing_laws.Write_use keeper ->
    Shared.write_use ~base_path ~keeper ~provider_id ~account
  | Login_sharing_laws.Clear_own keeper ->
    clear_its_own ~base_path ~keeper_name:keeper ~provider ~account
  | Login_sharing_laws.Clear_use keeper ->
    Shared.clear_use ~base_path ~keeper ~provider_id ~account
  | Login_sharing_laws.Clear_login -> Shared.delete ~base_path ~provider_id ~account
;;
