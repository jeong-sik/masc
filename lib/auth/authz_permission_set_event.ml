(* See the interface. *)

open Authz_types

let ( let* ) = Result.bind

module Name = struct
  type t = string

  type error =
    | Empty
    | Untrimmed
    | Control_character of { index : int }

  let error_to_string = function
    | Empty -> "the name is empty"
    | Untrimmed -> "the name starts or ends with white space"
    | Control_character { index } ->
      Printf.sprintf "the name holds a control character at byte %d" index
  ;;

  let is_control byte = Char.code byte < 0x20 || Char.code byte = 0x7f

  let first_control text =
    let rec from index =
      if index >= String.length text
      then None
      else if is_control text.[index]
      then Some index
      else from (index + 1)
    in
    from 0
  ;;

  let of_string text =
    if String.equal text ""
    then Error Empty
    else if not (String.equal text (String.trim text))
    then Error Untrimmed
    else (
      match first_control text with
      | Some index -> Error (Control_character { index })
      | None -> Ok text)
  ;;

  let to_string name = name
  let equal = String.equal
end

let permission_equal a b =
  String.equal (Masc_domain.permission_to_string a) (Masc_domain.permission_to_string b)
;;

module Permissions = struct
  type t = Masc_domain.permission list

  let of_list permissions =
    List.filter
      (fun permission -> List.exists (permission_equal permission) permissions)
      Masc_domain.all_of_permission
  ;;

  let to_list permissions = permissions
  let mem permission permissions = List.exists (permission_equal permission) permissions
  let equal = List.equal permission_equal
end

type scope =
  { runtimes : Runtime_scope.t
  ; allowed_effects : Effect_scope.t
  }

let scope_equal a b =
  Runtime_scope.equal a.runtimes b.runtimes
  && Effect_scope.equal a.allowed_effects b.allowed_effects
;;

let authorization_scope { runtimes; allowed_effects } =
  { Authorization_scope.runtimes; channels = Channel_scope.all; allowed_effects }
;;

type definition =
  { name : Name.t
  ; permissions : Permissions.t
  ; scope : scope
  }

let definition_equal a b =
  Name.equal a.name b.name
  && Permissions.equal a.permissions b.permissions
  && scope_equal a.scope b.scope
;;

type t =
  | Created of
      { permission_set_id : Permission_set_id.t
      ; definition : definition
      }
  | Revised of
      { permission_set_id : Permission_set_id.t
      ; definition : definition
      }
  | Deleted of { permission_set_id : Permission_set_id.t }

let permission_set_id = function
  | Created { permission_set_id; _ }
  | Revised { permission_set_id; _ }
  | Deleted { permission_set_id } -> permission_set_id
;;

let equal a b =
  match a, b with
  | ( Created { permission_set_id = id_a; definition = definition_a }
    , Created { permission_set_id = id_b; definition = definition_b } )
  | ( Revised { permission_set_id = id_a; definition = definition_a }
    , Revised { permission_set_id = id_b; definition = definition_b } ) ->
    Permission_set_id.equal id_a id_b && definition_equal definition_a definition_b
  | Deleted a, Deleted b -> Permission_set_id.equal a.permission_set_id b.permission_set_id
  | Created _, (Revised _ | Deleted _)
  | Revised _, (Created _ | Deleted _)
  | Deleted _, (Created _ | Revised _) -> false
;;

let created_label = "created"
let revised_label = "revised"
let deleted_label = "deleted"

let definition_members ~event ~permission_set_id { name; permissions; scope } =
  let* event = Authz_body.string event in
  let* permission_set_id = Authz_body.string (Permission_set_id.to_string permission_set_id) in
  let* name = Authz_body.string (Name.to_string name) in
  let* labels =
    List.fold_right
      (fun permission rest ->
        let* rest = rest in
        let* label = Authz_body.string (Masc_domain.permission_to_string permission) in
        Ok (label :: rest))
      (Permissions.to_list permissions)
      (Ok [])
  in
  let* scope = Authz_scope_body.to_body (authorization_scope scope) in
  Authz_body.object_
    [ "event", event
    ; "permission_set_id", permission_set_id
    ; "name", name
    ; "permissions", Authz_body.list labels
    ; "scope", scope
    ]
;;

let to_body = function
  | Created { permission_set_id; definition } ->
    definition_members ~event:created_label ~permission_set_id definition
  | Revised { permission_set_id; definition } ->
    definition_members ~event:revised_label ~permission_set_id definition
  | Deleted { permission_set_id } ->
    let* event = Authz_body.string deleted_label in
    let* permission_set_id = Authz_body.string (Permission_set_id.to_string permission_set_id) in
    Authz_body.object_ [ "event", event; "permission_set_id", permission_set_id ]
;;

type error =
  | Not_an_object
  | Unknown_event of string
  | Wrong_members
  | Invalid_permission_set_id of Authz_id.error
  | Invalid_name of Name.error
  | Unknown_permission of string
  | Permissions_out_of_order
  | Invalid_scope of Authz_scope_body.error
  | Channels_not_all

let error_to_string = function
  | Not_an_object -> "the body of a permission set record is an object"
  | Unknown_event label -> Printf.sprintf "%S is not an event of a permission set" label
  | Wrong_members ->
    "the body of a created or revised permission set has the members event, \
     permission_set_id, name, permissions, and scope, and that of a deleted one event \
     and permission_set_id, in this order, permissions a list, scope an object and the \
     others strings"
  | Invalid_permission_set_id error ->
    "the permission set id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_name error -> "the name is not valid: " ^ Name.error_to_string error
  | Unknown_permission label -> Printf.sprintf "%S is not a permission" label
  | Permissions_out_of_order ->
    "the permissions repeat or are not in the canonical order of the permissions"
  | Invalid_scope error -> "the scope is not valid: " ^ Authz_scope_body.error_to_string error
  | Channels_not_all -> "the scope of a permission set keeps every channel"
;;

let permission_set_id_of text =
  Result.map_error
    (fun error -> Invalid_permission_set_id error)
    (Permission_set_id.of_string text)
;;

let is_object = function
  | Authz_body.Object _ -> true
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.List _ -> false
;;

let permission_labels = function
  | Authz_body.List items ->
    List.fold_right
      (fun item rest ->
        match rest, Authz_body.string_value item with
        | Some rest, Some label -> Some (label :: rest)
        | (None | Some _), (None | Some _) -> None)
      items
      (Some [])
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.Object _ -> None
;;

let permissions_of labels =
  let* permissions =
    List.fold_right
      (fun label rest ->
        let* rest = rest in
        match Masc_domain.permission_of_string label with
        | Some permission -> Ok (permission :: rest)
        | None -> Error (Unknown_permission label))
      labels
      (Ok [])
  in
  let canonical = Permissions.of_list permissions in
  if List.equal permission_equal (Permissions.to_list canonical) permissions
  then Ok canonical
  else Error Permissions_out_of_order
;;

let scope_of body =
  let* scope =
    Result.map_error (fun error -> Invalid_scope error) (Authz_scope_body.of_body body)
  in
  match scope.Authorization_scope.channels with
  | Channel_scope.All ->
    Ok
      { runtimes = scope.Authorization_scope.runtimes
      ; allowed_effects = scope.Authorization_scope.allowed_effects
      }
  | Channel_scope.Empty | Channel_scope.Only _ -> Error Channels_not_all
;;

let definition_of ~name ~labels ~scope =
  let* name = Result.map_error (fun error -> Invalid_name error) (Name.of_string name) in
  let* permissions = permissions_of labels in
  let* scope = scope_of scope in
  Ok { name; permissions; scope }
;;

let read_definition members =
  match members with
  | [ ("permission_set_id", permission_set_id)
    ; ("name", name)
    ; ("permissions", permissions)
    ; ("scope", scope)
    ] ->
    (match
       ( Authz_body.string_value permission_set_id
       , Authz_body.string_value name
       , permission_labels permissions
       , is_object scope )
     with
     | Some permission_set_id, Some name, Some labels, true ->
       let* permission_set_id = permission_set_id_of permission_set_id in
       let* definition = definition_of ~name ~labels ~scope in
       Ok (permission_set_id, definition)
     | (None | Some _), (None | Some _), (None | Some _), (true | false) -> Error Wrong_members)
  | _ -> Error Wrong_members
;;

let of_body (body : Authz_body.t) =
  match body with
  | Authz_body.Object (("event", Authz_body.String event) :: members) ->
    if String.equal event created_label
    then (
      let* permission_set_id, definition = read_definition members in
      Ok (Created { permission_set_id; definition }))
    else if String.equal event revised_label
    then (
      let* permission_set_id, definition = read_definition members in
      Ok (Revised { permission_set_id; definition }))
    else if String.equal event deleted_label
    then (
      match members with
      | [ ("permission_set_id", permission_set_id) ] ->
        (match Authz_body.string_value permission_set_id with
         | Some permission_set_id ->
           let* permission_set_id = permission_set_id_of permission_set_id in
           Ok (Deleted { permission_set_id })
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
