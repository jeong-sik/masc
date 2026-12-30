module Input = Keeper_tool_execute_input
module Dispatch = Masc_exec.Exec_dispatch

type t =
  | Started of string
  | Process of Unix.process_status
  | Timed_out of Input.timeout_budget
  | Effect_unknown
  | Unknown

type settlement = Succeeded | Failed | Unsettled

let settlement = function
  | Process (Unix.WEXITED 0) -> Succeeded
  | Process (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) | Timed_out _ -> Failed
  | Started _ | Effect_unknown | Unknown -> Unsettled
;;

let of_completion ~completion ~timeout_budget =
  match Dispatch.command_status completion with
  | Ok status -> Process status
  | Error _ when Dispatch.timed_out completion -> Timed_out timeout_budget
  | Error _ -> Unknown
;;

let timeout_fields budget =
  let seconds, source =
    match budget with
    | Input.Default seconds -> seconds, "default"
    | Input.Named_by_caller seconds -> seconds, "timeout_sec"
  in
  [ "limit_sec", `Float seconds; "source", `String source ]
;;

let to_json = function
  | Process status -> Exec_core.process_status_to_json status
  | Timed_out budget -> `Assoc (("kind", `String "timeout") :: timeout_fields budget)
  | Started id -> `Assoc [ "kind", `String "started"; "request_id", `String id ]
  | Effect_unknown -> `Assoc [ "kind", `String "effect_unknown" ]
  | Unknown -> `Assoc [ "kind", `String "unknown" ]
;;

let key = "command_result"
let evidence_field result = key, to_json result

(* A future or ambiguous record must not become a success by ignoring one
   of its fields. The status codec also reads less restricted payloads. *)
let decode = function
  | `Assoc fields as json ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "kind", `String "effect_unknown" ] -> Effect_unknown
     | [ "kind", `String "started"; "request_id", `String id ]
       when Keeper_msg_request_id.is_safe id ->
       Started id
     | [ "kind", `String "timeout"; "limit_sec", `Float seconds; "source", `String source ]
       when Float.is_finite seconds && seconds > 0. ->
       (match source with
        | "default" -> Timed_out (Input.Default seconds)
        | "timeout_sec" -> Timed_out (Input.Named_by_caller seconds)
        | _ -> Unknown)
     | [ _; _ ] ->
       (match Exec_core.process_status_of_json json with
        | Ok status -> Process status
        | Error _ -> Unknown)
     | _ -> Unknown)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Unknown
;;

let names =
  let open Keeper_tool_descriptor in
  List.concat_map (fun descriptor ->
    if descriptor.runtime_handler = Tool_execute then registered_names descriptor else [])
    public_descriptors
;;

let is_command tool = List.mem tool names
let is_result (name, _) = String.equal name key

let read = function
  | [ _, json ] -> decode json
  | [] | _ :: _ :: _ -> Unknown
;;

let split ~tool = function
  | Some (`Assoc fields) as evidence when is_command tool ->
    (match List.partition is_result fields with
     | [], _ -> None, evidence
     | observations, other ->
       Some (evidence_field (read observations)),
       (match other with [] -> None | _ :: _ -> Some (`Assoc other)))
  | evidence -> None, evidence
;;

let of_evidence ~tool evidence =
  if not (is_command tool) then None
  else
    let fields = match evidence with Some (`Assoc fields) -> fields | Some _ | None -> [] in
    Some (read (List.filter is_result fields))
;;
