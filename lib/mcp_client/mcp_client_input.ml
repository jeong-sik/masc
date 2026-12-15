module Mcp = Mcp_protocol.Mcp_types
module Names = Set.Make (String)
open Result.Syntax

type form = { message : string; requested_schema : Yojson.Safe.t }
type prompt = State_only | Forms of form list
type reply = Resume | Replies of Mcp.elicitation_result list
type stop =
  | Unanswered
  | Unsupported
  | Expired
  | Superseded
  | Schema_changed
  | Tool_removed
  | Continuation_failed

type handler = {
  current : unit -> bool;
  ask : deadline:Monotonic_deadline.t -> prompt -> (reply, stop) result;
}

let capabilities = `Assoc ["elicitation", `Assoc ["form", `Assoc []]]

type t = State | Requests of (string * form) list

let fields = function
  | `Assoc pairs ->
    let rec loop seen = function
      | [] -> Ok pairs
      | (name, _) :: rest ->
        if Names.mem name seen then Error Unsupported else loop (Names.add name seen) rest
    in
    loop Names.empty pairs
  | _ -> Error Unsupported

let form request =
  let* envelope = fields request in
  match List.assoc_opt "method" envelope, List.assoc_opt "params" envelope with
  | Some (`String method_), Some params
    when String.equal method_ Mcp_protocol.Notifications.elicitation_create ->
    let* fields = fields params in
    (match List.assoc_opt "mode" fields, List.assoc_opt "message" fields,
           List.assoc_opt "requestedSchema" fields with
     | (None | Some (`String "form")), Some (`String message), Some (`Assoc _ as requested_schema)
       when not (List.mem_assoc "url" fields || List.mem_assoc "elicitationId" fields) ->
       Ok { message; requested_schema }
     | _ -> Error Unsupported)
  | _ -> Error Unsupported

let prepare = function
  | None -> Ok State
  | Some json ->
    let* requests = fields json in
    let rec collect acc = function
      | [] -> Ok (Requests (List.rev acc))
      | (id, request) :: rest ->
        let* form = form request in
        collect ((id, form) :: acc) rest
    in
    if requests = [] then Error Unsupported else collect [] requests

let prompt = function
  | State -> State_only
  | Requests requests -> Forms (List.map snd requests)

let responses pending reply =
  let rec pair acc requests replies =
    match requests, replies with
    | [], [] -> Ok (Some (`Assoc (List.rev acc)))
    | (id, _) :: rest, (reply : Mcp.elicitation_result) :: replies ->
      (match reply.action, reply.content with
       | Mcp.Accept, Some _ | (Mcp.Decline | Mcp.Cancel), None ->
         pair ((id, Mcp.elicitation_result_to_yojson reply) :: acc) rest replies
       | Mcp.Accept, None | (Mcp.Decline | Mcp.Cancel), Some _ -> Error Unsupported)
    | [], _ :: _ | _ :: _, [] -> Error Unsupported
  in
  match pending, reply with
  | State, Resume -> Ok None
  | Requests requests, Replies replies -> pair [] requests replies
  | State, Replies _ | Requests _, Resume -> Error Unsupported
