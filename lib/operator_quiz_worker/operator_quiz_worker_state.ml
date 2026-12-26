module Reply = Operator_quiz_worker_reply
module Flow = Operator_quiz.Flow
module Projection = Operator_quiz.Projection
module Json = Addon_records.Json
module Store = Operator_quiz.Store
module Study = Operator_quiz.Parts.Study
module Sizes = Map.Make (struct
  type t = string * string * string
  let compare = Stdlib.compare
end)

type binding = { fields : (string * Yojson.Safe.t) list; zone : Iana_zone.t; scopes : Study.scopes }

type t = {
  flow : Flow.t;
  max_reply_bytes : int;
  now : unit -> float;
  fsync : Unix.file_descr -> unit;
  mutable grade_sizes : int Sizes.t;
  mutable binding : binding option;
  mutable context : (string * Yojson.Safe.t) list option;
}

open Result.Syntax

let max_reply_bytes worker = worker.max_reply_bytes

let active_scopes worker = match worker.binding with None -> [] | Some binding -> binding.scopes

let create ?(fsync = Unix.fsync) ~state (manifest : Operator_quiz_worker_manifest.t) ~now =
  let max_reply_bytes = manifest.max_reply_bytes in
  { flow = Flow.create ~state ~prompts:manifest.prompts ~fits:(fun request -> Reply.listing_bytes request <= max_reply_bytes);
    max_reply_bytes; now; fsync; grade_sizes = Sizes.empty; binding = None; context = None }

(* An object as a Python dict holds it: one value per key, the last one
   given, at the place the key first appeared. *)
let rec as_loaded = function
  | `Assoc fields ->
    let keys = List.fold_left (fun keys (key, _) -> if List.mem key keys then keys else key :: keys) [] fields in
    let last key = List.fold_left (fun found (other, value) -> if String.equal other key then Some value else found) None fields in
    `Assoc (List.filter_map (fun key -> Option.map (fun value -> (key, as_loaded value)) (last key)) (List.rev keys))
  | `List values -> `List (List.map as_loaded values)
  | (`Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) as value -> value

let object_value value label = match value with
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error (label ^ " must be an object")

let field fields key = Option.value (List.assoc_opt key fields) ~default:`Null

let bind worker raw =
  let* context = Json_decode_fields.object_fields ~context:"context" ~required:[ "instance_id"; "incarnation" ] raw in
  match worker.context with
  | Some pinned when not (Yojson.Safe.equal (`Assoc pinned) (`Assoc context)) ->
    Error "request targets a different worker incarnation"
  | Some _ | None -> worker.context <- Some context; Ok ()

let unbound = "no observation has given this worker its binding yet"
let unreadable error = "the quiz log cannot be read: " ^ Addon_records.Errors.message error

(* An error of the log is shown as unreadable; any other is its own text. *)
let reason = function
  | `Log_error _ as error -> unreadable error
  | (`Invalid_result _ | `Invalid_binding _ | `Io_error _) as error -> Addon_records.Errors.message error

(* Retain only the wire size of each pending grade from the last direct
   observation. Check the actual file bytes before reusing a measurement:
   a restored file can have the same name and length as a broken one. *)
let grade_size worker next requested =
  let* body = Flow.load_grade worker.flow requested in
  let fingerprint = Store.identity body in
  let* size = match Sizes.find_opt fingerprint worker.grade_sizes with
    | Some size -> Ok size
    | None -> Result.map Reply.listing_bytes (Store.verified_body body) in
  next := Sizes.add fingerprint size !next;
  Ok size

let grade_delivery worker next requested =
  match grade_size worker next requested with
  | Error _ -> Some Operator_quiz.Rows.Body_unavailable
  | Ok required_bytes ->
    let max_reply_bytes = worker.max_reply_bytes in
    if required_bytes <= max_reply_bytes then None
    else Some (Operator_quiz.Rows.Exceeds_frame { required_bytes; max_reply_bytes })

let observation ?export ?fits worker =
  match worker.binding with
  | None -> Error unbound
  | Some { zone; scopes = grant_scopes; _ } ->
    let read =
      let* sessions = Flow.sessions worker.flow in
      let now = worker.now () in
      let project ?grade_delivery () =
        let* output = Projection.observation ~grant_scopes ?grade_delivery ~zone ~now ?export sessions in
        Ok (Projection.output_to_json output) in
      match fits with
      | None -> project ()
      | Some fits ->
        (* Only a direct observation includes live listing diagnostics.
           Keep receipts and exports independent of request body reads. *)
        let next = ref Sizes.empty and annotated = ref false in
        let assess requested =
          let issue = grade_delivery worker next requested in
          if Option.is_some issue then annotated := true;
          issue in
        let* output = project ~grade_delivery:assess () in
        worker.grade_sizes <- !next;
        if !annotated && not (fits output) then project () else Ok output in
    Result.map_error reason read

let timezone binding =
  let refused = Error "binding.timezone must name an IANA time zone, such as Asia/Seoul" in
  match field binding "timezone" with
  | `String name when name <> "" -> (match Iana_zone.load name with Ok zone -> Ok zone | Error _ -> refused)
  | `String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> refused

let observe ?id worker args =
  let* args = Json_decode_fields.object_fields ~context:"observe arguments"
    ~required:[ "context"; "binding"; "sources" ] (as_loaded args) in
  let* () = bind worker (field args "context") in
  (* Once this instance sends a new binding, an invalid replacement
     cannot leave the old grants active for pending model requests. *)
  worker.binding <- None;
  let* binding = object_value (field args "binding") "binding" in
  let binding_error result = Result.map_error Addon_records.Errors.message result in
  let* scopes = binding_error (Addon_records.Grant.scopes_of_binding binding) in
  let* _ = binding_error (Flow.language_of_binding binding) in
  let* zone = timezone binding in
  let* () = match field args "sources" with
    | `List _ -> Ok ()
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Error "sources must be an array" in
  let* () = binding_error (Flow.no_sources binding) in
  worker.binding <- Some { fields = binding; zone; scopes };
  let fits output =
    Lane_worker_reply.bytes ?id (Reply.observation output) <= worker.max_reply_bytes in
  observation ~fits worker

(* The host keeps the rows it has when a refusal brings no observation. *)
let refuse worker request_id reason =
  let id = match request_id with Some id -> `String id | None -> `Null in
  Error (`Assoc [ "reason", `String reason; "request_id", id ]),
  Result.value (observation worker) ~default:`Null

(* The host takes no confirmed action without an observation. *)
let empty_output = `Assoc [ "rows", `List []; "coverage", `List [] ]

let answered worker fields =
  Ok (`Assoc fields), Result.value (observation worker) ~default:empty_output

let read_log path =
  if Sys.file_exists path then
    match In_channel.with_open_bin path In_channel.input_all with
    | data -> Ok data
    | exception Sys_error problem -> Error (`Io_error problem)
  else Ok ""

let study_plan action =
  let* questions = match field action "questions" with
    | `Int n when n >= 1 -> Ok n
    | `Int _ | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ ->
      Error "compose names how many questions to write" in
  let* () = Json_decode_fields.object_members ~context:"compose" ~required:[ "kind"; "questions" ]
      ~optional:[ "mode"; "initial_window_hours" ] action in
  let* mode = match List.assoc_opt "mode" action with
    | None -> Ok Study.mixed
    | Some (`String name) -> Option.to_result ~none:"unknown quiz mode" (Study.of_string name)
    | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) ->
      Error "compose.mode must be a string" in
  match mode, List.assoc_opt "initial_window_hours" action with
  | _, None -> Ok (questions, mode)
  | Study.Review (), Some _ -> Error "review never reads a new time window"
  | Study.Read { format; _ }, Some (`Int n) when n >= 1 ->
    Ok (questions, Study.Read { format; initial_window_hours = Some n })
  | Study.Read _, Some _ -> Error "compose.initial_window_hours must be a positive integer"

let compose worker request_id ~binding action =
  let refused = refuse worker (Some request_id) in
  match study_plan action with
  | Error problem -> refused problem
  | Ok (questions, mode) ->
    match Flow.compose ~mode worker.flow ~action_request_id:request_id ~questions ~binding ~opened_at:(worker.now ()) with
    | Ok (Flow.Writing id) -> answered worker [ "session_id", `String id ]
    | Ok (Flow.Reviewing id) -> answered worker [ "session_id", `String id; "review", `String "asked" ]
    | Ok Flow.Nothing_due -> answered worker [ "review", `String "empty" ]
    | Error (`Review_refused detail) -> refused detail
    | Error (#Addon_records.Errors.t as error) -> refused (reason error)

let dispute worker request_id action =
  match List.sort String.compare (List.map fst action),
        field action "ask_id", field action "question_id", field action "note" with
  | [ "ask_id"; "kind"; "note"; "question_id" ], `String ask_id, `String question_id, `String note ->
    (match Flow.dispute ~scopes:(active_scopes worker) worker.flow ~action_request_id:request_id ~ask_id ~question_id ~note with
     | Ok grade_request_id -> answered worker [ "grade_request_id", `String grade_request_id ]
     | Error (`Dispute_refused refusal) -> refuse worker (Some request_id) refusal
     | Error (#Addon_records.Errors.t as error) -> refuse worker (Some request_id) (reason error))
  | _, _, _, _ -> refuse worker (Some request_id) "dispute names exactly ask_id, question_id and note"

let export worker request_id action =
  match List.map fst action with
  | [ "kind" ] ->
    (match read_log (Flow.log_path worker.flow) with
     | Error error -> refuse worker (Some request_id) (reason error)
     | Ok data ->
       let export = { Projection.id = "log"; mime_type = "application/x-ndjson"; data_base64 = Base64.encode_string data } in
       (* An export writes nothing and its artifact rides on the
          observation, which folds the whole log. A log that cannot be
          read or shown refuses the export, so it is never exported as if
          it were the record. *)
       match observation ~export worker with
       | Error refusal -> refuse worker (Some request_id) refusal
       | Ok output ->
         Ok (`Assoc [ "sha256", `String Digestif.SHA256.(to_hex (digest_string data));
                      "bytes", `Int (String.length data) ]), output)
  | _ -> refuse worker (Some request_id) "export takes no other field"

let dispatch writes worker args =
  let checked =
    let* args = Json_decode_fields.object_fields ~context:"action arguments"
      ~required:[ "context"; "request_id"; "action" ] (as_loaded args) in
    let* () = bind worker (field args "context") in
    let* request_id = match field args "request_id" with
      | `String id when not (Json.is_blank id) -> Ok id
      | `String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
        Error "request_id must be a non-blank string" in
    let* action = object_value (field args "action") "action" in
    Ok (request_id, action) in
  match checked with
  | Error refusal -> refuse worker None refusal
  | Ok (request_id, action) ->
    match worker.binding with
    | None -> refuse worker (Some request_id) unbound
    | Some { fields = binding; _ } ->
      let worker = { worker with flow = Flow.with_writes writes worker.flow } in
      match field action "kind" with
      | `String "compose" -> compose worker request_id ~binding action
      | `String "dispute" -> dispute worker request_id action
      | `String "export" -> export worker request_id action
      | (`String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) as other ->
        refuse worker (Some request_id) (Json.repr other ^ " is not an action of this package")

let act worker args =
  let transfer, (result, output) =
    Addon_records.Writes.observe ~fsync:worker.fsync (fun writes -> dispatch writes worker args) in
  Lane_action_wire.worker_answer transfer ~result ~output

let host_requests ?id worker args =
  let* _ = Json_decode_fields.object_fields ~context:"lane_host_requests arguments" ~required:[] (as_loaded args) in
  let* listing = Result.map_error reason (Flow.listing ~scopes:(active_scopes worker) worker.flow) in
  let listed = Reply.select ?id ~max_reply_bytes:worker.max_reply_bytes listing in
  match listing, listed with
  | _ :: _, [] -> Error "pending host requests cannot fit individually in max_reply_bytes"
  | [], _ | _ :: _, _ :: _ -> Ok listed

let host_result worker args =
  let* args = Json_decode_fields.object_fields ~context:"lane_host_result arguments"
    ~required:[ "request_id"; "result" ] (as_loaded args) in
  let* request_id = match field args "request_id" with
    | `String id -> Ok id
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Error "request_id must be a string" in
  match Flow.deliver ~scopes:(active_scopes worker) worker.flow ~request_id (field args "result") with
  | Ok accepted -> Ok (`Assoc [ "accepted", `Bool accepted ])
  | Error (`Invalid_result text | `Log_error text | `Invalid_binding text | `Io_error text) -> Error text
