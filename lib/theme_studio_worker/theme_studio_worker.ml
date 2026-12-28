module Catalog = Theme_catalog
module Request = Theme_request
module Wire = Theme_wire
open Result.Syntax

type options = { state : string; package : Request.package }

let usage = "usage: masc-addon-worker theme-studio --state-dir DIR"

let options_of_args = function
  | ["--state-dir"; state] when not (Filename.is_relative state) ->
      let* package = Request.load () in
      Ok { state; package }
  | _ -> Error usage

(* The host can list and settle durable requests before the first observation
   on restart. It has already opened this installation's own state directory.
   Creating new work and reading the gallery require a valid observation. *)
type binding = Recovering | Active of Wire.context | Inactive of Wire.context option

type worker = {
  catalog : Catalog.t;
  now : unit -> float;
  mutable binding : binding;
}

let unavailable detail =
  prerr_endline ("Theme Studio catalog error: " ^ detail);
  "Theme Studio could not read or save its catalog"

let observe worker frame args =
  (* A malformed replacement cannot retain the previous permission to
     deliver work. The first valid binding pins the connection's identity. *)
  let pinned = match worker.binding with
    | Recovering -> None
    | Inactive old -> old
    | Active old -> Some old in
  worker.binding <- Inactive pinned;
  let* ((instance_id, _) as target) = Argument_shape.read Wire.observe "observation" args in
  let* () = match pinned with
    | Some old when old <> target -> Error "the worker belongs to another incarnation"
    | None | Some _ -> Ok () in
  let* view = Catalog.observe worker.catalog ~now:(worker.now ()) |> Result.map_error unavailable in
  let* reply = Wire.observation frame ~instance_id Wire.observed view in
  worker.binding <- Active target;
  Ok reply

let act worker frame args =
  match Argument_shape.read Wire.act "action" args, worker.binding with
  | Error _, (Recovering | Inactive _ | Active _) ->
      Wire.refused Not_attempted "invalid compose action or brief"
  | Ok (target, action_id, brief), Active ((instance_id, _) as current) when target = current ->
      let transfer, result = Catalog.compose worker.catalog ~now:(worker.now ()) ~action_id ~brief in
      (match result with
       | Error detail -> Wire.refused transfer (unavailable detail)
       | Ok Input_conflict -> Wire.refused transfer "request_id already belongs to another brief"
       | Ok (Submitted (id, view)) ->
           match Wire.observation frame ~instance_id (Wire.confirmed transfer id) view with
           | Ok reply -> reply
           | Error detail -> Wire.refused Completed detail)
  | Ok _, (Recovering | Inactive _ | Active _) ->
      Wire.refused Not_attempted "compose requires this worker's operator binding"

let listing worker frame args =
  let* after = Argument_shape.read Wire.listing "requests" args in
  let* waiting = match worker.binding with
    | Inactive _ -> Ok []
    | Recovering | Active _ -> Catalog.requests worker.catalog ~after |> Result.map_error unavailable in
  Wire.requests frame waiting

let delivery worker args =
  let* request_id, result = Argument_shape.read Wire.delivery "delivery" args in
  let* accepted = match worker.binding with
    | Inactive _ -> Ok false
    | Recovering | Active _ ->
        Catalog.deliver worker.catalog ~now:(worker.now ()) ~request_id result
        |> Result.map_error unavailable in
  Ok (Wire.delivered accepted)

let older worker frame args =
  let answer =
    let* before = Argument_shape.read Wire.older "palette page" args in
    let* page = match worker.binding with
      | Recovering | Inactive _ -> Error "unbound"
      | Active _ -> Catalog.older worker.catalog ~before in
    Wire.page frame page in
  (* The private operator port treats an MCP error as an unknown effect and
     retires the worker. Even an unavailable page is a read-only answer. *)
  match answer with Ok reply -> reply | Error _ -> Wire.unavailable

let answer worker ~max_reply_bytes ?id name arguments =
  let args = Option.value arguments ~default:(`Assoc []) in
  let frame = { Wire.id; max_reply_bytes } in
  let reply = match name with
    | "lane_observe" -> observe worker frame args
    | "lane_act" -> Ok (act worker frame args)
    | "lane_host_requests" -> listing worker frame args
    | "lane_host_result" -> delivery worker args
    | name when String.equal name Lane_addon_call_context.operator_tool -> Ok (older worker frame args)
    | _ -> Error "unknown Theme Studio tool" in
  match reply with
  | Ok result -> result
  | Error detail -> Lane_worker_reply.text ~is_error:true detail

module Server (T : Mcp_protocol.Transport.S) = struct
  module Bounded = Lane_worker_server.Make (T)

  let run { state; package } ~now ~transport =
    let max_reply_bytes = package.max_reply_bytes in
    Catalog.with_open ~state package @@ fun catalog ->
    let worker = { catalog; now; binding = Recovering } in
    Bounded.run ~name:"masc-theme-studio" ~version:package.revision
      ~max_reply_bytes ~tools:Wire.tools (answer worker ~max_reply_bytes) ~transport
end

module Stdio = Server (Mcp_protocol_eio.Stdio_transport)

let run options env =
  let clock = Eio.Stdenv.clock env in
  let transport = Mcp_protocol_eio.Stdio_transport.create
      ~stdin:(Eio.Stdenv.stdin env) ~stdout:(Eio.Stdenv.stdout env) ~max_size:max_int () in
  match Stdio.run options ~now:(fun () -> Eio.Time.now clock) ~transport with
  | Ok () -> ()
  | Error detail -> raise (Sys_error (unavailable detail))
