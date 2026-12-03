module Snapshot = Keeper_provider_input_snapshot

type error = Not_found | Unavailable

type capture =
  | Legacy of Ids.Turn_ref.t option
  | Unobserved of Ids.Turn_ref.t
  | Storage_failed of Ids.Turn_ref.t
  | Capture_unavailable of Ids.Turn_ref.t
  | Captured of { turn_ref : Ids.Turn_ref.t; manifest : Snapshot.manifest }

let resolve ~(config : Workspace.config) ~keeper ~reply_id ~expected_turn =
  let open Result.Syntax in
  let* rows =
    Keeper_chat_store.load_captured_result
      ~base_dir:config.base_path ~keeper_name:keeper
      ~select:(fun row -> String.equal row.id reply_id)
    |> Result.map_error (fun _ -> Unavailable)
  in
  match rows with
  | [] -> Error Not_found
  | _ :: _ :: _ -> Error Unavailable
  | [ row ] ->
    let reply = Keeper_chat_store.captured_row_message row in
    if reply.role <> Keeper_chat_store.Role.Assistant
       || reply.disposition <> Keeper_chat_store.Conversation
       || Option.exists
            (fun expected -> not (Option.exists (Ids.Turn_ref.equal expected) reply.turn_ref))
            expected_turn
    then Error Not_found
    else
      match reply.reply_capture, reply.turn_ref with
      | None, turn_ref -> Ok (Legacy turn_ref)
      | Some _, None -> Error Unavailable
      | Some Keeper_reply_capture.Unobserved, Some turn_ref -> Ok (Unobserved turn_ref)
      | Some Keeper_reply_capture.Storage_failed, Some turn_ref -> Ok (Storage_failed turn_ref)
      | Some (Keeper_reply_capture.Captured id), Some turn_ref ->
        (match Snapshot.read_reply_manifest ~config ~keeper ~turn_ref ~id with
         | Ok manifest when Option.is_some manifest.mf_snapshot.reply_request_node_id ->
           Ok (Captured { turn_ref; manifest })
         | Error (Snapshot.Snapshot_not_found _) -> Ok (Capture_unavailable turn_ref)
         | Ok _
         | Error (Snapshot.Unknown_keeper _ | Store_read_failed _ | Malformed_snapshot _
                 | Part_not_found _ | Invalid_artifact_reference _ | Artifact_read_failed _
                 | Artifact_missing _ | Artifact_length_mismatch _) -> Error Unavailable)
;;

