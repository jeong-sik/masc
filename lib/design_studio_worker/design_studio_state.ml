module Colours = Design_studio_colours
module Drawings = Design_studio_drawings
module Exports = Design_studio_exports
module Kit = Design_studio_kit
module Lanes = Design_studio_lanes
module Look = Design_studio_look
module Make = Design_studio_make
module Operator = Design_studio_operator
module Others = Design_studio_others
module Pack = Design_studio_pack
module Ports = Design_studio_ports
module Question = Design_studio_question
module Read = Design_studio_read
module Read_project = Design_studio_read_project
module Reply = Design_studio_reply
module Shape = Argument_shape
module Show = Design_studio_show
module Tools = Design_studio_tools

type t = { kit : unit -> Kit.t; questions : Question.t; guide : string; max_reply_bytes : int }

let create kit ~guide ~max_reply_bytes =
  { kit; questions = Question.create (kit ()).Kit.store; guide; max_reply_bytes }

let save_flow (kit : Kit.t) ~keeper ~max_reply_bytes change =
  let open Result.Syntax in
  let* result = Kit.down (Operator.save_flow kit ~keeper:(Some keeper) ~max_reply_bytes change) in
  match result with
  | Design_studio_flows.Saved revision -> Ok (Reply.lines [ Printf.sprintf "Saved flow revision %d." revision ])
  | Changed revision ->
    Error (Reply.Wrong (Printf.sprintf "The latest revision is %d. Read the flow again before editing." revision))
  | No_frame draft -> Error (Reply.Wrong (Printf.sprintf "Draw draft %d at this frame before saving the flow." draft))
  | Too_large -> Error (Reply.Wrong "The board cannot read this much at once. Split the flow into smaller ones.")
  | Denied -> Error (Reply.Wrong "You may only save flows in a design you can enter.")

let for_a_keeper kit ~guide ~keeper ~files ~max_reply_bytes = function
  | Tools.Draw (asked, sent) -> Make.draw kit ~keeper ~files (asked, sent)
  | Edit (asked, sent) -> Make.edit kit ~keeper (asked, sent)
  | Read asked -> Read.answer kit ~guide ~keeper asked
  | Read_project { project; from } -> Read_project.answer kit ~keeper project ~from
  | Save_flow change -> save_flow kit ~keeper ~max_reply_bytes change
  | Look asked -> Look.answer kit ~keeper asked
  | Show asked -> Show.answer kit ~keeper asked
  | Release asked -> Pack.answer kit ~keeper asked
  | Import (asked, sent) -> Make.import kit ~keeper ~files (asked, sent)
  | Colours { design; picture } -> Colours.answer kit ~files ~design picture
  | Invite { design; keeper = guest } -> Others.invite kit ~keeper ~design guest
  | Put_into { project; designs } -> Others.put_into kit ~keeper ~project designs
  | Remark remark -> Others.leave kit ~keeper remark

let wrong why = Error (Reply.Wrong why)

let called kit ~guide ~max_reply_bytes arguments = match Lane_addon_call_context.of_json arguments with
  | Error why -> wrong why
  | Ok call ->
    (match List.find_opt (fun (export : Exports.t) -> String.equal export.name call.tool) Exports.all with
     | None -> wrong ("There is no tool " ^ call.tool ^ ".")
     | Some export ->
       (match call.principal, Shape.read export.takes "arguments" call.arguments with
        | (Authenticated_agent _ | Host_actor _ | Operator | Anonymous), _ -> wrong "Only a Keeper can use this tool."
        | Keeper _, Error why -> wrong (why ^ ".")
        | Keeper keeper, Ok asked -> for_a_keeper kit ~guide ~keeper ~files:call.files ~max_reply_bytes asked))

let answered ?id { questions; guide; max_reply_bytes; _ } (kit : Kit.t) name arguments =
  let arguments = Option.value arguments ~default:(`Assoc []) in
  let of_the_host shape act = Reply.observed (Result.bind (Shape.read shape "arguments" arguments) act) in
  if String.equal name Lane_addon_call_context.effects_tool then
    let open Lane_addon_call_context in
    (match arguments with
     | `Assoc [] ->
       (* Reading may fill the drawing cache but does not change the draft rows. *)
       let effects = List.map (fun (export : Exports.t) ->
           export.name, if export.keeps then May_change else Reads_only) Exports.all in
       Reply.observed (Ok (effects_to_json effects))
     | _ -> Reply.observed (Error "The observation effects port takes no arguments."))
  else if String.equal name Lane_addon_call_context.tool_name then
    Reply.result ?id ~max_reply_bytes (called kit ~guide ~max_reply_bytes arguments)
  else if String.equal name Operator.tool.name then
    Operator.answer ?id ~max_reply_bytes (Kit.for_a_person kit) arguments
  else if String.equal name Ports.observe then
    of_the_host Ports.observation (fun () -> Lanes.observation kit.store)
  else if String.equal name Ports.host_requests then
    of_the_host Ports.further (fun after -> Question.listing questions ~after)
  else if String.equal name Ports.host_result then
    of_the_host Ports.delivery (fun (id, result) -> Question.delivered questions ~now:(kit.now ()) id result)
  else Reply.observed (Error (Printf.sprintf "the host calls %s through %s" name Lane_addon_call_context.tool_name))

let answer ?id worker name arguments =
  let kit = worker.kit () in
  Drawings.comes_first kit.drawings (fun () -> answered ?id worker kit name arguments)
