open Tool_args
include Operator_control_snapshot
type 'a context = 'a Tool_operator.context

open Result.Syntax

(* [action] is the parsed catalog member, so executing a request never asks
   whether its action exists. The target type is not a field: the catalog
   decides it ({!Operator_action_catalog.target_type}), and a request that
   names another one is refused in [action_request_of_args]. A staged request
   goes back to strings in the pending-confirm store and is read again by
   [action_request_of_pending_confirm]. *)
type action_request = {
  actor : string;
  action : Operator_action_catalog.t;
  target_id : string option;
  payload : Yojson.Safe.t;
}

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

let action_request_of_args ~actor args :
    (action_request, string) result =
  let* action = parse_action_type (get_string args "action_type" "") in
  let* () = check_request_target_type action (get_string args "target_type" "") in
  Ok
    {
      actor;
      action;
      target_id = get_string_opt args "target_id";
      payload = get_payload args;
    }

(* A stored entry spells its action as a string: its record is declared in
   [Workspace_hooks], below this library. Reading the store has already
   refused an entry whose action is not in the catalog, so the error here
   restates the store's contract; it is not a case this module handles. *)
let action_request_of_pending_confirm (entry : pending_confirm) :
    (action_request, string) result =
  match Operator_action_catalog.of_string entry.action_type with
  | Some action ->
    Ok
      {
        actor = entry.actor;
        action;
        target_id = entry.target_id;
        payload = entry.payload;
      }
  | None -> Error (Printf.sprintf "unsupported action_type: %s" entry.action_type)

let preview_of_action (request : action_request) =
  let base =
    [
      ("actor", `String request.actor);
      ("action_type", `String (Operator_action_catalog.to_string request.action));
      ( "target_type",
        `String (Operator_action_catalog.target_type_string request.action) );
      ("target_id", Json_util.string_opt_to_json request.target_id);
    ]
  in
  let payload_fields =
    match request.payload with
    | `Assoc fields -> fields
    | _ -> []
  in
  `Assoc (base @ [ ("payload", `Assoc payload_fields) ])

let require_target_id request =
  match request.target_id with
  | Some target_id -> Ok target_id
  | None -> Error "target_id is required"

let require_payload_field payload key error_message =
  match get_string_opt payload key with
  | Some value -> Ok value
  | None -> Error error_message
