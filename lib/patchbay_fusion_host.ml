module FR = Patchbay_fusion_receipt
module ES = Fusion_evidence_store
module OS = Patchbay_owed_signals

let ( let* ) = Result.bind

type emit =
  happened_at:float ->
  outcome:string ->
  Patchbay_signal.trigger_envelope ->
  (unit, string) result

type ground = {
  fork : (unit -> unit) -> unit;
  compute :
    graph:Fusion_seat_graph.t option ->
    FR.patchbay_fusion_invocation ->
    (Fusion_orchestrator.compute_outcome, Fusion_seat_graph.error) result;
}

(* A receipt is read and written back in two steps. Only this module writes
   them, so one mutex keeps those steps from interleaving. It is released
   before a signal is published: publishing can reach another
   [in.deliberate] cable, which takes it again. *)
let ledger_mutex = Eio.Mutex.create ()
let with_ledger f = Eio.Mutex.use_ro ledger_mutex f

(* The ends this server knows a receipt still owes the signal of. *)
let owed_signals = OS.create ()

(* The receipts a stopped server left are closed before this process writes
   its first one in the same workspace: a receipt that names a run and no end
   is one such, or a run of this process that has not ended, and only the
   order tells them apart. The table is touched inside the ledger mutex.

   A receipt that could not be recovered is left as it is and answers for its
   own event only: that event is refused or found held, and every other event
   is taken. The next start tries it again. *)
let recovered_dirs : (string, unit) Hashtbl.t = Hashtbl.create 1

let recover_once ~masc_dir =
  if Hashtbl.mem recovered_dirs masc_dir then Ok []
  else
    let* ({ owed; unread } : FR.recovered) =
      FR.recover_all ~masc_dir ~now:(Time_compat.now ())
    in
    Hashtbl.replace recovered_dirs masc_dir ();
    (* Listed here, so a caller that stops before publishing them leaves them
       to the next maintenance tick. *)
    List.iter
      (fun (pending : FR.pending_emission) ->
        OS.note owed_signals ~masc_dir pending.request_id)
      owed;
    List.iter
      (fun (request_id, detail) ->
        Log.Keeper.warn
          "patchbay_fusion_host: receipt not recovered, left as it is \
           request_id=%s: %s"
          request_id detail)
      unread;
    Ok owed

(* A cable's event is routed on the domain where it happened, which for a
   write that came over HTTP is not the one that owns the server switch. From
   there the run is posted to the owning domain, where it is a fiber of that
   switch all the same. *)
let live_ground ~(config : Workspace.config) =
  let* policy = Fusion_config_loader.load ~base_path:config.base_path in
  let* net =
    Option.to_result ~none:"fusion deliberate: the server network is not set"
      (Eio_context.get_net_opt ())
  in
  (* A cable names a profile by its address ({!Patchbay_fusion_wiring}). The
     run takes the profile the policy has under that address. A patch that
     wires the profile's seats runs that wiring, and needs the profile. *)
  let compute ~graph (invocation : FR.patchbay_fusion_invocation) =
    Eio.Switch.run @@ fun run_sw ->
    let run invocation =
      match graph with
      | None ->
          Ok
            (Fusion_orchestrator.compute_for_patch ~base_dir:config.base_path
               ~sw:run_sw ~net ~policy ~invocation)
      | Some graph ->
          Fusion_orchestrator.compute_graph_for_patch
            ~base_dir:config.base_path ~sw:run_sw ~net ~policy ~graph
            ~invocation
    in
    match
      ( Result.bind
          (Patchbay_first_class.validate_slug invocation.preset)
          (Patchbay_fusion_wiring.lookup_profile ~policy),
        graph )
    with
    | Error detail, (Some (_ : Fusion_seat_graph.t) | None) ->
        Error (Fusion_seat_graph.Profile_unavailable detail)
    | Ok None, Some (_ : Fusion_seat_graph.t) ->
        Error
          (Fusion_seat_graph.Profile_unavailable
             ("unknown Fusion profile: " ^ invocation.preset))
    | Ok None, None -> run invocation
    | Ok (Some profile), (Some (_ : Fusion_seat_graph.t) | None) ->
        run (FR.with_configured_preset invocation profile)
  in
  match
    (Eio_context.get_owner_root_switch_opt (), Eio_context.owner_post ())
  with
  | Some sw, (Some _ | None) ->
      Ok
        {
          fork =
            (fun work ->
              try
                Eio.Switch.check sw;
                Eio.Fiber.fork ~sw work
              with Eio.Cancel.Cancelled _ -> ());
          compute;
        }
  | None, Some post -> Ok { fork = post; compute }
  | None, None -> Error "fusion deliberate: no server switch takes the run"

(* How a deliberation ended. *)
type ending =
  | Settled of Fusion_types.deliberation_evidence
  | Degraded of ES.degrade_reason

let ending_of_outcome :
    (Fusion_orchestrator.compute_outcome, Fusion_seat_graph.error) result ->
    ending = function
  | Error (Fusion_seat_graph.Policy_denied reason)
  | Ok (Fusion_orchestrator.Compute_denied reason) ->
      Degraded (ES.Gate_denied reason)
  | Error
      (( Fusion_seat_graph.Profile_unavailable _
       | Fusion_seat_graph.Unknown_seat _ | Fusion_seat_graph.Invalid_cable _
       | Fusion_seat_graph.Duplicate_cable _ | Fusion_seat_graph.Cycle _
       | Fusion_seat_graph.Missing_output | Fusion_seat_graph.Multiple_outputs
       | Fusion_seat_graph.Unreachable_output
       | Fusion_seat_graph.Panel_results_mismatch _ ) as reason) ->
      Degraded
        (ES.Invalid_seat_graph (Fusion_seat_graph.error_to_string reason))
  | Ok (Fusion_orchestrator.Computed evidence) -> (
      match evidence.judge with
      | Ok (_ : Fusion_types.judge_synthesis) -> Settled evidence
      | Error (Fusion_types.Panels_unavailable skip) ->
          Degraded (ES.Panel_quorum_skipped skip)
      | Error
          (( Fusion_types.Timeout | Fusion_types.Provider_error _
           | Fusion_types.Empty_response _ | Fusion_types.Empty_result
           | Fusion_types.Build_error _ | Fusion_types.Parse_error _
           | Fusion_types.Unknown_route _ | Fusion_types.Route_unavailable _
           | Fusion_types.Internal_error _ ) as failure) ->
          Degraded (ES.Judge_failed_terminal failure))

let owed (receipt : FR.receipt) ~port ~evidence_revision_digest ~ended_at :
    FR.pending_emission =
  {
    request_id = receipt.request_id;
    patch_id = receipt.patch_id;
    cable_id = receipt.cable_id;
    preset_slug = receipt.preset_slug;
    subject_key = receipt.subject_key;
    port;
    fusion_run_id = receipt.request_id;
    evidence_revision_digest;
    ended_at;
  }

(* The same request always publishes the same event id, so a signal sent again
   names the row a Keeper's queue already took for it. *)
let finished_envelope (owed : FR.pending_emission) =
  let* event_id = FR.finished_event_id ~request_id:owed.request_id in
  let* preset = Patchbay_first_class.validate_slug owed.preset_slug in
  Ok
    (Patchbay_producer.envelope
       (Patchbay_producer.Fusion_finished
          {
            event_id;
            preset;
            subject_key = owed.subject_key;
            ending =
              (match owed.port with
              | FR.Emit_settled -> Patchbay_producer.Settled
              | FR.Emit_degraded -> Patchbay_producer.Degraded);
            run_id = owed.fusion_run_id;
            evidence_digest = owed.evidence_revision_digest;
          }))

(* What the run concluded is read once here, at the digest the receipt names,
   and goes with the signal to the Keepers a cable tells: the stored evidence
   also holds the prompts and every panel answer, and no Keeper tool reads a
   run by its id. An outcome that cannot be read leaves the receipt owing. *)
let publish ~masc_dir ~(emit : emit) (owed : FR.pending_emission) =
  let* envelope = finished_envelope owed in
  let* outcome =
    ES.read_delivery_text ~masc_dir ~run_id:owed.fusion_run_id
      ~expected_digest:owed.evidence_revision_digest
  in
  let* () = emit ~happened_at:owed.ended_at ~outcome envelope in
  let* (_ : FR.receipt) =
    with_ledger (fun () ->
        FR.mark_emitted ~masc_dir ~request_id:owed.request_id)
  in
  Ok ()

(* The signal the receipt of [request_id] owes, read from the receipt as it
   stands now. A receipt marked sent, or gone, owes nothing. One that names a
   run that has not ended owes nothing yet: the run lists it when it ends. *)
let publish_receipt ~masc_dir ~emit ~request_id =
  let* receipt = with_ledger (fun () -> FR.read_receipt ~masc_dir ~request_id) in
  match receipt with
  | None | Some { FR.phase = FR.Emitted _ | FR.Dispatched; _ } -> Ok ()
  | Some
      ({ FR.phase =
           FR.Terminal_pending_emit { port; evidence_revision_digest; ended_at }
       ; _
       } as receipt) ->
      publish ~masc_dir ~emit
        (owed receipt ~port ~evidence_revision_digest ~ended_at)

let report ~request_id = function
  | Ok () -> ()
  | Error detail ->
      Log.Keeper.warn "patchbay_fusion_host: deliberation request_id=%s: %s"
        request_id detail

(* Every signal goes out here: a run's end, an event that names an end whose
   signal is still owed, a start's recovery and a maintenance tick. Each is
   listed first, then published by one fiber at a time. A signal that fails
   stays listed for the next tick, and the ones after it are published all
   the same. *)
let publish_listed ~masc_dir ~emit request_ids =
  let request_ids = List.sort_uniq String.compare request_ids in
  List.iter (OS.note owed_signals ~masc_dir) request_ids;
  List.iter
    (fun request_id ->
      report ~request_id
        (OS.publish_once owed_signals ~masc_dir ~request_id (fun () ->
             publish_receipt ~masc_dir ~emit ~request_id)))
    request_ids

(* Stores the evidence and moves the receipt, then publishes. An end that
   could not be recorded leaves the receipt naming its run, and the next
   start closes it. *)
let conclude ~masc_dir ~emit ~request_id ending =
  let now = Time_compat.now () in
  let recorded =
    with_ledger (fun () ->
        let stored =
          match ending with
          | Settled evidence ->
              FR.record_settled ~masc_dir ~now ~request_id ~evidence
          | Degraded reason ->
              FR.record_degraded ~masc_dir ~now ~request_id ~reason
        in
        Result.map
          (fun ((_ : FR.receipt), (_ : ES.stored_evidence)) -> ())
          stored)
  in
  match recorded with
  | Error (_ : string) as failed -> report ~request_id failed
  | Ok () -> publish_listed ~masc_dir ~emit [ request_id ]

(* The whole of one deliberation, from reading what the event points at to
   the signal that it ended. The receipt names the run before this starts, so
   whatever stops it here closes the receipt: a record that gave no text, a
   read or a run that raised.

   This runs on a fiber of the server switch, where an escaping exception
   would end more than this one deliberation. A run the server's stop cancels
   keeps its receipt as it is, and [recover] closes it at the next start. *)
let run ~config ~masc_dir ~emit ~(ground : ground) ~headline ~graph ~patch_id
    ~cable_id ~preset_slug ~request_id ~event first rest =
  try
    let ending =
      try
        match
          Patchbay_fusion_brief.read ~config ~headline ~event first rest
        with
        | Error { pointer; cause } ->
            Degraded
              (ES.Ref_resolution_failed
                 {
                   ref_kind =
                     Patchbay_first_class.payload_ref_kind_to_string
                       pointer.kind;
                   ref_id = pointer.id;
                   detail = Patchbay_fusion_brief.cause_to_string cause;
                 })
        | Ok prompt -> (
            (* The run of a cable: the profile's own roster, no web tools, at
               the top depth, asked for by the operator who wrote the patch. *)
            match
              FR.build_invocation ~request_id ~patch_id ~cable_id ~preset_slug
                ~prompt
            with
            | Ok invocation ->
                ending_of_outcome (ground.compute ~graph invocation)
            | Error detail ->
                Log.Keeper.warn
                  "patchbay_fusion_host: deliberation request_id=%s not started: %s"
                  request_id detail;
                Degraded ES.Interrupted_unknown_outcome)
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
          Log.Keeper.warn
            "patchbay_fusion_host: deliberation request_id=%s raised: %s"
            request_id (Printexc.to_string exn);
          Degraded ES.Interrupted_unknown_outcome
    in
    conclude ~masc_dir ~emit ~request_id ending
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn
        "patchbay_fusion_host: closing deliberation request_id=%s raised: %s"
        request_id (Printexc.to_string exn)

let dispatch_deliberate ~ground ~(config : Workspace.config) ~emit ~headline
    ~patch_id ~cable_id ~preset ~graph
    (envelope : Patchbay_signal.trigger_envelope) : Patchbay_passage.outcome =
  match envelope.refs with
  | [] -> Patchbay_passage.Not_delivered Patchbay_passage.No_pointer
  | first :: rest -> (
      let masc_dir = Workspace.masc_dir config in
      let preset_slug = Patchbay_first_class.slug_to_string preset in
      try
        match ground () with
        | Error detail -> Patchbay_passage.Refused { detail }
        | Ok ground -> (
            match
              with_ledger (fun () ->
                  let* left = recover_once ~masc_dir in
                  let* admission =
                    FR.acquire_dispatch ~masc_dir ~patch_id ~cable_id
                      ~preset_slug ~subject_key:envelope.subject_key
                      ~event_id:envelope.event_id
                  in
                  Ok (left, admission))
            with
            | Error detail -> Patchbay_passage.Refused { detail }
            | Ok (left, admission) ->
                (* A new receipt names a run nothing has started. The run is
                   forked before anything else is published, so a failure or
                   a cancellation of this routing leaves no receipt without
                   its run. *)
                let answer, owed_again =
                  match admission with
                  | FR.Skip_already_emitted receipt
                  | FR.Interrupted_during_prior_run receipt ->
                      ( Patchbay_passage.Already_held
                          { row_id = receipt.request_id },
                        [] )
                  | FR.Needs_signal_reemit
                      { receipt
                      ; port = _
                      ; evidence_revision_digest = _
                      ; ended_at = _
                      } ->
                      ( Patchbay_passage.Already_held
                          { row_id = receipt.request_id },
                        [ receipt.request_id ] )
                  | FR.Admit_new_dispatch receipt ->
                      let request_id = receipt.request_id in
                      ground.fork (fun () ->
                          run ~config ~masc_dir ~emit ~ground ~headline ~graph
                            ~patch_id ~cable_id ~preset_slug ~request_id
                            ~event:envelope first rest);
                      (Patchbay_passage.Delivered { row_id = Some request_id }, [])
                in
                publish_listed ~masc_dir ~emit
                  (owed_again
                  @ List.map
                      (fun (owed : FR.pending_emission) -> owed.request_id)
                      left);
                answer)
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Patchbay_passage.Refused { detail = Printexc.to_string exn })

let recover ~(config : Workspace.config) ~emit =
  let masc_dir = Workspace.masc_dir config in
  try
    match with_ledger (fun () -> recover_once ~masc_dir) with
    | Error detail ->
        Log.Keeper.warn "patchbay_fusion_host: receipts not read: %s" detail
    | Ok left ->
        publish_listed ~masc_dir ~emit
          (List.map (fun (owed : FR.pending_emission) -> owed.request_id) left)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_fusion_host: recover raised: %s"
        (Printexc.to_string exn)

let publish_owed ~(config : Workspace.config) ~emit =
  let masc_dir = Workspace.masc_dir config in
  match OS.listed owed_signals ~masc_dir with
  | [] -> ()
  | _ :: _ as request_ids -> publish_listed ~masc_dir ~emit request_ids
