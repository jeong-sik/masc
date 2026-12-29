module State = Keeper_event_queue_state
open Result.Syntax

let digest fields =
  Agent_core_sha256.hex (Yojson.Safe.to_string (`List (List.map (fun s -> `String s) fields)))

type signature_kind = Board_admission | Fork_admission | Task_verdict | Task_verdict_return

let signature_prefix = function
  | Board_admission -> "board-admission-"
  | Fork_admission -> "fork-admission-"
  | Task_verdict -> "task-verdict-"
  | Task_verdict_return -> "task-verdict-return-"
;;

let signature_suffix = ".sha256"

let signature_filename kind ~key = signature_prefix kind ^ key ^ signature_suffix

let holds_digest ~prefix ~suffix text =
  let offset = String.length prefix in
  let length = 2 * Agent_core_sha256.digest_size in
  String.length text = offset + length + String.length suffix
  && String.starts_with ~prefix text
  && String.ends_with ~suffix text
  && Result.is_ok (Agent_core_sha256.of_hex (String.sub text offset length))
;;

let is_signature_filename name =
  String.ends_with ~suffix:signature_suffix name
  && List.exists
       (fun kind -> holds_digest ~prefix:(signature_prefix kind) ~suffix:signature_suffix name)
       [Board_admission; Fork_admission; Task_verdict; Task_verdict_return]
;;

let is_signature_body = holds_digest ~prefix:"" ~suffix:"\n"

let paused_directory ~root ~keeper_name =
  Filename.concat root ("keeper-" ^ Agent_core_sha256.hex keeper_name)

let paused_path ~directory ~operator_operation_id =
  Filename.concat directory ("operation-" ^ Agent_core_sha256.hex operator_operation_id ^ ".json")

(* Older writers could append the runtime directory to a base that
   already included it. The resolver strips a final .masc both before
   and after making a path absolute. Both old locations are evidence
   to investigate, never alternative stores to write or trust. *)
let owner_roots ~base_path =
  let module Owner = Keeper_event_queue_owner_lock in
  let* root = Owner.canonical_base_path base_path |> Result.map_error Owner.resolve_error_to_string in
  let once = Common.masc_dir_from_base_path ~base_path:root in
  Ok (root, [once; Common.masc_dir_from_base_path ~base_path:once])

let schedule_directory ~base_path ~keeper_name =
  let keepers = Common.keepers_runtime_dir_of_base ~base_path in
  Filename.concat (Filename.concat keepers keeper_name) "consumed-schedule-occurrences-v1"

let schedule_path ~base_path ~keeper_name ~occurrence_id =
  Filename.concat (schedule_directory ~base_path ~keeper_name)
    ("occurrence-" ^ Agent_core_sha256.hex occurrence_id ^ ".json")

let read_schedule ~base_path ~keeper_name ~path ~matches =
  let ownership_root = Common.masc_dir_from_base_path ~base_path in
  let fail reason detail =
    Error (Printf.sprintf "schedule occurrence receipt %s at %s: %s" reason path detail)
  in
  match Fs_compat.load_owned_regular_file ~ownership_root path with
  | Error error ->
    fail "unreadable" (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok None -> Ok None
  | Ok (Some text) ->
    let* json =
      try Ok (Yojson.Safe.from_string text) with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> fail "malformed" (Printexc.to_string exn)
    in
    match State.durable_disposition_of_yojson json with
    | Error detail -> fail "invalid" detail
    | Ok (State.Projected_witness witness)
      when matches witness.post_id
           && Keeper_event_queue_operation_owner.witness ~keeper_name witness
           && witness.source_kind = State.Source_schedule_due ->
      Ok (Some witness)
    | Ok (State.Projected_witness _ | State.Current_receipt _) ->
      Error ("schedule occurrence receipt identity mismatch at " ^ path)

(* A point lookup checks the actual ID as well as using its hash to
   select the file. The inventory has only the path to compare.

   The queue asks for it under its owner lock, for every scheduled wake it
   checks. Looking in the three roots and decoding the receipt are one job on a
   system thread. *)
let schedule ~base_path ~keeper_name ~occurrence_id =
  Eio_guard.run_in_systhread ~label:"schedule-occurrence-receipt" @@ fun () ->
  let* base_path, aliases = owner_roots ~base_path in
  let read root =
    let path = schedule_path ~base_path:root ~keeper_name ~occurrence_id in
    read_schedule ~base_path ~keeper_name ~path ~matches:(String.equal occurrence_id)
  in
  let rec check = function
    | [] -> read base_path
    | root :: rest ->
      let* misplaced = read root in
      match misplaced with
      | None -> check rest
      | Some _ ->
        Error ("misplaced schedule receipt at " ^
               schedule_path ~base_path:root ~keeper_name ~occurrence_id)
  in
  check aliases

let check_schedule_file ~base_path ~keeper_name ~path =
  let matches occurrence_id =
    String.equal path (schedule_path ~base_path ~keeper_name ~occurrence_id)
  in
  let* receipt = read_schedule ~base_path ~keeper_name ~path ~matches in
  match receipt with
  | Some _ -> Ok ()
  | None -> Error ("schedule occurrence receipt disappeared at " ^ path)
