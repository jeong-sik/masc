open Trpg_table
module Manifest = Trpg_table_worker_manifest
module Tools = Trpg_table_worker_tools
module Input = Trpg_table_worker_input
module Reply = Trpg_table_worker_reply
module Status = Trpg_table_worker_status
module Answers = Trpg_answer_laws
module Writes = Addon_records.Writes

open Result.Syntax

type t = {
  package : Package.t;
  flow : Flow.t;
  max_reply_bytes : int;
  now : unit -> float;
  seed : unit -> (int, string) result;
  screen : unit -> Yojson.Safe.t;
  fsync : Unix.file_descr -> unit;
  mutable context : Yojson.Safe.t option;
}

let flow worker = worker.flow

(* -- What an action answers. -- *)

let output rows : Yojson.Safe.t = `Assoc [ "rows", `List rows; "coverage", `List [] ]

(* What the receipt says of an event of the write. *)
let said (event : Event.t) : (string * Yojson.Safe.t) list option = match event with
  | Campaign_opened opened -> Some [ "campaign", `String opened.campaign_id; "round", `Int 1 ]
  | Seat_joined one -> Some [ "seat", `String one.seat; "joined", `Bool true ]
  | Round_closed one -> Some [ "round", `Int one.round; "closed", `Bool true ]
  | Ended one -> Some [ "ended", `Assoc (Ending.to_fields one.ending) ]
  | Follows_set one -> Some [ "then", `String (Ending.next_name one.follows) ]
  | Declared _ | Pictures_chosen | Narration_requested _ | Scene_narrated _ | Epilogue _ | Narration_refused _
  | Decision_asked _ | Decision_answered _ | Decision_written _ | Operator_asked _ | Operator_answered _
  | Next_refused _ | Picture_requested _ | Picture_drawn _ | Picture_refused _ -> None

let receipt events : Yojson.Safe.t = `Assoc (Option.value (List.find_map said events) ~default:[])

let confirmed events rows =
  Lane_action_wire.worker_answer Lane_action_wire.Completed ~result:(Ok (receipt events)) ~output:(output rows)

(* -- Whether every reply can show a table. -- *)

let too_long fits (shown : Flow.shown) ~receipt ~seconds =
  let rows = Rows.rows shown ~tallies:(Rows.tallies ?seconds shown) @ [ Status.widest ] in
  if fits (Reply.acted (confirmed receipt rows)) then None else Some "the table's rows"

let create ?(fsync = Unix.fsync) ~state (manifest : Manifest.t) ~now ~seed ~screen =
  let fits result = Lane_worker_reply.bytes result <= manifest.max_reply_bytes in
  let host = { Write.narrate = manifest.narrate; draw = manifest.draw; declare = manifest.declare; next = manifest.next;
               fits = (fun request -> fits (Reply.listing [ request ])) } in
  { package = manifest.package; flow = Flow.create state host (too_long fits);
    max_reply_bytes = manifest.max_reply_bytes; now; seed; screen; fsync; context = None }

let rows worker (shown : Flow.shown) = Rows.rows shown ~tallies:(Rows.tallies shown) @ [ worker.screen () ]
let fits ?id worker result = Lane_worker_reply.bytes ?id result <= worker.max_reply_bytes
let fitting ?id worker result = if fits ?id worker result then Ok () else Error (`Unfit "the reply would exceed max_reply_bytes")

(* -- Reading what arrives. -- *)

(* A text that is not UTF-8 could not be written back, not even to refuse it. *)
let read reader value =
  match Addon_records.Json.writable value with
  | Ok () -> Result.map_error (fun (`Log_error why) -> why) (reader value)
  | Error problem -> Error (Addon_records.Json.describe problem)

let bind worker context = match worker.context with
  | Some pinned when not (Yojson.Safe.equal pinned context) -> Error "the request is for another worker incarnation"
  | Some _ | None -> worker.context <- Some context; Ok ()

let why : Flow.error -> string = function
  | `Unfit why -> why ^ "; nothing was written"
  | `Refused why | `Invalid_result why | `Log_error why | `Io_error why -> why

let shown worker =
  Result.map_error (fun error -> "the table's log cannot be read: " ^ Addon_records.Errors.message error)
    (Flow.shown worker.flow)

let observe worker value =
  let* context = read Input.observing value in
  let* () = bind worker context in
  Result.map (rows worker) (shown worker)

(* -- An action. -- *)

let file path = match In_channel.with_open_bin path In_channel.input_all with
  | data -> Ok data
  | exception Sys_error why -> Error (`Io_error why)

(* Only a line with its end belongs to the table. What a write that was cut
   short left stays on disk for the next append. *)
let whole_lines data = match String.rindex_opt data '\n' with
  | Some at -> String.sub data 0 (at + 1)
  | None -> ""

(* A log that cannot be read is not handed out as if it were the record. *)
let export worker request_id campaign =
  let* path = Flow.export worker.flow campaign in
  let* data = Option.fold ~none:(Ok "") ~some:file path in
  let* shown = Flow.shown worker.flow in
  let data = whole_lines data in
  (* An export has to stay after the records of the instance that made it are gone. *)
  let artifact : Yojson.Safe.t =
    `Assoc [ "id", `String "log"; "mime_type", `String "application/x-ndjson";
             "data_base64", `String (Base64.encode_string data); "preserve", `Bool true ] in
  let result : Yojson.Safe.t =
    `Assoc [ "sha256", `String Digestif.SHA256.(to_hex (digest_string data)); "bytes", `Int (String.length data);
             "request_id", `String request_id ] in
  Ok (result, (`Assoc [ "rows", `List (rows worker shown); "coverage", `List []; "artifacts", `List [ artifact ] ]
               : Yojson.Safe.t))

let drawn_seed worker = Result.map_error (fun why -> `Io_error why) (worker.seed ())

let perform ?id worker writes request_id (action : Input.action) =
  let at = worker.now () in
  let flow = worker.flow in
  let written ready =
    let* (ready : Flow.ready) = ready in
    let after = rows worker ready.after in
    let* () = fitting ?id worker (Reply.acted (confirmed ready.events after)) in
    let* () = Flow.write ~writes flow ready in
    Ok (receipt ready.events, output after) in
  match action with
  | Open opening ->
    let* seed = drawn_seed worker in
    written (Flow.opens flow opening ~seed ~at)
  | Close round -> written (Flow.closes flow ?round ~at ())
  | Sit sitter -> written (Flow.sits flow sitter ~at)
  | Follow next -> written (Flow.follows flow next ~at)
  | Stop -> written (Flow.stops flow ~at)
  | Export campaign ->
    let* result, output = export worker request_id campaign in
    let answer = Lane_action_wire.worker_answer Lane_action_wire.Not_attempted ~result:(Ok result) ~output in
    let* () = fitting ?id worker (Reply.acted answer) in
    Ok (result, output)

(* The host keeps the action's id already. Fresh rows are worth more than the
   detail, and an observation is never made up. *)
let not_done ?id worker transfer request_id reason =
  let now = match Flow.shown worker.flow with
    | Ok shown -> output (rows worker shown)
    | Error (`Log_error _ | `Io_error _) -> `Null in
  let answer detail output = Lane_action_wire.worker_answer transfer ~result:(Error detail) ~output in
  let detail : Yojson.Safe.t =
    `Assoc [ "reason", `String reason;
             "request_id", Option.fold ~none:`Null ~some:(fun id -> `String id) request_id ] in
  let least = answer (`Assoc []) `Null in
  Option.value (List.find_opt (fun answer -> fits ?id worker (Reply.acted answer))
                  [ answer detail now; answer (`Assoc []) now; answer detail `Null ]) ~default:least

let act ?id worker value =
  let acting =
    let* acting = read Input.acting value in
    let* () = bind worker acting.called in
    Ok acting in
  match acting with
  | Error why -> not_done ?id worker Lane_action_wire.Not_attempted None why
  | Ok acting ->
    let refuse transfer why = not_done ?id worker transfer (Some acting.request_id) why in
    (match Input.action worker.package acting with
     | Error (`Log_error why) -> refuse Lane_action_wire.Not_attempted why
     | Ok action ->
       let transfer, outcome = Writes.observe ~fsync:worker.fsync (fun writes ->
           perform ?id worker writes acting.request_id action) in
       (match outcome with
        | Ok (result, output) -> Lane_action_wire.worker_answer transfer ~result:(Ok result) ~output
        | Error error -> refuse transfer (why error)))

(* -- The host. -- *)

let host_requests ?id worker value =
  let* () = read (fun value -> Input.empty value "lane_host_requests arguments") value in
  let* requests = Result.map_error why (Flow.listing worker.flow) in
  match Answers.sent (fun requests -> fits ?id worker (Reply.listing requests)) requests with
  | Answers.Sends requests -> Ok (Reply.listing requests)
  | Answers.Blocked -> Error "the first host request does not fit max_reply_bytes"

let host_result ?id worker value =
  let* request_id, result = read Input.delivery value in
  if not (fits ?id worker (Reply.delivered true)) then Error "the acknowledgement does not fit max_reply_bytes"
  else Result.map Reply.delivered (Result.map_error why (Flow.deliver worker.flow ~request_id result ~at:(worker.now ())))

type port = Observe | Act | Host_requests | Host_result

let ports = [ Tools.observe, Observe; Tools.act, Act; Tools.host_requests, Host_requests; Tools.host_result, Host_result ]

let answer ?id worker name arguments =
  let value = Option.value arguments ~default:`Null in
  let or_error = function Ok reply -> reply | Error why -> Reply.error why in
  match List.assoc_opt name ports with
  | Some Observe -> or_error (Result.map Reply.observation (observe worker value))
  | Some Act -> Reply.acted (act ?id worker value)
  | Some Host_requests -> or_error (host_requests ?id worker value)
  | Some Host_result -> or_error (host_result ?id worker value)
  | None -> Reply.error "unknown tool"
