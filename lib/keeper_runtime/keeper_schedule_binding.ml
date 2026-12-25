module State = Keeper_event_queue_state
module Owner = Keeper_event_queue_owner_lock
module Law = Keeper_event_queue_transition_laws.Generation

open Result.Syntax

(* The target queue stores the immutable sender's request. Only the
   receiver can bind it to a local insertion. Issue one receipt per
   insertion, so that a later circuit can coexist with an earlier
   transfer whose outgoing evidence is still in the outbox. *)
type stamp = int64 * int64

let digest fields =
  fields |> List.map (fun s -> `String s) |> (fun values -> `List values)
  |> Yojson.Safe.to_string |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex

let address ~base_path ~keeper_name (transfer : State.accepted_transfer) =
  let* owner = Owner.resolve ~base_path ~keeper_name |> Result.map_error Owner.resolve_error_to_string in
  let name = Keeper_id.Keeper_name.to_string (Owner.keeper_name owner) in
  if not (String.equal name transfer.to_keeper) then Error "schedule receipt belongs to a different Keeper"
  else
    let root = Owner.base_path owner in
    let key = digest
      [ "masc.keeper.schedule.receive.v1"; name; transfer.from_keeper
      ; transfer.operator_operation_id; Keeper_id.Trace_id.to_string transfer.target_trace_id
      ; Int64.to_string transfer.source_incarnation
      ; Agent_core_sha256.to_hex (State.source_snapshot_ref transfer.source) ]
    in
    let directory = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:root) name in
    let path = Filename.concat directory ("schedule-receive-" ^ key ^ ".stamp") in
    Ok (root, path, key)
;;

let encode key (kind, (revision, arrival)) =
  let r = Int64.to_string revision and a = Int64.to_string arrival in
  let action = match kind with Law.Inserted -> "insert" | Law.Attached -> "attach" in
  String.concat "\n" [ action; r; a; digest [key; action; r; a]; "" ]
;;

let read (ownership_root, path, key) =
  let* stored = Fs_compat.load_owned_regular_file ~ownership_root path
    |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string in
  let invalid () = Error ("invalid schedule receiving receipt at " ^ path) in
  match stored with
  | None -> Ok None
  | Some bytes ->
    match String.split_on_char '\n' bytes with
    | [ ("insert" | "attach" as action); r; a; _; "" ] ->
      let kind = if String.equal action "insert" then Law.Inserted else Law.Attached in
      (match Int64.of_string_opt r, Int64.of_string_opt a with
       | Some revision, Some arrival
         when revision >= 0L && (revision > 0L || kind = Law.Attached) && arrival >= 0L ->
         let stored = kind, (revision, arrival) in
         if String.equal bytes (encode key stored) then Ok (Some stored) else invalid ()
       | Some _, Some _ | None, _ | _, None -> invalid ())
    | _ -> invalid ()
;;

let lookup ~base_path ~keeper_name transfer =
  let* target = address ~base_path ~keeper_name transfer in
  let+ stored = read target in
  Option.bind stored (fun (kind, stamp) -> Law.evidence kind stamp)
;;

let earlier a b = Int64.compare a b < 0

let prepare ~base_path ~keeper_name ~previous (transfer : State.accepted_transfer) ~inserted stamp =
  let* ((_, path, key) as target) = address ~base_path ~keeper_name transfer in
  let* stored = read target in
  let kind = if inserted then Law.Inserted else Law.Attached in
  (* A crash after writing the stamp but before installing the snapshot
     must not convert an attachment into a fresh insertion or vice versa. *)
  match stored with
  | Some (old_kind, old) when
      not (Law.resume earlier earlier Int64.equal old_kind kind old stamp
             (fun () -> Lazy.force previous)) ->
    Error ("schedule receiving receipt conflicts with the proposed admission at " ^ path)
  | None | Some _ ->
    Ok (fun () ->
      let* () =
        try Ok (Fs_compat.mkdir_p (Filename.dirname path)) with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn)
      in
      Fs_compat.save_file_atomic_strict path (encode key (kind, stamp)))
;;
