module FC = Patchbay_first_class
module Laws = Patch_walk_laws
module Record = Patch_walk_receipt_record
module Rings = Lane_addon_exact_rings
module Store_error = Patch_walk_store_error

let event_id (asked : Rings.asked) =
  Patchbay_addon_chain.exact_event_id ~installation_id:asked.installation_id
    ~request_id:asked.request_id ~ring:asked.ring

let envelope (asked : Rings.asked) =
  let { Rings.run_id; installation_id; request_id; output_id; request_digest; _ } =
    asked
  in
  Patchbay_producer.Addon_exact_requested
    { event_id = event_id asked
    ; run_id
    ; installation_id
    ; output_id
    ; request_id
    ; request_ref =
        Patchbay_addon_chain.make_exact_request_ref ~run_id ~installation_id
          ~request_id ~revision_digest:request_digest
    }
  |> Patchbay_producer.envelope

(* Whether a cable of the patch leads the request to a walk, whatever the filters
   on the way say. *)
let leads_to_a_walk (asked : Rings.asked) (event : Patchbay_signal.trigger_envelope)
    (patch : Patchbay_toml.patch_doc) =
  Patchbay_loop.walks_asked
    { Patchbay_loop.patch_id = patch.id
    ; utilities = patch.utilities
    ; cables = patch.cables
    }
    ~asks:(fun owner ~output_id ->
      FC.equal_module_addr owner event.source
      && String.equal output_id asked.output_id)
  |> List.is_empty |> not

(* A walk the event came to: [Left] when it took the event, [Right] with what it
   said when it did not. *)
let walk_reached (effect_, outcome) =
  match effect_ with
  | Patchbay_engine.Trigger_patch_walk { patch_id; walk; _ } ->
      let walk : Lane_addon_exact.patch_walk_ref =
        { patch_id; walk_id = FC.slug_to_string walk.id }
      in
      Some
        (match outcome with
        | Patchbay_keeper_delivery.Delivery_delivered _
        | Patchbay_keeper_delivery.Delivery_already_held _ ->
            Either.Left walk
        | Patchbay_keeper_delivery.Delivery_not_delivered reason ->
            Either.Right (walk, Patchbay_passage.not_delivered_to_string reason)
        | Patchbay_keeper_delivery.Delivery_refused refusal ->
            Either.Right (walk, Patchbay_keeper_delivery.refusal_detail refusal))
  | Patchbay_engine.Passed_on _
  | Patchbay_engine.Wake_keeper _
  | Patchbay_engine.Withheld_from_keeper _
  | Patchbay_engine.Withheld_goal_links_unread _
  | Patchbay_engine.Withheld_delivery_unread _
  | Patchbay_engine.Withheld_no_member _
  | Patchbay_engine.Withheld_loop _
  | Patchbay_engine.Withheld_quorum_short _
  | Patchbay_engine.Withheld_gate_unread _
  | Patchbay_engine.Withheld_gate_shut _
  | Patchbay_engine.Trigger_addon_refresh _
  | Patchbay_engine.Trigger_addon_act _
  | Patchbay_engine.Trigger_panel_deliberate _ ->
      None

(* The event goes to every cable that hears it, also when none leads to a walk.
   One reading of the patches decides both where it goes and whether a walk
   could hear it. *)
let route (asked : Rings.asked) =
  let config = asked.config in
  let patches =
    Patchbay_routing.read_patches
      ~config_root:(Patchbay_routing.config_root_of config) ()
  in
  match patches.unread with
  | _ :: _ -> Rings.Unheard Rings.Patches_unread
  | [] -> (
      let event = envelope asked in
      let pass =
        Patchbay_routing.plan ~config
          ~via:(Patchbay_routing.Every_cable_of patches)
          ~subject_owner:Patchbay_routing.Owner_in_backlog event
      in
      match
        List.filter_map walk_reached (pass.run pass.effects)
        |> List.partition_map Fun.id
      with
      | walk :: walks, (_ : (Lane_addon_exact.patch_walk_ref * string) list) ->
          Rings.Reached (walk, walks)
      | [], (walk, detail) :: _ ->
          Rings.Unheard (Rings.Walk_refused { walk; detail })
      | [], [] ->
          if List.exists (leads_to_a_walk asked event) patches.enabled then
            Rings.Unheard Rings.No_walk_took
          else Rings.No_walk_listens)

(* The host waits for a result, so everything but a cancelled server gives one. *)
let route_or_say_why (asked : Rings.asked) =
  if Shutdown.is_shutting_down_global () then Rings.Unheard Rings.Server_stopping
  else
    match route asked with
    | result -> result
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn ->
        Log.Keeper.warn
          "patchbay_exact_ring: the routing pass raised installation=%s \
           output=%s: %s"
          asked.installation_id asked.output_id (Printexc.to_string exn);
        Rings.Unheard Rings.Pass_raised

let ring asked ~on_done =
  if Shutdown.is_shutting_down_global () then Error Rings.Server_stopping
  else
    match Eio_context.root_post () with
    | None -> Error Rings.No_server_fiber
    | Some post ->
        post (fun () -> on_done (route_or_say_why asked));
        Ok ()

(* Only the file system's refusal may pass by itself. Every other fault is of
   the receipt or the answer as they are stored, and the next ring writes new
   ones. *)
let store_fault = function
  | Store_error.Io _ as error -> Rings.Unreadable_now error
  | Store_error.Answer_missing _ -> Rings.Ended (Rings.Again Rings.Answer_gone)
  | ( Store_error.Bad_input _ | Store_error.Corrupt _
    | Store_error.Identity_mismatch _ | Store_error.Digest_mismatch _
    | Store_error.Answer_conflict _ | Store_error.Answer_off_claim _
    | Store_error.Receipt_missing _ | Store_error.Step_refused _
    | Store_error.Not_settled _ | Store_error.Unknown_recipient _
    | Store_error.Recipient_not_pending _ | Store_error.Law_disagrees _ ) as
    error ->
      Rings.Ended (Rings.Again (Rings.Store_fault error))

let failed : float Laws.failure -> Rings.walk_end = function
  | Laws.Runtime_refused | Laws.Review_runtime_refused -> Rings.Refused
  | Laws.Walk_error -> Rings.Again Rings.Walk_error
  | Laws.Review_error -> Rings.Again Rings.Review_error
  | Laws.Review_no_verdict -> Rings.Again Rings.No_verdict
  | Laws.Review_many_verdicts -> Rings.Unusable Rings.Many_verdicts
  | Laws.Input_too_large Laws.Size_context_overflow ->
      Rings.Too_large Lane_addon_exact.Context_overflow
  | Laws.Input_too_large Laws.Size_body_refused ->
      Rings.Too_large Lane_addon_exact.Request_body_refused
  | Laws.Provider_held until -> Rings.Held { until }
  | Laws.Model_stopped stop -> Rings.Unusable (Rings.Stopped stop)

let ended ~masc_dir : Record.walk_result -> Rings.walk_reading = function
  | Record.Answered answer_ref | Record.Answered_reviewed answer_ref -> (
      match Patch_walk_answer_store.read ~masc_dir answer_ref with
      | Ok answer -> Rings.Ended (Rings.Answer answer.body)
      | Error error -> store_fault error)
  | Record.Blocked reason -> Rings.Ended (Rings.Unusable (Rings.Blocked reason))
  | Record.Failed failure -> Rings.Ended (failed failure)

let read (asked : Rings.asked)
    ({ patch_id; walk_id } : Lane_addon_exact.patch_walk_ref) =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let masc_dir = Workspace.masc_dir asked.config in
  match
    Patch_walk_key.of_strings ~patch_id ~walk_id ~event_id:(event_id asked)
  with
  | Error detail -> store_fault (Store_error.Bad_input detail)
  | Ok key -> (
      match Patch_walk_receipt.read ~masc_dir key with
      | Error error -> store_fault error
      | Ok None -> Rings.Ended (Rings.Again Rings.Receipt_gone)
      | Ok (Some { stage = Record.Claimed _; _ }) -> Rings.Still_running
      | Ok
          (Some
            { stage =
                ( Record.Settled { settlement; _ }
                | Record.Emitted { settlement; _ } )
            ; _
            }) ->
          ended ~masc_dir settlement.result)

let port : Rings.port = { ring; read }
