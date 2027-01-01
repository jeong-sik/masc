module Bridge = Runtime_official_client_mcp_http
module Connection = Runtime_acp_connection
module Host = Keeper_acp_host
module Response_clock = Keeper_official_client_attempt.Response_clock
module Tool = Runtime_official_client_tool

type prompt =
  { host : Host.host
  ; session_id : string
  ; blocks : Runtime_acp_protocol.prompt_block list
  ; prior_context_used : int option
  ; project_context : Runtime_acp_compaction.t -> Runtime_acp_protocol.prompt_block list option
  ; tools : Keeper_official_client_host.dynamic_tool list
  ; permission_policy : Runtime_acp_permission.permission_policy
  ; stream : Keeper_acp_stream.stream_projection
  ; before_send : (unit -> (unit, string) result) option
  ; on_prompt_write_start : unit -> unit
  ; on_sent : unit -> unit
  }

type ended =
  | Answered of Runtime_acp_client.prompt_result
  | Local_limit of Runtime_acp_driver.message_over_limit
  | Failed of Runtime_acp_error.error
  | Stopped of
      { stop : Tool.host_stop
      ; answer : Runtime_acp_client.prompt_result option
      ; resumable : bool
      }

(* How long a cancelled prompt may take to be answered. *)
let cancel_grace_s = 1.5

let waits_for_a_decision : Tool.host_stop -> bool = function
  | Terminal_tool_boundary { outcome = Durable_stimulus_deferred; _ } -> true
  | Terminal_tool_boundary { outcome = Terminal_completed | Terminal_failed _; _ } -> false
;;

(* The agent has put the prompt down: it answered, or refused it. After any
   other error its frames may still arrive. *)
let put_down : (Runtime_acp_client.prompt_result, Runtime_acp_error.error) result -> bool = function
  | Ok _ | Error (Rpc_error _ | Host_turn_failed _) -> true
  | Error
      ( Invalid_config _ | Login_missing | Spawn_refused _ | Protocol_error _ | Timeout _
      | Process_exited _ | Client_closed | Message_over_client_limit _ ) -> false
;;

type first =
  | Came_back of float * (Runtime_acp_client.prompt_result, Runtime_acp_error.error) result
  | Never_came_back of float * Tool.host_stop

let send
      ~clock
      ~response_clock
      { host; session_id; blocks; prior_context_used; project_context; tools; permission_policy; stream
      ; before_send; on_prompt_write_start; on_sent
      }
  =
  let entry = host.entry in
  let can_be_kept stop =
    host.pooled && waits_for_a_decision stop && Connection.is_alive entry.client
  in
  let stopped = ref None in
  let ask () =
    let reply =
      Runtime_acp_client.prompt
        entry.client
        ?before_send
        ~on_prompt_write_start
        ~on_prompt_sent:on_sent
        ~session_id
        ~blocks
        ~permission_policy
        ~on_event:(fun event -> if Option.is_none !stopped then stream.on_acp_event event)
        ?prior_context_used
        ~project_context
        ()
    in
    Came_back (Time_compat.now (), reply)
  in
  let cancel_at_a_stop ~withdraw () =
    let stop = Bridge.await_host_stop entry.bridge in
    let at = Time_compat.now () in
    stopped := Some (at, stop);
    withdraw ();
    Connection.cancel entry.client ~session_id;
    if can_be_kept stop then Eio.Time.sleep clock cancel_grace_s;
    Never_came_back (at, stop)
  in
  let first =
    Host.serve_tools
      entry
      ~tools
      ~on_tool_started:stream.on_tool_started
      ~on_tool_finished:stream.on_tool_finished
      (fun ~withdraw -> Watched_work.run ~watcher:(cancel_at_a_stop ~withdraw) ask)
  in
  let ended ~at how =
    Response_clock.record response_clock at;
    how
  in
  match first, !stopped with
  | Never_came_back (at, stop), (Some _ | None) ->
    ended ~at (Stopped { stop; answer = None; resumable = false })
  | Came_back (_, reply), Some (at, stop) ->
    ended ~at
      (Stopped
         { stop; answer = Result.to_option reply; resumable = put_down reply && can_be_kept stop })
  | Came_back (at, Ok answer), None -> ended ~at (Answered answer)
  | Came_back (at, Error error), None ->
    (match error with
     | Message_over_client_limit over -> Local_limit over
     | Invalid_config _ | Login_missing | Spawn_refused _ | Protocol_error _ | Timeout _
     | Process_exited _ | Client_closed | Rpc_error _ | Host_turn_failed _ ->
       ended ~at (Failed error))
;;
