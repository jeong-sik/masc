module AC = Patchbay_addon_chain
module AD = Patchbay_addon_driver

let ( let* ) = Result.bind

type emit = Patchbay_signal.trigger_envelope -> (unit, string) result

let requester = "patchbay_runtime"

(* The ledger reads a receipt and writes it back in two steps. Only this
   module writes receipts, so one mutex keeps those steps from interleaving.
   It is released before a signal is published: publishing can reach another
   [in.act] cable, which takes it again. *)
let ledger_mutex = Eio.Mutex.create ()
let with_ledger f = Eio.Mutex.use_ro ledger_mutex f

let lane ~(config : Workspace.config) : AD.lane =
  let call operation body =
    Lane_addon_runtime.dispatch ~caller:requester
      ~access:Lane_addon_sources.Operator_configuration ~config ~operation body
  in
  { inspect =
      (fun () ->
        call Lane_addon_runtime.Inspect (`Assoc [])
        |> Result.map_error Lane_addon_runtime.error_to_string)
  ; act =
      (fun body ->
        match call Lane_addon_runtime.Act body with
        | Ok json -> Ok json
        | Error (Lane_addon_runtime.Request_rejected detail)
        | Error (Lane_addon_runtime.Policy_rejected detail) ->
            Error (AD.Act_refused detail)
        | Error (Lane_addon_runtime.Runtime_failed detail) ->
            Error (AD.Act_failed detail))
  ; action_status =
      (fun ~instance_id ~request_id ->
        Lane_addon_runtime.retained_action ~config ~instance_id ~request_id
        |> Result.map (Option.map Lane_addon_action.to_json))
  }

(* The same request always publishes the same event id, so a signal sent again
   after a restart is the one the engine already knows. The add-on and the
   action come from the receipt, where the driver's jack also comes from. *)
let completed_envelope (receipt : AC.chain_receipt)
    ~(output_ref : Patchbay_first_class.payload_ref) =
  let* digest = AC.hex_digest_of_request_id receipt.request_id in
  Ok
    (Patchbay_producer.envelope
       (Patchbay_producer.Addon_action_completed
          { event_id = "pb-addon-act-" ^ digest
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

let conclude ~masc_dir ~(emit : emit) ~request_id
    (step : (AD.progress option, string) result) =
  let result =
    let* progress = step in
    match progress with
    | None | Some (AD.Waiting_on_worker _) -> Ok ()
    | Some (AD.Closed receipt) ->
        log_closed receipt;
        Ok ()
    | Some (AD.Owes_completed_signal { receipt; out_jack = _; output_ref }) ->
        let* envelope = completed_envelope receipt ~output_ref in
        let* () = emit envelope in
        let* (_ : AC.chain_receipt) =
          with_ledger (fun () ->
              AC.mark_emitted ~masc_dir ~request_id:receipt.request_id)
        in
        Ok ()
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
  with_ledger (fun () ->
      AD.advance_request ~masc_dir ~lane:(lane ~config) ~request_id)

let dispatch_act ~(config : Workspace.config) ~emit (req : AD.request) =
  let masc_dir = Workspace.masc_dir config in
  let request_id = req.request_id in
  guarded ~what:("addon act dispatch request_id=" ^ request_id) (fun () ->
      match
        with_ledger (fun () -> AD.dispatch ~masc_dir ~lane:(lane ~config) req)
      with
      | Ok (AD.Not_dispatched AD.No_live_instance) ->
          Log.Keeper.warn
            "patchbay_addon_host: addon act not sent, no live instance \
             patch=%s cable=%s target=%s/%s action=%s request_id=%s"
            req.patch_id req.cable_id req.run_id req.installation_id
            req.action_id request_id
      | Ok (AD.Not_dispatched (AD.Ambiguous_instances instance_ids)) ->
          Log.Keeper.warn
            "patchbay_addon_host: addon act not sent, %d live instances \
             patch=%s cable=%s target=%s/%s action=%s request_id=%s"
            (List.length instance_ids)
            req.patch_id req.cable_id req.run_id req.installation_id
            req.action_id request_id
      | Ok (AD.Dispatched progress) ->
          conclude ~masc_dir ~emit ~request_id (Ok (Some progress))
      | Error detail ->
          (* [Act] may have reached the worker without an answer. Reading its
             receipt now settles which, and nothing is sent a second time. *)
          Log.Keeper.warn "patchbay_addon_host: addon act request_id=%s: %s"
            request_id detail;
          conclude ~masc_dir ~emit ~request_id
            (advance ~config ~masc_dir ~request_id))

let settle ~(config : Workspace.config) ~emit ~request_id =
  let masc_dir = Workspace.masc_dir config in
  guarded ~what:("addon act settle request_id=" ^ request_id) (fun () ->
      conclude ~masc_dir ~emit ~request_id
        (advance ~config ~masc_dir ~request_id))

(* Length-prefixed, so two different lists of parts never give the same bytes. *)
let digest_of_parts parts =
  AC.sha256_hex
    (String.concat ""
       (List.map (fun part -> Printf.sprintf "%d:%s" (String.length part) part) parts))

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
  let sequence = string_of_int seq in
  match Patchbay_first_class.validate_out_jack jack with
  | Error _ -> None
  | Ok () -> (
      match
        AC.make_observation_output_ref ~run_id ~installation_id ~output_id
          ~revision_digest:(digest_of_parts [ instance_id; sequence ])
      with
      | Error _ -> None
      | Ok output_ref ->
          Some
            (Patchbay_producer.envelope
               (Patchbay_producer.Addon_output_committed
                  { event_id =
                      "pb-addon-out-"
                      ^ digest_of_parts [ instance_id; sequence; output_id ]
                  ; run_id
                  ; installation_id
                  ; output_id
                  ; output_ref
                  })))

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
            output_envelope ~run_id ~installation_id ~instance_id ~seq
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
                  { receipt; out_jack = _; output_ref = _ } ->
                  settle ~config ~emit ~request_id:receipt.request_id)
            owed)
