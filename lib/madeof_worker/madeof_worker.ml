module Brief = Madeof_brief
module Call = Lane_addon_call_context
module Ideas = Madeof_ideas
module Preset = Madeof_preset
module Reply = Lane_worker_reply
module Shape = Argument_shape
module Store = Madeof_store
module Wire = Madeof_wire

open Result.Syntax

type options = { state : string; manifest : Lane_worker_manifest.t; example : Preset.t }

let usage = "usage: masc-addon-worker madeof --state-dir DIR"

let carried name = Option.to_result (Madeof_files.read name) ~none:("the worker carries no " ^ name)

let example () =
  let* text = carried "preset.json" in
  match Yojson.Safe.from_string text with
  | json -> Shape.read Preset.shape "the example preset" json
  | exception Yojson.Json_error why -> Error ("the example preset does not parse: " ^ why)

let options_of_args = function
  | [ "--state-dir"; state ] when not (Filename.is_relative state) ->
    let* manifest = Result.bind (carried "lane.toml") Lane_worker_manifest.read in
    let+ example = example () in
    { state; manifest; example }
  | _ -> Error usage

(* [preset] comes with the first observation. Questions of before a restart are
   listed and settled without it, since each page kept its own. *)
type worker = { db : Store.t; example : Preset.t; now : unit -> float; mutable preset : (Wire.source * Preset.t) option }

type refusal = Wrong of string | Down of string

let down result = Result.map_error (fun why ->
    prerr_endline ("The madeof worker cannot use its records: " ^ why);
    Down "The records of this Add-on cannot be read or written. Only the operator can mend that, so tell them.") result

let wrong result = Result.map_error (fun why -> Wrong why) result

let sheet files = function
  | Wire.Written sheet -> Ok sheet
  | Stored name ->
    let* file = Option.to_result (List.assoc_opt name files) ~none:("masc handed over no file " ^ name ^ ".") in
    Result.map_error (fun why -> Printf.sprintf "facts_file %s." why) (Ideas.sheet file.Call.bytes)

let told db name =
  let* view = down (Store.view db name) in
  match view with
  | Some view -> Ok (Wire.told_of view)
  | None -> Error (Wrong (Printf.sprintf "There are no ideas named %s." name))

let gather { db; now; _ } preset ~keeper ~files ({ question; reader; goal; notes; kind; facts } : Wire.page) =
  let* kind = match kind with
    | None -> Ok None
    | Some name -> Result.map Option.some (wrong (Preset.named preset name)) in
  let* sheet = wrong (sheet files facts) in
  let* name = down (Store.gather db ~now:(now ()) ~who:keeper { Brief.question; reader; goal; notes; kind; sheet } preset) in
  told db name

let asked shape arguments = Result.map_error (fun why -> Wrong (why ^ ".")) (Shape.read shape "arguments" arguments)

let called worker arguments =
  let* call = wrong (Call.of_json arguments) in
  let* keeper = match call.principal with
    | Keeper keeper -> Ok keeper
    | Authenticated_agent _ | Host_actor _ | Operator | Anonymous -> Error (Wrong "Only a Keeper can use this tool.") in
  let* preset = Option.to_result worker.preset ~none:(Down "The settings of this Add-on have not been read yet.") in
  if String.equal call.tool Wire.gather then
    Result.bind (asked Wire.page call.arguments) (gather worker (snd preset) ~keeper ~files:call.files)
  else if String.equal call.tool Wire.read then
    Result.bind (asked Wire.which call.arguments) (function
        | Some name -> told worker.db name
        | None -> Result.map (Wire.listing preset) (down (Store.ready worker.db)))
  else Error (Wrong ("There is no tool " ^ call.tool ^ "."))

let to_the_keeper = function
  | Ok json -> Reply.text ~is_error:false (Yojson.Safe.pretty_to_string json)
  | Error refusal ->
    let class_, why = match refusal with
      | Wrong why -> Tool_result.Workflow_rejection, why
      | Down why -> Tool_result.Runtime_failure, why in
    Reply.text ~is_error:true why ~meta:(Lane_addon_tool_result.of_failure class_ Tool_result.Proven_pre_effect)

let observe worker arguments =
  let* brought = Shape.read Wire.observation "the observation" arguments in
  worker.preset <- Some (match brought with
      | Some preset -> Wire.Installation, preset
      | None -> Wire.Example, worker.example);
  Result.map Wire.rows (Store.ready worker.db)

let deliver { db; now; _ } arguments =
  let* id, result = Shape.read Wire.delivery "the delivery" arguments in
  let+ accepted = Store.settle db ~now:(now ()) ~id result in
  (`Assoc [ "accepted", `Bool accepted ] : Yojson.Safe.t)

let to_the_host = function
  | Ok structured -> Reply.text ~structured ~is_error:false "madeof"
  | Error why -> Reply.text ~is_error:true why

let answer worker ~max_reply_bytes ?id name arguments =
  let arguments = Option.value arguments ~default:(`Assoc []) in
  if String.equal name Call.tool_name then to_the_keeper (called worker arguments)
  else if String.equal name Wire.observe then to_the_host (observe worker arguments)
  else if String.equal name Wire.host_requests then
    (match Result.bind (Shape.read Wire.further "the listing" arguments) (fun after -> Store.waiting worker.db ~after) with
     | Ok questions -> Wire.page_of_requests ?id ~max_reply_bytes questions
     | Error why -> to_the_host (Error why))
  else if String.equal name Wire.host_result then to_the_host (deliver worker arguments)
  else to_the_host (Error (Printf.sprintf "the host calls %s through %s" name Call.tool_name))

module Server (T : Mcp_protocol.Transport.S) = struct
  module Bounded = Lane_worker_server.Make (T)

  let run { state; manifest; example } ~now ~transport =
    let max_reply_bytes = manifest.max_reply_bytes in
    Store.with_open ~state (fun db ->
        let worker = { db; example; now; preset = None } in
        Bounded.run ~name:"masc-madeof" ~version:manifest.revision ~max_reply_bytes ~tools:Wire.tools
          (answer worker ~max_reply_bytes) ~transport)
end

module Stdio = Server (Mcp_protocol_eio.Stdio_transport)

let run options env =
  let clock = Eio.Stdenv.clock env in
  let transport = Mcp_protocol_eio.Stdio_transport.create ~stdin:(Eio.Stdenv.stdin env)
      ~stdout:(Eio.Stdenv.stdout env) ~max_size:max_int () in
  match Stdio.run options ~now:(fun () -> Eio.Time.now clock) ~transport with
  | Ok () -> ()
  | Error why -> raise (Sys_error ("the madeof worker cannot use its records: " ^ why))
