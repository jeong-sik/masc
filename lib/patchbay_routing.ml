module StringMap = Map.Make (String)
module Source = Patchbay_loop_laws.Source

let event_seq : int Atomic.t = Atomic.make 0

let hex_of_bytes (b : bytes) : string =
  let len = Bytes.length b in
  let buf = Buffer.create (len * 2) in
  for i = 0 to len - 1 do
    Buffer.add_string buf (Printf.sprintf "%02x" (Char.code (Bytes.get b i)))
  done;
  Buffer.contents buf

let fallback_boot_nonce () : string =
  let rng = Random.State.make_self_init () in
  let seed =
    Printf.sprintf "%d:%.9f:%d:%d" (Unix.getpid ()) (Unix.gettimeofday ())
      (Random.State.bits rng) (Random.State.bits rng)
  in
  String.sub (Agent_core_sha256.hex seed) 0 16

let fresh_boot_nonce () : string =
  match open_in_bin "/dev/urandom" with
  | ic -> (
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let b = Bytes.create 8 in
          try
            really_input ic b 0 8;
            hex_of_bytes b
          with End_of_file | Sys_error _ -> fallback_boot_nonce ()))
  | exception Sys_error _ -> fallback_boot_nonce ()

let boot_nonce : string = fresh_boot_nonce ()

let next_event_id ~prefix =
  let n = Atomic.fetch_and_add event_seq 1 + 1 in
  Printf.sprintf "pb-%s-%s-%d" boot_nonce prefix n

let config_root_of (config : Workspace.config) =
  (Config_dir_resolver.resolve_for_base_path ~base_path:config.base_path)
    .config_root
    .path

(* ------------------------------------------------------------------------- *)
(* Effect executors                                                          *)
(* ------------------------------------------------------------------------- *)

(* The observers read [Query.patchbay] again. The frame names no cable and
   counts no effect: the reader takes both from its own read. A failed
   broadcast is counted and logged by [Workspace_dataset_event.announce]. *)
let broadcast_patchbay_updated () =
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

let trigger_addon_refresh ~(config : Workspace.config) ~authority ~run_id
    ~installation_id ~cable_id : Patchbay_passage.outcome =
  try
    match
      Lane_addon_inventory.live_of_declaration ~config ~run_id ~installation_id
    with
    | [] ->
        Log.Keeper.info
          "patchbay_runtime: addon refresh target not live cable=%s %s/%s"
          cable_id run_id installation_id;
        Lane_addon_instance.notify_activity ~config
          ~activity:Lane_addon_sources.Tool_completed;
        Patchbay_passage.Not_delivered Patchbay_passage.Addon_not_live
    | ids -> (
        let failures =
          List.filter_map
            (fun instance_id ->
              match
                Lane_addon_runtime.dispatch ~caller:"patchbay_runtime"
                  ~access:Lane_addon_sources.Operator_configuration
                  ~keeper_caller:(Patchbay_caller.acts_as authority) ~config
                  ~operation:Lane_addon_operation.Observe
                  (`Assoc [ ("instance_id", `String instance_id) ])
              with
              | Ok _ -> None
              | Error err ->
                  let detail = Lane_addon_operation.error_to_string err in
                  Log.Keeper.warn
                    "patchbay_runtime: addon refresh observe failed cable=%s \
                     instance=%s: %s"
                    cable_id instance_id detail;
                  Some (Printf.sprintf "instance %s: %s" instance_id detail))
            ids
        in
        match failures with
        | [] -> Patchbay_passage.Delivered { row_id = None }
        | _ :: _ ->
            Patchbay_passage.Refused
              {
                detail =
                  Printf.sprintf "%d of %d observes failed: %s"
                    (List.length failures) (List.length ids)
                    (String.concat "; " failures);
              })
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      let detail = Printexc.to_string exn in
      Log.Keeper.warn
        "patchbay_runtime: addon refresh raised cable=%s %s/%s: %s" cable_id
        run_id installation_id detail;
      Patchbay_passage.Refused { detail }

(* Each host returns the event with the identity its receiver needs.
   Add-ons publish across the workspace. Panels and walks are patch-local. *)
type exits = {
  addon : Patchbay_addon_host.emit;
  panel : Patchbay_panel_host.emit;
  walk : Patchbay_walk_host.exits;
}

let execute_effect ~(config : Workspace.config) ~now ~revision_for ?happened_at ?outcome
    ~rejection ?origin_turn_ref ~exits ~members_unread
    (effect_ : Patchbay_engine.dispatched_effect) : Patchbay_keeper_delivery.delivery_outcome =
  let line ~patch_id ~cable_id ~ends ~envelope ~receiver outcome =
    Patchbay_keeper_delivery.record_passage ~config ~now ~patch_id ~cable_id ~ends ~envelope ~receiver
      ~patch_revision:(revision_for patch_id) ?origin_turn_ref
      (Patchbay_keeper_delivery.passage_outcome_of outcome);
    outcome
  in
  match effect_ with
  | Patchbay_engine.Wake_keeper
      { keeper_name
      ; wake
      ; envelope
      ; patch_id
      ; cable_id
      ; ends
      ; also_via
      ; operator_authority
      } ->
      Patchbay_keeper_delivery.deliver_to_keeper_classified ~config ~now ?happened_at ?outcome
        ~keeper_name ~wake ~cable_id ~operator_authority
        ~record:
          (Patchbay_keeper_delivery.record_wake ~config ~now ~keeper_name ~wake ~patch_id ~cable_id
             ~ends ~also_via ~revision_for ~envelope ?origin_turn_ref)
        envelope
  | Patchbay_engine.Withheld_from_keeper
      { keeper_name; patch_id; cable_id; ends; wake; envelope; held } ->
      let withheld reason detail =
        Log.Keeper.info
          "patchbay_runtime: event withheld, %s keeper=%s patch=%s cable=%s \
           event=%s"
          detail keeper_name patch_id cable_id envelope.event_id;
        Patchbay_keeper_delivery.Delivery_not_delivered reason
      in
      let decision =
        match held with
        | Patchbay_engine.Awaits_reading when Patchbay_keeper_delivery.keeper_absent ~config keeper_name ->
            Patchbay_keeper_delivery.Delivery_not_delivered Patchbay_passage.Keeper_absent
        | Patchbay_engine.Awaits_reading ->
            Log.Keeper.warn
              "patchbay_runtime: event withheld, the authorization records \
               that say whose Keeper or patch it is could not be read \
               keeper=%s patch=%s cable=%s event=%s"
              keeper_name patch_id cable_id envelope.event_id;
            Patchbay_keeper_delivery.Delivery_refused Patchbay_keeper_delivery.Await_owner
        | Patchbay_engine.Withheld reason ->
            let reason, detail = Patchbay_keeper_delivery.withheld_because reason in
            withheld reason detail
      in
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Keeper { name = keeper_name; wake })
        decision
  | Patchbay_engine.Withheld_goal_links_unread
      { patch_id; cable_id; ends; envelope } ->
      Log.Keeper.info
        "patchbay_runtime: event withheld, a required Task or group Goal link \
         was not read patch=%s cable=%s event=%s"
        patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Patchbay_keeper_delivery.Delivery_refused Patchbay_keeper_delivery.Await_goal_links)
  | Patchbay_engine.Withheld_delivery_unread { patch_id; cable_id; ends; envelope; gap } ->
      let refusal = match gap with
        | Delivery_history -> Patchbay_keeper_delivery.Keeper_retryable "a group member's prior delivery is uncertain"
        | Sending_group ->
            Log.Keeper.warn
              "patchbay_runtime: unknown sending membership at %s patch=%s cable=%s event=%s"
              (Patchbay_first_class.out_jack_to_string ends.from_end)
              patch_id cable_id envelope.event_id;
            Patchbay_keeper_delivery.Await_members
        | Membership ->
            let detail = Option.bind (Patchbay_group_rosters.group_of_jack ends.to_end) members_unread
              |> Option.value ~default:"Keeper admission unknown" in
            Log.Keeper.warn
              "patchbay_runtime: incomplete group patch=%s cable=%s event=%s: %s"
              patch_id cable_id envelope.event_id detail;
            Patchbay_keeper_delivery.Await_members
      in
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end) (Patchbay_keeper_delivery.Delivery_refused refusal)
  | Patchbay_engine.Withheld_no_member { patch_id; cable_id; ends; envelope } ->
      Log.Keeper.info
        "patchbay_runtime: event withheld, the group has no member the cable reaches patch=%s cable=%s event=%s"
        patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Patchbay_keeper_delivery.Delivery_not_delivered Patchbay_passage.No_group_member)
  | Patchbay_engine.Withheld_quorum_short
      { patch_id; cable_id; ends; required; available; envelope } ->
      Log.Keeper.info
        "patchbay_runtime: the quorum asks for %d members and the group has %d eligible patch=%s cable=%s event=%s"
        required available patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Patchbay_keeper_delivery.Delivery_not_delivered Patchbay_passage.Quorum_short)
  | Patchbay_engine.Withheld_gate_unread { patch_id; cable_id; ends; envelope }
    ->
      Log.Keeper.info
        "patchbay_runtime: event withheld, the cable's condition was not \
         decided patch=%s cable=%s event=%s"
        patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Patchbay_keeper_delivery.Delivery_refused Patchbay_keeper_delivery.Await_gate)
  (* A condition that is shut and an event that went on through a Gate or a
     Switch are what the patch asks for. The record keeps them; the log does
     not. *)
  | Patchbay_engine.Withheld_gate_shut { patch_id; cable_id; ends; envelope }
    ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Patchbay_keeper_delivery.Delivery_not_delivered Patchbay_passage.Gate_shut)
  | Patchbay_engine.Passed_on { patch_id; cable_id; ends; envelope } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Patchbay_keeper_delivery.Delivery_delivered { row_id = None })
  | Patchbay_engine.Withheld_loop { patch_id; cable_id; ends; held; envelope }
    ->
      Log.Keeper.info
        "patchbay_runtime: event withheld, the delivery would close a loop \
         that turns with no Keeper choosing a step patch=%s cable=%s event=%s"
        patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:
          (match held with
           | Patchbay_engine.Loop_wake { keeper_name; wake } ->
               Patchbay_passage.Keeper { name = keeper_name; wake }
           | Patchbay_engine.Loop_act { run_id; installation_id; action_id } ->
               Patchbay_passage.Addon_act { run_id; installation_id; action_id }
           | Patchbay_engine.Loop_refresh { run_id; installation_id } ->
               Patchbay_passage.Addon_refresh { run_id; installation_id }
           | Patchbay_engine.Loop_walk { walk_id } ->
               Patchbay_passage.Walk { walk_id })
        (Patchbay_keeper_delivery.Delivery_not_delivered Patchbay_passage.Self_running_loop)
  | Patchbay_engine.Trigger_addon_refresh
      { patch_id; authority; run_id; installation_id; envelope; cable_id; ends }
    ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Addon_refresh { run_id; installation_id })
        (Patchbay_keeper_delivery.settled_delivery_of_passage
           (trigger_addon_refresh ~config ~authority ~run_id ~installation_id
              ~cable_id))
  | Patchbay_engine.Trigger_addon_act
      { patch_id
      ; authority = Patchbay_engine.Operator_declared
      ; run_id
      ; installation_id
      ; action_id
      ; subject_key
      ; revision_digest
      ; request_id
      ; envelope
      ; cable_id
      ; ends
      } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:
          (Patchbay_passage.Addon_act { run_id; installation_id; action_id })
        (Patchbay_keeper_delivery.settled_delivery_of_passage
           (Patchbay_addon_host.dispatch_act ~config ~emit:exits.addon
              ~event:envelope
              { Patchbay_addon_driver.request_id
              ; patch_id
              ; cable_id
              ; run_id
              ; installation_id
              ; action_id
              ; subject_key
              ; input_revision_digest = revision_digest
              ; source_event_id = envelope.event_id
              ; refs = envelope.refs
              }))
  | Patchbay_engine.Trigger_panel_deliberate
      { patch_id
      ; authority = Patchbay_engine.Operator_declared
      ; wiring
      ; subject_key = (_ : string)
      ; envelope
      ; cable_id
      ; ends
      } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Panel { preset = Patchbay_panel_wiring.preset wiring })
        (Patchbay_keeper_delivery.settled_delivery_of_passage
           (Patchbay_panel_host.dispatch_deliberate
              ~ground:(fun () -> Patchbay_panel_host.live_ground ~config)
              ~config ~emit:exits.panel ?rejection
              ~headline:(Patchbay_event_words.note_sentence (Patchbay_event_words.envelope_note envelope))
              ~patch_id ~cable_id ~wiring envelope))
  | Patchbay_engine.Trigger_patch_walk
      { patch_id
      ; authority = Patchbay_engine.Operator_declared
      ; walk
      ; reviewer
      ; envelope
      ; cable_id
      ; ends
      } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Walk { walk_id = walk.id })
        (Patchbay_keeper_delivery.settled_delivery_of_passage
           (Patchbay_walk_host.dispatch_run
              ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
              ~config ~exits:exits.walk ?rejection
              ~headline:(Patchbay_event_words.note_sentence (Patchbay_event_words.envelope_note envelope))
              ~patch_id ~walk ~reviewer envelope))

(* Runs the effects of one routing step in order, tells the screens, and
   answers each effect with what became of it. A delivery that is cancelled
   leaves the lines already added as they are, so the screens are told on
   that way out too. *)
let execute_effects ~config ~now ~revision_for ?happened_at ?outcome ~rejection ?origin_turn_ref ~exits
    ~members_unread ~announce effects =
  let deliver effect_ =
    Otel_spans.with_span ~name:"patchbay.delivery" @@ fun _ ->
    let answer =
      execute_effect ~config ~now ~revision_for ?happened_at ?outcome ~rejection ?origin_turn_ref ~exits
        ~members_unread effect_
    in
    let outcome =
      match answer with
      | Patchbay_keeper_delivery.Delivery_delivered _ -> "delivered"
      | Delivery_already_held _ -> "already_held"
      | Delivery_not_delivered _ -> "withheld"
      | Delivery_refused _ ->
          Otel_spans.mark_error ~error_type:"delivery_refused";
          "refused"
    in
    Otel_spans.add_attrs ~attrs:[ "masc.patchbay.outcome", `String outcome ] ();
    answer
  in
  match
    List.fold_left
      (fun answered effect_ -> (effect_, deliver effect_) :: answered)
      [] effects
  with
  | answered ->
      announce ();
      List.rev answered
  | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      Patchbay_keeper_delivery.uncancelled announce;
      Printexc.raise_with_backtrace exn backtrace

(* What a condition answers as things stand in one routing pass. A record a
   condition asks about is read once, the first time one asks: most patches
   hold no condition. A record that does not read leaves the condition
   unread. It is not taken for shut, and not for open. *)
let read_gate ~can_read_approvals ~(config : Workspace.config) ~groups =
  let module Cable = Patchbay_loop_laws.Cable in
  let module Roles = Patchbay_loop_laws.Roles in
  let once read =
    let held = ref None in
    fun () ->
      match !held with
      | Some answer -> answer
      | None ->
          let answer = read () in
          held := Some answer;
          answer
  in
  let goals =
    once (fun () ->
        Goal_store.list_goals_result config ()
        |> Result.map_error Goal_store.unavailable_to_string)
  in
  let approvals_clear =
    once (fun () ->
        match
          Keeper_approval_queue.list_pending_entries_with_read_errors_for_workspace
            ~base_path:config.base_path
        with
        | Ok ([], []) -> Ok true
        | Ok (_ :: _, []) -> Ok false
        | Ok (_, _ :: _) -> Error "some pending approvals were not read"
        | Error (_ : Keeper_approval_queue_result.storage_error) ->
            Error "the approval queue was not read")
  in
  let reading opens =
    if opens then Patchbay_engine.Gate_opens else Patchbay_engine.Gate_shuts
  in
  let unread ~what detail =
    Log.Keeper.warn "patchbay_runtime: a condition was not decided, %s: %s"
      what detail;
    Patchbay_engine.Gate_unread
  in
  let rec read ~assuming = function
    | Patchbay_signal.Gate_const opens -> reading opens
    | Patchbay_signal.Gate_goal_phase_is { goal_id; phase } -> (
        match goals () with
        | Error detail -> unread ~what:"the Goals were not read" detail
        | Ok goals -> (
            match
              List.find_opt
                (fun (goal : Goal_store.goal) -> String.equal goal.id goal_id)
                goals
            with
            | None -> Patchbay_engine.Gate_shuts
            | Some goal ->
                reading
                  (Patchbay_signal.equal_goal_phase phase
                     (Patchbay_goal_source.signal_phase
                        (Goal_phase.kind goal.phase)))))
    | Patchbay_signal.Gate_group_has_idle group_id ->
        let rosters, members_unread, group_scan, unread_members = Lazy.force groups in
        let idle = List.exists
          (fun (roster : Patchbay_engine.group_roster) ->
            Patchbay_first_class.equal_slug roster.group_id group_id
            && List.exists (fun (_, status) -> status = Patchbay_engine.Member_idle)
                 roster.members)
          rosters in
        let reserved = Roles.reserve Patchbay_first_class.equal_slug group_id assuming in
        (match Roles.idle String.equal idle reserved (group_scan group_id) unread_members with
         | Cable.Gate_unread ->
             let detail = Option.value (members_unread group_id)
                 ~default:"incomplete Keeper listing" in
             unread ~what:(Printf.sprintf "the members of group %s are not known"
               (Patchbay_first_class.slug_to_string group_id)) detail
         | (Gate_opens | Gate_shuts) as result -> result)
    | Patchbay_signal.Gate_approval_clear when not can_read_approvals -> Patchbay_engine.Gate_unread
    | Patchbay_signal.Gate_approval_clear -> (
        match approvals_clear () with
        | Ok clear -> reading clear
        | Error detail -> unread ~what:"the approvals that wait" detail)
    | Patchbay_signal.Gate_all conditions ->
        (* One shut condition shuts the whole, whatever the others say. With
           none shut, one unread condition leaves the whole unread. *)
        let rec all answer = function
          | [] -> answer
          | condition :: rest ->
              match Cable.both answer (read ~assuming condition) with
              | Cable.Gate_shuts -> Cable.Gate_shuts
              | (Gate_opens | Gate_unread) as next -> all next rest
        in
        all Cable.Gate_opens conditions
    | Patchbay_signal.Gate_not condition -> Cable.invert (read ~assuming condition)
  in
  read

let gate_reader = read_gate ~can_read_approvals:true

(* ------------------------------------------------------------------------- *)
(* Public routing entrypoints                                                *)
(* ------------------------------------------------------------------------- *)

(* Who owns the routed envelope's subject, for a cable into a group's
   [route_owner] jack. *)
type subject_owner =
  | Owner_in_backlog
      (** The performer the backlog names when routing runs. *)
  | Owner_at_event of string option
      (** The performer the event itself names: a Task move's, as the move
          committed it. [None] when it names none. *)

(* An I/O error can hide cables from a routing pass. A malformed file is
   normally left out, but a panel already has a receipt naming the patch
   that asked. Keep the result until that patch can be read again. An
   absent or disabled patch has withdrawn its listeners. *)
type patches_read = {
  enabled : Patchbay_toml.patch_doc list;
  unread : string list;
}

let read_patches ?panel_patch_id ~config_root () =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let scan = Patchbay_toml.scan_dir ~config_root in
  let unread =
    List.filter_map
      (fun (row : Patchbay_toml.refused_patch) ->
        let keep =
          match row.reason with
          | Patchbay_toml.Refused_dir_error | Patchbay_toml.Refused_io_error -> true
          | Patchbay_toml.Refused_invalid_filename -> false
          | Patchbay_toml.Refused_not_regular_file
          | Patchbay_toml.Refused_invalid_toml
          | Patchbay_toml.Refused_invalid_schema
          | Patchbay_toml.Refused_invalid_graph
          | Patchbay_toml.Refused_walk_law
          | Patchbay_toml.Refused_duplicate_id ->
              Option.fold ~none:false ~some:(String.equal row.id_or_file) panel_patch_id
        in
        if keep then Some (row.id_or_file ^ ": " ^ row.detail) else None)
      scan.refused_patches
  in
  {
    enabled =
      List.filter
        (fun (p : Patchbay_toml.patch_doc) -> p.enabled)
        scan.active_patches;
    unread;
  }

let patches_unread_detail unread =
  "the patches could not be read: " ^ String.concat "; " unread

(* Probe the queue, transition outbox, panel fork and reaction ledger
   once per eligible Keeper. Only a durable queue read can see a turn
   that removed the pending row but has yet to publish its receipt.
   The intake transaction rechecks its own recipient under the same
   owner lock. An unread record may block a new recipient. *)
let prior_delivery ~(config : Workspace.config) ~not_before
    (envelope : Patchbay_signal.trigger_envelope) =
  let base_path = config.base_path in
  (* The row a delivery of this event would write: its id and kind are what
     the Keeper's record is asked for. Wake, authority and wording are not
     part of either. *)
  let row =
    Patchbay_keeper_delivery.keeper_event_stimulus ~now:not_before
      ~wake:Patchbay_first_class.Wake_carry ~operator_authority:false
      ~outcome:None envelope
  in
  let unread ~keeper_name ~what detail =
    Log.Keeper.warn
      "patchbay_runtime: whether the keeper took the event was not read \
       keeper=%s event=%s %s: %s"
      keeper_name envelope.event_id what detail;
    Patchbay_engine.Receipt_unread
  in
  let read keeper_name =
    match Keeper_registry_event_queue.prior_delivery_result
        ~not_before ~base_path keeper_name row with
    | Ok true -> Patchbay_engine.Receipt_found
    | Ok false -> Patchbay_engine.Receipt_absent
    | Error detail -> unread ~keeper_name ~what:"delivery" detail
  in
  let answers = Hashtbl.create 4 in
  fun keeper_name ->
    match Hashtbl.find_opt answers keeper_name with
    | Some answer -> answer
    | None ->
        let answer =
          try read keeper_name with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn -> unread ~keeper_name ~what:"record" (Printexc.to_string exn)
        in
        Hashtbl.replace answers keeper_name answer;
        answer

(* One routing pass in two steps: what the engine names for the event as
   things stand, and running some of it. The first step only reads. The
   second writes the rows and the lines, and uses what the first read. *)
type pass = {
  passed_at : float;
  revision_for : string -> Agent_core_sha256.t option;
  unread : string list;
      (* The patch folder or files that could not be read
         ([patches_read]). *)
  receiver : string -> string Patchbay_loop_laws.Recipients.receiver;
      (* Whose Keeper a name is, in the reading the effects were chosen
         with. *)
  effects : Patchbay_engine.dispatched_effect list;
  run :
    Patchbay_engine.dispatched_effect list ->
    (Patchbay_engine.dispatched_effect * Patchbay_keeper_delivery.delivery_outcome) list;
}

(* Keep the exact reading that selected the cables. A schedule may write
   long after the file has changed. Only render a patch that actually
   leaves a line, at most once for all its cables and receivers. *)
let revisions patches =
  let by_id =
    List.fold_left
      (fun known (patch : Patchbay_toml.patch_doc) ->
        StringMap.add patch.id
          (Lazy.Mutexed.from_fun (fun () -> Patchbay_toml.revision patch)) known)
      StringMap.empty patches
  in
  fun id -> Option.map Lazy.Mutexed.force (StringMap.find_opt id by_id)

(* What the source of a kept row does with the row when a receiver refused
   its event. *)
type on_refusal = Source.policy =
  | Keep_every_refusal
      (* The source hands the row over again on any refusal, including a
         Keeper shutdown fence. For a row that is for one Keeper alone:
         nothing else waits behind it. *)
  | Keep_retryable
      (* A retryable Keeper delivery failure (queue storage or reaction-ledger
         read failure, uncertain membership or Keeper identity, webhook body grant write
         failure) keeps the row in its source so the next pass delivers it. A
         settled refusal (a Keeper whose shutdown holds its intake, a Keeper
         not registered for a webhook body grant, or an Add-on refresh, Add-on
         act, panel deliberation or walk refusal) leaves a line in the passage
         record and lets the ordered store move on so other receivers are not
         held behind it, except during the server's own shutdown when every
         receiver refuses and the next start routes the row again. *)

type keep_reason =
  | Kept_server_stopping of string
  | Kept_receiver_refused of string

type kept_row = Row_done | Row_kept of keep_reason

let server_stopping =
  "the server is shutting down, so the row stays for the next start"

let after_pass ~on_refusal routed =
  let report = function
    | Patchbay_keeper_delivery.Delivery_refused ((Patchbay_keeper_delivery.Keeper_retryable _ | Patchbay_keeper_delivery.Await_owner | Patchbay_keeper_delivery.Await_members | Patchbay_keeper_delivery.Await_gate | Patchbay_keeper_delivery.Await_goal_links) as why) ->
        Source.Retry why
    | Patchbay_keeper_delivery.Delivery_refused (Patchbay_keeper_delivery.Settled _ as why) -> Source.Final why
    | Patchbay_keeper_delivery.Delivery_delivered _ | Patchbay_keeper_delivery.Delivery_already_held _ | Patchbay_keeper_delivery.Delivery_not_delivered _ ->
        Source.Clear
  in
  let result =
    List.fold_left
      (fun held ((_ : Patchbay_engine.dispatched_effect), outcome) ->
        Source.combine held (report outcome))
      Source.Clear routed
  in
  match Source.after on_refusal Shutdown.is_shutting_down_global result with
  | Advance -> Row_done
  | Keep reason ->
      Row_kept (Kept_receiver_refused
        ("a receiver refused the event: " ^ Patchbay_keeper_delivery.refusal_detail reason))
  | Stopping reason ->
      Row_kept (Kept_server_stopping
        (server_stopping ^ "; a receiver refused the event: " ^ Patchbay_keeper_delivery.refusal_detail reason))

(* A routing pass for an event whose source keeps it until the pass answers
   [Ok]: the Task outbox, a webhook's store, the scheduler, a host's receipt.
   The source hands it over again after an [Error]. A Keeper queue takes an
   event id once and an add-on act, a deliberation or a walk its request once, and
   the pass looks for an earlier delivery from the day the event happened
   on, so the second pass adds no row to a receiver the first one reached.
   An add-on refresh reads again, and the passage record gains a line for
   each pass. An unread file or a refused panel destination keeps the
   pass from routing, so no cable in that file misses the event. A pass that raised is an [Error], and it may have
   reached some receivers before it raised. An event that arrives while the
   server shuts down is an [Error] too, and nothing is routed then. *)
let whole_pass (plan : unit -> pass) =
  if Shutdown.is_shutting_down_global () then Error server_stopping
  else
    match
      let pass = plan () in
      match pass.unread with
      | _ :: _ as unread -> Error (patches_unread_detail unread)
      | [] -> Ok (pass.run pass.effects)
    with
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Error (Printexc.to_string exn)
    | answer -> answer

let kept_pass_outcomes ~on_refusal plan =
  match whole_pass plan with
  | Error held -> Error held
  | Ok routed -> (
      match after_pass ~on_refusal routed with
      | Row_kept (Kept_server_stopping why | Kept_receiver_refused why) ->
          Error why
      | Row_done -> Ok (List.map snd routed))

let kept_pass ~on_refusal plan =
  Result.map
    (fun (_ : Patchbay_keeper_delivery.delivery_outcome list) -> ())
    (kept_pass_outcomes ~on_refusal plan)

(* Whether the receiver has a row for the event, added now or by an earlier
   pass. *)
let left_a_row = function
  | Patchbay_keeper_delivery.Delivery_delivered { row_id = Some (_ : string) }
  | Patchbay_keeper_delivery.Delivery_already_held { row_id = (_ : string) } ->
      true
  | Patchbay_keeper_delivery.Delivery_delivered { row_id = None }
  | Patchbay_keeper_delivery.Delivery_not_delivered (_ : Patchbay_passage.not_delivered)
  | Patchbay_keeper_delivery.Delivery_refused (_ : Patchbay_keeper_delivery.refusal) ->
      false

(* A line for an event that went on through a Gate or a Switch says
   delivered, and no receiver has it yet. *)
let reaches_a_receiver = function
  | Patchbay_engine.Passed_on _ -> false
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
  | Patchbay_engine.Trigger_panel_deliberate _
  | Patchbay_engine.Trigger_patch_walk _ ->
      true

(* What one cable of a walk's end came to, read from the whole step: past a
   Gate or a Switch the line names the last cable, so every cable the event
   could go on through is this one's. A receiver that has to be asked again
   keeps the cable waiting, whatever the others on its way answered: one that
   took the event finds it held the next time. A cable whose filter, Gate or
   Switch let nothing through reached nobody. *)
let walk_send_result ~patch routed cable_id =
  let way =
    match patch with
    | None -> []
    | Some patch -> Patchbay_engine.onward_cables ~patch cable_id
  in
  let on_way =
    List.filter
      (fun (effect_, (_ : Patchbay_keeper_delivery.delivery_outcome)) ->
        List.exists
          (fun id -> List.exists (String.equal id) way)
          (Patchbay_engine.effect_cables effect_))
      routed
  in
  match after_pass ~on_refusal:Keep_retryable on_way with
  | Row_kept (Kept_server_stopping _ | Kept_receiver_refused _) ->
      Patch_walk_laws.Send_retry_later
  | Row_done ->
      let answered wanted =
        List.exists
          (fun (effect_, outcome) ->
            reaches_a_receiver effect_ && wanted outcome)
          on_way
      in
      if
        answered (function
          | Patchbay_keeper_delivery.Delivery_delivered _ -> true
          | Patchbay_keeper_delivery.Delivery_already_held _ | Patchbay_keeper_delivery.Delivery_not_delivered _
          | Patchbay_keeper_delivery.Delivery_refused _ ->
              false)
      then Patch_walk_laws.Send_accepted
      else if
        answered (function
          | Patchbay_keeper_delivery.Delivery_already_held _ -> true
          | Patchbay_keeper_delivery.Delivery_delivered _ | Patchbay_keeper_delivery.Delivery_not_delivered _
          | Patchbay_keeper_delivery.Delivery_refused _ ->
              false)
      then Patch_walk_laws.Send_already_accepted
      else Patch_walk_laws.Send_refused

(* A caller that asks more of the patches than where the event goes supplies
   its own reading ([Every_cable_of]), so both answers are of the same patches.
   A panel names the patch to read. A walk also supplies the reading it
   compared with its receipt and the cable ids still waiting for an answer. *)
type via =
  | Every_cable
  | Every_cable_of of patches_read
  | Panel_cables of string
  | Walk_cables of {
      patches : patches_read;
      patch_id : string;
      cable_ids : string list;
    }

(* A decision has no handles to the executor, an outbox or a passage
   recorder. A rehearsal uses the same roster and admission rules as a pass. *)
let prepare_step ~(config : Workspace.config) ~config_root ~reading
    ~subject_owner
    ~reader ~prior_delivery ~keeper_absent =
  let owner_of = Runtime_account_access.engine_keeper_admission_of reading in
  let receiver keeper_name = Patchbay_keeper_delivery.receiver_of (owner_of keeper_name) in
  let members, unread =
    Patchbay_group_rosters.read_group_members ~owner_of ~base_path:config.base_path ~config_root
  in
  let rosters = Patchbay_group_rosters.rosters_of ~base_path:config.base_path members in
  let members_unread = Patchbay_group_rosters.members_unread_of unread in
  let group_scan = Patchbay_group_rosters.group_scan unread in
  let unread_members = List.map fst unread.Patchbay_group_rosters.declarations in
  (* Vary just the document or the event's Goal link, sharing the roster
     and all lazy gate observations across the two decisions. *)
  let eval_gate = reader ~config
    ~groups:(Lazy.from_val (rosters, members_unread, group_scan, unread_members)) in
  let decide (type answer) ~(step : answer Patchbay_engine.routing_step) ~enabled_patches ?goal_links envelope =
    let owner_of_subject =
      match subject_owner with
      | Owner_at_event owner ->
          (* One routing step asks only for the routed envelope's subject. *)
          fun ~subject_key:_ -> owner
      | Owner_in_backlog ->
          Patchbay_group_rosters.make_owner_of_subject
            ~task_owners:
              (if Patchbay_group_rosters.routes_by_owner enabled_patches then
                 Patchbay_group_rosters.preload_task_owners ~config
               else StringMap.empty)
    in
    let effects =
      step ~patches:enabled_patches ~rosters ~owner_of_subject ~eval_gate
        ~receiver ~owner_standing:(Patchbay_group_rosters.owner_standing_in reading)
        ~unread_members ~unread_aliases:unread.Patchbay_group_rosters.aliases
        ~source_unread:(Patchbay_group_rosters.source_unread ~owner_of unread)
        ~group_scan ~group_goals:(Patchbay_group_rosters.group_goals unread)
        ~keeper_absent ~prior_delivery ?goal_links envelope
    in
    effects, receiver, members_unread
  in
  rosters, decide

let preview_draft ~(config : Workspace.config) ~reading ~caller ~source ~owner =
  let can_read_approvals = Result.is_ok (Auth_gate.holds caller Masc_domain.CanAdmin) in
  let declarations = Hashtbl.create 0 in
  let keeper_absent name =
    match Hashtbl.find_opt declarations name with
    | Some absent -> absent
    | None ->
        let absent = Patchbay_keeper_delivery.keeper_absent ~config name in
        Hashtbl.add declarations name absent;
        absent
  in
  let rosters, decide =
    prepare_step ~config ~config_root:(config_root_of config) ~reading
      ~subject_owner:(Owner_at_event owner)
      ~reader:(read_gate ~can_read_approvals)
      ~keeper_absent ~prior_delivery:(fun _ -> Patchbay_engine.Receipt_absent)
  in
  fun ~patch event ->
    let envelope = Patchbay_producer.envelope event in
    (* In particular an approval on a group port must have come from a
       member. A different keeper could ring unrelated cables instead. *)
    if List.exists (Patchbay_first_class.equal_module_addr source)
         (Patchbay_engine.heard_at ~rosters envelope) then
      let step = Patchbay_engine.preview_step ~source in
      let preview, _, _ = decide ~step ~enabled_patches:[patch]
        ~goal_links:(Patchbay_producer.goal_links event) envelope in
      Some preview
    else None

let rec plan ~(config : Workspace.config) ?now ?happened_at ?goal_links
    ?outcome ?rejection ?origin_turn_ref ?(via = Every_cable) ~subject_owner
    (envelope : Patchbay_signal.trigger_envelope) : pass =
  let config_root = config_root_of config in
  let { enabled = enabled_patches; unread = patches_unread }, step =
    match via with
    | Every_cable -> (read_patches ~config_root (), Patchbay_engine.step_trigger)
    | Every_cable_of patches -> (patches, Patchbay_engine.step_trigger)
    | Panel_cables patch_id ->
        (read_patches ~panel_patch_id:patch_id ~config_root (),
         Patchbay_engine.step_panel_end ~patch_id)
    | Walk_cables { patches; patch_id; cable_ids } ->
        (patches, Patchbay_engine.step_walk_end ~patch_id ~cable_ids)
  in
  let now = match now with Some t -> t | None -> Time_compat.now () in
  (* A pass runs for every tool call that settles, and most patches listen to
     no tool. The rosters are read only for an event some cable can hear. *)
  if not (Patchbay_engine.some_port_hears ~patches:enabled_patches envelope)
  then
      {
        passed_at = now;
        revision_for = (fun _ -> None);
        unread = patches_unread;
        receiver = Patchbay_keeper_delivery.keeper_receiver;
        effects = [];
        run = (fun (_ : Patchbay_engine.dispatched_effect list) -> []);
      }
  else
      (* One reading of the authorization records for the step: who is a
         group's member, whose Keeper each one is, the standing of each patch
         owner and the reason the passage record gives come from the same
         records. *)
      let reading = Runtime_account_access.read_once () in
      let _, decide =
        prepare_step ~config ~config_root ~reading ~subject_owner
          ~reader:gate_reader
          ~keeper_absent:(Patchbay_keeper_delivery.keeper_absent ~config)
          ~prior_delivery:(prior_delivery ~config
            ~not_before:(Option.value happened_at ~default:now) envelope)
      in
      let effects, receiver, members_unread = decide ~step ~enabled_patches ?goal_links envelope in
      let revision_for = revisions enabled_patches in
      let run effects =
        execute_effects ~config ~now ~revision_for ?happened_at ?outcome ~rejection
          ?origin_turn_ref
          ~exits:{ addon = emit_for_addon ~config;
                   panel = emit_for_panel ~config;
                   walk = walk_exits ~config }
          ~members_unread
          ~announce:(fun () ->
            match effects with
            | [] -> ()
            | _ :: _ ->
                broadcast_patchbay_updated ())
          effects
      in
      {
        passed_at = now;
        revision_for;
        unread = patches_unread;
        receiver;
        effects;
        run;
      }

(* A pass for an event no source hands over again: it routes through the
   patches it read. *)
and route ~config ?now ?happened_at ?goal_links ?outcome ?origin_turn_ref ~subject_owner
    envelope : (Patchbay_engine.dispatched_effect * Patchbay_keeper_delivery.delivery_outcome) list =
  let pass =
    plan ~config ?now ?happened_at ?goal_links ?outcome ?origin_turn_ref ~subject_owner envelope
  in
  pass.run pass.effects

(* The host keeps the signal pending until its pass answers [Ok].
   A replay uses the same time and, for a panel, the same patch id. *)
and emit_for_addon ~config : Patchbay_addon_host.emit =
 fun ~happened_at envelope ->
  kept_pass ~on_refusal:Keep_retryable (fun () ->
      plan ~config ~happened_at ~subject_owner:Owner_in_backlog envelope)

and emit_for_panel ~config : Patchbay_panel_host.emit =
 fun ~patch_id ~happened_at ~outcome envelope ->
  kept_pass ~on_refusal:Keep_retryable (fun () ->
      plan ~config ~happened_at ~outcome:(Keeper_event_queue.Outcome_text outcome)
        ~via:(Panel_cables patch_id)
        ~subject_owner:Owner_in_backlog envelope)

(* How a walk's result leaves. The host compares the patch read here with the
   one its receipt settled with, and the result is routed by the same
   reading. Were the patches read again, one saved in between could lead a
   waiting cable to another receiver. The host keeps its receipt owing the
   result until every cable it settled with has an answer, and asks again on
   the next maintenance tick for the cables that have none. *)
and walk_exits ~config : Patchbay_walk_host.exits =
 fun ~patch_id ->
  let patches = read_patches ~config_root:(config_root_of config) () in
  match patches.unread with
  | _ :: _ as unread -> Error (patches_unread_detail unread)
  | [] ->
      let patch =
        List.find_opt
          (fun (patch : Patchbay_toml.patch_doc) ->
            String.equal patch.id patch_id)
          patches.enabled
      in
      let send ~cable_ids ~happened_at ~outcome envelope =
        whole_pass (fun () ->
            plan ~config ~happened_at ?outcome
              ~via:(Walk_cables { patches; patch_id; cable_ids })
              ~subject_owner:Owner_in_backlog envelope)
        |> Result.map (fun routed ->
               List.map
                 (fun cable_id ->
                   (cable_id, walk_send_result ~patch routed cable_id))
                 cable_ids)
      in
      let settled (key : Patch_walk_key.t) =
        Lane_addon_configuration_pass.walk_settled ~config
          { Lane_addon_exact.patch_id = Patchbay_first_class.slug_to_string key.patch_id
          ; walk_id = Patchbay_first_class.slug_to_string key.walk_id
          }
      in
      Ok { patch; send; settled }

let route_trigger ~config ?now ?goal_links ?origin_turn_ref ~subject_owner envelope =
  List.map fst (route ~config ?now ?goal_links ?origin_turn_ref ~subject_owner envelope)

let emit_trigger ~config ?now ?origin_turn_ref envelope =
  route_trigger ~config ?now ?origin_turn_ref ~subject_owner:Owner_in_backlog envelope

let emit_best_effort ~label ~config ?now ?goal_links ?origin_turn_ref
    ?(subject_owner = Owner_in_backlog) envelope =
  try
    let (_ : Patchbay_engine.dispatched_effect list) =
      route_trigger ~config ?now ?goal_links ?origin_turn_ref ~subject_owner envelope
    in
    ()
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_runtime: %s raised: %s" label
        (Printexc.to_string exn)
