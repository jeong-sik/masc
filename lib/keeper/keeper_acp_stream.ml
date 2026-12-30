module Blocks = Keeper_acp_blocks
module Delivery = Keeper_acp_delivery
module Host = Keeper_official_client_host
module Receipts = Keeper_official_client_tool_receipts

(* ── SSE stream projection ────────────────────────────────────────────────── *)

let should_fence_tool_call_started
      ?(server_isolation = Runtime_acp_driver.Shared_or_multi_server)
      ~native_posture
      ~mcp_server_name
      ~allowed_tool_names
      (identity : Runtime_acp_protocol.tool_call_identity)
  =
  (* Pinned MASC MCP tools report their own exact effect boundary via
     Host.dynamic_tools, and MASC-managed lazy MCP schema reads are read-only
     metadata lookups. Any foreign/unpinned MCP call, unqualified
     Implicit_mcp_kind call under Shared_or_multi_server isolation, or
     posture-disallowed native CLI tool fences same-turn retry. *)
  match identity with
  | (Runtime_acp_protocol.Mcp_tool _ | Runtime_acp_protocol.Managed_mcp_schema_read _) as mcp_or_schema ->
    not
      (Runtime_acp_permission.should_allow_tool_call
         ~server_isolation
         ~policy:(Runtime_acp_permission.Allow_masc_mcp_only { mcp_server_name; allowed_tool_names })
         mcp_or_schema)
  (* These leave nothing outside the host's session, so a retry after them
     repeats no effect. *)
  | Runtime_acp_protocol.Host_session_tool
      { tool =
          ( Runtime_acp_protocol.Plan_list
          | Runtime_acp_protocol.Mcp_tool_search
          | Runtime_acp_protocol.Session_wait
          | Runtime_acp_protocol.Saved_result_read
          | Runtime_acp_protocol.Context_compaction )
      ; name = _
      } -> false
  | Runtime_acp_protocol.Native_tool { kind; _ } ->
    (match native_posture with
     | Runtime_native_tools.Native_full -> true
     | Runtime_native_tools.Native_read -> not (Runtime_acp_tool_frame.is_read_only_kind kind)
     | Runtime_native_tools.Native_none -> true)
;;

type stream_projection =
  { on_acp_event : Runtime_acp_protocol.stream_event -> unit
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool
  ; on_tool_finished : call_id:string -> unit
  ; finish :
      stop_reason:Agent_core.Types.stop_reason
      -> usage:Agent_core.Types.api_usage option
      -> unit
  ; observed_tool_calls : unit -> Yojson.Safe.t
  }

let completion_of_acp_tool_status
  : Runtime_acp_protocol.tool_call_status -> Runtime_native_tools.completion option
  = function
  | Runtime_acp_protocol.Tool_pending | Runtime_acp_protocol.Tool_in_progress -> None
  | Runtime_acp_protocol.Tool_completed ->
    Some { Runtime_native_tools.outcome = Completion_reported; exit_code = None }
  | Runtime_acp_protocol.Tool_failed ->
    Some { Runtime_native_tools.outcome = Error_reported; exit_code = None }
  | Runtime_acp_protocol.Tool_other_status s ->
    Some { Runtime_native_tools.outcome = Unrecognized_status s; exit_code = None }
;;

let given text = if String.trim text = "" then None else Some text

let native_observation_of_acp ~tool_call_id ~title ~name : Runtime_native_tools.observation =
  let identity =
    Option.map (fun id -> Runtime_native_tools.Call_id id) (given tool_call_id)
  in
  let tool_name =
    match Option.bind name given with
    | Some _ as name -> name
    | None -> given (String.trim title)
  in
  { Runtime_native_tools.identity; tool_name; origin = Runtime_native_tools.Built_in }
;;

(* ── What a turn tells, and to whom ───────────────────────────────────────── *)

(* A listener that fails does not end the turn it listens to. *)
let tell_listener listener news =
  Option.iter
    (fun listen ->
       try listen news with
       | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
       | exn ->
         Llm_provider.Reserved_exn.reraise_if_reserved exn;
         Log.Runtime_agent.warn
           "ACP Keeper stream callback raised (error=%s)"
           (Printexc.to_string exn))
    listener
;;

let tell_notice ~keeper_name ~raw_trace_run ~on_client_event ~on_event = function
  | Blocks.Stream event -> tell_listener on_event event
  | Blocks.Native_started { index = _; observation } ->
    Host.record_raw_native_tool ~keeper_name ~raw_trace_run ~phase:`Started observation
  | Blocks.Native_ended ({ index; observation }, completion) ->
    Host.record_raw_native_tool ~keeper_name ~raw_trace_run ~phase:`Finished observation;
    tell_listener
      on_client_event
      (Keeper_client_event.Native_tool_completion
         { block_index = index
         ; tool_call_id = Runtime_native_tools.call_id observation
         ; completion
         })
;;

type turn =
  { mutable blocks : Blocks.t (* changed only inside [Delivery.step] *)
  ; delivery : Blocks.notice Delivery.t
  ; receipts : Receipts.t option
  }

let show turn move =
  Delivery.step turn.delivery (fun () ->
    let blocks, notices = move turn.blocks in
    turn.blocks <- blocks;
    notices, ());
  Delivery.deliver turn.delivery
;;

(* ── Calls of the Keeper's tools ──────────────────────────────────────────── *)

let end_own_call turn receipts ~call_id =
  let was_open =
    Delivery.step turn.delivery (fun () ->
      match Blocks.end_own_call ~call_id turn.blocks with
      | None -> [], false
      | Some (blocks, notices) ->
        turn.blocks <- blocks;
        notices, true)
  in
  if was_open then Option.iter (fun receipts -> Receipts.finish receipts ~call_id) receipts;
  Delivery.deliver turn.delivery
;;

let start_own_call turn ~call_id ~tool_name ~arguments =
  let opened =
    Delivery.step turn.delivery (fun () ->
      match Blocks.open_own_call ~call_id ~tool_name ~arguments turn.blocks with
      | None -> [], None
      | Some (blocks, notices, index) ->
        turn.blocks <- blocks;
        notices, Some index)
  in
  (* The call does not run, so nobody else ends it. *)
  let withdraw receipts exn =
    let backtrace = Printexc.get_raw_backtrace () in
    let end_call () = end_own_call turn receipts ~call_id in
    (match Fs_compat.execution_context () with
     | Fs_compat.Eio_fiber -> Eio.Cancel.protect end_call
     | Fs_compat.Non_eio -> end_call ());
    Printexc.raise_with_backtrace exn backtrace
  in
  match opened with
  | None -> false
  | Some block_index ->
    (match
       Option.iter
         (fun receipts -> Receipts.start receipts ~call_id ~block_index)
         turn.receipts
     with
     | exception exn -> withdraw None exn
     | () ->
       (* The post-hook reports a committed result directly to the collector.
          If another fiber is delivering host frames, enqueueing the start
          alone lets a fast call report its result before its block exists. *)
       let deliver =
         match turn.receipts with
         | Some _ -> Delivery.settle
         | None -> Delivery.deliver
       in
       (match deliver turn.delivery with
        | exception exn -> withdraw turn.receipts exn
        | () -> true))
;;

(* ── Calls the host reports ───────────────────────────────────────────────── *)

let show_call_report turn ~call_id ~title ~raw_input ~identity ~completion =
  match (identity : Runtime_acp_protocol.tool_call_identity option) with
  | Some (Native_tool { name; _ } | Host_session_tool { name; _ }) ->
    let observation = native_observation_of_acp ~tool_call_id:call_id ~title ~name in
    show
      turn
      (Blocks.native_reported
         ~call_id
         ~tool_name:(Option.value observation.tool_name ~default:title)
         ~arguments:(Option.value raw_input ~default:(`Assoc []))
         ~observation
         ~completion)
  | Some (Mcp_tool _ | Managed_mcp_schema_read _) | None ->
    Option.iter
      (fun completion -> show turn (Blocks.native_ended ~call_id completion))
      completion
;;

(* An update may leave out the title the first report had. *)
let title_of_update ~title ~(identity : Runtime_acp_protocol.tool_call_identity option) =
  let name =
    match identity with
    | Some (Native_tool { name; _ } | Host_session_tool { name; _ }) -> name
    | Some (Mcp_tool _ | Managed_mcp_schema_read _) | None -> None
  in
  match Option.bind title given, Option.bind name given with
  | Some title, _ -> title
  | None, Some name -> name
  | None, None -> "tool_call"
;;

let make_stream_projection
      ~driver
      ~mcp_server_name
      ~server_isolation
      ~keeper_name
      ~raw_trace_run
      ~model
      ~session_id
      ~turn_count
      ~official_turn
      ~position
      ~native_posture
      ~allowed_tool_names
      ~receipts
      ~observe_own_call
      ~observe_session_work
      ~observe_activity
      ~on_session_meta_updated
      ~on_client_event
      ~on_usage_report
      ~on_event
  : stream_projection
  =
  let message_id = Keeper_acp_usage.provider_turn_identity ~session_id ~turn_count in
  let turn =
    { blocks = Blocks.create ~message_id ~model
    ; delivery =
        Delivery.create
          ~tell:(tell_notice ~keeper_name ~raw_trace_run ~on_client_event ~on_event)
    ; receipts
    }
  in
  let has_nonzero_usage = ref false in
  let report_usage raw =
    Option.iter
      (fun report ->
         Keeper_acp_usage.client_usage_report
           ~driver
           ~official_turn
           ~response_id:message_id
           ~model
           ~conversation_id:session_id
           ~position
           raw
         |> Option.iter (fun sample ->
           match sample.Keeper_client_usage_report.count with
           | Running_count { input_tokens = 0; output_tokens = 0; _ } ->
             if not !has_nonzero_usage then report sample
           | Running_count _ ->
             has_nonzero_usage := true;
             report sample
           | Count_replaced -> report sample))
      on_usage_report
  in
  (* What one report of a call says about the attempt. A call that may have
     reached outside holds the attempt until the host says it was work on its own
     session, which Muse Code does only once the prompt is over; until then it
     counts as activity too, through the attempt's effect. A compaction is not
     activity: the host does it on its own, and the model may not have answered. *)
  let observe_call ~tool_call_id identity =
    match identity with
    (* No frame says what this call is: it has no id, its start was never
       reported, or the client no longer tracks it. *)
    | None -> observe_own_call ~call_id:tool_call_id
    | Some identity
      when should_fence_tool_call_started
             ~server_isolation
             ~native_posture
             ~mcp_server_name
             ~allowed_tool_names
             identity -> observe_own_call ~call_id:tool_call_id
    | Some (Runtime_acp_protocol.Host_session_tool { tool = Runtime_acp_protocol.Context_compaction; name = _ }) ->
      observe_session_work ~call_id:tool_call_id
    | Some
        (Runtime_acp_protocol.Host_session_tool
           { tool =
               ( Runtime_acp_protocol.Plan_list
               | Runtime_acp_protocol.Mcp_tool_search
               | Runtime_acp_protocol.Session_wait
               | Runtime_acp_protocol.Saved_result_read )
           ; name = _
           }) ->
      observe_session_work ~call_id:tool_call_id;
      observe_activity ()
    | Some (Runtime_acp_protocol.Mcp_tool _ | Runtime_acp_protocol.Managed_mcp_schema_read _ | Runtime_acp_protocol.Native_tool _) ->
      observe_activity ()
  in
  let on_acp_event : Runtime_acp_protocol.stream_event -> unit = function
    | Text_delta { text; message_id = _ } ->
      observe_activity ();
      show turn (Blocks.write Text text)
    | Thought_delta thought ->
      observe_activity ();
      show turn (Blocks.write Thinking thought)
    | Media_output media ->
      observe_activity ();
      show turn (Blocks.picture media)
    | Usage_updated
        { prompt_tokens = Some input_tokens
        ; completion_tokens = Some output_tokens
        ; cached_tokens
        ; cached_write_tokens
        ; thought_tokens
        ; total_tokens
        ; used = _
        ; size = _
        } ->
      report_usage
        { Runtime_acp_usage.empty_usage with
          input_tokens = Some input_tokens
        ; output_tokens = Some output_tokens
        ; cached_read_tokens = cached_tokens
        ; cached_write_tokens
        ; thought_tokens
        ; total_tokens
        }
    | Usage_updated _ -> ()
    | Tool_call_started { tool_call_id = call_id; title; kind = _; status; raw_input; identity }
      ->
      let identity = Some identity in
      observe_call ~tool_call_id:call_id identity;
      show_call_report
        turn
        ~call_id
        ~title
        ~raw_input
        ~identity
        ~completion:(completion_of_acp_tool_status status)
    | Tool_call_updated
        { tool_call_id = call_id
        ; title
        ; kind = _
        ; status
        ; raw_input
        ; raw_output = _
        ; media_outputs
        ; identity
        } ->
      observe_call ~tool_call_id:call_id identity;
      (* Before the pictures: a picture ends every open call without its outcome. *)
      show_call_report
        turn
        ~call_id
        ~title:(title_of_update ~title ~identity)
        ~raw_input
        ~identity
        ~completion:(Option.bind status completion_of_acp_tool_status);
      List.iter (fun media -> show turn (Blocks.picture_of_call ~call_id media)) media_outputs
    | (Mode_updated _ | Config_options_updated _) as meta -> on_session_meta_updated meta
  in
  { on_acp_event
  ; on_tool_started =
      (fun ~call_id ~tool_name ~arguments ->
        observe_activity ();
        start_own_call turn ~call_id ~tool_name ~arguments)
  ; on_tool_finished = (fun ~call_id -> end_own_call turn receipts ~call_id)
  ; finish =
      (fun ~stop_reason ~usage ->
        show turn (Blocks.finish ~stop_reason ~usage);
        Delivery.settle turn.delivery)
  ; observed_tool_calls =
      (fun () -> Delivery.step turn.delivery (fun () -> [], Blocks.calls_json turn.blocks))
  }
;;
