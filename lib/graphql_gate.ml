(* TEL-OK: read-only GraphQL projections over [Keeper_ask_store], [Schedule_store],
   [Schedule_runner_status], [Keeper_event_queue_persistence], and
   [Keeper_reaction_ledger]. No durable mutations or dispatches occur here. *)

module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module String_map = Map.Make (String)
module String_set = Set.Make (String)
module Observation = Keeper_event_queue_transition_laws.Observation

module Occurrence_map = Map.Make (struct
  type t = string * string

  let compare (ka, sa) (kb, sb) =
    let cmp = String.compare ka kb in
    if cmp <> 0 then cmp else String.compare sa sb
end)

open Result.Syntax

type authorized =
  { config : Workspace.config
  ; reads_keeper : (string -> bool) option
  ; answers_keeper : string -> bool
  }

(* ------------------------------------------------------------------------- *)
(* Keeper Asks projection types and helpers                                   *)
(* ------------------------------------------------------------------------- *)

type ask_scope =
  | Ask_scope_keeper
  | Ask_scope_fleet

(* Where the turn an answer wakes may speak. An operator who answers on the
   dashboard cannot see that conversation, and one that is not a direct message
   has other readers. The route marks only direct messages: a channel, a group
   DM and the app's Home tab all come without the mark, so they share one name.
   A Discord route carries no such mark, so every Discord conversation is named
   as one with other readers. [masc_ask] records only the asking Keeper, a Slack
   conversation or a Discord conversation; any other route a row holds is named
   as such rather than shown as one of those. *)
type ask_returns_to =
  | Returns_to_keeper
  | Returns_to_slack_direct_message
  | Returns_to_slack_conversation
  | Returns_to_discord_conversation
  | Returns_elsewhere

let ask_returns_to (ask : Keeper_ask.ask) =
  match ask.continuation with
  | Keeper_continuation_channel.Keeper _ -> Returns_to_keeper
  | Keeper_continuation_channel.Slack { direct_messages_team_id = Some _; _ } ->
      Returns_to_slack_direct_message
  | Keeper_continuation_channel.Slack { direct_messages_team_id = None; _ } ->
      Returns_to_slack_conversation
  | Keeper_continuation_channel.Discord _ -> Returns_to_discord_conversation
  | Keeper_continuation_channel.Dashboard _
  | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Unrouted _ ->
      Returns_elsewhere

type ask_row_view =
  { ask_base_path : string
  ; ask_keeper : string
  ; ask_id : string
  ; ask : Keeper_ask.ask
  ; resolution : Keeper_ask.resolution
  ; can_answer : bool
  }

type answered_ask =
  { row : ask_row_view
  ; answers : Keeper_ask.answer list
  ; answered_at : float
  }

(* [Keeper_ask_followup.turn] without what each point carries, so GraphQL can
   list its values. *)
type ask_turn_state =
  | Ask_turn_not_started
  | Ask_turn_taken_without_turn
  | Ask_turn_started
  | Ask_turn_finished
  | Ask_turn_cancelled

type asks_list_view =
  { scope : ask_scope
  ; keeper : string option
  ; keeper_count : int option
  ; open_count : int
  ; returned : int
  ; asks : ask_row_view list
  }

type 'ctx bundle =
  { query_fields : ('ctx, unit) Schema.field list
  ; pool_fields : ('ctx, unit) Schema.field list
  ; keeper_ask_typ : ('ctx, ask_row_view option) Schema.typ
  }

type asks_not_found_view =
  { nf_keeper_name : string
  ; nf_detail : string
  }

type ask_single_io =
  | Single_unavailable of Keeper_ask_store.read_error
  | Single_not_found
  | Single_rows of Keeper_ask_store.row list

type ask_fleet_io =
  | Fleet_unavailable of Keeper_ask_store.read_error
  | Fleet_owners of (string * Keeper_ask_store.row list) list

let ask_is_open = function
  | Keeper_ask.Open -> true
  | Keeper_ask.Answered_by _ | Keeper_ask.Withdrawn_because _ -> false

let read_judge_missing = "Keeper read judge is not configured"
let keeper_not_readable = "caller is not authorized for this Keeper"

let sanitize_ask_read_error (err : Keeper_ask_store.read_error) =
  Log.Keeper.warn "graphql keeperAsks: %s"
    (Keeper_ask_store.read_error_to_string err);
  match err with
  | Keeper_ask_store.Log_read_failed _ ->
      "keeper ask log could not be read"
  | Keeper_ask_store.Log_decode_failed { line; _ } ->
      Printf.sprintf "keeper ask log contains an unreadable row at line %d" line

let after_answer ~keeper_name ~source = function
  | Ok observed -> Some observed
  | Error reason ->
      Log.Keeper.warn ~keeper_name "graphql KeeperAskAnswered: %s unreadable: %s"
        source reason;
      None

(* [keeperAsks] of one Keeper and the [KeeperAsk] Node read that Keeper's log
   here. *)
let read_keeper_ask_rows ~base_path keeper_name =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      match Keeper_ask_store.rows_result ~base_path ~keeper_name with
      | Error err -> Single_unavailable err
      | Ok Keeper_ask_store.Missing_log ->
          if Keeper_registry.is_registered ~base_path keeper_name then
            Single_rows []
          else Single_not_found
      | Ok (Keeper_ask_store.Stored_rows rows) -> Single_rows rows)

let ask_row_view ~base_path ~keeper_name ~can_answer ask_id (ask, resolution) =
  { ask_base_path = base_path
  ; ask_keeper = keeper_name
  ; ask_id
  ; ask
  ; resolution
  ; can_answer
  }

let project_ask_rows ~base_path ~include_resolved ~keeper_name ~can_answer
    (rows : Keeper_ask_store.row list) =
  let open_count =
    List.fold_left
      (fun count (_, (_, resolution)) ->
        if ask_is_open resolution then count + 1 else count)
      0 rows
  in
  let projected =
    rows
    |> List.filter (fun (_, (_, resolution)) ->
           include_resolved || ask_is_open resolution)
    |> List.map (fun (ask_id, row) -> ask_row_view ~base_path ~keeper_name ~can_answer ask_id row)
  in
  open_count, projected

let load_keeper_ask (auth : authorized)
    ({ keeper_name; ask_id } : Graphql_node_ref.keeper_ask) =
  match auth.reads_keeper with
  | None -> Graphql_node_ref.Failed (Gql_field_error.Failed read_judge_missing)
  | Some reads_keeper -> (
      if not (reads_keeper keeper_name) then
        Graphql_node_ref.Forbidden keeper_not_readable
      else
        let base_path = auth.config.Workspace.base_path in
        match read_keeper_ask_rows ~base_path keeper_name with
        | Single_unavailable err ->
            Graphql_node_ref.Failed
              (Gql_field_error.Failed (sanitize_ask_read_error err))
        | Single_not_found -> Graphql_node_ref.Hidden
        | Single_rows rows -> (
            match List.assoc_opt ask_id rows with
            | None -> Graphql_node_ref.Hidden
            | Some row ->
                Graphql_node_ref.Found
                  (ask_row_view ~base_path ~keeper_name
                     ~can_answer:(auth.answers_keeper keeper_name) ask_id row)))

(* ------------------------------------------------------------------------- *)
(* Scheduled Automation projection types and helpers                          *)
(* ------------------------------------------------------------------------- *)

let schedule_projection_request_limit = 20
let schedule_projection_selected_request_limit = 200
let schedule_page_cursor_version = 2

let take n xs =
  let rec loop acc remaining items =
    if remaining <= 0 then List.rev acc
    else
      match items with
      | [] -> List.rev acc
      | x :: rest -> loop (x :: acc) (remaining - 1) rest
  in
  loop [] n xs

let unix_iso ts = Masc_domain.iso8601_of_unix_seconds ts
let unix_iso_opt = Option.map unix_iso

let sanitize_schedule_store_read_error (err : Schedule_store.read_error) =
  Log.Misc.warn "graphql scheduledAutomation: %s"
    (Schedule_store.read_error_to_string err);
  match err with
  | Schedule_store.Corrupt_read_ledger { recovery_err = None; _ } ->
      "schedule store ledger could not be read"
  | Schedule_store.Corrupt_read_ledger { recovery_err = Some _; _ } ->
      "schedule store ledger and recovery mirror could not be read"

let schedule_request_active (request : Schedule_domain.schedule_request) =
  not (Schedule_domain.is_terminal request.status)

let schedule_status_count schedules status =
  List.fold_left
    (fun count (request : Schedule_domain.schedule_request) ->
      if request.status = status then count + 1 else count)
    0 schedules

let schedule_due_candidate (request : Schedule_domain.schedule_request) =
  match request.status with
  | Schedule_domain.Scheduled | Schedule_domain.Due -> true
  | Schedule_domain.Running
  | Schedule_domain.Succeeded
  | Schedule_domain.Failed
  | Schedule_domain.Cancelled
  | Schedule_domain.Expired -> false

let schedule_next_due_at schedules =
  schedules
  |> List.filter schedule_due_candidate
  |> List.fold_left
       (fun acc (request : Schedule_domain.schedule_request) ->
         match acc with
         | None -> Some request.due_at
         | Some ts -> Some (Float.min ts request.due_at))
       None

type schedule_fsm_state =
  | Fsm_running
  | Fsm_due
  | Fsm_scheduled
  | Fsm_idle

let schedule_fsm_state schedules =
  let count status = schedule_status_count schedules status in
  if count Schedule_domain.Running > 0 then Fsm_running
  else if count Schedule_domain.Due > 0 then Fsm_due
  else if count Schedule_domain.Scheduled > 0 then Fsm_scheduled
  else Fsm_idle

type schedule_page_key =
  { page_active : bool
  ; page_due_at : float
  ; page_schedule_id : string
  }

let schedule_page_key (request : Schedule_domain.schedule_request) =
  { page_active = schedule_request_active request
  ; page_due_at = request.due_at
  ; page_schedule_id = request.schedule_id
  }

let compare_schedule_order ~left_active ~left_due_at ~left_id
    ~right_active ~right_due_at ~right_id =
  match Bool.compare right_active left_active with
  | 0 -> (
      match Float.compare left_due_at right_due_at with
      | 0 -> String.compare left_id right_id
      | order -> order)
  | order -> order

let compare_schedule_requests (left : Schedule_domain.schedule_request)
    (right : Schedule_domain.schedule_request) =
  compare_schedule_order
    ~left_active:(schedule_request_active left) ~left_due_at:left.due_at
    ~left_id:left.schedule_id ~right_active:(schedule_request_active right)
    ~right_due_at:right.due_at ~right_id:right.schedule_id

let compare_schedule_request_to_key (request : Schedule_domain.schedule_request)
    key =
  compare_schedule_order
    ~left_active:(schedule_request_active request) ~left_due_at:request.due_at
    ~left_id:request.schedule_id ~right_active:key.page_active
    ~right_due_at:key.page_due_at ~right_id:key.page_schedule_id

(* Cursor v2 codec: identical wire representation to
   [Server_dashboard_schedule_projection.schedule_page_cursor] so cursors are
   interchangeable across REST and GraphQL. *)
let schedule_page_cursor ~payload_target ~active_only key =
  `Assoc
    [ "version", `Int schedule_page_cursor_version
    ; ( "target"
      , match payload_target with
        | None -> `Null
        | Some target -> `String target )
    ; "active_only", `Bool active_only
    ; "active", `Bool key.page_active
    ; "due_at", `Float key.page_due_at
    ; "schedule_id", `String key.page_schedule_id
    ]
  |> Yojson.Safe.to_string
  |> Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet

let schedule_page_key_of_cursor ~payload_target ~active_only raw =
  let invalid =
    Error "invalid schedule page cursor; start again from the first page"
  in
  match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet raw with
  | Error (`Msg _) -> invalid
  | Ok decoded -> (
      match Yojson.Safe.from_string decoded with
      | `Assoc fields ->
          let target =
            match List.assoc_opt "target" fields with
            | Some `Null -> Some None
            | Some (`String target) -> Some (Some target)
            | None
            | Some
                ( `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ )
              -> None
          in
          let due_at =
            match List.assoc_opt "due_at" fields with
            | Some (`Float due) -> Some due
            | Some (`Int due) -> Some (float_of_int due)
            | None
            | Some
                ( `Null | `Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _ )
              -> None
          in
          let active_only_field =
            match List.assoc_opt "active_only" fields with
            | Some (`Bool value) -> Some value
            | None
            | Some
                ( `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _
                | `List _ ) -> None
          in
          (match
             ( List.assoc_opt "version" fields
             , target
             , active_only_field
             , List.assoc_opt "active" fields
             , due_at
             , List.assoc_opt "schedule_id" fields )
           with
          | ( Some (`Int version)
            , Some target
            , Some cursor_active_only
            , Some (`Bool active)
            , Some due
            , Some (`String schedule_id) )
            when Int.equal version schedule_page_cursor_version
                 && Option.equal String.equal target payload_target
                 && Bool.equal cursor_active_only active_only
                 && schedule_id <> "" -> (
              match classify_float due with
              | FP_normal | FP_subnormal | FP_zero ->
                  Ok
                    { page_active = active
                    ; page_due_at = due
                    ; page_schedule_id = schedule_id
                    }
              | FP_infinite | FP_nan -> invalid)
          | ( (Some _ | None)
            , (Some _ | None)
            , (Some _ | None)
            , (Some _ | None)
            , (Some _ | None)
            , (Some _ | None) ) -> invalid)
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
          invalid
      | exception Yojson.Json_error _ -> invalid)

(* ------------------------------------------------------------------------- *)
(* Durable queue & reaction evidence batch snapshot                           *)
(* ------------------------------------------------------------------------- *)

type resolved_occurrence_disposition =
  | Pending_at of
      { owner : string
      ; source : Keeper_event_queue.stimulus
      }
  | Transfer_projecting_at of
      string * string * Keeper_event_queue_state.schedule_occurrence_source
  | Terminal_completed_at of
      string
      * Keeper_event_queue_state.schedule_occurrence_source
      * Keeper_event_queue_state.occurrence_terminal_evidence
  | Terminal_cancelled_at of
      string
      * Keeper_event_queue_state.schedule_occurrence_source
      * string
      * Keeper_event_queue_state.occurrence_terminal_evidence
  | Absent_at of string

type 'a observations =
  { mutable last : int
  ; mutable by_owner : (int * 'a) String_map.t
  }

let durable_occurrence_index state =
  let add acc (row : Keeper_event_queue_state.schedule_occurrence) =
    String_map.update row.occurrence_id
      (fun rows -> Some (row :: Option.value ~default:[] rows))
      acc
  in
  ( state
  , List.fold_left add String_map.empty
      (Keeper_event_queue_state.schedule_occurrences state) )

let owner_index_result cache ~fresh ~after ~read_state ~base_path keeper_name =
  match String_map.find_opt keeper_name cache.by_owner with
  | Some ((stamp, _) as cached)
    when Observation.reusable ( < ) fresh after stamp -> cached
  | None | Some _ ->
      let result =
        let* state =
          read_state ~base_path keeper_name
          |> Result.map_error (fun detail ->
                 Observation.Unavailable
                   (Printf.sprintf
                      "scheduled keeper wake durable state read failed keeper=%s: %s"
                      keeper_name detail))
        in
        Ok (durable_occurrence_index state)
      in
      cache.last <- cache.last + 1;
      let observed = cache.last, result in
      cache.by_owner <- String_map.add keeper_name observed cache.by_owner;
      observed

let rec observe_occurrence ~check cache ~fresh ~after ~read_state ~base_path
    ~occurrence_id ~visited keeper_name =
  check ();
  if List.exists (String.equal keeper_name) visited then
    Error
      (Observation.Inconsistent
         ("durable queue transfer cycle at keeper " ^ keeper_name))
  else
    let stamp, observation =
      owner_index_result cache ~fresh ~after ~read_state ~base_path keeper_name
    in
    let* state, index = observation in
    let* receipt =
      Keeper_reaction_ledger.schedule_occurrence_receipt_result
        ~base_path ~keeper_name ~occurrence_id
      |> Result.map_error (fun detail -> Observation.Unavailable detail)
    in
    let disposition_of_occurrence
        (occurrence : Keeper_event_queue_state.schedule_occurrence) =
      let source = occurrence.occurrence_source in
      match occurrence.occurrence_state with
      | Keeper_event_queue_state.Occurrence_pending -> (
          match source with
          | Keeper_event_queue_state.Full_source source ->
              Ok (Pending_at { owner = keeper_name; source })
          | Keeper_event_queue_state.Compact_source _ ->
              Error
                (Observation.Unavailable
                   ("pending schedule occurrence lacks a full queue source: "
                   ^ occurrence_id)))
      | Keeper_event_queue_state.Occurrence_completed evidence ->
          Ok (Terminal_completed_at (keeper_name, source, evidence))
      | Keeper_event_queue_state.Occurrence_cancelled (reason, evidence) ->
          Ok (Terminal_cancelled_at (keeper_name, source, reason, evidence))
      | Keeper_event_queue_state.Occurrence_transfer_projecting_to target ->
          Ok (Transfer_projecting_at (keeper_name, target, source))
      | Keeper_event_queue_state.Occurrence_transferred_to target ->
          let after =
            match receipt with
            | Some witness
              when Int64.equal
                     witness.Keeper_event_queue_state.source_incarnation
                     occurrence.occurrence_incarnation -> cache.last
            | None | Some _ -> stamp
          in
          observe_occurrence ~check cache ~fresh ~after ~read_state ~base_path
            ~occurrence_id ~visited:(keeper_name :: visited) target
    in
    let rows = Option.value ~default:[] (String_map.find_opt occurrence_id index) in
    let* occurrence =
      Keeper_schedule_generation.resolve ~base_path ~keeper_name ~state rows receipt
      |> Result.map_error (fun detail -> Observation.Inconsistent detail)
    in
    match occurrence with
    | None -> Ok (Absent_at keeper_name)
    | Some row -> disposition_of_occurrence row

let resolve_durable_occurrence ~check cache ~read_state ~base_path
    ~occurrence_id keeper_name =
  Observation.resolve (fun fresh ->
      observe_occurrence ~check cache ~fresh ~after:0 ~read_state ~base_path
        ~occurrence_id ~visited:[] keeper_name)
  |> Result.map_error (function
       | Observation.Inconsistent detail | Observation.Unavailable detail ->
           detail)

type keeper_reaction_evidence_batch =
  ( Keeper_reaction_ledger.event_queue_reaction_evidence_outcome String_map.t
  , Keeper_reaction_ledger.event_queue_reaction_evidence_error )
  result

type evidence_snapshot =
  { queue_by_keeper :
      ( Keeper_event_queue_state.t
      , Keeper_event_queue_persistence.snapshot_read_error list )
      result
      String_map.t
  ; disposition_by_occurrence :
      (resolved_occurrence_disposition, string) result Occurrence_map.t
  ; reaction_by_keeper : keeper_reaction_evidence_batch String_map.t
  }

type reaction_lookup =
  | Reaction_observed of
      Keeper_reaction_ledger.event_queue_reaction_evidence_outcome
  | Reaction_failed of
      Keeper_reaction_ledger.event_queue_reaction_evidence_error
  | Reaction_not_captured

let receipt_identity (wake : Schedule_domain.wake_record) =
  match wake.detail with
  | None -> None
  | Some detail -> (
      match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
      | Error _
      | Ok
          ( Schedule_dispatch_receipt.Lane_act_handed_over _
          | Schedule_dispatch_receipt.Keeper_receipt_delivered _
          | Schedule_dispatch_receipt.Patchbay_tick_emitted _ ) -> None
      | Ok
          (Schedule_dispatch_receipt.Keeper_wake_enqueued
             { keeper_name; stimulus_id; _ }) -> Some (keeper_name, stimulus_id))

let reaction_owner disposition_by_occurrence ~keeper_name ~stimulus_id =
  match
    Occurrence_map.find_opt (keeper_name, stimulus_id) disposition_by_occurrence
  with
  | Some
      (Ok
         ( Pending_at { owner; _ }
         | Transfer_projecting_at (owner, _, _)
         | Terminal_completed_at (owner, _, _)
         | Terminal_cancelled_at (owner, _, _, _) )) -> owner
  | None | Some (Error _ | Ok (Absent_at _)) -> keeper_name

let capture_evidence ~(config : Workspace.config) wakes =
  let base_path = config.Workspace.base_path in
  let requested_stimulus_ids =
    List.fold_left
      (fun acc wake ->
        match receipt_identity wake with
        | None -> acc
        | Some (keeper_name, stimulus_id) ->
            let existing =
              match String_map.find_opt keeper_name acc with
              | Some existing -> existing
              | None -> String_set.empty
            in
            let requested =
              match stimulus_id with
              | None -> existing
              | Some id -> String_set.add id existing
            in
            String_map.add keeper_name requested acc)
      String_map.empty wakes
  in
  let queue_by_keeper = ref String_map.empty in
  let read_state ~base_path keeper_name =
    let observed =
      Keeper_event_queue_persistence.observe_state_result ~base_path
        ~keeper_name
    in
    queue_by_keeper := String_map.add keeper_name observed !queue_by_keeper;
    Result.map_error
      (fun errors ->
        String.concat "; "
          (List.map
             (fun (error : Keeper_event_queue_persistence.snapshot_read_error) ->
               error.message)
             errors))
      observed
  in
  let occurrences =
    String_map.fold
      (fun keeper_name ids acc ->
        List.fold_left
          (fun acc id -> (keeper_name, id) :: acc)
          acc (String_set.elements ids))
      requested_stimulus_ids []
  in
  let resolved =
    match occurrences with
    | [] -> []
    | _ :: _ ->
        Eio_guard.run_in_systhread_with_cancel_check
          ~label:"graphql_gate.capture_evidence" (fun ~check ->
            let cache = { last = 0; by_owner = String_map.empty } in
            List.map
              (fun (keeper_name, stimulus_id) ->
                ( keeper_name
                , stimulus_id
                , resolve_durable_occurrence ~check cache ~read_state ~base_path
                    ~occurrence_id:stimulus_id keeper_name ))
              occurrences)
  in
  let disposition_by_occurrence =
    List.fold_left
      (fun acc (keeper_name, stimulus_id, result) ->
        Occurrence_map.add (keeper_name, stimulus_id) result acc)
      Occurrence_map.empty resolved
  in
  String_map.iter
    (fun keeper_name _ ->
      if not (String_map.mem keeper_name !queue_by_keeper) then
        ignore (read_state ~base_path keeper_name : (_, _) result))
    requested_stimulus_ids;
  let reaction_stimulus_ids =
    Occurrence_map.fold
      (fun (keeper_name, stimulus_id) _ acc ->
        let owner =
          reaction_owner disposition_by_occurrence ~keeper_name ~stimulus_id
        in
        String_map.update owner
          (fun ids ->
            Some
              (String_set.add stimulus_id
                 (Option.value ~default:String_set.empty ids)))
          acc)
      disposition_by_occurrence String_map.empty
  in
  let reaction_by_keeper =
    String_map.fold
      (fun keeper_name stimulus_ids acc ->
        let batch =
          Keeper_reaction_ledger.event_queue_reaction_evidence_batch_result
            ~base_path ~keeper_name
            ~stimulus_ids:(String_set.elements stimulus_ids)
          |> Result.map (fun pairs ->
                 List.fold_left
                   (fun map (id, outcome) ->
                     if String_map.mem id map then map
                     else String_map.add id outcome map)
                   String_map.empty pairs)
        in
        String_map.add keeper_name batch acc)
      reaction_stimulus_ids String_map.empty
  in
  { queue_by_keeper = !queue_by_keeper
  ; disposition_by_occurrence
  ; reaction_by_keeper
  }

let queue_of_snapshot snapshot ~keeper_name =
  match String_map.find_opt keeper_name snapshot.queue_by_keeper with
  | Some (Ok state) ->
      ( Keeper_event_queue_state.pending state
      , [] )
  | Some (Error read_errors) ->
      ( Keeper_event_queue.empty
      , read_errors )
  | None ->
      ( Keeper_event_queue.empty
      , [ { Keeper_event_queue_persistence.kind =
              Keeper_event_queue_persistence.Read_failed
          ; path = None
          ; message = "queue evidence was not captured in the request snapshot"
          }
        ] )

let disposition_of_snapshot snapshot ~keeper_name ~stimulus_id =
  match
    Occurrence_map.find_opt (keeper_name, stimulus_id)
      snapshot.disposition_by_occurrence
  with
  | Some result -> result
  | None -> Error "durable occurrence was not captured in the request snapshot"

let reaction_of_snapshot snapshot ~keeper_name ~stimulus_id =
  let owner =
    reaction_owner snapshot.disposition_by_occurrence ~keeper_name ~stimulus_id
  in
  let outcome =
    match String_map.find_opt owner snapshot.reaction_by_keeper with
    | None -> Reaction_not_captured
    | Some (Error error) -> Reaction_failed error
    | Some (Ok by_id) -> (
        match String_map.find_opt stimulus_id by_id with
        | Some evidence -> Reaction_observed evidence
        | None -> Reaction_not_captured)
  in
  owner, outcome

(* ------------------------------------------------------------------------- *)
(* Schedule view records                                                      *)
(* ------------------------------------------------------------------------- *)

type dispatch_receipt_kind =
  | Receipt_kind_keeper_wake_enqueued
  | Receipt_kind_lane_act_handed_over
  | Receipt_kind_keeper_receipt_delivered
  | Receipt_kind_patchbay_tick_emitted
  | Receipt_kind_unrecognized

type dispatch_receipt_view =
  { dr_kind : dispatch_receipt_kind
  ; dr_raw_kind : string option
  ; dr_keeper_name : string option
  ; dr_installation_id : string option
  ; dr_instance_id : string option
  ; dr_request_id : string option
  ; dr_occurrence_id : string option
  ; dr_stimulus_id : string option
  ; dr_occurrence_status : string option
  ; dr_activation_status : string option
  ; dr_activation_reason : string option
  ; dr_activation_detail : string option
  ; dr_reason : string option
  }

type queue_evidence_view =
  { qe_status : Schedule_contract_values.queue_projection_status
  ; qe_keeper_name : string option
  ; qe_resolved_owner : string option
  ; qe_transfer_target : string option
  ; qe_terminal_outcome : string option
  ; qe_terminal_reason : string option
  ; qe_transition_id : string option
  ; qe_pending_count : int option
  ; qe_matched_bucket : string option
  ; qe_matched_arrived_at : float option
  ; qe_matched_age_seconds : float option
  ; qe_reason : string option
  }

type reaction_evidence_view =
  { re_status : Schedule_contract_values.reaction_projection_status
  ; re_keeper_name : string option
  ; re_stimulus_id : string option
  ; re_stimulus_seen : bool option
  ; re_turn_started_seen : bool option
  ; re_turn_finished_disposition :
      Keeper_reaction_ledger.Turn_disposition.t option
  ; re_event_queue_ack_seen : bool option
  ; re_event_queue_cancelled_seen : bool option
  ; re_matched_record_count : int option
  ; re_quarantined_record_count : int option
  ; re_stimulus_recorded_at : float option
  ; re_turn_started_recorded_at : float option
  ; re_turn_finished_recorded_at : float option
  ; re_event_queue_ack_recorded_at : float option
  ; re_event_queue_cancelled_recorded_at : float option
  ; re_latest_recorded_at : float option
  ; re_reason : string option
  }

type wake_view =
  { wv_wake : Schedule_domain.wake_record
  ; wv_receipt : dispatch_receipt_view option
  ; wv_reaction : reaction_evidence_view option
  }

type keeper_watch_view =
  | Watch_github_run of Schedule_run_watch.target
  | Watch_github_checks of Schedule_checks_watch.target

type keeper_wake_def_view =
  { kw_keeper_name : string
  ; kw_message : string
  ; kw_title : string option
  ; kw_urgency : Schedule_supported_kinds.keeper_wake_urgency option
  ; kw_delivery : Schedule_supported_kinds.keeper_wake_delivery option
  ; kw_watch : keeper_watch_view option
  }

type lane_act_def_view =
  { la_installation_id : string
  ; la_action_json : string
  }

type opaque_payload_def_view =
  { op_kind : string option
  ; op_payload_json : string
  }

type payload_definition_view =
  | Def_keeper_wake of keeper_wake_def_view
  | Def_lane_act of lane_act_def_view
  | Def_opaque of opaque_payload_def_view

type request_view =
  { rv_request : Schedule_domain.schedule_request
  ; rv_next_due_at : float option
  ; rv_payload_kind : string option
  ; rv_payload_support : Schedule_payload_projection.support_status
  ; rv_payload_dispatch_tool : string option
  ; rv_payload_target : string option
  ; rv_payload_keeper_name : string option
  ; rv_payload_summary : string option
  ; rv_definition : payload_definition_view
  ; rv_last_wake : wake_view option
  ; rv_queue_evidence : queue_evidence_view option
  ; rv_runner_hold : Schedule_runner_status.held_occurrence option
  }

type status_counts_view =
  { sc_scheduled : int
  ; sc_due : int
  ; sc_running : int
  ; sc_succeeded : int
  ; sc_failed : int
  ; sc_cancelled : int
  ; sc_expired : int
  }

type wake_counts_view =
  { wc_retained : int
  ; wc_running : int
  ; wc_succeeded : int
  ; wc_failed : int
  ; wc_active_with_failed_newest_wake : int
  ; wc_retention_per_schedule : int
  }

type fsm_view =
  { fsm_state : schedule_fsm_state
  ; fsm_active_count : int
  ; fsm_terminal_count : int
  ; fsm_next_due_at : float option
  }

type page_view =
  { pv_generated_at : string
  ; pv_payload_target_selector : string option
  ; pv_active_only_selector : bool
  ; pv_runner_status : Schedule_contract_values.runner_status
  ; pv_request_count : int
  ; pv_request_limit : int
  ; pv_keeper_targets : string list option
  ; pv_truncated : bool
  ; pv_page_cursor : string option
  ; pv_next_cursor : string option
  ; pv_counts : status_counts_view
  ; pv_wake_counts : wake_counts_view
  ; pv_fsm : fsm_view
  ; pv_requests : request_view list
  }

type detail_view =
  { dv_generated_at : string
  ; dv_schedule_id : string
  ; dv_runner_status : Schedule_contract_values.runner_status
  ; dv_request : request_view
  ; dv_wakes : wake_view list
  ; dv_prior_wakes : wake_view list
  ; dv_wake_count : int
  ; dv_wake_retention_per_schedule : int
  }

type not_found_view =
  { snf_generated_at : string
  ; snf_schedule_id : string
  }

type detail_error_view =
  { de_generated_at : string
  ; de_detail : string
  }

type scheduled_automation_outcome =
  | Outcome_page of page_view
  | Outcome_detail of detail_view
  | Outcome_not_found of not_found_view
  | Outcome_invalid_cursor of string
  | Outcome_invalid_id of detail_error_view
  | Outcome_unavailable of detail_error_view

(* ------------------------------------------------------------------------- *)
(* Projection builders for wakes, evidence, payloads, requests, pages         *)
(* ------------------------------------------------------------------------- *)

let project_dispatch_receipt (wake : Schedule_domain.wake_record) =
  match wake.detail with
  | None -> None
  | Some detail -> (
      match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
      | Error reason ->
          Some
            { dr_kind = Receipt_kind_unrecognized
            ; dr_raw_kind = None
            ; dr_keeper_name = None
            ; dr_installation_id = None
            ; dr_instance_id = None
            ; dr_request_id = None
            ; dr_occurrence_id = None
            ; dr_stimulus_id = None
            ; dr_occurrence_status = None
            ; dr_activation_status = None
            ; dr_activation_reason = None
            ; dr_activation_detail = None
            ; dr_reason = Some reason
            }
      | Ok
          (Schedule_dispatch_receipt.Keeper_wake_enqueued
             { keeper_name
             ; stimulus_id
             ; occurrence_status
             ; activation_outcome
             ; _
             }) ->
          let activation_status, activation_reason, activation_detail =
            match activation_outcome with
            | Schedule_dispatch_receipt.Keeper_wake_activation_signaled ->
                Some "signaled", None, None
            | Schedule_dispatch_receipt.Keeper_wake_activation_not_required ->
                Some "not_required", None, None
            | Schedule_dispatch_receipt.Keeper_wake_activation_deferred deferred ->
                let reason, detail =
                  Schedule_dispatch_receipt
                  .keeper_wake_activation_deferred_reason_fields deferred
                in
                Some "deferred", Some reason, detail
          in
          Some
            { dr_kind = Receipt_kind_keeper_wake_enqueued
            ; dr_raw_kind =
                Some Schedule_dispatch_receipt.keeper_wake_enqueued_kind
            ; dr_keeper_name = Some keeper_name
            ; dr_installation_id = None
            ; dr_instance_id = None
            ; dr_request_id = None
            ; dr_occurrence_id = None
            ; dr_stimulus_id = stimulus_id
            ; dr_occurrence_status =
                Some
                  (Schedule_dispatch_receipt
                   .keeper_wake_occurrence_status_to_string occurrence_status)
            ; dr_activation_status = activation_status
            ; dr_activation_reason = activation_reason
            ; dr_activation_detail = activation_detail
            ; dr_reason = None
            }
      | Ok
          (Schedule_dispatch_receipt.Lane_act_handed_over
             { installation_id; instance_id; request_id; _ }) ->
          Some
            { dr_kind = Receipt_kind_lane_act_handed_over
            ; dr_raw_kind = Some "masc.lane_act.handed_over"
            ; dr_keeper_name = None
            ; dr_installation_id = Some installation_id
            ; dr_instance_id = Some instance_id
            ; dr_request_id = Some request_id
            ; dr_occurrence_id = None
            ; dr_stimulus_id = None
            ; dr_occurrence_status = None
            ; dr_activation_status = None
            ; dr_activation_reason = None
            ; dr_activation_detail = None
            ; dr_reason = None
            }
      | Ok (Schedule_dispatch_receipt.Keeper_receipt_delivered { keeper_name; _ })
        ->
          Some
            { dr_kind = Receipt_kind_keeper_receipt_delivered
            ; dr_raw_kind = Some "masc.keeper_receipt.delivered"
            ; dr_keeper_name = Some keeper_name
            ; dr_installation_id = None
            ; dr_instance_id = None
            ; dr_request_id = None
            ; dr_occurrence_id = None
            ; dr_stimulus_id = None
            ; dr_occurrence_status = None
            ; dr_activation_status = None
            ; dr_activation_reason = None
            ; dr_activation_detail = None
            ; dr_reason = None
            }
      | Ok (Schedule_dispatch_receipt.Patchbay_tick_emitted { occurrence_id; _ })
        ->
          Some
            { dr_kind = Receipt_kind_patchbay_tick_emitted
            ; dr_raw_kind = Some "masc.patchbay.tick_emitted"
            ; dr_keeper_name = None
            ; dr_installation_id = None
            ; dr_instance_id = None
            ; dr_request_id = None
            ; dr_occurrence_id = Some occurrence_id
            ; dr_stimulus_id = None
            ; dr_occurrence_status = None
            ; dr_activation_status = None
            ; dr_activation_reason = None
            ; dr_activation_detail = None
            ; dr_reason = None
            })

let schedule_queue_match ~schedule_instance_id ~schedule_id ~due_at
    ~payload_digest ~post_id ~stimulus_label (queue : Keeper_event_queue.t) =
  queue
  |> Keeper_event_queue.to_list
  |> List.find_opt (fun (stimulus : Keeper_event_queue.stimulus) ->
         String.equal stimulus.post_id post_id
         && String.equal
              (Keeper_event_queue.payload_kind_label stimulus.payload)
              stimulus_label
         &&
         match Keeper_event_queue.scheduled_wake stimulus with
         | Some wake ->
             (String.equal wake.occurrence_id post_id
             || (String.equal wake.occurrence_id ""
                && Option.is_none wake.result_delivery))
             && String.equal wake.schedule_instance_id schedule_instance_id
             && String.equal wake.schedule_id schedule_id
             && Float.equal wake.due_at due_at
             && String.equal wake.payload_digest payload_digest
         | None -> false)

let project_queue_evidence ~now ~evidence_snapshot
    ~(request : Schedule_domain.schedule_request)
    (wake : Schedule_domain.wake_record option) =
  let schedule_cancelled =
    match request.status with
    | Schedule_domain.Cancelled -> true
    | Schedule_domain.Scheduled
    | Schedule_domain.Due
    | Schedule_domain.Running
    | Schedule_domain.Succeeded
    | Schedule_domain.Failed
    | Schedule_domain.Expired -> false
  in
  let empty_evidence status =
    { qe_status = status
    ; qe_keeper_name = None
    ; qe_resolved_owner = None
    ; qe_transfer_target = None
    ; qe_terminal_outcome = None
    ; qe_terminal_reason = None
    ; qe_transition_id = None
    ; qe_pending_count = None
    ; qe_matched_bucket = None
    ; qe_matched_arrived_at = None
    ; qe_matched_age_seconds = None
    ; qe_reason = None
    }
  in
  match wake with
  | None -> None
  | Some wake -> (
      match wake.detail with
      | None -> None
      | Some detail -> (
          match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
          | Error reason ->
              Some
                { (empty_evidence
                     Schedule_contract_values.Queue_unrecognized_receipt)
                  with
                  qe_reason = Some reason
                }
          | Ok
              ( Schedule_dispatch_receipt.Lane_act_handed_over _
              | Schedule_dispatch_receipt.Keeper_receipt_delivered _
              | Schedule_dispatch_receipt.Patchbay_tick_emitted _ ) -> None
          | Ok
              (Schedule_dispatch_receipt.Keeper_wake_enqueued
                 { keeper_name; schedule_id; post_id; stimulus; stimulus_id; _ })
            ->
              let due_at = wake.due_at in
              let payload_digest = wake.payload_digest in
              let pending, read_errors =
                queue_of_snapshot evidence_snapshot ~keeper_name
              in
              let pending_count = Keeper_event_queue.length pending in
              let pending_match =
                schedule_queue_match
                  ~schedule_instance_id:wake.schedule_instance_id ~schedule_id
                  ~due_at ~payload_digest ~post_id ~stimulus_label:stimulus
                  pending
              in
              let base status =
                { (empty_evidence status) with
                  qe_keeper_name = Some keeper_name
                ; qe_pending_count = Some pending_count
                }
              in
              let with_match bucket (s : Keeper_event_queue.stimulus) view =
                { view with
                  qe_matched_bucket = Some bucket
                ; qe_matched_arrived_at = Some s.arrived_at
                ; qe_matched_age_seconds =
                    Some (Float.max 0.0 (now -. s.arrived_at))
                }
              in
              let source_matches source =
                let full_matches source =
                  schedule_queue_match
                    ~schedule_instance_id:wake.schedule_instance_id ~schedule_id
                    ~due_at ~payload_digest ~post_id ~stimulus_label:stimulus
                    (Keeper_event_queue.enqueue Keeper_event_queue.empty source)
                in
                let arrived_at =
                  match source with
                  | Keeper_event_queue_state.Full_source s -> s.arrived_at
                  | Keeper_event_queue_state.Compact_source compact ->
                      compact.arrived_at
                in
                if
                  not
                    (String.equal payload_digest
                       (Schedule_domain.payload_digest request.payload))
                then
                  Error
                    "current schedule payload cannot verify the durable occurrence"
                else
                  let* _, expected =
                    Keeper_schedule_input.for_occurrence ~request
                      ~occurrence_id:post_id ~due_at ~arrived_at
                  in
                  let* actual =
                    Keeper_schedule_input.verify_source ~expected source
                  in
                  match full_matches actual with
                  | Some matched -> Ok matched
                  | None ->
                      Error
                        "durable source does not match this schedule occurrence"
              in
              let invalid detail =
                Some
                  { (base Schedule_contract_values.Queue_evidence_invalid) with
                    qe_reason = Some detail
                  }
              in
              let terminal owner source evidence ~status outcome reason =
                match source_matches source with
                | Error detail -> invalid detail
                | Ok matched ->
                    let final_status, transition_id =
                      match evidence with
                      | Keeper_event_queue_state.Terminal_evidence_pending id ->
                          ( Schedule_contract_values
                            .Queue_terminal_projection_pending
                          , Some id )
                      | Keeper_event_queue_state.Terminal_evidence_recorded ->
                          status, None
                    in
                    Some
                      (with_match "terminal" matched
                         { (base final_status) with
                           qe_resolved_owner = Some owner
                         ; qe_terminal_outcome = Some outcome
                         ; qe_terminal_reason = reason
                         ; qe_transition_id = transition_id
                         })
              in
              (match stimulus_id with
              | None ->
                  Some
                    { (base Schedule_contract_values.Queue_unrecognized_receipt)
                      with
                      qe_reason =
                        Some "dispatch receipt has no exact stimulus identity"
                    }
              | Some sid -> (
                  match read_errors with
                  | _ :: _ ->
                      Log.Misc.warn
                        "graphql scheduledAutomation queue read error keeper=%s: %s"
                        keeper_name
                        (String.concat "; "
                           (List.map
                              (fun (e :
                                     Keeper_event_queue_persistence
                                     .snapshot_read_error) -> e.message)
                              read_errors));
                      Some
                        { (base Schedule_contract_values.Queue_read_error) with
                          qe_reason = Some "keeper event queue could not be read"
                        }
                  | [] -> (
                      match
                        disposition_of_snapshot evidence_snapshot ~keeper_name
                          ~stimulus_id:sid
                      with
                      | Error reason ->
                          Log.Misc.warn
                            "graphql scheduledAutomation queue disposition error keeper=%s: %s"
                            keeper_name reason;
                          Some
                            { (base Schedule_contract_values.Queue_read_error)
                              with
                              qe_reason =
                                Some
                                  "keeper event queue disposition could not be read"
                            }
                      | Ok (Terminal_completed_at (owner, source, evidence)) ->
                          terminal owner source evidence
                            ~status:
                              Schedule_contract_values
                              .Queue_matched_terminal_completed
                            "completed" None
                      | Ok
                          (Terminal_cancelled_at
                             (owner, source, reason, evidence)) ->
                          terminal owner source evidence
                            ~status:
                              Schedule_contract_values
                              .Queue_matched_terminal_cancelled
                            "cancelled" (Some reason)
                      | Ok (Transfer_projecting_at (owner, target, source)) -> (
                          match source_matches source with
                          | Error detail -> invalid detail
                          | Ok matched ->
                              Some
                                (with_match "transfer" matched
                                   { (base
                                        Schedule_contract_values
                                        .Queue_transfer_projection_pending)
                                     with
                                     qe_resolved_owner = Some owner
                                   ; qe_transfer_target = Some target
                                   }))
                      | Ok (Pending_at { owner; source }) -> (
                          match
                            source_matches
                              (Keeper_event_queue_state.Full_source source)
                          with
                          | Error detail -> invalid detail
                          | Ok matched ->
                              let status, bucket =
                                if schedule_cancelled then
                                  ( Schedule_contract_values
                                    .Queue_retained_terminal_wake
                                  , "retained" )
                                else
                                  ( Schedule_contract_values.Queue_matched_pending
                                  , "pending" )
                              in
                              Some
                                (with_match bucket matched
                                   { (base status) with
                                     qe_resolved_owner = Some owner
                                   }))
                      | Ok (Absent_at _) -> (
                          match pending_match with
                          | Some _ ->
                              invalid
                                "pending source conflicts with exact durable occurrence identity"
                          | None ->
                              let status =
                                if schedule_cancelled then
                                  Schedule_contract_values
                                  .Queue_withdrawn_at_cancel
                                else Schedule_contract_values.Queue_not_found
                              in
                              Some (base status)))))))

let project_reaction_evidence ~evidence_snapshot
    (wake : Schedule_domain.wake_record) =
  let empty_reaction status =
    { re_status = status
    ; re_keeper_name = None
    ; re_stimulus_id = None
    ; re_stimulus_seen = None
    ; re_turn_started_seen = None
    ; re_turn_finished_disposition = None
    ; re_event_queue_ack_seen = None
    ; re_event_queue_cancelled_seen = None
    ; re_matched_record_count = None
    ; re_quarantined_record_count = None
    ; re_stimulus_recorded_at = None
    ; re_turn_started_recorded_at = None
    ; re_turn_finished_recorded_at = None
    ; re_event_queue_ack_recorded_at = None
    ; re_event_queue_cancelled_recorded_at = None
    ; re_latest_recorded_at = None
    ; re_reason = None
    }
  in
  match wake.detail with
  | None -> None
  | Some detail -> (
      match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
      | Error reason ->
          Some
            { (empty_reaction
                 Schedule_contract_values.Reaction_unrecognized_receipt)
              with
              re_reason = Some reason
            }
      | Ok
          ( Schedule_dispatch_receipt.Lane_act_handed_over _
          | Schedule_dispatch_receipt.Keeper_receipt_delivered _
          | Schedule_dispatch_receipt.Patchbay_tick_emitted _ ) -> None
      | Ok
          (Schedule_dispatch_receipt.Keeper_wake_enqueued
             { keeper_name; stimulus_id; _ }) -> (
          match stimulus_id with
          | None ->
              Some
                { (empty_reaction
                     Schedule_contract_values.Reaction_missing_stimulus_id)
                  with
                  re_keeper_name = Some keeper_name
                ; re_reason =
                    Some "dispatch receipt predates stimulus_id projection"
                }
          | Some stimulus_id ->
              let owner, reaction =
                reaction_of_snapshot evidence_snapshot ~keeper_name ~stimulus_id
              in
              let with_evidence ?reason status
                  (evidence :
                     Keeper_reaction_ledger.event_queue_reaction_evidence) =
                Some
                  { re_status = status
                  ; re_keeper_name = Some owner
                  ; re_stimulus_id = Some stimulus_id
                  ; re_stimulus_seen = Some evidence.stimulus_seen
                  ; re_turn_started_seen = Some evidence.turn_started_seen
                  ; re_turn_finished_disposition = evidence.turn_finished
                  ; re_event_queue_ack_seen = Some evidence.event_queue_ack_seen
                  ; re_event_queue_cancelled_seen =
                      Some evidence.event_queue_cancelled_seen
                  ; re_matched_record_count = Some evidence.matched_record_count
                  ; re_quarantined_record_count =
                      Some evidence.quarantined_record_count
                  ; re_stimulus_recorded_at = evidence.stimulus_recorded_at
                  ; re_turn_started_recorded_at =
                      evidence.turn_started_recorded_at
                  ; re_turn_finished_recorded_at =
                      evidence.turn_finished_recorded_at
                  ; re_event_queue_ack_recorded_at =
                      evidence.event_queue_ack_recorded_at
                  ; re_event_queue_cancelled_recorded_at =
                      evidence.event_queue_cancelled_recorded_at
                  ; re_latest_recorded_at = evidence.latest_recorded_at
                  ; re_reason = reason
                  }
              in
              (match reaction with
              | Reaction_failed
                  Keeper_reaction_ledger.Evidence_invalid_stimulus_id ->
                  Some
                    { (empty_reaction
                         Schedule_contract_values.Reaction_invalid_stimulus_id)
                      with
                      re_keeper_name = Some owner
                    ; re_stimulus_id = Some stimulus_id
                    ; re_reason =
                        Some
                          (Keeper_reaction_ledger
                           .event_queue_reaction_evidence_error_to_string
                             Keeper_reaction_ledger.Evidence_invalid_stimulus_id)
                    }
              | Reaction_failed
                  (Keeper_reaction_ledger.Evidence_read_error _ as error) ->
                  Log.Misc.warn
                    "graphql scheduledAutomation reaction read error keeper=%s: %s"
                    owner
                    (Keeper_reaction_ledger
                     .event_queue_reaction_evidence_error_to_string error);
                  Some
                    { (empty_reaction
                         Schedule_contract_values.Reaction_read_error)
                      with
                      re_keeper_name = Some owner
                    ; re_stimulus_id = Some stimulus_id
                    ; re_reason = Some "keeper reaction ledger could not be read"
                    }
              | Reaction_not_captured ->
                  Some
                    { (empty_reaction
                         Schedule_contract_values.Reaction_read_error)
                      with
                      re_keeper_name = Some owner
                    ; re_stimulus_id = Some stimulus_id
                    ; re_reason =
                        Some
                          "reaction evidence was not captured in the request snapshot"
                    }
              | Reaction_observed
                  (Keeper_reaction_ledger.Evidence_complete evidence) ->
                  let status =
                    Schedule_occurrence_consumption.reaction_reading_to_status
                      (Schedule_occurrence_consumption
                       .reaction_reading_of_evidence evidence)
                  in
                  with_evidence status evidence
              | Reaction_observed
                  (Keeper_reaction_ledger.Evidence_quarantined
                     { evidence; first_reason }) ->
                  with_evidence
                    ~reason:
                      (Keeper_reaction_ledger.row_quarantine_reason_to_string
                         first_reason)
                    Schedule_contract_values.Reaction_quarantined evidence)))

let project_wake ~evidence_snapshot (wake : Schedule_domain.wake_record) =
  { wv_wake = wake
  ; wv_receipt = project_dispatch_receipt wake
  ; wv_reaction = project_reaction_evidence ~evidence_snapshot wake
  }

let project_payload_definition (request : Schedule_domain.schedule_request) =
  let payload_json = Schedule_domain.payload_to_yojson request.payload in
  let opaque () =
    Def_opaque
      { op_kind = Schedule_payload_projection.kind request
      ; op_payload_json = Yojson.Safe.to_string (Schedule_payload_projection.public_payload_json payload_json)
      }
  in
  match Schedule_payload_projection.dispatch_view_detailed request with
  | Error _ -> opaque ()
  | Ok (Schedule_payload_projection.Lane_act, view) -> (
      match Schedule_payload_projection.lane_act_body view with
      | Ok (installation_id, action) ->
          Def_lane_act
            { la_installation_id = installation_id
            ; la_action_json = Yojson.Safe.to_string action
            }
      | Error _ -> opaque ())
  | Ok (Schedule_payload_projection.Keeper_wake, view) -> (
      let parsed =
        let* keeper_name = Keeper_schedule_input.keeper_name view in
        let* message =
          Schedule_payload_projection.body_required_string view "message"
        in
        let* title =
          Schedule_payload_projection.body_optional_string view "title"
        in
        let* raw_urgency =
          Schedule_payload_projection.body_optional_string view "urgency"
        in
        let* urgency =
          match raw_urgency with
          | None -> Ok None
          | Some value ->
              Result.map Option.some
                (Schedule_supported_kinds.keeper_wake_urgency_of_string value)
        in
        let* raw_delivery =
          Schedule_payload_projection.body_optional_string view "delivery"
        in
        let* delivery =
          match raw_delivery with
          | None -> Ok None
          | Some value ->
              Result.map Option.some
                (Schedule_supported_kinds.keeper_wake_delivery_of_string value)
        in
        let* run_watch = Schedule_run_watch.watch_of_payload payload_json in
        let* checks_watch = Schedule_checks_watch.watch_of_payload payload_json in
        let* watch =
          match run_watch, checks_watch with
          | None, None -> Ok None
          | Some target, None -> Ok (Some (Watch_github_run target))
          | None, Some target -> Ok (Some (Watch_github_checks target))
          | Some _, Some _ -> Error "conflicting watches"
        in
        Ok
          { kw_keeper_name = keeper_name
          ; kw_message = message
          ; kw_title = title
          ; kw_urgency = urgency
          ; kw_delivery = delivery
          ; kw_watch = watch
          }
      in
      match parsed with
      | Ok def -> Def_keeper_wake def
      | Error _ -> opaque ())

let project_request ~now ~evidence_snapshot ~runner_status ~last_wake
    (request : Schedule_domain.schedule_request) =
  let next_due_at =
    match request.status with
    | Schedule_domain.Scheduled | Schedule_domain.Due -> Some request.due_at
    | Schedule_domain.Running
    | Schedule_domain.Succeeded
    | Schedule_domain.Failed
    | Schedule_domain.Cancelled
    | Schedule_domain.Expired -> None
  in
  let payload_target, payload_summary =
    Schedule_payload_projection.target_summary request
  in
  let payload_dispatch_tool =
    match
      Schedule_payload_projection.dispatch_tool_for_request_result request
    with
    | Ok tool_name -> Some tool_name
    | Error _ -> None
  in
  { rv_request = request
  ; rv_next_due_at = next_due_at
  ; rv_payload_kind = Schedule_payload_projection.kind request
  ; rv_payload_support = Schedule_payload_projection.support_status request
  ; rv_payload_dispatch_tool = payload_dispatch_tool
  ; rv_payload_target = payload_target
  ; rv_payload_keeper_name = Schedule_payload_projection.wake_keeper_name request
  ; rv_payload_summary = payload_summary
  ; rv_definition = project_payload_definition request
  ; rv_last_wake = Option.map (project_wake ~evidence_snapshot) last_wake
  ; rv_queue_evidence =
      project_queue_evidence ~now ~evidence_snapshot ~request last_wake
  ; rv_runner_hold =
      Schedule_runner_status.held_occurrence runner_status
        ~schedule_instance_id:request.schedule_instance_id
        ~schedule_id:request.schedule_id
  }

let runner_status_of ~now snapshot =
  let stale_after_sec =
    Env_config_runtime_services.ScheduleRunner.interval_sec_live () *. 4.0
  in
  Schedule_runner_status.status ~now ~stale_after_sec snapshot

let compute_status_counts schedules =
  { sc_scheduled = schedule_status_count schedules Schedule_domain.Scheduled
  ; sc_due = schedule_status_count schedules Schedule_domain.Due
  ; sc_running = schedule_status_count schedules Schedule_domain.Running
  ; sc_succeeded = schedule_status_count schedules Schedule_domain.Succeeded
  ; sc_failed = schedule_status_count schedules Schedule_domain.Failed
  ; sc_cancelled = schedule_status_count schedules Schedule_domain.Cancelled
  ; sc_expired = schedule_status_count schedules Schedule_domain.Expired
  }

let compute_wake_counts ~selected_instances schedules
    (state : Schedule_store.state) =
  let retained, running, succeeded, failed =
    List.fold_left
      (fun (retained, running, succeeded, failed)
           (wake : Schedule_domain.wake_record) ->
        if
          Occurrence_map.mem
            (wake.schedule_id, wake.schedule_instance_id)
            selected_instances
        then
          match wake.status with
          | Schedule_domain.Wake_running ->
              retained, running + 1, succeeded, failed
          | Schedule_domain.Wake_succeeded ->
              retained + 1, running, succeeded + 1, failed
          | Schedule_domain.Wake_failed ->
              retained + 1, running, succeeded, failed + 1
        else retained, running, succeeded, failed)
      (0, 0, 0, 0) state.wakes
  in
  let active_with_failed_newest_wake =
    List.fold_left
      (fun count (request : Schedule_domain.schedule_request) ->
        if not (schedule_request_active request) then count
        else
          match
            Schedule_store.last_wake_for_schedule_instance state
              ~schedule_instance_id:request.schedule_instance_id
              ~schedule_id:request.schedule_id
          with
          | Some { Schedule_domain.status = Schedule_domain.Wake_failed; _ } ->
              count + 1
          | Some
              { status =
                  Schedule_domain.Wake_running | Schedule_domain.Wake_succeeded
              ; _
              }
          | None -> count)
      0 schedules
  in
  { wc_retained = retained
  ; wc_running = running
  ; wc_succeeded = succeeded
  ; wc_failed = failed
  ; wc_active_with_failed_newest_wake = active_with_failed_newest_wake
  ; wc_retention_per_schedule =
      Schedule_store.terminal_wakes_retained_per_schedule
  }

let load_scheduled_automation_page ~config ~payload_target ~active_only ~cursor
    ~after =
  let now = Unix.gettimeofday () in
  let generated_at = unix_iso now in
  let runner_snapshot = Schedule_runner_status.snapshot () in
  let runner_status = runner_status_of ~now runner_snapshot in
  let narrowed = active_only || Option.is_some payload_target in
  let request_limit =
    if narrowed then schedule_projection_selected_request_limit
    else schedule_projection_request_limit
  in
  let selects (request : Schedule_domain.schedule_request) =
    ((not active_only) || schedule_request_active request)
    &&
    match payload_target with
    | None -> true
    | Some target -> (
        match Schedule_payload_projection.target_summary request with
        | Some request_target, _ -> String.equal request_target target
        | None, _ -> false)
  in
  match Schedule_store.read_state_result config with
  | Error err ->
      Outcome_unavailable
        { de_generated_at = generated_at
        ; de_detail = sanitize_schedule_store_read_error err
        }
  | Ok state ->
      let schedules = List.filter selects state.schedules in
      let selected_instances =
        List.fold_left
          (fun acc (request : Schedule_domain.schedule_request) ->
            Occurrence_map.add
              (request.schedule_id, request.schedule_instance_id)
              () acc)
          Occurrence_map.empty schedules
      in
      let keeper_targets =
        match payload_target with
        | Some _ -> None
        | None ->
            Some
              (schedules
              |> List.filter_map (fun (request : Schedule_domain.schedule_request) ->
                     let payload =
                       Schedule_domain.payload_to_yojson request.payload
                     in
                     match
                       Schedule_payload_projection.creation_keeper_wake_target
                         ~payload
                     with
                     | Ok name -> name
                     | Error _ -> None)
              |> List.sort_uniq String.compare)
      in
      let active_count =
        List.fold_left
          (fun count request ->
            if schedule_request_active request then count + 1 else count)
          0 schedules
      in
      let terminal_count = List.length schedules - active_count in
      let sorted = List.sort compare_schedule_requests schedules in
      let remaining =
        match after with
        | None -> sorted
        | Some key ->
            List.filter
              (fun request -> compare_schedule_request_to_key request key > 0)
              sorted
      in
      let request_rows = take request_limit remaining in
      let next_cursor =
        if List.length remaining <= request_limit then None
        else
          match List.rev request_rows with
          | [] -> None
          | last :: _ ->
              Some
                (schedule_page_cursor ~payload_target ~active_only
                   (schedule_page_key last))
      in
      let request_rows_with_wakes =
        List.map
          (fun (request : Schedule_domain.schedule_request) ->
            let last_wake =
              Schedule_store.last_wake_for_schedule_instance state
                ~schedule_instance_id:request.schedule_instance_id
                ~schedule_id:request.schedule_id
            in
            request, last_wake)
          request_rows
      in
      let evidence_snapshot =
        capture_evidence ~config (List.filter_map snd request_rows_with_wakes)
      in
      let requests =
        List.map
          (fun (request, last_wake) ->
            project_request ~now ~evidence_snapshot
              ~runner_status:runner_snapshot ~last_wake request)
          request_rows_with_wakes
      in
      Outcome_page
        { pv_generated_at = generated_at
        ; pv_payload_target_selector = payload_target
        ; pv_active_only_selector = active_only
        ; pv_runner_status = runner_status
        ; pv_request_count = List.length schedules
        ; pv_request_limit = request_limit
        ; pv_keeper_targets = keeper_targets
        ; pv_truncated = List.length schedules > List.length request_rows
        ; pv_page_cursor = cursor
        ; pv_next_cursor = next_cursor
        ; pv_counts = compute_status_counts schedules
        ; pv_wake_counts =
            compute_wake_counts ~selected_instances schedules state
        ; pv_fsm =
            { fsm_state = schedule_fsm_state schedules
            ; fsm_active_count = active_count
            ; fsm_terminal_count = terminal_count
            ; fsm_next_due_at = schedule_next_due_at schedules
            }
        ; pv_requests = requests
        }

let load_scheduled_automation_detail ~config ~schedule_id =
  let now = Unix.gettimeofday () in
  let generated_at = unix_iso now in
  if String.trim schedule_id = "" then
    Outcome_invalid_id
      { de_generated_at = generated_at
      ; de_detail = "schedule_id must be non-empty"
      }
  else
    match Schedule_store.read_state_result config with
    | Error err ->
        Outcome_unavailable
          { de_generated_at = generated_at
          ; de_detail = sanitize_schedule_store_read_error err
          }
    | Ok state -> (
        match Schedule_store.find_schedule state ~schedule_id with
        | None ->
            Outcome_not_found
              { snf_generated_at = generated_at; snf_schedule_id = schedule_id }
        | Some request ->
            let runner_snapshot = Schedule_runner_status.snapshot () in
            let runner_status = runner_status_of ~now runner_snapshot in
            let wakes =
              Schedule_store.wakes_for_schedule_instance state
                ~schedule_instance_id:request.schedule_instance_id
                ~schedule_id:request.schedule_id
            in
            let last_wake = List.nth_opt wakes 0 in
            let prior_wakes =
              List.concat_map
                (fun schedule_instance_id ->
                  Schedule_store.wakes_for_schedule_instance state
                    ~schedule_instance_id ~schedule_id)
                request.prior_instance_ids
              |> List.stable_sort
                   (fun (a : Schedule_domain.wake_record)
                        (b : Schedule_domain.wake_record) ->
                     Float.compare b.started_at a.started_at)
            in
            let evidence_snapshot =
              capture_evidence ~config (wakes @ prior_wakes)
            in
            let request_view =
              project_request ~now ~evidence_snapshot
                ~runner_status:runner_snapshot ~last_wake request
            in
            let projected_wakes =
              List.map (project_wake ~evidence_snapshot) wakes
            in
            let projected_prior_wakes =
              List.map (project_wake ~evidence_snapshot) prior_wakes
            in
            Outcome_detail
              { dv_generated_at = generated_at
              ; dv_schedule_id = schedule_id
              ; dv_runner_status = runner_status
              ; dv_request = request_view
              ; dv_wakes = projected_wakes
              ; dv_prior_wakes = projected_prior_wakes
              ; dv_wake_count = List.length projected_wakes
              ; dv_wake_retention_per_schedule =
                  Schedule_store.terminal_wakes_retained_per_schedule
              })

(* ------------------------------------------------------------------------- *)
(* GraphQL schema builder                                                     *)
(* ------------------------------------------------------------------------- *)

let make_bundle (type ctx)
    ~(authorize :
       ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result)
    ~(keeper : (ctx, _) Graphql_node_ref.pointed) =
  (* --- Keeper Asks types --- *)
  let keeper_ask_scope_enum =
    Schema.enum "KeeperAskScope"
      ~values:
        [ Schema.enum_value "KEEPER" ~value:Ask_scope_keeper
        ; Schema.enum_value "FLEET" ~value:Ask_scope_fleet
        ]
  in
  let keeper_ask_returns_to_enum =
    Schema.enum "KeeperAskReturnsTo"
      ~values:
        [ Schema.enum_value "KEEPER" ~value:Returns_to_keeper
        ; Schema.enum_value "SLACK_DIRECT_MESSAGE"
            ~value:Returns_to_slack_direct_message
        ; Schema.enum_value "SLACK_CONVERSATION" ~value:Returns_to_slack_conversation
        ; Schema.enum_value "DISCORD_CONVERSATION"
            ~value:Returns_to_discord_conversation
        ; Schema.enum_value "ELSEWHERE" ~value:Returns_elsewhere
        ]
  in
  let keeper_ask_mode_enum =
    Schema.enum "KeeperAskMode"
      ~values:
        [ Schema.enum_value "SINGLE" ~value:Keeper_ask.Single
        ; Schema.enum_value "MULTI" ~value:Keeper_ask.Multi
        ]
  in
  let keeper_ask_choice_typ =
    Schema.obj "KeeperAskChoice"
      ~fields:
        [ Schema.field "choiceId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.choice_id)
        ; Schema.field "label" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.label)
        ; Schema.field "description" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (c : Keeper_ask.choice) -> c.description)
        ]
  in
  let keeper_ask_free_text_typ =
    Schema.obj "KeeperAskFreeText"
      ~fields:
        [ Schema.field "allowed" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Keeper_ask.free_text) -> true)
        ; Schema.field "hint" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (ft : Keeper_ask.free_text) ->
              match ft with
              | Keeper_ask.Choices_only -> None
              | Keeper_ask.Free_text_allowed { hint } -> hint)
        ]
  in
  let keeper_ask_question_typ =
    Schema.obj "KeeperAskQuestion"
      ~fields:
        [ Schema.field "questionId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.question_id)
        ; Schema.field "header" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.header)
        ; Schema.field "prompt" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.prompt)
        ; Schema.field "mode" ~typ:(Schema.non_null keeper_ask_mode_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.mode)
        ; Schema.field "freeText"
            ~typ:(Schema.non_null keeper_ask_free_text_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.free_text)
        ; Schema.field "choices"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_ask_choice_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (q : Keeper_ask.question) -> q.choices)
        ]
  in
  let keeper_ask_source_turn_ref_typ =
    Schema.obj "KeeperAskSourceTurnRef"
      ~fields:
        [ Schema.field "traceId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Ids.Turn_ref.t) -> Ids.Turn_ref.trace_id r)
        ; Schema.field "absoluteTurn" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Ids.Turn_ref.t) ->
              Ids.Turn_ref.absolute_turn r)
        ]
  in
  let keeper_ask_open_typ =
    Schema.obj "KeeperAskOpen"
      ~fields:
        [ Schema.field "open" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let schedule_turn_disposition_enum =
    Schema.enum "ScheduleTurnDisposition"
      ~values:
        [ Schema.enum_value "COMPLETED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Completed
        ; Schema.enum_value "CHECKPOINTED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Checkpointed
        ; Schema.enum_value "INPUT_REQUIRED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Input_required
        ; Schema.enum_value "CANCELLED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Cancelled
        ; Schema.enum_value "SKIPPED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Skipped
        ; Schema.enum_value "FAILED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Failed
        ; Schema.enum_value "RESTED"
            ~value:Keeper_reaction_ledger.Turn_disposition.Rested
        ]
  in
  let keeper_ask_turn_state_enum =
    Schema.enum "KeeperAskTurnState"
      ~values:
        [ Schema.enum_value "NOT_STARTED" ~value:Ask_turn_not_started
        ; Schema.enum_value "TAKEN_WITHOUT_TURN" ~value:Ask_turn_taken_without_turn
        ; Schema.enum_value "STARTED" ~value:Ask_turn_started
        ; Schema.enum_value "FINISHED" ~value:Ask_turn_finished
        ; Schema.enum_value "CANCELLED" ~value:Ask_turn_cancelled
        ]
  in
  let keeper_ask_turn_typ =
    Schema.obj "KeeperAskTurn"
      ~fields:
        [ Schema.field "state" ~typ:(Schema.non_null keeper_ask_turn_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Keeper_ask_followup.turn) ->
              match turn with
              | Not_started -> Ask_turn_not_started
              | Taken_without_turn _ -> Ask_turn_taken_without_turn
              | Started _ -> Ask_turn_started
              | Finished _ -> Ask_turn_finished
              | Cancelled _ -> Ask_turn_cancelled)
        ; Schema.field "at" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (turn : Keeper_ask_followup.turn) ->
              match turn with
              | Not_started -> None
              | Taken_without_turn at | Started at | Cancelled at
              | Finished { at; disposition = _ } -> Some at)
        ; Schema.field "disposition" ~typ:schedule_turn_disposition_enum
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Keeper_ask_followup.turn) ->
              match turn with
              | Finished { disposition; at = _ } -> Some disposition
              | Not_started | Taken_without_turn _ | Started _ | Cancelled _ -> None)
        ]
  in
  let keeper_ask_tool_call_typ =
    Schema.obj "KeeperAskToolCall"
      ~fields:
        [ Schema.field "tool" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (call : Keeper_ask_followup.tool_call) -> call.tool)
        ; Schema.field "at" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (call : Keeper_ask_followup.tool_call) -> call.at)
        ]
  in
  let keeper_ask_tool_results_typ =
    Schema.obj "KeeperAskToolResults"
      ~fields:
        [ Schema.field "succeeded" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Keeper_ask_followup.tool_results) -> r.succeeded)
        ; Schema.field "failed" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Keeper_ask_followup.tool_results) -> r.failed)
        ; Schema.field "unconfirmed" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (r : Keeper_ask_followup.tool_results) -> r.unconfirmed)
        ; Schema.field "latest" ~typ:keeper_ask_tool_call_typ ~args:Arg.[]
            ~resolve:(fun _ (r : Keeper_ask_followup.tool_results) -> r.latest)
        ]
  in
  let keeper_ask_answered_typ =
    Schema.obj "KeeperAskAnswered"
      ~fields:
        [ Schema.field "answeredAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : answered_ask) -> r.answered_at)
        ; Schema.field "answeredQuestionIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : answered_ask) ->
              List.map (fun (a : Keeper_ask.answer) -> a.question_id) r.answers)
        ; Schema.io_field "turn"
            ~doc:
              "How far the turn that took this answer has gone; null when its \
               record cannot be read."
            ~typ:keeper_ask_turn_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : answered_ask) ->
              let keeper_name = r.row.ask_keeper in
              Ok
                (after_answer ~keeper_name ~source:"turn"
                   (Keeper_ask_followup.turn ~base_path:r.row.ask_base_path
                      ~keeper_name ~ask:r.row.ask ~answered_at:r.answered_at)))
        ; Schema.io_field "toolResults"
            ~doc:
              "Results of the tool calls made with this answer in the turn's \
               input; null when the tool-call log cannot be read."
            ~typ:keeper_ask_tool_results_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : answered_ask) ->
              let keeper_name = r.row.ask_keeper in
              Ok
                (after_answer ~keeper_name ~source:"tool results"
                   (Keeper_ask_followup.tool_results
                      ~base_path:r.row.ask_base_path ~keeper_name
                      ~ask_id:r.row.ask_id ~answered_at:r.answered_at)))
        ]
  in
  let keeper_ask_withdrawn_typ =
    Schema.obj "KeeperAskWithdrawn"
      ~fields:
        [ Schema.field "reason" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((reason, _) : string * float) -> reason)
        ; Schema.field "withdrawnAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, withdrawn_at) : string * float) ->
              withdrawn_at)
        ]
  in
  let keeper_ask_resolution_typ :
      (ctx, [ `KeeperAskResolution ]) Schema.abstract_typ =
    Schema.union "KeeperAskResolution"
  in
  let ask_res_as_open =
    Schema.add_type keeper_ask_resolution_typ keeper_ask_open_typ
  in
  let ask_res_as_answered =
    Schema.add_type keeper_ask_resolution_typ keeper_ask_answered_typ
  in
  let ask_res_as_withdrawn =
    Schema.add_type keeper_ask_resolution_typ keeper_ask_withdrawn_typ
  in
  let keeper_ask_typ =
    Schema.obj "KeeperAsk"
      ~fields:
        [ Schema.field "id" ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) ->
              Graphql_node_ref.(
                encode
                  (Keeper_ask { keeper_name = r.ask_keeper; ask_id = r.ask_id })))
        ; Schema.field "askId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask_id)
        ; Graphql_node_ref.keeper_field keeper
            (fun (r : ask_row_view) -> Some r.ask_keeper)
        ; Schema.field "keeperName" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask_keeper)
        ; Schema.field "askedAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.asked_at)
        ; Schema.field "sourceTurnRef" ~typ:keeper_ask_source_turn_ref_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.source_turn_ref)
        ; Schema.field "context" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.context)
        ; Schema.field "returnsTo"
            ~typ:(Schema.non_null keeper_ask_returns_to_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> ask_returns_to r.ask)
        ; Schema.field "taskId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.task_id)
        ; Schema.field "goalId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.goal_id)
        ; Schema.field "questions"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null keeper_ask_question_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.ask.questions)
        ; Schema.field "resolution"
            ~typ:(Schema.non_null keeper_ask_resolution_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) ->
              match r.resolution with
              | Keeper_ask.Open -> ask_res_as_open ()
              | Keeper_ask.Answered_by { answers; answered_at; _ } ->
                  ask_res_as_answered
                    ({ row = r; answers; answered_at } : answered_ask)
              | Keeper_ask.Withdrawn_because { reason; withdrawn_at } ->
                  ask_res_as_withdrawn (reason, withdrawn_at))
        ; Schema.field "pushedToOperator"
            ~doc:
              "Whether the server pushes this question, while it is open, to \
               the browsers of the operator's Admin accounts; null when it \
               cannot say whose Keeper asks."
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) ->
              Result.to_option
                (Operator_wait_push.pushed
                   (Operator_wait_push.Keepers_wait r.ask_keeper)))
        ; Schema.field "viewerCanAnswer"
            ~doc:"Whether the reader may answer this question."
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : ask_row_view) -> r.can_answer)
        ]
  in
  let keeper_asks_list_typ =
    Schema.obj "KeeperAsksList"
      ~fields:
        [ Schema.field "scope" ~typ:(Schema.non_null keeper_ask_scope_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (v : asks_list_view) -> v.scope)
        ; Schema.field "keeper" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (v : asks_list_view) -> v.keeper)
        ; Schema.field "keeperCount" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (v : asks_list_view) -> v.keeper_count)
        ; Schema.field "openCount" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (v : asks_list_view) -> v.open_count)
        ; Schema.field "returned" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (v : asks_list_view) -> v.returned)
        ; Schema.field "asks"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null keeper_ask_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (v : asks_list_view) -> v.asks)
        ]
  in
  let keeper_asks_not_found_typ =
    Schema.obj "KeeperAsksNotFound"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : asks_not_found_view) -> v.nf_keeper_name)
        ; Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : asks_not_found_view) -> v.nf_detail)
        ]
  in
  let keeper_asks_unavailable_typ =
    Schema.obj "KeeperAsksUnavailable"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let keeper_asks_result_typ :
      (ctx, [ `KeeperAsksResult ]) Schema.abstract_typ =
    Schema.union "KeeperAsksResult"
  in
  let asks_as_list =
    Schema.add_type keeper_asks_result_typ keeper_asks_list_typ
  in
  let asks_as_not_found =
    Schema.add_type keeper_asks_result_typ keeper_asks_not_found_typ
  in
  let asks_as_unavailable =
    Schema.add_type keeper_asks_result_typ keeper_asks_unavailable_typ
  in
  let keeper_asks_field =
    Schema.io_field "keeperAsks"
      ~typ:(Schema.non_null keeper_asks_result_typ)
      ~args:
        Arg.
          [ arg "includeResolved" ~typ:bool
          ; arg "keeper" ~typ:string
          ]
      ~resolve:(fun info () include_resolved keeper ->
        let* auth = authorize info.Schema.ctx ~parent:"Query" ~field:"keeperAsks" in
        match auth.reads_keeper with
        | None -> Error (Gql_field_error.Failed read_judge_missing)
        | Some reads_keeper ->
            let include_resolved = Option.value ~default:false include_resolved in
            let base_path = auth.config.Workspace.base_path in
            (match keeper with
            | Some raw ->
                let keeper_name = String.trim raw in
                if keeper_name = "" then
                  Error (Gql_field_error.Failed "keeper must be non-empty")
                else if not (reads_keeper keeper_name) then
                  Error (Gql_field_error.Forbidden keeper_not_readable)
                else
                  (match read_keeper_ask_rows ~base_path keeper_name with
                  | Single_unavailable err ->
                      Ok (asks_as_unavailable (sanitize_ask_read_error err))
                  | Single_not_found ->
                      Ok
                        (asks_as_not_found
                           { nf_keeper_name = keeper_name
                           ; nf_detail = "keeper has no recorded questions"
                           })
                  | Single_rows rows ->
                      let open_count, asks =
                        project_ask_rows ~base_path ~include_resolved ~keeper_name
                          ~can_answer:(auth.answers_keeper keeper_name) rows
                      in
                      Ok
                        (asks_as_list
                           { scope = Ask_scope_keeper
                           ; keeper = Some keeper_name
                           ; keeper_count = None
                           ; open_count
                           ; returned = List.length asks
                           ; asks
                           }))
            | None ->
                let discovered =
                  Domain_pool_ref.submit_io_or_inline
                    ~name:"graphql_gate.keeper_asks_fleet" (fun () ->
                      match Keeper_ask_store.discover_rows_result ~base_path with
                      | Error err -> Fleet_unavailable err
                      | Ok logs ->
                          let folded =
                            List.fold_left
                              (fun acc log ->
                                let* owners = acc in
                                match log with
                                | Keeper_ask_store.Unreadable_log err ->
                                    Error err
                                | Keeper_ask_store.Canonical_rows
                                    { keeper_name; rows } ->
                                    Ok ((keeper_name, rows) :: owners))
                              (Ok []) logs
                          in
                          (match folded with
                          | Error err -> Fleet_unavailable err
                          | Ok owners -> Fleet_owners owners))
                in
                (match discovered with
                | Fleet_unavailable err ->
                    Ok (asks_as_unavailable (sanitize_ask_read_error err))
                | Fleet_owners owners ->
                    let admitted =
                      owners
                      |> List.filter (fun (keeper_name, _) ->
                             reads_keeper keeper_name)
                      |> List.sort (fun (ka, _) (kb, _) -> String.compare ka kb)
                    in
                    let open_count, asks =
                      List.fold_left
                        (fun (total, all) (keeper_name, rows) ->
                          let count, projected =
                            project_ask_rows ~base_path ~include_resolved ~keeper_name
                              ~can_answer:(auth.answers_keeper keeper_name) rows
                          in
                          total + count, all @ projected)
                        (0, []) admitted
                    in
                    Ok
                      (asks_as_list
                         { scope = Ask_scope_fleet
                         ; keeper = None
                         ; keeper_count = Some (List.length admitted)
                         ; open_count
                         ; returned = List.length asks
                         ; asks
                         }))))
  in

  (* --- Scheduled Automation enums --- *)
  let schedule_status_enum =
    Schema.enum "ScheduleStatus"
      ~values:
        [ Schema.enum_value "SCHEDULED" ~value:Schedule_domain.Scheduled
        ; Schema.enum_value "DUE" ~value:Schedule_domain.Due
        ; Schema.enum_value "RUNNING" ~value:Schedule_domain.Running
        ; Schema.enum_value "SUCCEEDED" ~value:Schedule_domain.Succeeded
        ; Schema.enum_value "FAILED" ~value:Schedule_domain.Failed
        ; Schema.enum_value "CANCELLED" ~value:Schedule_domain.Cancelled
        ; Schema.enum_value "EXPIRED" ~value:Schedule_domain.Expired
        ]
  in
  let schedule_source_enum =
    Schema.enum "ScheduleSource"
      ~values:
        [ Schema.enum_value "OPERATOR_REQUEST"
            ~value:Schedule_domain.Operator_request
        ; Schema.enum_value "AUTOMATED_REQUEST"
            ~value:Schedule_domain.Automated_request
        ; Schema.enum_value "SYSTEM_REQUEST"
            ~value:Schedule_domain.System_request
        ]
  in
  let schedule_actor_kind_enum =
    Schema.enum "ScheduleActorKind"
      ~values:
        [ Schema.enum_value "HUMAN_OPERATOR"
            ~value:Schedule_domain.Human_operator
        ; Schema.enum_value "AUTOMATED_ACTOR"
            ~value:Schedule_domain.Automated_actor
        ; Schema.enum_value "SYSTEM" ~value:Schedule_domain.System
        ]
  in
  let schedule_payload_support_enum =
    Schema.enum "SchedulePayloadSupport"
      ~values:
        [ Schema.enum_value "SUPPORTED"
            ~value:Schedule_payload_projection.Supported
        ; Schema.enum_value "UNSUPPORTED"
            ~value:Schedule_payload_projection.Unsupported
        ; Schema.enum_value "UNKNOWN" ~value:Schedule_payload_projection.Unknown
        ]
  in
  let schedule_wake_status_enum =
    Schema.enum "ScheduleWakeStatus"
      ~values:
        [ Schema.enum_value "RUNNING" ~value:Schedule_domain.Wake_running
        ; Schema.enum_value "SUCCEEDED" ~value:Schedule_domain.Wake_succeeded
        ; Schema.enum_value "FAILED" ~value:Schedule_domain.Wake_failed
        ]
  in
  let schedule_wake_settlement_kind_enum =
    Schema.enum "ScheduleWakeSettlementKind"
      ~values:
        [ Schema.enum_value "ACCEPTED" ~value:Schedule_domain.Accepted
        ; Schema.enum_value "SCHEDULE_REJECTED"
            ~value:Schedule_domain.Schedule_rejected
        ; Schema.enum_value "OCCURRENCE_REJECTED"
            ~value:Schedule_domain.Occurrence_rejected
        ; Schema.enum_value "RETRYABLE_FAILURE"
            ~value:Schedule_domain.Retryable_failure
        ; Schema.enum_value "PROCESS_INTERRUPTED"
            ~value:Schedule_domain.Process_interrupted
        ; Schema.enum_value "UNSUPPORTED_PAYLOAD"
            ~value:Schedule_domain.Unsupported_payload
        ; Schema.enum_value "CANCELLED_SCHEDULE"
            ~value:Schedule_domain.Cancelled_schedule
        ; Schema.enum_value "ORPHANED_ATTEMPT"
            ~value:Schedule_domain.Orphaned_attempt
        ]
  in
  let schedule_runner_status_enum =
    Schema.enum "ScheduleRunnerStatus"
      ~values:
        [ Schema.enum_value "NOT_STARTED"
            ~value:Schedule_contract_values.Runner_not_started
        ; Schema.enum_value "RUNNING"
            ~value:Schedule_contract_values.Runner_running
        ; Schema.enum_value "STALE" ~value:Schedule_contract_values.Runner_stale
        ; Schema.enum_value "DEGRADED"
            ~value:Schedule_contract_values.Runner_degraded
        ; Schema.enum_value "OK" ~value:Schedule_contract_values.Runner_ok
        ]
  in
  let schedule_fsm_state_enum =
    Schema.enum "ScheduleFsmState"
      ~values:
        [ Schema.enum_value "RUNNING" ~value:Fsm_running
        ; Schema.enum_value "DUE" ~value:Fsm_due
        ; Schema.enum_value "SCHEDULED" ~value:Fsm_scheduled
        ; Schema.enum_value "IDLE" ~value:Fsm_idle
        ]
  in
  let schedule_queue_status_enum =
    Schema.enum "ScheduleQueueStatus"
      ~values:
        [ Schema.enum_value "MATCHED_PENDING"
            ~value:Schedule_contract_values.Queue_matched_pending
        ; Schema.enum_value "RETAINED_TERMINAL_WAKE"
            ~value:Schedule_contract_values.Queue_retained_terminal_wake
        ; Schema.enum_value "WITHDRAWN_AT_CANCEL"
            ~value:Schedule_contract_values.Queue_withdrawn_at_cancel
        ; Schema.enum_value "NOT_FOUND"
            ~value:Schedule_contract_values.Queue_not_found
        ; Schema.enum_value "MATCHED_TERMINAL_COMPLETED"
            ~value:Schedule_contract_values.Queue_matched_terminal_completed
        ; Schema.enum_value "MATCHED_TERMINAL_CANCELLED"
            ~value:Schedule_contract_values.Queue_matched_terminal_cancelled
        ; Schema.enum_value "TERMINAL_PROJECTION_PENDING"
            ~value:Schedule_contract_values.Queue_terminal_projection_pending
        ; Schema.enum_value "TRANSFER_PROJECTION_PENDING"
            ~value:Schedule_contract_values.Queue_transfer_projection_pending
        ; Schema.enum_value "EVIDENCE_INVALID"
            ~value:Schedule_contract_values.Queue_evidence_invalid
        ; Schema.enum_value "READ_ERROR"
            ~value:Schedule_contract_values.Queue_read_error
        ; Schema.enum_value "UNRECOGNIZED_RECEIPT"
            ~value:Schedule_contract_values.Queue_unrecognized_receipt
        ]
  in
  let schedule_reaction_status_enum =
    Schema.enum "ScheduleReactionStatus"
      ~values:
        [ Schema.enum_value "CONFLICTING_TERMINAL_EVIDENCE"
            ~value:
              Schedule_contract_values.Reaction_conflicting_terminal_evidence
        ; Schema.enum_value "MATCHED_TERMINAL_CANCELLED"
            ~value:Schedule_contract_values.Reaction_matched_terminal_cancelled
        ; Schema.enum_value "MATCHED_CONSUMED_ACK"
            ~value:Schedule_contract_values.Reaction_matched_consumed_ack
        ; Schema.enum_value "MATCHED_TURN_FINISHED"
            ~value:Schedule_contract_values.Reaction_matched_turn_finished
        ; Schema.enum_value "MATCHED_TURN_STARTED"
            ~value:Schedule_contract_values.Reaction_matched_turn_started
        ; Schema.enum_value "MATCHED_STIMULUS"
            ~value:Schedule_contract_values.Reaction_matched_stimulus
        ; Schema.enum_value "NOT_FOUND"
            ~value:Schedule_contract_values.Reaction_not_found
        ; Schema.enum_value "QUARANTINED"
            ~value:Schedule_contract_values.Reaction_quarantined
        ; Schema.enum_value "READ_ERROR"
            ~value:Schedule_contract_values.Reaction_read_error
        ; Schema.enum_value "MISSING_STIMULUS_ID"
            ~value:Schedule_contract_values.Reaction_missing_stimulus_id
        ; Schema.enum_value "INVALID_STIMULUS_ID"
            ~value:Schedule_contract_values.Reaction_invalid_stimulus_id
        ; Schema.enum_value "UNRECOGNIZED_RECEIPT"
            ~value:Schedule_contract_values.Reaction_unrecognized_receipt
        ]
  in
  let schedule_keeper_wake_urgency_enum =
    Schema.enum "ScheduleKeeperWakeUrgency"
      ~values:
        [ Schema.enum_value "IMMEDIATE"
            ~value:Schedule_supported_kinds.Keeper_wake_immediate
        ; Schema.enum_value "NORMAL"
            ~value:Schedule_supported_kinds.Keeper_wake_normal
        ; Schema.enum_value "LOW"
            ~value:Schedule_supported_kinds.Keeper_wake_low
        ]
  in
  let schedule_keeper_wake_delivery_enum =
    Schema.enum "ScheduleKeeperWakeDelivery"
      ~values:
        [ Schema.enum_value "QUEUE"
            ~value:Schedule_supported_kinds.Keeper_wake_to_queue
        ; Schema.enum_value "RECEIPT"
            ~value:Schedule_supported_kinds.Keeper_wake_to_receipt
        ; Schema.enum_value "PATCHBAY"
            ~value:Schedule_supported_kinds.Keeper_wake_to_patchbay
        ]
  in
  let schedule_dispatch_receipt_kind_enum =
    Schema.enum "ScheduleDispatchReceiptKind"
      ~values:
        [ Schema.enum_value "KEEPER_WAKE_ENQUEUED"
            ~value:Receipt_kind_keeper_wake_enqueued
        ; Schema.enum_value "LANE_ACT_HANDED_OVER"
            ~value:Receipt_kind_lane_act_handed_over
        ; Schema.enum_value "KEEPER_RECEIPT_DELIVERED"
            ~value:Receipt_kind_keeper_receipt_delivered
        ; Schema.enum_value "PATCHBAY_TICK_EMITTED"
            ~value:Receipt_kind_patchbay_tick_emitted
        ; Schema.enum_value "UNRECOGNIZED" ~value:Receipt_kind_unrecognized
        ]
  in

  (* --- Scheduled Automation objects & unions --- *)
  let schedule_actor_typ =
    Schema.obj "ScheduleActor"
      ~fields:
        [ Schema.field "actorId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Schedule_domain.actor) -> a.id)
        ; Schema.field "kind" ~typ:(Schema.non_null schedule_actor_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Schedule_domain.actor) -> a.kind)
        ; Schema.field "displayName" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (a : Schedule_domain.actor) -> a.display_name)
        ]
  in
  let schedule_cancellation_typ =
    Schema.obj "ScheduleCancellation"
      ~fields:
        [ Schema.field "cancelledBy" ~typ:(Schema.non_null schedule_actor_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Schedule_domain.cancellation) -> c.cancelled_by)
        ; Schema.field "reason" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Schedule_domain.cancellation) -> c.reason)
        ]
  in
  let schedule_recurrence_one_shot_typ =
    Schema.obj "ScheduleRecurrenceOneShot"
      ~fields:
        [ Schema.field "oneShot" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let schedule_recurrence_interval_typ =
    Schema.obj "ScheduleRecurrenceInterval"
      ~fields:
        [ Schema.field "intervalSec" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (interval_sec : int) -> interval_sec)
        ]
  in
  let schedule_recurrence_daily_typ =
    Schema.obj "ScheduleRecurrenceDaily"
      ~fields:
        [ Schema.field "hour" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ ((hour, _, _, _) : int * int * int * string) -> hour)
        ; Schema.field "minute" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ ((_, minute, _, _) : int * int * int * string) ->
              minute)
        ; Schema.field "second" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ ((_, _, second, _) : int * int * int * string) ->
              second)
        ; Schema.field "timezone" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, _, _, timezone) : int * int * int * string) ->
              timezone)
        ]
  in
  let schedule_recurrence_cron_typ =
    Schema.obj "ScheduleRecurrenceCron"
      ~fields:
        [ Schema.field "expression" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((expression, _) : string * string) -> expression)
        ; Schema.field "timezone" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, timezone) : string * string) -> timezone)
        ]
  in
  let schedule_recurrence_typ :
      (ctx, [ `ScheduleRecurrence ]) Schema.abstract_typ =
    Schema.union "ScheduleRecurrence"
  in
  let rec_as_one_shot =
    Schema.add_type schedule_recurrence_typ schedule_recurrence_one_shot_typ
  in
  let rec_as_interval =
    Schema.add_type schedule_recurrence_typ schedule_recurrence_interval_typ
  in
  let rec_as_daily =
    Schema.add_type schedule_recurrence_typ schedule_recurrence_daily_typ
  in
  let rec_as_cron =
    Schema.add_type schedule_recurrence_typ schedule_recurrence_cron_typ
  in
  let schedule_github_run_watch_typ =
    Schema.obj "ScheduleGithubRunWatch"
      ~fields:
        [ Schema.field "repo" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_run_watch.target) ->
              Schedule_run_watch.repo_to_string t.repo)
        ; Schema.field "runId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_run_watch.target) ->
              Int.to_string t.run_id)
        ; Schema.field "runAttempt" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_run_watch.target) -> t.run_attempt)
        ; Schema.field "url" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_run_watch.target) ->
              Schedule_run_watch.target_url t)
        ]
  in
  let schedule_github_checks_watch_typ =
    Schema.obj "ScheduleGithubChecksWatch"
      ~fields:
        [ Schema.field "repo" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_checks_watch.target) ->
              Schedule_run_watch.repo_to_string t.repo)
        ; Schema.field "sha" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_checks_watch.target) ->
              Schedule_checks_watch.sha_to_string t.sha)
        ; Schema.field "url" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (t : Schedule_checks_watch.target) ->
              Schedule_checks_watch.target_url t)
        ]
  in
  let schedule_keeper_watch_typ :
      (ctx, [ `ScheduleKeeperWatch ]) Schema.abstract_typ =
    Schema.union "ScheduleKeeperWatch"
  in
  let watch_as_run =
    Schema.add_type schedule_keeper_watch_typ schedule_github_run_watch_typ
  in
  let watch_as_checks =
    Schema.add_type schedule_keeper_watch_typ schedule_github_checks_watch_typ
  in
  let schedule_keeper_wake_def_typ =
    Schema.obj "ScheduleKeeperWakeDefinition"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_keeper_name)
        ; Schema.field "message" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_message)
        ; Schema.field "title" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_title)
        ; Schema.field "urgency" ~typ:schedule_keeper_wake_urgency_enum
            ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_urgency)
        ; Schema.field "delivery" ~typ:schedule_keeper_wake_delivery_enum
            ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) -> d.kw_delivery)
        ; Schema.field "watch" ~typ:schedule_keeper_watch_typ ~args:Arg.[]
            ~resolve:(fun _ (d : keeper_wake_def_view) ->
              match d.kw_watch with
              | None -> None
              | Some (Watch_github_run target) -> Some (watch_as_run target)
              | Some (Watch_github_checks target) ->
                  Some (watch_as_checks target))
        ]
  in
  let schedule_lane_act_def_typ =
    Schema.obj "ScheduleLaneActDefinition"
      ~fields:
        [ Schema.field "installationId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : lane_act_def_view) -> d.la_installation_id)
        ; Schema.field "actionJson" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : lane_act_def_view) -> d.la_action_json)
        ]
  in
  let schedule_opaque_payload_def_typ =
    Schema.obj "ScheduleOpaquePayloadDefinition"
      ~fields:
        [ Schema.field "kind" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (d : opaque_payload_def_view) -> d.op_kind)
        ; Schema.field "payloadJson" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : opaque_payload_def_view) -> d.op_payload_json)
        ]
  in
  let schedule_payload_definition_typ :
      (ctx, [ `SchedulePayloadDefinition ]) Schema.abstract_typ =
    Schema.union "SchedulePayloadDefinition"
  in
  let def_as_keeper_wake =
    Schema.add_type schedule_payload_definition_typ schedule_keeper_wake_def_typ
  in
  let def_as_lane_act =
    Schema.add_type schedule_payload_definition_typ schedule_lane_act_def_typ
  in
  let def_as_opaque =
    Schema.add_type schedule_payload_definition_typ
      schedule_opaque_payload_def_typ
  in
  let schedule_hold_waiting_until_typ =
    Schema.obj "ScheduleHoldWaitingUntil"
      ~fields:
        [ Schema.field "until" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (until : float) -> until)
        ; Schema.field "untilIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (until : float) -> unix_iso until)
        ]
  in
  let schedule_hold_prev_unconsumed_typ =
    Schema.obj "ScheduleHoldPreviousOccurrenceUnconsumed"
      ~fields:
        [ Schema.field "previousOccurrenceUnconsumed"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let schedule_hold_target_fenced_typ =
    Schema.obj "ScheduleHoldTargetIntakeFenced"
      ~fields:
        [ Schema.field "target" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((target, _) : string * string) -> target)
        ; Schema.field "fenceOwner" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, fence_owner) : string * string) -> fence_owner)
        ]
  in
  let schedule_hold_reason_typ :
      (ctx, [ `ScheduleHoldReason ]) Schema.abstract_typ =
    Schema.union "ScheduleHoldReason"
  in
  let hold_as_waiting_until =
    Schema.add_type schedule_hold_reason_typ schedule_hold_waiting_until_typ
  in
  let hold_as_prev_unconsumed =
    Schema.add_type schedule_hold_reason_typ schedule_hold_prev_unconsumed_typ
  in
  let hold_as_target_fenced =
    Schema.add_type schedule_hold_reason_typ schedule_hold_target_fenced_typ
  in
  let schedule_runner_hold_typ =
    Schema.obj "ScheduleRunnerHold"
      ~fields:
        [ Schema.field "occurrenceId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Schedule_runner_status.held_occurrence) ->
              Schedule_occurrence_id.to_string h.signal.occurrence_id)
        ; Schema.field "dueAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (h : Schedule_runner_status.held_occurrence) ->
              h.signal.due_at)
        ; Schema.field "dueAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Schedule_runner_status.held_occurrence) ->
              unix_iso h.signal.due_at)
        ; Schema.field "reason" ~typ:(Schema.non_null schedule_hold_reason_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Schedule_runner_status.held_occurrence) ->
              match h.reason with
              | Schedule_runner.Waiting_until until ->
                  hold_as_waiting_until until
              | Schedule_runner.Previous_occurrence_unconsumed ->
                  hold_as_prev_unconsumed ()
              | Schedule_runner.Target_intake_fenced { target; fence_owner } ->
                  hold_as_target_fenced (target, fence_owner))
        ; Schema.field "observedAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Schedule_runner_status.held_occurrence) ->
              h.observed_at)
        ; Schema.field "observedAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Schedule_runner_status.held_occurrence) ->
              unix_iso h.observed_at)
        ]
  in
  let schedule_dispatch_receipt_typ =
    Schema.obj "ScheduleDispatchReceipt"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null schedule_dispatch_receipt_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_kind)
        ; Schema.field "rawKind" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_raw_kind)
        ; Schema.field "keeperName" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_keeper_name)
        ; Schema.field "installationId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_installation_id)
        ; Schema.field "instanceId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_instance_id)
        ; Schema.field "requestId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_request_id)
        ; Schema.field "occurrenceId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_occurrence_id)
        ; Schema.field "stimulusId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_stimulus_id)
        ; Schema.field "occurrenceStatus" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) ->
              r.dr_occurrence_status)
        ; Schema.field "activationStatus" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) ->
              r.dr_activation_status)
        ; Schema.field "activationReason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) ->
              r.dr_activation_reason)
        ; Schema.field "activationDetail" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) ->
              r.dr_activation_detail)
        ; Schema.field "reason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : dispatch_receipt_view) -> r.dr_reason)
        ]
  in
  let schedule_queue_evidence_typ =
    Schema.obj "ScheduleQueueEvidence"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null schedule_queue_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_status)
        ; Schema.field "keeperName" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_keeper_name)
        ; Schema.field "resolvedOwner" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_resolved_owner)
        ; Schema.field "transferTarget" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_transfer_target)
        ; Schema.field "terminalOutcome" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_terminal_outcome)
        ; Schema.field "terminalReason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_terminal_reason)
        ; Schema.field "transitionId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_transition_id)
        ; Schema.field "pendingCount" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_pending_count)
        ; Schema.field "matchedBucket" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_matched_bucket)
        ; Schema.field "matchedArrivedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) ->
              q.qe_matched_arrived_at)
        ; Schema.field "matchedAgeSeconds" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) ->
              q.qe_matched_age_seconds)
        ; Schema.field "reason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (q : queue_evidence_view) -> q.qe_reason)
        ]
  in
  let schedule_reaction_evidence_typ =
    Schema.obj "ScheduleReactionEvidence"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null schedule_reaction_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) -> r.re_status)
        ; Schema.field "keeperName" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) -> r.re_keeper_name)
        ; Schema.field "stimulusId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) -> r.re_stimulus_id)
        ; Schema.field "stimulusSeen" ~typ:Schema.bool ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) -> r.re_stimulus_seen)
        ; Schema.field "turnStartedSeen" ~typ:Schema.bool ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_turn_started_seen)
        ; Schema.field "turnFinishedDisposition"
            ~typ:schedule_turn_disposition_enum ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_turn_finished_disposition)
        ; Schema.field "eventQueueAckSeen" ~typ:Schema.bool ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_event_queue_ack_seen)
        ; Schema.field "eventQueueCancelledSeen" ~typ:Schema.bool ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_event_queue_cancelled_seen)
        ; Schema.field "matchedRecordCount" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_matched_record_count)
        ; Schema.field "quarantinedRecordCount" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_quarantined_record_count)
        ; Schema.field "stimulusRecordedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_stimulus_recorded_at)
        ; Schema.field "stimulusRecordedAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_stimulus_recorded_at)
        ; Schema.field "turnStartedRecordedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_turn_started_recorded_at)
        ; Schema.field "turnStartedRecordedAtIso" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_turn_started_recorded_at)
        ; Schema.field "turnFinishedRecordedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_turn_finished_recorded_at)
        ; Schema.field "turnFinishedRecordedAtIso" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_turn_finished_recorded_at)
        ; Schema.field "eventQueueAckRecordedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_event_queue_ack_recorded_at)
        ; Schema.field "eventQueueAckRecordedAtIso" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_event_queue_ack_recorded_at)
        ; Schema.field "eventQueueCancelledRecordedAt" ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_event_queue_cancelled_recorded_at)
        ; Schema.field "eventQueueCancelledRecordedAtIso" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_event_queue_cancelled_recorded_at)
        ; Schema.field "latestRecordedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              r.re_latest_recorded_at)
        ; Schema.field "latestRecordedAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) ->
              unix_iso_opt r.re_latest_recorded_at)
        ; Schema.field "reason" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : reaction_evidence_view) -> r.re_reason)
        ]
  in
  let schedule_wake_typ =
    Schema.obj "ScheduleWake"
      ~fields:
        [ Schema.field "scheduleInstanceId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.schedule_instance_id)
        ; Schema.field "scheduleId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.schedule_id)
        ; Schema.field "attemptId" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) ->
              match w.wv_wake.attempt_identity with
              | Schedule_domain.Unidentified -> None
              | Schedule_domain.Identified id ->
                  Some (Schedule_domain.wake_attempt_id_to_string id))
        ; Schema.field "status"
            ~typ:(Schema.non_null schedule_wake_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.status)
        ; Schema.field "settlementKind" ~typ:schedule_wake_settlement_kind_enum
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.settlement_kind)
        ; Schema.field "dueAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.due_at)
        ; Schema.field "dueAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> unix_iso w.wv_wake.due_at)
        ; Schema.field "startedAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.started_at)
        ; Schema.field "startedAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> unix_iso w.wv_wake.started_at)
        ; Schema.field "finishedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.finished_at)
        ; Schema.field "finishedAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> unix_iso_opt w.wv_wake.finished_at)
        ; Schema.field "payloadDigest" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.payload_digest)
        ; Schema.field "error" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_wake.error)
        ; Schema.field "dispatchReceipt" ~typ:schedule_dispatch_receipt_typ
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_receipt)
        ; Schema.field "keeperReactionEvidence"
            ~typ:schedule_reaction_evidence_typ ~args:Arg.[]
            ~resolve:(fun _ (w : wake_view) -> w.wv_reaction)
        ]
  in
  let schedule_request_typ =
    Schema.obj "ScheduleRequest"
      ~fields:
        [ Schema.field "scheduleInstanceId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              r.rv_request.schedule_instance_id)
        ; Schema.field "scheduleId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.schedule_id)
        ; Schema.field "status" ~typ:(Schema.non_null schedule_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.status)
        ; Schema.field "source" ~typ:(Schema.non_null schedule_source_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.source)
        ; Schema.field "requestedBy" ~typ:(Schema.non_null schedule_actor_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.requested_by)
        ; Schema.field "scheduledBy" ~typ:(Schema.non_null schedule_actor_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.scheduled_by)
        ; Schema.field "requestedAt" ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.requested_at)
        ; Schema.field "requestedAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso r.rv_request.requested_at)
        ; Schema.field "createdAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.created_at)
        ; Schema.field "createdAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso_opt r.rv_request.created_at)
        ; Schema.field "editedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.edited_at)
        ; Schema.field "editedAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso_opt r.rv_request.edited_at)
        ; Schema.field "cancelledAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.cancelled_at)
        ; Schema.field "cancelledAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso_opt r.rv_request.cancelled_at)
        ; Schema.field "cancellation" ~typ:schedule_cancellation_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.cancellation)
        ; Schema.field "dueAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.due_at)
        ; Schema.field "dueAtIso" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> unix_iso r.rv_request.due_at)
        ; Schema.field "nextDueAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_next_due_at)
        ; Schema.field "nextDueAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> unix_iso_opt r.rv_next_due_at)
        ; Schema.field "expiresAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_request.expires_at)
        ; Schema.field "expiresAtIso" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              unix_iso_opt r.rv_request.expires_at)
        ; Schema.field "recurrence"
            ~typ:(Schema.non_null schedule_recurrence_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              match r.rv_request.recurrence with
              | Schedule_domain.One_shot -> rec_as_one_shot ()
              | Schedule_domain.Interval { interval_sec } ->
                  rec_as_interval interval_sec
              | Schedule_domain.Daily { hour; minute; second; timezone } ->
                  rec_as_daily (hour, minute, second, timezone)
              | Schedule_domain.Cron { expression; timezone } ->
                  rec_as_cron (expression, timezone))
        ; Schema.field "recurrenceKind" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              Schedule_domain.recurrence_kind_to_string r.rv_request.recurrence)
        ; Schema.field "recurrenceSummary" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              Schedule_domain.recurrence_summary r.rv_request.recurrence)
        ; Schema.field "payloadDigest" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              Schedule_domain.payload_digest r.rv_request.payload)
        ; Schema.field "payloadKind" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_kind)
        ; Schema.field "payloadSupport"
            ~typ:(Schema.non_null schedule_payload_support_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_support)
        ; Schema.field "payloadDispatchTool" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_dispatch_tool)
        ; Schema.field "payloadTarget" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_target)
        ; Schema.field "payloadKeeperName" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_keeper_name)
        ; Schema.field "payloadSummary" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_payload_summary)
        ; Schema.field "definition"
            ~typ:(Schema.non_null schedule_payload_definition_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) ->
              match r.rv_definition with
              | Def_keeper_wake def -> def_as_keeper_wake def
              | Def_lane_act def -> def_as_lane_act def
              | Def_opaque def -> def_as_opaque def)
        ; Schema.field "lastWake" ~typ:schedule_wake_typ ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_last_wake)
        ; Schema.field "keeperQueueEvidence" ~typ:schedule_queue_evidence_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_queue_evidence)
        ; Schema.field "runnerHold" ~typ:schedule_runner_hold_typ ~args:Arg.[]
            ~resolve:(fun _ (r : request_view) -> r.rv_runner_hold)
        ]
  in
  let schedule_status_counts_typ =
    Schema.obj "ScheduleStatusCounts"
      ~fields:
        [ Schema.field "scheduled" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : status_counts_view) -> c.sc_scheduled)
        ; Schema.field "due" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : status_counts_view) -> c.sc_due)
        ; Schema.field "running" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : status_counts_view) -> c.sc_running)
        ; Schema.field "succeeded" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : status_counts_view) -> c.sc_succeeded)
        ; Schema.field "failed" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : status_counts_view) -> c.sc_failed)
        ; Schema.field "cancelled" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : status_counts_view) -> c.sc_cancelled)
        ; Schema.field "expired" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : status_counts_view) -> c.sc_expired)
        ]
  in
  let schedule_wake_counts_typ =
    Schema.obj "ScheduleWakeCounts"
      ~fields:
        [ Schema.field "retained" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : wake_counts_view) -> c.wc_retained)
        ; Schema.field "running" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : wake_counts_view) -> c.wc_running)
        ; Schema.field "succeeded" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : wake_counts_view) -> c.wc_succeeded)
        ; Schema.field "failed" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~resolve:(fun _ (c : wake_counts_view) -> c.wc_failed)
        ; Schema.field "activeWithFailedNewestWake"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : wake_counts_view) ->
              c.wc_active_with_failed_newest_wake)
        ; Schema.field "retentionPerSchedule"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : wake_counts_view) ->
              c.wc_retention_per_schedule)
        ]
  in
  let schedule_fsm_typ =
    Schema.obj "ScheduleFsm"
      ~fields:
        [ Schema.field "state" ~typ:(Schema.non_null schedule_fsm_state_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (f : fsm_view) -> f.fsm_state)
        ; Schema.field "activeCount" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : fsm_view) -> f.fsm_active_count)
        ; Schema.field "terminalCount" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : fsm_view) -> f.fsm_terminal_count)
        ; Schema.field "nextDueAt" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (f : fsm_view) -> unix_iso_opt f.fsm_next_due_at)
        ; Schema.field "nextDueAtUnix" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (f : fsm_view) -> f.fsm_next_due_at)
        ]
  in
  let scheduled_automation_page_typ =
    Schema.obj "ScheduledAutomationPage"
      ~fields:
        [ Schema.field "generatedAt" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_generated_at)
        ; Schema.field "payloadTargetSelector" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_payload_target_selector)
        ; Schema.field "activeOnlySelector" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_active_only_selector)
        ; Schema.field "runnerStatus"
            ~typ:(Schema.non_null schedule_runner_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_runner_status)
        ; Schema.field "requestCount" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_request_count)
        ; Schema.field "requestLimit" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_request_limit)
        ; Schema.field "keeperTargets"
            ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_keeper_targets)
        ; Schema.field "truncated" ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_truncated)
        ; Schema.field "pageCursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_page_cursor)
        ; Schema.field "nextCursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_next_cursor)
        ; Schema.field "counts"
            ~typ:(Schema.non_null schedule_status_counts_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_counts)
        ; Schema.field "wakeCounts"
            ~typ:(Schema.non_null schedule_wake_counts_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_wake_counts)
        ; Schema.field "fsm" ~typ:(Schema.non_null schedule_fsm_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_fsm)
        ; Schema.field "requests"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null schedule_request_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : page_view) -> p.pv_requests)
        ]
  in
  let scheduled_automation_detail_typ =
    Schema.obj "ScheduledAutomationDetail"
      ~fields:
        [ Schema.field "generatedAt" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_generated_at)
        ; Schema.field "scheduleId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_schedule_id)
        ; Schema.field "runnerStatus"
            ~typ:(Schema.non_null schedule_runner_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_runner_status)
        ; Schema.field "request" ~typ:(Schema.non_null schedule_request_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_request)
        ; Schema.field "wakes"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null schedule_wake_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_wakes)
        ; Schema.field "priorWakes"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null schedule_wake_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_prior_wakes)
        ; Schema.field "wakeCount" ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) -> d.dv_wake_count)
        ; Schema.field "wakeRetentionPerSchedule"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_view) ->
              d.dv_wake_retention_per_schedule)
        ]
  in
  let scheduled_automation_not_found_typ =
    Schema.obj "ScheduledAutomationNotFound"
      ~fields:
        [ Schema.field "generatedAt" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (n : not_found_view) -> n.snf_generated_at)
        ; Schema.field "scheduleId" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (n : not_found_view) -> n.snf_schedule_id)
        ]
  in
  let scheduled_automation_invalid_cursor_typ =
    Schema.obj "ScheduledAutomationInvalidCursor"
      ~fields:
        [ Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let scheduled_automation_invalid_id_typ =
    Schema.obj "ScheduledAutomationInvalidId"
      ~fields:
        [ Schema.field "generatedAt" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : detail_error_view) -> e.de_generated_at)
        ; Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : detail_error_view) -> e.de_detail)
        ]
  in
  let scheduled_automation_unavailable_typ =
    Schema.obj "ScheduledAutomationUnavailable"
      ~fields:
        [ Schema.field "generatedAt" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : detail_error_view) -> e.de_generated_at)
        ; Schema.field "detail" ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : detail_error_view) -> e.de_detail)
        ]
  in
  let scheduled_automation_result_typ :
      (ctx, [ `ScheduledAutomationResult ]) Schema.abstract_typ =
    Schema.union "ScheduledAutomationResult"
  in
  let sa_as_page =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_page_typ
  in
  let sa_as_detail =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_detail_typ
  in
  let sa_as_not_found =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_not_found_typ
  in
  let sa_as_invalid_cursor =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_invalid_cursor_typ
  in
  let sa_as_invalid_id =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_invalid_id_typ
  in
  let sa_as_unavailable =
    Schema.add_type scheduled_automation_result_typ
      scheduled_automation_unavailable_typ
  in
  let wrap_outcome = function
    | Outcome_page page -> sa_as_page page
    | Outcome_detail detail -> sa_as_detail detail
    | Outcome_not_found nf -> sa_as_not_found nf
    | Outcome_invalid_cursor detail -> sa_as_invalid_cursor detail
    | Outcome_invalid_id err -> sa_as_invalid_id err
    | Outcome_unavailable err -> sa_as_unavailable err
  in
  let scheduled_automation_field =
    Schema.io_field "scheduledAutomation"
      ~typ:(Schema.non_null scheduled_automation_result_typ)
      ~args:
        Arg.
          [ arg "activeOnly" ~typ:bool
          ; arg "cursor" ~typ:string
          ; arg "payloadTarget" ~typ:string
          ; arg "scheduleId" ~typ:string
          ]
      ~resolve:(fun info () active_only cursor payload_target schedule_id ->
        let* auth =
          authorize info.Schema.ctx ~parent:"Query"
            ~field:"scheduledAutomation"
        in
        match schedule_id with
        | Some schedule_id ->
            if
              Option.is_some active_only || Option.is_some cursor
              || Option.is_some payload_target
            then
              Error
                (Gql_field_error.Failed
                   "scheduleId cannot be combined with activeOnly, payloadTarget, or cursor")
            else
              let outcome =
                Domain_pool_ref.submit_io_or_inline
                  ~name:"graphql_gate.scheduled_automation_detail" (fun () ->
                    load_scheduled_automation_detail ~config:auth.config
                      ~schedule_id)
              in
              Ok (wrap_outcome outcome)
        | None ->
            let active_only = Option.value ~default:false active_only in
            let parsed_cursor =
              match cursor with
              | None -> Ok None
              | Some raw ->
                  Result.map Option.some
                    (schedule_page_key_of_cursor ~payload_target ~active_only
                       raw)
            in
            (match parsed_cursor with
            | Error detail -> Ok (wrap_outcome (Outcome_invalid_cursor detail))
            | Ok after ->
                let outcome =
                  Domain_pool_ref.submit_io_or_inline
                    ~name:"graphql_gate.scheduled_automation_page" (fun () ->
                      load_scheduled_automation_page ~config:auth.config
                        ~payload_target ~active_only ~cursor ~after)
                in
                Ok (wrap_outcome outcome)))
  in
  { query_fields = [ keeper_asks_field; scheduled_automation_field ]
  ; pool_fields = [ scheduled_automation_field ]
  ; keeper_ask_typ
  }
