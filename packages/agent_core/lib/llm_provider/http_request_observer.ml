type mode = Synchronous | Streaming
type completion = Returned_ok | Returned_error | Cancelled | Raised
type tool_inventory =
  | No_tools_member
  | Tools_member of { wire_entries : int; json_bytes : int; json_sha256 : string }
  | Tools_unavailable
type request_member =
  { name : string
  ; wire_bytes : int
  ; value_json_bytes : int
  ; value_json_sha256 : string
  }
type request_components =
  | Json_object_members of { members : request_member list; framing_bytes : int }
  | Components_unavailable
type request_metadata =
  { tool_inventory : tool_inventory
  ; components : request_components
  }
type phase =
  | Client_entered of
      { mode : mode; body_bytes : int; body_sha256 : string
      ; tool_inventory : tool_inventory option
      ; request_components : request_components option }
  | Dispatch_entered
  | Response_headers_received of { status : int }
  | Client_finished of completion

type event = { call_id : int; phase : phase }
type t =
  { observe : event -> (unit, unit) result
  ; next_id : int Atomic.t
  ; delivery_failures : int Atomic.t
  }
module Dispatch_counts = struct
  type snapshot = { dispatched : int; response_headers_received : int }
  type t = snapshot Atomic.t

  let zero = { dispatched = 0; response_headers_received = 0 }
  let create () = Atomic.make zero
  let snapshot = Atomic.get

  let rec update counter f =
    let before = Atomic.get counter in
    if not (Atomic.compare_and_set counter before (f before)) then update counter f

  let dispatched counter = update counter (fun s -> { s with dispatched = s.dispatched + 1 })
  let received counter = update counter (fun s ->
    { s with response_headers_received = s.response_headers_received + 1 })
end

type diagnostic_call = { owner : t; id : int }
type call = { diagnostic : diagnostic_call option; counters : Dispatch_counts.t list }
type metadata_binding = { body_sha256 : string; metadata : request_metadata }

type scope = { observer : t option; counters : Dispatch_counts.t list }
let scope_key : scope Eio.Fiber.key = Eio.Fiber.create_key ()
let empty_scope = { observer = None; counters = [] }
let current_scope () = Option.value (Eio.Fiber.get scope_key) ~default:empty_scope
let metadata_key : metadata_binding Eio.Fiber.key = Eio.Fiber.create_key ()
let create observe = { observe; next_id = Atomic.make 0; delivery_failures = Atomic.make 0 }
let with_observer observer run =
  let scope = current_scope () in
  Eio.Fiber.with_binding scope_key { scope with observer = Some observer } run

let with_dispatch_counter counter run =
  let scope = current_scope () in
  if List.exists (( == ) counter) scope.counters then run ()
  else Eio.Fiber.with_binding scope_key { scope with counters = counter :: scope.counters } run
let with_request_metadata ~body ~metadata run =
  match (current_scope ()).observer with
  | None -> run ()
  | Some _ ->
    let metadata = match metadata () with
      | metadata -> metadata
      | exception exn ->
          Reserved_exn.reraise_if_reserved exn;
          { tool_inventory = Tools_unavailable; components = Components_unavailable } in
    let binding = {body_sha256=Agent_core_sha256.(digest_string body |> to_hex);metadata} in
    Eio.Fiber.with_binding metadata_key binding run
let capture run =
  match Eio.Fiber.get scope_key with
  | None -> run
  | Some scope -> fun () -> Eio.Fiber.with_binding scope_key scope run
let delivery_failure_count observer = Atomic.get observer.delivery_failures

let emit call phase =
  match call.owner.observe { call_id = call.id; phase } with
  | Ok () -> ()
  | Error () -> Atomic.incr call.owner.delivery_failures
  | exception exn ->
    Reserved_exn.reraise_if_reserved exn;
    Atomic.incr call.owner.delivery_failures

let dispatch_entered = function
  | None -> ()
  | Some { diagnostic; counters } ->
    Option.iter (fun call -> emit call Dispatch_entered) diagnostic;
    List.iter Dispatch_counts.dispatched counters

let response_headers_received call ~status =
  match call with
  | None -> ()
  | Some { diagnostic; counters } ->
    List.iter Dispatch_counts.received counters;
    Option.iter (fun call -> emit call (Response_headers_received { status })) diagnostic

let with_call ~mode ~body run =
  let { observer; counters } = current_scope () in
  match observer with
  | None ->
    (match counters with [] -> run None | _ -> run (Some { diagnostic = None; counters }))
  | Some owner ->
    let call = { owner; id = Atomic.fetch_and_add owner.next_id 1 } in
    let body_sha256 = Agent_core_sha256.(digest_string body |> to_hex) in
    let tool_inventory, request_components = match Eio.Fiber.get metadata_key with
      | Some binding when String.equal binding.body_sha256 body_sha256 ->
          Some binding.metadata.tool_inventory, Some binding.metadata.components
      | Some _ | None -> None, None in
    emit call (Client_entered
      { mode; body_bytes = String.length body; body_sha256; tool_inventory; request_components });
    match run (Some { diagnostic = Some call; counters }) with
    | (Ok _ as result) -> emit call (Client_finished Returned_ok); result
    | (Error _ as result) -> emit call (Client_finished Returned_error); result
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      let completion = match exn with Eio.Cancel.Cancelled _ -> Cancelled | _ -> Raised in
      emit call (Client_finished completion);
      Printexc.raise_with_backtrace exn backtrace
