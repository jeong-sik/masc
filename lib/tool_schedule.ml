(* Who is calling, as the dispatch boundary that built the context knows it.
   Every schedule action that names an actor stands on it: [owner=self] lists
   the caller's rows, create records the caller as both [requested_by] and
   [scheduled_by], update and cancel decide from it which rows the caller may
   change, and cancel records it as the canceller. No call argument names
   the actor: an argument is whatever the caller chose to write, and a Keeper
   that could write [human_operator] there could pass itself off as the
   operator. *)
type caller =
  | Operator_caller of string
  (* The operator surface: an HTTP route whose request presented an operator
     credential ([Server_auth.Operator_credential]), named by the actor that
     credential resolved to. It records [Human_operator] and may change any
     schedule. *)
  | Named_caller of string
  (* A Keeper turn's own name, or an MCP caller whose name the endpoint did
     not mint itself. It records [Automated_actor] and may cancel only the
     rows [owner=self] lists for it. *)
  | Unnamed_caller
  (* An MCP caller that gave no name and presented no credential naming one.
     The endpoint minted a placeholder for its session; the placeholder
     belongs to no one across sessions, so neither "my rows" nor "who
     scheduled this" can stand on it. *)

type context =
  { config : Workspace.config
  ; caller : caller
  ; stamp_keeper_wake_result_delivery :
      payload:Yojson.Safe.t -> (Yojson.Safe.t, string) result
  ; admit_keeper_wake_creation :
      Workspace.config ->
      keeper_name:string ->
      (unit ->
       (Schedule_domain.schedule_request, Schedule_service.service_error) result) ->
      (Schedule_domain.schedule_request, Schedule_service.service_error) result
  ; withdraw_queued_keeper_wakes :
      Workspace.config ->
      Schedule_domain.schedule_request ->
      Schedule_domain.cancellation ->
      (unit, Schedule_store.queued_wake_withdrawal_error) result
      (* Removes the wakes a schedule being cancelled already queued for its
         Keeper ([Keeper_schedule_cancel_withdrawal.run]). Passed in, like
         [admit_keeper_wake_creation], so this module keeps no static Keeper
         dependency. *)
  ; result_boundary : Tool_output.result_boundary
      (* Where a result goes next, and so the byte ceiling it must stay under
         to reach the reader whole. A Keeper turn passes the lane's own
         projection: the ceiling is 16 KiB, 32 KiB or 64 KiB by lane. Every
         other caller passes [Sent_to_client]. [masc_schedule_notes_list] cuts
         its page to this ceiling; a result above it is stored as a blob and
         read back page by page. *)
  }

open Result.Syntax

(* Why a call was refused. [Refusal] is one whose sentence is the whole
   answer. [Typed_refusal] names its [error_kind] and carries the facts a
   caller needs to act without a second read; see
   [Schedule_contract_values.refusal_kind] for what each kind asks of it.
   [Authorization_unread] judged nobody: the authorization records cannot be
   trusted. *)
type refusal =
  | Refusal of string
  | Policy_refusal of string
  | Authorization_unread of string
  | Typed_refusal of
      { kind : Schedule_contract_values.refusal_kind
      ; message : string
      ; facts : (string * Yojson.Safe.t) list
      }

let has_duplicate_field key = function
  | `Assoc fields ->
    let rec scan seen = function
      | [] -> false
      | (k, _) :: rest ->
        if String.equal k key
        then if seen then true else scan true rest
        else scan seen rest
    in
    scan false fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
;;

let refused refusal =
  let message = Keeper_access.refusal_to_string refusal in
  match refusal with
  | Keeper_access.Denied (_ : Keeper_access.denial) -> Policy_refusal message
  | Keeper_access.Unjudged (_ : Authz_zone.uncertain) -> Authorization_unread message
;;

let denied denial = refused (Keeper_access.Denied denial)

let judge_keeper_access ~caller ~scope ~allow_unregistered_for_admin ~keeper =
  Keeper_access.judge_named_keeper ~caller ~scope ~allow_unregistered_for_admin ~keeper
  |> Result.map_error refused
;;

let authorize_raw_keeper_name ~caller ~scope ~allow_unregistered_for_admin raw_keeper =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access ->
    judge_keeper_access
      ~caller
      ~scope
      ~allow_unregistered_for_admin
      ~keeper:raw_keeper
  | Runtime_account_access.Multi_account_zone _
  | Runtime_account_access.No_keeper_access ->
    (match Keeper_id.Keeper_name.of_string raw_keeper with
     | Error _ -> Error (denied Keeper_access.Denied_access)
     | Ok keeper_name ->
       judge_keeper_access
         ~caller
         ~scope
         ~allow_unregistered_for_admin
         ~keeper:(Keeper_id.Keeper_name.to_string keeper_name))
;;

let unverified_lane_installation ~installation_id detail =
  Policy_refusal
    (Printf.sprintf
       "cannot verify Keeper authorization for lane installation %s: %s"
       installation_id
       detail)
;;

let authorize_lane_visibility ~refusal ~access ~keeper_caller ~scope visibility =
  Lane_addon_visibility.require_visibility_for_caller ~access ~keeper_caller ~scope visibility
  |> Result.map_error (function
    | Lane_addon_operation.Authorization_unread detail -> Authorization_unread detail
    | Lane_addon_operation.Request_rejected detail
    | Lane_addon_operation.Policy_rejected detail
    | Lane_addon_operation.Runtime_failed detail -> Policy_refusal (refusal detail))
;;

(* A read must not wait for a container engine during a configuration pass.
   A change still waits until that pass has finished. *)
let installation_visibility (scope : Keeper_access_scope.t) =
  match scope with
  | Private_read -> Lane_addon_installation_keeper.installation_visibility_now
  | Private_mutate | Sandbox_or_stop | Operator_admin ->
    Lane_addon_installation_keeper.installation_visibility
;;

let authorize_lane_installation_keeper ~config ~caller ~scope ~installation_id =
  match installation_visibility scope ~config ~installation_id with
  | Error detail -> Error (unverified_lane_installation ~installation_id detail)
  | Ok None -> Ok ()
  | Ok (Some visibility) ->
    (* A Keeper's turn does not carry the operator's configuration authority.
       Linked people are judged by the current account behind their id. *)
    let access =
      match caller with
      | Keeper_access.Caller who -> (Lane_addon_visibility.reader_of_request who).access
      | Keeper_access.Person_keeper_turn keeper ->
        Lane_addon_sources.Keeper (Authz_types.Engine_name.to_string keeper)
      | Keeper_access.Operator_keeper_turn
      | Keeper_access.Unresolved_turn
      | Keeper_access.Slack_linked_person _ -> Lane_addon_sources.Unauthenticated
    in
    authorize_lane_visibility ~refusal:Fun.id ~access ~keeper_caller:caller ~scope visibility
;;

(* An act a schedule is given is judged as a direct masc_lane_act call of the
   same caller. [Server_schedule_consumers] asks again when the act is due, of
   the scheduler the row names, and can no longer see which credential that was:
   what a PAT may not do is refused here. A change keeps the scheduler of the
   row it changes ([stored]), so it asks for them too: what they may not do
   would fail at every run. An installation that nothing names yet is judged
   only when the act is due. *)
let authorize_lane_act_as ~config ~access ~keeper_caller ~stored ~installation_id =
  match
    Lane_addon_installation_keeper.installation_visibility ~config ~installation_id
  with
  | Error detail -> Error (unverified_lane_installation ~installation_id detail)
  | Ok None -> Ok ()
  | Ok (Some visibility) ->
    (* [refusal] words a decision. Records that could not be read decided
       nothing, so they are reported as they are. *)
    let may_act ~refusal ~access ~keeper_caller =
      authorize_lane_visibility
        ~refusal ~access ~keeper_caller ~scope:Keeper_access_scope.Private_mutate visibility
    in
    let* () = may_act ~refusal:Fun.id ~access ~keeper_caller in
    (match stored with
     | None -> Ok ()
     | Some (row : Schedule_domain.schedule_request) ->
       let access, keeper_caller = Schedule_lane_act.acts_as row.scheduled_by in
       may_act
         ~refusal:
           (Printf.sprintf
              "schedule %s acts as %s, who scheduled it and may not act on lane \
               installation %s: %s"
              row.schedule_id
              row.scheduled_by.id
              installation_id)
         ~access
         ~keeper_caller)
;;

let authorize_lane_act ctx ~keeper_caller ~stored ~installation_id =
  let access =
    match ctx.caller with
    | Operator_caller (_ : string) -> Lane_addon_sources.Operator_configuration
    | Named_caller name -> Lane_addon_sources.Keeper name
    | Unnamed_caller -> Lane_addon_sources.Unauthenticated
  in
  authorize_lane_act_as ~config:ctx.config ~access ~keeper_caller ~stored ~installation_id
;;

let authorize_schedule_row_keeper
      ~config
      ~caller
      ~scope
      ~allow_unregistered_for_admin
      (request : Schedule_domain.schedule_request)
  =
  match Schedule_payload_projection.wake_keeper_name_result request with
  | Error detail ->
    Error
      (Policy_refusal
         (Printf.sprintf
            "cannot verify Keeper authorization for schedule %s: %s"
            request.Schedule_domain.schedule_id
            detail))
  | Ok (Some raw_keeper) ->
    authorize_raw_keeper_name
      ~caller ~scope ~allow_unregistered_for_admin raw_keeper
  | Ok None ->
    (match Schedule_payload_projection.lane_act_installation_id_result request with
     | Error detail ->
       Error
         (Policy_refusal
            (Printf.sprintf
               "cannot verify Keeper authorization for schedule %s: %s"
               request.Schedule_domain.schedule_id
               detail))
     | Ok None -> Ok ()
     | Ok (Some installation_id) ->
       authorize_lane_installation_keeper ~config ~caller ~scope ~installation_id)
;;

(* A schedule is read by who reads the Keeper it wakes. Nobody reads a Keeper
   that is not registered, and an Admin session or an Operator Keeper's turn
   may make a schedule for one. Those two read its row, or nobody could find
   it again. *)
let authorize_schedule_read ~config ~caller request =
  authorize_schedule_row_keeper
    ~config
    ~caller
    ~scope:Keeper_access_scope.Private_read
    ~allow_unregistered_for_admin:true
    request
;;

(* For a caller that an HTTP door let in. No door does while nobody's access can
   be judged, so [false] is a refusal. *)
let schedule_readable_by ~config ~caller request =
  Result.is_ok (authorize_schedule_read ~config ~caller request)
;;

(* The schedules [caller] may read. A Keeper's own turn asks also while nobody's
   access can be judged. That is an error, the sentence that says why: the list
   without the rows would say that there are none. *)
let rec readable_schedules ~config ~caller = function
  | [] -> Ok []
  | (request : Schedule_domain.schedule_request) :: rest ->
    let* readable =
      match authorize_schedule_read ~config ~caller request with
      | Ok () -> Ok true
      | Error (Refusal (_ : string) | Policy_refusal (_ : string) | Typed_refusal _) -> Ok false
      | Error (Authorization_unread message) -> Error message
    in
    let* rest = readable_schedules ~config ~caller rest in
    Ok (if readable then request :: rest else rest)
;;

let plain result = Result.map_error (fun message -> Refusal message) result

let string_opt args key =
  match Json_util.get_string args key with
  | None -> None
  | Some value -> String_util.trim_nonempty value
;;

let required_string args key =
  match string_opt args key with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let optional_int args key = Json_util.get_int args key

(* The arguments this module reads to decide which rule applies -- which due
   input, which rows, which page, how many, when a row expires -- are read as
   what they declare. A key
   sent with another JSON type is refused, not taken as absent: taken as
   absent, it lets a different argument decide the call. A null is absent. *)
let strict_int args key =
  match Json_util.assoc_member_opt key args with
  | None | Some `Null -> Ok None
  | Some (`Int value) -> Ok (Some value)
  | Some (`Intlit literal) ->
    Error (Refusal (Printf.sprintf "%s %s does not fit an integer" key literal))
  | Some
      ( `Bool _ | `Float _ | `String _ | `Assoc _ | `List _ ) ->
    Error (Refusal (Printf.sprintf "%s must be an integer" key))
;;

let strict_number args key =
  match Json_util.assoc_member_opt key args with
  | None | Some `Null -> Ok None
  | Some (`Float value) -> Ok (Some value)
  | Some (`Int value) -> Ok (Some (Float.of_int value))
  | Some (`Intlit _ | `Bool _ | `String _ | `Assoc _ | `List _) ->
    Error (Refusal (Printf.sprintf "%s must be a number" key))
;;

(* A blank string is absent, as for every other string argument here: the
   TUI's creation form sends [due_at_iso = ""] when the operator fills in a
   recurrence instead. *)
let strict_string args key =
  match Json_util.assoc_member_opt key args with
  | None | Some `Null -> Ok None
  | Some (`String value) -> Ok (String_util.trim_nonempty value)
  | Some (`Int _ | `Intlit _ | `Float _ | `Bool _ | `Assoc _ | `List _) ->
    Error (Refusal (Printf.sprintf "%s must be a string" key))
;;

let argument_out_of_range ~field ~minimum ~maximum ~given =
  let range =
    match maximum with
    | None -> Printf.sprintf "at least %d" minimum
    | Some maximum -> Printf.sprintf "%d..%d" minimum maximum
  in
  Typed_refusal
    { kind = Schedule_contract_values.Refusal_argument_out_of_range
    ; message = Printf.sprintf "%s must be %s; got %d" field range given
    ; facts =
        [ "field", `String field
        ; "minimum", `Int minimum
        ; ( "maximum"
          , match maximum with
            | None -> `Null
            | Some maximum -> `Int maximum )
        ; "given", `Int given
        ]
    }
;;

let caller_name ctx ~instead =
  match ctx.caller with
  | Operator_caller name | Named_caller name -> Ok name
  | Unnamed_caller ->
    Error
      (Typed_refusal
         { kind = Schedule_contract_values.Refusal_caller_unidentified
         ; message =
             Printf.sprintf
               "this endpoint does not know who is calling: the call gave no \
                agent name and no credential that names one; %s"
               instead
         ; facts = []
         })
;;

let caller_actor ctx ~instead =
  let* id = caller_name ctx ~instead in
  let kind =
    match ctx.caller with
    | Operator_caller _ -> Schedule_domain.Human_operator
    | Named_caller _ | Unnamed_caller -> Schedule_domain.Automated_actor
  in
  Ok Schedule_domain.{ id; kind; display_name = None }
;;

let parse_due_at_iso8601 value =
  match Time_codec.parse_rfc3339_whole_seconds value with
  | Error Time_codec.Invalid_rfc3339 -> None
  | Ok timestamp -> Some timestamp
;;

(* A first occurrence may be explicit, delayed from dispatch, or chosen
   from a local date and a calendar rule. A Keeper reads the clock once, on its turn's
   first request; after a tool round it has no current time to add to, so
   "in 90 seconds" is the input it can give exactly. *)
type due_input =
  | Due_at of float
  | Due_in_sec of int
  | From_date of Schedule_domain.start_date

(* A wake is always later than the call that asks for it, so the smallest
   delay is one second. Zero or a negative delay is a past or present due
   time spelled as a delay. *)
let min_due_in_sec = 1

let due_input_names = [ "due_at_unix"; "due_at_iso"; "due_in_sec" ]
let start_date_key = "recurrence_start_date"

(* Read all supplied arguments once so conflicts can name both inputs. *)
let due_inputs_of_args args =
  let* from_unix =
    let* value = strict_number args "due_at_unix" in
    match value with
    | None -> Ok []
    | Some due_at -> Ok [ "due_at_unix", Due_at due_at ]
  in
  let* from_iso =
    let* value = strict_string args "due_at_iso" in
    match value with
    | None -> Ok []
    | Some iso ->
      (match parse_due_at_iso8601 iso with
       | Some due_at -> Ok [ "due_at_iso", Due_at due_at ]
       | None ->
         Error
           (Refusal
              "due_at_iso must be an RFC 3339 timestamp with Z or an explicit \
               offset such as +09:00"))
  in
  let* from_delay =
    let* value = strict_int args "due_in_sec" in
    match value with
    | None -> Ok []
    | Some delay when delay >= min_due_in_sec -> Ok [ "due_in_sec", Due_in_sec delay ]
    | Some delay ->
      Error
        (argument_out_of_range
           ~field:"due_in_sec"
           ~minimum:min_due_in_sec
           ~maximum:None
           ~given:delay)
  in
  let* from_date =
    match Json_util.assoc_member_opt start_date_key args with
    | None | Some `Null -> Ok []
    | Some (`String text) ->
      (match Schedule_domain.start_date text with
       | Some date -> Ok [ start_date_key, From_date date ]
       | None -> Error (Refusal (start_date_key ^ " must be a calendar date in YYYY-MM-DD")))
    | Some (`Int _ | `Intlit _ | `Float _ | `Bool _ | `Assoc _ | `List _) ->
      Error (Refusal (start_date_key ^ " must be a string"))
  in
  Ok (from_unix @ from_iso @ from_delay @ from_date)
;;

(* [dispatched_at] is the clock of this tool call, never [requested_at_unix]:
   a caller can set that one, and an old value would make a delay land in the
   past and a calendar recurrence compute a first due that was never asked
   for. *)
let resolve_due_at ~dispatched_at ~supplied_kind recurrence inputs =
  let calendar from_date =
    match Schedule_domain.first_due_after ?from_date ~now:dispatched_at recurrence with
    | Some due_at -> Ok due_at
    | None -> Error (Refusal "the calendar rule has no future occurrence in this time zone")
  in
  match inputs with
  | [ (_, Due_at due_at) ] -> Ok due_at
  | [ (_, Due_in_sec delay) ] -> Ok (dispatched_at +. Float.of_int delay)
  | [ (_, From_date date) ] ->
    (* Without a new rule an edit retains the rule under the store lock.
       Never compute the first run from a rule that could change there. *)
    (match supplied_kind, recurrence with
     | Some _, (Schedule_domain.Daily _ | Cron _) -> calendar (Some date)
     | None, (Daily _ | Cron _ | One_shot | Interval _) | Some _, (One_shot | Interval _) ->
       Error (Refusal (start_date_key ^ " requires an explicit daily or cron rule")))
  | [] ->
    (match recurrence with
     | Schedule_domain.Daily _ | Cron _ -> calendar None
     | One_shot | Interval _ ->
       Error
         (Typed_refusal
            { kind = Schedule_contract_values.Refusal_due_input_missing
            ; message =
                Printf.sprintf
                  "one of %s is required unless recurrence_kind is daily or cron"
                  (String.concat ", " due_input_names)
            ; facts = []
            }))
  | (_ :: _ :: _) as given ->
    let names = List.map fst given in
    Error
      (Typed_refusal
         { kind = Schedule_contract_values.Refusal_due_inputs_conflict
         ; message =
             Printf.sprintf
               "give exactly one of %s; this call gave %s"
               (String.concat ", " (due_input_names @ [ start_date_key ]))
               (String.concat " and " names)
         ; facts = [ "given", `List (List.map (fun name -> `String name) names) ]
         })
;;

(* [source] says who asked for the row, the fact [requested_by.kind] already
   carries, so it is read from the requester and never from the call. Read
   from an argument, a Keeper that omitted it was recorded as an operator
   request, and one that sent [operator_request] could pass its own schedule
   off as the operator's. An update keeps the creator as requester, so it
   keeps the creator's source. *)
let source_of_requester (requested_by : Schedule_domain.actor) =
  match requested_by.kind with
  | Schedule_domain.Human_operator -> Schedule_domain.Operator_request
  | Schedule_domain.Automated_actor -> Schedule_domain.Automated_request
  | Schedule_domain.System -> Schedule_domain.System_request
;;

let status_of_arg args =
  let* raw = strict_string args "status" in
  match raw with
  | None -> Ok None
  | Some raw ->
    (match Schedule_contract_values.status_selector_of_string raw with
     | Ok selector -> Ok (Some selector)
     | Error error ->
       Error (Refusal (Schedule_contract_values.decode_error_to_string error)))
;;

(* [Status_active] is every status [Schedule_domain.is_terminal] does not
   call terminal, read from there so the listing and the domain cannot
   disagree about which rows are still live. *)
let status_selected
      (selector : Schedule_contract_values.status_selector option)
      (request : Schedule_domain.schedule_request)
  =
  match selector with
  | None -> true
  | Some (Schedule_contract_values.Status_exact expected) -> request.status = expected
  | Some Schedule_contract_values.Status_active ->
    not (Schedule_domain.is_terminal request.status)
;;

let required_int args key =
  match optional_int args key with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let validate_recurrence_arg recurrence = Schedule_domain.validate_recurrence recurrence

let recurrence_of_arg args =
  let* recurrence_kind =
    match string_opt args "recurrence_kind" with
    | None -> Ok Schedule_contract_values.One_shot
    | Some wire_value ->
      (match Schedule_contract_values.recurrence_kind_of_string wire_value with
       | Ok recurrence_kind -> Ok recurrence_kind
       | Error error ->
         Error (Schedule_contract_values.decode_error_to_string error))
  in
  match recurrence_kind with
  | Schedule_contract_values.One_shot ->
    validate_recurrence_arg Schedule_domain.One_shot
  | Schedule_contract_values.Interval ->
    let* interval_sec = required_int args "recurrence_interval_sec" in
    validate_recurrence_arg (Schedule_domain.Interval { interval_sec })
  | Schedule_contract_values.Daily ->
    let* hour = required_int args "recurrence_hour" in
    let* minute = required_int args "recurrence_minute" in
    let second =
      (* DET-OK: missing seconds means the explicit daily schedule default at
         the API boundary, not provider/model-derived guessing. *)
      match optional_int args "recurrence_second" with
      | None -> 0
      | Some second -> second
    in
    let* timezone = required_string args "recurrence_timezone" in
    validate_recurrence_arg (Schedule_domain.Daily { hour; minute; second; timezone })
  | Schedule_contract_values.Cron ->
    let* expression = required_string args "recurrence_cron" in
    let* timezone = required_string args "recurrence_timezone" in
    validate_recurrence_arg (Schedule_domain.Cron { expression; timezone })
;;

(* The kind the runtime stamps on every schedule it creates. Written as a
   match on the projection's closed variant rather than as a constant: a
   second kind added there stops the build here, which is where the decision
   about what this tool asks a caller for belongs. *)
let stamped_kind : Schedule_payload_projection.known_kind -> string = function
  | Schedule_payload_projection.Keeper_wake -> Schedule_supported_kinds.keeper_wake
  | Schedule_payload_projection.Lane_act -> Schedule_supported_kinds.lane_act
;;

(* Each kind has its own tools, and a tool takes its kind's fields directly.
   Two earlier shapes failed on the caller's side. An envelope of kind, schema
   version and body had two thirds of its calls rejected on shape. One tool
   that took the fields of either kind then offered every caller both sets.
   In two episodes (2026-10-30..11-01 and 2026-11-20..22) callers filled the set
   they did not need with placeholders and the one-of rule refused them in
   chains of up to 29 calls. Calls that carried the Lane set alone were
   accepted: the 93 Lane actions Keepers stored all named an installation
   that was not declared, such as "tmp" and "x" (RFC operator-quiz §4.7). [result_delivery] is absent on purpose: it
   is stamped from the creating turn's continuation and a supplied one is not
   honoured. *)
let keeper_wake_payload_from_args ?judged_keeper args =
  let* keeper_name =
    match judged_keeper with
    | Some k -> Ok (Keeper_id.Keeper_name.to_string k)
    | None ->
      (match Json_util.assoc_member_opt "keeper_name" args with
       | Some (`String raw) ->
         Keeper_id.Keeper_name.of_string raw
         |> Result.map Keeper_id.Keeper_name.to_string
         |> Result.map_error (fun detail ->
           Printf.sprintf "keeper_name is invalid (%s)" detail)
       | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
         Error "keeper_name must be a string"
       | None | Some `Null -> Error "keeper_name is required")
  in
  let* message = required_string args "message" in
  let* watch =
    match
      string_opt args Schedule_run_watch.watch_field
      , string_opt args Schedule_checks_watch.watch_field
    with
    | None, None -> Ok []
    | Some url, None ->
      Schedule_run_watch.target_of_run_url url
      |> Result.map (fun target ->
        [ Schedule_run_watch.watch_field, Schedule_run_watch.target_to_yojson target ])
      |> Result.map_error (fun detail -> Schedule_run_watch.watch_field ^ ": " ^ detail)
    | None, Some url ->
      Schedule_checks_watch.target_of_commit_url url
      |> Result.map (fun target ->
        [ Schedule_checks_watch.watch_field, Schedule_checks_watch.target_to_yojson target ])
      |> Result.map_error (fun detail -> Schedule_checks_watch.watch_field ^ ": " ^ detail)
    | Some _, Some _ ->
      Error
        (Printf.sprintf
           "give %s for one run or %s for the checks of a commit, not both"
           Schedule_run_watch.watch_field
           Schedule_checks_watch.watch_field)
  in
  let optional name = function
    | None -> []
    | Some value -> [ name, `String value ]
  in
  let body =
    [ "keeper_name", `String keeper_name; "message", `String message ]
    @ optional "title" (string_opt args "title")
    @ optional "urgency" (string_opt args "urgency")
    @ optional "delivery" (string_opt args "delivery")
    @ watch
  in
  Ok
    (`Assoc
      [ "kind", `String (stamped_kind Schedule_payload_projection.Keeper_wake)
      ; "body", `Assoc body
      ])
;;

let lane_act_payload_from_args args =
  let* installation_id = required_string args "installation_id" in
  let* action =
    match Json_util.assoc_member_opt "action" args with
    | Some (`Assoc _ as action) -> Ok action
    | Some _ | None -> Error "action is required as an object"
  in
  Ok
    (`Assoc
      [ "kind", `String (stamped_kind Schedule_payload_projection.Lane_act)
      ; "body", `Assoc [ "installation_id", `String installation_id; "action", action ]
      ])
;;

let payload_from_args ?judged_keeper ~kind args =
  match kind with
  | Schedule_payload_projection.Keeper_wake ->
    keeper_wake_payload_from_args ?judged_keeper args
  | Schedule_payload_projection.Lane_act -> lane_act_payload_from_args args
;;

(* [schedule_payload_unsupported_total] is no longer counted here. The label
   was phase=creation, and this tool stamps the kind, so an unsupported kind
   cannot arrive through it any more. The dispatch-phase producer in
   [Server_schedule_consumers] is what still meets one, on a row stored before
   a kind was retired. *)
let validate_known_payload_request ~payload =
  match
    Schedule_payload_projection.validate_request_payload_for_creation_detailed
      ~payload
  with
  | Ok () -> Ok ()
  | Error rejection ->
    Error (Schedule_payload_projection.creation_rejection_message rejection)
;;

(* A watch moves one due time to the moment its run, or the checks of its
   commit, complete. A recurring schedule gets a new due time after every
   occurrence, so the watch would speak for the first occurrence only. The
   watch is the run's or the commit's, never both. *)
let validate_watch_recurrence ~payload ~recurrence =
  let* watch_field =
    match
      Schedule_run_watch.watch_of_payload payload, Schedule_checks_watch.watch_of_payload payload
    with
    | Error detail, _ | _, Error detail -> Error detail
    | Ok None, Ok None -> Ok None
    | Ok (Some _), Ok None -> Ok (Some Schedule_run_watch.watch_field)
    | Ok None, Ok (Some _) -> Ok (Some Schedule_checks_watch.watch_field)
    | Ok (Some _), Ok (Some _) ->
      Error
        (Printf.sprintf
           "give %s or %s, not both"
           Schedule_run_watch.watch_field
           Schedule_checks_watch.watch_field)
  in
  match watch_field, recurrence with
  | None, _ -> Ok None
  | Some _, Schedule_domain.One_shot -> Ok watch_field
  | ( Some field
    , (Schedule_domain.Interval _ | Schedule_domain.Daily _ | Schedule_domain.Cron _) ) ->
    Error
      (field
       ^ " needs recurrence_kind one_shot: a recurring schedule would wait only before its \
          first occurrence")
;;

(* The server reads the run with its own GitHub account. Without one, the next
   pass would give the watch up and wake the Keeper at once, right after the
   call that asked to wait. An account taken away later still ends the watch
   that way. *)
let github_watch_admission config =
  (Atomic.get Workspace_hooks.schedule_github_reader_fn) config
;;

let validate_watch_reader ctx ~watch =
  match watch with
  | None -> Ok ()
  | Some field ->
    github_watch_admission ctx.config
    |> Result.map_error (fun reason ->
      Printf.sprintf
        "%s: the server cannot read GitHub runs (%s). Leave %s out: the wake then comes at \
         the due time, and you check GitHub yourself."
        field
        reason
        field)
;;

(* A receipt is keyed by its schedule's receipt key. A recurring schedule would
   write every occurrence's receipt under the same call id. *)
let validate_receipt_recurrence ~payload ~recurrence =
  let* delivery = Schedule_payload_projection.delivery_of_payload payload in
  match delivery, recurrence with
  | Schedule_supported_kinds.Keeper_wake_to_queue, _
  | Schedule_supported_kinds.Keeper_wake_to_patchbay, _
  | Schedule_supported_kinds.Keeper_wake_to_receipt, Schedule_domain.One_shot -> Ok ()
  | ( Schedule_supported_kinds.Keeper_wake_to_receipt
    , (Schedule_domain.Interval _ | Schedule_domain.Daily _ | Schedule_domain.Cron _) ) ->
    Error
      "delivery receipt needs recurrence_kind one_shot: the receipt is keyed by one \
       schedule"
;;

(* The key an edit gives a receipt delivery; [handle_write] gives a new
   schedule a fresh one itself. An edit keeps the stored row's key, so a wait
   recorded under it goes on. The store edits only a row that is [Scheduled]
   or [Due] ([Schedule_domain.modify_allowed]) and refuses one that has
   started or ended, so an edit is always of the occurrence the key names. A
   stored queue delivery holds no key, and an edit that makes it a receipt
   gets a fresh one. The projection leaves the key out of a queue delivery. *)
let receipt_key_for_stored_row (request : Schedule_domain.schedule_request) =
  match
    Schedule_payload_projection.route_of_payload
      (Schedule_domain.payload_to_yojson request.payload)
  with
  | Ok (Schedule_payload_projection.Receipt_route key) -> Ok key
  | Ok (Schedule_payload_projection.Queue_route | Schedule_payload_projection.Patchbay_route) ->
    Ok (Schedule_supported_kinds.fresh_receipt_key ())
  | Error detail ->
    Error
      (Printf.sprintf
         "stored schedule %s has a delivery this server cannot read (%s); cancel it \
          and create it again"
         request.schedule_id
         detail)
;;

(* A keeper_wake schedule whose target has no durable metadata can never be
   settled: dispatch rejects the due occurrence terminally as owner-absent
   and the schedule fails (#26092). Reject at creation unless the caller
   explicitly schedules for a keeper that will be registered later. The
   registry lookup arrives via [Workspace_hooks] so this tool module keeps no
   static keeper dependency. *)
let allow_unregistered_keeper_of_args args =
  match Json_util.assoc_member_opt "allow_unregistered_keeper" args with
  | None | Some `Null -> Ok false
  | Some (`Bool value) -> Ok value
  | Some _ -> Error "allow_unregistered_keeper must be a boolean"
;;

let validate_keeper_wake_target ctx ~keeper_wake_target args =
  match keeper_wake_target with
  | None -> Ok ()
  | Some keeper_name ->
    let* allow_unregistered = allow_unregistered_keeper_of_args args in
    if allow_unregistered
    then Ok ()
    else (
      match
        (Atomic.get Workspace_hooks.schedule_wake_target_registered_fn)
          ctx.config
          keeper_name
      with
      | Ok true -> Ok ()
      | Ok false ->
        Error
          (Printf.sprintf
             "schedule target keeper '%s' has no durable metadata; register the \
              keeper first or pass allow_unregistered_keeper=true to schedule for \
              a keeper that will be created later"
             keeper_name)
      | Error detail ->
        Error
          (Printf.sprintf
             "schedule target keeper '%s' metadata read failed: %s"
             keeper_name
             detail))
;;

(* A wake record's [detail] is the receipt dispatch wrote when it accepted the
   occurrence; nothing rewrites it afterwards, so its [occurrence_status] says
   [awaiting_ack] for as long as the record exists (#36054). The tool names it
   [dispatch_receipt] so a reader does not take it for the present state. *)
let wake_dispatch_json (wake : Schedule_domain.wake_record) =
  match Schedule_domain.wake_record_to_yojson wake with
  | `Assoc fields ->
    `Assoc
      (List.remove_assoc "detail" fields
       @ [ ( "dispatch_receipt"
           , match wake.detail with
             | None -> `Null
             | Some detail -> detail )
         ])
  | other -> other
;;

(* [masc_schedule_get]'s [last_wake]: the dispatch receipt and, next to it,
   what the target Keeper's reaction ledger shows now. *)
let last_wake_json
  ((wake : Schedule_domain.wake_record), consumption)
  =
  match wake_dispatch_json wake with
  | `Assoc fields ->
    `Assoc
      (fields
       @ [ "current_consumption", Schedule_occurrence_consumption.to_yojson consumption ])
  | other -> other
;;

let schedule_request_json ?last_wake (request : Schedule_domain.schedule_request) =
  let next_due_at =
    match request.status with
    | Schedule_domain.Scheduled | Schedule_domain.Due -> Some request.due_at
    | Schedule_domain.Running
    | Schedule_domain.Succeeded
    | Schedule_domain.Failed
    | Schedule_domain.Cancelled
    | Schedule_domain.Expired ->
      None
  in
  let payload_target, payload_summary =
    Schedule_payload_projection.target_summary request
  in
  match Schedule_domain.schedule_request_to_yojson request with
  | `Assoc fields ->
    let fields = List.map (function
      | "payload", payload -> "payload", Schedule_payload_projection.public_payload_json payload
      | field -> field) fields in
    `Assoc
      (fields
       @ [ ( "due_at_iso"
           , `String (Masc_domain.iso8601_of_unix_seconds request.due_at) )
         ; ( "next_due_at"
           , match next_due_at with
             | None -> `Null
             | Some ts -> `Float ts )
         ; ( "next_due_at_iso"
           , match next_due_at with
             | None -> `Null
             | Some ts -> `String (Masc_domain.iso8601_of_unix_seconds ts) )
         ; ( "requested_at_iso"
           , `String (Masc_domain.iso8601_of_unix_seconds request.requested_at) )
           (* [Schedule_domain.schedule_request_to_yojson] already emits the
              structured "recurrence" in [fields] above. Appending it a second
              time here produced an object with the key twice: readers that
              take the first binding and readers that take the last read
              different values from one result, and the checkpoint encoder --
              which rejects duplicate keys outright -- failed the whole turn
              at [message[_].content[_].json], after the tool had already run.
              One keeper lost 12 consecutive turns to that on 2026-08-29.
              The flattened pair below stays for the readers that use it. *)
         ; ( "recurrence_kind"
           , `String (Schedule_domain.recurrence_kind_to_string request.recurrence) )
         ; ( "recurrence_summary"
           , `String (Schedule_domain.recurrence_summary request.recurrence) )
         ; "payload_digest", `String (Schedule_domain.payload_digest request.payload)
         ; ( "payload_kind"
           , match Schedule_payload_projection.kind request with
             | None -> `Null
             | Some kind -> `String kind )
         ; ( "payload_support"
           , `String
               (request
                |> Schedule_payload_projection.support_status
                |> Schedule_payload_projection.support_status_to_string) )
         ; ( "payload_dispatch_tool"
             (* Display getter: non-logging result variant (see
                server_dashboard_http_runtime_info). Avoids a per-read WARN on
                terminal unsupported-kind rows. *)
           , match Schedule_payload_projection.dispatch_tool_for_request_result request with
             | Ok tool_name -> `String tool_name
             | Error _ -> `Null )
         ; ( "payload_target"
           , match payload_target with
             | None -> `Null
             | Some target -> `String target )
         ; ( "payload_summary"
           , match payload_summary with
             | None -> `Null
             | Some summary -> `String summary )
         ; ( "last_wake"
           , match last_wake with
             | None -> `Null
             | Some last_wake -> last_wake_json last_wake )
         ])
  | other -> other
;;

let ok ~tool_name ~start_time data =
  Tool_result.make_ok ~tool_name ~start_time ~data ()
;;

let workflow_error ?effect_disposition ~tool_name ~start_time message =
  Tool_result.make_err
    ?effect_disposition
    ~tool_name
    ~class_:Tool_result.Workflow_rejection
    ~start_time
    ~data:(Tool_args.error_assoc [ "message", `String message ])
    message
;;

let runtime_error ~tool_name ~start_time message =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Runtime_failure
    ~start_time
    ~data:(Tool_args.error_assoc [ "message", `String message ])
    message
;;

let refused_before_effect ~tool_name ~start_time ~class_ message =
  Tool_result.make_err
    ~tool_name
    ~class_
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~start_time
    ~data:(Tool_args.error_assoc [ "message", `String message ])
    message
;;

let refusal_result ?effect_disposition ~tool_name ~start_time = function
  | Refusal message -> workflow_error ?effect_disposition ~tool_name ~start_time message
  | Policy_refusal message ->
    refused_before_effect ~tool_name ~start_time ~class_:Tool_result.Policy_rejection message
  | Authorization_unread message ->
    refused_before_effect ~tool_name ~start_time ~class_:Tool_result.Runtime_failure message
  | Typed_refusal { kind; message; facts } ->
    Tool_result.make_err
      ?effect_disposition
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      ~data:
        (Tool_args.error_assoc
           (("message", `String message)
            :: ( "error_kind"
               , `String (Schedule_contract_values.refusal_kind_to_string kind) )
            :: facts))
      message
;;

let schedule_read_runtime_error ~tool_name ~start_time err =
  runtime_error
    ~tool_name
    ~start_time
    ("schedule store read failed: " ^ Schedule_store.read_error_to_string err)
;;

let iso_json timestamp = `String (Masc_domain.iso8601_of_unix_seconds timestamp)

;;

(* A listing row answers "which schedule is this and where does it stand".
   The request itself -- payload, delivery route, actors, structured
   recurrence -- is masc_schedule_get's; a row that carried it made one
   fleet listing 140 KB. *)
let schedule_summary_json state (request : Schedule_domain.schedule_request) =
  let last_wake =
    Schedule_store.last_wake_for_schedule_instance
      state
      ~schedule_instance_id:request.schedule_instance_id
      ~schedule_id:request.schedule_id
  in
  let _, summary = Schedule_payload_projection.target_summary request in
  `Assoc
    [ "schedule_id", `String request.schedule_id
    ; "status", `String (Schedule_domain.schedule_status_to_string request.status)
    ; "due_at_iso", iso_json request.due_at
    ; ( "recurrence_summary"
      , `String (Schedule_domain.recurrence_summary request.recurrence) )
    ; ( "wake_target"
      , Json_encode.string_opt (Schedule_payload_projection.wake_keeper_name request) )
    ; "scheduled_by", `String request.scheduled_by.id
    ; "summary", Json_encode.string_opt summary
    ; ( "last_wake_status"
      , match last_wake with
        | None -> `Null
        | Some wake ->
          `String (Schedule_domain.wake_status_to_string wake.Schedule_domain.status) )
    ]
;;

(* A schedule tool reads schedule_id whole: a row is found by exactly the id
   given and never by the beginning of one. When the caller has found no row
   under the id it gave, the ledger still knows which ids begin with it. Those
   are said, not chosen: a caller-chosen id can be the beginning of another
   whole id, so the sentence leaves it to the caller whether the one id that
   begins with the given id is the schedule it meant. Call this only after the
   exact lookup found nothing. *)
let id_begins_others_refusal ~config ~caller state ~schedule_id =
  match
    let* schedules = readable_schedules ~config ~caller state.Schedule_store.schedules in
    Ok
      (Schedule_store.schedules_beginning_with
         { state with Schedule_store.schedules }
         ~prefix:schedule_id)
  with
  | Error message -> Some (Authorization_unread message)
  | Ok Schedule_store.Begins_no_schedule -> None
  | Ok (Schedule_store.Begins_one_schedule request) ->
    Some
      (Typed_refusal
         { kind = Schedule_contract_values.Refusal_schedule_id_begins_another
         ; message =
             Printf.sprintf
               "no schedule in the ledger has the id %s. The ledger drops the \
                row of a finished schedule and keeps its notes. One \
                schedule's id begins with %s: %s. If %s is the schedule you \
                meant, send %s as schedule_id."
               schedule_id
               schedule_id
               request.Schedule_domain.schedule_id
               request.Schedule_domain.schedule_id
               request.Schedule_domain.schedule_id
         ; facts =
             [ "given", `String schedule_id
             ; "schedule_id", `String request.Schedule_domain.schedule_id
             ; "schedule", schedule_summary_json state request
             ]
         })
  | Ok Schedule_store.Begins_several_schedules ->
    Some
      (Refusal
         (Printf.sprintf
            "no schedule in the ledger has the id %s. The ledger drops the row \
             of a finished schedule and keeps its notes. More than one \
             schedule's id begins with %s, so it names no single schedule. \
             masc_schedule_list returns whole ids."
            schedule_id
            schedule_id))
;;

let absent_schedule_refusal ~config ~caller state ~schedule_id =
  match id_begins_others_refusal ~config ~caller state ~schedule_id with
  | Some refusal -> refusal
  | None ->
    Refusal
      (Printf.sprintf
         "no schedule in the ledger has the id %s, and no id there begins with \
          it. The ledger drops the row of a finished schedule, and \
          masc_schedule_notes_list refuses ids without a row because \
          wake-target authorization requires the schedule row. \
          masc_schedule_list returns the ids you may read now."
         schedule_id)
;;

let queued_wake_withdrawal_json failure =
  let phase initial = function
    | Schedule_store.Before_withdrawal -> initial
    | Schedule_store.After_withdrawal -> "verify"
  in
  let keeper keeper_name = [ "keeper_name", `String keeper_name ] in
  let directory name = [ "directory_entry", `String name ] in
  let stage, reason, location =
    match failure with
    | Schedule_store.Discovery_unavailable { check; directory_entry; detail = _ } ->
      phase "discover" check, "discovery_unavailable",
      (match directory_entry with None -> [] | Some name -> directory name)
    | Schedule_store.Invalid_keeper_directory { check; directory_entry; detail = _ } ->
      phase "discover" check, "invalid_keeper_directory", directory directory_entry
    | Schedule_store.Keeper_queue_unreadable { check; keeper_name; detail = _ } ->
      phase "inspect" check, "queue_unreadable", keeper keeper_name
    | Schedule_store.Keeper_transfer_pending { check; keeper_name } ->
      phase "inspect" check, "transfer_pending", keeper keeper_name
    | Schedule_store.Keeper_withdrawal_failed { keeper_name; detail = _ } ->
      "withdraw", "withdrawal_failed", keeper keeper_name
    | Schedule_store.Keeper_wake_still_pending { keeper_name } ->
      "verify", "wake_still_pending", keeper keeper_name
  in
  `Assoc (("stage", `String stage) :: ("reason", `String reason) :: location)
;;

(* Keep actionable schedule and Keeper queue facts in structured refusals.
   Match each error explicitly so new errors have a deliberate wire mapping. *)
let refusal_of_service_error ?on_duplicate (err : Schedule_service.service_error) =
  let message = Schedule_service.service_error_to_string err in
  let typed kind facts = Typed_refusal { kind; message; facts } in
  match err with
  | Schedule_service.Due_already_past { due_at; now } ->
    typed
      Schedule_contract_values.Refusal_due_already_past
      [ "due_at_iso", iso_json due_at; "now_iso", iso_json now ]
  | Schedule_service.Store_error
      (Schedule_store.Changed_due_already_past
        { schedule_id; stored_due_at; due_at; now }) ->
    typed
      Schedule_contract_values.Refusal_due_already_past
      [ "schedule_id", `String schedule_id
      ; "due_at_iso", iso_json due_at
      ; "stored_due_at_iso", iso_json stored_due_at
      ; "now_iso", iso_json now
      ]
  | Schedule_service.Store_error
      (Schedule_store.Interval_below_runner_tick
        { schedule_id; below = { interval_sec; runner_tick_sec; minimum_interval_sec } }) ->
    typed
      Schedule_contract_values.Refusal_argument_out_of_range
      [ "field", `String "recurrence_interval_sec"
      ; "minimum", `Int (int_of_float (Float.ceil minimum_interval_sec))
      ; "maximum", `Null
      ; "given", `Int interval_sec
      ; "schedule_id", `String schedule_id
      ; "runner_tick_sec", `Float runner_tick_sec
      ]
  | Schedule_service.Store_error
      (Schedule_store.Expiry_before_reachable_due
        { schedule_id
        ; expiry = { due_at; expires_at; runner_tick_sec; minimum_expires_at }
        }) ->
    typed
      Schedule_contract_values.Refusal_argument_out_of_range
      [ "field", `String "expires_at_unix"
      ; "schedule_id", `String schedule_id
      ; "due_at_iso", iso_json due_at
      ; "expires_at_iso", iso_json expires_at
      ; "minimum_expires_at_iso", iso_json minimum_expires_at
      ; "runner_tick_sec", `Float runner_tick_sec
      ]
  | Schedule_service.Store_error
      (Schedule_store.Not_schedule_owner
        { schedule_id; caller; scheduled_by_id; wake_target }) ->
    typed Schedule_contract_values.Refusal_not_schedule_owner
      [ "schedule_id", `String schedule_id
      ; "caller", `String caller
      ; "scheduled_by_id", `String scheduled_by_id
      ; "wake_target", (match wake_target with None -> `Null | Some name -> `String name)
      ]
  | Schedule_service.Store_error
      (Schedule_store.Transition_refused { schedule_id; current; attempted; last_wake })
    ->
    typed
      Schedule_contract_values.Refusal_transition_refused
      [ "schedule_id", `String schedule_id
      ; "current_status", `String (Schedule_domain.schedule_status_to_string current)
      ; "attempted", `String (Schedule_store.attempted_transition_to_string attempted)
      ; ( "last_wake"
        , match last_wake with
          | None -> `Null
          | Some wake -> wake_dispatch_json wake )
      ]
  | Schedule_service.Store_error
      (Schedule_store.Occurrence_may_have_begun { schedule_id; due_at }) ->
    typed
      Schedule_contract_values.Refusal_transition_refused
      [ "schedule_id", `String schedule_id
      ; ( "current_status"
        , `String (Schedule_domain.schedule_status_to_string Schedule_domain.Due) )
      ; ( "attempted"
        , `String
            (Schedule_store.attempted_transition_to_string Schedule_store.Modify_schedule) )
      ; "due_at_iso", iso_json due_at
      ]
  | Schedule_service.Store_error
      (Schedule_store.Queued_wake_withdrawal_failed { schedule_id; failure }) ->
    typed Schedule_contract_values.Refusal_queued_wake_withdrawal_failed
      [ "schedule_id", `String schedule_id
      ; "withdrawal", queued_wake_withdrawal_json failure
      ]
  | Schedule_service.Store_error Schedule_store.Schedule_already_exists ->
    (match on_duplicate with None -> Refusal message | Some reconcile -> reconcile ())
  | Schedule_service.Store_error
      ( Schedule_store.Schedule_not_found
      | Schedule_store.Invalid_initial_status _
      | Schedule_store.Invalid_timing _
      | Schedule_store.Running_wake_absent _
      | Schedule_store.Running_wake_settled _
      | Schedule_store.Schedule_not_due_candidate
      | Schedule_store.Running_attempt_superseded _
      | Schedule_store.Running_attempt_unavailable _
      | Schedule_store.Stale_instance _
      | Schedule_store.Persistence_failed _
      | Schedule_store.Primary_ledger_unavailable _
      | Schedule_store.Corrupt_ledger _ )
  | Schedule_service.Invalid_request _
  | Schedule_service.Creation_rejected _ -> Refusal message
;;

(* The rows a named caller may change: the ones [owner=self] lists for it,
   a row it scheduled or a row that wakes it. The operator may change any
   row. *)
let caller_holds_row ~name (request : Schedule_domain.schedule_request) =
  String.equal request.scheduled_by.id name
  || (match Schedule_payload_projection.wake_keeper_name request with
      | Some keeper_name -> String.equal keeper_name name
      | None -> false)
;;

let not_schedule_owner ~schedule_id ~name ~scheduled_by_id ~wake_target =
  Typed_refusal
    { kind = Schedule_contract_values.Refusal_not_schedule_owner
    ; message =
        Printf.sprintf
          "schedule %s was scheduled by %s and would not wake %s; a caller \
           changes only the schedules it made or the ones that wake it"
          schedule_id
          scheduled_by_id
          name
    ; facts =
        [ "schedule_id", `String schedule_id
        ; "caller", `String name
        ; "scheduled_by_id", `String scheduled_by_id
        ; ( "wake_target"
          , match wake_target with
            | Some keeper_name -> `String keeper_name
            | None -> `Null )
        ]
    }
;;

(* Asked before update and cancel. It answers the stored row, so update can
   keep the row's actors. A row this read does not find is refused here with
   the id it was probably meant to be; the store still answers "not found"
   under its own lock when the row is deleted between this read and its write. *)
let authorize_row_change ~keeper_caller ~allow_unregistered_for_admin ctx ~schedule_id =
  let* _name =
    caller_name ctx ~instead:"only a named caller may change a schedule"
  in
  match Schedule_store.read_state_result ctx.config with
  | Error err ->
    Error
      (Refusal
         ("schedule store read failed: " ^ Schedule_store.read_error_to_string err))
  | Ok state ->
    (match Schedule_store.find_schedule state ~schedule_id with
     | None ->
       Error (absent_schedule_refusal ~config:ctx.config ~caller:keeper_caller state ~schedule_id)
     | Some request ->
       let* () =
         authorize_schedule_row_keeper
           ~config:ctx.config
           ~caller:keeper_caller
           ~scope:Keeper_access_scope.Private_mutate
           ~allow_unregistered_for_admin
           request
       in
       (match ctx.caller with
        | Operator_caller _ | Unnamed_caller -> Ok request
        | Named_caller name when caller_holds_row ~name request -> Ok request
        | Named_caller name ->
          Error
            (not_schedule_owner
               ~schedule_id
               ~name
               ~scheduled_by_id:request.scheduled_by.id
               ~wake_target:(Schedule_payload_projection.wake_keeper_name request))))
;;

(* An update replaces the whole definition, including whom it wakes, so the
   replacement has to be one the caller would hold too: a Keeper the row
   wakes cannot point it at another Keeper. The row keeps its actors; the
   update does not make the caller its scheduler. *)
let authorize_replacement ctx ~schedule_id ~(stored : Schedule_domain.schedule_request)
      ~keeper_wake_target
  =
  match ctx.caller with
  | Operator_caller _ | Unnamed_caller -> Ok ()
  | Named_caller name ->
    let wakes_caller =
      match keeper_wake_target with
      | Some keeper_name -> String.equal keeper_name name
      | None -> false
    in
    if String.equal stored.scheduled_by.id name || wakes_caller
    then Ok ()
    else
      Error
        (not_schedule_owner
           ~schedule_id
           ~name
           ~scheduled_by_id:stored.scheduled_by.id
           ~wake_target:keeper_wake_target)
;;

let mutation_authority ctx =
  let* name = caller_name ctx ~instead:"only a named caller may change a schedule" in
  match ctx.caller with
  | Operator_caller _ -> Ok Schedule_store.Operator_authority
  | Named_caller _ | Unnamed_caller ->
    Ok (Schedule_store.Named_authority
      { name; wake_keeper_name = Schedule_payload_projection.wake_keeper_name })
;;

(* TEL-OK: schedule tools return [Tool_result.t] through the shared
   [Tool_dispatch] paths; [Server_tool_metrics_recording] installs the canonical
   dispatch observer that records tool telemetry and metrics once for keeper and
   MCP calls. *)
type write_action =
  | Create_schedule
  | Update_schedule

(* What a write works on. A create names at most the id of the row it makes. An
   update names the id and holds the row it read under it. *)
type write_target =
  | New_row of { schedule_id : string option }
  | Stored_row of
      { schedule_id : string
      ; stored : Schedule_domain.schedule_request
      }

(* A duplicate may follow a lost reply, an edit or retention of notes
   after pruning. Read after the creation fence, with the same authorization
   as get. An id alone never entitles the caller to the stored payload. *)
let duplicate_schedule ~config ~keeper_caller ~(caller : Schedule_domain.actor)
    ~schedule_id ~payload =
  let owned_by_caller (actor : Schedule_domain.actor) =
    actor.kind = caller.kind && String.equal actor.id caller.id
  in
  let current =
    match Schedule_store.read_state_result config with
    | Error _ -> None
    | Ok state -> Schedule_store.find_schedule state ~schedule_id
  in
  let observation =
    match current with
    | Some request
      when owned_by_caller request.requested_by && owned_by_caller request.scheduled_by
           && schedule_readable_by ~config ~caller:keeper_caller request ->
      let existing =
        if Yojson.Safe.equal payload (Schedule_domain.payload_to_yojson request.payload)
        then [ "existing", schedule_request_json request ]
        else []
      in
      ("existing_instance_id", `String request.schedule_instance_id) :: existing
    | Some _ | None -> []
  in
  Typed_refusal
    { kind = Schedule_contract_values.Refusal_schedule_already_exists
    ; message = "Schedule ID already in use. Check the existing schedule before creating another."
    ; facts = ("schedule_id", `String schedule_id) :: observation
    }
;;

(* [written_in] is the Keeper turn that makes the call: its model wrote the
   arguments. A person's call and an agent session's have none. *)
let handle_write
      ?judged_keeper
      ~keeper_caller
      ?written_in
      ~action
      ~kind
      ~tool_name
      ~start_time
      ctx
      args
  =
  let dispatched_at = Tool_timing.started_at start_time in
  let result =
    let* () =
      match kind with
      | Schedule_payload_projection.Keeper_wake ->
        if has_duplicate_field "keeper_name" args
        then Error (Refusal "duplicate argument \"keeper_name\"")
        else if has_duplicate_field "allow_unregistered_keeper" args
        then Error (Refusal "duplicate argument \"allow_unregistered_keeper\"")
        else Ok ()
      | Schedule_payload_projection.Lane_act ->
        if has_duplicate_field "installation_id" args
        then Error (Refusal "duplicate argument \"installation_id\"")
        else Ok ()
    in
    let* payload = plain (payload_from_args ?judged_keeper ~kind args) in
    let* payload = plain (ctx.stamp_keeper_wake_result_delivery ~payload) in
    let* () = plain (validate_known_payload_request ~payload) in
    let* keeper_wake_target =
      plain (Schedule_payload_projection.creation_keeper_wake_target ~payload)
    in
    let* lane_act_installation_id =
      plain (Schedule_payload_projection.creation_lane_act_installation_id ~payload)
    in
    let* target =
      match action with
      | Create_schedule -> Ok (New_row { schedule_id = string_opt args "schedule_id" })
      | Update_schedule ->
        let* schedule_id = plain (required_string args "schedule_id") in
        let* stored =
          authorize_row_change
            ~keeper_caller
            ~allow_unregistered_for_admin:true
            ctx
            ~schedule_id
        in
        Ok (Stored_row { schedule_id; stored })
    in
    let* () =
      match action, kind, keeper_wake_target, lane_act_installation_id with
      | Update_schedule, Schedule_payload_projection.Keeper_wake, Some new_keeper, (Some _ | None) ->
        let* allow_unreg = plain (allow_unregistered_keeper_of_args args) in
        judge_keeper_access
          ~caller:keeper_caller
          ~scope:Keeper_access_scope.Private_mutate
          ~allow_unregistered_for_admin:allow_unreg
          ~keeper:new_keeper
      | ( (Create_schedule | Update_schedule)
        , Schedule_payload_projection.Lane_act
        , (Some _ | None)
        , Some installation_id ) ->
        let stored =
          match target with
          | New_row _ -> None
          | Stored_row { stored; _ } -> Some stored
        in
        authorize_lane_act ctx ~keeper_caller ~stored ~installation_id
      | Update_schedule, Schedule_payload_projection.Keeper_wake, None, (Some _ | None)
      | (Create_schedule | Update_schedule), Schedule_payload_projection.Lane_act, (Some _ | None), None
      | Create_schedule, Schedule_payload_projection.Keeper_wake, (Some _ | None), (Some _ | None) ->
        Ok ()
    in
    (* The validation above ran before the stored row was read, so it could not
       ask for the key. The key is stamped here and the projection insists on
       it when the wake is dispatched. *)
    let* payload =
      let* key =
        plain
          (match target with
           | New_row _ -> Ok (Schedule_supported_kinds.fresh_receipt_key ())
           | Stored_row { stored; _ } -> receipt_key_for_stored_row stored)
      in
      plain (Schedule_payload_projection.set_keeper_wake_receipt_key ~payload ~key)
    in
    let* supplied_kind = strict_string args "recurrence_kind" in
    let* recurrence =
      match target with
      | New_row _ -> plain (recurrence_of_arg args)
      | Stored_row { stored; _ } ->
        (match supplied_kind with
         | Some _ -> plain (recurrence_of_arg args)
         | None ->
           (* Without a kind the create parser answers one_shot, which would
              let a watch or a receipt through validation on a recurring row.
              The store keeps the stored recurrence either way. *)
           Ok stored.recurrence)
    in
    let* () = plain (validate_receipt_recurrence ~payload ~recurrence) in
    let* watch = plain (validate_watch_recurrence ~payload ~recurrence) in
    let* () = plain (validate_watch_reader ctx ~watch) in
    (* Attaching a watch depends on the recurrence that was just validated.
       A concurrent edit must not replace that row with a recurring schedule
       while Keep_timing/Keep_recurrence keeps its latest timing below. *)
    (* A receipt delivery keeps the key it was read with. A concurrent edit
       that switched the row to another delivery in between would otherwise
       have its key overwritten under a wait that already names it. *)
    let* delivery = plain (Schedule_payload_projection.delivery_of_payload payload) in
    let* expected_instance_id = match target with
      | New_row _ -> Ok None
      | Stored_row { stored; _ } ->
        let* observed = strict_string args "expected_schedule_instance_id" in
        (match observed, watch, delivery with
         | Some _, _, _ -> Ok observed
         | None, Some _, _ | None, None, Schedule_supported_kinds.Keeper_wake_to_receipt ->
           Ok (Some stored.schedule_instance_id)
         | None, None, (Schedule_supported_kinds.Keeper_wake_to_queue
                      | Schedule_supported_kinds.Keeper_wake_to_patchbay) -> Ok None)
    in
    let* requested_at =
      let* given = strict_number args "requested_at_unix" in
      (* NDT-OK: absent requested_at_unix means "schedule this from the tool
         dispatch boundary now"; replay/tests can pass requested_at_unix explicitly. *)
      match given with
      | None -> Ok dispatched_at
      | Some requested_at -> Ok requested_at
    in
    let* due_inputs = due_inputs_of_args args in
    let resolve () = resolve_due_at ~dispatched_at ~supplied_kind recurrence due_inputs in
    let* due_at, timing_update =
      match target, supplied_kind, due_inputs with
      | Stored_row { stored; _ }, None, [] ->
        (* The observed time validates the replacement definition; the
           mutation re-reads its current value under the ledger lock. *)
        Ok (stored.due_at, Schedule_store.Keep_timing)
      | Stored_row _, None, _ :: _ ->
        (* An explicit instant/delay does not use the observed recurrence or
           its timezone to compute due_at. Multiple inputs are refused by
           the resolver; only the recurrence is re-read at commit. *)
        let* due_at = resolve () in
        Ok (due_at, Schedule_store.Keep_recurrence)
      | New_row _, _, _ | Stored_row _, Some _, _ ->
        let* due_at = resolve () in
        Ok (due_at, Schedule_store.Replace_timing)
    in
    let* caller =
      caller_actor ctx
        ~instead:"call with an agent name or a credential that names one"
    in
    let* authority = mutation_authority ctx in
    let caller_as_creator () = Ok (caller, caller, payload) in
    let* requested_by, scheduled_by, payload =
      match target with
      | Stored_row { schedule_id; stored } ->
        let* () =
          authorize_replacement ctx ~schedule_id ~stored ~keeper_wake_target
        in
        (* The result of a wake goes back to the conversation that created
           it, the same way requested_by and scheduled_by stay the
           creator's. An edit from another surface (the TUI and dashboard
           stamp no channel) must not drop or reroute it. *)
        let* origin =
          Schedule_payload_projection.result_delivery stored
          |> Result.map_error (fun detail ->
            Refusal
              (Printf.sprintf
                 "stored schedule %s has a result_delivery this server cannot \
                  read (%s); cancel it and create it again"
                 schedule_id detail))
        in
        let* payload =
          plain
            (Schedule_payload_projection.set_keeper_wake_result_delivery
               ~payload ~channel:origin)
        in
        Ok (stored.requested_by, stored.scheduled_by, payload)
      | New_row _ -> caller_as_creator ()
    in
    let source = source_of_requester requested_by in
    let* expires_at = strict_number args "expires_at_unix" in
    let write_request () =
      let* () =
        validate_keeper_wake_target ctx ~keeper_wake_target args
        |> Result.map_error (fun detail ->
          Schedule_service.Creation_rejected detail)
      in
      (* [dispatched_at], not [requested_at]: a caller can set requested_at,
         and the question is whether the due time is already behind the
         clock this call runs on. *)
      (* The cadence the production runner loop sleeps on:
         [MASC_SCHEDULE_RUNNER_INTERVAL_SEC], which
         [Server_schedule_runner_policy.interval_sec_live] also reads. *)
      let runner_tick_sec = Env_config_runtime_services.ScheduleRunner.interval_sec_live () in
      let passes_per_run = Schedule_payload_projection.runner_passes_per_run kind in
      match target with
      | New_row { schedule_id } ->
        Schedule_service.create
          ctx.config ~now:dispatched_at ~runner_tick_sec ~passes_per_run ?schedule_id
          ~requested_at ?expires_at
          ?written_in ~requested_by ~scheduled_by ~due_at ~payload ~source ~recurrence ()
      | Stored_row { schedule_id; _ } ->
        Schedule_service.update
          ctx.config ~authority ~now:dispatched_at ~runner_tick_sec ~passes_per_run
          ~timing_update ?expected_instance_id
          ~may_have_begun:(Schedule_lane_act.may_have_begun ctx.config)
          ~schedule_id ~requested_at ?expires_at
          ?written_in ~requested_by ~scheduled_by ~due_at ~payload ~source ~recurrence ()
    in
    let written =
      match keeper_wake_target with
      | None -> write_request ()
      | Some keeper_name ->
        ctx.admit_keeper_wake_creation ctx.config ~keeper_name write_request
    in
    let on_duplicate =
      match target with
      | New_row { schedule_id = Some schedule_id } ->
        Some (fun () -> duplicate_schedule ~config:ctx.config ~keeper_caller ~caller ~schedule_id ~payload)
      | New_row { schedule_id = None } | Stored_row _ -> None
    in
    Ok (written, on_duplicate)
  in
  match result with
  | Error refusal ->
    (* Preparation stopped before the schedule service was called. *)
    refusal_result ~effect_disposition:Tool_result.Proven_pre_effect ~tool_name ~start_time refusal
  | Ok (Error error, on_duplicate) ->
    (* Preserve the service boundary before rendering a refusal. A failed
       store operation may have published its new row before returning. *)
    let effect_disposition =
      match error with
      | Schedule_service.Invalid_request _
      | Schedule_service.Creation_rejected _
      | Schedule_service.Due_already_past _
      (* These checks precede write_state, under the store lock. Keep
         duplicate IDs and persistence failures open for reconciliation. *)
      | Schedule_service.Store_error
          (Schedule_store.Invalid_initial_status _ | Schedule_store.Invalid_timing _
           | Schedule_store.Interval_below_runner_tick _
           | Schedule_store.Expiry_before_reachable_due _) -> Tool_result.Proven_pre_effect
      | Schedule_service.Store_error
          ( Schedule_store.Schedule_already_exists
          | Schedule_store.Schedule_not_found
          | Schedule_store.Not_schedule_owner _
          | Schedule_store.Transition_refused _
          | Schedule_store.Occurrence_may_have_begun _
          | Schedule_store.Changed_due_already_past _
          | Schedule_store.Running_wake_absent _
          | Schedule_store.Running_wake_settled _
          | Schedule_store.Schedule_not_due_candidate
          | Schedule_store.Running_attempt_superseded _
          | Schedule_store.Running_attempt_unavailable _
          | Schedule_store.Stale_instance _
          | Schedule_store.Queued_wake_withdrawal_failed _
          | Schedule_store.Persistence_failed _
          | Schedule_store.Primary_ledger_unavailable _
          | Schedule_store.Corrupt_ledger _ ) -> Tool_result.Effect_outcome_unknown
    in
    refusal_result ~effect_disposition ~tool_name ~start_time
      (refusal_of_service_error ?on_duplicate error)
  | Ok (Ok request, _) -> ok ~tool_name ~start_time (schedule_request_json request)
;;

let handle_create ~keeper_caller ~tool_name ~start_time ctx args =
  handle_write ~keeper_caller ~action:Create_schedule ~kind:Schedule_payload_projection.Keeper_wake
    ~tool_name ~start_time ctx args
;;

let handle_update ~keeper_caller ?written_in ~tool_name ~start_time ctx args =
  handle_write ~keeper_caller ?written_in ~action:Update_schedule
    ~kind:Schedule_payload_projection.Keeper_wake
    ~tool_name ~start_time ctx args
;;

let handle_lane_act_create ~keeper_caller ?written_in ~tool_name ~start_time ctx args =
  handle_write ~keeper_caller ?written_in ~action:Create_schedule
    ~kind:Schedule_payload_projection.Lane_act
    ~tool_name ~start_time ctx args
;;

let handle_lane_act_update ~keeper_caller ?written_in ~tool_name ~start_time ctx args =
  handle_write ~keeper_caller ?written_in ~action:Update_schedule
    ~kind:Schedule_payload_projection.Lane_act
    ~tool_name ~start_time ctx args
;;

;;

let default_list_limit = 50
let min_list_limit = 1
let max_list_limit = 200

(* One page size rule for both listings: an absent limit is the default, and
   a given one inside [min_list_limit]..[max_list_limit] is that many rows. A
   limit outside the range is refused rather than moved inside it: a caller
   that asked for 0 or 10,000 rows and got 1 or 200 reads a page it did not
   ask for and cannot tell. *)
let list_limit_of_args args =
  let* requested = strict_int args "limit" in
  match requested with
  | None -> Ok default_list_limit
  | Some limit when limit >= min_list_limit && limit <= max_list_limit -> Ok limit
  | Some limit ->
    Error
      (argument_out_of_range
         ~field:"limit"
         ~minimum:min_list_limit
         ~maximum:(Some max_list_limit)
         ~given:limit)
;;

(* Whose rows a listing reads, once [owner] and [owner_name] are parsed. A
   schedule names two actors -- the one that created it and the Keeper it
   wakes -- and [Either_side] is the caller on either of them. *)
type owner_filter =
  | Either_side of string
  | Wake_target of string
  | Scheduled_by of string
  | All_rows

(* [owner] is required, so no call reads every row by leaving it out. Only the
   two named selectors take [owner_name]; a name next to self or all is
   refused rather than ignored, because the caller meant something by it. *)
let owner_filter_of_args ctx args =
  let* kind =
    match string_opt args "owner" with
    | None ->
      Error
        (Refusal
           (Printf.sprintf
              "owner is required; accepted: %s"
              (String.concat ", " Schedule_contract_values.owner_kind_strings)))
    | Some raw ->
      Schedule_contract_values.owner_kind_of_string raw
      |> Result.map_error (fun error ->
        Refusal (Schedule_contract_values.decode_error_to_string error))
  in
  let kind_name = Schedule_contract_values.owner_kind_to_string kind in
  match kind, string_opt args "owner_name" with
  | Schedule_contract_values.Owner_self, None ->
    let* name =
      caller_name
        ctx
        ~instead:"use owner=scheduled_by or owner=wake_target with owner_name"
    in
    Ok (Either_side name)
  | Schedule_contract_values.Owner_all, None -> Ok All_rows
  | Schedule_contract_values.Owner_wake_target, Some name -> Ok (Wake_target name)
  | Schedule_contract_values.Owner_scheduled_by, Some name -> Ok (Scheduled_by name)
  | (Schedule_contract_values.Owner_self | Schedule_contract_values.Owner_all), Some _ ->
    Error (Refusal (Printf.sprintf "owner_name is not accepted with owner=%s" kind_name))
  | ( ( Schedule_contract_values.Owner_wake_target
      | Schedule_contract_values.Owner_scheduled_by )
    , None ) ->
    Error (Refusal (Printf.sprintf "owner_name is required with owner=%s" kind_name))
;;

let owner_filter_parts filter =
  match filter with
  | Either_side name -> Schedule_contract_values.Owner_self, Some name
  | Wake_target name -> Schedule_contract_values.Owner_wake_target, Some name
  | Scheduled_by name -> Schedule_contract_values.Owner_scheduled_by, Some name
  | All_rows -> Schedule_contract_values.Owner_all, None
;;

let owner_filter_fields filter =
  let kind, name = owner_filter_parts filter in
  [ "owner", `String (Schedule_contract_values.owner_kind_to_string kind)
  ; "owner_name", Json_encode.string_opt name
  ]
;;

let owner_filter_equal left right =
  match left, right with
  | Either_side left, Either_side right
  | Wake_target left, Wake_target right
  | Scheduled_by left, Scheduled_by right -> String.equal left right
  | All_rows, All_rows -> true
  | (Either_side _ | Wake_target _ | Scheduled_by _ | All_rows), _ -> false
;;

let status_filter_equal
      (left : Schedule_contract_values.status_selector option)
      (right : Schedule_contract_values.status_selector option)
  =
  match left, right with
  | None, None -> true
  | Some left, Some right -> left = right
  | Some _, None | None, Some _ -> false
;;

let owner_filter_matches filter (request : Schedule_domain.schedule_request) =
  let wakes name =
    match Schedule_payload_projection.wake_keeper_name request with
    | Some keeper_name -> String.equal keeper_name name
    | None -> false
  in
  let scheduled name = String.equal request.scheduled_by.id name in
  match filter with
  | Either_side name -> caller_holds_row ~name request
  | Wake_target name -> wakes name
  | Scheduled_by name -> scheduled name
  | All_rows -> true
;;

(* What a cursor carries: the filters of the listing that issued it and the
   last schedule_id that listing showed. The call that brings it back must
   ask for the same rows; a cursor from another filter would skip rows that
   filter never compared against the id. It travels as base64url JSON so a
   caller hands it back whole rather than editing a part. *)
type list_cursor =
  { after_schedule_id : string
  ; cursor_owner : owner_filter
  ; cursor_status : Schedule_contract_values.status_selector option
  }

let list_cursor_to_string { after_schedule_id; cursor_owner; cursor_status } =
  `Assoc
    (("after", `String after_schedule_id)
     :: (owner_filter_fields cursor_owner
         @ [ ( "status"
             , match cursor_status with
               | None -> `Null
               | Some selector ->
                 `String (Schedule_contract_values.status_selector_to_string selector) )
           ]))
  |> Yojson.Safe.to_string
  |> Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
;;

let cursor_not_issued = Refusal "cursor is not one a listing issued; list again without cursor"

let list_cursor_of_string raw =
  let* decoded =
    Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet raw
    |> Result.map_error (fun (`Msg _) -> cursor_not_issued)
  in
  let* fields =
    match Yojson.Safe.from_string decoded with
    | `Assoc fields -> Ok fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error cursor_not_issued
    | exception Yojson.Json_error _ -> Error cursor_not_issued
  in
  let string_field name =
    match List.assoc_opt name fields with
    | Some (`String value) -> Ok (Some value)
    | Some `Null -> Ok None
    | None | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
      Error cursor_not_issued
  in
  let* after = string_field "after" in
  let* owner = string_field "owner" in
  let* owner_name = string_field "owner_name" in
  let* status = string_field "status" in
  let* after_schedule_id =
    match after with
    | Some after -> Ok after
    | None -> Error cursor_not_issued
  in
  let* owner_kind =
    match owner with
    | None -> Error cursor_not_issued
    | Some owner ->
      Schedule_contract_values.owner_kind_of_string owner
      |> Result.map_error (fun (_ : Schedule_contract_values.decode_error) ->
        cursor_not_issued)
  in
  let* cursor_owner =
    match owner_kind, owner_name with
    | Schedule_contract_values.Owner_self, Some name -> Ok (Either_side name)
    | Schedule_contract_values.Owner_wake_target, Some name -> Ok (Wake_target name)
    | Schedule_contract_values.Owner_scheduled_by, Some name -> Ok (Scheduled_by name)
    | Schedule_contract_values.Owner_all, None -> Ok All_rows
    | ( ( Schedule_contract_values.Owner_self
        | Schedule_contract_values.Owner_wake_target
        | Schedule_contract_values.Owner_scheduled_by )
      , None )
    | Schedule_contract_values.Owner_all, Some _ -> Error cursor_not_issued
  in
  let* cursor_status =
    match status with
    | None -> Ok None
    | Some status ->
      Schedule_contract_values.status_selector_of_string status
      |> Result.map (fun selector -> Some selector)
      |> Result.map_error (fun (_ : Schedule_contract_values.decode_error) ->
        cursor_not_issued)
  in
  Ok { after_schedule_id; cursor_owner; cursor_status }
;;

let cursor_of_args ~owner ~status args =
  match Json_util.assoc_member_opt "cursor" args with
  | None | Some `Null -> Ok None
  | Some (`String raw) ->
    (match String_util.trim_nonempty raw with
     | None ->
       Error (Refusal "cursor is empty; leave cursor out to read the first page")
     | Some raw ->
       let* cursor = list_cursor_of_string raw in
       if
         owner_filter_equal cursor.cursor_owner owner
         && status_filter_equal cursor.cursor_status status
       then Ok (Some cursor)
       else (
         let cursor_owner_kind, cursor_owner_name =
           owner_filter_parts cursor.cursor_owner
         in
         let cursor_status_name =
           match cursor.cursor_status with
           | None -> "any"
           | Some selector -> Schedule_contract_values.status_selector_to_string selector
         in
         Error
           (Typed_refusal
              { kind = Schedule_contract_values.Refusal_cursor_mismatch
              ; message =
                  Printf.sprintf
                    "this cursor belongs to a listing with owner=%s%s status=%s; \
                     send those filters with it, or list again without cursor"
                    (Schedule_contract_values.owner_kind_to_string cursor_owner_kind)
                    (match cursor_owner_name with
                     | None -> ""
                     | Some name -> " owner_name=" ^ name)
                    cursor_status_name
              ; facts =
                  [ ( "cursor_owner"
                    , `String
                        (Schedule_contract_values.owner_kind_to_string
                           cursor_owner_kind) )
                  ; "cursor_owner_name", Json_encode.string_opt cursor_owner_name
                  ; ( "cursor_status"
                    , match cursor.cursor_status with
                      | None -> `Null
                      | Some selector ->
                        `String
                          (Schedule_contract_values.status_selector_to_string selector) )
                  ]
              })))
  | Some (`Int _ | `Intlit _ | `Float _ | `Bool _ | `Assoc _ | `List _) ->
    Error (Refusal "cursor must be a string")
;;

(* Pages follow schedule_id order, and a page is every listed row whose id
   sorts after the cursor's. An update keeps the id, so a row edited between
   two calls stays where it was, and a pruned row is simply not there.
   Schedule ids are random, though, so a row created while a caller walks the
   pages lands anywhere in that order: one that sorts before the cursor is on
   none of the remaining pages, and a listing started again from the first
   page shows it.

   A row the caller may not read is left out before the page is cut, so
   neither the length of a page nor [next_cursor] tells that it exists. *)
let handle_list ~keeper_caller ~tool_name ~start_time ctx args =
  let parsed =
    let* owner = owner_filter_of_args ctx args in
    let* status = status_of_arg args in
    let* limit = list_limit_of_args args in
    let* cursor = cursor_of_args ~owner ~status args in
    Ok (owner, status, limit, cursor)
  in
  match parsed with
  | Error refusal -> refusal_result ~tool_name ~start_time refusal
  | Ok (owner, status, limit, cursor) ->
    (match Schedule_store.read_state_result ctx.config with
     | Error err -> schedule_read_runtime_error ~tool_name ~start_time err
     | Ok state ->
       let after_cursor (request : Schedule_domain.schedule_request) =
         match cursor with
         | None -> true
         | Some { after_schedule_id; _ } ->
           String.compare request.schedule_id after_schedule_id > 0
       in
       let selected =
         List.filter
           (fun request ->
              after_cursor request
              && status_selected status request
              && owner_filter_matches owner request)
           state.Schedule_store.schedules
       in
       (match readable_schedules ~config:ctx.config ~caller:keeper_caller selected with
        | Error message ->
          refusal_result ~tool_name ~start_time (Authorization_unread message)
        | Ok readable ->
          let remaining =
            List.sort
              (fun
                  (left : Schedule_domain.schedule_request)
                  (right : Schedule_domain.schedule_request)
                -> String.compare left.schedule_id right.schedule_id)
              readable
          in
          let page = List.take limit remaining in
          let next_cursor =
            match List.rev page with
            | (last : Schedule_domain.schedule_request) :: _
              when List.length remaining > List.length page ->
              [ ( "next_cursor"
                , `String
                    (list_cursor_to_string
                       { after_schedule_id = last.schedule_id
                       ; cursor_owner = owner
                       ; cursor_status = status
                       }) )
              ]
            | _ :: _ | [] -> []
          in
          ok ~tool_name ~start_time
            (`Assoc
              ([ "status", `String "ok"
               ; "can_request_github_watch", `Bool (Result.is_ok (github_watch_admission ctx.config))
               ]
               @ owner_filter_fields owner
               @ [ "limit", `Int limit
                 ; "schedules", `List (List.map (schedule_summary_json state) page)
                 ]
               @ next_cursor))))
;;

let handle_get ~keeper_caller ~tool_name ~start_time ctx args =
  match required_string args "schedule_id" with
  | Error msg -> workflow_error ~tool_name ~start_time msg
  | Ok schedule_id ->
    (match Schedule_store.read_state_result ctx.config with
     | Error err -> schedule_read_runtime_error ~tool_name ~start_time err
     | Ok state ->
       match Schedule_store.find_schedule state ~schedule_id with
     | None ->
       refusal_result
         ~tool_name
         ~start_time
         (absent_schedule_refusal ~config:ctx.config ~caller:keeper_caller state ~schedule_id)
     | Some request ->
       (match authorize_schedule_read ~config:ctx.config ~caller:keeper_caller request with
        | Error refusal -> refusal_result ~tool_name ~start_time refusal
        | Ok () ->
          let last_wake =
            Schedule_store.last_wake_for_schedule_instance state
              ~schedule_instance_id:request.Schedule_domain.schedule_instance_id
              ~schedule_id:request.Schedule_domain.schedule_id
            |> Option.map (fun wake ->
              ( wake
              , Schedule_occurrence_consumption.read
                  ~base_path:ctx.config.Workspace.base_path
                  wake ))
          in
          ok ~tool_name ~start_time (schedule_request_json ?last_wake request)))
;;

(* The canceller is the caller, never an argument: see [caller]. *)
let handle_cancel ~keeper_caller ~tool_name ~start_time ctx args =
  let result =
    let* schedule_id = plain (required_string args "schedule_id") in
    let* reason = plain (required_string args "reason") in
    let* cancelled_by =
      caller_actor ctx
        ~instead:"call with an agent name or a credential that names one"
    in
    let* _stored =
      authorize_row_change
        ~keeper_caller
        ~allow_unregistered_for_admin:false
        ctx
        ~schedule_id
    in
    let* expected_instance_id = strict_string args "expected_schedule_instance_id" in
    let* authority = mutation_authority ctx in
    Ok (schedule_id, reason, cancelled_by, authority, expected_instance_id)
  in
  match result with
  | Error refusal -> refusal_result ~tool_name ~start_time refusal
  | Ok (schedule_id, reason, cancelled_by, authority, expected_instance_id) ->
    (match
       Schedule_service.cancel
         ?expected_instance_id
         ctx.config
         ~authority
         ~schedule_id
         ~cancelled_by
         ~reason
         ~withdraw_queued_wakes:(ctx.withdraw_queued_keeper_wakes ctx.config)
     with
     | Error err ->
       refusal_result ~tool_name ~start_time (refusal_of_service_error err)
     | Ok request ->
       ok ~tool_name ~start_time
         (`Assoc
           [ "status", `String "ok"
           ; "schedule", schedule_request_json request
           ; ( "cancelled_by"
             , `Assoc
                 [ "id", `String cancelled_by.Schedule_domain.id
                 ; ( "kind"
                   , `String (Schedule_domain.actor_kind_to_string cancelled_by.kind) )
                 ] )
           ; "reason", `String reason
           ]))
;;

let note_target_changed =
  Refusal "the current schedule definition could not be confirmed. Read the schedule again"
;;

(* A stale caller cannot follow an id onto another definition. Check the
   caller's expectation only after authorizing the stored Keeper. *)
let check_note_target args (request : Schedule_domain.schedule_request) =
  let field = "expected_schedule_instance_id" in
  if has_duplicate_field field args then Error (Refusal "repeated expected_schedule_instance_id")
  else
    match Json_util.assoc_member_opt field args with
    | None -> Ok ()
    | Some (`String id) ->
      if String.equal id request.schedule_instance_id then Ok () else Error note_target_changed
    | Some (`Null | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Assoc _ | `List _) ->
      Error (Refusal "expected_schedule_instance_id must be a string")
;;

let note_submission args =
  let field = "submission_id" in
  if has_duplicate_field field args then Error (Refusal "repeated submission_id")
  else
    match Json_util.assoc_member_opt field args with
    | None -> Ok None
    | Some (`String raw) ->
      let* id = plain (Schedule_store.note_submission_id_of_string raw
        |> Result.map_error (fun reason -> "invalid submission_id: " ^ reason)) in
      Ok (Some id)
    | Some (`Null | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Assoc _ | `List _) ->
      Error (Refusal "submission_id must be a UUIDv7 string")
;;

(* Notes append to the store directly (task-381): the note tool owns the
   argument contract while the store owns identity and ordering. The author is
   the caller by the same rule as [scheduled_by] on create. *)
let handle_note_add ~keeper_caller ~tool_name ~start_time ctx args =
  (* Only refusals that precede the append can retire the first send.
     A storage failure may follow a write, even on an HTTP error response. *)
  let reject =
    refusal_result ~effect_disposition:Tool_result.Proven_pre_effect ~tool_name ~start_time
  in
  match
    let* schedule_id = plain (required_string args "schedule_id") in
    let* body = plain (required_string args "body") in
    let* submission_id = note_submission args in
    let* author =
      caller_actor ctx
        ~instead:"call with an agent name or a credential that names one"
    in
    let* stored =
      plain (Schedule_domain.note_body_for_publication ~author_id:author.id ~body)
    in
    if String.equal body stored then Ok (schedule_id, body, author, submission_id)
    else Error (Refusal "schedule note body contains characters that cannot be recorded unchanged")
  with
  | Error refusal -> reject refusal
  | Ok (schedule_id, body, author, submission_id) ->
    (match Schedule_store.read_state_result ctx.config with
     | Error err -> schedule_read_runtime_error ~tool_name ~start_time err
     | Ok state ->
       (match Schedule_store.find_schedule state ~schedule_id with
        | None ->
          reject
            (absent_schedule_refusal ~config:ctx.config ~caller:keeper_caller state ~schedule_id)
        | Some stored ->
          (match
             let* () =
               authorize_schedule_row_keeper
                 ~config:ctx.config
                 ~caller:keeper_caller
                 ~scope:Keeper_access_scope.Private_mutate
                 ~allow_unregistered_for_admin:false
                 stored
             in
             check_note_target args stored
           with
           | Error refusal -> reject refusal
           | Ok () ->
             let author_id = author.Schedule_domain.id in
             let author_kind = author.kind in
             let now = Time_compat.now () in
             (match
                Schedule_store.submit_note ~submission_id
                  ~expected_instance_id:stored.schedule_instance_id
                  ctx.config
                  ~schedule_id
                  ~author_id
                  ~author_kind
                  ~body
                  ~now
              with
              | Error
                  ((Schedule_store.Corrupt_ledger _
                   | Schedule_store.Primary_ledger_unavailable _
                   | Schedule_store.Persistence_failed _
                   | Schedule_store.Queued_wake_withdrawal_failed _
                   | Schedule_store.Running_attempt_unavailable _) as err) ->
                runtime_error ~tool_name ~start_time (Schedule_store.store_error_to_string err)
              | Error Schedule_store.Schedule_not_found ->
                (* The store found no row under its lock. The state read here only
                   says what the ledger holds around the id; a row created in between
                   is there now, and the note was not written. *)
                (match Schedule_store.read_state_result ctx.config with
                 | Error err -> schedule_read_runtime_error ~tool_name ~start_time err
                 | Ok state ->
                   (match Schedule_store.find_schedule state ~schedule_id with
                    | Some concurrent ->
                      (match
                         authorize_schedule_row_keeper
                           ~config:ctx.config
                           ~caller:keeper_caller
                           ~scope:Keeper_access_scope.Private_mutate
                           ~allow_unregistered_for_admin:false
                           concurrent
                       with
                       | Error refusal -> reject refusal
                       | Ok () ->
                         reject
                           (Refusal
                              (Printf.sprintf
                                 "schedule %s was not in the ledger when this call looked \
                                  for it and is there now. The note was not added; send \
                                  the call again."
                                 schedule_id)))
                    | None ->
                      reject
                        (absent_schedule_refusal ~config:ctx.config ~caller:keeper_caller state ~schedule_id)))
              | Error (Schedule_store.Stale_instance _) ->
                reject note_target_changed
              | Error
                  ((Schedule_store.Schedule_already_exists
                   | Schedule_store.Not_schedule_owner _
                   | Schedule_store.Invalid_initial_status _
                   | Schedule_store.Invalid_timing _
                   | Schedule_store.Transition_refused _
                   | Schedule_store.Occurrence_may_have_begun _
                   | Schedule_store.Changed_due_already_past _
                   | Schedule_store.Interval_below_runner_tick _
                   | Schedule_store.Expiry_before_reachable_due _
                   | Schedule_store.Running_wake_absent _
                   | Schedule_store.Running_wake_settled _
                   | Schedule_store.Schedule_not_due_candidate
                   | Schedule_store.Running_attempt_superseded _) as err) ->
                workflow_error ~tool_name ~start_time (Schedule_store.store_error_to_string err)
              | Ok Schedule_store.Note_submission_conflict ->
                reject (Refusal "submission_id already belongs to a different schedule or note body")
              | Ok (Schedule_store.Recorded_note (note, note_count)) ->
                ok ~tool_name ~start_time
                  (`Assoc
                    [ "status", `String "ok"
                    ; "schedule_instance_id", `String stored.schedule_instance_id
                    ; "note", Schedule_domain.schedule_note_to_yojson note
                    ; "note_count", `Int note_count
                    ])))))
;;

(* Notes are returned in chronological order within the newest eligible
   window. A note id is an exclusive anchor. Refuse an unknown anchor rather
   than silently returning the first page of another schedule. *)
let notes_before_id notes before_note_id =
  match before_note_id with
  | None -> Ok notes
  | Some id ->
    let rec find previous = function
      | [] -> Error (Refusal "before_note_id does not belong to this schedule")
      | (note : Schedule_domain.schedule_note) :: rest ->
        if String.equal note.note_id id then Ok (List.rev previous)
        else find (note :: previous) rest
    in
    find [] notes
;;

type notes_page =
  { values : Schedule_domain.schedule_note list
  ; total_count : int
  ; matched_count : int option
  ; has_more_older : bool
  ; next_before_note_id : string option
  }

(* The anchor is looked up among all notes of the schedule, then the filter
   applies to the notes before it. A page cursor is always a note id the
   schedule owns, whether or not that note matches the text. *)
let make_notes_page ~limit ~before_note_id ~contains all_notes =
  let* before_anchor = notes_before_id all_notes before_note_id in
  let matches (note : Schedule_domain.schedule_note) =
    match contains with
    | None -> true
    | Some needle -> String_util.contains_substring note.body needle
  in
  let eligible = List.filter matches before_anchor in
  let count = List.length eligible in
  let has_more_older = count > limit in
  let values = List.filteri (fun i _ -> i >= count - limit) eligible in
  let next_before_note_id =
    match has_more_older, values with
    | true, (first : Schedule_domain.schedule_note) :: _ -> Some first.note_id
    | true, [] | false, _ -> None
  in
  Ok
    { values
    ; total_count = List.length all_notes
    ; matched_count =
        Option.map (fun _ -> List.length (List.filter matches all_notes)) contains
    ; has_more_older
    ; next_before_note_id
    }
;;

let notes_page_json ~schedule_id ~limit page =
  `Assoc
    ([ "status", `String "ok"
     ; "schedule_id", `String schedule_id
     ; "limit", `Int limit
     ; "total_count", `Int page.total_count
     ]
     @ (match page.matched_count with
        | Some matched -> [ "matched_count", `Int matched ]
        | None -> [])
     @ [ "has_more_older", `Bool page.has_more_older
       ; "next_before_note_id", Json_encode.string_opt page.next_before_note_id
       ; "notes", `List (List.map Schedule_domain.schedule_note_to_yojson page.values)
       ])
;;

(* A page above [ceiling] is stored as a blob and read back page by page, so
   the model pays for the same notes twice. On 2026-11-01..04 that was 2,739
   results of this tool, 158.6 MB, and 9,185 follow-up reads. [limit] says how
   many notes at most; the bytes decide how many fit. The newest notes are
   kept, the cursor moves to the oldest kept one, and one note is always
   returned: a note alone above the ceiling is stored like any large result.

   A partial page grows with every note added: the note is a JSON object of
   over a hundred bytes of keys alone, while the cursor can only get shorter by
   the difference of two ids, a few characters. So the largest page that fits
   is found by halving. *)
let fit_notes_page ~ceiling ~schedule_id ~limit page =
  let count = List.length page.values in
  let newest kept =
    let values = List.filteri (fun i _ -> i >= count - kept) page.values in
    let next_before_note_id =
      match values with
      | (first : Schedule_domain.schedule_note) :: _ -> Some first.note_id
      | [] -> None
    in
    { page with values; has_more_older = true; next_before_note_id }
  in
  let fits_whole candidate =
    String.length (Yojson.Safe.to_string (notes_page_json ~schedule_id ~limit candidate))
    <= ceiling
  in
  let rec largest_fitting low high =
    if low >= high
    then low
    else (
      let middle = low + ((high - low + 1) / 2) in
      if fits_whole (newest middle)
      then largest_fitting middle high
      else largest_fitting low (middle - 1))
  in
  if count <= 1 || fits_whole page then page else newest (largest_fitting 1 (count - 1))
;;

let notes_before_id_of_args args =
  match Json_util.assoc_member_opt "before_note_id" args with
  | None | Some `Null -> Ok None
  | Some (`String raw) ->
    (match String_util.trim_nonempty raw with
     | None -> Error (Refusal "before_note_id is empty; omit it for the newest page")
     | Some id -> Ok (Some id))
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error (Refusal "before_note_id must be a string")
;;

let notes_contains_of_args args =
  match Json_util.assoc_member_opt "contains" args with
  | None | Some `Null -> Ok None
  | Some (`String "") -> Error (Refusal "contains is empty; omit it to list every note")
  | Some (`String needle) -> Ok (Some needle)
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error (Refusal "contains must be a string")
;;

let handle_notes_list ~keeper_caller ~tool_name ~start_time ctx args =
  match
    let* schedule_id = plain (required_string args "schedule_id") in
    let* limit = list_limit_of_args args in
    let* before_note_id = notes_before_id_of_args args in
    let* contains = notes_contains_of_args args in
    Ok (schedule_id, limit, before_note_id, contains)
  with
  | Error refusal -> refusal_result ~tool_name ~start_time refusal
  | Ok (schedule_id, limit, before_note_id, contains) ->
    (* RFC keeper-events-reach-their-readers D7: notes outlive pruned schedule
       rows and do not record the wake target, so listing notes requires the
       schedule row to exist and pass [Private_read] for the caller. *)
    (match Schedule_store.read_state_result ctx.config with
     | Error err -> schedule_read_runtime_error ~tool_name ~start_time err
     | Ok state ->
       (match Schedule_store.find_schedule state ~schedule_id with
        | None ->
          refusal_result
            ~tool_name
            ~start_time
            (absent_schedule_refusal ~config:ctx.config ~caller:keeper_caller state ~schedule_id)
        | Some request ->
          (match
             let* () = authorize_schedule_read ~config:ctx.config ~caller:keeper_caller request in
             check_note_target args request
           with
           | Error refusal -> refusal_result ~tool_name ~start_time refusal
           | Ok () ->
             (match Schedule_store.read_notes_for_request_result ctx.config request with
              | Error (Schedule_store.Corrupt_notes_ledger err) ->
                schedule_read_runtime_error ~tool_name ~start_time err
              | Error (Schedule_store.Corrupt_notes_log detail) ->
                runtime_error ~tool_name ~start_time ("schedule notes read failed: " ^ detail)
              | Ok None -> refusal_result ~tool_name ~start_time note_target_changed
              | Ok (Some all_notes) ->
                (match make_notes_page ~limit ~before_note_id ~contains all_notes with
                 | Error refusal -> refusal_result ~tool_name ~start_time refusal
                 | Ok page ->
                   ok ~tool_name ~start_time
                     (notes_page_json
                        ~schedule_id
                        ~limit
                        (fit_notes_page
                           ~ceiling:(Tool_output.result_ceiling_bytes ctx.result_boundary)
                           ~schedule_id
                           ~limit
                           page)))))))
;;

let dispatch ?judged_keeper ~keeper_caller ?written_in ctx ~name ~args
  : Tool_result.result option
  =
  let start_time = Tool_timing.start () in
  let handle f =
    try Some (f ~tool_name:name ~start_time ctx args) with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn ->
      Some
        (runtime_error ~tool_name:name ~start_time
           (Printf.sprintf "schedule tool failed: %s" (Printexc.to_string exn)))
  in
  let open Tool_schemas_schedule in
  match find_definition name with
  | Some { action = Create_request; _ } ->
    handle
      (handle_write
         ?judged_keeper
         ~keeper_caller
         ?written_in
         ~action:Create_schedule
         ~kind:Schedule_payload_projection.Keeper_wake)
  | Some { action = Update_request; _ } -> handle (handle_update ~keeper_caller ?written_in)
  | Some { action = List_requests; _ } -> handle (handle_list ~keeper_caller)
  | Some { action = Get_request; _ } -> handle (handle_get ~keeper_caller)
  | Some { action = Cancel_request; _ } -> handle (handle_cancel ~keeper_caller)
  | Some { action = Add_note; _ } -> handle (handle_note_add ~keeper_caller)
  | Some { action = List_notes; _ } -> handle (handle_notes_list ~keeper_caller)
  | Some { action = Create_lane_act_request; _ } ->
    handle (handle_lane_act_create ~keeper_caller ?written_in)
  | Some { action = Update_lane_act_request; _ } ->
    handle (handle_lane_act_update ~keeper_caller ?written_in)
  (* [None] is "not a schedule tool". Spelling it out rather than [_] keeps the
     action match exhaustive, so an action added to Tool_schemas_schedule is a
     compile error here instead of an advertised name with no route. *)
  | None -> None
;;

let () =
  List.iter
    (fun (definition : Tool_schemas_schedule.definition) ->
      let schema : Masc_domain.tool_schema = definition.schema in
      let is_read_only = definition.read_only in
      Tool_spec.register
        (Tool_spec.create
           ~name:schema.name
           ~description:schema.description
           ~module_tag:Tool_dispatch.Mod_schedule
           ~input_schema:schema.input_schema
           ~handler_binding:Tag_dispatch
           ~is_read_only
           ()))
    Tool_schemas_schedule.definitions
;;
