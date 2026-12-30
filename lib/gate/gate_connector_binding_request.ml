module Binding = Channel_gate_discord_binding

type bind_target =
  | Shared_channel of string
  | Discord_row of
      { target : Binding.target
      ; stance : Binding.stance
      }

type bind =
  { target : bind_target
  ; keeper_name : string
  }

type unbind_target =
  | Shared_channel_id of string
  | Discord_target of Binding.target

type unbind =
  { subject : unbind_target
  ; expected_keeper_name : string option
  }

open Result.Syntax

let object_fields = function
  | `Assoc fields ->
    let* () =
      Json_decode_fields.object_members ~context:"connector binding" ~required:[]
        ~optional:[ "channel_id"; "target_kind"; "target_id"; "keeper_name"; "trigger"; "unmentioned" ]
        fields
    in
    Ok fields
  | _ -> Error "body must be a JSON object"
;;

(* A string field; [null] and a blank string read as absent. *)
let string_field fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`String value) ->
    let value = String.trim value in
    Ok (if String.equal value "" then None else Some value)
  | Some _ -> Error (name ^ " must be a string")
;;

(* What a connector's body may name besides [channel_id] and [keeper_name]. *)
type body_shape =
  | Channel_only
  | Discord_body

let body_shape connector_id =
  if String.equal connector_id Channel_gate_discord_state.connector_id
  then Discord_body
  else Channel_only
;;

(* A field the connector does not read is refused by name, whatever its
   value. [trigger] and [unmentioned] are Discord's stance. *)
let refuse_unread_fields ~connector_id ~shape fields =
  let unread =
    match shape with
    | Discord_body -> []
    | Channel_only -> [ "target_kind"; "target_id"; "trigger"; "unmentioned" ]
  in
  match List.find_opt (fun name -> List.mem_assoc name fields) unread with
  | Some name -> Error (name ^ " is not read by the " ^ connector_id ^ " connector")
  | None -> Ok ()
;;

(* [channel_id], or [target_kind] with [target_id]; never both and never half. *)
let target_of_fields ~channel ~of_kind fields =
  let* () =
    if List.mem_assoc "channel_id" fields
       && (List.mem_assoc "target_kind" fields || List.mem_assoc "target_id" fields)
    then Error "channel_id cannot be combined with target_kind"
    else Ok ()
  in
  let* channel_id = string_field fields "channel_id" in
  let* kind = string_field fields "target_kind" in
  let* id = string_field fields "target_id" in
  match kind, id, channel_id with
  | None, None, None -> Error "channel_id is required"
  | None, None, Some channel_id -> Ok (channel channel_id)
  | None, Some _, _ -> Error "target_kind is required with target_id"
  | Some _, _, Some _ -> Error "channel_id cannot be combined with target_kind"
  | Some _, None, None -> Error "target_id is required"
  | Some kind, Some id, None -> of_kind ~kind ~id
;;

let discord_target =
  target_of_fields
    ~channel:(fun id -> Binding.Channel id)
    ~of_kind:(fun ~kind ~id ->
      match kind with
      | "channel" -> Ok (Binding.Channel id)
      | "server" -> Ok (Binding.Server id)
      | _ -> Error "target_kind must be channel or server")
;;

let stance_of_fields fields =
  let* trigger = string_field fields "trigger" in
  let* unmentioned = string_field fields "unmentioned" in
  let* trigger =
    match trigger with
    | None -> Ok None
    | Some value ->
      (match Discord_gateway_state.parse_trigger_policy value with
       | Ok policy -> Ok (Some policy)
       | Error detail -> Error ("trigger: " ^ detail))
  in
  let* unmentioned =
    match unmentioned with
    | None -> Ok Binding.default_stance.unmentioned
    | Some value ->
      (match Binding.unmentioned_of_string value with
       | Some unmentioned -> Ok unmentioned
       | None -> Error "unmentioned must be ignore, passive or wake")
  in
  Ok { Binding.trigger; unmentioned }
;;

let keeper_name_of fields =
  let* keeper_name = string_field fields "keeper_name" in
  match keeper_name with
  | Some keeper_name -> Ok keeper_name
  | None -> Error "keeper_name is required"
;;

let parse_bind ~connector_id json =
  let* fields = object_fields json in
  let shape = body_shape connector_id in
  let* () = refuse_unread_fields ~connector_id ~shape fields in
  match shape with
  | Discord_body ->
    let* target = discord_target fields in
    let* () = Binding.validate_bind_target target in
    let* stance = stance_of_fields fields in
    let* keeper_name = keeper_name_of fields in
    Ok { target = Discord_row { target; stance }; keeper_name }
  | Channel_only ->
    let* channel_id = string_field fields "channel_id" in
    (match channel_id with
     | None -> Error "channel_id is required"
     | Some channel_id ->
       let* keeper_name = keeper_name_of fields in
       Ok { target = Shared_channel channel_id; keeper_name })
;;

let parse_unbind ~connector_id json =
  let* fields = object_fields json in
  let shape = body_shape connector_id in
  let* () =
    match List.find_opt (fun name -> List.mem_assoc name fields) [ "trigger"; "unmentioned" ] with
    | Some name -> Error (name ^ " is not part of an unbind")
    | None -> Ok ()
  in
  let* () = refuse_unread_fields ~connector_id ~shape fields in
  let* expected_keeper_name =
    if List.mem_assoc "keeper_name" fields then Result.map Option.some (keeper_name_of fields)
    else Ok None
  in
  match shape with
  | Discord_body ->
    let* target = discord_target fields in
    Ok { subject = Discord_target target; expected_keeper_name }
  | Channel_only ->
    let* channel_id = string_field fields "channel_id" in
    (match channel_id with
     | None -> Error "channel_id is required"
     | Some channel_id -> Ok { subject = Shared_channel_id channel_id; expected_keeper_name })
;;

type operation = Bind of bind | Unbind of unbind

let with_committed_change ~connector_id operation status =
  let text = function None -> `Null | Some value -> `String value in
  let discord target = Binding.target_kind target, Binding.target_id target in
  let action, (kind, id), keeper_name, stance =
    match operation with
    | Bind { target; keeper_name } ->
        let subject, stance =
          match target with
          | Shared_channel id -> ("channel", id), []
          | Discord_row { target; stance } ->
              discord target,
              [ "trigger", text (Option.map Discord_gateway_state.trigger_policy_to_string stance.trigger)
              ; "unmentioned", `String (Binding.unmentioned_to_string stance.unmentioned) ]
        in
        "bind", subject, Some keeper_name, stance
    | Unbind { subject; expected_keeper_name } ->
        let target =
          match subject with
          | Shared_channel_id id -> "channel", id
          | Discord_target target -> discord target
        in
        "unbind", target, expected_keeper_name, []
  in
  let change = `Assoc
    ([ "state", `String "committed"; "action", `String action; "connector", `String connector_id
     ; "target_kind", `String kind; "target_id", `String id; "keeper_name", text keeper_name ]
     @ stance)
  in
  match status with
  | `Assoc fields -> `Assoc (("binding_change", change) :: fields)
  | `Null | `Int _ | `Intlit _ | `Float _ | `Bool _ | `String _ | `List _ ->
      `Assoc [ "binding_change", change ]
;;
