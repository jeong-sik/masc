(** The GET sub-routes under [/api/v1/keepers/].

    A path becomes a route in one place, [of_path]. The dispatcher matches on
    the result, so a handler cannot exist without a route, and the suffix that
    selects a route is spelled once. *)

(** A route that names one keeper: [/api/v1/keepers/<name><suffix>]. *)
type keeper_route =
  | Metrics
  | Github_identity
  | Chat_history_page
  | Chat_initial_reply
  | Chat_history
  | Checkpoints
  | File_changes
  | Paused_work
  | Runtime_trace
  | Config
  | Tool_stats
  | Tool_result
  | Tool_calls
  | Activity_summary
  | Waiting_inventory
  | Board_attention_status
  | Working_context
  | Memory_facts
  | Memory_journal
  | Memory_os_internals
  | Operator_note
  | Next_request
  | Prompt_captures
  | Prompt_capture
  | Prompt_diff
  | Provider_input_part
  | Reply_memory_formation
  | Reply_evidence
  | Reply_evidence_part
  | Provider_input
  | Cache_outcome
  | Raw_traces
  | Raw_trace
  | Turn_records
  | Turn_transcript
  | Trajectory
  | Transitions
  | Lifecycle
  | Eval
  | State_diagram
  | Composite

type t =
  | Keeper of keeper_route * string
      (** The route and the keeper name between the prefix and the suffix,
          trimmed and never empty. The name is not checked further and can
          hold [/]. *)

val all : keeper_route list
(** Every route once. *)

val suffix : keeper_route -> string
(** The path tail that selects the route, such as ["/metrics"]. *)

val of_path : string -> t option
(** [of_path path] takes the path as [Http_server_eio.Request.path] gives it:
    the request target before any [?], not percent-decoded. The name of
    [/api/v1/keepers/a%2Fb/metrics] is [a%2Fb].

    [None] when the path is outside [/api/v1/keepers/] or names no route. A
    keeper route needs a name: nothing, or only blanks, between the prefix and
    the suffix is no route. No suffix ends another, so at most one route fits
    a path. *)
