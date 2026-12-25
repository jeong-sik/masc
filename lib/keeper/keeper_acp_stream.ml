module Host = Keeper_official_client_host
module Acp = Runtime_acp_client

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
     | Runtime_native_tools.Native_read -> not (Runtime_acp_tool_call.is_read_only_tool_kind kind)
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

let native_observation_of_acp ~tool_call_id ~title ~name : Runtime_native_tools.observation =
  let identity =
    if String.trim tool_call_id <> ""
    then Some (Runtime_native_tools.Call_id tool_call_id)
    else None
  in
  let tool_name =
    match name with
    | Some n when String.trim n <> "" -> Some n
    | Some _ | None ->
      let trimmed = String.trim title in
      if trimmed <> "" then Some trimmed else None
  in
  { Runtime_native_tools.identity; tool_name; origin = Runtime_native_tools.Built_in }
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
      ~on_native_action
      ~on_native_tool_completion
      ~on_usage_report
      ~on_event
  : stream_projection
  =
  let stream_mu = Stdlib.Mutex.create () in
  let message_started = ref false in
  let finished = ref false in
  let next_index = ref 0 in
  let text_index = ref None in
  let thought_index = ref None in
  let tool_indices : (string, int * bool ref) Hashtbl.t = Hashtbl.create 8 in
  let native_tool_indices : (string, int * Runtime_native_tools.observation) Hashtbl.t =
    Hashtbl.create 8
  in
  let closed_native_tool_ids : (string, unit) Hashtbl.t = Hashtbl.create 8 in
  let seen_streamed_tool_media : (string * string * string, unit) Hashtbl.t = Hashtbl.create 4 in
  let anonymous_native_blocks : (int * Runtime_native_tools.observation) list ref = ref [] in
  let emit_queue : Agent_core.Types.sse_event Queue.t = Queue.create () in
  let emit_draining = ref false in
  let drain_waiters : unit Eio.Promise.u list ref = ref [] in
  let tool_calls_rev : Yojson.Safe.t list ref = ref [] in
  let tool_calls_mu = Stdlib.Mutex.create () in
  let turn_id = Keeper_acp_usage.provider_turn_identity ~session_id ~turn_count in
  let emit event =
    Option.iter
      (fun callback ->
         try callback event with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
         | exn ->
           Llm_provider.Reserved_exn.reraise_if_reserved exn;
           Log.Runtime_agent.warn
             "ACP Keeper stream callback raised (error=%s)"
             (Printexc.to_string exn))
      on_event
  in
  let pop_drain_waiters_locked () =
    let waiters = !drain_waiters in
    drain_waiters := [];
    waiters
  in
  let resolve_drain_waiters waiters =
    List.iter (fun resolver -> Eio.Promise.resolve resolver ()) waiters
  in
  (* Enqueue events while holding [stream_mu] so FIFO order across ACP stdout
     and loopback MCP HTTP fibers is strictly preserved, then drain outside the
     lock so yielding callbacks never hold [stream_mu]. *)
  let enqueue_events_locked events =
    List.iter (fun ev -> Queue.add ev emit_queue) events;
    if Queue.is_empty emit_queue || !emit_draining
    then false
    else (
      emit_draining := true;
      true)
  in
  let drain_events_if_owner should_drain =
    if should_drain
    then (
      let owner_active = ref true in
      let rec drain () =
        let next_ev, waiters =
          Stdlib.Mutex.protect stream_mu (fun () ->
            match Queue.take_opt emit_queue with
            | Some _ as ev -> ev, []
            | None ->
              emit_draining := false;
              owner_active := false;
              None, pop_drain_waiters_locked ())
        in
        resolve_drain_waiters waiters;
        match next_ev with
        | None -> ()
        | Some ev ->
          emit ev;
          drain ()
      in
      Fun.protect
        ~finally:(fun () ->
          let waiters =
            Stdlib.Mutex.protect stream_mu (fun () ->
              if !owner_active
              then (
                emit_draining := false;
                owner_active := false;
                pop_drain_waiters_locked ())
              else [])
          in
          resolve_drain_waiters waiters)
        drain)
  in
  let rec drain_all_remaining () =
    let action =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if Queue.is_empty emit_queue && not !emit_draining
        then `Done
        else if not !emit_draining
        then (
          emit_draining := true;
          `Drain)
        else (
          let promise, resolver = Eio.Promise.create () in
          drain_waiters := resolver :: !drain_waiters;
          `Wait promise))
    in
    match action with
    | `Done -> ()
    | `Drain ->
      drain_events_if_owner true;
      drain_all_remaining ()
    | `Wait promise ->
      (match Fs_compat.execution_context () with
       | Fs_compat.Eio_fiber ->
         Eio.Promise.await promise;
         drain_all_remaining ()
       | Fs_compat.Non_eio -> ())
  in
  let ensure_message_started_locked () =
    if !message_started
    then []
    else (
      message_started := true;
      [ Agent_core.Types.MessageStart { id = turn_id; model; usage = None } ])
  in
  let close_open_text_locked () =
    match !text_index with
    | None -> []
    | Some idx ->
      text_index := None;
      [ Agent_core.Types.ContentBlockStop { index = idx } ]
  in
  let close_open_thought_locked () =
    match !thought_index with
    | None -> []
    | Some idx ->
      thought_index := None;
      [ Agent_core.Types.ContentBlockStop { index = idx } ]
  in
  let alloc_index_locked () =
    let i = !next_index in
    incr next_index;
    i
  in
  let record_tool_call_json entry =
    Stdlib.Mutex.protect tool_calls_mu (fun () -> tool_calls_rev := entry :: !tool_calls_rev)
  in
  let record_native_tool_started ~tool_call_id ~title ~name ~raw_input =
    let observation = native_observation_of_acp ~tool_call_id ~title ~name in
    let opened_anonymous_idx, is_new, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished
        then None, false, false
        else if tool_call_id <> ""
                && (Hashtbl.mem native_tool_indices tool_call_id
                    || Hashtbl.mem closed_native_tool_ids tool_call_id)
        then None, false, false
        else (
          let prefix =
            ensure_message_started_locked ()
            @ close_open_text_locked ()
            @ close_open_thought_locked ()
          in
          let idx = alloc_index_locked () in
          let anon_idx =
            if tool_call_id <> ""
            then (
              Hashtbl.replace native_tool_indices tool_call_id (idx, observation);
              None)
            else (
              anonymous_native_blocks := (idx, observation) :: !anonymous_native_blocks;
              Some idx)
          in
          let drain =
            enqueue_events_locked
              (prefix
               @ [ Agent_core.Types.ContentBlockStart
                     { index = idx
                     ; content_type = Runtime_native_tools.stream_content_type
                     ; tool_id = Runtime_native_tools.call_id observation
                     ; tool_name = observation.tool_name
                     }
                 ])
          in
          anon_idx, true, drain))
    in
    if is_new
    then (
      record_tool_call_json
        (`Assoc
            [ "call_id", `String tool_call_id
            ; "tool_name", `String (Option.value observation.tool_name ~default:title)
            ; "origin", `String "native"
            ; "arguments", Option.value raw_input ~default:(`Assoc [])
            ]);
      Option.iter
        (fun observe ->
           Runtime_native_tools.observe_exact_action
             ~official_turn
             ~observe
             observation)
        on_native_action;
      Host.record_raw_native_tool
        ~keeper_name
        ~raw_trace_run
        ~phase:`Started
        observation);
    drain_events_if_owner should_drain;
    opened_anonymous_idx
  in
  (* Records the end of native runs and tells the completion observers. It runs
     outside [stream_mu], like every callback. *)
  let report_native_ends completion runs =
    List.iter
      (fun (idx, observation) ->
         Host.record_raw_native_tool
           ~keeper_name
           ~raw_trace_run
           ~phase:`Finished
           observation;
         Option.iter
           (fun notify ->
              notify
                ~block_index:idx
                ~tool_call_id:(Runtime_native_tools.call_id observation)
                completion)
           on_native_tool_completion)
      runs
  in
  let rec take_anonymous_block target_idx acc = function
    | [] -> None, List.rev acc
    | ((idx, _) as entry) :: rest when idx = target_idx ->
      Some entry, List.rev_append acc rest
    | entry :: rest -> take_anonymous_block target_idx (entry :: acc) rest
  in
  (* Ends the one native run the client reported as finished. A call that is
     not open here, because it already ended or was never opened, ends
     nothing. For an anonymous call ([tool_call_id = ""]), only the exact block
     opened by the same one-shot terminal native event ([?anonymous_idx]) is
     closed so empty-id MCP or uncorrelated updates never close or guess among
     unrelated open anonymous blocks. *)
  let finish_native_tool ?anonymous_idx ~tool_call_id completion =
    let closed, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished
        then None, false
        else if tool_call_id = ""
        then
          (match anonymous_idx with
           | None -> None, false
           | Some target_idx ->
             (match take_anonymous_block target_idx [] !anonymous_native_blocks with
              | None, _ -> None, false
              | Some (idx, observation), rest ->
                anonymous_native_blocks := rest;
                let drain =
                  enqueue_events_locked [ Agent_core.Types.ContentBlockStop { index = idx } ]
                in
                Some (idx, observation), drain))
        else (
          match Hashtbl.find_opt native_tool_indices tool_call_id with
          | None -> None, false
          | Some (idx, observation) ->
              Hashtbl.remove native_tool_indices tool_call_id;
              Hashtbl.replace closed_native_tool_ids tool_call_id ();
              let drain =
                enqueue_events_locked [ Agent_core.Types.ContentBlockStop { index = idx } ]
              in
              Some (idx, observation), drain))
    in
    report_native_ends completion (Option.to_list closed);
    drain_events_if_owner should_drain
  in
  (* Every native run still open, oldest block first, with the stream stops
     that close them. The caller holds [stream_mu]. *)
  let close_open_native_locked () =
    let runs =
      (Hashtbl.fold
         (fun id (idx, observation) acc -> (id, idx, observation) :: acc)
         native_tool_indices []
       @ List.map (fun (idx, observation) -> "", idx, observation) !anonymous_native_blocks)
      |> List.sort (fun (_, a, _) (_, b, _) -> Int.compare a b)
    in
    Hashtbl.iter
      (fun id _ -> if id <> "" then Hashtbl.replace closed_native_tool_ids id ())
      native_tool_indices;
    Hashtbl.clear native_tool_indices;
    anonymous_native_blocks := [];
    ( List.map (fun (_, idx, observation) -> idx, observation) runs
    , List.map (fun (_, idx, _) -> Agent_core.Types.ContentBlockStop { index = idx }) runs )
  in
  (* The client moved on to its next message, so a native run still open is
     over: an agent cannot stream past a tool call before the result exists.
     Mistral Vibe's search_tool_functions reported no end of its own and stayed
     open until the turn ended while the model was already answering. *)
  let agent_message_is_arriving events_of =
    let ended, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished
        then [], false
        else
          let native_ends, native_stops = close_open_native_locked () in
          let drain = enqueue_events_locked (events_of native_stops) in
          native_ends, drain)
    in
    report_native_ends Runtime_native_tools.end_observed ended;
    drain_events_if_owner should_drain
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
  let on_acp_event = function
    | Runtime_acp_protocol.Text_delta { text = delta; message_id = _ } ->
      observe_activity ();
      agent_message_is_arriving (fun native_stops ->
          let prefix = ensure_message_started_locked () @ close_open_thought_locked () in
          let start_ev, idx =
            match !text_index with
            | Some i -> [], i
            | None ->
                let i = alloc_index_locked () in
                text_index := Some i;
                ( [ Agent_core.Types.ContentBlockStart
                      { index = i
                      ; content_type = "text"
                      ; tool_id = None
                      ; tool_name = None
                      }
                  ]
                , i )
          in
          native_stops
          @ prefix
          @ start_ev
          @ [ Agent_core.Types.ContentBlockDelta
                { index = idx; delta = Agent_core.Types.TextDelta delta }
            ])
    | Runtime_acp_protocol.Thought_delta delta ->
      observe_activity ();
      agent_message_is_arriving (fun native_stops ->
          let prefix = ensure_message_started_locked () @ close_open_text_locked () in
          let start_ev, idx =
            match !thought_index with
            | Some i -> [], i
            | None ->
                let i = alloc_index_locked () in
                thought_index := Some i;
                ( [ Agent_core.Types.ContentBlockStart
                      { index = i
                      ; content_type = "thinking"
                      ; tool_id = None
                      ; tool_name = None
                      }
                  ]
                , i )
          in
          native_stops
          @ prefix
          @ start_ev
          @ [ Agent_core.Types.ContentBlockDelta
                { index = idx; delta = Agent_core.Types.ThinkingDelta delta }
            ])
    | Runtime_acp_protocol.Media_output media ->
      observe_activity ();
      agent_message_is_arriving (fun native_stops ->
          let prefix =
            ensure_message_started_locked ()
            @ close_open_thought_locked ()
            @ close_open_text_locked ()
          in
          let idx = alloc_index_locked () in
          native_stops
          @ prefix
          @ [ Agent_core.Types.ContentBlockStart
                { index = idx
                ; content_type = "image"
                ; tool_id = None
                ; tool_name = None
                }
            ; Agent_core.Types.ContentBlockDelta
                { index = idx
                ; delta =
                    Agent_core.Types.MediaDelta
                      { media_type = media.mime_type
                      ; source =
                          Llm_provider.Types.Base64
                            (Base64.encode_string media.data_bytes)
                      }
                }
            ; Agent_core.Types.ContentBlockStop { index = idx }
            ])
    | Runtime_acp_protocol.Usage_updated
        { prompt_tokens
        ; completion_tokens
        ; cached_tokens
        ; cached_write_tokens
        ; thought_tokens
        ; total_tokens
        ; _
        } ->
      (match on_usage_report, prompt_tokens, completion_tokens with
       | Some report, Some raw_input, Some raw_output ->
         let raw : Runtime_acp_usage.usage =
           { Runtime_acp_usage.empty_usage with
             input_tokens = raw_input
           ; output_tokens = raw_output
           ; cached_read_tokens = cached_tokens
           ; cached_write_tokens
           ; thought_tokens = Option.value thought_tokens ~default:0
           ; total_tokens = Option.value total_tokens ~default:0
           }
         in
         Option.iter
           report
           (Keeper_acp_usage.client_usage_report
              ~driver
              ~official_turn
              ~response_id:turn_id
              ~model
              ~conversation_id:session_id
              ~position
              ~vendor_total_tokens:total_tokens
              raw)
       | _ -> ())
    | Runtime_acp_protocol.Tool_call_started { tool_call_id; title; kind = _; status; raw_input; identity } ->
      observe_call ~tool_call_id (Some identity);
      let anonymous_idx =
        match identity with
        | Runtime_acp_protocol.Native_tool { name; _ } | Runtime_acp_protocol.Host_session_tool { name; _ } ->
          record_native_tool_started ~tool_call_id ~title ~name ~raw_input
        | Runtime_acp_protocol.Mcp_tool _ | Runtime_acp_protocol.Managed_mcp_schema_read _ -> None
      in
      (* A fast native tool can arrive in one piece: a single tool_call whose
         status is already terminal, with no tool_call_update behind it. Its
         end is recorded here, or it would stay open until the turn ended. *)
      (match completion_of_acp_tool_status status with
       | None -> ()
       | Some completion ->
         finish_native_tool ?anonymous_idx ~tool_call_id completion)
    | Runtime_acp_protocol.Tool_call_updated
        { tool_call_id; title; kind = _; status; raw_input; raw_output = _; media_outputs; identity } ->
      observe_call ~tool_call_id identity;
      let anonymous_idx =
        match identity with
        | Some (Runtime_acp_protocol.Native_tool { name; _ } | Runtime_acp_protocol.Host_session_tool { name; _ }) ->
          let fallback_title =
            match title, name with
            | Some t, _ when String.trim t <> "" -> t
            | (Some _ | None), Some n when String.trim n <> "" -> n
            | (Some _ | None), (Some _ | None) -> "tool_call"
          in
          record_native_tool_started ~tool_call_id ~title:fallback_title ~name ~raw_input
        | Some (Runtime_acp_protocol.Mcp_tool _ | Runtime_acp_protocol.Managed_mcp_schema_read _) | None -> None
      in
      List.iter
        (fun (media : Runtime_acp_media.media_output) ->
           let dedupe_key = tool_call_id, media.mime_type, media.data_bytes in
           let is_new =
             Stdlib.Mutex.protect stream_mu (fun () ->
               if Hashtbl.mem seen_streamed_tool_media dedupe_key
               then false
               else (
                 Hashtbl.add seen_streamed_tool_media dedupe_key ();
                 true))
           in
           if is_new then (
             agent_message_is_arriving (fun native_stops ->
               let prefix =
                 ensure_message_started_locked ()
                 @ close_open_thought_locked ()
                 @ close_open_text_locked ()
               in
               let idx = alloc_index_locked () in
               native_stops
               @ prefix
               @ [ Agent_core.Types.ContentBlockStart
                     { index = idx
                     ; content_type = "image"
                     ; tool_id = None
                     ; tool_name = None
                     }
                 ; Agent_core.Types.ContentBlockDelta
                     { index = idx
                     ; delta =
                         Agent_core.Types.MediaDelta
                           { media_type = media.mime_type
                           ; source =
                               Llm_provider.Types.Base64
                                 (Base64.encode_string media.data_bytes)
                           }
                     }
                 ; Agent_core.Types.ContentBlockStop { index = idx }
                 ])))
        media_outputs;
      (match status with
       | None -> ()
       | Some st ->
           (match completion_of_acp_tool_status st with
            | None -> ()
            | Some completion ->
              finish_native_tool ?anonymous_idx ~tool_call_id completion))
    | (Runtime_acp_protocol.Mode_updated _ | Runtime_acp_protocol.Config_options_updated _) as meta_ev ->
      on_session_meta_updated meta_ev
  in
  let on_tool_started ~call_id ~tool_name ~arguments =
    observe_activity ();
    let started_opt =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished || Hashtbl.mem tool_indices call_id
        then None
        else (
          let prefix =
            ensure_message_started_locked ()
            @ close_open_text_locked ()
            @ close_open_thought_locked ()
          in
          let idx = alloc_index_locked () in
          let receipt_started = ref false in
          Hashtbl.replace tool_indices call_id (idx, receipt_started);
          let drain =
            enqueue_events_locked
              (prefix
               @ [ Agent_core.Types.ContentBlockStart
                     { index = idx
                     ; content_type = "tool_use"
                     ; tool_id = Some call_id
                     ; tool_name = Some tool_name
                     }
                 ; Agent_core.Types.ContentBlockDelta
                     { index = idx
                     ; delta = Agent_core.Types.InputJsonSnapshot (Yojson.Safe.to_string arguments)
                     }
                 ])
          in
          Some (idx, receipt_started, drain)))
    in
    match started_opt with
    | None -> false
    | Some (idx, receipt_started, should_drain) ->
      let drained = ref false in
      (try
         record_tool_call_json
           (`Assoc
               [ "call_id", `String call_id
               ; "tool_name", `String tool_name
               ; "arguments", arguments
               ]);
         Option.iter
           (fun r ->
              Keeper_official_client_tool_receipts.start r ~call_id ~block_index:idx;
              receipt_started := true)
           receipts;
         drained := true;
         drain_events_if_owner should_drain;
         true
       with
       | exn ->
         let cleanup () =
           let need_drain =
             Stdlib.Mutex.protect stream_mu (fun () ->
               let found = Hashtbl.find_opt tool_indices call_id in
               Hashtbl.remove tool_indices call_id;
               let extra =
                 match found with
                 | Some (i, _) when not !finished ->
                   [ Agent_core.Types.ContentBlockStop { index = i } ]
                 | Some _ | None -> []
               in
               List.iter (fun ev -> Queue.add ev emit_queue) extra;
               if should_drain && not !drained
               then true
               else if Queue.is_empty emit_queue || !emit_draining
               then false
               else (
                 emit_draining := true;
                 true))
           in
           if !receipt_started
           then
             Option.iter
               (fun r -> Keeper_official_client_tool_receipts.finish r ~call_id)
               receipts;
           drain_events_if_owner need_drain
         in
         (match Fs_compat.execution_context () with
          | Fs_compat.Eio_fiber -> Eio.Cancel.protect cleanup
          | Fs_compat.Non_eio -> cleanup ());
         raise exn)
  in
  let on_tool_finished ~call_id =
    let receipt_started_opt, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        let found = Hashtbl.find_opt tool_indices call_id in
        Hashtbl.remove tool_indices call_id;
        match found with
        | Some (idx, receipt_started) when not !finished ->
          let drain =
            enqueue_events_locked [ Agent_core.Types.ContentBlockStop { index = idx } ]
          in
          Some !receipt_started, drain
        | Some (_idx, receipt_started) -> Some !receipt_started, false
        | None -> None, false)
    in
    (match receipt_started_opt with
     | Some true ->
       Option.iter (fun r -> Keeper_official_client_tool_receipts.finish r ~call_id) receipts
     | Some false | None -> ());
    drain_events_if_owner should_drain
  in
  let finish ~stop_reason ~usage =
    let delta_usage = Option.map Agent_core.Types.delta_usage_of_api_usage usage in
    let pending_native, should_drain =
      Stdlib.Mutex.protect stream_mu (fun () ->
        if !finished
        then [], false
        else (
          finished := true;
          let prefix =
            ensure_message_started_locked ()
            @ close_open_text_locked ()
            @ close_open_thought_locked ()
          in
          let unclosed_mcp =
            Hashtbl.fold (fun _ (idx, _) acc -> idx :: acc) tool_indices []
            |> List.sort Int.compare
          in
          let unclosed_native =
            (Hashtbl.fold (fun _ v acc -> v :: acc) native_tool_indices []
             @ !anonymous_native_blocks)
            |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
          in
          Hashtbl.clear native_tool_indices;
          anonymous_native_blocks := [];
          let open_tool_stops =
            (unclosed_mcp @ List.map fst unclosed_native)
            |> List.sort_uniq Int.compare
            |> List.map (fun idx -> Agent_core.Types.ContentBlockStop { index = idx })
          in
          let drain =
            enqueue_events_locked
              (prefix
               @ open_tool_stops
               @ [ Agent_core.Types.MessageDelta
                     { stop_reason = Some stop_reason; usage = delta_usage }
                 ; Agent_core.Types.MessageStop
                 ])
          in
          unclosed_native, drain))
    in
    List.iter
      (fun (idx, observation) ->
         Host.record_raw_native_tool
           ~keeper_name
           ~raw_trace_run
           ~phase:`Finished
           observation;
         Option.iter
           (fun notify ->
              notify
                ~block_index:idx
                ~tool_call_id:(Runtime_native_tools.call_id observation)
                Runtime_native_tools.end_observed)
           on_native_tool_completion)
      pending_native;
    drain_events_if_owner should_drain;
    drain_all_remaining ()
  in
  let observed_tool_calls () =
    Stdlib.Mutex.protect tool_calls_mu (fun () -> `List (List.rev !tool_calls_rev))
  in
  { on_acp_event; on_tool_started; on_tool_finished; finish; observed_tool_calls }
;;
