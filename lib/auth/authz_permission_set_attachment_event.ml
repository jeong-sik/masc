(* See the interface. *)

open Authz_types

let ( let* ) = Result.bind

type t =
  | Attached of
      { user_id : User_id.t
      ; permission_set_id : Permission_set_id.t
      }
  | Detached of { user_id : User_id.t }

let user_id = function
  | Attached { user_id; _ } | Detached { user_id } -> user_id
;;

let equal a b =
  match a, b with
  | Attached a, Attached b ->
    User_id.equal a.user_id b.user_id
    && Permission_set_id.equal a.permission_set_id b.permission_set_id
  | Detached a, Detached b -> User_id.equal a.user_id b.user_id
  | Attached _, Detached _ | Detached _, Attached _ -> false
;;

let attached_label = "attached"
let detached_label = "detached"

let to_body = function
  | Attached { user_id; permission_set_id } ->
    let* event = Authz_body.string attached_label in
    let* user_id = Authz_body.string (User_id.to_string user_id) in
    let* permission_set_id = Authz_body.string (Permission_set_id.to_string permission_set_id) in
    Authz_body.object_
      [ "event", event; "user_id", user_id; "permission_set_id", permission_set_id ]
  | Detached { user_id } ->
    let* event = Authz_body.string detached_label in
    let* user_id = Authz_body.string (User_id.to_string user_id) in
    Authz_body.object_ [ "event", event; "user_id", user_id ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_user_id of Authz_id.error
  | Invalid_permission_set_id of Authz_id.error

let error_to_string = function
  | Not_an_object -> "the body of a permission set attachment record is an object"
  | Unknown_event label ->
    Printf.sprintf "%S is not an event of a permission set attachment" label
  | Wrong_members ->
    "the body of an attachment has the members event, user_id, and permission_set_id, and \
     that of a detachment event and user_id, in this order, every one a string"
  | Invalid_user_id error -> "the user id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_permission_set_id error ->
    "the permission set id is not valid: " ^ Authz_id.error_to_string error
;;

let user_id_of text =
  Result.map_error (fun error -> Invalid_user_id error) (User_id.of_string text)
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event attached_label
    then (
      match members with
      | [ ("user_id", user_id); ("permission_set_id", permission_set_id) ] ->
        (match Authz_body.string_value user_id, Authz_body.string_value permission_set_id with
         | Some user_id, Some permission_set_id ->
           let* user_id = user_id_of user_id in
           let* permission_set_id =
             Result.map_error
               (fun error -> Invalid_permission_set_id error)
               (Permission_set_id.of_string permission_set_id)
           in
           Ok (Attached { user_id; permission_set_id })
         | (None | Some _), (None | Some _) -> Error Wrong_members)
      | _ -> Error Wrong_members)
    else if String.equal event detached_label
    then (
      match members with
      | [ ("user_id", user_id) ] ->
        (match Authz_body.string_value user_id with
         | Some user_id ->
           let* user_id = user_id_of user_id in
           Ok (Detached { user_id })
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
