(* See the interface. *)

open Authz_types
module Digest = Authz_credential_token.Player_credential.Digest

let ( let* ) = Result.bind

type t =
  | Issued of
      { credential_id : Player_credential_id.t
      ; player_name : Player_name.t
      ; secret_digest : Digest.t
      ; expires_at_ms : int
      }
  | Revoked of { credential_id : Player_credential_id.t }

let credential_id = function
  | Issued { credential_id; _ } | Revoked { credential_id } -> credential_id
;;

let equal a b =
  match a, b with
  | Issued a, Issued b ->
    Player_credential_id.equal a.credential_id b.credential_id
    && Player_name.equal a.player_name b.player_name
    && Digest.equal a.secret_digest b.secret_digest
    && Int.equal a.expires_at_ms b.expires_at_ms
  | Revoked a, Revoked b -> Player_credential_id.equal a.credential_id b.credential_id
  | Issued _, Revoked _ | Revoked _, Issued _ -> false
;;

let issued_label = "issued"
let revoked_label = "revoked"

let to_body = function
  | Issued { credential_id; player_name; secret_digest; expires_at_ms } ->
    let* event = Authz_body.string issued_label in
    let* credential_id = Authz_body.string (Player_credential_id.to_string credential_id) in
    let* player_name = Authz_body.string (Player_name.to_string player_name) in
    let* secret_digest = Authz_body.string (Digest.to_hex secret_digest) in
    let* expires_at_ms = Authz_body.int expires_at_ms in
    Authz_body.object_
      [ "event", event
      ; "credential_id", credential_id
      ; "player_name", player_name
      ; "secret_digest", secret_digest
      ; "expires_at_ms", expires_at_ms
      ]
  | Revoked { credential_id } ->
    let* event = Authz_body.string revoked_label in
    let* credential_id = Authz_body.string (Player_credential_id.to_string credential_id) in
    Authz_body.object_ [ "event", event; "credential_id", credential_id ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_credential_id of Authz_id.error
  | Invalid_player_name of Authz_id.error
  | Invalid_secret_digest

let error_to_string = function
  | Not_an_object -> "the body of a Player credential record is an object"
  | Unknown_event label -> Printf.sprintf "%S is not an event of a Player credential" label
  | Wrong_members ->
    "the body of an issued Player credential has the members event, credential_id, \
     player_name, secret_digest, and expires_at_ms, and that of a revoked one event and \
     credential_id, in this order"
  | Invalid_credential_id error ->
    "the credential id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_player_name error ->
    "the player name is not valid: " ^ Authz_id.error_to_string error
  | Invalid_secret_digest -> "the secret digest is not 64 lowercase hex characters"
;;

let credential_id_of text =
  Result.map_error
    (fun error -> Invalid_credential_id error)
    (Player_credential_id.of_string text)
;;

let issued_of ~credential_id ~player_name ~secret_digest ~expires_at_ms =
  let* credential_id = credential_id_of credential_id in
  let* player_name =
    Result.map_error (fun error -> Invalid_player_name error) (Player_name.of_string player_name)
  in
  let* secret_digest =
    Option.to_result ~none:Invalid_secret_digest (Digest.of_hex secret_digest)
  in
  Ok (Issued { credential_id; player_name; secret_digest; expires_at_ms })
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event issued_label
    then (
      match members with
      | [ ("credential_id", credential_id)
        ; ("player_name", player_name)
        ; ("secret_digest", secret_digest)
        ; ("expires_at_ms", expires_at_ms)
        ] ->
        (match
           ( Authz_body.string_value credential_id
           , Authz_body.string_value player_name
           , Authz_body.string_value secret_digest
           , Authz_body.int_value expires_at_ms )
         with
         | Some credential_id, Some player_name, Some secret_digest, Some expires_at_ms ->
           issued_of ~credential_id ~player_name ~secret_digest ~expires_at_ms
         | (None | Some _), (None | Some _), (None | Some _), (None | Some _) ->
           Error Wrong_members)
      | _ -> Error Wrong_members)
    else if String.equal event revoked_label
    then (
      match members with
      | [ ("credential_id", credential_id) ] ->
        (match Authz_body.string_value credential_id with
         | Some credential_id ->
           let* credential_id = credential_id_of credential_id in
           Ok (Revoked { credential_id })
         | None -> Error Wrong_members)
      | _ -> Error Wrong_members)
    else Error (Unknown_event event)
  | Authz_body.Object _ -> Error Wrong_members
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.List _ -> Error Not_an_object
;;
