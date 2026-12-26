module Kit = Design_studio_kit
module Lanes = Design_studio_lanes
module Look = Design_studio_look
module Make = Design_studio_make
module Read = Design_studio_read
module Reply = Design_studio_reply
module Shape = Argument_shape
module Tools = Design_studio_tools

type t = { kit : unit -> Kit.t; guide : string; max_reply_bytes : int }

let create kit ~guide ~max_reply_bytes = { kit; guide; max_reply_bytes }

let for_a_keeper kit ~guide ~keeper = function
  | Tools.Draw (asked, sent) -> Make.draw kit ~keeper (asked, sent)
  | Edit (asked, sent) -> Make.edit kit ~keeper (asked, sent)
  | Read asked -> Read.answer kit ~guide ~keeper asked
  | Look asked -> Look.answer kit ~keeper asked

let wrong why = Error (Reply.Wrong why)

let called kit ~guide arguments = match Lane_addon_call_context.of_json arguments with
  | Error why -> wrong why
  | Ok call ->
    (match List.find_opt (fun (export : Tools.export) -> String.equal export.name call.tool) Tools.exports with
     | None -> wrong ("There is no tool " ^ call.tool ^ ".")
     | Some export ->
       (match call.principal, Shape.read export.takes "arguments" call.arguments with
        | (Authenticated_agent _ | Host_actor _ | Operator | Anonymous), _ -> wrong "Only a Keeper can use this tool."
        | Keeper _, Error why -> wrong (why ^ ".")
        | Keeper keeper, Ok asked -> for_a_keeper kit ~guide ~keeper asked))

let answer ?id { kit; guide; max_reply_bytes } name arguments =
  let kit = kit () and arguments = Option.value arguments ~default:(`Assoc []) in
  if String.equal name Lane_addon_call_context.tool_name then
    Reply.result ?id ~max_reply_bytes (called kit ~guide arguments)
  else if String.equal name Tools.observe then
    Reply.observed (Result.bind (Shape.read Tools.observation "arguments" arguments) (fun () ->
        Lanes.observation kit.store))
  else Reply.observed (Error (Printf.sprintf "the host calls %s through %s" name Lane_addon_call_context.tool_name))
