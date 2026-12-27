(* See the interface. *)

open Authz_types

open Result.Syntax

type t =
  | Registered of
      { registration_id : Registration_id.t
      ; identity : Authz_external_identity.t
      }
  | Registered_narrowed of
      { registration_id : Registration_id.t
      ; identity : Authz_external_identity.t
      ; permission_set_id : Permission_set_id.t
      }
  | Removed of { registration_id : Registration_id.t }

let registration_id = function
  | Registered { registration_id; _ }
  | Registered_narrowed { registration_id; _ }
  | Removed { registration_id } -> registration_id
;;

let registered_label = "registered"
let registered_narrowed_label = "registered_narrowed"
let removed_label = "removed"

let to_body = function
  | Registered { registration_id; identity } ->
    let* event = Authz_body.string registered_label in
    let* registration_id = Authz_body.string (Registration_id.to_string registration_id) in
    let* identity = Authz_external_identity.to_body identity in
    Authz_body.object_
      [ "event", event; "registration_id", registration_id; "identity", identity ]
  | Registered_narrowed { registration_id; identity; permission_set_id } ->
    let* event = Authz_body.string registered_narrowed_label in
    let* registration_id = Authz_body.string (Registration_id.to_string registration_id) in
    let* identity = Authz_external_identity.to_body identity in
    let* permission_set_id = Authz_body.string (Permission_set_id.to_string permission_set_id) in
    Authz_body.object_
      [ "event", event
      ; "registration_id", registration_id
      ; "identity", identity
      ; "permission_set_id", permission_set_id
      ]
  | Removed { registration_id } ->
    let* event = Authz_body.string removed_label in
    let* registration_id = Authz_body.string (Registration_id.to_string registration_id) in
    Authz_body.object_ [ "event", event; "registration_id", registration_id ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_registration_id of Authz_id.error
  | Invalid_identity of Authz_external_identity.body_error
  | Invalid_permission_set_id of Authz_id.error

let error_to_string = function
  | Not_an_object -> "the body of an allowlist record is an object"
  | Unknown_event label -> Printf.sprintf "%S is not an event of the allowlist" label
  | Wrong_members ->
    "the body of a registration has the members event, registration_id, and identity, that \
     of a narrowed one also permission_set_id, and that of a removal event and \
     registration_id, in this order, identity an object and the others strings"
  | Invalid_registration_id error ->
    Printf.sprintf "the registration id is not valid: %s" (Authz_id.error_to_string error)
  | Invalid_identity error ->
    "the identity is not valid: " ^ Authz_external_identity.body_error_to_string error
  | Invalid_permission_set_id error ->
    Printf.sprintf "the permission set id is not valid: %s" (Authz_id.error_to_string error)
;;

let registration_id_of text =
  Result.map_error (fun error -> Invalid_registration_id error) (Registration_id.of_string text)
;;

(* The identity member is read only when it is an object, so a member of
   another type is [Wrong_members], as in the body of an admission. *)
let object_member = function
  | Authz_body.Object _ as member -> Some member
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.List _ -> None
;;

(* The two members that both registrations begin with, read in order. *)
let entry_of ~registration_id ~identity =
  match Authz_body.string_value registration_id, object_member identity with
  | Some registration_id, Some identity ->
    let* registration_id = registration_id_of registration_id in
    let* identity =
      Result.map_error (fun error -> Invalid_identity error) (Authz_external_identity.of_body identity)
    in
    Ok (registration_id, identity)
  | (None | Some _), (None | Some _) -> Error Wrong_members
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event registered_label
    then (
      match members with
      | [ ("registration_id", registration_id); ("identity", identity) ] ->
        let* registration_id, identity = entry_of ~registration_id ~identity in
        Ok (Registered { registration_id; identity })
      | _ -> Error Wrong_members)
    else if String.equal event registered_narrowed_label
    then (
      match members with
      | [ ("registration_id", registration_id)
        ; ("identity", identity)
        ; ("permission_set_id", permission_set_id)
        ] ->
        (match Authz_body.string_value permission_set_id with
         | Some permission_set_id ->
           let* registration_id, identity = entry_of ~registration_id ~identity in
           let* permission_set_id =
             Result.map_error
               (fun error -> Invalid_permission_set_id error)
               (Permission_set_id.of_string permission_set_id)
           in
           Ok (Registered_narrowed { registration_id; identity; permission_set_id })
         | None -> Error Wrong_members)
      | _ -> Error Wrong_members)
    else if String.equal event removed_label
    then (
      match members with
      | [ ("registration_id", registration_id) ] ->
        (match Authz_body.string_value registration_id with
         | Some registration_id ->
           let* registration_id = registration_id_of registration_id in
           Ok (Removed { registration_id })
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
