module Transcript = Keeper_transcript_unit

let refused transcript_error =
  let reason, tool_use_ids =
    match transcript_error with
    | Transcript.Invalid_transcript_structure _ -> Keeper_internal_error.Structurally_invalid, []
    | Transcript.Unresolved_tool_results { tool_use_ids } ->
      Keeper_internal_error.Unresolved_tool_results, tool_use_ids
  in
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Incomplete_tool_transcript
       { reason; detail = Transcript.show_provider_transcript_error transcript_error; tool_use_ids })
;;

(* An open tool cycle at dispatch is not corruption. Checkpoint persistence
   stores one on purpose between [After_assistant_collected] and
   [After_tool_results_appended] so recovery knows which calls were in flight,
   and any turn that dies in that window leaves one behind: a provider timeout
   does it without the process ever dying. Rejecting it fails every later turn
   of the lane the same way (#31595), so it is closed with the results that
   boot recovery appends. *)
let closer = function
  | Transcript.Unresolved_tool_results _ -> Some Transcript.close_open_tail
  (* The same missing result, but turns kept appending after the
     interruption, so a later request exposed it in the middle. *)
  | Transcript.Invalid_transcript_structure (Transcript.Overlapping_tool_cycle _) ->
    Some Transcript.close_open_cycles
  (* An orphaned result has no request to attach to, and a request in a
     non-assistant role is not a missing result. *)
  | Transcript.Invalid_transcript_structure
      ( Transcript.Empty_tool_use_id _
      | Transcript.Empty_tool_result_id _
      | Transcript.Message_tool_call_id_mismatch _
      | Transcript.Orphan_tool_result _
      | Transcript.Duplicate_tool_result _
      | Transcript.Unknown_tool_result _
      | Transcript.Non_assistant_tool_use _
      | Transcript.Duplicate_tool_use_id _
      | Transcript.Tool_request_contains_result _
      | Transcript.Non_result_tool_role _ ) -> None
;;

let closed messages =
  match Transcript.validate_provider_transcript messages with
  | Ok () -> Ok messages
  | Error transcript_error ->
    (match Option.map (fun close -> close messages) (closer transcript_error) with
     | Some (Ok { Transcript.messages; closed_tool_use_ids }) ->
       Log.Keeper.info
         "closed %d in-flight tool call(s) an interrupted turn left open: %s"
         (List.length closed_tool_use_ids)
         (String.concat "," closed_tool_use_ids);
       Ok messages
     (* A closer hands back a second break that it cannot answer. *)
     | Some (Error _) | None -> Error (refused transcript_error))
;;

let admit ~checkpoint messages =
  Result.map
    (fun messages ->
       let hold (checkpoint : Agent_core.Checkpoint.t) = { checkpoint with messages } in
       Option.map hold checkpoint, messages)
    (closed messages)
;;
