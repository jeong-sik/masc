open Lane_addon_types
module Host_progress = Lane_host_progress_laws
module String_set = Set.Make (String)
module Study_by_id = Map.Make (String)
open Result.Syntax

exception Host_cycle_stopped
let exact_runner : Lane_addon_exact.runner option ref = ref None
let register_exact_runner runner = exact_runner := Some runner
(* Secret-free web-search port (task-2527 E11): the injected runner wraps the
   host tool's provider chain; no key, cache key or provider plan crosses
   this seam — the envelope carries only what the tool already published. *)
let web_search_runner : (access:Lane_addon_sources.access -> query:string -> limit:int option ->
  (Lane_addon_search_result.result, string) result) option ref = ref None
let register_web_search_runner runner = web_search_runner := Some runner
let github_reader : Lane_addon_records.github ref = ref (fun ~repository_id:_ -> Error "this host has no GitHub reader")
let register_github_reader reader = github_reader := reader

let host_issue_kind = function
  | Lane_addon_instance.Listing_failed _ -> "listing_failed"
  | Lane_addon_instance.Listing_refused _ -> "listing_refused"
  | Lane_addon_instance.Relisted_delivered_request _ -> "relisted_delivered_request"
  | Lane_addon_instance.Result_delivery_failed _ -> "result_delivery_failed"
  | Lane_addon_instance.Exact_record_failed _ -> "exact_record_failed"
  | Lane_addon_instance.Ask_record_failed _ -> "ask_record_failed"
  | Lane_addon_instance.No_exact_runner -> "no_exact_runner"
  | Lane_addon_instance.No_web_search_runner -> "no_web_search_runner"

let host_issue_to_json issue =
  let fields = match issue with
    | Lane_addon_instance.Listing_failed detail | Lane_addon_instance.Listing_refused detail -> ["detail", `String detail]
    | Lane_addon_instance.Relisted_delivered_request request_id -> ["request_id", `String request_id]
    | Lane_addon_instance.Result_delivery_failed {request_id; detail}
    | Lane_addon_instance.Exact_record_failed {request_id; detail}
    | Lane_addon_instance.Ask_record_failed {request_id; detail} -> ["request_id", `String request_id; "detail", `String detail]
    | Lane_addon_instance.No_exact_runner | Lane_addon_instance.No_web_search_runner -> [] in
  `Assoc (("kind", `String (host_issue_kind issue)) :: fields)

(* A refused listing repeats on every cycle, so a line is written when the kind
   of issue changes, not once a cycle. The detail can quote what the worker
   sent, so the line names only the kind; Inspect shows the detail. *)
let log_host_issue_change (e : Lane_addon_instance.entry) ~previous ~current =
  let emit level ~outcome text =
    Lane_addon_instance.log_event e level ~event:"host_requests" ~outcome text in
  match Option.map host_issue_kind previous, Option.map host_issue_kind current with
  | None, None -> ()
  | Some before, Some kind when String.equal before kind -> ()
  | (None | Some _), Some kind ->
      emit Log.Warn ~outcome:kind ("its requests to MASC are not all handled: " ^ kind)
  | Some before, None -> emit Log.Info ~outcome:"handled" ("its requests to MASC are handled again after " ^ before)

let host_wait_reason_json = function
  | Lane_addon_instance.Awaiting_operator -> `Assoc ["reason", `String "awaiting_operator"]
  | Lane_addon_instance.Source_unavailable detail ->
      `Assoc ["reason", `String "source_unavailable"; "detail", `String detail]
  | Lane_addon_instance.Exact_waiting { reason = Waiting_not_final reason; _ } ->
      Lane_addon_exact.not_final_to_json reason
  | Lane_addon_instance.Exact_waiting { reason = Waiting_ring wait; _ } ->
      Lane_addon_exact_rings.ring_wait_to_json wait

(* Keep the observation beside the wait, outside the durable exact outcome.
   No provider text or request body is needed to name the job or status. *)
let host_wait_json request_id reason =
  let model = match reason with
    | Lane_addon_instance.Exact_waiting { model_attempt = Some model; _ } ->
        ["model", `Assoc [
          "job", `String model.job;
          "http_429_observed", `Bool model.http_429_observed;
          "http_401_observed", `Bool model.http_401_observed;
          "http_403_observed", `Bool model.http_403_observed]]
    | Exact_waiting { model_attempt = None; _ } | Awaiting_operator | Source_unavailable _ -> [] in
  `Assoc (("request_id", `String request_id) :: ("reason", host_wait_reason_json reason) :: model)

let host_status_json (entry : Lane_addon_instance.entry) =
  let status = entry.host_status in
  let observed = not (uses_host_requests entry.package) || Option.is_some status.observed_at in
  let current = function
    | Lane_addon_instance.Exact_waiting exact as prior ->
      (match Hashtbl.find_opt status.rechecked exact.request_id with
       | None -> Some prior
       | Some updated -> Option.map (fun wait -> Lane_addon_instance.Exact_waiting wait) updated)
    | (Lane_addon_instance.Awaiting_operator | Lane_addon_instance.Source_unavailable _) as reason -> Some reason in
  `Assoc ["cycles", `Int status.cycles;
    "can_retry_binding", `Bool (Lane_addon_instance.can_retry_binding entry);
    "preparing", `Bool status.preparing;
    "waiting_complete", `Bool (observed && entry.host_listing = Lane_addon_instance.From_start &&
                                not status.preparing && not status.omitted_waits && Option.is_none status.issue);
    "waiting", `List (List.filter_map (fun (request_id, reason) ->
      Option.map (host_wait_json request_id) (current reason)) status.waiting);
    "issue", Option.fold ~none:`Null ~some:host_issue_to_json status.Lane_addon_instance.issue]

let record_resolved_host_ask e ask_id =
  e.Lane_addon_instance.host_cycle_resolved_asks <-
    Option.map (String_set.add ask_id) e.Lane_addon_instance.host_cycle_resolved_asks;
  let waiting = List.filter (function
    | request_id, Lane_addon_instance.Awaiting_operator -> not (String.equal request_id ask_id)
    | _, (Lane_addon_instance.Source_unavailable _ | Lane_addon_instance.Exact_waiting _) -> true) e.Lane_addon_instance.host_status.Lane_addon_instance.waiting in
  e.Lane_addon_instance.host_status <- { e.Lane_addon_instance.host_status with Lane_addon_instance.waiting }

(* One cycle (RFC operator-quiz §4.4): list, deliver what is final or try each
   request once, list again until a listing delivers nothing. *)
(* What one try of a request gives: a final result body to deliver, or the
   reason it waits for the next event. *)
type host_attempt =
  | Deliver of Yojson.Safe.t
  | Restore of Yojson.Safe.t
  | Wait of Lane_addon_instance.host_wait_reason

(* How one request of a listing ended. [run_host_cycle] reads these in the
   order the walk reached the requests, so the status it writes does not
   depend on which exact call ended first. *)
type request_end =
  | Request_delivered
  | Request_waiting of { request_id : string; reason : Lane_addon_instance.host_wait_reason }
  | Request_failed of Lane_addon_instance.host_issue

(* Results of an ended exact attempt that are not an Exact outcome: the
   instance retired while the call ran, the host could not keep its record,
   or the attempt raised. *)
let exact_attempt_stopped = "stopped"
let exact_attempt_record_failed = "record_failed"
let exact_attempt_raised = "raised"
(* What the line shows for an output the package does not declare. A declared
   name is a-z, 0-9 and _ (Lane_addon_manifest), so this is never one. *)
let exact_attempt_undeclared_output = "-"

(* Per-cycle pass and page bounds in [run_host_cycle] so an endless chain of
   newly-emitted requests or an unbounded paged listing yields back to the
   instance actor loop for [action_queue], [observe], and [host_status]
   updates. A continued listing retains a cursor, never a running RPC. *)
let max_host_cycle_passes = 64
let max_host_cycle_pages = 64

(* Do not accumulate an endless listing in the status. A deadline in an
   earlier window must still wake the worker when a slot becomes free. *)
let earliest_slot_wait waits =
  List.fold_left (fun earliest ((_, reason) as wait) ->
    match reason with
    | Lane_addon_instance.Awaiting_operator | Source_unavailable _ -> earliest
    | Exact_waiting exact ->
        match Lane_addon_instance.exact_retry_at exact, earliest with
        | None, _ -> earliest
        | Some until, Some (time, _) when time <= until -> earliest
        | Some until, _ -> Some (until, wait)) None waits
  |> Option.map snd |> Option.to_list

(* Asks the patch walks for a request no lane table answers. A ring has its
   result within a routing pass, so the host looks at it then and does not wait
   for the maintenance beat: a request that asked to be refused without a lane
   is refused as soon as no walk listens. *)
let ring_patch_walks m e ~port ~installation_id (exact : Lane_addon_exact.request) request =
  let request_digest = Lane_addon_exact.digest exact in
  Lane_addon_exact_rings.run e.Lane_addon_instance.exact_rings ~port
    ~routes_generation:(fun () -> Atomic.get m.Lane_addon_instance.routes_generation)
    ~now:Time_compat.now
    ~heard:(fun () -> Eio_context.run_on_owner_domain (fun () ->
      if not e.Lane_addon_instance.stopping then Lane_addon_instance.wake_host e))
    ~asked:(fun ~ring ->
      { Lane_addon_exact_rings.config = m.Lane_addon_instance.workspace
      ; run_id = e.Lane_addon_instance.run_id
      ; installation_id
      ; request_id = exact.request_id
      ; output_id = exact.output
      ; request_digest
      ; ring })
    request

let run_host_cycle m e (port : Lane_addon_instance.host_port) =
  (* A cycle can read an open ask before the operator answers and settle after
     that answer. Remember terminal asks until this cycle publishes its view. *)
  e.Lane_addon_instance.host_cycle_resolved_asks <- Some String_set.empty;
  (* A slow sibling can keep the cycle open long after an earlier request
     resumed. Invalidate just that wait on the wire, keeping the completed
     cycle's scheduling and export evidence intact. *)
  let previous = e.Lane_addon_instance.host_status in
  let rechecked = previous.rechecked in
  let revise_wait id wait =
    if not (List.is_empty previous.exact_waiting) then Hashtbl.replace rechecked id wait in
  Fun.protect ~finally:(fun () ->
    Hashtbl.clear rechecked;
    e.Lane_addon_instance.host_cycle_resolved_asks <- None) @@ fun () ->
  let delivered = Hashtbl.create 8 and tried = Hashtbl.create 8 in
  (* Each ended request with the position the walk reached it at, counted
     across the listings of this cycle. *)
  let ends = ref [] and reached = ref 0 in
  let check_live () = if e.Lane_addon_instance.stopping then raise Host_cycle_stopped in
  (* Only the address component is stable across a rename. Use the current
     installation, execution revision, reader and binding on every check. *)
  let delivery_configuration (owner : Lane_addon_retained_binding.configuration_owner) =
    let source_path = Option.value e.Lane_addon_instance.delivery_origin ~default:owner.source_path in
    Lane_addon_retained_binding.configuration_owner_json {owner with source_path} in
  let current_owner () : Lane_addon_host_delivery.owner = {
    holder=(match e.Lane_addon_instance.package.state_storage with
      | Persistent -> Lane_addon_host_delivery.Installation (Lane_addon_instance.installation_id e)
      | Ephemeral -> Lane_addon_host_delivery.Instance e.Lane_addon_instance.instance_id);
    (* Sorted as the declaration's revision is: reordering [binding] keys
       leaves the declaration as it was. *)
    authority=Yojson.Safe.sort (`Assoc [
      "configuration", Option.fold ~none:`Null ~some:delivery_configuration e.Lane_addon_instance.configuration;
      "source_access", Lane_addon_sources.access_to_json e.Lane_addon_instance.source_access; "binding", e.Lane_addon_instance.binding]);
  } in
  let owner = current_owner () in
  let not_allowed reason = Deliver (`Assoc ["status", `String "not_allowed"; "reason", `String reason]) in
  (* The asker is the installation: a declaration that declares [world.asks]. *)
  let asker = match e.Lane_addon_instance.package.operator_asks, e.Lane_addon_instance.configuration with
    | false, _ -> Error "the package manifest does not declare [world.asks] operator = true"
    | true, None -> Error "a manual Attach has no installation to ask from"
    | true, Some owner -> Ok owner.Lane_addon_retained_binding.id in
  let read_answer = function
    | Lane_addon_records.Page body -> Ok (Deliver body)
    | Lane_addon_records.Not_allowed reason -> Ok (not_allowed reason)
    | Lane_addon_records.Unavailable detail ->
        Ok (Wait (Lane_addon_instance.Source_unavailable detail)) in
  let produce ~running_at_start = function
    | Lane_addon_host_request.Exact_output exact ->
        (* Each concurrent request owns its own observation. A wait without
           a new call cannot inherit an older request's HTTP response. *)
        let model_attempt = ref None in
        let attempt = match e.Lane_addon_instance.configuration, !exact_runner with
          | None, _ ->
              (* A manual Attach has no declaration id, so it owns no add-on lane. *)
              Ok (Lane_addon_exact_rings.Ran
                    (Lane_addon_exact.Not_final (Lane_addon_exact.Lane_unavailable Lane_addon_exact.Lane_unconfigured)))
          | Some _, None -> Error Lane_addon_instance.No_exact_runner
          | Some owner, Some runner ->
             (* One line per ended attempt (RFC host-cycle-runs-exact-requests-
                side-by-side 3.6): hourly throughput, time per request and
                overlap are counted from it. It carries no request body. *)
             let stopwatch = Monotonic_deadline.start () in
             (* The output name comes from the worker and can be any text, so
                the line carries it only when the package declares it. *)
             let output =
               match List.find_opt
                 (fun (declared : Lane_addon_types.exact_output) -> String.equal declared.name exact.output)
                 e.Lane_addon_instance.package.exact_outputs with
               | Some declared -> declared.name
               | None -> exact_attempt_undeclared_output in
             let ended result =
               Log.Misc.info
                 "Lane Add-on exact attempt ended installation=%s output=%s result=%s elapsed_ms=%.0f running_at_start=%d"
                 owner.Lane_addon_retained_binding.id output result
                 (Monotonic_deadline.elapsed_ms stopwatch) running_at_start in
             (* A routine reread may find the very same hold. Keep the notice
                stable through resolution and retire it only on a callable path. *)
             let runner ~before_dispatch ~after_failed_call ~lane_key ~schema ~size_refused request =
               let observed responses =
                 let saw code = List.exists (fun r ->
                   r.Keeper_exact_walk_receipt.http_status = Some code) responses in
                 { Lane_addon_instance.job = lane_key; http_429_observed = saw 429;
                   http_401_observed = saw 401; http_403_observed = saw 403 } in
               model_attempt := Some (observed []);
               let+ call = runner ~before_dispatch ~after_failed_call ~lane_key ~schema ~size_refused request in
               revise_wait exact.request_id None;
               fun ~validate ->
                 let execution = call ~validate in
                 (match execution.Lane_addon_exact.outcome with
                  | Call_refused _ ->
                      let responses = Keeper_exact_walk_receipt.response_observations execution.receipt in
                      model_attempt := Some (observed responses)
                  | Call_ended _ -> ());
                 execution in
             let result =
               try Eio.Cancel.sub (fun cancellation ->
                 Hashtbl.replace e.Lane_addon_instance.cancel_exact exact.request_id (Eio.Cancel.cancel cancellation);
                 (* The entry leaves the table inside this context: cancelling a
                    finished context raises. *)
                 Fun.protect ~finally:(fun () -> Hashtbl.remove e.Lane_addon_instance.cancel_exact exact.request_id) (fun () ->
                   check_live ();
                   (* With no Patchbay a request without a lane table waits as it did
                      before a patch walk could answer it. *)
                   let without_table request =
                     match Lane_addon_exact_rings.installed_port () with
                     | None -> Result.map (fun attempt -> Lane_addon_exact_rings.Ran attempt) (request.Lane_addon_exact.leave ())
                     | Some port -> ring_patch_walks m e ~port ~installation_id:owner.Lane_addon_retained_binding.id exact request in
                   Lane_addon_exact.run_with ~ended:(fun attempt -> Lane_addon_exact_rings.Ran attempt) ~without_table
                     ~store:m.Lane_addon_instance.store ~declaration_id:owner.Lane_addon_retained_binding.id ~package:e.Lane_addon_instance.package
                     ~runner exact))
               with
               | Eio.Cancel.Cancelled Lane_addon_instance.Worker_detached ->
                 (* Consume only retirement of this exact call. Worker/root
                    cancellation must still propagate through this boundary,
                    and so must the cancellation a sibling call's
                    [Host_cycle_stopped] brings. The line is written first, so
                    every retired call has one. *)
                 ended exact_attempt_stopped;
                 Eio.Fiber.check ();
                 raise Host_cycle_stopped
               | Host_cycle_stopped as stopped ->
                 (* The instance retired before the call was entered. *)
                 ended exact_attempt_stopped;
                 raise stopped
               | Eio.Cancel.Cancelled _ as cancelled ->
                 (* The worker or the server is going away. No line is written. *)
                 raise cancelled
               | exn ->
                 let backtrace = Printexc.get_raw_backtrace () in
                 ended exact_attempt_raised;
                 Printexc.raise_with_backtrace exn backtrace in
             ended (match result with
               | Ok (Lane_addon_exact_rings.Ran (Lane_addon_exact.Final final)) -> Lane_addon_exact.final_status final
               | Ok (Lane_addon_exact_rings.Ran (Lane_addon_exact.Not_final reason)) -> Lane_addon_exact.not_final_reason reason
               | Ok (Lane_addon_exact_rings.Awaiting wait) -> Lane_addon_exact_rings.ring_wait_reason wait
               | Error (_ : string) -> exact_attempt_record_failed);
             result
              |> Result.map_error (fun detail ->
                Lane_addon_instance.Exact_record_failed {request_id = exact.Lane_addon_exact.request_id; detail}) in
        let wait reason =
          Wait (Lane_addon_instance.Exact_waiting {
            request_id = exact.request_id; output = exact.output; reason; model_attempt = !model_attempt
          }) in
        Result.map (function
          | Lane_addon_exact_rings.Ran (Lane_addon_exact.Final final) -> Deliver (Lane_addon_exact.final_to_json final)
          | Lane_addon_exact_rings.Ran (Lane_addon_exact.Not_final reason) -> wait (Lane_addon_instance.Waiting_not_final reason)
          | Lane_addon_exact_rings.Awaiting ring_wait -> wait (Lane_addon_instance.Waiting_ring ring_wait)) attempt
    | Lane_addon_host_request.Read_records {request_id; source_id; start} ->
        (match Lane_addon_records.grants ~operator_owned:(Lane_addon_operator_authority.operator_owned ~configuration:e.Lane_addon_instance.configuration
            ~source_access:e.Lane_addon_instance.source_access) e.Lane_addon_instance.binding with
         | Error reason -> Ok (not_allowed reason)
         | Ok grants ->
             let measure result = String.length (Yojson.Safe.to_string
               (Lane_addon_host_request.result_arguments ~request_id ~result)) in
             read_answer (Lane_addon_records.read_records ~config:m.Lane_addon_instance.workspace ~store:m.Lane_addon_instance.store ~grants
               ~github:!github_reader ~measure
               ~max_bytes:(Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package) ~source_id ~start))
    | Lane_addon_host_request.Ask {request_id; questions; context; study_notes; keeper} ->
        (match asker with
         | Error reason -> Ok (not_allowed reason)
         | Ok _ when study_notes <> [] && Option.is_none e.package.presentation.study ->
             Ok (not_allowed "study notes require a study presentation")
         | Ok declaration_id ->
             let asked_for = Option.map (fun keeper ->
               {Lane_addon_asks.keeper; called = Lane_addon_instance.keeper_called m e
                 ~keeper_name:(Keeper_id.Keeper_name.to_string keeper)}) keeper in
             match Lane_addon_asks.ask ~ask_id:request_id ~declaration_id ~title:e.Lane_addon_instance.package.title ~questions
                 ?context ~study_notes ?asked_for ~visibility:e.Lane_addon_instance.visibility
                 ~asked_at:(Time_compat.now ()) () with
             | Error reason -> Ok (not_allowed reason)
             | Ok asked ->
                 let failed detail = Lane_addon_instance.Ask_record_failed {request_id; detail} in
                 let* recorded = Lane_addon_instance.offload (fun () -> Lane_addon_asks.record m.Lane_addon_instance.store asked) |> Result.map_error failed in
                 match recorded with
                 | Lane_addon_asks.Id_reused -> Ok (Deliver (`Assoc ["status", `String "request_id_reused"]))
                 | Lane_addon_asks.Recorded | Lane_addon_asks.Already_recorded ->
                     let* rows = Lane_addon_instance.offload (fun () -> Lane_addon_asks.rows m.Lane_addon_instance.store ~declaration_id)
                       |> Result.map_error failed in
                     (* The answer is delivered only once the operator answered or
                        the package withdrew (RFC operator-quiz §4.4). *)
                     match List.assoc_opt request_id rows with
                     | None -> Error (failed "the recorded question has no row")
                     | Some (_, Keeper_ask.Open) ->
                         Ok (Wait Lane_addon_instance.Awaiting_operator)
                     | Some (_, Keeper_ask.Answered_by {answers; responder; answered_at}) ->
                         Ok (Deliver (`Assoc ["status", `String "answered";
                           "answers", `List (List.map Keeper_ask.answer_to_json answers);
                           "responder", Keeper_ask.responder_to_json responder;
                           "answered_at", `Float answered_at]))
                     | Some (_, Keeper_ask.Withdrawn_because {reason; withdrawn_at}) ->
                         Ok (Deliver (`Assoc ["status", `String "withdrawn"; "reason", `String reason;
                           "withdrawn_at", `Float withdrawn_at])))
    | Lane_addon_host_request.Withdraw_ask {request_id; ask_id; reason} ->
        (match asker with
         | Error reason -> Ok (not_allowed reason)
         | Ok declaration_id ->
             let* outcome = Lane_addon_instance.offload (fun () ->
                 Lane_addon_asks.withdraw m.Lane_addon_instance.store ~declaration_id ~ask_id ~reason ~now:(Time_compat.now ()))
               |> Result.map_error (fun detail -> Lane_addon_instance.Ask_record_failed {request_id; detail}) in
             match outcome with
             | Lane_addon_asks.Withdrawn | Lane_addon_asks.Was_withdrawn ->
                 record_resolved_host_ask e ask_id;
                 Ok (Deliver (`Assoc ["status", `String "withdrawn"]))
             | Lane_addon_asks.Was_answered ->
                 record_resolved_host_ask e ask_id;
                 Ok (Deliver (`Assoc ["status", `String "already_answered"]))
             | Lane_addon_asks.Not_asked -> Ok (not_allowed ("the package asked no question " ^ ask_id)))
    | Lane_addon_host_request.Read_file {request_id = _; source_id; commit; path} ->
        (match Lane_addon_records.grants ~operator_owned:(Lane_addon_operator_authority.operator_owned ~configuration:e.Lane_addon_instance.configuration
            ~source_access:e.Lane_addon_instance.source_access) e.Lane_addon_instance.binding with
         | Error reason -> Ok (not_allowed reason)
         | Ok grants ->
             read_answer (Lane_addon_records.read_file ~base_path:m.Lane_addon_instance.base_path ~store:m.Lane_addon_instance.store ~grants
               ~source_id ~commit ~path))
    | Lane_addon_host_request.Storage request ->
        (match Lane_addon_instance.storage_identity e with
         | None -> Ok (not_allowed "shared storage requires an operator installation with world.shared_storage")
         | Some lane ->
             let request_id = Lane_addon_storage.request_id request in
             let fits result =
               let arguments = Lane_addon_host_request.result_arguments ~request_id ~result in
               Lane_addon_host_delivery.arguments_bytes arguments <= Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package
             in
             Ok (Deliver (Lane_addon_storage.perform ~base_path:m.Lane_addon_instance.base_path ~lane ~fits request)))
    | Lane_addon_host_request.Read_result {request_id; original_request_id; source_id; sha256; offset} ->
        (match Lane_addon_instance.offload (fun () -> Lane_addon_host_delivery.read ~store:m.Lane_addon_instance.store ~owner ~request_id
            ~original_request_id ~source_id ~sha256 ~offset ~max_bytes:(Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package)) with
         | Ok body -> Ok (Deliver body)
         | Error (Lane_addon_host_delivery.Refused reason) -> Ok (not_allowed reason)
         | Error (Storage_failed detail) -> Error (Lane_addon_instance.Result_delivery_failed {request_id; detail}))
    | Lane_addon_host_request.Web_search {request_id = _; query; limit} ->
        (match e.Lane_addon_instance.package.web_search, !web_search_runner with
         | false, _ ->
             Ok (not_allowed "the package manifest does not declare [world] web_search = true")
         | true, None -> Error Lane_addon_instance.No_web_search_runner
         | true, Some run ->
             (match run ~access:e.Lane_addon_instance.source_access ~query ~limit with
              | Ok envelope ->
                  Ok (Deliver (Lane_addon_search_result.result_to_json envelope))
              | Error detail ->
                  Ok (not_allowed ("host web search failed: " ^ detail)))) in
  let try_request ~running_at_start request =
    let request_id = Lane_addon_host_request.request_id request in
    let* retained = Lane_addon_instance.offload (fun () -> Lane_addon_host_delivery.restore ~store:m.Lane_addon_instance.store ~owner ~request
        ~max_bytes:(Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package))
      |> Result.map_error (function
        | Lane_addon_host_delivery.Refused detail | Storage_failed detail -> Lane_addon_instance.Result_delivery_failed {request_id; detail}) in
    check_live ();
    match retained with Some arguments -> Ok (Restore arguments) | None -> produce ~running_at_start request in
  let deliver_arguments request arguments =
    let request_id=Lane_addon_host_request.request_id request in
    let* () = if e.Lane_addon_instance.stopping || (current_owner ()).authority <> owner.authority then
        Error (Lane_addon_instance.Result_delivery_failed {request_id; detail="installation authority changed before result delivery"})
      else Ok () in
    let* answer = port.Lane_addon_instance.deliver ~arguments
      |> Result.map_error (fun detail -> Lane_addon_instance.Result_delivery_failed {request_id; detail}) in
    let* accepted=Lane_addon_host_request.accepted_of_json answer
      |> Result.map_error (fun detail -> Lane_addon_instance.Result_delivery_failed {request_id; detail}) in
    if accepted && not e.Lane_addon_instance.stopping && (current_owner ()).authority=owner.authority then (match request with
      | Lane_addon_host_request.Exact_output _ ->
        (* The worker has committed its result and released the RPC lock.
           Only signal here. The instance owner remains the sole writer. *)
        Lane_addon_instance.host_event e Host_progress.Accepted;
        Lane_addon_instance.publish_owner_event ~root:(Lane_addon_store.root m.Lane_addon_instance.store) ~package_id:e.Lane_addon_instance.package.id
          (Lane_addon_instance.Exact_result_delivered {installation_id=Lane_addon_instance.installation_id e;instance_id=e.Lane_addon_instance.instance_id;request_id})
      | Lane_addon_host_request.Read_records _ | Read_file _ | Read_result _ | Ask _
      | Lane_addon_host_request.Withdraw_ask _ | Lane_addon_host_request.Web_search _ | Storage _ -> ());
    Ok () in
  (* The package's [max_reply_bytes] bounds the arguments object sent to the
     worker. Its JSON-RPC envelope is outside that bound. *)
  let deliver request result =
    let request_id = Lane_addon_host_request.request_id request in
    let* arguments = Lane_addon_instance.offload (fun () -> Lane_addon_host_delivery.arguments ~store:m.Lane_addon_instance.store ~owner ~request
        ~max_bytes:(Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package) ~result)
      |> Result.map_error (function
        | Lane_addon_host_delivery.Refused detail | Storage_failed detail -> Lane_addon_instance.Result_delivery_failed {request_id; detail}) in
    deliver_arguments request arguments in
  (* One request from its retained result or its work to its delivery. *)
  let run_request ~position request ~running_at_start =
    let request_id = Lane_addon_host_request.request_id request in
    let settled request_end =
      (match request_end with
       | Request_delivered ->
           (* Delivery can come straight from a saved result. *)
           revise_wait request_id None;
           Hashtbl.replace delivered request_id ()
       | Request_waiting _ | Request_failed _ ->
           (* Tried at most once per cycle, so it cannot keep a cycle running. *)
           Hashtbl.replace tried request_id ());
      ends := (position, request_end) :: !ends;
      Ok () in
    let attempted =
      let* attempt = try_request ~running_at_start request in
      match attempt with
      | Restore arguments ->
          Result.map (fun () -> Request_delivered) (deliver_arguments request arguments)
      | Deliver result ->
          Result.map (fun () -> Request_delivered) (deliver request result)
      | Wait reason ->
          (match reason with
           | Lane_addon_instance.Exact_waiting exact -> revise_wait request_id (Some exact)
           | Lane_addon_instance.Awaiting_operator | Lane_addon_instance.Source_unavailable _ -> ());
          Ok (Request_waiting {request_id; reason}) in
    match attempted with
    | Ok request_end -> settled request_end
    | Error ((Lane_addon_instance.Exact_record_failed _ | Lane_addon_instance.Ask_record_failed _ | Lane_addon_instance.Result_delivery_failed _) as issue) ->
        (* Restoring a retained result can fail before reaching the runner.
           This request is no longer on its previous hold. Leave its siblings alone. *)
        revise_wait request_id None;
        settled (Request_failed issue)
    | Error ((Lane_addon_instance.Listing_failed _ | Lane_addon_instance.Listing_refused _ | Lane_addon_instance.Relisted_delivered_request _
            | Lane_addon_instance.No_exact_runner | Lane_addon_instance.No_web_search_runner) as issue) ->
        Error issue in
  (* The exact requests this cycle read in its listings. *)
  let listed_exact = ref [] in
  let step request =
    check_live ();
    let request_id = Lane_addon_host_request.request_id request in
    (match request with
     | Lane_addon_host_request.Exact_output _ -> listed_exact := request_id :: !listed_exact
     | Lane_addon_host_request.Read_records _ | Read_file _ | Read_result _ | Ask _
     | Lane_addon_host_request.Withdraw_ask _ | Lane_addon_host_request.Web_search _ | Storage _ -> ());
    let position = !reached in
    incr reached;
    if Hashtbl.mem delivered request_id then Lane_addon_host_walk.Halt (Lane_addon_instance.Relisted_delivered_request request_id)
    else if Hashtbl.mem tried request_id then Lane_addon_host_walk.Skip
    else match request with
      | Lane_addon_host_request.Exact_output _ ->
          Lane_addon_host_walk.Beside (run_request ~position request)
      | Lane_addon_host_request.Read_records _ | Read_file _ | Read_result _ | Ask _
      | Lane_addon_host_request.Withdraw_ask _ | Lane_addon_host_request.Web_search _ | Storage _ ->
          Lane_addon_host_walk.Here (run_request ~position request) in
  let window = e.Lane_addon_instance.host_listing in
  let after, revisit = match window with
    | From_start | Recheck_head _ -> None, false
    | Continue_after page -> Some page.id, page.revisit
    | Resume_tail {id; head_pending} ->
        (* Begin_walk consumed the request for the tail. Restore the hint
           for the next walk, even if this listing fails. *)
        if head_pending then Lane_addon_instance.host_event e Host_progress.Request;
        Some id, true in
  let next_page = ref None and repeat = ref false in
  (* Only a new head can tell us whether the worker has finished making
     requests. It may finish one with an id below the cursor of this walk. *)
  let preparing = ref e.Lane_addon_instance.host_status.preparing in
  let rec pass ~pass_num =
    check_live ();
    (* One listing is what the worker answers in the package's
       host_request_listing. A Pages worker is read one page at a time, as the
       walk reaches each. Every page lists ids above the last id of the page
       before it. Only an empty page ends it. *)
    let read ~after =
      check_live ();
      port.Lane_addon_instance.list_requests ~after |> Result.map_error (fun detail -> Lane_addon_instance.Listing_failed detail) in
    let refused result = Result.map_error (fun detail -> Lane_addon_instance.Listing_refused detail) result in
    let pages_read = ref 0 in
    let rec page ~after =
      let* answer = read ~after in
      let* requests = match after with
        | Some _ -> Lane_addon_host_request.page_of_json ~after answer |> refused
        | None ->
            let+ head = Lane_addon_host_request.first_page_of_json answer |> refused in
            preparing := head.preparing;
            head.requests in
      Ok (match requests with
        | [] -> Lane_addon_host_walk.Done
        | first :: rest ->
            incr pages_read;
            let last = List.fold_left (fun _ request -> request) first rest in
            Lane_addon_host_walk.Page (first, rest, fun () ->
              if !pages_read >= max_host_cycle_pages then (
                next_page := Some (Lane_addon_host_request.request_id last);
                Ok Lane_addon_host_walk.Done)
              else page ~after:(Some (Lane_addon_host_request.request_id last)))) in
    let* listing = match e.Lane_addon_instance.package.host_request_listing with
      | Lane_addon_types.Pages -> page ~after
      | Lane_addon_types.One_answer ->
          let* answer = read ~after:None in
          let* requests = Lane_addon_host_request.listing_of_json answer |> refused in
          Ok (match requests with
            | [] -> Lane_addon_host_walk.Done
            | first :: rest -> Lane_addon_host_walk.Page (first, rest, fun () -> Ok Lane_addon_host_walk.Done)) in
    let delivered_before = Hashtbl.length delivered in
    (* The pass keeps the count it started with (RFC 3.2). *)
    match Lane_addon_host_walk.walk ~max_in_flight:e.Lane_addon_instance.max_exact_in_flight
        ~propagates:(function Host_cycle_stopped -> true | _ -> false) ~step listing with
    | Some issue -> Error issue
    | None ->
        if Option.is_some !next_page then Ok ()
        else if Hashtbl.length delivered > delivered_before then
          if Option.is_some after || pass_num >= max_host_cycle_passes then (
            repeat := true;
            Ok ())
          else pass ~pass_num:(pass_num + 1)
        else Ok () in
  let outcome = try pass ~pass_num:1 with Host_cycle_stopped -> Ok () in
  (* Only a cycle that read the listing from its start to its end knows which
     requests are gone. *)
  (match window, !next_page, outcome with
   | (From_start | Recheck_head _), None, Ok () when not !preparing && not e.Lane_addon_instance.stopping ->
       Lane_addon_exact_rings.keep_only e.Lane_addon_instance.exact_rings !listed_exact
   | (From_start | Recheck_head _ | Continue_after _ | Resume_tail _), (None | Some _), (Ok () | Error _) -> ());
  let in_order = List.sort (fun (left, _) (right, _) -> Int.compare left right) !ends |> List.map snd in
  let resolved_asks = Option.value e.Lane_addon_instance.host_cycle_resolved_asks ~default:String_set.empty in
  let waiting = List.filter_map (function
    | Request_waiting {request_id; reason} ->
      (match reason with
       | Lane_addon_instance.Awaiting_operator when String_set.mem request_id resolved_asks -> None
       | Lane_addon_instance.Awaiting_operator | Lane_addon_instance.Source_unavailable _ | Lane_addon_instance.Exact_waiting _ ->
         Some (request_id, reason))
    | Request_delivered | Request_failed _ -> None) in_order in
  let waiting, omitted_waits =
    let previous = e.Lane_addon_instance.host_status in
    match window, !next_page with
    | From_start, _ | Recheck_head _, None -> waiting, false
    | Recheck_head {resume_after}, Some last when String.compare last resume_after < 0 ->
        (* The hint was for the head. Keep the earliest retry outside
           that range until the tail and the subsequent full pass finish. *)
        let later = List.filter (fun (id, _) -> String.compare id last > 0) previous.waiting in
        waiting @ earliest_slot_wait later, true
    | Recheck_head _, Some _ -> waiting, false
    | (Continue_after _ | Resume_tail _), None -> previous.waiting @ waiting, previous.omitted_waits
    | (Continue_after _ | Resume_tail _), Some _ ->
        let kept = earliest_slot_wait previous.waiting in
        kept @ waiting, previous.omitted_waits || List.compare_lengths kept previous.waiting < 0 in
  let exact_waiting = List.filter_map (function
    | _, Lane_addon_instance.Exact_waiting exact -> Some exact
    | _, (Lane_addon_instance.Awaiting_operator | Lane_addon_instance.Source_unavailable _) -> None) waiting in
  let request_issue = List.find_map (function
    | Request_failed issue -> Some issue
    | Request_delivered | Request_waiting _ -> None) in_order in
  let previous = e.Lane_addon_instance.host_status.Lane_addon_instance.issue in
  let current = match outcome with Ok () -> request_issue | Error issue -> Some issue in
  e.Lane_addon_instance.host_status <- { Lane_addon_instance.cycles = e.Lane_addon_instance.host_status.Lane_addon_instance.cycles + 1;
    preparing = !preparing; waiting; omitted_waits; exact_waiting;
    observed_at = Some (Time_compat.now ()); issue = current; rechecked = Hashtbl.create 4 };
  log_host_issue_change e ~previous ~current;
  if Result.is_error outcome then e.Lane_addon_instance.host_listing <- From_start
  else if not e.Lane_addon_instance.stopping then (
    let requested = match e.Lane_addon_instance.host_progress with
      | Host_progress.Walking (again, _) | Batching again | Finishing again -> again
      | Requested -> true | Quiet | Retired -> false in
    match window, !next_page with
    | Recheck_head {resume_after}, Some id ->
        e.Lane_addon_instance.host_listing <-
          Resume_tail {id=max id resume_after; head_pending=requested};
        if not requested then Lane_addon_instance.host_event e Host_progress.Request
    | (From_start | Continue_after _ | Resume_tail _), Some id ->
        let progressed = Hashtbl.length delivered > 0 in
        e.Lane_addon_instance.host_listing <-
          (if requested then Recheck_head {resume_after=id}
           else Continue_after {id; revisit = revisit || progressed});
        if progressed && not requested then Lane_addon_instance.host_event e Host_progress.Request
    | (From_start | Continue_after _ | Recheck_head _ | Resume_tail _), None ->
        e.Lane_addon_instance.host_listing <- From_start;
        if !repeat || revisit then Lane_addon_instance.host_event e Host_progress.Request)

(* RFC operator-quiz §4.6. An answer is a host event (§4.4, event 3); a worker
   that is down lists the question again when it starts and receives the
   answer then. *)
let answer_installation_question ~config ~declaration_id ~ask_id ~submissions ~responder =
  Eio_context.run_on_owner_domain (fun () ->
    let m = Lane_addon_instance.manager config in
    let result = Lane_addon_instance.offload (fun () ->
      Lane_addon_asks.answer m.Lane_addon_instance.store ~declaration_id ~ask_id ~submissions ~responder ~now:(Time_compat.now ())) in
    (match result with
     | Ok _ ->
         List.iter (fun e -> match e.Lane_addon_instance.configuration with
           | Some owner when String.equal owner.Lane_addon_retained_binding.id declaration_id && uses_host_requests e.Lane_addon_instance.package ->
               record_resolved_host_ask e ask_id;
               Lane_addon_instance.wake_host e
           | Some _ | None -> ()) (Lane_addon_instance.entries m)
     | Error _ -> ());
    result)

type study_address = string * Lane_addon_presentation.study
type question_target =
  | Study of study_address
  | Study_waiting
  | Study_disabled
  | Package of { addon_id : string; answer_instance_id : string option }
type question_group = {
  declaration_id : string;
  rows : Lane_addon_asks.row list;
  target : question_target option;
}

let serving_question_worker ~readable live declaration_id =
  let belongs (entry : Lane_addon_instance.entry) =
    match entry.configuration with
    | Some owner -> String.equal owner.id declaration_id
        && readable entry.visibility
    | None -> false in
  match List.filter belongs live with
  | [] | _ :: _ :: _ -> None
  | [entry] ->
    match Lane_addon_instance.readiness entry with
    | Ready _ when not entry.observation_failed -> Some entry
    | Ready _ | Unready _ | Gone -> None

let study_of_worker (entry : Lane_addon_instance.entry) =
  Option.map (fun study -> entry.instance_id, study) entry.package.presentation.study

(* A declaration describes the answering screen even before a worker
   starts. It never supplies a result address. The configuration reader
   already omits ambiguous ids. *)
let declared_studies (m : Lane_addon_instance.manager) =
  match m.configuration_status with
  | None -> Study_by_id.empty
  | Some reading ->
      List.fold_left (fun studies (d : Lane_addon_config.declaration) ->
          if d.package.operator_asks && Option.is_some d.package.presentation.study then
            Study_by_id.add d.id (if d.enabled then Study_waiting else Study_disabled) studies
          else studies) Study_by_id.empty reading.snapshot.declarations

let question_group ~(reader : Lane_addon_visibility.reader) ~studies live declaration_id rows =
  let readable = Lane_addon_visibility.reads reader in
  let target =
    match serving_question_worker ~readable live declaration_id with
    | None ->
        (match reader.access with
         | Lane_addon_sources.Operator_configuration -> Study_by_id.find_opt declaration_id studies
         | Keeper _ | Unauthenticated -> None)
    | Some entry ->
        match study_of_worker entry, reader.access with
        | Some address, Lane_addon_sources.Operator_configuration -> Some (Study address)
        | Some _, (Keeper _ | Unauthenticated) -> None
        | None, access ->
            (* The package link is public on a shared question. An operator
               may also need to distinguish a replacement from a worker that
               has started but has not yet published its first observation. *)
            let answer_instance_id = match access with
              | Operator_configuration when entry.seq > 0 -> Some entry.instance_id
              | Operator_configuration | Keeper _ | Unauthenticated -> None in
            Some (Package {addon_id = entry.package.id; answer_instance_id})
  in
  {declaration_id; rows; target}

let installation_questions ~config ~(reader : Lane_addon_visibility.reader) =
  Eio_context.run_on_owner_domain (fun () ->
    let m = Lane_addon_instance.manager config in
    let store = m.Lane_addon_instance.store in
    match reader.access with
    | Lane_addon_sources.Operator_configuration ->
        let* groups = Lane_addon_instance.offload (fun () -> Lane_addon_asks.all_rows store) in
        let live = Lane_addon_instance.entries m in
        let studies = declared_studies m in
        Ok (List.map (fun (declaration_id, rows) ->
            question_group ~reader ~studies live declaration_id rows) groups)
    | Keeper _ | Unauthenticated ->
        (* Do not open a log for an installation the reader cannot see.
           A public replacement may share a log with private questions. *)
        let visible () =
          List.fold_left (fun ids (id, visibility) ->
              if Lane_addon_visibility.reads reader visibility then String_set.add id ids else ids)
            String_set.empty m.configuration_visibility in
        let ids = String_set.elements (visible ()) in
        let* groups = Lane_addon_instance.offload (fun () ->
            Masc_result_list.map (fun declaration_id ->
                let* rows = Lane_addon_asks.rows store ~declaration_id
                  |> Result.map_error (fun _ -> "could not read installation questions") in
                Ok (declaration_id, rows)) ids) in
        (* The configuration may have changed during I/O. No study addresses
           or individual answer receipts leave the operator's session. *)
        let current = visible () in
        let live = Lane_addon_instance.entries m in
        Ok (List.filter_map (fun (declaration_id, rows) ->
            if not (String_set.mem declaration_id current) then None
            else
              let rows = List.filter (fun (_, ((ask : Lane_addon_asks.ask), _)) ->
                  Lane_addon_visibility.reads reader ask.visibility) rows in
              match rows with
              | [] -> None
              | _ :: _ -> Some (question_group ~reader ~studies:Study_by_id.empty live declaration_id rows)) groups))

type study_status =
  | Installation of study_address option
  | Missing_question
  | Open_question
  | Withdrawn_question
  | Answered_question of study_address option

let installation_study ~config ~access ~declaration_id ~ask_id =
  match access with
  | Lane_addon_sources.Keeper _ | Unauthenticated -> Ok Missing_question
  | Operator_configuration ->
    Eio_context.run_on_owner_domain (fun () ->
      let m = Lane_addon_instance.manager config in
      (* Read the worker after any log I/O. A replacement may have taken
         over while the owner domain was free to handle another request. *)
      let current () =
        let readable = Lane_addon_visibility.can_read access in
        Option.bind (serving_question_worker ~readable (Lane_addon_instance.entries m) declaration_id)
          study_of_worker in
      match ask_id with
      | None -> Ok (Installation (current ()))
      | Some id ->
        let* question = Lane_addon_instance.offload (fun () ->
          let* rows = Lane_addon_asks.rows m.store ~declaration_id in
          Ok (List.assoc_opt id rows)) in
        Ok (match question with
          | None -> Missing_question
          | Some (_, Keeper_ask.Open) -> Open_question
          | Some (_, Keeper_ask.Withdrawn_because _) -> Withdrawn_question
          | Some (_, Keeper_ask.Answered_by _) -> Answered_question (current ())))
