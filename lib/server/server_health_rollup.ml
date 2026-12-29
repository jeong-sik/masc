(* The rollup for [/health?full=1]. See the .mli for what it reads and what
   it cannot. *)

type t =
  { overall_status : Health_status.t
  ; operator_action_required : bool
  ; operator_action_reasons : string list
  ; operator_actions : Operator_action_reason.t list
  ; overall_status_reasons : string list
  }

module Sub = Subsystem_health_state

let subsystem_status rows ~supervisor =
  let graded = ref [] and excluded = ref [] and failures = ref [] and pending = ref [] in
  let sweep = ref None in
  let grade name =
    graded := name :: !graded
  in
  let omit name = excluded := name :: !excluded in
  let wait name reason = pending := (name ^ "." ^ reason) :: !pending in
  let fail name reason = failures := (name ^ "." ^ reason) :: !failures in
  let check_supervisor () =
    let name = "keeper_supervisor" in
    grade name;
    let state, last =
      match supervisor () with
      | None -> wait name "not_observed"; "not_observed", None
      | Some Keeper_runtime.Launching -> wait name "launching"; "launching", None
      | Some (Sweeping last) -> "alive", last
      | Some Not_registered -> fail name "not_registered"; "not_registered", None
      | Some (Sweep_stopped last) -> fail name "stopped"; "stopped", last
    in
    sweep := Some (`Assoc [ "status", `String state; "last_progress_at", Json_encode.float_opt last ])
  in
  List.iter (fun (row : Sub.observation) ->
    let name = Sub.name row.name in
    match Sub.role row.name with
    | Optional_loop -> omit name
    | Boot_step ->
      omit name;
      (* Boot is a historical observation. Grade the live Pulse that the
         coordinator was to start, even if the launch itself raised. *)
      if row.name = Keeper_autoboot then
        (match row.status with
         | Registered | Alive | Disabled -> omit "keeper_supervisor"
         | Completed | Completed_with_errors _ | Dead | Cancelled | Stopped -> check_supervisor ())
    | Required_loop ->
      grade name;
      (match row.status with
       | Registered -> wait name "registered"
       | Alive -> ()
       | Dead -> fail name "dead"
       | Stopped -> fail name "stopped"
       | Cancelled -> fail name "cancelled"
       | Disabled | Completed | Completed_with_errors _ -> fail name "not_running"))
    rows;
  let failed = List.rev !failures and waiting = List.rev !pending in
  let status =
    if failed <> [] then Health_status.Error
    else if waiting <> [] then Snapshot_not_ready
    else if !graded = [] then Idle
    else Ok
  in
  let strings values = `List (List.map (fun word -> `String word) values) in
  `Assoc
    [ "status", `String (Health_status.to_string status)
    ; "scope", `String "registered_required_loops"
    ; "graded", strings (List.rev !graded)
    ; "excluded", strings (List.rev !excluded)
    ; "keeper_supervisor", Option.value !sweep ~default:`Null
    ; "status_reasons", strings (failed @ waiting)
    ; "operator_action_required", `Bool (failed <> [])
    ; "operator_action_reasons", strings failed
    ]
;;

(* The sections the rollup grades. The list says nothing about what the
   response carries: it carries every section, named here or not. *)
let rolled_up_section_names =
  [
    "fd_observation";
    "fd_accountant";
    "provider_connection_cache";
    "disk_observation";
    "subsystem_health";
    "librarian";
    "keeper_fleet_safety";
    "keeper_identity_drift";
    "publication_recovery_activation";
    "keeper_reaction_ledger";
    "keeper_owner";
    "keeper_board_event_collection";
    "keeper_hitl_gate";
    "keeper_event_queue";
    "keeper_waiting_inventory";
    "system_one";
    "skill_catalog";
    "schedule_runner";
    "runtime_startup_degradation";
    "dashboard_bundle";
    "rocq_source_observation";
    "auxiliary_startup";
    "paused_keepers";
  ]
;;

let is_rolled_up name = List.exists (String.equal name) rolled_up_section_names

(* The reason an operator sees when a section reports no [status_reasons]. The
   three keys are the ones sections use for it -- [blocker] on fleet safety,
   [terminal_reason] on identity drift and startup degradation, [reason] on
   publication recovery -- and the status string is the last resort. Naming
   them once here replaced a per-section table of fallbacks, which had an
   entry for three sections and [None] for the rest. *)
let fallback_reason json component_status =
  let rec first = function
    | [] -> component_status
    | key :: rest ->
      (match Json_util.assoc_string_opt key json with
       | Some value when String.trim value <> "" -> value
       | Some _ | None -> first rest)
  in
  first [ "blocker"; "terminal_reason"; "reason" ]
;;

let operator_summary ~sections ~keeper_config_schema_status ~keeper_config_schema_blocking
    ~keeper_config_schema_terminal_reason ~keeper_config_operator_action_required
  =
  let status = ref Health_status.Ok in
  let reasons = ref [] in
  let status_lines = ref [] in
  let prefixed component component_reasons =
    List.map (fun reason -> Printf.sprintf "%s:%s" component reason) component_reasons
  in
  let component_actions component component_reasons json =
    let generic () = List.map (fun reason ->
      Operator_action_reason.other ~component ~reason) component_reasons in
    let structured = match json with
      | `Assoc fields -> List.assoc_opt "operator_actions" fields
      | _ -> None in
    match structured with
    | None -> generic ()
    | Some items ->
        (match Operator_action_reason.read_collection
                 ~diagnostics:(prefixed component component_reasons) items with
         | Ok actions when List.for_all (fun action ->
             String.equal action.Operator_action_reason.component component) actions -> actions
         | Ok _ | Error _ -> generic ())
  in
  let note_status component json =
    match Json_util.assoc_string_opt "status" json with
    | None -> ()
    | Some component_status ->
      (match Health_status.of_string_opt component_status with
       | None -> ()
       | Some parsed_component_status ->
         status := Health_status.max !status parsed_component_status;
         (* A section that moved the grade off Ok says so here whether or not
            its gate opens. It used to say so only through the gate, and the
            gate is rank >= 3 plus Unknown -- so a section at Degraded, Stale,
            Warning or Unavailable with operator_action_required=false raised
            overall_status and left no line anywhere. The dashboard renders
            "Runtime health warning · status=warning ·
            operator_action_required=false" and nothing else, so the operator
            could not tell which section it was (#34895).

            #34781 made that combination common on purpose: a queue holding
            only runnable backlog is warning and needs no answer. *)
         if Health_status.rank parsed_component_status > 0
         then begin
           let observed =
             match Json_util.json_string_list_member "status_reasons" json with
             | [] -> [ component_status ]
             | values -> values
           in
           status_lines := List.rev_append (prefixed component observed) !status_lines
         end;
         let action_required =
           match Json_util.assoc_bool_opt "operator_action_required" json with
           | Some value -> value
           | None -> false
         in
         if
           action_required
           || Health_status.requires_operator_action parsed_component_status
           || Health_status.equal parsed_component_status Health_status.Unknown
         then begin
           let component_reasons =
             (* The subset the section says needs an answer, when it says.
                keeper_event_queue reports a paused-dead backlog in
                [status_reasons] and leaves it out of these, because a keeper
                the operator paused is their own standing decision -- and
                before this every entry of a section whose gate had opened
                arrived in the operator list, so three of five lines had
                nothing to answer (#34894).

                A section that declares nothing, or declares none, falls back
                to [status_reasons] and then to [fallback_reason]. The gate is
                already open at this point, so the operator is owed a line;
                showing everything is the loud answer, and silence would be
                the one thing this list must not do. *)
             match
               Json_util.json_string_list_member "operator_action_reasons" json
             with
             | _ :: _ as declared -> declared
             | [] ->
               (match Json_util.json_string_list_member "status_reasons" json with
                | [] -> [ fallback_reason json component_status ]
                | values -> values)
           in
           reasons := List.rev_append (component_actions component component_reasons json) !reasons
         end)
  in
  List.iter
    (fun (component, json) -> if is_rolled_up component then note_status component json)
    sections;
  let keeper_config_schema_grade =
    Health_status.of_string keeper_config_schema_status
  in
  status := Health_status.max !status keeper_config_schema_grade;
  if Health_status.rank keeper_config_schema_grade > 0
  then
    status_lines :=
      Printf.sprintf "keeper_config_schema:%s" keeper_config_schema_status
      :: !status_lines;
  if keeper_config_operator_action_required || keeper_config_schema_blocking
  then
    reasons :=
      Operator_action_reason.other ~component:"keeper_config_schema"
        ~reason:keeper_config_schema_terminal_reason
      :: !reasons;
  let operator_actions = List.rev !reasons in
  let operator_action_reasons = List.map Operator_action_reason.diagnostic operator_actions in
  { overall_status = !status
  ; operator_action_required = operator_action_reasons <> []
  ; operator_action_reasons
  ; operator_actions
  ; overall_status_reasons = List.rev !status_lines
  }
;;
