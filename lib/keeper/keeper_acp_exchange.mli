(** One prompt on an open ACP session, from sending it to what ends it. *)

type prompt =
  { host : Keeper_acp_host.host
  ; session_id : string
  ; blocks : Runtime_acp_protocol.prompt_block list
  ; prior_context_used : int option
      (** What the session held before this prompt, to compare its first count
          with. *)
  ; project_context : Runtime_acp_compaction.t -> Runtime_acp_protocol.prompt_block list option
  ; tools : Keeper_official_client_host.dynamic_tool list
  ; permission_policy : Runtime_acp_permission.permission_policy
  ; stream : Keeper_acp_stream.stream_projection
  ; before_send : (unit -> (unit, string) result) option
  ; on_prompt_write_start : unit -> unit
      (** Called under the writer lock after admission, before writing. *)
  ; on_sent : unit -> unit
      (** Only a completed prompt line can acknowledge its retained input. *)
  }

type ended =
  | Answered of Runtime_acp_client.prompt_result
  | Local_limit of Runtime_acp_driver.message_over_limit
      (** The chosen prompt would be truncated. No write began and no
          provider response time was recorded. *)
  | Failed of Runtime_acp_error.error
  | Stopped of
      { stop : Runtime_official_client_tool.host_stop
      ; answer : Runtime_acp_client.prompt_result option
          (** What the agent answered once it was told to stop. The turn does
              not use its text; its counts still say what the session holds. *)
      ; resumable : bool
          (** The turn waits for a decision and the agent has put the prompt
              down, so the next turn can go on with this very session. *)
      }

val send
  :  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> response_clock:Keeper_official_client_attempt.Response_clock.t
  -> prompt
  -> ended
(** The agent works with the turn's tools until it answers or one of them
    stops the turn. A stop wins over an answer that comes with it. *)
