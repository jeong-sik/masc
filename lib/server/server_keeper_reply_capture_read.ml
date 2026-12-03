module Snapshot = Keeper_provider_input_snapshot
module Physical = Keeper_chat_history_page

type error = Not_found | Unavailable

type capture =
  | Legacy of Ids.Turn_ref.t option
  | Unobserved of Ids.Turn_ref.t
  | Storage_failed of Ids.Turn_ref.t
  | Capture_unavailable of Ids.Turn_ref.t
  | Captured of { turn_ref : Ids.Turn_ref.t; manifest : Snapshot.manifest }

type receipt =
  { turn_ref : Ids.Turn_ref.t option
  ; availability : Keeper_reply_capture.availability option
  }

type cached_receipt =
  { key : string * string
  ; stamp : string
  ; receipt : receipt
  }

(* These slots retain only validated journal identities. A hash collision
   may force a reread. Captures, authorization and negative reads stay out. *)
let receipt_slots : cached_receipt option Atomic.t array =
  Array.init 128 (fun _ -> Atomic.make None)

let read_receipt ~base_dir ~keeper ~reply_id =
  let open Result.Syntax in
  let* rows, source =
    Keeper_chat_store.load_captured_with_source_result
      ~base_dir ~keeper_name:keeper
      ~select:(fun row -> String.equal row.id reply_id)
    |> Result.map_error (fun _ -> Unavailable)
  in
  let receipt =
    match rows with
    | [] -> Error Not_found
    | _ :: _ :: _ -> Error Unavailable
    | [ row ] ->
      let reply = Keeper_chat_store.captured_row_message row in
      if reply.role <> Keeper_chat_store.Role.Assistant
         || reply.disposition <> Keeper_chat_store.Conversation
      then Error Not_found
      else Ok { turn_ref = reply.turn_ref; availability = reply.reply_capture }
  in
  let+ receipt = receipt in
  receipt, source
;;

let current_stamp ~path stamp =
  match Physical.inspect_source ~path with
  | Ok source -> String.equal stamp (Physical.source_fingerprint source)
  | Error _ -> false
;;

let resolve_receipt ~base_dir ~keeper ~reply_id =
  let path = Keeper_chat_store.chat_path ~base_dir ~keeper_name:keeper in
  let key = path, reply_id in
  let slot = receipt_slots.(Hashtbl.hash key mod Array.length receipt_slots) in
  let previous = Atomic.get slot in
  match previous with
  | Some { key = cached_key; stamp; receipt } when cached_key = key && current_stamp ~path stamp ->
    Ok receipt
  | Some _ | None ->
    let open Result.Syntax in
    let* receipt, source = read_receipt ~base_dir ~keeper ~reply_id in
    Option.iter (fun source ->
      let stamp = Physical.source_fingerprint source in
      ignore (Atomic.compare_and_set slot previous (Some { key; stamp; receipt }))) source;
    Ok receipt
;;

let resolve ~(config : Workspace.config) ~keeper ~reply_id ~expected_turn =
  let open Result.Syntax in
  let* { turn_ref; availability } = resolve_receipt ~base_dir:config.base_path ~keeper ~reply_id in
  if Option.exists
       (fun expected -> not (Option.exists (Ids.Turn_ref.equal expected) turn_ref))
       expected_turn
  then Error Not_found
  else
    match availability, turn_ref with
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
