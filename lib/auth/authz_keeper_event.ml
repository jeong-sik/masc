(* See the interface. *)

open Authz_types

let ( let* ) = Result.bind

type readers =
  | Owner_only
  | Shared_pool

let owner_only_label = "owner_only"
let shared_pool_label = "shared_pool"

let readers_to_string = function
  | Owner_only -> owner_only_label
  | Shared_pool -> shared_pool_label
;;

let readers_of_string label =
  if String.equal label owner_only_label
  then Some Owner_only
  else if String.equal label shared_pool_label
  then Some Shared_pool
  else None
;;

let equal_readers a b =
  match a, b with
  | Owner_only, Owner_only | Shared_pool, Shared_pool -> true
  | Owner_only, Shared_pool | Shared_pool, Owner_only -> false
;;

type t =
  | Made of
      { keeper_id : Keeper_id.t
      ; user_id : User_id.t
      ; engine_name : Engine_name.t
      ; policy_id : Policy_id.t
      ; turn_scope : Authorization_scope.t
      }
  | Assigned of
      { keeper_id : Keeper_id.t
      ; runtime_id : Runtime_id.t
      }
  | Readers_set of
      { keeper_id : Keeper_id.t
      ; readers : readers
      }
  | Operator_registered of Engine_name.t

let equal a b =
  match a, b with
  | Made a, Made b ->
    Keeper_id.equal a.keeper_id b.keeper_id
    && User_id.equal a.user_id b.user_id
    && Engine_name.equal a.engine_name b.engine_name
    && Policy_id.equal a.policy_id b.policy_id
    && Authorization_scope.equal a.turn_scope b.turn_scope
  | Assigned a, Assigned b ->
    Keeper_id.equal a.keeper_id b.keeper_id && Runtime_id.equal a.runtime_id b.runtime_id
  | Readers_set a, Readers_set b ->
    Keeper_id.equal a.keeper_id b.keeper_id && equal_readers a.readers b.readers
  | Operator_registered a, Operator_registered b -> Engine_name.equal a b
  | (Made _ | Assigned _ | Readers_set _), Operator_registered _
  | Operator_registered _, (Made _ | Assigned _ | Readers_set _)
  | Made _, (Assigned _ | Readers_set _)
  | Assigned _, (Made _ | Readers_set _)
  | Readers_set _, (Made _ | Assigned _) -> false
;;

let record_kind = function
  | Made _ | Assigned _ | Readers_set _ -> Authz_record.Kind.Keeper
  | Operator_registered _ -> Authz_record.Kind.Operator_keeper
;;

let made_label = "made"
let assigned_label = "assigned"
let readers_set_label = "readers_set"
let operator_registered_label = "operator_registered"

let to_body = function
  | Made { keeper_id; user_id; engine_name; policy_id; turn_scope } ->
    let* event = Authz_body.string made_label in
    let* keeper_id = Authz_body.string (Keeper_id.to_string keeper_id) in
    let* user_id = Authz_body.string (User_id.to_string user_id) in
    let* engine_name = Authz_body.string (Engine_name.to_string engine_name) in
    let* policy_id = Authz_body.string (Policy_id.to_string policy_id) in
    let* turn_scope = Authz_scope_body.to_body turn_scope in
    Authz_body.object_
      [ "event", event
      ; "keeper_id", keeper_id
      ; "user_id", user_id
      ; "engine_name", engine_name
      ; "policy_id", policy_id
      ; "turn_scope", turn_scope
      ]
  | Assigned { keeper_id; runtime_id } ->
    let* event = Authz_body.string assigned_label in
    let* keeper_id = Authz_body.string (Keeper_id.to_string keeper_id) in
    let* runtime_id = Authz_body.string (Runtime_id.to_string runtime_id) in
    Authz_body.object_ [ "event", event; "keeper_id", keeper_id; "runtime_id", runtime_id ]
  | Readers_set { keeper_id; readers } ->
    let* event = Authz_body.string readers_set_label in
    let* keeper_id = Authz_body.string (Keeper_id.to_string keeper_id) in
    let* readers = Authz_body.string (readers_to_string readers) in
    Authz_body.object_ [ "event", event; "keeper_id", keeper_id; "readers", readers ]
  | Operator_registered engine_name ->
    let* event = Authz_body.string operator_registered_label in
    let* engine_name = Authz_body.string (Engine_name.to_string engine_name) in
    Authz_body.object_ [ "event", event; "engine_name", engine_name ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Wrong_record_kind
  | Invalid_keeper_id of Authz_id.error
  | Invalid_user_id of Authz_id.error
  | Invalid_engine_name of Authz_id.error
  | Invalid_runtime_id of Authz_id.error
  | Invalid_policy_id of Authz_id.error
  | Invalid_turn_scope of Authz_scope_body.error
  | Invalid_readers of string

let error_to_string = function
  | Not_an_object -> "the body of a Keeper record is an object"
  | Unknown_event label -> Printf.sprintf "%S is not an event of a Keeper" label
  | Wrong_members ->
    "the body of a Keeper record has the members event, keeper_id, user_id, engine_name, \
     policy_id and turn_scope (made), event, keeper_id and runtime_id (assigned), \
     event, keeper_id and readers (readers_set), or \
     event and engine_name (operator_registered), in \
     this order, turn_scope a scope and the others strings"
  | Wrong_record_kind -> "the Keeper event does not match the record kind"
  | Invalid_keeper_id error -> "the Keeper id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_user_id error -> "the user id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_engine_name error -> "the engine name is not valid: " ^ Authz_id.error_to_string error
  | Invalid_runtime_id error -> "the Runtime id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_policy_id error -> "the policy id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_turn_scope error ->
    "the scope of the Keeper's turns is not valid: " ^ Authz_scope_body.error_to_string error
  | Invalid_readers label ->
    Printf.sprintf "%S is not who reads a Keeper: owner_only or shared_pool" label
;;

let keeper_id_of value =
  Result.map_error (fun error -> Invalid_keeper_id error) (Keeper_id.of_string value)
;;

let engine_name_of value =
  Result.map_error (fun error -> Invalid_engine_name error) (Engine_name.of_string value)
;;

let made_of ~keeper_id ~user_id ~engine_name ~policy_id ~turn_scope =
  let* keeper_id = keeper_id_of keeper_id in
  let* user_id =
    Result.map_error (fun error -> Invalid_user_id error) (User_id.of_string user_id)
  in
  let* engine_name = engine_name_of engine_name in
  let* policy_id =
    Result.map_error (fun error -> Invalid_policy_id error) (Policy_id.of_string policy_id)
  in
  let* turn_scope =
    Result.map_error (fun error -> Invalid_turn_scope error) (Authz_scope_body.of_body turn_scope)
  in
  Ok (Made { keeper_id; user_id; engine_name; policy_id; turn_scope })
;;

let assigned_of ~keeper_id ~runtime_id =
  let* keeper_id = keeper_id_of keeper_id in
  let* runtime_id =
    Result.map_error (fun error -> Invalid_runtime_id error) (Runtime_id.of_string runtime_id)
  in
  Ok (Assigned { keeper_id; runtime_id })
;;

let readers_set_of ~keeper_id ~readers =
  let* keeper_id = keeper_id_of keeper_id in
  match readers_of_string readers with
  | Some readers -> Ok (Readers_set { keeper_id; readers })
  | None -> Error (Invalid_readers readers)
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event made_label
    then (
      match members with
      | [ ("keeper_id", keeper_id)
        ; ("user_id", user_id)
        ; ("engine_name", engine_name)
        ; ("policy_id", policy_id)
        ; ("turn_scope", turn_scope)
        ] ->
        (match
           ( Authz_body.string_value keeper_id
           , Authz_body.string_value user_id
           , Authz_body.string_value engine_name
           , Authz_body.string_value policy_id )
         with
         | Some keeper_id, Some user_id, Some engine_name, Some policy_id ->
           made_of ~keeper_id ~user_id ~engine_name ~policy_id ~turn_scope
         | (None | Some _), (None | Some _), (None | Some _), (None | Some _) ->
           Error Wrong_members)
      | _ -> Error Wrong_members)
    else if String.equal event assigned_label
    then (
      match members with
      | [ ("keeper_id", keeper_id); ("runtime_id", runtime_id) ] ->
        (match Authz_body.string_value keeper_id, Authz_body.string_value runtime_id with
         | Some keeper_id, Some runtime_id -> assigned_of ~keeper_id ~runtime_id
         | (None | Some _), (None | Some _) -> Error Wrong_members)
      | _ -> Error Wrong_members)
    else if String.equal event readers_set_label
    then (
      match members with
      | [ ("keeper_id", keeper_id); ("readers", readers) ] ->
        (match Authz_body.string_value keeper_id, Authz_body.string_value readers with
         | Some keeper_id, Some readers -> readers_set_of ~keeper_id ~readers
         | (None | Some _), (None | Some _) -> Error Wrong_members)
      | _ -> Error Wrong_members)
    else if String.equal event operator_registered_label
    then (
      match members with
      | [ ("engine_name", value) ] ->
        (match Authz_body.string_value value with
         | Some name -> Result.map (fun name -> Operator_registered name) (engine_name_of name)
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
