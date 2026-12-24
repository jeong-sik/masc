module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Waiting = Server_keeper_waiting_inventory
module Preview = Keeper_turn_preview
module Portrait_eq = Keeper_portrait_equipment
module Portrait_item = Keeper_portrait_item
open Result.Syntax

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  ; observer_instance_id : string
  ; read_turn_census :
      Workspace.config -> (Waiting.turns_waiting_typed, string) result
  }

let keeper_list_max_limit = 200

(* ------------------------------------------------------------------------- *)
(* Internal carriers for Query.keepers                                       *)
(* ------------------------------------------------------------------------- *)

type ownership_kind =
  | Ownership_operator
  | Ownership_person
  | Ownership_unknown

type ownership =
  { own_kind : ownership_kind
  ; own_account_id : string option
  }

type brief_meta =
  { bm_name : string
  ; bm_trace_id : string
  ; bm_created_at : string
  ; bm_updated_at : string
  ; bm_sandbox_profile : string
  }

type last_failure =
  { lf_cause : string
  ; lf_at_unix : float option
  }

type attention_state =
  | Attention_clear
  | Attention_retrying
  | Attention_blocked

type attention =
  { att_state : attention_state
  ; att_summary : string option
  }

type path_rest_status =
  | Path_serving
  | Path_resting

type path_rest =
  { pr_status : path_rest_status
  ; pr_runtime_id : string
  ; pr_release_at : float option
  ; pr_release_basis : string option
  }

type turn_failure_streak =
  { tfs_count : int
  ; tfs_since : float option
  }

type recent_turn_slot =
  { rts_starts_at : int
  ; rts_ok : int
  ; rts_rested : int
  ; rts_failed : int
  ; rts_scheduled : int
  ; rts_reacted : int
  ; rts_chat : int
  ; rts_own : int
  ; rts_unknown : int
  }

type recent_turns =
  { rt_known_since : float
  ; rt_slots : recent_turn_slot list
  }

type context_provenance =
  | Ctx_measured
  | Ctx_estimated
  | Ctx_unavailable

type context_observation =
  { ctx_ratio : float option
  ; ctx_tokens : int option
  ; ctx_max : int option
  ; ctx_source : string option
  ; ctx_provenance : context_provenance
  ; ctx_estimated_ratio : float option
  ; ctx_unavailable_reason : string option
  ; ctx_observed_at : string option
  ; ctx_absolute_turn : int option
  }

type effective_meta_error =
  { eme_keeper : string
  ; eme_message : string
  ; eme_terminal_reason : string
  ; eme_severity : string
  ; eme_operator_action_required : bool
  ; eme_next_action : string
  }

type portrait_equipment =
  { pe_face : string
  ; pe_neck : string
  ; pe_head : string
  ; pe_hand : string
  ; pe_base : string
  ; pe_back : string
  }

type portrait_reading =
  | Portrait_ready of portrait_equipment
  | Portrait_unavailable of string

type candle_decay_entry =
  { cde_keeper : string
  ; cde_since : string
  ; cde_amount_milli : string
  }

type candle_decay_basis =
  { cdb_issued_milli : string
  ; cdb_burned_milli : string
  ; cdb_half_life_hours : int option
  ; cdb_keepers : candle_decay_entry list
  }

type roster_ready_row =
  { rr_name : string
  ; rr_keeper_id : string option
  ; rr_runtime_class : string
  ; rr_group : string option
  ; rr_ownership : ownership
  ; rr_meta : brief_meta
  ; rr_status : string
  ; rr_phase : string
  ; rr_health : string
  ; rr_paused : bool
  ; rr_next_action : string option
  ; rr_last_failure : last_failure option
  ; rr_runtime_blocker_summary : string option
  ; rr_runtime_blocker_signature : string option
  ; rr_attention : attention
  ; rr_runtime_lane_observation_json : string option
  ; rr_runtime_path_rest : path_rest
  ; rr_actions : Keeper_execution_receipt.operator_actions
  ; rr_failing_since : float option
  ; rr_turn_failure_streak : turn_failure_streak option
  ; rr_recent_turns : recent_turns option
  ; rr_keepalive_running : bool
  ; rr_activation_mode : string
  ; rr_runtime_id : string
  ; rr_created_at : string
  ; rr_updated_at : string
  ; rr_context : context_observation
  ; rr_portrait : portrait_reading
  ; rr_candle_balance_milli : string option
  ; rr_candle_account_revision : string option
  }

type roster_declared_row =
  { rd_name : string
  ; rd_runtime_class : string
  ; rd_group : string option
  ; rd_ownership : ownership
  ; rd_status : string
  ; rd_phase : string
  ; rd_keepalive_running : bool
  ; rd_attention : attention
  ; rd_preparation_requirements : Keeper_declared_roster.requirement list
  ; rd_portrait : portrait_reading
  ; rd_candle_balance_milli : string option
  ; rd_candle_account_revision : string option
  }

type roster_unreadable_row =
  { ru_name : string
  ; ru_runtime_class : string
  ; ru_group : string option
  ; ru_ownership : ownership
  ; ru_keepalive_running : bool
  ; ru_effective_meta_error : effective_meta_error
  ; ru_persisted_meta : brief_meta option
  ; ru_persisted_created_at : string option
  ; ru_persisted_updated_at : string option
  ; ru_persisted_activation_mode : string option
  ; ru_portrait : portrait_reading
  ; ru_candle_balance_milli : string option
  ; ru_candle_account_revision : string option
  }

type roster_row =
  | Row_ready of roster_ready_row
  | Row_declared of roster_declared_row
  | Row_unreadable of roster_unreadable_row


(* ------------------------------------------------------------------------- *)
(* Internal carriers for Query.keeperTurns                                   *)
(* ------------------------------------------------------------------------- *)

type response_channel_kind =
  | Chan_no_content
  | Chan_prefill
  | Chan_thinking
  | Chan_text

type prefill_progress =
  { pp_processed_tokens : int
  ; pp_total_tokens : int
  }

type open_response_view =
  { orv_channel : response_channel_kind
  ; orv_prefill : prefill_progress option
  ; orv_started_at_unix : float
  ; orv_since_unix : float
  }

type tool_cohort_view =
  { tcv_batch_index : int
  ; tcv_batch_size : int
  ; tcv_concurrent : bool
  }

type open_tool_view =
  { otv_tool_use_id : string option
  ; otv_name : string
  ; otv_stage : Preview.tool_stage
  ; otv_started_at_unix : float
  ; otv_since_unix : float
  ; otv_cohort : tool_cohort_view option
  ; otv_reach : string option
  }

type preparation_state_kind =
  | Prep_active
  | Prep_prepared
  | Prep_rejected
  | Prep_raised
  | Prep_cancelled

type preparation_view =
  { pv_phase : Preview.preparation_phase
  ; pv_turn_ref : string option
  ; pv_started_at_unix : float
  ; pv_state : preparation_state_kind
  ; pv_finished_at_unix : float option
  ; pv_elapsed_ns : string option
  }

type preparation_span_view =
  { psv_scope_id : int
  ; psv_parent_scope_id : int option
  ; psv_preparation : preparation_view
  }

type turn_preview_view =
  { tpv_status_text : string
  ; tpv_runtime_id : string option
  ; tpv_activity : Preview.activity
  ; tpv_open_activities : Preview.open_activity list
  ; tpv_text_tail : string
  ; tpv_text_position : Preview.source_position
  ; tpv_last_tool : string option
  ; tpv_last_failure : string option
  ; tpv_updated_at_unix : float
  ; tpv_revision : int
  ; tpv_preparation : preparation_view option
  ; tpv_preparation_timeline : preparation_span_view list option
  ; tpv_execution_scope_json : string option
  ; tpv_work_context : Preview.work_context option
  }

type active_turn_view =
  { atv_lane : Keeper_turn_slot.turn_lane
  ; atv_turn_ref : string option
  ; atv_started_at_unix : float
  ; atv_interrupt_token : string
  ; atv_owner_key : string
  ; atv_preview_observed_through : int
  ; atv_preview : turn_preview_view option
  }

(* What the waiting read says of one Keeper: its summary, [None] when the
   census does not name the Keeper, or why the fleet's waiting read failed. *)
type turn_waiting =
  (Waiting.keeper_turn_waiting option, Waiting.waiting_row list) result

type turn_ready_entry =
  { tre_keeper_name : string
  ; tre_chat_control_token : string
  ; tre_turn : active_turn_view option
  ; tre_waiting : turn_waiting
  }

type turn_unavailable_entry =
  { tue_keeper_name : string
  ; tue_detail : string
  ; tue_waiting : turn_waiting
  }

(* The caller may not read this Keeper's turn ([reads_keeper] said no). It
   carries the name alone: nothing read for the turn is in it. *)
type turn_refused_entry = { trf_keeper_name : string }

(* The turn of a Keeper the caller may read. [Query.keeperTurns] lists these
   only: it leaves a refused Keeper out. *)
type readable_turn =
  | Turn_ready of turn_ready_entry
  | Turn_unavailable of turn_unavailable_entry

type turn_entry =
  | Turn_readable of readable_turn
  | Turn_refused of turn_refused_entry

type turns_snapshot =
  { ts_observer_instance_id : string
  ; ts_keepers : readable_turn list
  ; ts_waiting_errors : Waiting.waiting_row list
  }

(* The turn of one Keeper as one page or node reads it ([Keeper.activeTurn]).
   [Error] is a field error: no read judge, or an unreadable census. *)
type turn_reader = Keeper_id.Keeper_name.t -> (turn_entry, string) result

(* A Keeper Node (RFC every-entity-is-a-node §3.5): the Keeper's name, what
   the roster observed of it, and the reader of its turn that every Keeper of
   the same page or node read shares. *)
type keeper =
  { keeper_name : Keeper_id.Keeper_name.t
  ; observation : roster_row
  ; turns : turn_reader
  }

type roster_page =
  { rp_observer_instance_id : string
  ; rp_keepers : keeper list
  ; rp_count : int
  ; rp_total : int
  ; rp_limit : int
  ; rp_truncated : bool
  ; rp_offset : int option
  ; rp_next_offset : int option
  ; rp_roster_revision : string option
  ; rp_name : string option
  ; rp_projection_cache_bypassed : bool
  ; rp_candle : Candle_observation.t option
  ; rp_candle_decay : candle_decay_basis option
  }

let ownership_of_name authz_state name =
  match
    Option.bind authz_state (fun (state : Authz_state.t) ->
      Authz_keeper_state.engine_owner state.Authz_state.keepers name)
  with
  | Some Authz_keeper_state.Operator ->
      { own_kind = Ownership_operator; own_account_id = None }
  | Some (Authz_keeper_state.Person (owner, _)) ->
      { own_kind = Ownership_person
      ; own_account_id = Some (Authz_types.User_id.to_string owner)
      }
  | None -> { own_kind = Ownership_unknown; own_account_id = None }

let portrait_slot_id equipment slot =
  match Portrait_item.in_slot equipment slot with
  | Some item -> Portrait_item.id item
  | None -> Portrait_item.empty_id slot

let candle_decay_of_observation candle =
  match Candle_observe.decay_basis candle with
  | None -> None
  | Some (Error reason) ->
      Log.Dashboard.warn "GraphQL keepers Candle decay basis unavailable: %s"
        reason;
      None
  | Some (Ok (basis : Candle_decay_basis.t)) ->
      let half_life_hours, keepers =
        match basis.decay with
        | Candle_decay_basis.No_decaying_balance -> (None, [])
        | Candle_decay_basis.Decaying { half_life; keepers } ->
            let hours =
              match half_life with
              | Candle_decay.Off -> None
              | Candle_decay.Hours h -> Some h
            in
            let rows =
              List.map
                (fun (keeper, (entry : Candle_decay_basis.keeper)) ->
                  { cde_keeper = keeper
                  ; cde_since = Candle_time.to_rfc3339 entry.since
                  ; cde_amount_milli = string_of_int entry.amount_milli
                  })
                keepers
            in
            (hours, rows)
      in
      Some
        { cdb_issued_milli = Z.to_string basis.issued_milli
        ; cdb_burned_milli = Z.to_string basis.burned_milli
        ; cdb_half_life_hours = half_life_hours
        ; cdb_keepers = keepers
        }

let portrait_of_reading = function
  | Portrait_eq.Ready eq ->
      Portrait_ready
        { pe_face = portrait_slot_id eq Portrait_item.Face
        ; pe_neck = portrait_slot_id eq Portrait_item.Neck
        ; pe_head = portrait_slot_id eq Portrait_item.Head
        ; pe_hand = portrait_slot_id eq Portrait_item.Hand
        ; pe_base = portrait_slot_id eq Portrait_item.Base
        ; pe_back = portrait_slot_id eq Portrait_item.Back
        }
  | Portrait_eq.Unavailable reason -> Portrait_unavailable reason

let brief_meta_of_meta (meta : Keeper_meta_contract.keeper_meta) =
  { bm_name = meta.name
  ; bm_trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id
  ; bm_created_at = meta.created_at
  ; bm_updated_at = meta.updated_at
  ; bm_sandbox_profile =
      Keeper_types_profile_sandbox.sandbox_profile_to_string meta.sandbox_profile
  }

let attention_of_reading = function
  | Keeper_status_bridge_blocker.Attention_clear ->
      { att_state = Attention_clear; att_summary = None }
  | Keeper_status_bridge_blocker.Attention_retrying ->
      { att_state = Attention_retrying; att_summary = None }
  | Keeper_status_bridge_blocker.Attention_blocked summary ->
      { att_state = Attention_blocked; att_summary = Some (Lazy.force summary) }

let finite (value : Finite_float.t) = (value :> float)

let path_rest_of_reading = function
  | Keeper_roster_row.Path_serving { runtime_id } ->
      { pr_status = Path_serving
      ; pr_runtime_id = runtime_id
      ; pr_release_at = None
      ; pr_release_basis = None
      }
  | Keeper_roster_row.Path_resting { runtime_id; release_at; release_basis } ->
      { pr_status = Path_resting
      ; pr_runtime_id = runtime_id
      ; pr_release_at = Option.map finite release_at
      ; pr_release_basis =
          Some (Keeper_turn_driver.release_basis_to_wire release_basis)
      }

let recent_turns_of_pulse (pulse : Keeper_roster_row.turn_pulse) =
  { rt_known_since = finite pulse.known_since
  ; rt_slots =
      List.map
        (fun ({ starts_at; tally; causes } : Keeper_turn_pulse.slot) ->
          { rts_starts_at = starts_at
          ; rts_ok = tally.ok
          ; rts_rested = tally.rested
          ; rts_failed = tally.failed
          ; rts_scheduled = causes.scheduled
          ; rts_reacted = causes.reacted
          ; rts_chat = causes.chat
          ; rts_own = causes.own
          ; rts_unknown = causes.unknown
          })
        pulse.slots
  }

let context_of_reading reading =
  let view = Keeper_context_observation_projection.view reading in
  { ctx_ratio = view.ratio
  ; ctx_tokens = view.tokens
  ; ctx_max = view.maximum
  ; ctx_source = view.source
  ; ctx_provenance =
      (match view.view_provenance with
       | Keeper_context_observation_projection.Provenance_measured -> Ctx_measured
       | Keeper_context_observation_projection.Provenance_estimated -> Ctx_estimated
       | Keeper_context_observation_projection.Provenance_unavailable -> Ctx_unavailable)
  ; ctx_estimated_ratio = view.view_estimated_ratio
  ; ctx_unavailable_reason = view.unavailable_reason
  ; ctx_observed_at = view.observed_at
  ; ctx_absolute_turn = view.absolute_turn
  }

let group_of_declaration = function
  | Keeper_declared_roster.Group_unread -> None
  | Keeper_declared_roster.Group_declared group -> group

let roster_row_of_reading ~authz_state ~portrait ~candle_balance ~candle_revision
    (row : Keeper_roster_row.row) =
  let name = Keeper_id.Keeper_name.to_string (Keeper_roster_row.row_name row) in
  let ownership = ownership_of_name authz_state name in
  let portrait = portrait_of_reading (portrait name) in
  let balance = candle_balance ~keeper:name in
  let revision = candle_revision ~keeper:name in
  match row with
  | Declared declared ->
      Row_declared
        { rd_name = name
        ; rd_runtime_class = Keeper_declared_roster.runtime_class
        ; rd_group = group_of_declaration declared.group
        ; rd_ownership = ownership
        ; rd_status = Keeper_declared_roster.status
        ; rd_phase = Keeper_state_machine.phase_to_string Keeper_declared_roster.phase
        ; rd_keepalive_running = false
        ; rd_attention = attention_of_reading Keeper_declared_roster.attention
        ; rd_preparation_requirements = declared.requirements
        ; rd_portrait = portrait
        ; rd_candle_balance_milli = balance
        ; rd_candle_account_revision = revision
        }
  | Unreadable unreadable ->
      let persisted = unreadable.persisted in
      Row_unreadable
        { ru_name = name
        ; ru_runtime_class = unreadable.runtime_class
        ; ru_group = group_of_declaration unreadable.group
        ; ru_ownership = ownership
        ; ru_keepalive_running = unreadable.keepalive_running
        ; ru_effective_meta_error =
            { eme_keeper = name
            ; eme_message = Keeper_roster_row.unreadable_message unreadable
            ; eme_terminal_reason = Keeper_roster_row.unreadable_terminal_reason
            ; eme_severity = Keeper_roster_row.unreadable_severity
            ; eme_operator_action_required = true
            ; eme_next_action = Keeper_roster_row.unreadable_next_action
            }
        ; ru_persisted_meta = Option.map brief_meta_of_meta persisted
        ; ru_persisted_created_at =
            Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.created_at) persisted
        ; ru_persisted_updated_at =
            Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.updated_at) persisted
        ; ru_persisted_activation_mode =
            Option.map
              (fun (meta : Keeper_meta_contract.keeper_meta) ->
                Keeper_activation_mode.to_string meta.activation_mode)
              persisted
        ; ru_portrait = portrait
        ; ru_candle_balance_milli = balance
        ; ru_candle_account_revision = revision
        }
  | Ready ready ->
      let meta = ready.meta in
      Row_ready
        { rr_name = name
        ; rr_keeper_id = Option.map Keeper_id.Uid.to_string meta.keeper_id
        ; rr_runtime_class = ready.runtime_class
        ; rr_group = ready.group
        ; rr_ownership = ownership
        ; rr_meta = brief_meta_of_meta meta
        ; rr_status = ready.status
        ; rr_phase = ready.phase
        ; rr_health = ready.health
        ; rr_paused = meta.paused
        ; rr_next_action = ready.next_action
        ; rr_last_failure =
            Option.map
              (fun ({ cause; at_unix } : Keeper_roster_row.last_failure) ->
                { lf_cause = cause; lf_at_unix = Option.map finite at_unix })
              ready.last_failure
        ; rr_runtime_blocker_summary = ready.runtime_blocker_summary
        ; rr_runtime_blocker_signature = ready.runtime_blocker_signature
        ; rr_attention = attention_of_reading ready.attention
        ; rr_runtime_lane_observation_json =
            Option.map
              (fun observation ->
                Yojson.Safe.to_string
                  (Keeper_execution_receipt.runtime_lane_observation_to_yojson observation))
              ready.runtime_lane
        ; rr_runtime_path_rest = path_rest_of_reading ready.path_rest
        ; rr_actions = ready.actions
        ; rr_failing_since = Option.map finite ready.failing_since
        ; rr_turn_failure_streak =
            Option.map
              (fun ({ count; since } : Keeper_roster_row.failure_streak) ->
                { tfs_count = count; tfs_since = Option.map finite since })
              ready.turn_failure_streak
        ; rr_recent_turns = Option.map recent_turns_of_pulse ready.recent_turns
        ; rr_keepalive_running = ready.keepalive_running
        ; rr_activation_mode = Keeper_activation_mode.to_string meta.activation_mode
        ; rr_runtime_id = ready.runtime_id
        ; rr_created_at = meta.created_at
        ; rr_updated_at = meta.updated_at
        ; rr_context = context_of_reading ready.context
        ; rr_portrait = portrait
        ; rr_candle_balance_milli = balance
        ; rr_candle_account_revision = revision
        }

(* Every roster row is listed under a Keeper name (Keeper_roster_row.row_name),
   so every row is a Keeper. *)
let keeper_of_row ~authz_state ~portrait ~candle_balance ~candle_revision ~turns row =
  { keeper_name = Keeper_roster_row.row_name row
  ; observation =
      roster_row_of_reading ~authz_state ~portrait ~candle_balance ~candle_revision row
  ; turns
  }

let current_authz_head authz_state =
  match authz_state with
  | None -> None
  | Some _ -> (
      match Runtime_account_access.current_multi_account_zone () with
      | None -> None
      | Some (zone, _now_ms) -> (
          match Authz_zone.read zone with
          | Ok trusted ->
              let snap = (trusted :> Authz_zone.snapshot) in
              Some (Authz_record.next_seq snap.Authz_zone.head)
          | Error (_ : Authz_zone.uncertain) -> None))

(* Candle wallet observations go to active Admin browser sessions only. *)
let candle_observation ~(auth : authorized) =
  if Keeper_access.is_admin_session auth.caller then
    Some (Candle_observe.read ~now:Time_compat.now ~base_path:auth.config.base_path)
  else None

let candle_readers = function
  | None -> ((fun ~keeper:_ -> None), fun ~keeper:_ -> None)
  | Some obs -> (Candle_observe.balance obs, Candle_observe.account_revision_reader obs)

let read_keepers_page ~(auth : authorized) ~turns ~fresh ~limit ~name ~offset =
  let* named =
    match name with
    | None -> Ok None
    | Some raw ->
        Keeper_id.Keeper_name.of_string (String.trim raw)
        |> Result.map Option.some
        |> Result.map_error Gql_field_error.failed
  in
  let* parsed_offset =
    match offset with
    | None -> Ok None
    | Some n ->
        if n < 0 || Option.is_some named then
          Error
            (Gql_field_error.Failed
               "offset must be one nonnegative decimal integer for a detailed \
                roster without name")
        else
          Keeper_roster_page.parse_offset ~detailed:true ~named:false
            [ ("offset", [ string_of_int n ]) ]
          |> Result.map_error Gql_field_error.failed
  in
  let limit =
    Option.value ~default:keeper_list_max_limit limit
    |> max 1
    |> min keeper_list_max_limit
  in
  let fresh = Option.value ~default:false fresh in
  let is_admin = Keeper_access.is_admin_session auth.caller in
  let instance = auth.observer_instance_id in
  let request : Keeper_tool_surface.list_request = { fresh; named; limit } in
  Domain_pool_ref.submit_io_or_inline ~name:"Graphql_keepers.keepers" (fun () ->
    let candle_obs = candle_observation ~auth in
    let candle_lazy = Option.map Lazy.from_val candle_obs in
    match
      Keeper_tool_surface.observer_detailed_page ?candle:candle_lazy
        ?offset:parsed_offset ~instance ~config:auth.config request
    with
    | Error message -> Error (Gql_field_error.Keeper_roster_unavailable message)
    | Ok { page = detailed; portrait; cache_bypassed } ->
        let page = Keeper_roster_row.page_of_detailed detailed in
        let rows = page.body.listed_rows in
        let window, name =
          match page.body.scope with
          | Keeper_roster_row.Detailed_named name -> None, Some name
          | Detailed_listed window -> window, None
        in
        let candle_balance, candle_revision = candle_readers candle_obs in
        Ok
          { rp_observer_instance_id = instance
          ; rp_keepers =
              List.map
                (keeper_of_row ~authz_state:auth.authz_state ~portrait
                   ~candle_balance ~candle_revision ~turns)
                rows
          ; rp_count = List.length rows
          ; rp_total = page.total
          ; rp_limit = page.limit
          ; rp_truncated = page.truncated
          ; rp_offset =
              Option.map
                (fun (window : Keeper_roster_page.window) -> window.offset)
                window
          ; rp_next_offset =
              Option.bind window
                (fun (window : Keeper_roster_page.window) -> window.next_offset)
          ; rp_roster_revision =
              Option.map
                (fun (window : Keeper_roster_page.window) ->
                  Keeper_roster_page.scoped_revision ~instance ~admin:is_admin
                    ~authz_head:(current_authz_head auth.authz_state)
                    window.roster_revision)
                window
          ; rp_name = Option.map Keeper_id.Keeper_name.to_string name
          ; rp_projection_cache_bypassed = cache_bypassed
          ; rp_candle = Option.map Candle_observe.summary candle_obs
          ; rp_candle_decay = Option.bind candle_obs candle_decay_of_observation
          })

(* ------------------------------------------------------------------------- *)
(* Projection helpers for Query.keeperTurns                                  *)
(* ------------------------------------------------------------------------- *)

let preparation_view_of (p : Preview.preparation) : preparation_view =
  let pv_state, pv_finished_at_unix, pv_elapsed_ns =
    match p.state with
    | Preview.Preparation_active -> (Prep_active, None, None)
    | Preview.Preparation_finished { outcome; elapsed_ns; finished_at } ->
        let state =
          match outcome with
          | Preview.Prepared -> Prep_prepared
          | Preview.Rejected -> Prep_rejected
          | Preview.Raised -> Prep_raised
          | Preview.Cancelled -> Prep_cancelled
        in
        (state, Some finished_at, Some (Int64.to_string elapsed_ns))
  in
  { pv_phase = p.phase
  ; pv_turn_ref = Option.map Ids.Turn_ref.to_string p.turn_ref
  ; pv_started_at_unix = p.started_at
  ; pv_state
  ; pv_finished_at_unix
  ; pv_elapsed_ns
  }

let preparation_span_view_of (span : Preview.preparation_span) :
    preparation_span_view =
  { psv_scope_id = (span.scope_id :> int)
  ; psv_parent_scope_id =
      Option.map
        (fun (id : Preview.preparation_scope_id) -> (id :> int))
        span.parent_scope_id
  ; psv_preparation = preparation_view_of span.preparation
  }

let preview_view_of ~include_preparation_timeline (preview : Preview.t) :
    turn_preview_view =
  { tpv_status_text = Preview.status_text preview
  ; tpv_runtime_id = preview.runtime_id
  ; tpv_activity = preview.activity
  ; tpv_open_activities = preview.open_activities
  ; tpv_text_tail = preview.text_tail
  ; tpv_text_position = preview.text_position
  ; tpv_last_tool = preview.last_tool
  ; tpv_last_failure = preview.last_failure
  ; tpv_updated_at_unix = preview.updated_at
  ; tpv_revision = preview.revision
  ; tpv_preparation = Option.map preparation_view_of preview.preparation
  ; tpv_preparation_timeline =
      (if include_preparation_timeline then
         Some
           (List.map preparation_span_view_of
              (Preview.preparation_spans preview.preparation_timeline))
       else None)
  ; tpv_execution_scope_json =
      Option.map
        (fun scope -> Yojson.Safe.to_string (Keeper_execution_scope_id.to_json scope))
        preview.execution_scope
  ; tpv_work_context = preview.work_context
  }

let open_response_view_of (r : Preview.open_response) : open_response_view =
  let orv_channel, orv_prefill =
    match r.channel with
    | Preview.No_content -> (Chan_no_content, None)
    | Preview.Prefill { response_id = _; processed_tokens; total_tokens } ->
        ( Chan_prefill
        , Some
            { pp_processed_tokens = processed_tokens
            ; pp_total_tokens = total_tokens
            } )
    | Preview.Thinking -> (Chan_thinking, None)
    | Preview.Text -> (Chan_text, None)
  in
  { orv_channel
  ; orv_prefill
  ; orv_started_at_unix = r.started_at
  ; orv_since_unix = r.since
  }

let open_tool_view_of (t : Preview.open_tool) : open_tool_view =
  let otv_cohort =
    Option.map
      (fun ({ Agent_core.Tool_contract.batch_index
            ; batch_size
            ; execution_mode
            ; _
            } : Agent_core.Tool_contract.schedule) ->
        let tcv_concurrent =
          match execution_mode with
          | Agent_core.Tool_contract.Concurrent -> true
          | Agent_core.Tool_contract.Serial -> false
        in
        { tcv_batch_index = batch_index
        ; tcv_batch_size = batch_size
        ; tcv_concurrent
        })
      t.cohort
  in
  { otv_tool_use_id = t.tool_use_id
  ; otv_name = t.tool_name
  ; otv_stage = t.stage
  ; otv_started_at_unix = t.started_at
  ; otv_since_unix = t.since
  ; otv_cohort
  ; otv_reach = Option.map Keeper_tool_reach.to_wire t.reach
  }

let keeper_read_policy_missing = "Keeper read policy is not configured"

let read_turn_census ~(auth : authorized) =
  auth.read_turn_census auth.config
  |> Result.map_error (Printf.sprintf "keeper name census failed: %s")

let census_names = function
  | Waiting.Typed_waiting_by_name rows -> List.map fst rows
  | Waiting.Typed_waiting_unavailable { keeper_names; errors = _ } -> keeper_names

let census_waiting census name : turn_waiting =
  match census with
  | Waiting.Typed_waiting_by_name rows -> Ok (List.assoc_opt name rows)
  | Waiting.Typed_waiting_unavailable { keeper_names = _; errors } -> Error errors

let census_waiting_errors = function
  | Waiting.Typed_waiting_by_name _ -> []
  | Waiting.Typed_waiting_unavailable { keeper_names = _; errors } -> errors

(* One Keeper's turn: its owner's turn in flight and chat token, or why the
   owner cannot be read. It reads memory only. *)
let readable_turn_of ~base_path ~preparation_details_for census keeper_name =
  let waiting = census_waiting census keeper_name in
  match Keeper_owner_registry.get ~base_path ~keeper_name with
  | Error error ->
      Turn_unavailable
        { tue_keeper_name = keeper_name
        ; tue_detail = Keeper_owner_registry.lookup_error_to_string error
        ; tue_waiting = waiting
        }
  | Ok owner ->
      let turn_opt =
        match Keeper_owner.turn_in_flight owner with
        | None -> None
        | Some (turn : Keeper_turn_slot.turn_in_flight) ->
            let preview_observed_through, preview =
              Preview.current_for_turn_with_revision ~base_path ~keeper_name
                ~interrupt_token:turn.interrupt_token
            in
            let include_preparation_timeline =
              Option.exists (String.equal keeper_name) preparation_details_for
            in
            let token_str = Keeper_interrupt_token.to_string turn.interrupt_token in
            Some
              { atv_lane = turn.lane
              ; atv_turn_ref =
                  Keeper_autonomous_stream.current ~base_path ~keeper_name
                  |> Option.map Ids.Turn_ref.to_string
              ; atv_started_at_unix = turn.started_at
              ; atv_interrupt_token = token_str
              ; atv_owner_key =
                  Sse_wire.keeper_turn_observation_key ~interrupt_token:token_str
              ; atv_preview_observed_through = preview_observed_through
              ; atv_preview =
                  Option.map (preview_view_of ~include_preparation_timeline) preview
              }
      in
      Turn_ready
        { tre_keeper_name = keeper_name
        ; tre_chat_control_token = Keeper_owner.chat_control_token owner
        ; tre_turn = turn_opt
        ; tre_waiting = waiting
        }

let read_keeper_turns ~(auth : authorized) ~preparation_details_for =
  match auth.reads_keeper with
  | None -> Error keeper_read_policy_missing
  | Some reads_keeper ->
      Domain_pool_ref.submit_io_or_inline ~name:"Graphql_keepers.keeper_turns"
        (fun () ->
          Result.map
            (fun census ->
              { ts_observer_instance_id = auth.observer_instance_id
              ; ts_keepers =
                  census_names census
                  |> List.filter reads_keeper
                  |> List.map
                       (readable_turn_of ~base_path:auth.config.base_path
                          ~preparation_details_for census)
              ; ts_waiting_errors = census_waiting_errors census
              })
            (read_turn_census ~auth))

(* The reader of [Keeper.activeTurn] for one page, whose Keepers share it, or
   for one [keeper_reader], whose Keepers share it too. A request that asks for
   two pages has two readers.

   The judge comes first, so a refused Keeper reads nothing of its turn.
   [Query.keeperTurns] also asks [CanReadState]; the [/graphql] route asks it
   of every query, so here the judge is the only question left.

   The census is read at most once, when the first readable Keeper's
   [activeTurn] is resolved, and never when no [activeTurn] is selected. It is
   not kept past the request: the roster cache holds
   [Keeper_tool_surface] pages, not this reader, and the response cache holds
   no Keeper.

   The census is a plain [Lazy.t]. Two fibers never force it at once, so it
   cannot raise [Lazy.Undefined]: the GraphQL Io is the identity monad
   ([Gql_field_error.Schema]), so one query's fields resolve one after
   another in the fiber that runs the query, and only that query's values
   hold this reader. While the census waits on the domain pool, that fiber
   is suspended and nothing else can reach the [Lazy.t].

   A readable Keeper's entry is the one [Query.keeperTurns] gives it without
   [preparationDetailsFor]. A Keeper the census does not name (a declared
   Keeper) has no waiting summary, and its owner read decides the rest. *)
let turn_reader ~(auth : authorized) : turn_reader =
  let census =
    lazy
      (Domain_pool_ref.submit_io_or_inline ~name:"Graphql_keepers.turn_census"
         (fun () -> read_turn_census ~auth))
  in
  fun keeper_name ->
    match auth.reads_keeper with
    | None -> Error keeper_read_policy_missing
    | Some reads_keeper ->
        let name = Keeper_id.Keeper_name.to_string keeper_name in
        if not (reads_keeper name) then Ok (Turn_refused { trf_keeper_name = name })
        else
          Result.map
            (fun census ->
              Turn_readable
                (readable_turn_of ~base_path:auth.config.base_path
                   ~preparation_details_for:None census name))
            (Lazy.force census)

module Name_map = Map.Make (Keeper_id.Keeper_name)

type keeper_reader = Keeper_id.Keeper_name.t -> keeper Graphql_node_ref.loaded

(* The Keepers [node(id:)] and every edge of one request read. Many Tasks can
   name one Keeper, so a name's row is read once and kept in [loaded]. Only the
   request's fiber calls the reader, one field after another (see
   [turn_reader]), so [loaded] needs no lock. *)
let keeper_reader ~(auth : authorized) : keeper_reader =
  let turns = turn_reader ~auth in
  let roster =
    Domain_pool_ref.submit_io_or_inline ~name:"Graphql_keepers.keeper_names"
      (fun () ->
        let candle_obs = candle_observation ~auth in
        Result.map
          (fun row_of -> row_of, candle_readers candle_obs)
          (Keeper_tool_surface.observer_keepers
             ?candle:(Option.map Lazy.from_val candle_obs)
             ~config:auth.config ()))
  in
  match roster with
  (* The failure [Query.keepers] answers, with its message and its
     KEEPER_ROSTER_UNAVAILABLE code. *)
  | Error message ->
      fun (_ : Keeper_id.Keeper_name.t) ->
        Graphql_node_ref.Failed (Gql_field_error.Keeper_roster_unavailable message)
  | Ok (row_of, (candle_balance, candle_revision)) ->
      let read keeper_name =
        Domain_pool_ref.submit_io_or_inline ~name:"Graphql_keepers.keeper" (fun () ->
          match row_of keeper_name with
          | None -> Graphql_node_ref.Hidden
          | Some { Keeper_tool_surface.keeper_row; keeper_portrait } ->
              Graphql_node_ref.Found
                (keeper_of_row ~authz_state:auth.authz_state ~portrait:keeper_portrait
                   ~candle_balance ~candle_revision ~turns keeper_row))
      in
      let loaded = ref Name_map.empty in
      fun keeper_name ->
        (match Name_map.find_opt keeper_name !loaded with
         | Some answer -> answer
         | None ->
             let answer = read keeper_name in
             loaded := Name_map.add keeper_name answer !loaded;
             answer)

(* ------------------------------------------------------------------------- *)
(* GraphQL schema builders (polymorphic in ['ctx])                           *)
(* ------------------------------------------------------------------------- *)

type 'ctx roster_page_typ =
  { page_typ : ('ctx, roster_page option) Schema.typ
  ; keeper_typ : ('ctx, keeper option) Schema.typ
  ; keeper_as_node : keeper -> ('ctx, [ `Node ]) Schema.abstract_value
  ; turns_snapshot_typ : ('ctx, turns_snapshot option) Schema.typ
  }

let keeper_typ types = types.keeper_typ
let keeper_as_node types = types.keeper_as_node

let make_roster_types ~node_typ ~turn_entry_union ~inject_turn_entry ~turns_snapshot_typ () =
  let module Receipt = Keeper_execution_receipt in
  let receipt_enum name wire values =
    Schema.enum name
      ~values:(List.map (fun value ->
        Schema.enum_value (String.uppercase_ascii (wire value)) ~value) values)
  in
  let receipt_kind =
    receipt_enum "KeeperReceiptDispositionKind"
      Receipt.operator_disposition_kind_to_string Receipt.all_of_operator_disposition_kind
  in
  let receipt_reason =
    receipt_enum "KeeperReceiptDispositionReason"
      Receipt.operator_disposition_reason_to_string Receipt.all_of_operator_disposition_reason
  in
  let receipt_disposition =
    Schema.obj "KeeperReceiptDisposition"
      ~fields:
        [ Schema.field "kind" ~typ:(Schema.non_null receipt_kind) ~args:Arg.[]
            ~resolve:(fun _ (kind, _) -> kind)
        ; Schema.field "reason" ~typ:(Schema.non_null receipt_reason) ~args:Arg.[]
            ~resolve:(fun _ (_, reason) -> reason)
        ]
  in
  let ownership_kind_enum =
    Schema.enum "KeeperOwnershipKind"
      ~values:
        [ Schema.enum_value "OPERATOR" ~value:Ownership_operator
        ; Schema.enum_value "PERSON" ~value:Ownership_person
        ; Schema.enum_value "UNKNOWN" ~value:Ownership_unknown
        ]
  in
  let ownership_typ =
    Schema.obj "KeeperOwnership"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null ownership_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (o : ownership) -> o.own_kind)
        ; Schema.field "ownerAccountId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (o : ownership) -> o.own_account_id)
        ]
  in
  let brief_meta_typ =
    Schema.obj "KeeperBriefMeta"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : brief_meta) -> m.bm_name)
        ; Schema.field "traceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : brief_meta) -> m.bm_trace_id)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : brief_meta) -> m.bm_created_at)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : brief_meta) -> m.bm_updated_at)
        ; Schema.field "sandboxProfile"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : brief_meta) -> m.bm_sandbox_profile)
        ]
  in
  let last_failure_typ =
    Schema.obj "KeeperLastFailure"
      ~fields:
        [ Schema.field "cause"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (lf : last_failure) -> lf.lf_cause)
        ; Schema.field "atUnix"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (lf : last_failure) -> lf.lf_at_unix)
        ]
  in
  let attention_state_enum =
    Schema.enum "KeeperAttentionState"
      ~values:
        [ Schema.enum_value "CLEAR" ~value:Attention_clear
        ; Schema.enum_value "RETRYING" ~value:Attention_retrying
        ; Schema.enum_value "BLOCKED" ~value:Attention_blocked
        ]
  in
  let attention_typ =
    Schema.obj "KeeperAttention"
      ~fields:
        [ Schema.field "state"
            ~typ:(Schema.non_null attention_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (a : attention) -> a.att_state)
        ; Schema.field "summary"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (a : attention) -> a.att_summary)
        ]
  in
  let path_rest_status_enum =
    Schema.enum "KeeperPathRestStatus"
      ~values:
        [ Schema.enum_value "SERVING" ~value:Path_serving
        ; Schema.enum_value "RESTING" ~value:Path_resting
        ]
  in
  let path_rest_typ =
    Schema.obj "KeeperPathRest"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null path_rest_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (p : path_rest) -> p.pr_status)
        ; Schema.field "runtimeId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : path_rest) -> p.pr_runtime_id)
        ; Schema.field "releaseAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (p : path_rest) -> p.pr_release_at)
        ; Schema.field "releaseBasis"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : path_rest) -> p.pr_release_basis)
        ]
  in
  let turn_failure_streak_typ =
    Schema.obj "KeeperTurnFailureStreak"
      ~fields:
        [ Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : turn_failure_streak) -> s.tfs_count)
        ; Schema.field "since"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (s : turn_failure_streak) -> s.tfs_since)
        ]
  in
  let recent_turn_slot_typ =
    Schema.obj "KeeperRecentTurnSlot"
      ~fields:
        [ Schema.field "startsAt"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_starts_at)
        ; Schema.field "ok"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_ok)
        ; Schema.field "rested"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_rested)
        ; Schema.field "failed"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_failed)
        ; Schema.field "scheduled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_scheduled)
        ; Schema.field "reacted"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_reacted)
        ; Schema.field "chat"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_chat)
        ; Schema.field "own"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_own)
        ; Schema.field "unknown"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : recent_turn_slot) -> s.rts_unknown)
        ]
  in
  let recent_turns_typ =
    Schema.obj "KeeperRecentTurns"
      ~fields:
        [ Schema.field "knownSince"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (rt : recent_turns) -> rt.rt_known_since)
        ; Schema.field "slots"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null recent_turn_slot_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (rt : recent_turns) -> rt.rt_slots)
        ]
  in
  let context_provenance_enum =
    Schema.enum "KeeperContextProvenance"
      ~values:
        [ Schema.enum_value "MEASURED" ~value:Ctx_measured
        ; Schema.enum_value "ESTIMATED" ~value:Ctx_estimated
        ; Schema.enum_value "UNAVAILABLE" ~value:Ctx_unavailable
        ]
  in
  let context_observation_typ =
    Schema.obj "KeeperContextObservation"
      ~fields:
        [ Schema.field "contextRatio"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_ratio)
        ; Schema.field "contextTokens"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_tokens)
        ; Schema.field "contextMax"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_max)
        ; Schema.field "contextSource"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_source)
        ; Schema.field "provenance"
            ~typ:(Schema.non_null context_provenance_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_provenance)
        ; Schema.field "estimatedContextRatio"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_estimated_ratio)
        ; Schema.field "metricsUnavailableReason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_unavailable_reason)
        ; Schema.field "observedAt"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_observed_at)
        ; Schema.field "absoluteTurn"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : context_observation) -> c.ctx_absolute_turn)
        ]
  in
  let preparation_requirement_enum =
    Schema.enum "KeeperPreparationRequirement"
      ~values:
        [ Schema.enum_value "RUNTIME_CHECK_REQUIRED"
            ~value:Keeper_declared_roster.Runtime_check_required
        ; Schema.enum_value "SANDBOX_CHECK_REQUIRED"
            ~value:Keeper_declared_roster.Sandbox_check_required
        ; Schema.enum_value "DECLARATION_INVALID"
            ~value:Keeper_declared_roster.Declaration_invalid
        ]
  in
  let effective_meta_error_typ =
    Schema.obj "KeeperEffectiveMetaError"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : effective_meta_error) -> e.eme_keeper)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : effective_meta_error) -> e.eme_message)
        ; Schema.field "terminalReason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : effective_meta_error) -> e.eme_terminal_reason)
        ; Schema.field "severity"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : effective_meta_error) -> e.eme_severity)
        ; Schema.field "operatorActionRequired"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (e : effective_meta_error) ->
              e.eme_operator_action_required)
        ; Schema.field "nextAction"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : effective_meta_error) -> e.eme_next_action)
        ]
  in
  let portrait_equipment_typ =
    Schema.obj "KeeperPortraitEquipment"
      ~fields:
        [ Schema.field "face"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : portrait_equipment) -> e.pe_face)
        ; Schema.field "neck"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : portrait_equipment) -> e.pe_neck)
        ; Schema.field "head"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : portrait_equipment) -> e.pe_head)
        ; Schema.field "hand"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : portrait_equipment) -> e.pe_hand)
        ; Schema.field "base"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : portrait_equipment) -> e.pe_base)
        ; Schema.field "back"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : portrait_equipment) -> e.pe_back)
        ]
  in
  let portrait_ready_typ =
    Schema.obj "KeeperPortraitReady"
      ~fields:
        [ Schema.field "equipment"
            ~typ:(Schema.non_null portrait_equipment_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : portrait_equipment) -> e)
        ]
  in
  let portrait_unavailable_typ =
    Schema.obj "KeeperPortraitUnavailable"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let portrait_reading_union = Schema.union "KeeperPortraitReading" in
  let portrait_as_ready =
    Schema.add_type portrait_reading_union portrait_ready_typ
  in
  let portrait_as_unavailable =
    Schema.add_type portrait_reading_union portrait_unavailable_typ
  in
  let inject_portrait = function
    | Portrait_ready eq -> portrait_as_ready eq
    | Portrait_unavailable reason -> portrait_as_unavailable reason
  in
  let candle_off_typ =
    Schema.obj "KeeperCandleOff"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ () -> "off")
        ]
  in
  let candle_disabled_typ =
    Schema.obj "KeeperCandleDisabled"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : string) -> "disabled")
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let candle_ready_typ =
    Schema.obj "KeeperCandleReady"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Candle_balance.supply) -> "ready")
        ; Schema.field "issuedMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Candle_balance.supply) -> s.issued_milli)
        ; Schema.field "burnedMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Candle_balance.supply) -> s.burned_milli)
        ; Schema.field "circulatingMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Candle_balance.supply) -> s.circulating_milli)
        ]
  in
  let candle_observation_union = Schema.union "KeeperCandleObservation" in
  let candle_as_off = Schema.add_type candle_observation_union candle_off_typ in
  let candle_as_disabled =
    Schema.add_type candle_observation_union candle_disabled_typ
  in
  let candle_as_ready =
    Schema.add_type candle_observation_union candle_ready_typ
  in
  let inject_candle = function
    | Candle_observation.Off -> candle_as_off ()
    | Candle_observation.Disabled { reason } -> candle_as_disabled reason
    | Candle_observation.Ready supply -> candle_as_ready supply
  in
  let candle_decay_entry_typ =
    Schema.obj "KeeperCandleDecayEntry"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : candle_decay_entry) -> e.cde_keeper)
        ; Schema.field "since"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : candle_decay_entry) -> e.cde_since)
        ; Schema.field "amountMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : candle_decay_entry) -> e.cde_amount_milli)
        ]
  in
  let candle_decay_basis_typ =
    Schema.obj "KeeperCandleDecayBasis"
      ~fields:
        [ Schema.field "issuedMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : candle_decay_basis) -> b.cdb_issued_milli)
        ; Schema.field "burnedMilli"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : candle_decay_basis) -> b.cdb_burned_milli)
        ; Schema.field "halfLifeHours"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (b : candle_decay_basis) -> b.cdb_half_life_hours)
        ; Schema.field "keepers"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null candle_decay_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (b : candle_decay_basis) -> b.cdb_keepers)
        ]
  in
  let roster_ready_typ =
    Schema.obj "KeeperRosterReady"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_name)
        ; Schema.field "runtimeClass"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_runtime_class)
        ; Schema.field "group"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_group)
        ; Schema.field "ownership"
            ~typ:(Schema.non_null ownership_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_ownership)
        ; Schema.field "meta"
            ~typ:(Schema.non_null brief_meta_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_meta)
        ; Schema.field "status"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_status)
        ; Schema.field "phase"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_phase)
        ; Schema.field "health"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_health)
        ; Schema.field "paused"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_paused)
        ; Schema.field "nextAction"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_next_action)
        ; Schema.field "lastFailure"
            ~typ:last_failure_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_last_failure)
        ; Schema.field "runtimeBlockerSummary"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) ->
              r.rr_runtime_blocker_summary)
        ; Schema.field "runtimeBlockerSignature"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) ->
              r.rr_runtime_blocker_signature)
        ; Schema.field "attention"
            ~typ:(Schema.non_null attention_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_attention)
        ; Schema.field "runtimeLaneObservationJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) ->
              r.rr_runtime_lane_observation_json)
        ; Schema.field "runtimePathRest"
            ~typ:(Schema.non_null path_rest_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_runtime_path_rest)
        ; Schema.field "operatorDisposition"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) ->
              Option.map (fun (kind, _) -> Receipt.operator_disposition_kind_to_string kind)
                r.rr_actions.effective)
        ; Schema.field "operatorDispositionReason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) ->
              Option.map (fun (_, reason) -> Receipt.operator_disposition_reason_to_string reason)
                r.rr_actions.effective)
        ; Schema.field "receiptDisposition"
            ~typ:receipt_disposition
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_actions.recorded)
        ; Schema.field "failingSince"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_failing_since)
        ; Schema.field "turnFailureStreak"
            ~typ:turn_failure_streak_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_turn_failure_streak)
        ; Schema.field "recentTurns"
            ~typ:recent_turns_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_recent_turns)
        ; Schema.field "keepaliveRunning"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_keepalive_running)
        ; Schema.field "activationMode"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_activation_mode)
        ; Schema.field "runtimeId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_runtime_id)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_created_at)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_updated_at)
        ; Schema.field "context"
            ~typ:(Schema.non_null context_observation_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_context)
        ; Schema.field "portrait"
            ~typ:(Schema.non_null portrait_reading_union)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) ->
              inject_portrait r.rr_portrait)
        ; Schema.field "candleBalanceMilli"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) -> r.rr_candle_balance_milli)
        ; Schema.field "candleAccountRevision"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_ready_row) ->
              r.rr_candle_account_revision)
        ]
  in
  let roster_declared_typ =
    Schema.obj "KeeperRosterDeclared"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) -> r.rd_name)
        ; Schema.field "runtimeClass"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) -> r.rd_runtime_class)
        ; Schema.field "group"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) -> r.rd_group)
        ; Schema.field "ownership"
            ~typ:(Schema.non_null ownership_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) -> r.rd_ownership)
        ; Schema.field "status"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) -> r.rd_status)
        ; Schema.field "phase"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) -> r.rd_phase)
        ; Schema.field "keepaliveRunning"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) -> r.rd_keepalive_running)
        ; Schema.field "attention"
            ~typ:(Schema.non_null attention_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) -> r.rd_attention)
        ; Schema.field "preparationRequirements"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null preparation_requirement_enum)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) ->
              r.rd_preparation_requirements)
        ; Schema.field "portrait"
            ~typ:(Schema.non_null portrait_reading_union)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) ->
              inject_portrait r.rd_portrait)
        ; Schema.field "candleBalanceMilli"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) ->
              r.rd_candle_balance_milli)
        ; Schema.field "candleAccountRevision"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_declared_row) ->
              r.rd_candle_account_revision)
        ]
  in
  let roster_unreadable_typ =
    Schema.obj "KeeperRosterUnreadable"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) -> r.ru_name)
        ; Schema.field "runtimeClass"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) -> r.ru_runtime_class)
        ; Schema.field "group"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) -> r.ru_group)
        ; Schema.field "ownership"
            ~typ:(Schema.non_null ownership_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) -> r.ru_ownership)
        ; Schema.field "keepaliveRunning"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) ->
              r.ru_keepalive_running)
        ; Schema.field "effectiveMetaError"
            ~typ:(Schema.non_null effective_meta_error_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) ->
              r.ru_effective_meta_error)
        ; Schema.field "persistedMeta"
            ~typ:brief_meta_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) -> r.ru_persisted_meta)
        ; Schema.field "persistedCreatedAt"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) ->
              r.ru_persisted_created_at)
        ; Schema.field "persistedUpdatedAt"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) ->
              r.ru_persisted_updated_at)
        ; Schema.field "persistedActivationMode"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) ->
              r.ru_persisted_activation_mode)
        ; Schema.field "portrait"
            ~typ:(Schema.non_null portrait_reading_union)
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) ->
              inject_portrait r.ru_portrait)
        ; Schema.field "candleBalanceMilli"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) ->
              r.ru_candle_balance_milli)
        ; Schema.field "candleAccountRevision"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : roster_unreadable_row) ->
              r.ru_candle_account_revision)
        ]
  in
  let roster_row_union = Schema.union "KeeperRosterRow" in
  let row_as_ready = Schema.add_type roster_row_union roster_ready_typ in
  let row_as_declared = Schema.add_type roster_row_union roster_declared_typ in
  let row_as_unreadable =
    Schema.add_type roster_row_union roster_unreadable_typ
  in
  let inject_roster_row = function
    | Row_ready r -> row_as_ready r
    | Row_declared r -> row_as_declared r
    | Row_unreadable r -> row_as_unreadable r
  in
  let keeper_typ =
    Schema.obj (Graphql_node_ref.type_name Graphql_node_ref.Keeper_node)
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (k : keeper) ->
              Graphql_node_ref.encode (Graphql_node_ref.Keeper k.keeper_name))
        ; Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (k : keeper) ->
              Keeper_id.Keeper_name.to_string k.keeper_name)
        ; Schema.field "keeperId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (k : keeper) ->
              (* Only a started Keeper has a uid. An unreadable row's stored
                 metadata may be another Keeper's, so its uid is not this
                 Keeper's. *)
              match k.observation with
              | Row_ready r -> r.rr_keeper_id
              | Row_declared _ | Row_unreadable _ -> None)
        ; Schema.field "observation"
            ~typ:(Schema.non_null roster_row_union)
            ~args:Arg.[]
            ~resolve:(fun _ (k : keeper) -> inject_roster_row k.observation)
        ; Schema.io_field "activeTurn"
            ~doc:
              "This Keeper's turn, as Query.keeperTurns gives it. It follows \
               the Keeper's owner, not its roster row: a Keeper whose owner is \
               installed answers KeeperTurnReady even when its row is \
               KeeperRosterUnreadable. KeeperTurnUnavailable means no owner \
               answers for this name: none is installed, as for a Keeper only \
               declared, or its stored metadata names another Keeper. \
               KeeperTurnRefused means the caller may not read this Keeper's \
               turns; nobody may until the Keeper is registered, as with a \
               declaration file added by hand. A field error means the turn \
               census could not be read."
            ~typ:turn_entry_union
            ~args:Arg.[]
            ~resolve:(fun _ (k : keeper) ->
              (* Nullable, so a field error stays on this Keeper and does not
                 empty [members] (RFC every-entity-is-a-node §3.1-2). [null]
                 with no error never happens: no turn in flight is
                 [KeeperTurnReady.turn: null]. *)
              k.turns k.keeper_name
              |> Result.map (fun entry -> Some (inject_turn_entry entry))
              |> Result.map_error Gql_field_error.failed)
        ]
  in
  let keeper_as_node = Schema.add_type node_typ keeper_typ in
  let roster_page_typ =
    Schema.obj "KeeperRosterPage"
      ~fields:
        [ Schema.field "observerInstanceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_observer_instance_id)
        ; Schema.field "members"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) ->
              p.rp_keepers)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_count)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_total)
        ; Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_limit)
        ; Schema.field "truncated"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_truncated)
        ; Schema.field "offset"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_offset)
        ; Schema.field "nextOffset"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_next_offset)
        ; Schema.field "rosterRevision"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_roster_revision)
        ; Schema.field "name"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_name)
        ; Schema.field "projectionCacheBypassed"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_projection_cache_bypassed)
        ; Schema.field "candle"
            ~typ:candle_observation_union
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) ->
              Option.map inject_candle p.rp_candle)
        ; Schema.field "candleDecay"
            ~typ:candle_decay_basis_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : roster_page) -> p.rp_candle_decay)
        ]
  in
  { page_typ = roster_page_typ; keeper_typ; keeper_as_node; turns_snapshot_typ }

(* The [Query.keeperTurns] types. [Keeper.activeTurn] answers with the same
   [KeeperTurnEntry] union. *)
let make_turn_types () =
  let turn_lane_enum =
    Schema.enum "KeeperTurnLane"
      ~values:
        [ Schema.enum_value "AUTONOMOUS" ~value:Keeper_turn_slot.Autonomous
        ; Schema.enum_value "CHAT_OPERATION" ~value:Keeper_turn_slot.Chat_operation
        ; Schema.enum_value "MAINTENANCE" ~value:Keeper_turn_slot.Maintenance
        ]
  in
  let turn_activity_enum =
    Schema.enum "KeeperTurnActivity"
      ~values:
        [ Schema.enum_value "PREPARING" ~value:Preview.Preparing
        ; Schema.enum_value "AWAITING_RESPONSE" ~value:Preview.Awaiting_response
        ; Schema.enum_value "RECEIVING_RESPONSE"
            ~value:Preview.Receiving_response
        ; Schema.enum_value "TOOL_OBSERVED" ~value:Preview.Tool_observed
        ; Schema.enum_value "FAILED" ~value:Preview.Failed
        ]
  in
  let response_channel_enum =
    Schema.enum "KeeperTurnResponseChannel"
      ~values:
        [ Schema.enum_value "NO_CONTENT" ~value:Chan_no_content
        ; Schema.enum_value "PREFILL" ~value:Chan_prefill
        ; Schema.enum_value "THINKING" ~value:Chan_thinking
        ; Schema.enum_value "TEXT" ~value:Chan_text
        ]
  in
  let prefill_progress_typ =
    Schema.obj "KeeperTurnPrefillProgress"
      ~fields:
        [ Schema.field "processedTokens"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : prefill_progress) -> p.pp_processed_tokens)
        ; Schema.field "totalTokens"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : prefill_progress) -> p.pp_total_tokens)
        ]
  in
  let tool_stage_enum =
    Schema.enum "KeeperTurnToolStage"
      ~values:
        [ Schema.enum_value "REQUESTED" ~value:Preview.Tool_requested
        ; Schema.enum_value "EXECUTING" ~value:Preview.Tool_executing
        ]
  in
  let tool_cohort_typ =
    Schema.obj "KeeperTurnToolCohort"
      ~fields:
        [ Schema.field "batchIndex"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : tool_cohort_view) -> c.tcv_batch_index)
        ; Schema.field "batchSize"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : tool_cohort_view) -> c.tcv_batch_size)
        ; Schema.field "concurrent"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : tool_cohort_view) -> c.tcv_concurrent)
        ]
  in
  let open_response_typ =
    Schema.obj "KeeperTurnOpenResponse"
      ~fields:
        [ Schema.field "channel"
            ~typ:(Schema.non_null response_channel_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : open_response_view) -> r.orv_channel)
        ; Schema.field "prefill"
            ~typ:prefill_progress_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : open_response_view) -> r.orv_prefill)
        ; Schema.field "startedAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : open_response_view) -> r.orv_started_at_unix)
        ; Schema.field "sinceUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : open_response_view) -> r.orv_since_unix)
        ]
  in
  let open_tool_typ =
    Schema.obj "KeeperTurnOpenTool"
      ~fields:
        [ Schema.field "toolUseId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (t : open_tool_view) -> t.otv_tool_use_id)
        ; Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : open_tool_view) -> t.otv_name)
        ; Schema.field "stage"
            ~typ:(Schema.non_null tool_stage_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (t : open_tool_view) -> t.otv_stage)
        ; Schema.field "startedAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (t : open_tool_view) -> t.otv_started_at_unix)
        ; Schema.field "sinceUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (t : open_tool_view) -> t.otv_since_unix)
        ; Schema.field "cohort"
            ~typ:tool_cohort_typ
            ~args:Arg.[]
            ~resolve:(fun _ (t : open_tool_view) -> t.otv_cohort)
        ; Schema.field "reach"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (t : open_tool_view) -> t.otv_reach)
        ]
  in
  let open_activity_union = Schema.union "KeeperTurnOpenActivity" in
  let open_as_response = Schema.add_type open_activity_union open_response_typ in
  let open_as_tool = Schema.add_type open_activity_union open_tool_typ in
  let inject_open_activity = function
    | Preview.Response_open r -> open_as_response (open_response_view_of r)
    | Preview.Tool_open t -> open_as_tool (open_tool_view_of t)
  in
  let preparation_phase_enum =
    Schema.enum "KeeperTurnPreparationPhase"
      ~values:
        [ Schema.enum_value "TASK" ~value:Preview.Task_preparation
        ; Schema.enum_value "WORLD" ~value:Preview.World_preparation
        ; Schema.enum_value "CONTEXT" ~value:Preview.Context_preparation
        ; Schema.enum_value "PROMPT" ~value:Preview.Prompt_preparation
        ; Schema.enum_value "TOOLS" ~value:Preview.Tool_preparation
        ; Schema.enum_value "SKILLS" ~value:Preview.Skill_preparation
        ; Schema.enum_value "LANE_INPUTS" ~value:Preview.Lane_inputs_preparation
        ; Schema.enum_value "WORKSPACE_MEMORY"
            ~value:Preview.Workspace_memory_preparation
        ; Schema.enum_value "WIKI" ~value:Preview.Wiki_preparation
        ]
  in
  let preparation_state_enum =
    Schema.enum "KeeperTurnPreparationState"
      ~values:
        [ Schema.enum_value "ACTIVE" ~value:Prep_active
        ; Schema.enum_value "PREPARED" ~value:Prep_prepared
        ; Schema.enum_value "REJECTED" ~value:Prep_rejected
        ; Schema.enum_value "RAISED" ~value:Prep_raised
        ; Schema.enum_value "CANCELLED" ~value:Prep_cancelled
        ]
  in
  let preparation_typ =
    Schema.obj "KeeperTurnPreparation"
      ~fields:
        [ Schema.field "phase"
            ~typ:(Schema.non_null preparation_phase_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preparation_view) -> p.pv_phase)
        ; Schema.field "turnRef"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : preparation_view) -> p.pv_turn_ref)
        ; Schema.field "startedAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preparation_view) -> p.pv_started_at_unix)
        ; Schema.field "state"
            ~typ:(Schema.non_null preparation_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (p : preparation_view) -> p.pv_state)
        ; Schema.field "finishedAtUnix"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (p : preparation_view) -> p.pv_finished_at_unix)
        ; Schema.field "elapsedNs"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : preparation_view) -> p.pv_elapsed_ns)
        ]
  in
  let preparation_span_typ =
    Schema.obj "KeeperTurnPreparationSpan"
      ~fields:
        [ Schema.field "scopeId"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : preparation_span_view) -> s.psv_scope_id)
        ; Schema.field "parentScopeId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (s : preparation_span_view) -> s.psv_parent_scope_id)
        ; Schema.field "preparation"
            ~typ:(Schema.non_null preparation_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : preparation_span_view) -> s.psv_preparation)
        ]
  in
  let source_position_typ =
    Schema.obj "KeeperTurnSourcePosition"
      ~fields:
        [ Schema.field "generation"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Preview.source_position) -> p.generation)
        ; Schema.field "startByte"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Preview.source_position) -> p.start_byte)
        ]
  in
  let work_context_typ =
    Schema.obj "KeeperTurnWorkContext"
      ~fields:
        [ Schema.field "taskId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (w : Preview.work_context) -> w.task_id)
        ; Schema.field "startReasons"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (w : Preview.work_context) -> w.start_reasons)
        ]
  in
  let turn_preview_typ =
    Schema.obj "KeeperTurnPreview"
      ~fields:
        [ Schema.field "statusText"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_status_text)
        ; Schema.field "runtimeId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_runtime_id)
        ; Schema.field "activity"
            ~typ:(Schema.non_null turn_activity_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_activity)
        ; Schema.field "openActivities"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null open_activity_union)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) ->
              List.map inject_open_activity p.tpv_open_activities)
        ; Schema.field "textTail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_text_tail)
        ; Schema.field "textPosition"
            ~typ:(Schema.non_null source_position_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_text_position)
        ; Schema.field "lastTool"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_last_tool)
        ; Schema.field "lastFailure"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_last_failure)
        ; Schema.field "updatedAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_updated_at_unix)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_revision)
        ; Schema.field "preparation"
            ~typ:preparation_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_preparation)
        ; Schema.field "preparationTimeline"
            ~typ:(Schema.list (Schema.non_null preparation_span_typ))
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) ->
              p.tpv_preparation_timeline)
        ; Schema.field "executionScopeJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) ->
              p.tpv_execution_scope_json)
        ; Schema.field "workContext"
            ~typ:work_context_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : turn_preview_view) -> p.tpv_work_context)
        ]
  in
  let active_turn_typ =
    Schema.obj "KeeperActiveTurn"
      ~fields:
        [ Schema.field "lane"
            ~typ:(Schema.non_null turn_lane_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (t : active_turn_view) -> t.atv_lane)
        ; Schema.field "turnRef"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (t : active_turn_view) -> t.atv_turn_ref)
        ; Schema.field "startedAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (t : active_turn_view) -> t.atv_started_at_unix)
        ; Schema.field "interruptToken"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : active_turn_view) -> t.atv_interrupt_token)
        ; Schema.field "ownerKey"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : active_turn_view) -> t.atv_owner_key)
        ; Schema.field "previewObservedThrough"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (t : active_turn_view) ->
              t.atv_preview_observed_through)
        ; Schema.field "preview"
            ~typ:turn_preview_typ
            ~args:Arg.[]
            ~resolve:(fun _ (t : active_turn_view) -> t.atv_preview)
        ]
  in
  let waiting_state_enum =
    Schema.enum "KeeperTurnWaitingState"
      ~values:
        [ Schema.enum_value "IDLE" ~value:Waiting.Idle
        ; Schema.enum_value "BUSY" ~value:Waiting.Busy
        ; Schema.enum_value "WAITING" ~value:Waiting.Waiting
        ; Schema.enum_value "DEFERRED" ~value:Waiting.Deferred
        ]
  in
  let waiting_source_count_typ =
    Schema.obj "KeeperTurnWaitingSourceCount"
      ~fields:
        [ Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((source, _) : string * int) -> source)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, count) : string * int) -> count)
        ]
  in
  let waiting_head_typ =
    Schema.obj "KeeperTurnWaitingHead"
      ~fields:
        [ Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) ->
              Waiting.source_to_string r.source)
        ; Schema.field "waitingOn"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) -> r.waiting_on)
        ; Schema.field "what"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) -> r.what)
        ; Schema.field "wakeProducer"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) ->
              Waiting.wake_producer_to_string r.wake_producer)
        ; Schema.field "since"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) -> r.since)
        ; Schema.field "dueAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) -> r.due_at)
        ; Schema.field "nextAction"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) ->
              Waiting.next_action_to_string r.next_action)
        ]
  in
  let waiting_typ =
    Schema.obj "KeeperTurnWaiting"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Waiting.keeper_turn_waiting) -> w.keeper_name)
        ; Schema.field "state"
            ~typ:(Schema.non_null waiting_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Waiting.keeper_turn_waiting) -> w.state)
        ; Schema.field "waitingCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Waiting.keeper_turn_waiting) -> w.waiting_count)
        ; Schema.field "stateHoldingCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Waiting.keeper_turn_waiting) ->
              w.state_holding_count)
        ; Schema.field "sources"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null waiting_source_count_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (w : Waiting.keeper_turn_waiting) -> w.sources)
        ; Schema.field "since"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (w : Waiting.keeper_turn_waiting) -> w.since)
        ; Schema.field "dueAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (w : Waiting.keeper_turn_waiting) -> w.due_at)
        ; Schema.field "waitingHeads"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null waiting_head_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (w : Waiting.keeper_turn_waiting) -> w.waiting_heads)
        ]
  in
  let waiting_error_typ =
    Schema.obj "KeeperTurnWaitingError"
      ~fields:
        [ Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) ->
              Waiting.source_to_string r.source)
        ; Schema.field "waitingOn"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) -> r.waiting_on)
        ; Schema.field "what"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) -> r.what)
        ; Schema.field "wakeProducer"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) ->
              Waiting.wake_producer_to_string r.wake_producer)
        ; Schema.field "nextAction"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Waiting.waiting_row) ->
              Waiting.next_action_to_string r.next_action)
        ]
  in
  let waiting_fields waiting_of =
    [ Schema.field "waiting"
        ~doc:
          "null when the waiting read failed, which waitingErrors then \
           explains, and when the census does not name this Keeper."
        ~typ:waiting_typ
        ~args:Arg.[]
        ~resolve:(fun _ entry ->
          match waiting_of entry with
          | Ok waiting -> waiting
          | Error _ -> None)
    ; Schema.field "waitingErrors"
        ~doc:
          "Why the waiting read failed. The read is one for the whole fleet, \
           so every Keeper of an answer carries the same errors."
        ~typ:(Schema.non_null (Schema.list (Schema.non_null waiting_error_typ)))
        ~args:Arg.[]
        ~resolve:(fun _ entry ->
          match waiting_of entry with
          | Ok _ -> []
          | Error errors -> errors)
    ]
  in
  let turn_ready_typ =
    Schema.obj "KeeperTurnReady"
      ~fields:
        ([ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : turn_ready_entry) -> e.tre_keeper_name)
        ; Schema.field "chatControlToken"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : turn_ready_entry) -> e.tre_chat_control_token)
        ; Schema.field "turn"
            ~typ:active_turn_typ
            ~args:Arg.[]
            ~resolve:(fun _ (e : turn_ready_entry) -> e.tre_turn)
        ]
        @ waiting_fields (fun (e : turn_ready_entry) -> e.tre_waiting))
  in
  let turn_unavailable_typ =
    Schema.obj "KeeperTurnUnavailable"
      ~fields:
        ([ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : turn_unavailable_entry) -> e.tue_keeper_name)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : turn_unavailable_entry) -> e.tue_detail)
        ]
        @ waiting_fields (fun (e : turn_unavailable_entry) -> e.tue_waiting))
  in
  let turn_refused_typ =
    Schema.obj "KeeperTurnRefused"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : turn_refused_entry) -> e.trf_keeper_name)
        ]
  in
  let turn_entry_union = Schema.union "KeeperTurnEntry" in
  let turn_as_ready = Schema.add_type turn_entry_union turn_ready_typ in
  let turn_as_unavailable =
    Schema.add_type turn_entry_union turn_unavailable_typ
  in
  let turn_as_refused = Schema.add_type turn_entry_union turn_refused_typ in
  let inject_readable_turn = function
    | Turn_ready e -> turn_as_ready e
    | Turn_unavailable e -> turn_as_unavailable e
  in
  let inject_turn_entry = function
    | Turn_readable turn -> inject_readable_turn turn
    | Turn_refused e -> turn_as_refused e
  in
  let turns_snapshot_typ =
    Schema.obj "KeeperTurnsSnapshot"
      ~fields:
        [ Schema.field "observerInstanceId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : turns_snapshot) -> s.ts_observer_instance_id)
        ; Schema.field "keepers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null turn_entry_union)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : turns_snapshot) ->
              List.map inject_readable_turn s.ts_keepers)
        ; Schema.field "waitingErrors"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null waiting_error_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : turns_snapshot) -> s.ts_waiting_errors)
        ]
  in
  (turn_entry_union, inject_turn_entry, turns_snapshot_typ)

let make_roster_page_typ ~node_typ () =
  let turn_entry_union, inject_turn_entry, turns_snapshot_typ = make_turn_types () in
  make_roster_types ~node_typ ~turn_entry_union ~inject_turn_entry ~turns_snapshot_typ ()

(* Both fields execute on a pool domain ([Graphql_execution.create]'s
   [pool_fields]). Their roots read files and the owners' published state, as
   they already did there, and every field below them takes its value from what
   the root read. A field added below a Keeper or a turn that reaches state of
   the main domain breaks that. *)
let make_fields ~roster_page_typ ~authorize =
  [ Schema.io_field "keepers"
      ~typ:(Schema.non_null roster_page_typ.page_typ)
      ~args:
        Arg.
          [ Arg.arg "limit" ~typ:Arg.int
          ; Arg.arg "offset" ~typ:Arg.int
          ; Arg.arg "name" ~typ:Arg.string
          ; Arg.arg "fresh" ~typ:Arg.bool
          ]
      ~resolve:(fun info () limit offset name fresh ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"keepers" in
        read_keepers_page ~auth ~turns:(turn_reader ~auth) ~fresh ~limit ~name ~offset)
  ; Schema.io_field "keeperTurns"
      ~typ:(Schema.non_null roster_page_typ.turns_snapshot_typ)
      ~args:Arg.[ Arg.arg "preparationDetailsFor" ~typ:Arg.string ]
      ~resolve:(fun info () preparation_details_for ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"keeperTurns" in
        read_keeper_turns ~auth ~preparation_details_for
        |> Result.map_error Gql_field_error.failed)
  ]
