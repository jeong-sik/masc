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

let ( let* ) = Result.bind

let object_fields = function
  | `Assoc fields -> Ok fields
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

let is_discord connector_id =
  String.equal connector_id Channel_gate_discord_state.connector_id
;;

(* The fields only Discord reads. Another connector that is given one by name
   refuses it, whatever the value. *)
let refuse_outside_discord ~connector_id ~names fields =
  match List.find_opt (fun name -> List.mem_assoc name fields) names with
  | Some name when not (is_discord connector_id) ->
    Error (name ^ " is only supported by the discord connector")
  | Some _ | None -> Ok ()
;;

let target_of_kind ~kind ~id =
  match kind with
  | "channel" -> Ok (Binding.Channel id)
  | "server" -> Ok (Binding.Server id)
  | _ -> Error "target_kind must be channel or server"
;;

(* [channel_id], or [target_kind] with [target_id]; never both and never half. *)
let discord_target fields =
  let* channel_id = string_field fields "channel_id" in
  let* kind = string_field fields "target_kind" in
  let* id = string_field fields "target_id" in
  match kind, id, channel_id with
  | None, None, None -> Error "channel_id is required"
  | None, None, Some channel_id -> Ok (Binding.Channel channel_id)
  | None, Some _, _ -> Error "target_kind is required with target_id"
  | Some _, _, Some _ -> Error "channel_id cannot be combined with target_kind"
  | Some _, None, None -> Error "target_id is required"
  | Some kind, Some id, None -> target_of_kind ~kind ~id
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
       | Some ((Binding.Ignore | Binding.Wake) as unmentioned) -> Ok unmentioned
       (* The store reads [Passive], but this route does not take it until the
          Dashboard and TUI read a passive row (RFC
          discord-server-binding-and-passive-reading, layer 4). *)
       | Some Binding.Passive | None -> Error "unmentioned must be ignore or wake")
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
  let* () =
    refuse_outside_discord
      ~connector_id
      ~names:[ "target_kind"; "target_id"; "trigger"; "unmentioned" ]
      fields
  in
  if is_discord connector_id
  then
    let* target = discord_target fields in
    let* stance = stance_of_fields fields in
    let* keeper_name = keeper_name_of fields in
    Ok { target = Discord_row { target; stance }; keeper_name }
  else
    let* channel_id = string_field fields "channel_id" in
    match channel_id with
    | None -> Error "channel_id is required"
    | Some channel_id ->
      let* keeper_name = keeper_name_of fields in
      Ok { target = Shared_channel channel_id; keeper_name }
;;

let parse_unbind ~connector_id json =
  let* fields = object_fields json in
  let* () =
    refuse_outside_discord ~connector_id ~names:[ "target_kind"; "target_id" ] fields
  in
  let* () =
    match List.find_opt (fun name -> List.mem_assoc name fields) [ "trigger"; "unmentioned" ] with
    | Some name -> Error (name ^ " is not part of an unbind")
    | None -> Ok ()
  in
  let* expected_keeper_name = string_field fields "keeper_name" in
  if is_discord connector_id
  then
    let* target = discord_target fields in
    Ok { subject = Discord_target target; expected_keeper_name }
  else
    let* channel_id = string_field fields "channel_id" in
    match channel_id with
    | None -> Error "channel_id is required"
    | Some channel_id -> Ok { subject = Shared_channel_id channel_id; expected_keeper_name }
;;
