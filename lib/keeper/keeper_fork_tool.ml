module F = Keeper_fork
module Store = Keeper_fork_store
module Runner = Keeper_fork_runner
module Access = Keeper_fork_access
module Result_of_call = Keeper_tool_execution
module Channel = Keeper_continuation_channel
module Context = Keeper_tool_call_log_context

let ( let* ) = Result.bind
let io f = Systhread_host.run ~label:"keeper-fork-request" f
let refuse detail =
  Error (Result_of_call.failure ~class_:Tool_result.Policy_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect detail)
;;
let policy = function Ok x -> Ok x | Error why -> refuse why

let stored ?mutation = function
  | Ok x -> Ok x
  | Error ((Store.Invalid _ | Input_conflict | Invalid_transition | Stale_revision) as error) ->
    refuse (Store.describe error)
  | Error ((Unavailable _ | Corrupt _ | Receipt_mismatch) as error) ->
    let message = Store.describe error in
    match mutation with
    | None ->
      Error (Result_of_call.failure ~class_:Tool_result.Runtime_failure
               ~effect_disposition:Tool_result.Proven_pre_effect message)
    | Some id ->
      Error (Result_of_call.failure_data ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Effect_outcome_unknown
        ~message:(message ^ ". Check this fork_id before taking further action.")
        (`Assoc ["fork_id", `String id]))
;;

let summary (row : Store.row) =
  let time = function None -> `Null | Some t -> `Float t in
  let sequence, settled_at = match row.settled with
    | None -> `Null, `Null
    | Some (n, t) -> `String (Int64.to_string n), `Float t in
  `Assoc [ "fork_id", `String row.id; "phase", `String (F.phase_name row.phase)
         ; "created_at", `Float row.created; "started_at", time (Option.map (fun (c:Store.claims) -> c.last) row.claims)
         ; "sequence", sequence; "settled_at", settled_at; "joined_at", time row.joined
         ; "resource_held", `Bool (Store.held row)
         ; "delivery_pending", `Bool (row.settled <> None && row.joined = None) ]
;;

(* Connector batching deliberately ignores speakers and some thread IDs.
   Only the exact original reply route can manage a routed request. *)
let same_origin (row : Store.row) channel =
  match row.input.source, channel with
  | Thought {channel=None; _}, None -> true
  | Thought {channel=Some json; _}, Some current ->
    (match Channel.of_yojson json with
     | Ok original -> Channel.same_route original current
     | Error _ -> false)
  | (Panel _ | Panel_delivery _ | Dialogue _), _ | Thought {channel=None; _}, Some _
  | Thought {channel=Some _; _}, None -> false
;;

let original ~keeper ~trace ~source_context ~turn_ref =
  let agent = Option.bind source_context (fun c -> c.Context.agent_name) in
  let context_trace = Option.bind source_context (fun c -> c.Context.trace_id) in
  let observed_turn = Option.bind source_context (fun c -> c.Context.keeper_turn_id) in
  let turn_ref = match turn_ref with
    | None -> Option.bind source_context Context.source_turn_ref
    | Some _ as value -> value in
  match turn_ref with
  | Some turn when Option.fold ~none:true ~some:(String.equal keeper) agent
      && String.equal trace (Ids.Turn_ref.trace_id turn)
      && Option.fold ~none:true ~some:(String.equal trace) context_trace
      && Option.fold ~none:true ~some:(Int.equal (Ids.Turn_ref.absolute_turn turn)) observed_turn ->
    Ok (Ids.Turn_ref.to_string turn)
  | None | Some _ -> refuse "fork requires one consistent originating turn"
;;

let text fields key =
  match List.assoc_opt key fields with
  | Some (`String s) when String.trim s <> "" -> Ok s
  | _ -> refuse (key ^ " must be nonblank text")
;;

let fields args =
  match args with
  | `Assoc pairs ->
    let keys = List.map fst pairs in
    if List.length keys <> List.length (List.sort_uniq String.compare keys)
    then refuse "duplicate fork argument"
    else Ok pairs
  | _ -> refuse "fork arguments must be an object"
;;

let id_argument = function
  | ["fork_id", `String id] when Result.is_ok (Agent_core_sha256.of_hex id) -> Ok id
  | _ -> refuse "expected only the original fork_id"
;;

let write ~base_path ~keeper ~trace f =
  match Keeper_shutdown_intake_fence.run_durable_intake_if_open ~base_path ~keeper_name:keeper
          (fun _token ->
             let* current = policy (Access.current_trace ~base_path ~keeper) in
             if String.equal trace current then f () else refuse "Keeper lifetime changed") with
  | Intake_committed result -> result
  | Intake_shutdown_reserved _ -> refuse "Keeper shutdown has reserved intake"
;;

(* The draft answers what an earlier turn's model wrote. Its writers go on the
   session record before the draft is shown. *)
let enter_draft ~base_path ~(meta : Keeper_meta_contract.keeper_meta) row =
  Keeper_session_record.enter_read_back
    (Keeper_session_record.place ~base_path ~keeper_name:meta.name)
    ~trace_id:meta.runtime.trace_id
    (List.map
       (fun turn -> { Keeper_session_record.turn; chat_at = None })
       (Keeper_fork_join.made_in row))
;;

let handle ~config ~meta ~source_context ~continuation_channel ~tool_use_id ~turn_ref
    ~trace_id ~name ~args =
  let keeper = meta.Keeper_meta_contract.name and base_path = config.Workspace.base_path in
  let run () =
    let* runner = match Keeper_fork_workspace.find ~base_path with
      | None -> refuse "fork supervisor unavailable"
      | Some value -> Ok value in
    let* entry,same_owner = policy (Access.observe_owner ~base_path ~keeper) in
    let trace = Keeper_id.Trace_id.to_string entry.meta.runtime.trace_id in
    let* () =
      if String.equal trace (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
         && Option.fold ~none:true ~some:(String.equal trace) trace_id
      then Ok () else refuse "fork belongs to another Keeper lifetime" in
    let* turn = original ~keeper ~trace ~source_context ~turn_ref in
    let db = Runner.store runner in
    let read id = stored (io (fun () -> Store.get db ~keeper ~id)) in
    let visible (row : Store.row) =
      String.equal trace row.input.trace && same_origin row continuation_channel in
    let* fields = fields args in
    let action = Tool_schemas_fork.find_definition name in
    let* include_proposal, fields =
      match action, List.assoc_opt "include_proposal" fields with
      | Some {action=Status;_}, Some (`Bool flag) ->
        Ok (flag, List.remove_assoc "include_proposal" fields)
      | (Some {action=(Start | Status | Cancel);_} | None), Some _ ->
        refuse "include_proposal requires a boolean on a status read"
      | (Some {action=(Start | Status | Cancel);_} | None), None -> Ok (false, fields) in
    match action with
    | None -> refuse "unknown fork tool"
    | Some {action=Start; _} ->
      let* () = if List.for_all (fun (k, _) -> List.mem k ["subject"; "context"; "resource"]) fields
        then Ok () else refuse "unexpected fork argument" in
      let* subject = text fields "subject" in
      let* context = text fields "context" in
      let* resource = if List.mem_assoc "resource" fields
        then Result.map Option.some (text fields "resource") else Ok None in
      let* call = match tool_use_id with
        | Some call when String.trim call <> "" && not (String.contains call '\000') -> Ok call
        | Some _ | None -> refuse "fork requires a tool_use_id" in
      let* () =
        match continuation_channel with
        | Some c when not (Channel.is_routable c) -> refuse "unresolved fork destination"
        | None | Some _ -> Ok () in
      let channel = Option.map Channel.to_yojson continuation_channel in
      let source = F.Thought {turn;call;channel;resource} in
      let task = Option.bind source_context (fun c -> c.Context.task_id) in
      let id = F.thought_id ~keeper ~trace ~turn ~call in
      write ~base_path ~keeper ~trace (fun () ->
          (* A replay keeps its original basis even when the parent has
             progressed. A different request cannot reuse the invocation. *)
          let* existing = read id in
          let* result =
            match existing with
            | Some row when row.input.source = source && row.input.subject = subject
                            && row.input.context = context && row.input.task = task ->
              Ok (Store.Existing row)
            | Some _ -> refuse (Store.describe Input_conflict)
            | None ->
              let* host = policy (Access.capture ~base_path ~keeper) in
              if not (String.equal host.trace trace) then refuse "Keeper changed during capture"
              else
                let input = Access.input host ~subject ~context ~source ~parent:turn in
                let input = {input with task} in
                let basis = Keeper_fork_basis.capture ~config input in
                if not (same_owner () && host.same_owner ()) then refuse "Keeper changed during capture"
                else stored ~mutation:id (Runner.submit runner {input with basis})
          in
          let row, replay = match result with
            | Created row -> row, false | Existing row -> row, true in
          Ok (`Assoc ["fork_id", `String row.id; "replayed", `Bool replay;
                      "phase", `String (F.phase_name row.phase)]))
    | Some {action=Status; _} when fields = [] && not include_proposal ->
      let* rows = stored (io (fun () -> Store.pending_for db ~keeper)) in
      let occupied = List.fold_left (fun n (r : Store.row) ->
        if Keeper_fork_laws.occupied r.phase then n+1 else n) 0 rows in
      Ok (`Assoc ["occupied", `Int occupied;
                  "pending", `List (List.filter visible rows |> List.map summary)])
    | Some {action=(Status | Cancel) as action; _} ->
      let* id = id_argument fields in
      let* found = read id in
      (match found with
       | Some row when visible row ->
         (match action with
          | Status ->
            if not include_proposal then Ok (summary row)
            else (
              (* The storage read yields. Require the original live owner
                 again before disclosing an explicitly requested draft. *)
              let* live = policy (Access.current_trace ~base_path ~keeper) in
              let authorized = String.equal trace live && visible row && same_owner () in
              match F.Laws.read_proposal include_proposal authorized row.phase, row.settled with
              | Some draft, Some (sequence,_) ->
                let* () = policy (enter_draft ~base_path ~meta row) in
                Ok (`Assoc ["status", summary row;
                            "proposal", F.pocket row.input ~sequence ~basis:None (Proposed draft)])
              | None, _ | Some _, None -> refuse "no readable settled proposal")
          | Cancel -> write ~base_path ~keeper ~trace (fun () ->
              let* updated = stored ~mutation:id (Runner.cancel runner row) in
              Ok (summary updated))
          | Start -> refuse "expected an existing fork")
       | None | Some _ -> refuse "fork not found on this Keeper and conversation")
  in
  match run () with Ok data -> Result_of_call.success_data data | Error failure -> failure
;;
