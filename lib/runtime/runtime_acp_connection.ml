open Runtime_acp_driver
open Result.Syntax

let cancel_write_timeout_s = 1.0
let default_reap_grace_seconds = 5.0

(* How long a close waits for the child to be reaped: one second past the
   default reap grace. *)
let reap_wait_seconds = default_reap_grace_seconds +. 1.0
let max_outbound_queue = 256
let max_stderr_tail_bytes = 8192
let max_tracked_tool_calls = 4096

(* ── Persistent client handle & JSON-RPC multiplexing ─────────────────────── *)

type session_context =
  { held_tokens : int
  ; window_tokens : int option
  }

type active_turn_hooks =
  { session_id : string
  ; permission_policy : Runtime_acp_permission.permission_policy
  ; mcp_server_name : string option
  ; tool_calls_by_id : (string, Runtime_acp_tool_frame.t) Hashtbl.t
  ; on_event : Runtime_acp_protocol.stream_event -> unit
  }

type rpc_response =
  | Rpc_ok of Yojson.Safe.t
  | Rpc_err of int * string * Yojson.Safe.t option
  | Rpc_closed of string

(* Where a host that reports no token counts over ACP writes them, resolved
   once from the environment the host was started with. *)
type usage_journal =
  | No_usage_journal
  | Muse_usage_journal of
      (Runtime_muse_session_log.root, Runtime_muse_session_log.error) result

type kimi_prompt_cursor =
  { since : Runtime_kimi_session_log.mark
  ; carried_compactions : Runtime_kimi_session_log.compactions
  }

(* Where a host that counts usage too rarely to show its compactions records
   them, resolved once from the environment the host was started with, and
   for each session the mark its next prompt counts from. *)
type compaction_journal =
  | No_compaction_journal
  | Kimi_compaction_journal of
      { root : (Runtime_kimi_session_log.root, Runtime_kimi_session_log.error) result
      ; counted_to : (string, kimi_prompt_cursor) Hashtbl.t
      }

type activity_mark =
  { seen : Runtime_acp_error.agent_activity
  ; seen_at_ns : int64
  }

type t =
  { driver : Runtime_acp_driver.driver
  ; start_effort : Llm_provider.Reasoning_effort.t option
  ; mutable capabilities : Runtime_acp_protocol.agent_capabilities
  ; mutable init_latency_ms : int
  ; managed_schema_root : (string * string) option
  ; saved_results_root : string option
    (* Where the host keeps the tool results it shows the model as a path
       ({!Runtime_antigravity_kept_dir.brain}). *)
  ; mcp_server_name : string option
  ; mcp_server_isolation : Runtime_acp_driver.mcp_server_isolation
  ; host_saved_media_root : string option
    (* Where the host saves the files its image tool makes, for a host that
       returns only their path ({!Runtime_acp_media.read_host_saved_image}). *)
  ; usage_journal : usage_journal
  ; compaction_journal : compaction_journal
  ; mutable stderr_secrets : string list
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; signal_term : unit -> unit
  ; signal_kill : unit -> unit
  ; signal_close : unit -> unit
  ; await_reaped : unit -> Runtime_acp_host_folders.close_outcome
  ; to_stdin : Process_eio.stdin_writer
  ; write_mutex : Eio.Mutex.t
  ; outbound_queue : Yojson.Safe.t Eio.Stream.t
  ; outbound_queued : int Atomic.t
  ; state_mutex : Stdlib.Mutex.t
  ; mutable next_id : int
  ; pending : (int, rpc_response Eio.Promise.u * (Yojson.Safe.t -> unit) option) Hashtbl.t
  ; mutable active_turn : active_turn_hooks option
  ; session_observers : (string, Runtime_acp_protocol.stream_event -> unit) Hashtbl.t
  ; session_context : (string, session_context) Hashtbl.t
    (* The newest [usage_update] of each session, kept whether or not a prompt
       is waiting: Kimi Code sends it after the prompt's response. *)
  ; session_compactions : (string, Runtime_acp_compaction.t) Hashtbl.t
  ; mutable cached_available_modes : string list
  ; mutable cached_available_models : string list
  ; mutable cached_config_options : Runtime_acp_protocol.config_option list
  ; activity : activity_mark Atomic.t
  ; in_flight_external_work : int Atomic.t
  ; alive : bool Atomic.t
  ; closed : bool Atomic.t
  ; stderr_buf : Buffer.t
  ; stderr_mutex : Stdlib.Mutex.t
  }

let with_state_lock t f =
  Stdlib.Mutex.lock t.state_mutex;
  match f () with
  | v ->
    Stdlib.Mutex.unlock t.state_mutex;
    v
  | exception exn ->
    Stdlib.Mutex.unlock t.state_mutex;
    raise exn
;;

let monotonic_now_ns () = Mtime_clock.now_ns ()

let note_activity t seen =
  Atomic.set t.activity { seen; seen_at_ns = monotonic_now_ns () }
;;

let activity_trace t =
  let { seen; seen_at_ns } = Atomic.get t.activity in
  let age_ns = Int64.max 0L (Int64.sub (monotonic_now_ns ()) seen_at_ns) in
  { Runtime_acp_error.last = seen
  ; age_s = Int64.to_float age_ns /. 1e9
  ; masc_tools_in_flight = Atomic.get t.in_flight_external_work
  }
;;

let with_external_activity t f =
  note_activity t Runtime_acp_error.Masc_tool_started;
  Atomic.incr t.in_flight_external_work;
  Fun.protect
    ~finally:(fun () ->
      note_activity t Runtime_acp_error.Masc_tool_finished;
      Atomic.decr t.in_flight_external_work)
    f
;;

let last_activity = activity_trace
let driver t = t.driver
let mcp_server_isolation t = t.mcp_server_isolation
let capabilities t = t.capabilities
let init_latency_ms t = t.init_latency_ms
let is_alive t = Atomic.get t.alive && not (Atomic.get t.closed)

let latest_session_context t ~session_id =
  with_state_lock t (fun () -> Hashtbl.find_opt t.session_context session_id)
;;

let session_compactions t ~session_id =
  with_state_lock t (fun () ->
    match Hashtbl.find_opt t.session_compactions session_id with
    | Some state -> state
    | None ->
      Hashtbl.add t.session_compactions session_id Runtime_acp_compaction.empty;
      Runtime_acp_compaction.empty)
;;

let utf8_safe_suffix ~max_bytes s =
  let len = String.length s in
  if max_bytes <= 0
  then ""
  else if len <= max_bytes
  then s
  else (
    let i = ref (len - max_bytes) in
    while !i < len && (Char.code s.[!i] land 0xC0) = 0x80 do
      incr i
    done;
    String.sub s !i (len - !i))
;;

let replace_exact_substring ~needle ~replacement haystack =
  let n_len = String.length needle in
  let h_len = String.length haystack in
  if n_len = 0 || n_len > h_len
  then haystack
  else (
    let buf = Buffer.create h_len in
    let rec loop pos =
      if pos > h_len - n_len
      then Buffer.add_substring buf haystack pos (h_len - pos)
      else if String.sub haystack pos n_len = needle
      then (
        Buffer.add_string buf replacement;
        loop (pos + n_len))
      else (
        Buffer.add_char buf haystack.[pos];
        loop (pos + 1))
    in
    loop 0;
    Buffer.contents buf)
;;

let redact_stderr_text ?(extra_secrets = []) text =
  let scrubbed =
    List.fold_left
      (fun acc secret ->
         if String.length secret >= 8
         then replace_exact_substring ~needle:secret ~replacement:"[REDACTED]" acc
         else acc)
      text
      extra_secrets
  in
  Secret_patterns.redact_text scrubbed
;;

let stderr_secrets_of_mcp_server = function
  | None -> []
  | Some (srv : Runtime_acp_protocol.mcp_http_server) ->
    let url_secrets =
      let u = String.trim srv.Runtime_acp_protocol.url in
      if String.length u >= 8 then [ u ] else []
    in
    let header_secrets =
      List.concat_map
        (fun (_k, raw_v) ->
           let v = String.trim raw_v in
           let stripped =
             if String.length v > 7
                && String.equal (String.lowercase_ascii (String.sub v 0 7)) "bearer "
             then String.trim (String.sub v 7 (String.length v - 7))
             else ""
           in
           List.filter (fun s -> String.length s >= 8) [ v; stripped ])
        srv.Runtime_acp_protocol.headers
    in
    List.sort_uniq String.compare (url_secrets @ header_secrets)
;;

let register_stderr_secrets t mcp_server =
  let fresh = stderr_secrets_of_mcp_server mcp_server in
  if fresh <> []
  then
    Stdlib.Mutex.protect t.stderr_mutex (fun () ->
      let merged =
        List.fold_left
          (fun acc s -> if List.mem s acc then acc else s :: acc)
          t.stderr_secrets
          fresh
      in
      t.stderr_secrets <- merged)
;;

let stderr_tail t =
  let s, secrets =
    Stdlib.Mutex.protect t.stderr_mutex (fun () ->
      Buffer.contents t.stderr_buf, t.stderr_secrets)
  in
  redact_stderr_text ~extra_secrets:secrets s
;;

let append_stderr t chunk =
  Stdlib.Mutex.protect t.stderr_mutex (fun () ->
    let current_len = Buffer.length t.stderr_buf in
    let chunk_len = String.length chunk in
    if current_len + chunk_len <= max_stderr_tail_bytes
    then Buffer.add_string t.stderr_buf chunk
    else (
      let combined = Buffer.contents t.stderr_buf ^ chunk in
      (* Redact BEFORE slicing so a secret straddling the ring-buffer boundary
         cannot lose its prefix and leak an unrecognized suffix. *)
      let redacted = redact_stderr_text ~extra_secrets:t.stderr_secrets combined in
      let keep = utf8_safe_suffix ~max_bytes:max_stderr_tail_bytes redacted in
      Buffer.clear t.stderr_buf;
      Buffer.add_string t.stderr_buf keep))
;;

let wire_line json = Runtime_acp_protocol.wire_text (Yojson.Safe.to_string json)

let send_frame ?before_send ?on_write_start ?request_method ?refresh_frame t json =
  let line = wire_line json in
  let write line () =
    if Atomic.get t.closed
    then Error Runtime_acp_error.Client_closed
    else (
      let writing =
        Option.map
          (fun name ->
             let started =
               { seen = Runtime_acp_error.Request_write_started name
               ; seen_at_ns = monotonic_now_ns ()
               }
             in
             Atomic.set t.activity started;
             name, started)
          request_method
      in
      Option.iter (fun start -> start ()) on_write_start;
      try
        Process_eio.write_line t.to_stdin line;
        (* A response or tool event may already have superseded the write. *)
        Option.iter
          (fun (name, started) ->
             ignore (Atomic.compare_and_set t.activity started
               { seen = Runtime_acp_error.Request_sent name; seen_at_ns = monotonic_now_ns () }))
          writing;
        Ok ()
      with
      | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn -> raise exn
      | exn ->
        Atomic.set t.alive false;
        Error
          (Runtime_acp_error.Process_exited
             { detail = "stdin write failed: " ^ Printexc.to_string exn
             ; stderr_tail = stderr_tail t
             ; last_activity = None
             })) in
  match before_send, refresh_frame with
  | None, None -> Eio.Mutex.use_rw ~protect:true t.write_mutex (write line)
  | Some _, _ | None, Some _ ->
    (* Waiting for permission is cancellable. Only a failure inside the
       frame write can leave a partial line and disable the writer. *)
    let admit () =
      if Atomic.get t.closed then Error Runtime_acp_error.Client_closed
      else
        let* () =
          match before_send with
          | None -> Ok ()
          | Some check -> check () |> Result.map_error (fun detail -> Runtime_acp_error.Invalid_config detail)
        in
        let* frame =
          match refresh_frame with
          | None -> Ok None
          | Some refresh ->
            Eio.Fiber.check ();
            refresh ()
        in
        Eio.Fiber.check ();
        Ok (match frame with None -> line | Some updated -> wire_line updated) in
    match Eio.Mutex.use_rw ~protect:false t.write_mutex (fun () ->
      match admit () with
      | exception exn -> Error (exn, Printexc.get_raw_backtrace ())
      | Error _ as denied -> Ok denied
      | Ok final_line -> Ok (Eio.Cancel.protect (write final_line))) with
    | Ok outcome -> outcome
    | Error (exn, bt) -> Printexc.raise_with_backtrace exn bt
;;

let send_json ?before_send ?on_write_start ?request_method t json =
  send_frame ?before_send ?on_write_start ?request_method t json
;;

let end_all_pending t response =
  let waiters =
    with_state_lock t (fun () ->
      let list = Hashtbl.fold (fun _ (u, _) acc -> u :: acc) t.pending [] in
      Hashtbl.clear t.pending;
      list)
  in
  List.iter (fun u -> Eio.Promise.resolve u response) waiters
;;

let fail_all_pending t reason = end_all_pending t (Rpc_closed reason)

(* Closes stdin and signals the child; does not wait for it. *)
let close_internal t =
  if Atomic.compare_and_set t.closed false true
  then (
    Atomic.set t.alive false;
    Eio.Cancel.protect (fun () ->
      (try Process_eio.close_stdin t.to_stdin with
       | Eio.Io _ | Unix.Unix_error _ | Invalid_argument _ -> ());
      (try t.signal_term () with
       | Eio.Io _ | Unix.Unix_error _ -> ());
      fail_all_pending t "client closed";
      t.signal_close ()))
;;

let close_awaiting_reap t =
  close_internal t;
  t.await_reaped ()
;;

let kill t = t.signal_kill ()

(* A folder left is logged where its removal failed. *)
let close t =
  match close_awaiting_reap t with
  | Runtime_acp_host_folders.Closed | Runtime_acp_host_folders.Host_folders_left _ -> ()
  | Runtime_acp_host_folders.Child_not_reaped ->
    Log.Runtime_agent.warn
      "ACP client %s closed; its child was not reaped within %.1fs"
      (driver_to_string t.driver)
      reap_wait_seconds
;;

(* Non-blocking bounded enqueue so the stdout reader daemon never blocks on
   [write_mutex]/[to_stdin] while a large [session/prompt] is writing to stdin. *)
let enqueue_outbound t json =
  if not (Atomic.get t.closed)
  then (
    let rec try_reserve () =
      let cur = Atomic.get t.outbound_queued in
      if cur >= max_outbound_queue
      then false
      else if Atomic.compare_and_set t.outbound_queued cur (cur + 1)
      then true
      else try_reserve ()
    in
    if try_reserve ()
    then Eio.Stream.add t.outbound_queue json
    else (
      Log.Runtime_agent.warn
        "ACP outbound queue saturated (%d); closing client"
        max_outbound_queue;
      close_internal t))
;;

let record_turn_tool_call_wire (turn : active_turn_hooks) (incoming : Runtime_acp_tool_frame.t) =
  if incoming.Runtime_acp_tool_frame.tool_call_id = ""
  then incoming
  else (
    match Hashtbl.find_opt turn.tool_calls_by_id incoming.Runtime_acp_tool_frame.tool_call_id with
    | Some prior ->
      let merged = Runtime_acp_tool_frame.merge ~prior ~incoming in
      Hashtbl.replace turn.tool_calls_by_id incoming.Runtime_acp_tool_frame.tool_call_id merged;
      merged
    | None ->
      if Hashtbl.length turn.tool_calls_by_id < max_tracked_tool_calls
      then Hashtbl.replace turn.tool_calls_by_id incoming.Runtime_acp_tool_frame.tool_call_id incoming;
      incoming)
;;

let agent_activity_of_update ~update_kind = function
  | Some (Runtime_acp_protocol.Text_delta _) -> Runtime_acp_error.Agent_message
  | Some (Runtime_acp_protocol.Media_output _) -> Runtime_acp_error.Agent_media_output
  | Some (Runtime_acp_protocol.Thought_delta _) -> Runtime_acp_error.Agent_thought
  | Some (Runtime_acp_protocol.Tool_call_started { title; status; _ }) -> Runtime_acp_error.Agent_tool_call_started { title; status }
  | Some (Runtime_acp_protocol.Tool_call_updated { title; status; _ }) -> Runtime_acp_error.Agent_tool_call_updated { title; status }
  | Some (Runtime_acp_protocol.Usage_updated _) -> Runtime_acp_error.Agent_usage
  | Some (Runtime_acp_protocol.Mode_updated mode) -> Runtime_acp_error.Agent_mode mode
  | Some (Runtime_acp_protocol.Config_options_updated _) -> Runtime_acp_error.Agent_config_options
  | None -> Runtime_acp_error.Agent_session_update update_kind
;;

let handle_permission_request t ~id ~params =
  let req_session_id = Runtime_acp_protocol.json_string_opt "sessionId" params in
  let tool_call = Option.value (Runtime_acp_protocol.json_field "toolCall" params) ~default:(`Assoc []) in
  let incoming_wire = Runtime_acp_tool_frame.parse tool_call in
  let allow, effective_wire, denied_implicit_mcp =
    let matched_turn =
      with_state_lock t (fun () ->
        match t.active_turn, req_session_id with
        | Some turn, Some sid when String.equal sid turn.session_id ->
          let effective_wire = record_turn_tool_call_wire turn incoming_wire in
          Some (turn.permission_policy, turn.mcp_server_name, effective_wire)
        | _ -> None)
    in
    match matched_turn with
    | None -> false, incoming_wire, false
    | Some (policy, mcp_server_name, effective_wire) ->
      note_activity t (Runtime_acp_error.Agent_permission_request effective_wire.Runtime_acp_tool_frame.title);
      let identity =
        Runtime_acp_tool_call.classify_tool_call
          ~driver:t.driver
          ?managed_schema_root:t.managed_schema_root
          ?saved_results_root:t.saved_results_root
          ?mcp_server_name
          effective_wire
      in
      let allowed =
        Runtime_acp_permission.should_allow_tool_call
          ~server_isolation:t.mcp_server_isolation
          ~policy
          identity
      in
      let denied_implicit =
        (not allowed)
        &&
        match identity, t.mcp_server_isolation with
        | Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Implicit_mcp_kind; _ }, Runtime_acp_driver.Shared_or_multi_server -> true
        | Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Implicit_mcp_kind; _ }, Runtime_acp_driver.Single_pinned_server _
        | Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server _; _ }, (Runtime_acp_driver.Single_pinned_server _ | Runtime_acp_driver.Shared_or_multi_server)
        | ( (Runtime_acp_protocol.Managed_mcp_schema_read _ | Runtime_acp_protocol.Host_session_tool _ | Runtime_acp_protocol.Native_tool _)
          , (Runtime_acp_driver.Single_pinned_server _ | Runtime_acp_driver.Shared_or_multi_server) ) ->
          false
      in
      allowed, effective_wire, denied_implicit
  in
  if not allow
  then
    Log.Runtime_agent.warn
      "ACP permission denied: driver=%s isolation=%s%s tool_call_id=%s meta_tool=%s name=%s title=%S kind=%s session_id=%s"
      (driver_to_string t.driver)
      (Runtime_acp_driver.show_mcp_server_isolation t.mcp_server_isolation)
      (if denied_implicit_mcp then " reason=implicit_mcp_kind_unisolated" else "")
      (if effective_wire.Runtime_acp_tool_frame.tool_call_id <> "" then effective_wire.Runtime_acp_tool_frame.tool_call_id else "<none>")
      (Option.value effective_wire.Runtime_acp_tool_frame.meta_tool_name ~default:"<none>")
      (Option.value effective_wire.Runtime_acp_tool_frame.name ~default:"<none>")
      (Option.value effective_wire.Runtime_acp_tool_frame.title ~default:"")
      (Option.fold ~none:"<none>" ~some:Runtime_acp_protocol.tool_kind_to_string effective_wire.Runtime_acp_tool_frame.kind)
      (Option.value req_session_id ~default:"<none>");
  let options = Option.value (Runtime_acp_protocol.json_list_opt "options" params) ~default:[] in
  let outcome =
    match Runtime_acp_permission.choose_permission_option ~allow options with
    | Some option_id ->
      `Assoc [ "outcome", `String "selected"; "optionId", `String option_id ]
    | None -> `Assoc [ "outcome", `String "cancelled" ]
  in
  let response =
    `Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", `Assoc [ "outcome", outcome ] ]
  in
  enqueue_outbound t response
;;

let rpc_err_of_object err_obj =
  let code = Option.value (Runtime_acp_protocol.json_int_opt "code" err_obj) ~default:(-32603) in
  let message =
    Option.value (Runtime_acp_protocol.json_string_opt "message" err_obj) ~default:"unknown RPC error"
  in
  let data =
    match Runtime_acp_protocol.json_field "data" err_obj with
    | Some `Null | None -> None
    | Some _ as d -> d
  in
  Rpc_err (code, message, data)
;;

(* A listener that fails does not end the turn it listens to. *)
let tell_listener listener event =
  try listener event with
  | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn ->
    raise exn
  | _ -> ()
;;

let dispatch_incoming_message t msg =
  let has_method = Runtime_acp_protocol.json_string_opt "method" msg in
  let id_field = Runtime_acp_protocol.json_field "id" msg in
  match has_method, id_field with
  | None, Some (`Int id) ->
    let resolver =
      with_state_lock t (fun () ->
        let r = Hashtbl.find_opt t.pending id in
        Hashtbl.remove t.pending id;
        r)
    in
    (match resolver with
     | None -> ()
     | Some (u, on_result) ->
       (match Runtime_acp_protocol.json_field "error" msg with
        | Some err_obj -> Eio.Promise.resolve u (rpc_err_of_object err_obj)
        | None ->
          let result = Option.value (Runtime_acp_protocol.json_field "result" msg) ~default:`Null in
          (* The next line can already be buffered. Record protocol state
             in wire order before letting the caller or reader continue. *)
          (match Option.iter (fun record -> record result) on_result with
           | () -> Eio.Promise.resolve u (Rpc_ok result)
           | exception exn ->
             let bt = Printexc.get_raw_backtrace () in
             Eio.Promise.resolve u (Rpc_closed "could not record session state");
             Printexc.raise_with_backtrace exn bt)))
  (* JSON-RPC 2.0 section 5: the id is null when the host could not read the
     request it refuses. The answer does not say which one that was, and that
     one would wait for good, so every request that waits ends with it. *)
  | None, Some `Null ->
    (match Runtime_acp_protocol.json_field "error" msg with
     | Some (`Assoc _ as err_obj) -> end_all_pending t (rpc_err_of_object err_obj)
     | Some _ | None -> ())
  | Some "session/update", None ->
    let params = Option.value (Runtime_acp_protocol.json_field "params" msg) ~default:(`Assoc []) in
    let req_session_id = Runtime_acp_protocol.json_string_opt "sessionId" params in
    let update =
      match Runtime_acp_protocol.json_field "update" params with
      | Some u -> u
      | None -> params
    in
    let update_kind = Runtime_acp_protocol.json_string_opt "sessionUpdate" update in
    let active, session_observer, merged_wire =
      with_state_lock t (fun () ->
        let merged =
          match t.active_turn, req_session_id, update_kind with
          | Some turn, Some sid, Some "tool_call"
            when String.equal sid turn.session_id ->
            Some (record_turn_tool_call_wire turn (Runtime_acp_tool_frame.parse update))
          | Some turn, Some sid, Some "tool_call_update"
            when String.equal sid turn.session_id ->
            Some (record_turn_tool_call_wire turn (Runtime_acp_tool_frame.parse update))
          | _ -> None
        in
        let observer =
          Option.bind req_session_id (fun sid -> Hashtbl.find_opt t.session_observers sid)
        in
        t.active_turn, observer, merged)
    in
    let mcp_server_name =
      match active with
      | Some turn -> turn.mcp_server_name
      | None -> t.mcp_server_name
    in
    let matches_observer = Option.is_some session_observer in
    let matches_active =
      match active, req_session_id with
      | Some turn, Some sid -> String.equal sid turn.session_id
      | _ -> false
    in
    let event_opt =
      Runtime_acp_session_update.parse_session_update_with
        ~driver:t.driver
        ?managed_schema_root:t.managed_schema_root
        ?saved_results_root:t.saved_results_root
        ?mcp_server_name
        ?merged_wire
        params
    in
    (* An update can be part of a load or arrive between prompts. Only
       follow sessions we opened. Compaction chunks are never text deltas. *)
    (match req_session_id, Runtime_acp_compaction.decode ~kind:update_kind ~parsed:event_opt update with
     | Some sid, Some event ->
       with_state_lock t (fun () ->
         Option.iter (fun state ->
           Hashtbl.replace t.session_compactions sid (Runtime_acp_compaction.observe state event))
           (Hashtbl.find_opt t.session_compactions sid))
     | None, _ | Some _, None -> ());
    (* Stamp ANY session-matched [session/update] frame, including non-event
       replay frames such as [user_message_chunk], [plan], and
       [available_commands_update]: session/load reads the stamp as liveness,
       and a prompt that ends without an answer reports its kind. *)
    if matches_observer || matches_active
    then note_activity t (agent_activity_of_update ~update_kind event_opt);
    (match event_opt, req_session_id with
     | Some (Runtime_acp_protocol.Usage_updated { used = Some used; size; _ }), Some sid when used > 0 ->
       with_state_lock t (fun () ->
         Hashtbl.replace t.session_context sid { held_tokens = used; window_tokens = size })
     | ( Some
           ( Runtime_acp_protocol.Usage_updated _
           | Runtime_acp_protocol.Text_delta _
           | Runtime_acp_protocol.Thought_delta _
           | Runtime_acp_protocol.Media_output _
           | Runtime_acp_protocol.Tool_call_started _
           | Runtime_acp_protocol.Tool_call_updated _
           | Runtime_acp_protocol.Mode_updated _
           | Runtime_acp_protocol.Config_options_updated _ )
       | None )
     , (Some _ | None) -> ());
    (match event_opt with
     | Some (Runtime_acp_protocol.Config_options_updated opts)
       when matches_observer || matches_active ->
       with_state_lock t (fun () -> t.cached_config_options <- opts)
     | Some
         ( Runtime_acp_protocol.Text_delta _
         | Runtime_acp_protocol.Thought_delta _
         | Runtime_acp_protocol.Media_output _
         | Runtime_acp_protocol.Tool_call_started _
         | Runtime_acp_protocol.Tool_call_updated _
         | Runtime_acp_protocol.Usage_updated _
         | Runtime_acp_protocol.Mode_updated _
         | Runtime_acp_protocol.Config_options_updated _ )
     | None -> ());
    (match session_observer, event_opt with
     | Some obs_fn, Some event -> tell_listener obs_fn event
     | Some _, None | None, (Some _ | None) -> ());
    (match event_opt, active with
     | Some event, Some turn when matches_active -> tell_listener turn.on_event event
     | _ -> ())
  | Some "session/request_permission", Some id ->
    let params = Option.value (Runtime_acp_protocol.json_field "params" msg) ~default:(`Assoc []) in
    handle_permission_request t ~id ~params
  | Some method_name, Some id ->
    (* Unknown client-bound request: answer cleanly with JSON-RPC Method Not Found. *)
    let response =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", id
        ; ( "error"
          , `Assoc
              [ "code", `Int (-32601)
              ; "message", `String ("ACP client method not supported: " ^ method_name)
              ] )
        ]
    in
    enqueue_outbound t response
  | _ -> ()
;;

(* The server log is the one place a host's error message is kept whole. A
   host relays whatever its upstream answered, an HTML error page that names
   the caller's address included, so a Keeper row keeps only the error's code
   and the message's length (#57370). *)
let log_host_error t err =
  Log.Runtime_agent.warn "ACP %s: %s" (driver_to_string t.driver) (Runtime_acp_error.error_to_string err)
;;

let rpc_call_with_wait
      (type a)
      ?before_send
      ?on_write_start
      ?refresh_params
      ?on_sent
      ?on_write_unknown
      ?on_result
      t
      ~(method_name : string)
      ~(params : Yojson.Safe.t)
      ~(decoder : a Runtime_acp_protocol.json_decoder)
      ~(wait : rpc_response Eio.Promise.t -> (rpc_response, Runtime_acp_error.error) result)
  : (a, Runtime_acp_error.error) result
  =
  if not (is_alive t)
  then Error Runtime_acp_error.Client_closed
  else (
    let promise, resolver = Eio.Promise.create () in
    let id =
      with_state_lock t (fun () ->
        let id = t.next_id in
        t.next_id <- id + 1;
        Hashtbl.replace t.pending id (resolver, on_result);
        id)
    in
    let request params =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int id
        ; "method", `String method_name
        ; "params", params
        ]
    in
    (* What the agent was asked last is part of every failure that follows:
       there is no silence deadline, so a request ends on an answer, a refusal
       that names no request, a closed stdout, or the caller's cancel. *)
    let ended_without_answer ~detail ~stderr_tail =
      Error
        (Runtime_acp_error.Process_exited
           { detail = method_name ^ ": " ^ detail
           ; stderr_tail
           ; last_activity = Some (activity_trace t)
           })
    in
    let remove_pending () = with_state_lock t (fun () -> Hashtbl.remove t.pending id) in
    let refresh_frame =
      Option.map (fun refresh () -> Result.map (Option.map request) (refresh ())) refresh_params
    in
    match send_frame ?before_send ?on_write_start ?refresh_frame ~request_method:method_name t (request params) with
    | exception exn ->
      let bt = Printexc.get_raw_backtrace () in
      remove_pending ();
      Printexc.raise_with_backtrace exn bt
    | Error err ->
      remove_pending ();
      (match err with
       | Runtime_acp_error.Process_exited { detail; stderr_tail; last_activity = _ } ->
         Option.iter (fun note -> note ()) on_write_unknown;
         ended_without_answer ~detail ~stderr_tail
       | Runtime_acp_error.Invalid_config _ | Runtime_acp_error.Login_missing | Runtime_acp_error.Spawn_refused _ | Runtime_acp_error.Protocol_error _
       | Runtime_acp_error.Rpc_error _ | Runtime_acp_error.Timeout _ | Runtime_acp_error.Host_turn_failed _ | Runtime_acp_error.Client_closed
       | Runtime_acp_error.Message_over_client_limit _ -> Error err)
    | Ok () ->
      let* resp = Fun.protect ~finally:remove_pending (fun () ->
        Option.iter (fun sent -> sent ()) on_sent;
        wait promise) in
      (match resp with
       | Rpc_ok json ->
         decoder.Runtime_acp_protocol.decode json
         |> Result.map_error (fun detail -> Runtime_acp_error.Protocol_error { stage = method_name; detail })
       | Rpc_err (code, message, data) ->
         let err = Runtime_acp_error.rpc_error ~method_name ~code ~message ~data in
         log_host_error t err;
         Error err
       | Rpc_closed reason -> ended_without_answer ~detail:reason ~stderr_tail:(stderr_tail t)))
;;

let rpc_call_decoded
      (type a)
      ?before_send
      ?on_result
      t
      ~(method_name : string)
      ~(params : Yojson.Safe.t)
      ~(decoder : a Runtime_acp_protocol.json_decoder)
  : (a, Runtime_acp_error.error) result
  =
  rpc_call_with_wait ?before_send ?on_result t ~method_name ~params ~decoder ~wait:(fun promise ->
    Ok (Eio.Promise.await promise))
;;

let send_json_bounded t ~timeout_s json =
  let line = wire_line json in
  let write_result =
    Eio.Time.with_timeout t.clock timeout_s (fun () ->
      Eio.Mutex.use_rw ~protect:true t.write_mutex (fun () ->
        if Atomic.get t.closed
        then Ok (Error Runtime_acp_error.Client_closed)
        else (
          match
            Eio.Time.with_timeout t.clock timeout_s (fun () ->
              try
                Process_eio.write_line t.to_stdin line;
                Ok (Ok ())
              with
              | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn ->
                raise exn
              | exn ->
                Atomic.set t.alive false;
                Ok
                  (Error
                     (Runtime_acp_error.Process_exited
                        { detail = "stdin write failed: " ^ Printexc.to_string exn
                        ; stderr_tail = stderr_tail t
                        ; last_activity = None
                        })))
          with
          | Ok res -> Ok res
          | Error `Timeout -> Error `Timeout)))
  in
  match write_result with
  | Ok res -> res
  | Error `Timeout ->
    close_internal t;
    Error (Runtime_acp_error.Timeout (Runtime_timeout_payload.of_acp ~stage:"stdin_write" ~timeout_s))
;;

(* Send [session/cancel] synchronously under [write_mutex] with a strict write
   bound so it is strictly ordered on stdin before any subsequent
   [session/prompt] or [close], yet cannot hang indefinitely if a wedged child
   stops draining stdin (closing the wedged client on timeout). *)
let cancel t ~session_id =
  if is_alive t
  then (
    let notif =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "method", `String "session/cancel"
        ; "params", `Assoc [ "sessionId", `String session_id ]
        ]
    in
    ignore (send_json_bounded t ~timeout_s:cancel_write_timeout_s notif : (unit, Runtime_acp_error.error) result))
;;
