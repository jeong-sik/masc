(* See the interface. *)

open Authz_types

let ( let* ) = Result.bind

type t =
  | Delegated_granted of
      { grant_id : Grant_id.t
      ; runtime_id : Runtime_id.t
      ; grantee : User_id.t
      ; allowed_effects : Effect.Set.t
      ; expires_at_ms : int option
      }

let equal (Delegated_granted a) (Delegated_granted b) =
  Grant_id.equal a.grant_id b.grant_id
  && Runtime_id.equal a.runtime_id b.runtime_id
  && User_id.equal a.grantee b.grantee
  && Effect.Set.equal a.allowed_effects b.allowed_effects
  && Option.equal Int.equal a.expires_at_ms b.expires_at_ms
;;

let delegated_granted_label = "delegated_granted"

let to_body
      (Delegated_granted { grant_id; runtime_id; grantee; allowed_effects; expires_at_ms })
  =
  let* event = Authz_body.string delegated_granted_label in
  let* grant_id = Authz_body.string (Grant_id.to_string grant_id) in
  let* runtime_id = Authz_body.string (Runtime_id.to_string runtime_id) in
  let* grantee = Authz_body.string (User_id.to_string grantee) in
  let* allowed_effects = Authz_scope_body.effect_set_to_body allowed_effects in
  let* expires_at_ms =
    match expires_at_ms with
    | Some at_ms -> Authz_body.int at_ms
    | None -> Ok Authz_body.null
  in
  Authz_body.object_
    [ "event", event
    ; "grant_id", grant_id
    ; "runtime_id", runtime_id
    ; "grantee", grantee
    ; "allowed_effects", allowed_effects
    ; "expires_at_ms", expires_at_ms
    ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_grant_id of Authz_id.error
  | Invalid_runtime_id of Authz_id.error
  | Invalid_grantee of Authz_id.error
  | Invalid_effects of Authz_scope_body.error
  | Empty_effects

let error_to_string = function
  | Not_an_object -> "the body of a Runtime grant record is an object"
  | Unknown_event label -> Printf.sprintf "%S is not an event of a Runtime grant" label
  | Wrong_members ->
    "the body of a delegated Runtime grant has the members event, grant_id, runtime_id, \
     grantee, allowed_effects, and expires_at_ms, in this order, allowed_effects a list of \
     effects, expires_at_ms an integer or null, and the others strings"
  | Invalid_grant_id error -> "the grant id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_runtime_id error -> "the Runtime id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_grantee error -> "the grantee user id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_effects error ->
    "the allowed effects of the grant are not valid: " ^ Authz_scope_body.error_to_string error
  | Empty_effects -> "a delegated Runtime grant must allow at least one effect"
;;

type expiry_member =
  | Expires of int
  | Never
  | Not_an_expiry

let expiry_member = function
  | Authz_body.Int at_ms -> Expires at_ms
  | Authz_body.Null -> Never
  | Authz_body.Bool _ | Authz_body.String _ | Authz_body.List _ | Authz_body.Object _ ->
    Not_an_expiry
;;

let delegated_of ~grant_id ~runtime_id ~grantee ~allowed_effects ~expires_at_ms =
  let* grant_id =
    Result.map_error (fun error -> Invalid_grant_id error) (Grant_id.of_string grant_id)
  in
  let* runtime_id =
    Result.map_error (fun error -> Invalid_runtime_id error) (Runtime_id.of_string runtime_id)
  in
  let* grantee =
    Result.map_error (fun error -> Invalid_grantee error) (User_id.of_string grantee)
  in
  let* allowed_effects =
    Result.map_error
      (fun error -> Invalid_effects error)
      (Authz_scope_body.effect_set_of_body allowed_effects)
  in
  if Effect.Set.is_empty allowed_effects
  then Error Empty_effects
  else
    Ok
      (Delegated_granted
         { grant_id; runtime_id; grantee; allowed_effects; expires_at_ms })
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event delegated_granted_label
    then (
      match members with
      | [ ("grant_id", grant_id)
        ; ("runtime_id", runtime_id)
        ; ("grantee", grantee)
        ; ("allowed_effects", allowed_effects)
        ; ("expires_at_ms", expiry)
        ] ->
        (match
           ( Authz_body.string_value grant_id
           , Authz_body.string_value runtime_id
           , Authz_body.string_value grantee
           , expiry_member expiry )
         with
         | Some grant_id, Some runtime_id, Some grantee, Expires at_ms ->
           delegated_of
             ~grant_id
             ~runtime_id
             ~grantee
             ~allowed_effects
             ~expires_at_ms:(Some at_ms)
         | Some grant_id, Some runtime_id, Some grantee, Never ->
           delegated_of ~grant_id ~runtime_id ~grantee ~allowed_effects ~expires_at_ms:None
         | ( (None | Some _)
           , (None | Some _)
           , (None | Some _)
           , (Expires _ | Never | Not_an_expiry) ) -> Error Wrong_members)
      | _ -> Error Wrong_members)
    else Error (Unknown_event event)
  | Authz_body.Object _ -> Error Wrong_members
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.List _ -> Error Not_an_object
;;
