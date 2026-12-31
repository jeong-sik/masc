(* See keeper_surface_post_record.mli. *)

type service =
  | Slack
  | Discord
[@@deriving enumerate]

let service_label = function
  | Slack -> "slack"
  | Discord -> "discord"
;;

let service_of_label label =
  List.find_opt (fun service -> String.equal (service_label service) label) all_of_service
;;

type posted =
  { service : service
  ; has_receipt : bool
  ; approval_ref : Agent_core_sha256.t option
  }

type t =
  | Posted of posted
  | Failed of Tool_result.failure_effect_disposition

let text = Safe_ops.json_string_opt

let is_post row =
  text "record_kind" row = Some "tool_call" && text "tool" row = Some "keeper_surface_post"
;;

let approval_ref row =
  Option.bind (text "post_approval_ref" row) (fun raw ->
    Result.to_option (Agent_core_sha256.of_hex raw))
;;

let posted_of_row row =
  (* The model-facing reply can be cut or replaced by a blob marker. Never
     parse a preview or rely on a host's success tag alone. *)
  match text "disposition" row, text "output" row with
  | Some "completed", Some output
    when is_post row
         && Option.is_none (Safe_ops.json_member_opt "truncated_to" row)
         && Tool_result.recorded_call_outcome row = Tool_result.Recorded_succeeded ->
    (match Yojson.Safe.from_string output with
     | `Assoc fields ->
       let service =
         match List.assoc_opt "surface" fields with
         | Some (`String label) -> service_of_label label
         | Some _ | None -> None
       in
       let receipt = List.assoc_opt "message_id" fields in
       (match service, receipt with
        | Some service, (None | Some (`String _))
          when List.assoc_opt "status" fields = Some (`String "posted")
               && List.length fields = (if Option.is_some receipt then 3 else 2) ->
          let posted has_receipt = Some { service; has_receipt; approval_ref = approval_ref row } in
          (match receipt with
           | None -> posted false
           | Some (`String id) when String.trim id <> "" -> posted true
           | Some _ -> None)
        | _ -> None)
     | _ -> None
     | exception Yojson.Json_error _ -> None)
  | _ -> None
;;

let of_row row =
  if not (is_post row)
  then None
  else (
    match Tool_result.recorded_call_outcome row with
    | Tool_result.Recorded_succeeded -> Option.map (fun post -> Posted post) (posted_of_row row)
    | Tool_result.Recorded_failed ->
      Option.bind (text "post_failure_effect" row) Tool_result.failure_effect_disposition_of_string
      |> Option.map (fun disposition -> Failed disposition)
    | Tool_result.Recorded_deferred
    | Tool_result.Recorded_unsettled
    | Tool_result.Recorded_malformed -> None)
;;
