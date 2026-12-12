module AC = Patchbay_addon_chain
module AD = Patchbay_addon_driver
module E = Patchbay_engine

let ( let* ) = Result.bind

type emit = Patchbay_signal.trigger_envelope -> (unit, string) result

let requester = Lane_addon_runtime.patchbay_action_requester

(* The ledger reads a receipt and writes it back in two steps. Only this
   module writes receipts, so one mutex keeps those steps from interleaving.
   It is released before a signal is published: publishing can reach another
   [in.act] cable, which takes it again. *)
let ledger_mutex = Eio.Mutex.create ()
let with_ledger f = Eio.Mutex.use_ro ledger_mutex f

let with_request ~config ~masc_dir ~request_id f =
  let* path = AC.receipt_path ~masc_dir ~request_id in
  Workspace_utils.with_file_lock config path (fun () -> with_ledger f)

let before_act_admission : (unit -> unit) Eio.Fiber.key = Eio.Fiber.create_key ()

let ready_instances ~config ~executor (req : AD.request) =
  Lane_addon_runtime.ready_patchbay_instances ~config ~run_id:req.run_id
    ~installation_id:req.installation_id ~action_id:req.action_id ~executor

let lane ?selection ~(config : Workspace.config) () : AD.lane =
  { ready_instances =
      (fun () -> match selection with
        | None -> []
        | Some (req, Lane_addon_runtime.Package_at_revision revision) ->
            ready_instances ~config ~executor:(Package_at_revision revision) req
        | Some (req, Host_webhook _) -> ready_instances ~config ~executor:(Host_webhook ()) req)
  ; act =
      (fun body ->
        let dispatch = match selection with
          | None -> Error (Lane_addon_runtime.Request_rejected "receipt recovery cannot submit an action")
          | Some ((req : AD.request), executor) ->
              Option.iter (fun hook -> hook ()) (Eio.Fiber.get before_act_admission);
              Lane_addon_runtime.dispatch_patchbay_act ~config ~run_id:req.run_id
                ~installation_id:req.installation_id ~action_id:req.action_id ~executor body in
        match dispatch with
        | Ok (Lane_addon_runtime.Admitted json) -> Ok json
        | Ok Lane_addon_runtime.Worker_unavailable -> Error AD.Worker_unavailable
        | Error (Lane_addon_runtime.Request_rejected detail)
        | Error (Lane_addon_runtime.Policy_rejected detail) ->
            Error (AD.Act_refused detail)
        | Error (Lane_addon_runtime.Runtime_failed detail) ->
            Error (AD.Act_failed detail))
  ; action_status =
      (fun ~instance_id ~request_id ->
        let* retained = Lane_addon_runtime.retained_action ~config ~instance_id ~request_id in
        match retained with
        | None -> Ok None
        | Some receipt when String.equal receipt.requester requester ->
            Ok (Some (Lane_addon_action.to_json receipt))
        | Some _ -> Error "Lane action receipt belongs to a different requester")
  }

(* The source and its work identity come from the committed native receipt. *)
let completed_envelope (receipt : AC.chain_receipt)
    ~(output_ref : Patchbay_first_class.payload_ref) =
  let* event_id = AC.completed_event_id ~request_id:receipt.request_id in
  Ok
    (Patchbay_producer.envelope
       (Patchbay_producer.Addon_action_completed
          { event_id
          ; parents = Option.value ~default:[] receipt.input_causes
          ; run_id = receipt.run_id
          ; installation_id = receipt.installation_id
          ; action_id = receipt.action_id
          ; subject_key = receipt.subject_key
          ; output_ref
          ; subject_ref = receipt.subject_ref
          }))

let log_closed (receipt : AC.chain_receipt) =
  match receipt.phase with
  | AC.Emitted (AC.Action_aborted { reason }) ->
      Log.Keeper.warn
        "patchbay_addon_host: addon act closed without a completed signal \
         patch=%s cable=%s target=%s/%s action=%s request_id=%s: %s"
        receipt.patch_id receipt.cable_id receipt.run_id receipt.installation_id
        receipt.action_id receipt.request_id reason
  | AC.Emitted (AC.Action_confirmed _)
  | AC.Waiting_for_worker | AC.Preparing_dispatch | AC.Dispatched_to_worker
  | AC.Settled_pending_emit _ ->
      ()

type terminal_receiver = {
  receive : config:Workspace.config -> subject_inputs:Patchbay_frozen_input.t list ->
    Patchbay_signal.trigger_envelope -> (bool, string) result;
  forget : config:Workspace.config -> event_id:string -> (unit, string) result;
  after_release : config:Workspace.config -> event_id:string -> (unit, string) result;
}

let terminal_receiver = Atomic.make {
  receive = (fun ~config:_ ~subject_inputs:_ _ -> Error "Add-on terminal receiver is not installed");
  forget = (fun ~config:_ ~event_id:_ -> Error "Add-on terminal receiver is not installed");
  after_release = (fun ~config:_ ~event_id:_ -> Error "Add-on terminal receiver is not installed");
}
let install_terminal_receiver ~receive ~forget ~after_release =
  Atomic.set terminal_receiver {receive; forget; after_release}

let before_terminal_ack : (unit -> (unit, string) result) Eio.Fiber.key = Eio.Fiber.create_key ()
let terminal_pending : (unit -> unit) Eio.Fiber.key = Eio.Fiber.create_key ()

(* A producer can race a recovery that already read the same owed step. Refresh
   the receipt under a separate, process-lifetime publication claim so that a
   late publisher cannot re-offer an event after ACK and release. The native
   receipt lock and the engine lock are never held over downstream delivery. *)
let with_publication ~masc_dir ~request_id f =
  let* path = AC.receipt_path ~masc_dir ~request_id in
  match File_lock_eio.try_with_liveness_lock ~lock_path:(path ^ ".publication") f with
  | Error err -> Error (File_lock_eio.durable_lock_error_to_string err)
  | Ok Held_elsewhere -> Ok None
  | Ok (Claimed result) -> result

(* Engine delivery ends when the native ledger owns the action. Until
   the engine accepts the result, the worker notification can only speed up
   reconciliation. Recovery rebuilds this index from the durable receipts. *)
type retry = Scan_receipts | Worker_result of string | Terminal_transfer of string

module Publications = Set.Make (struct
  type t = string * retry
  let compare = Stdlib.compare
end)

let transfer_retries = Atomic.make Publications.empty
let remember key = Atomic_util.update transfer_retries (Publications.add key)
let release key = Atomic_util.update transfer_retries (Publications.remove key)
let pending key = Publications.mem key (Atomic.get transfer_retries)

let publish_terminal ~config ~request_id ~acknowledged_event =
  let masc_dir = Workspace.masc_dir config in
  let key = masc_dir, Terminal_transfer request_id in
  if Option.is_none acknowledged_event then
    Atomic_util.update transfer_retries (fun retries ->
      Publications.add key (Publications.remove (masc_dir, Worker_result request_id) retries));
  let receiver = Atomic.get terminal_receiver in
  let* pending = with_publication ~masc_dir ~request_id (fun () ->
    let* current = AC.read_receipt ~masc_dir ~request_id in
    let* row = Option.to_result ~none:"Add-on terminal receipt is absent" current in
    let* emitted, revision_digest = match row.phase with
      | AC.Emitted (AC.Action_confirmed {result_revision_digest}) -> Ok (true, result_revision_digest)
      | AC.Settled_pending_emit (AC.Action_confirmed {result_revision_digest}) -> Ok (false, result_revision_digest)
      | AC.Waiting_for_worker | AC.Preparing_dispatch | AC.Dispatched_to_worker
      | AC.Settled_pending_emit (AC.Action_aborted _) | AC.Emitted (AC.Action_aborted _) ->
          Error "Add-on terminal does not have a confirmed native result" in
    let* output_ref = AC.make_action_completed_ref ~run_id:row.run_id
        ~installation_id:row.installation_id ~action_id:row.action_id ~revision_digest in
    let* event = completed_envelope row ~output_ref in
    let* () = match acknowledged_event with
      | Some ack when ack <> event -> Error "Add-on ACK does not match its native receipt"
      | Some _ | None -> Ok () in
    let forget () = Result.map (fun () -> None) (receiver.forget ~config ~event_id:event.event_id) in
    let* pending = if emitted then forget () else
      let* ready = match acknowledged_event with
        | Some _ -> Ok true
        | None -> receiver.receive ~config ~subject_inputs:row.subject_inputs event in
      if not ready then begin
        Option.iter (fun hook -> hook ()) (Eio.Fiber.get terminal_pending);
        Ok (Some event.event_id)
      end else
      let* () = match Eio.Fiber.get before_terminal_ack with
        | None -> Ok () | Some hook -> hook () in
      let* _ = with_request ~config ~masc_dir ~request_id (fun () ->
        AC.mark_emitted ~masc_dir ~request_id) in
      forget () in
    release key;
    Ok pending) in
  (* A different fiber or process may have completed the last receiver just
     after our snapshot, while its ACK could only see the held claim. Now
     that the OS has released it, recheck only this producer's original row. *)
  match pending with
  | None -> Ok ()
  | Some event_id -> receiver.after_release ~config ~event_id

let acknowledge_terminal ~config (event : Patchbay_signal.trigger_envelope) =
  let* request_id = AC.request_of_completed_event ~event_id:event.event_id in
  publish_terminal ~config ~request_id ~acknowledged_event:(Some event)

module For_testing = struct
  let with_before_act_admission hook f = Eio.Fiber.with_binding before_act_admission hook f
  let with_before_terminal_ack hook f = Eio.Fiber.with_binding before_terminal_ack hook f
  let with_pending_terminal hook f = Eio.Fiber.with_binding terminal_pending hook f
end

let conclude ~config ~request_id (step : (AD.progress option, string) result) =
  let key = Workspace.masc_dir config, Worker_result request_id in
  let result = match step with
    | Error detail -> remember key; Error detail
    | Ok None -> Ok ()
    | Ok (Some (AD.Waiting_on_worker _)) -> remember key; Ok ()
    | Ok (Some (AD.Closed receipt)) ->
        release key;
        log_closed receipt;
        Ok ()
    | Ok (Some (AD.Owes_completed_signal _)) ->
        publish_terminal ~config ~request_id ~acknowledged_event:None
  in
  match result with
  | Ok () -> ()
  | Error detail ->
      Log.Keeper.warn "patchbay_addon_host: addon act request_id=%s: %s"
        request_id detail

(* These run on fibers of the server switch and inside a routing pass, where
   an escaping exception would end more than this one request. *)
let guarded ~what f =
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_addon_host: %s raised: %s" what
        (Printexc.to_string exn)

let advance ~(config : Workspace.config) ~masc_dir ~request_id =
  with_request ~config ~masc_dir ~request_id (fun () ->
    let key = masc_dir, Worker_result request_id in
    let* progress = AD.advance_request ~masc_dir ~lane:(lane ~config ()) ~request_id in
    match progress with
    | Some _ -> Ok progress
    | None when not (pending key) -> Ok None
    | None ->
        (* A temporarily missing ledger cannot release a known request.
           Only explicit non-admission transfers that work back to the engine. *)
        let* receipt = AC.read_receipt ~masc_dir ~request_id in
        match receipt with
        | Some { phase = AC.Waiting_for_worker; _ } -> release key; Ok None
        | None | Some {phase=AC.Preparing_dispatch | Dispatched_to_worker
                             | Settled_pending_emit _ | Emitted _;_} ->
            Error "the pending Add-on receipt is unavailable")

type act_error = Held of E.addon_act_hold | Refused of string

let prepare_lane ~config ~executor ~terminal (req : AD.request) =
  let module W = Patchbay_webhook_outbound in
  match executor with
  | E.Unverified_action -> Error (Held Authority_unverified)
  | E.Package_action _ | E.Webhook_action _ ->
      (match W.prepare ~config ~executor ?terminal req with
       | Ok prepared -> Ok (lane ~selection:(req, prepared) ~config ())
       | Error (W.Fusion_evidence _ as error) -> Error (Refused (W.error_to_string error))
       | Error (W.Binding Identity_unavailable) when ready_instances ~config ~executor:(Host_webhook ()) req = [] ->
           Error (Held Worker_not_ready)
       | Error (W.Binding (Authority_changed | Owner_mismatch | Direction_mismatch
                         | Operator_authority_required | Protocol_mismatch)) -> Error (Held Authority_changed)
       | Error (W.Binding (Identity_unavailable | Binding_unavailable | Configuration_unavailable
                         | Credential_unavailable | Invalid_signature)) -> Error (Held Authority_unavailable))

let accept_act ?inputs ?event ~executor ~(config : Workspace.config) (req : AD.request) =
  let masc_dir = Workspace.masc_dir config in
  let request_id = req.request_id in
  let terminal = Option.bind event Patchbay_webhook_outbound.terminal_of_event in
  (* Once the ledger has custody only reconcile its recorded worker. A
     changed or missing grant cannot suppress an existing confirmation. *)
  let* existing = AC.read_receipt ~masc_dir ~request_id |> Result.map_error (fun s -> Refused s) in
  let* selected = match existing with
    | Some receipt when not (AD.matches_receipt req receipt) ->
        Error (Held Request_target_conflict)
    | Some {phase=AC.Preparing_dispatch | Dispatched_to_worker | Settled_pending_emit _ | Emitted _; _} ->
        Ok (lane ~config ())
    | Some {phase=AC.Waiting_for_worker; _} | None -> prepare_lane ~config ~executor ~terminal req in
  match with_request ~config ~masc_dir ~request_id (fun () ->
          AD.dispatch ?inputs ~masc_dir ~lane:selected req) with
  | Ok (AD.Not_dispatched AD.No_live_instance) -> Error (Held Worker_not_ready)
  | Ok (AD.Not_dispatched AD.Request_target_conflict) -> Error (Held Request_target_conflict)
  | Ok (AD.Not_dispatched (AD.Ambiguous_instances ids)) ->
      Error (Refused ("several live add-on instances: " ^ String.concat ", " ids))
  | Ok (AD.Dispatched progress) ->
      conclude ~config ~request_id (Ok (Some progress));
      Ok ()
  | Error detail ->
      (* A worker may already hold the action. Reconcile its durable request
         on retry. An uncertain outcome cannot release the worker selection. *)
      conclude ~config ~request_id (advance ~config ~masc_dir ~request_id);
      Error (Refused detail)

let settle ~(config : Workspace.config) ~request_id =
  let masc_dir = Workspace.masc_dir config in
  guarded ~what:("addon act settle request_id=" ^ request_id) (fun () ->
      conclude ~config ~request_id
        (advance ~config ~masc_dir ~request_id))

(* One commit of one instance is one revision, and one commit of one output is
   one event. An output whose name no jack can hold gives [None]: no cable
   listens to it by name. *)
let output_envelope ~parents ~run_id ~installation_id ~instance_id ~seq ~output_id =
  let owner = Patchbay_first_class.Mod_addon { run_id; installation_id } in
  let jack =
    { Patchbay_first_class.owner
    ; port = Patchbay_first_class.Out_addon_output output_id
    }
  in
  match Patchbay_first_class.validate_out_jack jack with
  | Error _ -> None
  | Ok () -> (
      let event_id,revision_digest =
        Patchbay_addon_input.observation_identity ~instance_id ~sequence:seq ~output_id in
      match
        AC.make_observation_output_ref ~run_id ~installation_id ~output_id ~revision_digest
      with
      | Error _ -> None
      | Ok output_ref ->
          Some
            (Patchbay_producer.envelope
               (Patchbay_producer.Addon_output_committed
                  { parents; event_id
                  ; run_id
                  ; installation_id
                  ; output_id
                  ; output_ref
                  })))

let requested_outputs ~config ~instance_id (row : Lane_addon_output_source.t) =
  let store = Lane_addon_store.of_config config in
  let* sources,named = Lane_addon_store.committed_output_sources store ~instance_id ~seq:row.sequence in
  let* parents = match row.origin with
    | Lane_addon_output_source.Action request_id ->
        let* running = match sources,named with
          | `Assoc fields,None when List.assoc_opt "kind" fields=Some (`String "lane_action") ->
              (match List.assoc_opt "request" fields with Some raw -> Lane_addon_action.of_json raw
               | None -> Error "committed action observation has no host request")
          | _ -> Error "the committed observation was not produced by this action" in
        if running.requester<>requester || running.instance_id<>instance_id || running.incarnation<>instance_id
           || running.request_id<>request_id || running.state<>Lane_addon_action.Running then
          Error "the original Lane action does not own this committed observation"
        else
          let* receipt = AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id in
          (match receipt with
           | Some r when r.instance_id=instance_id && r.run_id=row.run_id && r.installation_id=row.installation_id ->
               (match running.action with
                | `Assoc fields when List.for_all (fun (name,value) -> List.assoc_opt name fields=Some (`String value))
                       ["patch_id",r.patch_id;"cable_id",r.cable_id;"action_id",r.action_id;"subject_key",r.subject_key] ->
                    Ok r.input_causes
                | _ -> Error "the Lane action differs from the original Patchbay request")
           | Some _ | None -> Error "the committed observation lacks its original Patchbay action receipt")
    | Refresh request_id ->
        if named<>Some request_id then Error "the committed observation was not produced by this refresh" else
        let* receipt = Lane_addon_observation_request.read store ~instance_id ~request_id in
        let roots = Option.bind receipt (fun (accepted : Lane_addon_observation_request.receipt) ->
          match accepted.phase with
          | Queued | Instance_ended -> None
          | Calling seq | Observed seq | Outcome_unknown {seq;_} ->
              if seq = row.sequence then accepted.input_causes else None) in
        (match roots with
         | Some _ -> Ok roots
         | None -> Error "the committed observation lacks its original Patchbay refresh input") in
  Ok (List.filter_map (fun output_id ->
    output_envelope ~parents ~run_id:row.run_id ~installation_id:row.installation_id
      ~instance_id ~seq:row.sequence ~output_id) row.output_ids)

let publish_outputs ~(emit : emit) ~run_id ~installation_id ~instance_id ~seq
    ~output_ids =
  guarded
    ~what:
      (Printf.sprintf "addon output publish %s/%s seq=%d" run_id installation_id
         seq)
    (fun () ->
      List.iter
        (fun output_id ->
          match
            output_envelope ~parents:None ~run_id ~installation_id ~instance_id ~seq
              ~output_id
          with
          | None -> ()
          | Some envelope -> (
              match emit envelope with
              | Ok () -> ()
              | Error detail ->
                  Log.Keeper.warn
                    "patchbay_addon_host: addon output %s/%s.out.%s seq=%d \
                     not published: %s"
                    run_id installation_id output_id seq detail))
        output_ids)

let recover ~(config : Workspace.config) =
  let masc_dir = Workspace.masc_dir config in
  guarded ~what:"addon act recovery" (fun () ->
      remember (masc_dir, Scan_receipts);
      match AC.recover_all ~masc_dir with
      | Error detail ->
          Log.Keeper.warn
            "patchbay_addon_host: addon act receipts not read: %s" detail
      | Ok owed ->
          release (masc_dir, Scan_receipts);
          List.iter
            (function
              | AC.Unreadable_receipt { file; reason } ->
                  (match AC.request_of_receipt_file file with
                   | Ok request_id -> remember (masc_dir, Worker_result request_id)
                   | Error _ -> ());
                  Log.Keeper.warn
                    "patchbay_addon_host: addon act receipt %s unreadable: %s"
                    file reason
              | AC.Reconcile_preparing (receipt : AC.chain_receipt)
              | AC.Poll_worker_status receipt
              | AC.Finalize_aborted receipt
              | AC.Reemit_action_completed
                  { receipt; out_jack = _; output_ref = _ } ->
                  remember (masc_dir, Worker_result receipt.request_id);
                  settle ~config ~request_id:receipt.request_id)
            owed)

let retry_publications ~config =
  let masc_dir = Workspace.masc_dir config in
  Publications.iter (fun ((origin, work) as key) ->
    if String.equal origin masc_dir && pending key then
      match work with
      | Scan_receipts -> recover ~config
      | Worker_result request_id -> settle ~config ~request_id
      | Terminal_transfer request_id ->
          guarded ~what:("Add-on terminal transfer " ^ request_id) (fun () ->
            match publish_terminal ~config ~request_id ~acknowledged_event:None with
            | Ok () -> ()
            | Error detail -> Log.Keeper.warn "Add-on terminal %s still pending: %s" request_id detail))
    (Atomic.get transfer_retries)
