module AC = Patchbay_addon_chain
module AD = Patchbay_addon_driver

let ( let* ) = Result.bind

module OS = Patchbay_owed_signals

type emit =
  happened_at:float -> Patchbay_signal.trigger_envelope -> (unit, string) result

let requester = Lane_addon_action_dispatch.patchbay_action_requester

(* The ledger reads a receipt and writes it back in two steps. Only this
   module writes receipts, so one mutex keeps those steps from interleaving.
   It is released before a signal is published: publishing can reach another
   [in.act] cable, which takes it again. *)
let ledger_mutex = Eio.Mutex.create ()
let with_ledger f = Eio.Mutex.use_ro ledger_mutex f

(* The completed signals this server knows a receipt still owes. *)
let owed = OS.create ~compare:String.compare

(* [request] is the request a dispatch sends; a receipt read again sends
   none. [terminal] is the Fusion ending the request was made for, when it was
   made for one, and [prepared] the webhook sender already built for it. *)
let lane ?request ?terminal ?prepared ~(config : Workspace.config) () : AD.lane =
  let inspect () =
    Lane_addon_runtime.dispatch ~caller:requester
      ~access:Lane_addon_sources.Operator_configuration ~config
      ~operation:Lane_addon_operation.Inspect (`Assoc [])
    |> Result.map_error Lane_addon_operation.error_to_string
  in
  { inspect
  ; act =
      (fun body ->
        let sent =
          match request with
          | None ->
              Error
                (Lane_addon_operation.Request_rejected
                   "a receipt read again does not send its action")
          | Some (req : AD.request) ->
              (* For an action a webhook port declares the host posts it, and
                 the package's worker is not called. *)
              let* executor =
                match prepared with
                | Some action -> Ok (Lane_addon_action_dispatch.Host_webhook action)
                | None ->
                    Patchbay_webhook_outbound.executor ~config ?terminal req
                    |> Result.map_error (fun error ->
                           Lane_addon_operation.Policy_rejected
                             (Patchbay_webhook_outbound.error_to_string error))
              in
              Lane_addon_action_dispatch.dispatch_patchbay_act ~config
                ~run_id:req.run_id ~installation_id:req.installation_id
                ~action_id:req.action_id ~executor body
        in
        match sent with
        | Ok (Lane_addon_action_dispatch.Admitted json) -> Ok json
        | Ok Lane_addon_action_dispatch.Worker_unavailable ->
            Error AD.Worker_unavailable
        | Error (Lane_addon_operation.Request_rejected detail)
        | Error (Lane_addon_operation.Policy_rejected detail) ->
            Error (AD.Act_refused detail)
        | Error (Lane_addon_operation.Runtime_failed detail) ->
            Error (AD.Act_failed detail))
  ; action_status =
      (fun ~instance_id ~request_id ->
        let* retained =
          Lane_addon_action_dispatch.retained_action ~config ~instance_id ~request_id
        in
        (* The ledger names only an instance [Inspect] showed live, and an
           instance is live only after its binding record is written. So a
           recorded instance without one had its records removed. *)
        match retained with
        | Lane_addon_action_dispatch.Action_held receipt
          when String.equal receipt.requester requester ->
            Ok (AC.Holds (Lane_addon_action.to_json receipt))
        | Lane_addon_action_dispatch.Action_held _ ->
            Error "Lane action receipt belongs to a different requester"
        | Lane_addon_action_dispatch.No_action_held -> Ok AC.Holds_none
        | Lane_addon_action_dispatch.No_instance_record -> Ok AC.Records_gone)
  }

(* The same request always publishes the same event id, so a signal sent again
   names the row a Keeper's queue already took for it. The
   add-on and the action come from the receipt, where the driver's jack also
   comes from. *)
let completed_envelope (receipt : AC.chain_receipt)
    ~(output_ref : Patchbay_first_class.payload_ref) =
  let* event_id = AC.completed_event_id ~request_id:receipt.request_id in
  Ok
    (Patchbay_producer.envelope
       (Patchbay_producer.Addon_action_completed
          { event_id
          ; run_id = receipt.run_id
          ; installation_id = receipt.installation_id
          ; action_id = receipt.action_id
          ; subject_key = receipt.subject_key
          ; output_ref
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
  | AC.Preparing_dispatch | AC.Dispatched_to_worker
  | AC.Settled_pending_emit _ ->
      ()

(* The completed signal the receipt of [request_id] owes, read from the
   receipt as it stands when this runs: a signal another fiber marked sent
   meanwhile is not routed again. A receipt marked sent, or gone, owes
   nothing. *)
let publish_receipt ~masc_dir ~(emit : emit) ~request_id =
  let* receipt =
    with_ledger (fun () -> AC.read_receipt ~masc_dir ~request_id)
  in
  match receipt with
  | None -> Ok ()
  | Some receipt -> (
      let* step = AC.owed_step receipt in
      match step with
      | Some
          (AC.Reemit_action_completed
             { receipt; out_jack = _; output_ref; settled_at }) ->
          let* envelope = completed_envelope receipt ~output_ref in
          let* () = emit ~happened_at:settled_at envelope in
          let* (_ : AC.chain_receipt) =
            with_ledger (fun () -> AC.mark_emitted ~masc_dir ~request_id)
          in
          Ok ()
      | None
      | Some
          ( AC.Reconcile_preparing _ | AC.Poll_worker_status _
          | AC.Finalize_aborted _ | AC.Unreadable_receipt _ ) ->
          Ok ())

let report ~request_id = function
  | Ok () -> ()
  | Error detail ->
      Log.Keeper.warn "patchbay_addon_host: addon act request_id=%s: %s"
        request_id detail

let conclude ~masc_dir ~(emit : emit) ~request_id
    (step : (AD.progress option, string) result) =
  report ~request_id
    (let* progress = step in
     match progress with
     | Some (AD.Waiting_on_worker _) -> Ok ()
     | None ->
         OS.forget owed ~masc_dir request_id;
         Ok ()
     | Some (AD.Closed receipt) ->
         OS.forget owed ~masc_dir request_id;
         log_closed receipt;
         Ok ()
     | Some
         (AD.Owes_completed_signal
            { receipt; out_jack = _; output_ref = _; settled_at = _ }) ->
         let request_id = receipt.request_id in
         OS.note owed ~masc_dir request_id;
         OS.publish_once owed ~masc_dir ~request_id (fun () ->
             publish_receipt ~masc_dir ~emit ~request_id))

(* These run on fibers of the server switch and inside a routing pass, where
   an escaping exception would end more than this one request. *)
let guarded ~what f =
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_addon_host: %s raised: %s" what
        (Printexc.to_string exn)

let advance ~(config : Workspace.config) ~masc_dir ~request_id =
  let now = Time_compat.now () in
  with_ledger (fun () ->
      AD.advance_request ~masc_dir ~now ~lane:(lane ~config ()) ~request_id)

(* What the add-on did with an [Act] that was just sent. A receipt that
   closed as aborted is the worker's refusal, or a request that could not be
   built. *)
let outcome_of_sent ~request_id : AD.progress -> Patchbay_passage.outcome =
  function
  | AD.Closed { AC.phase = AC.Emitted (AC.Action_aborted { reason }); _ } ->
      Patchbay_passage.Refused { detail = reason }
  | AD.Closed
      { AC.phase =
          ( AC.Emitted (AC.Action_confirmed _)
          | AC.Preparing_dispatch | AC.Dispatched_to_worker
          | AC.Settled_pending_emit _ )
      ; _
      }
  | AD.Waiting_on_worker _ | AD.Owes_completed_signal _ ->
      Patchbay_passage.Delivered { row_id = Some request_id }

(* The webhook sender for a request made for a Fusion ending, built before
   the request takes its receipt: a result that cannot be read then leaves no
   receipt, and the same event sent again starts the action. [None] for any
   other event, for a request that already has its receipt, and for an action
   no webhook port declares. *)
let prepared_for ~config ~masc_dir ~terminal (req : AD.request) =
  match terminal with
  | None -> Ok None
  | Some terminal -> (
      let* existing = AC.read_receipt ~masc_dir ~request_id:req.request_id in
      match existing with
      | Some (_ : AC.chain_receipt) -> Ok None
      | None ->
          Patchbay_webhook_outbound.preflight ~config ~terminal req
          |> Result.map_error Patchbay_webhook_outbound.error_to_string)

let dispatch_act ~(config : Workspace.config) ~emit ~event (req : AD.request) :
    Patchbay_passage.outcome =
  let masc_dir = Workspace.masc_dir config in
  let request_id = req.request_id in
  let terminal = Patchbay_webhook_outbound.terminal_of_event event in
  try
    match
      let* prepared = prepared_for ~config ~masc_dir ~terminal req in
      let now = Time_compat.now () in
      with_ledger (fun () ->
          AD.dispatch ~masc_dir ~now
            ~lane:(lane ~request:req ?terminal ?prepared ~config ())
            req)
    with
    | Ok (AD.Not_dispatched AD.No_live_instance) ->
        Log.Keeper.warn
          "patchbay_addon_host: addon act not sent, no live instance patch=%s \
           cable=%s target=%s/%s action=%s request_id=%s"
          req.patch_id req.cable_id req.run_id req.installation_id
          req.action_id request_id;
        Patchbay_passage.Not_delivered Patchbay_passage.Addon_not_live
    | Ok (AD.Not_dispatched (AD.Ambiguous_instances instance_ids)) ->
        Log.Keeper.warn
          "patchbay_addon_host: addon act not sent, %d live instances \
           patch=%s cable=%s target=%s/%s action=%s request_id=%s"
          (List.length instance_ids)
          req.patch_id req.cable_id req.run_id req.installation_id
          req.action_id request_id;
        Patchbay_passage.Not_delivered Patchbay_passage.Addon_ambiguous
    | Ok (AD.Dispatched progress) ->
        let outcome = outcome_of_sent ~request_id progress in
        conclude ~masc_dir ~emit ~request_id (Ok (Some progress));
        outcome
    | Ok (AD.Continued progress) ->
        conclude ~masc_dir ~emit ~request_id (Ok (Some progress));
        Patchbay_passage.Already_held { row_id = request_id }
    | Error detail ->
        (* [Act] may have reached the worker without an answer. Reading its
           receipt now settles which, and nothing is sent a second time. *)
        Log.Keeper.warn "patchbay_addon_host: addon act request_id=%s: %s"
          request_id detail;
        conclude ~masc_dir ~emit ~request_id
          (advance ~config ~masc_dir ~request_id);
        Patchbay_passage.Refused { detail }
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      (* This runs inside a routing pass, where an escaping exception would
         end more than this one request. *)
      let detail = Printexc.to_string exn in
      Log.Keeper.warn
        "patchbay_addon_host: addon act dispatch request_id=%s raised: %s"
        request_id detail;
      Patchbay_passage.Refused { detail }

let settle ~(config : Workspace.config) ~emit ~request_id =
  let masc_dir = Workspace.masc_dir config in
  guarded ~what:("addon act settle request_id=" ^ request_id) (fun () ->
      conclude ~masc_dir ~emit ~request_id
        (advance ~config ~masc_dir ~request_id))

(* One commit of one instance is one revision, and one commit of one output is
   one event. An output whose name no jack can hold gives [None]: no cable
   listens to it by name. *)
let output_envelope ~run_id ~installation_id ~instance_id ~seq ~output_id =
  let owner = Patchbay_first_class.Mod_addon { run_id; installation_id } in
  let jack =
    { Patchbay_first_class.owner
    ; port = Patchbay_first_class.Out_addon_output output_id
    }
  in
  match Patchbay_first_class.validate_out_jack jack with
  | Error _ -> None
  | Ok () -> (
      match
        AC.make_observation_output_ref ~run_id ~installation_id ~output_id
          ~revision_digest:(AC.observation_revision ~instance_id ~seq)
      with
      | Error _ -> None
      | Ok output_ref ->
          Some
            (Patchbay_producer.envelope
               (Patchbay_producer.Addon_output_committed
                  { event_id =
                      AC.observation_event_id ~instance_id ~seq ~output_id
                  ; run_id
                  ; installation_id
                  ; output_id
                  ; output_ref
                  })))

let publish_outputs ~(emit : Patchbay_signal.trigger_envelope -> unit) ~run_id
    ~installation_id ~instance_id ~seq
    ~output_ids =
  guarded
    ~what:
      (Printf.sprintf "addon output publish %s/%s seq=%d" run_id installation_id
         seq)
    (fun () ->
      List.iter
        (fun output_id ->
          match
            output_envelope ~run_id ~installation_id ~instance_id ~seq
              ~output_id
          with
          | None -> ()
          | Some envelope -> emit envelope)
        output_ids)

let recover ~(config : Workspace.config) ~emit =
  let masc_dir = Workspace.masc_dir config in
  guarded ~what:"addon act recovery" (fun () ->
      match AC.recover_all ~masc_dir with
      | Error detail ->
          Log.Keeper.warn
            "patchbay_addon_host: addon act receipts not read: %s" detail
      | Ok owed ->
          List.iter
            (function
              | AC.Unreadable_receipt { file; reason } ->
                  Log.Keeper.warn
                    "patchbay_addon_host: addon act receipt %s unreadable: %s"
                    file reason
              | AC.Reconcile_preparing (receipt : AC.chain_receipt)
              | AC.Poll_worker_status receipt
              | AC.Finalize_aborted receipt
              | AC.Reemit_action_completed
                  { receipt; out_jack = _; output_ref = _; settled_at = _ } ->
                  settle ~config ~emit ~request_id:receipt.request_id)
            owed)

let publish_owed ~(config : Workspace.config) ~emit =
  let masc_dir = Workspace.masc_dir config in
  List.iter
    (fun request_id ->
      report ~request_id
        (OS.publish_once owed ~masc_dir ~request_id (fun () ->
             publish_receipt ~masc_dir ~emit ~request_id)))
    (OS.listed owed ~masc_dir)
