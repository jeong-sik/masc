open Runtime_config_projection
open Runtime_schema
open Runtime_config_error
open Runtime_instance
open Runtime_config_text

(* An exact-output slot is a runtime binding a step made. Restating that binding
   elsewhere is how a slot came to point at a declaration nobody had written,
   and how a declared connect timeout stopped reaching the slot that runs on it
   (#37004). The slots are the bindings.

   The binding itself travels, not a list of fields read off it. Handing over a
   subset left the exact request without the connect deadline (#37004), then
   without the declared effort (#37326), then on a different wire than the
   Keeper's own requests (#37674) -- three turns of the same field going
   missing at this boundary. *)
let exact_output_targets runtimes =
  (* An exact-output slot resolves against the AGENT_CORE catalog, which speaks
     only of endpoints. A subscription CLI has none — it is a local binary named
     by [command] — so declaring one as a target only to have the binding
     resolver reject it reports a missing catalog provider where the truth is
     that this kind of runtime does no exact output. *)
  List.fold_right
    (fun (rt : t) targets ->
       match targets, rt.execution with
       | (Error (_ : Runtime_account_access.refusal) as refused), _ -> refused
       | Ok targets, Runtime_execution.Agent_core sealed ->
         (* The slot keeps the key, so the registry is
            where the key leaves the seal (plan D4). *)
         Result.map
           (fun config ->
           ({ target_ref = rt.id
            ; (* [enable_thinking] is a per-turn control the Keeper path sets as
                 it builds each request, so the binding config carries none yet.
                 An exact request has one shape and asks once, here, from the
                 same row the Keeper reads. *)
              binding =
                { config with
                  Llm_provider.Provider_config.enable_thinking =
                    Runtime_schema.thinking_request rt.model
                }
            ; (* A slot's credential is the key its binding already resolved --
                 the one the Keeper's requests carry, whatever source the
                 binding named. Handing over the environment name instead sent
                 the resolver back to read it a second time, and a binding fed
                 from a file or an inline value had no name to hand over, so it
                 reached the wire with no key at all. An environment name that
                 resolved to nothing stays named, so the refusal can say which. *)
              credential =
                (let key = config.Llm_provider.Provider_config.api_key in
                 match rt.provider.Runtime_schema.credentials with
                 | Some (Runtime_schema.Env name) when Llm_provider.Secret.is_empty key ->
                   Agent_core.Exact_output.Credential_unresolved
                     { environment_variable = name }
                 | Some (Runtime_schema.Env _ | Runtime_schema.File _ | Runtime_schema.Inline _)
                   -> Agent_core.Exact_output.Credential_resolved key
                 | None when Llm_provider.Secret.is_empty key ->
                   Agent_core.Exact_output.Credential_not_declared
                 | None -> Agent_core.Exact_output.Credential_resolved key)
            ; body_timeout_s = rt.provider.Runtime_schema.exact_body_timeout_s
            ; (* A model the catalog has no row for is a slot only through what
                 runtime.toml states for the five reads [Runtime_exact_reads]
                 names; a provider preset does not stand in for one of them.
                 The capability override alone says nothing
                 about that: on the Anthropic wire the adapter copies the
                 catalog answer into it when the model states nothing
                 ([Runtime_adapter.with_client_history_replay]). Where all five
                 are stated, the slot answers with them as runtime.toml states
                 them, laid over what the binding's Keeper turns run on, which
                 is that override; a table that states them always yields one.
                 The provider's API shape (schema dialect, thinking control,
                 system prompt, document input) is that override's, so the
                 preset answers there where runtime.toml states nothing. A
                 model row, where the catalog has one, answers instead. *)
              model_declaration =
                (match
                   ( Runtime_exact_reads.parse rt
                   , Llm_provider.Provider_config.capabilities_for_config_model config )
                 with
                 | Ok stated, Some base ->
                   Agent_core.Exact_output.Declared_model
                     (Runtime_exact_reads.capabilities_over ~base stated)
                 | Ok (_ : Runtime_exact_reads.stated), None
                 | Error (_ : Runtime_exact_reads.t * Runtime_exact_reads.t list), (Some _ | None)
                   -> Agent_core.Exact_output.No_model_declaration)
            } : Agent_core.Exact_output.declared_target)
             :: targets)
           (Runtime_account_access.authorize_api sealed)
       | ( Ok (_ : Agent_core.Exact_output.declared_target list)
         , ( Runtime_execution.Codex_app_server _
           | Runtime_execution.Claude_code _
           | Runtime_execution.Acp _ ) ) -> targets)
    runtimes
    (Ok [])
;;

(* The configured runtimes an exact lane calls as CLI slots: the registry
   admits these ids as written and every other id as a catalog target. *)
let exact_output_cli_runtime_ids runtimes =
  List.filter_map
    (fun (runtime : t) ->
       match Runtime_config_load.exact_slot_kind_of_runtime runtime with
       | Runtime_schema.Exact_cli -> Some runtime.id
       | Runtime_schema.Exact_http -> None)
    runtimes
;;

type exact_output_catalog =
  { catalog_input : Agent_core.Exact_output.resolver_catalog_input
  ; catalog_cli_runtime_ids : string list
  ; catalog_description : string
  ; catalog_exact_slots : exact_slot_degradation
  ; catalog_turned_off_ids : string list
  }

(* The one place a registry build decides what rule 3 leaves out: boot, every
   config commit, the save preview and the on-disk rebuild check call this
   with the runtimes and lanes they are about to publish. A gap slot (its
   provider declares no [exact-body-timeout-s]) is not handed to the resolver,
   so the registry leaves it out and the lane keeps its other slots, CLI ones
   included; a lane left empty (every slot a gap or in [turned_off_ids]) is excused from the required lanes
   ([catalog_exact_slots.emptied_lane_ids]), so it alone is unavailable. The
   runtimes of an account at fault are in the table and in [turned_off_ids], and
   the registry is given none of them: one address it refuses would cost it
   every target. *)
let exact_output_resolver_catalog ~turned_off_ids ~exact_output_lane_decls runtimes =
  let exact_slots =
    Runtime_config_load.exact_slot_degradation_of ~turned_off_ids runtimes exact_output_lane_decls
  in
  let on = List.filter (fun (rt : t) -> not (List.mem rt.id turned_off_ids)) runtimes in
  Result.map
    (fun targets ->
      let targets =
        List.filter
          (fun (target : Agent_core.Exact_output.declared_target) ->
             not
               (List.exists
                  (fun (gap : exact_slot_body_deadline_gap) ->
                     String.equal gap.slot_id target.target_ref)
                  exact_slots.gaps))
          targets
      in
      { catalog_input = Agent_core.Exact_output.Embedded_with_targets targets
      ; catalog_cli_runtime_ids = exact_output_cli_runtime_ids on
      ; catalog_description =
          Printf.sprintf
            " from AGENT_CORE embedded catalog with %d runtime binding(s) as targets"
            (List.length targets)
      ; catalog_exact_slots = exact_slots
      ; catalog_turned_off_ids = turned_off_ids
      })
    (exact_output_targets on)
;;

let load_exact_output_resolver_snapshot catalog =
  Agent_core.Exact_output.load_resolver_snapshot
    ~target_binding_policy:Agent_core.Exact_output.Exclude_unbound_targets
    ~catalog
    ()
;;

(* Rule 3 (#38779): each exact slot whose HTTP provider declares no
   [exact-body-timeout-s] is left out of its lane, one line per slot naming
   the lane, slot, provider and the key to add, and one line per lane that
   leaves empty. The same lists are in the startup degradation report. Boot
   logs it before publishing, so it is said even when publication fails; a
   config commit logs it after replacing or keeping the registry, because a
   save may keep a gap the file already had. *)
let exact_slot_deadline_gap_text gap =
  Printf.sprintf
    "slot left out until its provider declares a whole-request deadline: %s (connect-timeout-s ends at the response headers and does not bound the body)"
    (exact_slot_body_deadline_gap_to_string gap)
;;

let warn_exact_slot_degradation (degradation : exact_slot_degradation) =
  List.iter
    (fun gap -> Log.Server.warn "exact_output: %s" (exact_slot_deadline_gap_text gap))
    degradation.gaps;
  List.iter
    (fun lane_id ->
       Log.Server.warn
         "exact_output: lane %S is unavailable, with nobody to call: the providers of its slots declare no %s, its bindings are turned off, its steps cannot run, its accounts are at fault, or nobody of the default order it follows does this job"
         lane_id
         Runtime_schema.exact_body_timeout_s_key)
    degradation.emptied_lane_ids
;;

(* Why a publication goes without a lane slot. The boot report and the
   deployment preflight name a slot in the same words, from this one
   classification. *)
type rejected_exact_slot_cause =
  | Turned_off
      (** The id is one of the [turned_off_ids] the caller judged with: a
          binding its text turns off (§3.2 Q5), the operator's own choice, or
          one of a step or an account this server came up past, which the load
          has named. Named but not counted as config debt. *)
  | Left_out_for_deadline of exact_slot_body_deadline_gap
  | No_target  (** The model catalog has no target for the slot. *)

let rejected_exact_slot_causes ~turned_off_ids ~gaps rejected_slots =
  (* A slot left out for rule 3 is rejected too, because its target was never
     handed to the resolver. [gaps] are the ones the registry was built with,
     not those of whatever table is loaded now. *)
  let deadline_gap_of (slot : Runtime_exact_output_registry.rejected_slot) =
    List.find_opt
      (fun (gap : exact_slot_body_deadline_gap) ->
         String.equal (Runtime_schema.exact_lane_key gap.owner) slot.lane_id
         && String.equal gap.slot_id slot.slot_id)
      gaps
  in
  List.map
    (fun (slot : Runtime_exact_output_registry.rejected_slot) ->
       match List.mem slot.slot_id turned_off_ids, deadline_gap_of slot with
       | true, (Some _ | None) -> slot, Turned_off
       | false, Some gap -> slot, Left_out_for_deadline gap
       | false, None -> slot, No_target)
    rejected_slots
;;

let rejected_exact_slot_text (slot : Runtime_exact_output_registry.rejected_slot) = function
  | Turned_off ->
    Printf.sprintf
      "lane %S walks without slot %d (%S): its account says enabled = false, its step cannot run, or its account is at fault"
      slot.lane_id
      slot.position
      slot.slot_id
  | Left_out_for_deadline gap -> exact_slot_deadline_gap_text gap
  | No_target ->
    Printf.sprintf
      "lane %S slot %d (%S) ignored because the model catalog has no target for it"
      slot.lane_id
      slot.position
      slot.slot_id
;;

let rejected_exact_slot_refusals ~turned_off_ids ~gaps rejected_slots =
  List.filter_map
    (fun (slot, cause) ->
       match cause with
       | Turned_off -> None
       | Left_out_for_deadline _ | No_target -> Some (rejected_exact_slot_text slot cause))
    (rejected_exact_slot_causes ~turned_off_ids ~gaps rejected_slots)
;;

let warn_rejected_exact_output_slots ~turned_off_ids ~gaps registry =
  let causes =
    rejected_exact_slot_causes
      ~turned_off_ids
      ~gaps
      (Runtime_exact_output_registry.rejected_slots registry)
  in
  List.iter
    (fun (slot, cause) ->
       match cause with
       | Left_out_for_deadline (_ : exact_slot_body_deadline_gap) ->
         (* Already named, one WARN per slot, by [warn_exact_slot_degradation];
            counted in the summary. *)
         ()
       | Turned_off | No_target ->
         Log.Server.warn "exact_output: %s" (rejected_exact_slot_text slot cause))
    causes;
  (* One consolidated line at ERROR, because per-slot WARNs read as
     tolerable degradation and get discounted: four lanes carried retired
     targets for days on 2026-08-28 while the warnings repeated unread. The
     count per cause and the lane list make the standing config debt visible
     once per publish. A turned-off slot is the operator's own choice, not
     debt, so it is named above and not counted here. *)
  let debt =
    List.filter
      (fun (_, cause) ->
         match cause with
         | Turned_off -> false
         | Left_out_for_deadline _ | No_target -> true)
      causes
  in
  (match debt with
   | [] -> ()
   | debt ->
     let lanes =
       debt
       |> List.map (fun ((slot : Runtime_exact_output_registry.rejected_slot), _) ->
              slot.lane_id)
       |> List.sort_uniq String.compare
     in
     let count predicate =
       List.length (List.filter (fun (_, cause) -> predicate cause) debt)
     in
     Log.Server.error
       "exact_output: %d slot(s) ignored across %d lane(s) (%s): %d without a target in the model catalog, %d whose provider declares no %s — fix runtime.toml"
       (List.length debt)
       (List.length lanes)
       (String.concat ", " lanes)
       (count (function
          | No_target -> true
          | Turned_off | Left_out_for_deadline _ -> false))
       (count (function
          | Left_out_for_deadline _ -> true
          | Turned_off | No_target -> false))
       Runtime_schema.exact_body_timeout_s_key)
;;

let warn_rejected_exact_output_bindings registry =
  List.iter
    (fun (binding : Agent_core.Exact_output.rejected_target_binding) ->
       Log.Server.warn
         "exact_output: target %S excluded from the frozen resolver because its %s binding is missing; lane admission will decide whether required targets remain"
         binding.target_ref
         (Runtime_exact_output_registry.binding_component_to_string binding.component))
    (Runtime_exact_output_registry.rejected_target_bindings registry)
;;

let warn_lane_without_a_target registry ~(lane : Runtime_config_load.exact_lane) ~feature =
  let lane_id = Standalone_lane.to_id lane in
  match Runtime_exact_output_registry.resolve_lane registry ~lane_id with
  | Ok { slots = _ :: _ } -> ()
  | Ok { slots = [] }
  | Error (Runtime_exact_output_registry.No_admitted_lane_slots _) ->
    Log.Server.warn
      "exact_output: %s is degraded because lane %S has no admitted target in the frozen catalog"
      feature
      lane_id
  | Error (Runtime_exact_output_registry.Exact_lane_off _) ->
    Log.Server.info "exact_output: lane %S is off; its candidate configuration is retained" lane_id
  | Error (Runtime_exact_output_registry.Exact_lane_unconfigured _) ->
    Log.Server.warn
      "exact_output: %s is degraded until [runtime.exact_output_lanes.%s] is configured with AGENT_CORE target refs"
      feature
      lane_id
;;

(* What boot logs after it publishes a registry, logged again after every
   config commit that replaces it, so a saved slot the new registry drops is
   named where an operator reads the boot report. [gaps] are the ones the
   registry was built from. *)
let report_exact_output_registry ~turned_off_ids ~gaps registry =
  warn_rejected_exact_output_bindings registry;
  warn_rejected_exact_output_slots ~turned_off_ids ~gaps registry;
  Runtime_verifier_lane.report_verifier_exact_lane_admission ();
  warn_lane_without_a_target registry ~lane:Runtime_config_load.Librarian ~feature:"librarian";
  warn_lane_without_a_target registry ~lane:Runtime_config_load.Verifier ~feature:"completion authority";
  warn_lane_without_a_target registry ~lane:Runtime_config_load.Board_attention ~feature:"Board attention";
  warn_lane_without_a_target registry ~lane:Runtime_config_load.Hitl_auto_judge ~feature:"HITL auto judge"
;;

(* How a config commit meets the exact-output registry. *)
type exact_output_commit_plan =
  | Commit_without_registry
  | Commit_with_registry of
      { prepared : Runtime_exact_output_registry.prepared_replacement
      ; application : Runtime_config_projection.exact_output_registry_application
      ; gaps : exact_slot_body_deadline_gap list
      }

let prepare_exact_output_replacement ~runtimes ~turned_off_ids ~lanes =
  let ( let* ) = Result.bind in
  let* catalog =
    match exact_output_resolver_catalog ~turned_off_ids ~exact_output_lane_decls:lanes runtimes with
    | Ok catalog -> Ok catalog
    | Error refusal ->
      (* No slot can be built, so there is no replacement. A process with no
         registry has nothing to replace either, and says that first, as
         [prepare_replacement] does. *)
      (match Runtime_exact_output_registry.current () with
       | Ok (_ : Runtime_exact_output_registry.t) ->
         Error (Runtime_exact_output_registry.Targets_refused refusal)
       | Error error -> Error error)
  in
  Runtime_exact_output_registry.prepare_replacement
    ~runtime_observations:(Runtime.exact_output_runtime_observations runtimes)
    ~cli_runtime_ids:catalog.catalog_cli_runtime_ids
    ~lanes
    ~excused_lane_ids:catalog.catalog_exact_slots.emptied_lane_ids
    ~load_resolver_snapshot:(fun () ->
      load_exact_output_resolver_snapshot catalog.catalog_input)
  |> Result.map (fun prepared ->
    prepared, catalog.catalog_exact_slots.gaps)
;;

(* Whether the text on disk -- the one this commit replaces -- rebuilds the
   registry. A file that cannot be read or does not load rebuilds nothing. *)
let on_disk_text_rebuilds_exact_output_registry ~config_path =
  match Runtime_config_file.load_file_result config_path with
  | Error (_ : string) -> false
  | Ok text ->
    (match Runtime_config_check.parse_and_validate_config_text ~config_path text with
     | Error (_ : string) -> false
     | Ok ((loaded : Runtime_config_load.materialized_config), lanes) ->
       Result.is_ok
         (prepare_exact_output_replacement
            ~runtimes:loaded.Runtime_config_load.runtimes ~turned_off_ids:loaded.Runtime_config_load.turned_off_ids ~lanes))
;;

(* The registry is rebuilt from the runtimes the committed text loads, the
   same derivation boot publishes from, so a saved binding reaches exact
   requests with the write rather than at the next restart (#38779).

   A text the registry cannot be rebuilt from is refused only when the text it
   replaces can be: then the fault is this text's. When the file on disk
   cannot be rebuilt either -- a hand-edited binding the resolver refuses --
   the fault predates this commit, and
   refusing would stop every keeper assignment and credential save until
   someone edits the file by hand, the way [validate_fusion_change] leaves a
   broken [fusion] alone. That commit goes through and keeps the published
   registry, and the receipt says it was kept and why. Pure: the preview runs
   it as well. *)
let plan_exact_output_commit ~config_path ~runtimes ~turned_off_ids ~lanes =
  match prepare_exact_output_replacement ~runtimes ~turned_off_ids ~lanes with
  | Error Runtime_exact_output_registry.Registry_not_published ->
    Ok Commit_without_registry
  | Ok (prepared, gaps) ->
    let application =
      match Runtime_exact_output_registry.replacement_outcome prepared with
      | Runtime_exact_output_registry.Registry_replaced -> Exact_output_registry_replaced
      | Runtime_exact_output_registry.Registry_unpublished ->
        Exact_output_registry_unpublished { reason = None }
    in
    Ok (Commit_with_registry { prepared; application; gaps })
  | Error
      (( Runtime_exact_output_registry.Publication_busy
       | Runtime_exact_output_registry.Replacement_base_changed
       | Runtime_exact_output_registry.Duplicate_lane_id _
       | Runtime_exact_output_registry.Empty_lane _
       | Runtime_exact_output_registry.Blank_lane_slot _
       | Runtime_exact_output_registry.Duplicate_lane_slot _
       | Runtime_exact_output_registry.Invalid_lane_slot _
       | Runtime_exact_output_registry.Required_lane_unavailable _
       | Runtime_exact_output_registry.Required_lane_disabled _
       | Runtime_exact_output_registry.Resolver_snapshot_rejected _
       | Runtime_exact_output_registry.Targets_refused _ ) as reason) ->
    if on_disk_text_rebuilds_exact_output_registry ~config_path
    then
      Error
        ("exact-output registry replacement rejected: "
         ^ Runtime_exact_output_registry.publication_error_to_string reason)
    else (
      let cli_observations = Runtime.binding_observations ~include_http:false runtimes in
      match Runtime_exact_output_registry.prepare_retention ~cli_observations () with
      | None -> Ok Commit_without_registry
      | Some prepared ->
        Ok (Commit_with_registry
              { prepared; application = Exact_output_registry_kept { reason }; gaps = [] }))
;;

let exact_output_registry_application_to_string = function
  | Exact_output_registry_replaced -> "replaced; targets are the runtime bindings"
  | Exact_output_registry_unpublished { reason = Some reason } ->
    "unpublished; the internal jobs do not run: " ^ reason
  | Exact_output_registry_unpublished { reason = None } ->
    "unpublished; there is no internal job to run"
  | Exact_output_registry_kept { reason } ->
    "kept as published; neither this text nor the file it replaced rebuilds it, \
     so the file on disk publishes no registry at the next boot: "
    ^ Runtime_exact_output_registry.publication_error_to_string reason
;;

(* After a commit that replaced the registry: what the committed text leaves
   out under rule 3 ([exact_slot_degradation], just recorded by
   [set_loaded]), then what the registry built from the committed text
   leaves out. A kept registry is reported by
   [report_kept_registry] instead. *)
let report_published_after_commit ~path ~turned_off_ids =
  let degradation = Runtime.exact_slot_degradation () in
  warn_exact_slot_degradation degradation;
  match Runtime_exact_output_registry.current () with
  | Ok registry ->
    report_exact_output_registry ~turned_off_ids ~gaps:degradation.gaps registry
  | Error error ->
    Log.Misc.warn
      "exact_output: registry after committing %s cannot be reported: %s"
      path
      (Runtime_exact_output_registry.publication_error_to_string error)
;;

(* The registry a kept commit leaves serving was built from an earlier text,
   so its rejected slots are listed without a reason: a reason is read from the
   committed text's gaps, which that registry was not built from. *)
let report_kept_registry ~path =
  warn_exact_slot_degradation (Runtime.exact_slot_degradation ());
  match Runtime_exact_output_registry.current () with
  | Ok registry ->
    let rejected = Runtime_exact_output_registry.rejected_slots registry in
    Log.Misc.warn
      "exact_output: the kept registry, built from a text earlier than %s, leaves out %d slot(s)%s; they are not diagnosed against the committed text"
      path
      (List.length rejected)
      (match rejected with
       | [] -> ""
       | _ :: _ ->
         " ("
         ^ String.concat
             ", "
             (List.map
                (fun (slot : Runtime_exact_output_registry.rejected_slot) ->
                   slot.lane_id ^ "/" ^ slot.slot_id)
                rejected)
         ^ ")")
  | Error error ->
    Log.Misc.warn
      "exact_output: the kept registry after committing %s cannot be reported: %s"
      path
      (Runtime_exact_output_registry.publication_error_to_string error)
;;

let report_exact_output_commit ~path ~turned_off_ids application =
  match application with
  | Exact_output_registry_replaced ->
    report_published_after_commit ~path ~turned_off_ids
  | Exact_output_registry_unpublished _ ->
    (* A server that cannot build one has warned why, and processes that never
       publish one (the TUI) commit too. *)
    Log.Misc.info
      "exact_output: %s committed; registry %s"
      path
      (exact_output_registry_application_to_string application)
  | Exact_output_registry_kept _ ->
    Log.Misc.warn
      "exact_output: %s committed; registry %s"
      path
      (exact_output_registry_application_to_string application);
    report_kept_registry ~path
;;

(* What the exact-output reports are about: the published registry's rejected
   slots and bindings, the loaded text's gaps and emptied lanes, and the stale
   reason. A commit logs the reports only when this changed, so a keeper
   assignment save does not repeat the whole per-slot report. *)
let exact_output_report_view () =
  let registry =
    match Runtime_exact_output_registry.current () with
    | Ok registry ->
      Some
        ( List.sort
            compare
            (List.map
               (fun (slot : Runtime_exact_output_registry.rejected_slot) ->
                  slot.lane_id, slot.slot_id)
               (Runtime_exact_output_registry.rejected_slots registry))
        , List.sort
            String.compare
            (List.map
               (fun (binding : Agent_core.Exact_output.rejected_target_binding) ->
                  binding.target_ref)
               (Runtime_exact_output_registry.rejected_target_bindings registry)) )
    | Error (_ : Runtime_exact_output_registry.publication_error) -> None
  in
  let degradation = Runtime.exact_slot_degradation () in
  ( registry
  , List.sort
      compare
      (List.map
         (fun (gap : exact_slot_body_deadline_gap) ->
            Runtime_schema.exact_lane_key gap.owner, gap.slot_id, gap.provider_id)
         degradation.gaps)
  , List.sort String.compare degradation.emptied_lane_ids
  , Option.map
      (fun (stale : Runtime_config_projection.exact_output_registry_stale) -> stale.stale_reason)
      (Runtime.exact_output_registry_stale ()) )
;;

(* After a commit's write is visible: record whether the registry now serving
   is stale, then report when anything the reports are about changed. A kept
   registry stays stale since the first commit that kept it. *)
let record_exact_output_commit ~path ~turned_off_ids ~previous_view (receipt : Runtime_config_projection.config_commit_receipt) =
  let application = receipt.exact_output_registry in
  Atomic.set
    Runtime.exact_output_registry_stale_ref
    (match application with
     | Exact_output_registry_kept { reason } ->
       let stale_since_commit =
         match Runtime.exact_output_registry_stale () with
         | Some previous -> previous.stale_since_commit
         | None -> receipt.order
       in
       Some { stale_reason = reason; stale_since_commit }
     | Exact_output_registry_replaced | Exact_output_registry_unpublished _ -> None);
  if exact_output_report_view () <> previous_view
  then report_exact_output_commit ~path ~turned_off_ids application
  else
    Log.Misc.debug
      "exact_output: %s committed; registry %s; nothing it leaves out changed"
      path
      (exact_output_registry_application_to_string application);
  receipt
;;
