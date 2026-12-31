module Files = Keeper_execute_output_files
module Exit_report = Keeper_tool_execute_exit_report
module Receipts = Keeper_tool_execute_receipts

let tool_name = "tool_execute"

(* The one field of an Execute payload that measures the call instead of
   answering it. [answer_of_output] leaves it out, so the repeat guard does not
   read two identical runs as progress (2026-08-24: [gh auth status] four
   times, the outputs differing only here). *)
let execution_time_field = "execution_time_ms"

let answer_of_output output_text =
  match Yojson.Safe.from_string output_text with
  | `Assoc fields ->
    Some
      (`Assoc
          (List.filter
             (fun (key, _) -> not (String.equal key execution_time_field))
             fields))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
  | exception Yojson.Json_error _ -> None
;;

type ran =
  { base_path : string
  ; keeper_name : string
  ; started : Tool_timing.started
  ; elapsed_ms : int
  ; observed : Receipts.command_observation
  ; shim_route : Receipts.shim_route
  ; receipts : Keeper_sandbox_remote.execution_observation list
  ; exit : Exit_report.t
  ; redaction : Keeper_secret_redaction.t
  ; stdout : string
  ; stderr : string
  ; output : string
  ; output_files : Process_output_capture.files option
  ; projection : Tool_output.model_projection
  ; location : (string * Yojson.Safe.t) list
  ; conditions : (string * Yojson.Safe.t) list
  ; labels : (string * Yojson.Safe.t) list
  ; advice : (string * Yojson.Safe.t) list
  }

let status ran =
  match ran.observed with
  | Command_result_observed -> ran.exit.status
  | Command_request_not_sent -> `Assoc [ "outcome", `String "request_not_sent" ]
  | Command_refused _ -> `Assoc [ "outcome", `String "refused" ]
  | Command_effect_unknown -> `Assoc [ "outcome", `String "unknown" ]
;;

let effect_disposition ran =
  match ran.observed with
  | Command_result_observed -> Tool_result.Proven_post_effect
  | Command_request_not_sent | Command_refused _ -> Tool_result.Proven_pre_effect
  | Command_effect_unknown -> Tool_result.Effect_outcome_unknown
;;

(* The sentence of a dispatch that brought back no result of the command. *)
let dispatch_failure ran =
  match ran.observed with
  | Command_result_observed -> None
  | Command_request_not_sent ->
    Some
      "The execution request was not sent to the endpoint. No command effect was started by this request."
  | Command_refused reason ->
    Some
      ("The endpoint refused to start the command, so nothing ran: "
       ^ Keeper_secret_redaction.redact_text ran.redaction reason)
  | Command_effect_unknown ->
    Some
      "The endpoint did not provide a trustworthy command result. The remote effect may have happened; inspect its state before deciding whether to run it again."
;;

let output_lost_message ran =
  match ran.observed with
  | Command_result_observed ->
    "Execute ran, but its complete output could not be preserved. The exit status and captured preview are retained; do not repeat the command to recover its output."
  | Command_request_not_sent ->
    "The request was not sent, and its captured output could not be preserved. No command effect was started by this request."
  | Command_refused _ ->
    "The endpoint refused to start the command, and its captured output could not be preserved. Nothing ran."
  | Command_effect_unknown ->
    "The remote effect is unconfirmed and its captured output could not be preserved. Inspect its state before deciding whether to run the command again."
;;

let manifest_lost_message ran =
  match ran.observed with
  | Command_result_observed ->
    "Execute completed, but its result manifest could not be persisted."
  | Command_request_not_sent ->
    "The request was not sent and its result manifest could not be persisted. No command effect was started by this request."
  | Command_refused _ ->
    "The endpoint refused to start the command, and its result manifest could not be persisted. Nothing ran."
  | Command_effect_unknown ->
    "The remote effect is unconfirmed and its result manifest could not be persisted. Inspect its state before deciding whether to run the command again."
;;

let command_field ran =
  let result =
    match ran.observed with
    | Command_result_observed -> ran.exit.command_result
    | Command_effect_unknown -> Keeper_command_result.Effect_unknown
    | Command_request_not_sent | Command_refused _ -> Keeper_command_result.Unknown
  in
  Keeper_command_result.evidence_field result
;;

(* The command was dispatched and its result cannot be handed over whole. *)
let lost ran ~code message =
  Keeper_tool_execution.failure
    ~class_:Tool_result.Runtime_failure
    ~metadata:(Keeper_tool_outcome_metadata.execution_evidence_metadata [ command_field ran ])
    ~effect_disposition:(effect_disposition ran)
    (Keeper_tool_shared_runtime.error_json
       ~fields:
         ([ "typed", `Bool true
          ; "code", `String code
          ; "status", status ran
          ; "output", `String (String_util.sanitize_utf8 ran.output)
          ; execution_time_field, `Int ran.elapsed_ms
          ]
          @ (Receipts.evidence_field ran.receipts :: ran.location)
          @ ran.conditions)
       message)
;;

(* The result this call answers with, for the output fields a publication
   chose. *)
let result_with ran (publication : Files.publication) completeness_evidence =
  let failure = dispatch_failure ran in
  let timeout_fields =
    match ran.observed with
    | Command_result_observed -> ran.exit.timeout_fields
    | Command_request_not_sent | Command_refused _ | Command_effect_unknown -> []
  in
  (* [execution_location] stays with the model: it is the observation channel
     for where a call ran. So do the conditions it ran under, read beside the
     exit they may explain (#32799). *)
  let data =
    `Assoc
      ([ "ok", `Bool (Option.is_none failure && ran.exit.ok); "status", status ran ]
       @ Receipts.model_fields ~shim_route:ran.shim_route ran.receipts
       @ ran.location
       @ ran.conditions
       @ ran.advice
       @ timeout_fields
       @ publication.fields
       @ [ "typed", `Bool true; execution_time_field, `Int ran.elapsed_ms ])
  in
  (* The same call's audit fields: tool-result metadata reaches the tool-call
     ledger as [execution_evidence] and is not part of a direct call's provider
     request (#39035). The execution conditions are in the payload as well;
     they stay here because a payload stored as a blob reaches the ledger's
     route evidence as a marker, not as these fields (#32799). *)
  let handler_stored =
    match publication.placed with
    | Files.Stored_as_artifacts -> true
    | Files.Returned_inline -> false
  in
  let metadata =
    Keeper_tool_outcome_metadata.execution_evidence_metadata
      ([ command_field ran
       ; Receipts.evidence_field ran.receipts
       ; "compared_output_bytes", `Int publication.compared_output_bytes
       ; "handler_stored", `Bool handler_stored
       ]
       @ completeness_evidence
       @ ran.conditions
       @ ran.labels)
  in
  match failure with
  | Some message ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Dependency_unavailable
      ~effect_disposition:(effect_disposition ran)
      ~start_time:ran.started
      ~data
      ~metadata
      message
  | None -> Tool_result.make_ok ~tool_name ~start_time:ran.started ~data ~metadata ()
;;

(* Captured text, for a dispatch that left no files. *)
let publish_text ran (placement : Files.placement) =
  let inline =
    match placement with
    | Inline_when_at_most ceiling_bytes ->
      String.length ran.output <= ceiling_bytes && String_util.is_valid_utf8 ran.output
    | Stored -> false
  in
  let publication placed fields =
    Ok
      { Files.fields
      ; placed
      ; compared_output_bytes = String.length ran.output
      ; release_sources = (fun () -> ())
      }
  in
  if inline
  then publication Files.Returned_inline [ "output", `String ran.output ]
  else (
    try
      let store = Tool_blob_store.create ~base_path:ran.base_path in
      let stored bytes = Tool_blob_store.put_durable store ~bytes ~mime:"text/plain" in
      let output = stored ran.output in
      let stdout =
        if String.equal ran.stdout ran.output then output else stored ran.stdout
      in
      let stderr =
        if String.equal ran.stderr ran.output then output
        else if String.equal ran.stderr ran.stdout then stdout
        else stored ran.stderr
      in
      publication
        Files.Stored_as_artifacts
        (Files.stream_artifact_fields ~output ~stdout ~stderr)
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> Error (Files.Persistence_failed (Printexc.to_string exn)))
;;

(* The output placed, and the result that carries it so.

   Published files mark themselves "complete" in the fields the model reads. A
   lane that failed and a command another tool answered leave none, and
   captured text carries no proof that both streams reached EOF, so its marker
   is recorded as evidence only (#39035). *)
let publish ran placement =
  let answered completeness_evidence publication =
    publication, result_with ran publication completeness_evidence
  in
  match ran.output_files with
  | Some files ->
    Files.publish ~placement ~base_path:ran.base_path ~redaction:ran.redaction files
    |> Result.map (answered [])
  | None ->
    publish_text ran placement
    |> Result.map (answered [ "output_completeness", `String "capture_only" ])
;;

(* Output within the lane's ceiling can still make a result that is not: JSON
   escaping and the status fields are added around it. That result would be
   stored whole and reach the model as a preview of escaped JSON. The
   projection is asked about the result itself, and the output is stored when
   the answer is no, so the model reads the exit status beside the output's
   reference (#55433).

   The result with the output inline is already a complete answer. When the
   output cannot be stored that answer is kept, and the projection then stores
   it whole or reports the store's failure, as it did before this question was
   asked. *)
let publish_to_fit ran =
  let ceiling = Tool_output.inline_ceiling_bytes ran.projection in
  match publish ran (Files.Inline_when_at_most ceiling) with
  | Ok ({ Files.placed = Files.Returned_inline; _ }, result) as inline
    when not (Tool_bridge.fits_inline ~model_projection:ran.projection result) ->
    (match publish ran Files.Stored with
     | Ok _ as stored -> stored
     | Error detail ->
       Log.Keeper.warn
         ~keeper_name:ran.keeper_name
         "execute output could not be stored beside its result, which carries it inline: %s"
         (Files.error_to_string detail);
       inline)
  | (Ok ({ Files.placed = Files.Returned_inline | Files.Stored_as_artifacts; _ }, _) | Error _)
    as chosen -> chosen
;;

(* An output too large to return inline leaves the payload with its exit
   status, where it ran and the three artifact references with their previews.
   That payload is small, so it goes to the model beside the manifest's
   reference instead of as the reference alone: the model reads whether the
   command succeeded without a second call. The projection falls back to the
   reference when the payload does not fit the lane.

   A dispatch with no trustworthy result keeps the reference alone. Its
   recorded output is replayed to the Keeper as the detail of a failed call
   ([Keeper_own_recent_actions]), a place written for a refusal's short text
   and not for a result payload. *)
let manifest_projection ran =
  match ran.observed with
  | Command_result_observed -> Tool_output.Inline_with_structured_diagnostic
  | Command_request_not_sent | Command_refused _ | Command_effect_unknown ->
    Tool_output.Reference_only
;;

let execution ran =
  match publish_to_fit ran with
  | Error detail ->
    Log.Keeper.warn
      ~keeper_name:ran.keeper_name
      "execute output artifact persistence failed: %s"
      (Files.error_to_string detail);
    lost ran ~code:(Files.error_code detail) (output_lost_message ran)
  | Ok (publication, result) ->
    (match
       Tool_bridge.attach_artifact_manifest
         ~projection:(manifest_projection ran)
         ~base_path:ran.base_path
         result
     with
     | Ok result ->
       publication.release_sources ();
       Keeper_tool_execution.of_tool_result result
     | Error _ ->
       lost ran ~code:"execute_result_manifest_failed" (manifest_lost_message ran))
;;
