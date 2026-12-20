module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
open Result.Syntax

type source =
  | Mas_connector
  | Mas_fork_walk
  | Mas_patchbay_addon
  | Mas_hitl
  | Mas_system_log
[@@deriving enumerate]

let source_name = function
  | Mas_connector -> "CONNECTOR"
  | Mas_fork_walk -> "FORK_WALK"
  | Mas_patchbay_addon -> "PATCHBAY_ADDON"
  | Mas_hitl -> "HITL"
  | Mas_system_log -> "SYSTEM_LOG"

let source_rank = function
  | Mas_connector -> 0
  | Mas_fork_walk -> 1
  | Mas_patchbay_addon -> 2
  | Mas_hitl -> 3
  | Mas_system_log -> 4

type severity =
  | Mal_debug
  | Mal_info
  | Mal_warn
  | Mal_error
[@@deriving enumerate]

let severity_name = function
  | Mal_debug -> "DEBUG"
  | Mal_info -> "INFO"
  | Mal_warn -> "WARN"
  | Mal_error -> "ERROR"

type fork_view =
  | Kfv_recent
  | Kfv_outstanding
[@@deriving enumerate]

let fork_view_name = function
  | Kfv_recent -> "RECENT"
  | Kfv_outstanding -> "OUTSTANDING"

let fork_report_view = function
  | Kfv_recent -> Keeper_fork_report.Recent
  | Kfv_outstanding -> Keeper_fork_report.Outstanding

type entry =
  { mae_entry_id : string
  ; mae_source : source
  ; mae_severity : severity
  ; mae_observed_at : float
  ; mae_keeper : string option
  ; mae_title : string
  ; mae_detail_code : string option
  ; mae_correlation_id : string option
  ; mae_route_href : string option
  ; mae_fields_json : string
  }

type cursor =
  { c_observed_at : float
  ; c_source_rank : int
  ; c_entry_id : string
  }

let encode_cursor (e : entry) =
  Printf.sprintf "v1:%Lx:%d:%s"
    (Int64.bits_of_float e.mae_observed_at)
    (source_rank e.mae_source)
    e.mae_entry_id

let is_lowercase_hex s =
  let len = String.length s in
  len >= 1 && len <= 16
  &&
  let rec loop i =
    if i >= len then true
    else
      match s.[i] with
      | '0' .. '9' | 'a' .. 'f' -> loop (i + 1)
      | _ -> false
  in
  loop 0

let decode_cursor raw =
  match String.split_on_char ':' raw with
  | "v1" :: bits_hex :: rank_s :: id_parts -> (
      let id = String.concat ":" id_parts in
      if String.equal id "" || not (is_lowercase_hex bits_hex) then
        Error "invalid mergedActivityConnection cursor"
      else
        match
          ( Int64.of_string_opt ("0x" ^ bits_hex)
          , int_of_string_opt rank_s )
        with
        | Some bits, Some rank when rank >= 0 && rank <= 4 ->
            let ts = Int64.float_of_bits bits in
            if Float.is_finite ts then
              Ok { c_observed_at = ts; c_source_rank = rank; c_entry_id = id }
            else Error "invalid mergedActivityConnection cursor"
        | Some _, Some _ | Some _, None | None, Some _ | None, None ->
            Error "invalid mergedActivityConnection cursor")
  | [] | _ :: _ ->
      Error "invalid mergedActivityConnection cursor"

let compare_keys_desc (at_a, rank_a, id_a) (at_b, rank_b, id_b) =
  match Float.compare at_b at_a with
  | 0 -> (
      match Int.compare rank_a rank_b with
      | 0 -> String.compare id_b id_a
      | order -> order)
  | order -> order

let compare_entry_desc (a : entry) (b : entry) =
  compare_keys_desc
    (a.mae_observed_at, source_rank a.mae_source, a.mae_entry_id)
    (b.mae_observed_at, source_rank b.mae_source, b.mae_entry_id)

let is_after_cursor (c : cursor) (e : entry) =
  compare_keys_desc
    (c.c_observed_at, c.c_source_rank, c.c_entry_id)
    (e.mae_observed_at, source_rank e.mae_source, e.mae_entry_id)
  < 0

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

type source_count_view =
  { msc_source : source
  ; msc_count : int
  }

type page_info_view =
  { mpi_has_next_page : bool
  ; mpi_end_cursor : string option
  }

type edge_view =
  { me_cursor : string
  ; me_node : entry
  }

type connection_view =
  { mc_generated_at : float
  ; mc_total_loaded : int
  ; mc_edges : edge_view list
  ; mc_page_info : page_info_view
  ; mc_source_counts : source_count_view list
  ; mc_degraded_sources : string list
  }

type fork_row_view =
  { kfr_fork_id : string
  ; kfr_ticket : string
  ; kfr_sequence : string option
  ; kfr_kind : string
  ; kfr_phase : string
  ; kfr_result : string option
  ; kfr_task_id : string option
  ; kfr_installation : string option
  ; kfr_held : bool
  ; kfr_created_at : float
  ; kfr_settled_at : float option
  ; kfr_joined_at : float option
  ; kfr_claim_count : int
  }

type keeper_fork_summary_view =
  { kfs_keeper : string
  ; kfs_journal : string
  ; kfs_occupied : int
  ; kfs_waiting : int
  ; kfs_awaiting_snapshot : int
  ; kfs_awaiting_handoff : int
  ; kfs_held_destinations : int
  ; kfs_total_outstanding : int
  ; kfs_first_waiting_at : float option
  ; kfs_rows : fork_row_view list
  }

type fleet_forks_view =
  { kff_sampled_at : float
  ; kff_total_occupied : int
  ; kff_total_waiting : int
  ; kff_total_awaiting_handoff : int
  ; kff_total_held_destinations : int
  ; kff_keepers : keeper_fork_summary_view list
  ; kff_degraded_keepers : string list
  }

(* ------------------------------------------------------------------------- *)
(* Strict JSON helpers                                                       *)
(* ------------------------------------------------------------------------- *)

let assoc_member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let opt_string key json =
  match assoc_member key json with
  | Some (`String s) when not (String.equal (String.trim s) "") -> Some s
  | Some _ | None -> None

let opt_int key json =
  match assoc_member key json with
  | Some (`Int n) -> Some n
  | Some _ | None -> None

let opt_bool key json =
  match assoc_member key json with
  | Some (`Bool b) -> Some b
  | Some _ | None -> None

let opt_float key json =
  match assoc_member key json with
  | Some (`Float f) when Float.is_finite f -> Some f
  | Some (`Int n) -> Some (float_of_int n)
  | Some _ | None -> None

let opt_list key json =
  match assoc_member key json with
  | Some (`List xs) -> xs
  | Some _ | None -> []

let non_blank raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then None else Some trimmed

(* ------------------------------------------------------------------------- *)
(* Authorization (fail closed, matches REST + GraphQL source boundaries)     *)
(* ------------------------------------------------------------------------- *)

let can_admin (caller : Auth_gate.authenticated) =
  Result.is_ok (Auth_gate.holds caller Masc_domain.CanAdmin)

let can_admin_session (caller : Auth_gate.authenticated) =
  match (caller.Auth_gate.role, caller.Auth_gate.binding, caller.Auth_gate.pat_binding) with
  | Masc_domain.Admin, Auth_gate.Session _, Authz_types.Pat_binding.Not_pat ->
      can_admin caller
  | Masc_domain.Admin, Auth_gate.Session _, Authz_types.Pat_binding.Pat _ ->
      false
  | ( Masc_domain.Admin
    , (Auth_gate.Pat _ | Auth_gate.Service_credential _ | Auth_gate.Player_credential _)
    , (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat _) )
  | ( (Masc_domain.Worker | Masc_domain.Player)
    , (Auth_gate.Session _ | Auth_gate.Pat _ | Auth_gate.Service_credential _ | Auth_gate.Player_credential _)
    , (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat _) ) ->
      false

let require_keeper_scope ~(auth : authorized) ~keeper_filter =
  match auth.reads_keeper with
  | None ->
      Error (Gql_field_error.Failed "Keeper read judge is not configured")
  | Some judge -> (
      match keeper_filter with
      | None -> Ok (judge, None)
      | Some name ->
          if not (Keeper_config.validate_name name) then
            Error
              (Gql_field_error.Failed (Keeper_config.invalid_name_error name))
          else if not (judge name) then
            Error
              (Gql_field_error.Forbidden
                 "caller is not authorized for this Keeper")
          else Ok (judge, Some name))

let readable_keeper_names ~(config : Workspace.config) ~reads_keeper
    ~keeper_filter =
  match keeper_filter with
  | Some name -> Ok [ name ]
  | None -> (
      match Keeper_meta_store.keeper_names_result config with
      | Error detail -> Error detail
      | Ok names -> Ok (List.filter reads_keeper names))

let can_operate_keeper_forks ~state ~(caller : Auth_gate.authenticated) keeper =
  Keeper_access.check ~state
    ~caller:(Keeper_access.Caller caller)
    ~scope:Keeper_access_scope.Operator_admin ~keeper

let external_activity_readers ~(auth : authorized) ~keeper_names =
  let keeper_owners =
    match auth.authz_state with
    | None -> ([], [ "external_activity:authz_state_unavailable" ])
    | Some state ->
        let owners =
          keeper_names
          |> List.filter (fun keeper ->
                 Keeper_access.check ~state
                   ~caller:(Keeper_access.Caller auth.caller)
                   ~scope:Keeper_access_scope.Private_read ~keeper)
          |> List.filter_map (fun name ->
                 Keeper_connection_subject.subject_in ~state name
                 |> Option.map (fun principal ->
                        External_activity.Keeper { name; principal }))
        in
        (owners, [])
  in
  let owners, notes = keeper_owners in
  if can_admin_session auth.caller then
    (External_activity.Installation :: owners, notes)
  else (owners, notes)

(* ------------------------------------------------------------------------- *)
(* Source mappers (content-free, closed variants)                            *)
(* ------------------------------------------------------------------------- *)

let severity_of_activity_state = function
  | "rejected" | "not_sent" -> Mal_warn
  | "unconfirmed" -> Mal_warn
  | "received" | "confirmed" -> Mal_info
  | _ -> Mal_info

let severity_of_settlement = function
  | "approved" -> Mal_info
  | "rejected" | "denied" | "cancelled" | "expired" -> Mal_warn
  | _ -> Mal_info

let severity_of_fork_result = function
  | Some ("failed" | "uncertain") -> Mal_warn
  | Some _ | None -> Mal_info

let severity_of_log_level = function
  | Log.Debug -> Mal_debug
  | Log.Info -> Mal_info
  | Log.Warn -> Mal_warn
  | Log.Error -> Mal_error

let activity_entry_of_json json : entry option =
  match (opt_string "id" json, opt_float "ts" json) with
  | Some id, Some ts when ts > 0. ->
      let service = Option.value ~default:"unknown" (opt_string "service" json) in
      let kind = Option.value ~default:"event" (opt_string "kind" json) in
      let state = Option.value ~default:"received" (opt_string "state" json) in
      let keeper = opt_string "keeper" json in
      let label = opt_string "label" json in
      let installation = opt_string "installation" json in
      let detail = opt_string "detail" json in
      let receipt_id = opt_string "receipt_id" json in
      let http_status = opt_int "http_status" json in
      let is_webhook = String.equal service "webhook" in
      let mae_source =
        if is_webhook then Mas_patchbay_addon else Mas_connector
      in
      let mae_title =
        if is_webhook then
          match installation with
          | Some inst ->
              Printf.sprintf "웹훅 · %s (%s/%s)" inst kind state
          | None -> Printf.sprintf "웹훅 (%s/%s)" kind state
        else
          match label with
          | Some room -> Printf.sprintf "%s · %s (%s/%s)" service room kind state
          | None -> Printf.sprintf "%s (%s/%s)" service kind state
      in
      let mae_route_href =
        if is_webhook then
          Option.map
            (fun inst -> "#/lanes/addons/" ^ Uri.pct_encode inst)
            installation
        else Option.map (fun k -> "#/keepers/" ^ Uri.pct_encode k) keeper
      in
      let fields =
        `Assoc
          (List.filter_map Fun.id
             [ Some ("service", `String service)
             ; Some ("kind", `String kind)
             ; Some ("state", `String state)
             ; Option.map (fun v -> ("label", `String v)) label
             ; Option.map (fun v -> ("installation", `String v)) installation
             ; Option.map (fun v -> ("http_status", `Int v)) http_status
             ; Option.map (fun v -> ("receipt_id", `String v)) receipt_id
             ; Option.map (fun v -> ("detail", `String v)) detail
             ])
      in
      Some
        { mae_entry_id = (if is_webhook then "wh:" else "conn:") ^ id
        ; mae_source
        ; mae_severity = severity_of_activity_state state
        ; mae_observed_at = ts
        ; mae_keeper = keeper
        ; mae_title
        ; mae_detail_code = detail
        ; mae_correlation_id = receipt_id
        ; mae_route_href
        ; mae_fields_json = Yojson.Safe.to_string fields
        }
  | Some _, Some _ | Some _, None | None, Some _ | None, None -> None

let settlement_entry_of_json json : entry option =
  match (opt_string "id" json, opt_float "ts" json) with
  | Some id, Some ts when ts > 0. ->
      let keeper = opt_string "keeper" json in
      let tool = Option.value ~default:"tool" (opt_string "tool" json) in
      let outcome = Option.value ~default:"settled" (opt_string "outcome" json) in
      let approval_id = opt_string "approval_id" json in
      let asked_at = opt_float "asked_at" json in
      let mae_title = Printf.sprintf "승인 정산 · %s (%s)" tool outcome in
      let fields =
        `Assoc
          (List.filter_map Fun.id
             [ Some ("tool", `String tool)
             ; Some ("outcome", `String outcome)
             ; Option.map (fun v -> ("approval_id", `String v)) approval_id
             ; Option.map (fun v -> ("asked_at", `Float v)) asked_at
             ])
      in
      Some
        { mae_entry_id = "hitl:" ^ id
        ; mae_source = Mas_hitl
        ; mae_severity = severity_of_settlement outcome
        ; mae_observed_at = ts
        ; mae_keeper = keeper
        ; mae_title
        ; mae_detail_code = Some outcome
        ; mae_correlation_id = approval_id
        ; mae_route_href = Some "#/work/inbox"
        ; mae_fields_json = Yojson.Safe.to_string fields
        }
  | Some _, Some _ | Some _, None | None, Some _ | None, None -> None

let fork_row_of_json json : fork_row_view option =
  match
    ( opt_string "fork_id" json
    , opt_string "ticket" json
    , opt_float "created_at" json )
  with
  | Some kfr_fork_id, Some kfr_ticket, Some kfr_created_at ->
      Some
        { kfr_fork_id
        ; kfr_ticket
        ; kfr_sequence = opt_string "sequence" json
        ; kfr_kind = Option.value ~default:"thought" (opt_string "kind" json)
        ; kfr_phase = Option.value ~default:"waiting" (opt_string "phase" json)
        ; kfr_result = opt_string "result" json
        ; kfr_task_id = opt_string "task_id" json
        ; kfr_installation = opt_string "installation" json
        ; kfr_held = Option.value ~default:false (opt_bool "held" json)
        ; kfr_created_at
        ; kfr_settled_at = opt_float "settled_at" json
        ; kfr_joined_at = opt_float "joined_at" json
        ; kfr_claim_count = max 0 (Option.value ~default:0 (opt_int "claim_count" json))
        }
  | Some _, Some _, None | Some _, None, _ | None, _, _ -> None

let fork_entry_of_row ~keeper (row : fork_row_view) : entry =
  let observed_at =
    match (row.kfr_joined_at, row.kfr_settled_at) with
    | Some joined, _ -> joined
    | None, Some settled -> settled
    | None, None -> row.kfr_created_at
  in
  let mae_title =
    match row.kfr_result with
    | Some res ->
        Printf.sprintf "Fork·Walk · %s (%s → %s)" row.kfr_kind row.kfr_phase res
    | None -> Printf.sprintf "Fork·Walk · %s (%s)" row.kfr_kind row.kfr_phase
  in
  let fields =
    `Assoc
      (List.filter_map Fun.id
         [ Some ("ticket", `String row.kfr_ticket)
         ; Some ("kind", `String row.kfr_kind)
         ; Some ("phase", `String row.kfr_phase)
         ; Some ("held", `Bool row.kfr_held)
         ; Some ("claim_count", `Int row.kfr_claim_count)
         ; Option.map (fun v -> ("result", `String v)) row.kfr_result
         ; Option.map (fun v -> ("task_id", `String v)) row.kfr_task_id
         ; Option.map (fun v -> ("installation", `String v)) row.kfr_installation
         ])
  in
  { mae_entry_id = Printf.sprintf "fork:%s:%s" keeper row.kfr_fork_id
  ; mae_source = Mas_fork_walk
  ; mae_severity = severity_of_fork_result row.kfr_result
  ; mae_observed_at = observed_at
  ; mae_keeper = Some keeper
  ; mae_title
  ; mae_detail_code = row.kfr_result
  ; mae_correlation_id =
      (match row.kfr_task_id with Some _ as t -> t | None -> Some row.kfr_fork_id)
  ; mae_route_href = Some ("#/keepers/" ^ Uri.pct_encode keeper)
  ; mae_fields_json = Yojson.Safe.to_string fields
  }

let log_entry_of_ring (e : Log.Ring.entry) : entry option =
  match Masc_domain.parse_iso8601_opt e.ts with
  | None -> None
  | Some observed_at ->
      let fields =
        `Assoc
          (List.filter_map Fun.id
             [ Some ("seq", `Int e.seq)
             ; Some ("module", `String e.module_name)
             ; Some ("level", `String (Log.level_to_string e.level))
             ; Some ("source", `String (Log.source_to_string e.source))
             ; Option.map (fun v -> ("keeper_name", `String v)) e.keeper_name
             ; Option.map (fun v -> ("turn_id", `Int v)) e.turn_id
             ; Some ("details", e.details)
             ])
      in
      let mae_title =
        if String.equal e.module_name "" then e.message
        else Printf.sprintf "[%s] %s" e.module_name e.message
      in
      Some
        { mae_entry_id = "log:" ^ string_of_int e.seq
        ; mae_source = Mas_system_log
        ; mae_severity = severity_of_log_level e.level
        ; mae_observed_at = observed_at
        ; mae_keeper = e.keeper_name
        ; mae_title
        ; mae_detail_code = None
        ; mae_correlation_id = None
        ; mae_route_href =
            Option.map (fun k -> "#/keepers/" ^ Uri.pct_encode k) e.keeper_name
        ; mae_fields_json = Yojson.Safe.to_string fields
        }

(* ------------------------------------------------------------------------- *)
(* Readers                                                                   *)
(* ------------------------------------------------------------------------- *)

let read_keeper_forks_summary ~(config : Workspace.config) ~keeper ~view ~limit :
    (keeper_fork_summary_view * bool, string) result =
  match Keeper_id.Keeper_name.of_string keeper with
  | Error _ -> Error ("invalid_keeper_name:" ^ keeper)
  | Ok name -> (
      match Keeper_fork_observation.read ~config ~name ~view ~before:None ~limit with
      | Error Keeper_fork_observation.Identity_changed ->
          Error ("identity_changed:" ^ keeper)
      | Error Keeper_fork_observation.Journal_unavailable ->
          Error ("journal_unavailable:" ^ keeper)
      | Ok json ->
          let outstanding = assoc_member "outstanding" json in
          let out_int key =
            Option.bind outstanding (opt_int key) |> Option.value ~default:0
          in
          let kfs_rows =
            opt_list "rows" json |> List.filter_map fork_row_of_json
          in
          let truncated = Option.is_some (opt_string "next_before" json) in
          Ok
            ( { kfs_keeper = keeper
              ; kfs_journal =
                  Option.value ~default:"absent" (opt_string "journal" json)
              ; kfs_occupied = out_int "occupied"
              ; kfs_waiting = out_int "waiting"
              ; kfs_awaiting_snapshot = out_int "awaiting_snapshot"
              ; kfs_awaiting_handoff = out_int "awaiting_handoff"
              ; kfs_held_destinations = out_int "held_destinations"
              ; kfs_total_outstanding = out_int "total"
              ; kfs_first_waiting_at = opt_float "first_waiting_at" json
              ; kfs_rows
              }
            , truncated ))

let read_keeper_forks_fleet ~(auth : authorized) ~keeper ~view ~limit_per_keeper
    : (fleet_forks_view, Gql_field_error.t) result =
  let keeper_filter = Option.bind keeper non_blank in
  let* reads_keeper, keeper_filter =
    require_keeper_scope ~auth ~keeper_filter
  in
  let* state =
    match auth.authz_state with
    | None ->
        Error (Gql_field_error.Failed "Authorization state is unavailable")
    | Some state -> Ok state
  in
  let* () =
    match keeper_filter with
    | Some name
      when not (can_operate_keeper_forks ~state ~caller:auth.caller name) ->
        Error
          (Gql_field_error.Forbidden
             "caller requires Operator_admin scope for Keeper forks")
    | Some _ | None -> Ok ()
  in
  let limit =
    Option.value ~default:12 limit_per_keeper |> max 1 |> min 50
  in
  let report_view =
    Option.value ~default:Kfv_recent view |> fork_report_view
  in
  let sampled_at = Time_compat.now () in
  let result =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_merged_activity.keeperForksFleet" (fun () ->
        match
          readable_keeper_names ~config:auth.config ~reads_keeper ~keeper_filter
        with
        | Error detail -> Error detail
        | Ok names ->
            let allowed_names, denied_names =
              List.partition
                (can_operate_keeper_forks ~state ~caller:auth.caller)
                names
            in
            let summaries, degraded =
              List.fold_left
                (fun (acc, bad) name ->
                  match
                    read_keeper_forks_summary ~config:auth.config ~keeper:name
                      ~view:report_view ~limit
                  with
                  | Ok (s, _truncated) -> (s :: acc, bad)
                  | Error reason -> (acc, reason :: bad))
                ([], []) allowed_names
            in
            let degraded =
              match denied_names with
              | [] -> List.rev degraded
              | _ :: _ -> "fork_walk:admin_required" :: List.rev degraded
            in
            let kff_keepers = List.rev summaries in
            let sum f = List.fold_left (fun acc s -> acc + f s) 0 kff_keepers in
            Ok
              { kff_sampled_at = sampled_at
              ; kff_total_occupied = sum (fun s -> s.kfs_occupied)
              ; kff_total_waiting =
                  sum (fun s -> s.kfs_waiting + s.kfs_awaiting_snapshot)
              ; kff_total_awaiting_handoff =
                  sum (fun s -> s.kfs_awaiting_handoff)
              ; kff_total_held_destinations =
                  sum (fun s -> s.kfs_held_destinations)
              ; kff_keepers
              ; kff_degraded_keepers = degraded
              })
  in
  match result with
  | Ok view -> Ok view
  | Error detail ->
      Error (Gql_field_error.Failed ("keeperForksFleet unavailable: " ^ detail))

let contains_case_insensitive ~needle haystack =
  let n = String.lowercase_ascii needle in
  let h = String.lowercase_ascii haystack in
  String_util.contains_substring h n

let matches_filters ~keeper_filter ~search_filter (e : entry) =
  let keeper_ok =
    match keeper_filter with
    | None -> true
    | Some k -> Option.equal String.equal e.mae_keeper (Some k)
  in
  let search_ok =
    match search_filter with
    | None -> true
    | Some q ->
        contains_case_insensitive ~needle:q e.mae_title
        || Option.fold ~none:false
             ~some:(contains_case_insensitive ~needle:q)
             e.mae_keeper
        || Option.fold ~none:false
             ~some:(contains_case_insensitive ~needle:q)
             e.mae_correlation_id
        || contains_case_insensitive ~needle:q e.mae_fields_json
  in
  keeper_ok && search_ok

let count_by_source entries =
  List.map
    (fun s ->
      let count =
        List.fold_left
          (fun acc e -> if e.mae_source = s then acc + 1 else acc)
          0 entries
      in
      { msc_source = s; msc_count = count })
    all_of_source

let read_merged_activity ~(auth : authorized) ~first ~after ~sources ~keeper
    ~search : (connection_view, Gql_field_error.t) result =
  let limit = Option.value ~default:80 first |> max 1 |> min 200 in
  let* cursor_opt =
    match after with
    | None -> Ok None
    | Some raw -> (
        match decode_cursor raw with
        | Ok c -> Ok (Some c)
        | Error msg -> Error (Gql_field_error.Failed msg))
  in
  let requested =
    match sources with
    | None | Some [] -> all_of_source
    | Some list -> list
  in
  let wants s = List.exists (fun x -> x = s) requested in
  let keeper_filter = Option.bind keeper non_blank in
  let search_filter = Option.bind search non_blank in
  let* reads_keeper, keeper_filter =
    require_keeper_scope ~auth ~keeper_filter
  in
  let collected =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_merged_activity.mergedActivityConnection" (fun () ->
        let degraded = ref [] in
        let add_degraded s = degraded := s :: !degraded in
        let entries = ref [] in
        let add_entries xs = entries := xs @ !entries in
        let keeper_names =
          match
            readable_keeper_names ~config:auth.config ~reads_keeper
              ~keeper_filter
          with
          | Ok names -> names
          | Error detail ->
              add_degraded ("keepers:" ^ detail);
              []
        in
        let need_traffic =
          wants Mas_connector || wants Mas_patchbay_addon
        in
        let need_hitl = wants Mas_hitl in
        let readers =
          if need_traffic || need_hitl then (
            let rs, notes =
              external_activity_readers ~auth ~keeper_names
            in
            List.iter add_degraded notes;
            rs)
          else []
        in
        let base_path = auth.config.base_path in
        if need_traffic && readers <> [] then (
          let webhooks =
            if wants Mas_patchbay_addon then External_activity.All
            else External_activity.Hidden
          in
          match
            External_activity.page_with_visibility
              ~webhooks ~base_path ~readers ~before:None
          with
          | Error External_activity.Unavailable ->
              add_degraded "external_activity:unavailable"
          | Error External_activity.Invalid_cursor ->
              add_degraded "external_activity:invalid_cursor"
          | Ok json ->
              if Option.is_some (opt_string "next" json) then
                add_degraded "external_activity:window_truncated";
              opt_list "entries" json
              |> List.filter_map activity_entry_of_json
              |> List.filter (fun e -> wants e.mae_source)
              |> add_entries);
        if need_hitl && readers <> [] then (
          match
            External_activity.settlements ~base_path ~readers ~before:None
          with
          | Error External_activity.Unavailable ->
              add_degraded "hitl_settlements:unavailable"
          | Error External_activity.Invalid_cursor ->
              add_degraded "hitl_settlements:invalid_cursor"
          | Ok json ->
              if Option.is_some (opt_string "next" json) then
                add_degraded "hitl_settlements:window_truncated";
              opt_list "entries" json
              |> List.filter_map settlement_entry_of_json
              |> add_entries);
        if wants Mas_fork_walk then (
          match auth.authz_state with
          | None -> add_degraded "fork_walk:authz_state_unavailable"
          | Some state ->
              let allowed_names, denied_names =
                List.partition
                  (can_operate_keeper_forks ~state ~caller:auth.caller)
                  keeper_names
              in
              (match denied_names with
               | [] -> ()
               | _ :: _ -> add_degraded "fork_walk:admin_required");
              let fork_truncated = ref false in
              List.iter
                (fun name ->
                  match
                    read_keeper_forks_summary ~config:auth.config ~keeper:name
                      ~view:Keeper_fork_report.Recent ~limit:20
                  with
                  | Error reason -> add_degraded ("fork_walk:" ^ reason)
                  | Ok (summary, truncated) ->
                      if truncated then fork_truncated := true;
                      summary.kfs_rows
                      |> List.map (fork_entry_of_row ~keeper:name)
                      |> add_entries)
                allowed_names;
              if !fork_truncated then add_degraded "fork_walk:window_truncated");
        if wants Mas_system_log then
          if can_admin auth.caller then
            let rows = Log.Ring.recent ~limit:201 () in
            let window =
              if List.length rows > 200 then (
                add_degraded "system_log:window_truncated";
                List.take 200 rows)
              else rows
            in
            window |> List.filter_map log_entry_of_ring |> add_entries
          else add_degraded "system_log:admin_required";
        let filtered =
          !entries
          |> List.filter (matches_filters ~keeper_filter ~search_filter)
          |> List.sort compare_entry_desc
        in
        let counts = count_by_source filtered in
        let after_cursor =
          match cursor_opt with
          | None -> filtered
          | Some c -> List.filter (is_after_cursor c) filtered
        in
        let page = List.take limit after_cursor in
        let has_next_page = List.length after_cursor > limit in
        let end_cursor =
          match List.rev page with
          | last :: _ -> Some (encode_cursor last)
          | [] -> None
        in
        { mc_generated_at = Time_compat.now ()
        ; mc_total_loaded = List.length filtered
        ; mc_edges =
            List.map
              (fun node -> { me_cursor = encode_cursor node; me_node = node })
              page
        ; mc_page_info =
            { mpi_has_next_page = has_next_page; mpi_end_cursor = end_cursor }
        ; mc_source_counts = counts
        ; mc_degraded_sources = List.rev !degraded
        })
  in
  Ok collected

(* ------------------------------------------------------------------------- *)
(* GraphQL schema definitions (polymorphic in 'ctx)                          *)
(* ------------------------------------------------------------------------- *)

let make_fields (type ctx)
    ~(authorize :
       ctx ->
       parent:string ->
       field:string ->
       (authorized, Gql_field_error.t) result) :
    (ctx, unit) Schema.field list =
  let source_values =
    List.map
      (fun v -> Schema.enum_value (source_name v) ~value:v)
      all_of_source
  in
  let source_typ =
    Schema.enum "MergedActivitySource" ~values:source_values
  in
  let source_arg =
    Arg.enum "MergedActivitySource" ~values:source_values
  in
  let severity_typ =
    Schema.enum "MergedActivitySeverity"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (severity_name v) ~value:v)
           all_of_severity)
  in
  let fork_view_arg =
    Arg.enum "KeeperForkView"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (fork_view_name v) ~value:v)
           all_of_fork_view)
  in
  let entry_typ =
    Schema.obj "MergedActivityEntry"
      ~fields:
        [ Schema.field "entryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_entry_id)
        ; Schema.field "source"
            ~typ:(Schema.non_null source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_source)
        ; Schema.field "severity"
            ~typ:(Schema.non_null severity_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_severity)
        ; Schema.field "observedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_observed_at)
        ; Schema.field "keeper"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_keeper)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_title)
        ; Schema.field "detailCode"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_detail_code)
        ; Schema.field "correlationId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_correlation_id)
        ; Schema.field "routeHref"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_route_href)
        ; Schema.field "fieldsJson"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : entry) -> e.mae_fields_json)
        ]
  in
  let edge_typ =
    Schema.obj "MergedActivityEdge"
      ~fields:
        [ Schema.field "cursor"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (edge : edge_view) -> edge.me_cursor)
        ; Schema.field "node"
            ~typ:(Schema.non_null entry_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (edge : edge_view) -> edge.me_node)
        ]
  in
  let page_info_typ =
    Schema.obj "MergedActivityPageInfo"
      ~fields:
        [ Schema.field "hasNextPage"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (pi : page_info_view) -> pi.mpi_has_next_page)
        ; Schema.field "endCursor"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (pi : page_info_view) -> pi.mpi_end_cursor)
        ]
  in
  let source_count_typ =
    Schema.obj "MergedActivitySourceCount"
      ~fields:
        [ Schema.field "source"
            ~typ:(Schema.non_null source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (sc : source_count_view) -> sc.msc_source)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (sc : source_count_view) -> sc.msc_count)
        ]
  in
  let connection_typ =
    Schema.obj "MergedActivityConnection"
      ~fields:
        [ Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection_view) -> c.mc_generated_at)
        ; Schema.field "totalLoaded"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection_view) -> c.mc_total_loaded)
        ; Schema.field "edges"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null edge_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection_view) -> c.mc_edges)
        ; Schema.field "pageInfo"
            ~typ:(Schema.non_null page_info_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection_view) -> c.mc_page_info)
        ; Schema.field "sourceCounts"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null source_count_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection_view) -> c.mc_source_counts)
        ; Schema.field "degradedSources"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : connection_view) -> c.mc_degraded_sources)
        ]
  in
  let fork_row_typ =
    Schema.obj "KeeperForkSummaryRow"
      ~fields:
        [ Schema.field "forkId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_fork_id)
        ; Schema.field "ticket"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_ticket)
        ; Schema.field "sequence"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_sequence)
        ; Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_kind)
        ; Schema.field "phase"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_phase)
        ; Schema.field "result"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_result)
        ; Schema.field "taskId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_task_id)
        ; Schema.field "installation"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_installation)
        ; Schema.field "held"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_held)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_created_at)
        ; Schema.field "settledAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_settled_at)
        ; Schema.field "joinedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_joined_at)
        ; Schema.field "claimCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : fork_row_view) -> r.kfr_claim_count)
        ]
  in
  let keeper_summary_typ =
    Schema.obj "KeeperForksKeeperSummary"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) -> s.kfs_keeper)
        ; Schema.field "journal"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) -> s.kfs_journal)
        ; Schema.field "occupied"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) -> s.kfs_occupied)
        ; Schema.field "waiting"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) -> s.kfs_waiting)
        ; Schema.field "awaitingSnapshot"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) ->
              s.kfs_awaiting_snapshot)
        ; Schema.field "awaitingHandoff"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) ->
              s.kfs_awaiting_handoff)
        ; Schema.field "heldDestinations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) ->
              s.kfs_held_destinations)
        ; Schema.field "totalOutstanding"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) ->
              s.kfs_total_outstanding)
        ; Schema.field "firstWaitingAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) ->
              s.kfs_first_waiting_at)
        ; Schema.field "rows"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null fork_row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : keeper_fork_summary_view) -> s.kfs_rows)
        ]
  in
  let fleet_typ =
    Schema.obj "KeeperForksFleetSnapshot"
      ~fields:
        [ Schema.field "sampledAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (f : fleet_forks_view) -> f.kff_sampled_at)
        ; Schema.field "totalOccupied"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : fleet_forks_view) -> f.kff_total_occupied)
        ; Schema.field "totalWaiting"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : fleet_forks_view) -> f.kff_total_waiting)
        ; Schema.field "totalAwaitingHandoff"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : fleet_forks_view) ->
              f.kff_total_awaiting_handoff)
        ; Schema.field "totalHeldDestinations"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (f : fleet_forks_view) ->
              f.kff_total_held_destinations)
        ; Schema.field "keepers"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null keeper_summary_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : fleet_forks_view) -> f.kff_keepers)
        ; Schema.field "degradedKeepers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : fleet_forks_view) -> f.kff_degraded_keepers)
        ]
  in
  [ Schema.io_field "mergedActivityConnection"
      ~typ:(Schema.non_null connection_typ)
      ~args:
        Arg.
          [ Arg.arg "after" ~typ:Arg.string
          ; Arg.arg "first" ~typ:Arg.int
          ; Arg.arg "keeper" ~typ:Arg.string
          ; Arg.arg "search" ~typ:Arg.string
          ; Arg.arg "sources" ~typ:(Arg.list (Arg.non_null source_arg))
          ]
      ~resolve:(fun info () after first keeper search sources ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"mergedActivityConnection"
        in
        read_merged_activity ~auth ~first ~after ~sources ~keeper ~search)
  ; Schema.io_field "keeperForksFleet"
      ~typ:(Schema.non_null fleet_typ)
      ~args:
        Arg.
          [ Arg.arg "keeper" ~typ:Arg.string
          ; Arg.arg "limitPerKeeper" ~typ:Arg.int
          ; Arg.arg "view" ~typ:fork_view_arg
          ]
      ~resolve:(fun info () keeper limit_per_keeper view ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"keeperForksFleet"
        in
        read_keeper_forks_fleet ~auth ~keeper ~view ~limit_per_keeper)
  ]
