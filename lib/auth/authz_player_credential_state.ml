(* See the interface. *)

open Authz_types
open Authz_records
module E = Authz_player_credential_event
module Credential_map = Map.Make (Player_credential_id)

type status =
  | Open
  | Revoked

type credential =
  { player_name : Player_name.t
  ; secret_digest : Authz_credential_token.Player_credential.Digest.t
  ; issued_at_ms : int
  ; expires_at_ms : int
  ; status : status
  }

type t = credential Credential_map.t

let empty = Credential_map.empty
let find t credential_id = Credential_map.find_opt credential_id t
let bindings t = Credential_map.bindings t

type inactive =
  | Unknown
  | Ended
  | Expired

let find_active t credential_id ~now_ms =
  match find t credential_id with
  | None -> Error Unknown
  | Some { status = Revoked; _ } -> Error Ended
  | Some { status = Open; expires_at_ms; _ } when now_ms >= expires_at_ms -> Error Expired
  | Some ({ status = Open; _ } as credential) -> Ok credential
;;

let active_for_name t ~now_ms player_name =
  Credential_map.bindings t
  |> List.filter (fun ((_ : Player_credential_id.t), cred) ->
    Player_name.equal cred.player_name player_name
    &&
    match cred.status with
    | Open -> now_ms < cred.expires_at_ms
    | Revoked -> false)
;;

type refusal =
  | Already_issued of Player_credential_id.t
  | Not_issued of Player_credential_id.t
  | Already_revoked of Player_credential_id.t
  | Author_is_not_an_admin of Principal.t
  | Not_a_credential_author of Author.t

let refusal_to_string = function
  | Already_issued id ->
    Printf.sprintf
      "the Player credential %s was issued before"
      (Player_credential_id.to_string id)
  | Not_issued id ->
    Printf.sprintf "no Player credential %s was issued" (Player_credential_id.to_string id)
  | Already_revoked id ->
    Printf.sprintf
      "the Player credential %s was revoked before"
      (Player_credential_id.to_string id)
  | Author_is_not_an_admin principal ->
    Printf.sprintf
      "the principal %s is not an Admin, and only an Admin or the local operator writes Player \
       credentials"
      (Principal.to_string principal)
  | Not_a_credential_author author -> Author.label author ^ " writes no Player credential"
;;

let issue t ~at_ms ~credential_id ~player_name ~secret_digest ~expires_at_ms =
  if Credential_map.mem credential_id t
  then Error (Already_issued credential_id)
  else
    Ok
      (Credential_map.add
         credential_id
         { player_name; secret_digest; issued_at_ms = at_ms; expires_at_ms; status = Open }
         t)
;;

let revoke t ~credential_id =
  match find t credential_id with
  | None -> Error (Not_issued credential_id)
  | Some { status = Revoked; _ } -> Error (Already_revoked credential_id)
  | Some ({ status = Open; _ } as credential) ->
    Ok (Credential_map.add credential_id { credential with status = Revoked } t)
;;

let apply t ~(author : Author.t) ~at_ms ~is_admin (event : E.t) =
  match author, event with
  | Author.Local_operator, E.Issued { credential_id; player_name; secret_digest; expires_at_ms } ->
    issue t ~at_ms ~credential_id ~player_name ~secret_digest ~expires_at_ms
  | Author.Local_operator, E.Revoked { credential_id } -> revoke t ~credential_id
  | ( Author.Authenticated (Principal.Human id)
    , E.Issued { credential_id; player_name; secret_digest; expires_at_ms } )
    when is_admin id ->
    issue t ~at_ms ~credential_id ~player_name ~secret_digest ~expires_at_ms
  | Author.Authenticated (Principal.Human id), E.Revoked { credential_id } when is_admin id ->
    revoke t ~credential_id
  | ( Author.Authenticated ((Principal.Human _ | Principal.Service _) as principal)
    , (E.Issued _ | E.Revoked _) ) -> Error (Author_is_not_an_admin principal)
  | ( (Author.System_cron | Author.System_maintenance)
    , (E.Issued _ | E.Revoked _) ) -> Error (Not_a_credential_author author)
;;
