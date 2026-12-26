open Tool_args
include Operator_control_snapshot
type 'a context = 'a Tool_operator.context

open Result.Syntax

(* An action holds everything it needs, so executing a request never finds that
   its payload does not fit. The target type is not a field: the catalog
   decides it ({!Operator_action_catalog.target_type}), and a request that
   names another one is refused in [action_request_of_args]. A staged request
   goes back to strings and JSON in the pending-confirm store and is read again
   by [action_request_of_pending_confirm]. *)
type action =
  | Broadcast of { message : string }
  | Task_inject of
      { title : string
      ; priority : int
      ; description : string
      }
  | Keeper_message of
      { keeper : Keeper_id.Keeper_name.t
      ; message : string
      }
  | Keeper_probe of Keeper_id.Keeper_name.t
  | Keeper_recover of Keeper_id.Keeper_name.t

type action_request = {
  actor : string;
  action : action;
}

let catalog_action = function
  | Broadcast _ -> Operator_action_catalog.Broadcast
  | Task_inject _ -> Operator_action_catalog.Task_inject
  | Keeper_message _ -> Operator_action_catalog.Keeper_message
  | Keeper_probe _ -> Operator_action_catalog.Keeper_probe
  | Keeper_recover _ -> Operator_action_catalog.Keeper_recover
;;

let action_target_id = function
  | Broadcast _ | Task_inject _ -> None
  | Keeper_message { keeper; message = _ } | Keeper_probe keeper | Keeper_recover keeper ->
    Some (Keeper_id.Keeper_name.to_string keeper)
;;

let action_payload : action -> Yojson.Safe.t = function
  | Broadcast { message } | Keeper_message { keeper = _; message } ->
    `Assoc [ "message", `String message ]
  | Task_inject { title; priority; description } ->
    `Assoc
      [ "title", `String title
      ; "priority", `Int priority
      ; "description", `String description
      ]
  | Keeper_probe _ | Keeper_recover _ -> `Assoc []
;;

let generate_confirm_token ~(clock : _ Eio.Time.clock) config =
  let max_attempts = 10 in
  let rec loop attempts =
    if attempts >= max_attempts then
      Error (Printf.sprintf
        "failed to generate unique confirm token after %d attempts \
         (token space may be exhausted; %d pending confirms)"
        max_attempts
        (List.length (raw_pending_confirms config)))
    else
      let token = "opc_" ^ String.sub (Auth.generate_token ()) 0 32 in
      let exists =
        raw_pending_confirms config
        |> List.exists (fun entry -> String.equal entry.confirm_token token)
      in
      if exists then begin
        (* Exponential backoff: 1ms, 2ms, 4ms, ... up to ~512ms *)
        let backoff_s = float_of_int (1000 * (1 lsl (min attempts 9))) /. 1_000_000.0 in
        Eio.Time.sleep clock backoff_s;
        loop (attempts + 1)
      end else Ok token
  in
  loop 0

(* The actor is the caller's identity, never an [actor] field in its body: a
   confirm compares it with the actor that staged the action, and a body
   field would let any caller name the stager. The account dashboard can
   additionally attest that a human administrator has a browser session.
   Other requests use the authorized actor name for confirmation. *)
type actor =
  | Actor_name of string
  | Browser_operator of string

let resolved_actor ?actor (ctx : 'a context) =
  let actor_hint, source =
    match actor with
    | Some (Browser_operator name) -> Some name, Workspace_hooks.Browser_admin
    | Some (Actor_name name) -> Some name, Workspace_hooks.Other_actor
    | None -> None, Workspace_hooks.Other_actor
  in
  normalized_actor ~context_actor:ctx.agent_name actor_hint, source

let parse_action_type raw =
  let normalized = String.trim raw |> String.lowercase_ascii in
  match Operator_action_catalog.of_string normalized with
  | Some action -> Ok action
  | None when String.equal normalized "" -> Error "action_type is required"
  | None -> Error (Printf.sprintf "unsupported action_type: %s" normalized)

(* A request may leave [target_type] out, or repeat the one its action
   addresses. *)
let check_request_target_type action raw =
  let normalized = String.trim raw |> String.lowercase_ascii in
  if String.equal normalized ""
  then Ok ()
  else
    match Operator_action_constants.target_type_of_string normalized with
    | None -> Error Operator_action_constants.invalid_target_type_message
    | Some named when named = Operator_action_catalog.target_type action -> Ok ()
    | Some _ ->
      Error
        (Printf.sprintf
           "invalid target_type for %s (expected %s)"
           (Operator_action_catalog.to_string action)
           (Operator_action_catalog.target_type_string action))

(* The one reading of a payload: [action_request_of_args] asks it before the
   action is staged, and [action_request_of_pending_confirm] before the
   confirmation is spent. A field the action does not take is refused, so a
   misspelled one is not read as a field that was left out. *)
let action_of_payload kind ~target_id payload : (action, string) result =
  let module Decode = Json_decode_fields in
  let fields ?optional required =
    Decode.object_fields ~context:"payload" ~required ?optional payload
    |> Result.map (fun (_ : (string * Yojson.Safe.t) list) -> ())
  in
  let read decoded = Result.map_error (fun detail -> "payload " ^ detail) decoded in
  let text key =
    let* value = read (Decode.required_string_field payload key) in
    if String.equal (String.trim value) ""
    then Error (Printf.sprintf "payload field '%s' must not be blank" key)
    else Ok value
  in
  let no_target () =
    match target_id with
    | None -> Ok ()
    | Some _ ->
      Error
        (Printf.sprintf "%s takes no target_id" (Operator_action_catalog.to_string kind))
  in
  let keeper () =
    match target_id with
    | None -> Error "target_id is required"
    | Some name ->
      Keeper_id.Keeper_name.of_string name
      |> Result.map_error (Printf.sprintf "invalid keeper name %S: %s" name)
  in
  match kind with
  | Operator_action_catalog.Broadcast ->
    let* () = no_target () in
    let* () = fields [ "message" ] in
    let+ message = text "message" in
    Broadcast { message }
  | Operator_action_catalog.Task_inject ->
    let* () = no_target () in
    let* () = fields ~optional:[ "priority"; "description" ] [ "title" ] in
    let* title = text "title" in
    let* priority = Task.Handlers.creation_priority ~default:2 payload in
    let+ description = read (Decode.optional_string_field payload "description") in
    Task_inject
      { title = String.trim title
      ; priority
      ; description = Option.value description ~default:"Injected by operator action"
      }
  | Operator_action_catalog.Keeper_message ->
    let* keeper = keeper () in
    let* () = fields [ "message" ] in
    let+ message = text "message" in
    Keeper_message { keeper; message }
  | Operator_action_catalog.Keeper_probe ->
    let* keeper = keeper () in
    let+ () = fields [] in
    Keeper_probe keeper
  | Operator_action_catalog.Keeper_recover ->
    let* keeper = keeper () in
    let+ () = fields [] in
    Keeper_recover keeper
;;

let action_request_of_args ~actor args :
    (action_request, string) result =
  let* kind = parse_action_type (get_string args "action_type" "") in
  let* () = check_request_target_type kind (get_string args "target_type" "") in
  let* payload = Json_decode_fields.required_member args "payload" in
  let+ action = action_of_payload kind ~target_id:(get_string_opt args "target_id") payload in
  { actor; action }

(* A stored entry spells its action as a string: its record is declared in
   [Workspace_hooks], below this library. Reading the store has already
   refused an entry whose action is not in the catalog, so that error
   restates the store's contract. The store does not read the payload. *)
let action_request_of_pending_confirm (entry : pending_confirm) :
    (action_request, string) result =
  match Operator_action_catalog.of_string entry.action_type with
  | Some kind ->
    let+ action = action_of_payload kind ~target_id:entry.target_id entry.payload in
    { actor = entry.actor; action }
  | None -> Error (Printf.sprintf "unsupported action_type: %s" entry.action_type)

let preview_of_action (request : action_request) : Yojson.Safe.t =
  let kind = catalog_action request.action in
  `Assoc
    [ "actor", `String request.actor
    ; "action_type", `String (Operator_action_catalog.to_string kind)
    ; "target_type", `String (Operator_action_catalog.target_type_string kind)
    ; "target_id", Json_encode.string_opt (action_target_id request.action)
    ; "payload", action_payload request.action
    ]
