(* See the interface. *)

open Authz_types

open Result.Syntax

type role =
  | Member
  | Admin
  | Player

(* [role_label] names every constructor, so the compiler stops at a new one.
   [roles] is what a label is read back through: a constructor that is missing
   from it is written and then read as [Unknown_role]. *)
let roles = [ Member; Admin; Player ]

let role_label = function
  | Member -> "member"
  | Admin -> "admin"
  | Player -> "player"
;;

let role_of_label label = List.find_opt (fun role -> String.equal (role_label role) label) roles

module Token_digest = struct
  type t = string

  let hex_length = Agent_core_sha256.digest_size * 2

  (* Keeps the digest of a token from being valid as a digest in any other
     protocol, the record hash of the log included. *)
  let domain = "masc-authz-invite-token-v1\n"

  let of_token token =
    Agent_core_sha256.hex (domain ^ token)
  ;;

  let is_lower_hex = function
    | '0' .. '9' | 'a' .. 'f' -> true
    | _ -> false
  ;;

  let of_hex s =
    if String.length s = hex_length && String.for_all is_lower_hex s then Some s else None
  ;;

  let to_hex t = t
  let equal = Eqaf.equal
end

type t =
  | Issued of
      { invite_id : Invite_id.t
      ; token_digest : Token_digest.t
      ; expires_at_ms : int
      ; role : role
      }
  | Issued_narrowed of
      { invite_id : Invite_id.t
      ; token_digest : Token_digest.t
      ; expires_at_ms : int
      ; permission_set_id : Permission_set_id.t
      }
  | Revoked of { invite_id : Invite_id.t }

let invite_id = function
  | Issued { invite_id; _ } | Issued_narrowed { invite_id; _ } | Revoked { invite_id } -> invite_id
;;

let issued_label = "issued"
let issued_narrowed_label = "issued_narrowed"
let revoked_label = "revoked"

(* The two issues differ in their label and in their last member, which says
   what the invitation gives. *)
let role_member = "role"
let permission_set_member = "permission_set_id"

let issue_body ~label ~invite_id ~token_digest ~expires_at_ms ~last:(name, gives) =
  let* event = Authz_body.string label in
  let* invite_id = Authz_body.string (Invite_id.to_string invite_id) in
  let* token_digest = Authz_body.string (Token_digest.to_hex token_digest) in
  let* expires_at_ms = Authz_body.int expires_at_ms in
  let* gives = Authz_body.string gives in
  Authz_body.object_
    [ "event", event
    ; "invite_id", invite_id
    ; "token_digest", token_digest
    ; "expires_at_ms", expires_at_ms
    ; name, gives
    ]
;;

let to_body = function
  | Issued { invite_id; token_digest; expires_at_ms; role } ->
    issue_body
      ~label:issued_label
      ~invite_id
      ~token_digest
      ~expires_at_ms
      ~last:(role_member, role_label role)
  | Issued_narrowed { invite_id; token_digest; expires_at_ms; permission_set_id } ->
    issue_body
      ~label:issued_narrowed_label
      ~invite_id
      ~token_digest
      ~expires_at_ms
      ~last:(permission_set_member, Permission_set_id.to_string permission_set_id)
  | Revoked { invite_id } ->
    let* event = Authz_body.string revoked_label in
    let* invite_id = Authz_body.string (Invite_id.to_string invite_id) in
    Authz_body.object_ [ "event", event; "invite_id", invite_id ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_invite_id of Authz_id.error
  | Invalid_token_digest
  | Unknown_role of string
  | Invalid_permission_set_id of Authz_id.error

let error_to_string = function
  | Not_an_object -> "the body of an invite record is an object"
  | Unknown_event label -> Printf.sprintf "%S is not an event of an invitation" label
  | Wrong_members ->
    "the body of an issued invitation has the members event, invite_id, token_digest, \
     expires_at_ms, and role, that of a narrowed one permission_set_id in the place of role, \
     and that of a revoked one event and invite_id, in this order, expires_at_ms a number and \
     the others strings"
  | Invalid_invite_id error ->
    Printf.sprintf "the invite id is not valid: %s" (Authz_id.error_to_string error)
  | Invalid_token_digest -> "the token digest is not 64 lowercase hex characters"
  | Unknown_role label -> Printf.sprintf "%S is not a role of an invitation" label
  | Invalid_permission_set_id error ->
    Printf.sprintf "the permission set id is not valid: %s" (Authz_id.error_to_string error)
;;

let invite_id_of text =
  Result.map_error (fun error -> Invalid_invite_id error) (Invite_id.of_string text)
;;

(* The members of an issue whose last one is named [last], read in order, so
   the first that is not valid is the error. The last one is still a text. *)
let issue_of members ~last =
  match members with
  | [ ("invite_id", invite_id)
    ; ("token_digest", token_digest)
    ; ("expires_at_ms", expires_at_ms)
    ; (name, gives)
    ]
    when String.equal name last ->
    (match
       ( Authz_body.string_value invite_id
       , Authz_body.string_value token_digest
       , Authz_body.int_value expires_at_ms
       , Authz_body.string_value gives )
     with
     | Some invite_id, Some token_digest, Some expires_at_ms, Some gives ->
       let* invite_id = invite_id_of invite_id in
       let* token_digest =
         match Token_digest.of_hex token_digest with
         | Some digest -> Ok digest
         | None -> Error Invalid_token_digest
       in
       Ok (invite_id, token_digest, expires_at_ms, gives)
     | (None | Some _), (None | Some _), (None | Some _), (None | Some _) -> Error Wrong_members)
  | _ -> Error Wrong_members
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event issued_label
    then (
      let* invite_id, token_digest, expires_at_ms, role = issue_of members ~last:role_member in
      match role_of_label role with
      | Some role -> Ok (Issued { invite_id; token_digest; expires_at_ms; role })
      | None -> Error (Unknown_role role))
    else if String.equal event issued_narrowed_label
    then (
      let* invite_id, token_digest, expires_at_ms, permission_set_id =
        issue_of members ~last:permission_set_member
      in
      match Permission_set_id.of_string permission_set_id with
      | Ok permission_set_id ->
        Ok (Issued_narrowed { invite_id; token_digest; expires_at_ms; permission_set_id })
      | Error error -> Error (Invalid_permission_set_id error))
    else if String.equal event revoked_label
    then (
      match members with
      | [ ("invite_id", invite_id) ] ->
        (match Authz_body.string_value invite_id with
         | Some invite_id ->
           let* invite_id = invite_id_of invite_id in
           Ok (Revoked { invite_id })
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
