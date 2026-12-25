module Fleet_ledger = Lane_addon_broadcast_delivery
open Result.Syntax

type fleet_backend = {
  snapshot : config:Workspace.config -> caller:string -> access:Lane_addon_sources.access -> (Lane_addon_broadcast_delivery.sender_authority * string list,string) result;
  project : config:Workspace.config -> sender_authority:Lane_addon_broadcast_delivery.sender_authority -> delivery:Workspace_broadcast.broadcast_delivery ->
    recipient:string -> (unit,string) result;
}
let fleet_backend = ref None
let register_fleet_backend backend = fleet_backend := Some backend

let rec fleet_error_to_string = function
  | Fleet_ledger.Invalid_input e | Corrupt e | Io_error e -> e
  | Conflict -> "Broadcast operation contradicts its durable intention"
  | Unknown_operation -> "Broadcast operation was not admitted"
  | Settlement_failed {primary;cleanup} -> fleet_error_to_string primary ^ "; " ^ cleanup
let fleet_result value = Result.map_error fleet_error_to_string value
let fleet_store m = Fleet_ledger.create ~root:(Filename.concat (Lane_addon_store.root m.Lane_addon_instance.store) "fleet-delivery")
let observe_fleet_settlement (receipt : Fleet_ledger.receipt) =
  Option.iter (fun detail -> Log.Misc.warn "Lane Fleet durable result has descriptor settlement failure: %s" detail)
    receipt.settlement_error
let admit_fleet m ~config ~caller ~access ~request_id evidence =
  let* backend = match !fleet_backend with Some value -> Ok value
    | None -> Error "Fleet delivery host boundary is unavailable" in
  let* fields=Lane_addon_json.object_ evidence in let* content=Lane_addon_json.text fields "message" in
  let* ()=Workspace_broadcast.validate_deferred_fleet_content content
    |> Result.map_error Workspace_broadcast.broadcast_error_to_string in
  let* artifact_sha256=match List.assoc_opt "keeper_artifact" fields with
    | Some value -> (match Tool_output.normalized_artifact_ref_of_json value with
        | Tool_output.Decoded_normalized_artifact_ref reference ->
            Agent_core_sha256.of_hex reference.sha256
            |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> "published evidence artifact is invalid")
        | Not_normalized_artifact_ref | Invalid_normalized_artifact_ref _ -> Error "published evidence artifact is invalid")
    | None -> Error "published evidence artifact is missing" in
  let* operation_id=Fleet_ledger.Request_id.of_string request_id in
  let ledger=fleet_store m in
  let* previous=Lane_addon_instance.offload (fun () -> Fleet_ledger.find ledger ~caller ~operation_id) |> fleet_result in
  let* sender_authority,recipients=match previous with
    | Some receipt -> Ok (receipt.record.payload.sender_authority,receipt.record.payload.recipients)
    | None -> backend.snapshot ~config ~caller ~access in
  let payload : Fleet_ledger.payload = {sender_authority;caller;operation_id;artifact_sha256;content;recipients} in
  let* receipt=Lane_addon_instance.offload (fun () -> Fleet_ledger.admit ledger payload) |> fleet_result in
  observe_fleet_settlement receipt;
  Ok receipt.record
type fleet_commit_error = Fleet_pending_commit of string | Fleet_uncertain_commit of string
let fleet_commit_error_to_string = function Fleet_pending_commit e | Fleet_uncertain_commit e -> e
let commit_fleet m ~config (record : Fleet_ledger.record) =
  let payload=record.payload in
  let request_id=Fleet_ledger.Request_id.to_string record.workspace_request_id in
  let* delivery=match record.workspace with
    | Uncommitted -> Workspace_broadcast.broadcast_once ~fleet_delivery:Workspace_broadcast.Deferred_fleet ~request_id
        config ~from_agent:payload.caller ~content:payload.content
        |> Result.map_error (function
          | Workspace_broadcast.Broadcast_not_persisted e | Broadcast_policy_rejected e -> Fleet_pending_commit e
          | Broadcast_dependency_unavailable e -> Fleet_uncertain_commit e)
    | Committed seq ->
        let* found=Workspace_broadcast.find_broadcast ~request_id config
          ~from_agent:payload.caller ~content:payload.content
          |> Result.map_error (fun e -> Fleet_uncertain_commit (Workspace_broadcast.broadcast_error_to_string e)) in
        (match found with
         | Some delivery when delivery.seq=seq -> Ok delivery
         | Some _ -> Error (Fleet_uncertain_commit "Fleet workspace sequence contradicts durable receipt")
         | None -> Error (Fleet_uncertain_commit "Fleet committed workspace message is unavailable; it was not republished")) in
  let* receipt=Lane_addon_instance.offload (fun () -> Fleet_ledger.commit (fleet_store m)
    ~caller:payload.caller ~operation_id:payload.operation_id ~seq:delivery.seq) |> fleet_result
    |> Result.map_error (fun e -> Fleet_uncertain_commit e) in
  observe_fleet_settlement receipt;
  (* The ledger now owns recovery independently of the requesting client. *)
  Ok {delivery with Workspace_broadcast.fanout_state=Fanout_durable_admitted}
(* These tables are owned by the Eio owner domain. Claim before forking and
   retain the claim through the durable acknowledgement, not just projection.
   No shared I/O lock or recipient await belongs to the Pulse consumer. *)
let fork_fleet_job ~sw ~owners ~key ~label work =
  if not (Hashtbl.mem owners key) then begin
    Hashtbl.add owners key ();
    try
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Fun.protect ~finally:(fun () -> Hashtbl.remove owners key) (fun () ->
          let result = try work () with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn -> Error (Printexc.to_string exn) in
          match result with
          | Ok () -> ()
          | Error detail -> Log.Misc.warn "Lane Fleet %s remains pending: %s" label detail);
        `Stop_daemon)
    with
    | Eio.Cancel.Cancelled _ as exn -> Hashtbl.remove owners key; raise exn
    | exn -> Hashtbl.remove owners key; raise exn
  end

let recover_fleet ~config ~sw = Eio_context.run_on_owner_domain (fun () ->
  let m=Lane_addon_instance.manager config in
  let* backend=match !fleet_backend with Some backend -> Ok backend
    | None -> Error "Fleet delivery host boundary is unavailable" in
  let ledger=fleet_store m in
  let* names=Lane_addon_instance.offload (fun () -> Fleet_ledger.pending_markers ledger) |> fleet_result in
  let current payload =
    let* found=Lane_addon_instance.offload (fun () -> Fleet_ledger.find ledger
      ~caller:payload.Fleet_ledger.caller ~operation_id:payload.operation_id) |> fleet_result in
    match found with
    | Some receipt -> observe_fleet_settlement receipt; Ok receipt.record
    | None -> Error "Fleet admitted operation is unavailable" in
  List.iter (fun marker ->
    fork_fleet_job ~sw ~owners:m.Lane_addon_instance.fleet_journals ~key:marker
      ~label:("journal " ^ marker) (fun () ->
        let outcome=Lane_addon_instance.offload (fun () -> Fleet_ledger.reconcile ledger marker) |> fleet_result in
        match outcome with
        | Error error ->
            Log.Misc.warn "Lane Fleet journal %s isolated: %s"
              marker error;
            Ok ()
        | Ok Fleet_ledger.Retired -> Ok ()
        | Ok (Fleet_ledger.Settled_with_cleanup receipt) ->
            observe_fleet_settlement receipt;
            Ok ()
        | Ok (Fleet_ledger.Pending receipt) ->
            observe_fleet_settlement receipt;
            let payload=receipt.record.payload in
            let operation=payload.caller,Fleet_ledger.Request_id.to_string payload.operation_id in
            fork_fleet_job ~sw ~owners:m.Lane_addon_instance.fleet_operations ~key:operation
              ~label:("operation " ^ snd operation) (fun () ->
                let* record=current payload in
                let* delivery=commit_fleet m ~config record |> Result.map_error fleet_commit_error_to_string in
                List.iter (fun (recipient,state) -> match state with
                  | Fleet_ledger.Accepted -> ()
                  | Pending _ ->
                    fork_fleet_job ~sw ~owners:m.Lane_addon_instance.fleet_recipients ~key:(operation,recipient)
                      ~label:("recipient " ^ recipient ^ " operation " ^ snd operation) (fun () ->
                        (* A scan may predate another job's durable acceptance. Read
                           again after claiming this recipient before projecting it. *)
                        let* latest=current payload in
                        match List.assoc_opt recipient latest.recipients with
                        | Some Fleet_ledger.Accepted -> Ok ()
                        | None -> Error "Fleet recipient is outside the admitted audience"
                        | Some (Pending _) ->
                          let result=try backend.project ~config ~sender_authority:payload.sender_authority
                            ~delivery ~recipient with
                            | Eio.Cancel.Cancelled _ as exn -> raise exn
                            | exn -> Error (Printexc.to_string exn) in
                          let next=match result with Ok () -> Fleet_ledger.Accepted
                            | Error detail -> Fleet_ledger.Pending (Some detail) in
                          let* receipt=Lane_addon_instance.offload (fun () -> Fleet_ledger.recipient_result ledger
                            ~caller:payload.caller ~operation_id:payload.operation_id ~recipient next)
                            |> fleet_result in
                          observe_fleet_settlement receipt;
                          result)) record.recipients;
                Ok ());
            Ok ())) names;
  Ok ())

let prepare_broadcast m ~base_path ~caller ~access ~keeper_caller ~instance_id ~request_id ~row_ids ~freeze =
  let* () = match access with
    | Lane_addon_sources.Operator_configuration -> Ok ()
    | Keeper keeper when String.equal keeper caller -> Ok ()
    | Keeper _ | Unauthenticated -> Error "Broadcast request is unavailable to this caller" in
  let identity = `Assoc ["caller",`String caller;"instance_id",`String instance_id;
    "row_ids",`List (List.sort String.compare row_ids |> List.map (fun id -> `String id))] in
  let input_digest = Lane_addon_store.digest (Yojson.Safe.to_string identity) in
  let request_digest = Lane_addon_store.digest (Yojson.Safe.to_string
    (`List [`String caller;`String request_id])) in
  (* Workspace request IDs carry 16 bytes, encoded as 32 lowercase hex digits. *)
  let broadcast_id = "wmsg-" ^ String.sub request_digest 0 32 in
  Eio.Mutex.use_ro m.Lane_addon_instance.broadcast_mutex (fun () ->
    let* previous = Lane_addon_instance.offload (fun () -> Lane_addon_store.load_broadcast m.Lane_addon_instance.store ~instance_id ~request_id:broadcast_id) in
    match previous with
    | Some previous ->
        let* fields = Lane_addon_json.object_ previous in
        let* visibility = Lane_addon_visibility.visibility_of_fields fields in
        let* () =
          Result.map_error
            Lane_addon_operation.error_to_string
            (Lane_addon_visibility.require_visibility_for_caller
               ~access ~keeper_caller ~scope:Keeper_access_scope.Private_read visibility)
        in
        let* digest = Lane_addon_json.text fields "input_digest" in
        let* saved_request = Lane_addon_json.text fields "request_id" in
        if not (String.equal digest input_digest && String.equal saved_request request_id
          && List.assoc_opt "identity" fields = Some identity)
        then Error "Broadcast identity belongs to different evidence"
        else (match List.assoc_opt "evidence" fields with
          | Some (`Assoc _ as evidence) -> Ok (broadcast_id, evidence)
          | _ -> Error "retained Broadcast record has no exact published evidence")
    | None ->
        let* frozen, visibility = freeze () in
        let* evidence = Lane_addon_instance.offload (fun () -> Lane_addon_store.publish_for_keeper
          ~base_path m.Lane_addon_instance.store frozen) in
        let record = `Assoc ["request_id",`String request_id;"input_digest",`String input_digest;
          "identity",identity;"visibility",Lane_addon_visibility.visibility_to_json visibility;"evidence",evidence] in
        let* () = Lane_addon_instance.offload (fun () -> Lane_addon_store.save_broadcast m.Lane_addon_instance.store
          ~instance_id ~request_id:broadcast_id record) in
        Ok (broadcast_id, evidence))

let fleet_services : (string,unit -> unit) Hashtbl.t = Hashtbl.create 4
let start_fleet_service ~config ~sw ~clock =
  let key=Workspace.masc_dir config in
  if not (Hashtbl.mem fleet_services key) then (
    let active=ref true in
    let consumer : (module Pulse.Consumer) = (module struct
      let name="lane-addon-fleet-delivery"
      let should_act _ = !active
      let on_beat _ = recover_fleet ~config ~sw
    end) in
    let interval=Env_config_runtime_services.Timeouts.maintenance_pulse_interval_sec () in
    let pulse=Pulse.create ~clock
      ~rhythm:{Pulse.base_s=interval;min_s=interval;max_s=interval;quiet=(0,0)}
      ~consumers:[consumer] in
    let stop ()=active:=false;Pulse.shutdown pulse in
    Hashtbl.add fleet_services key stop;
    let m=Lane_addon_instance.manager config in
    m.Lane_addon_instance.fleet_nudge<-(fun () -> Pulse.nudge pulse ~reason:"durable Fleet delivery admitted");
    Eio.Switch.on_release sw (fun () -> stop ();Hashtbl.remove fleet_services key;
      m.Lane_addon_instance.fleet_nudge<-(fun () -> ()));
    Pulse.run ~sw pulse)
