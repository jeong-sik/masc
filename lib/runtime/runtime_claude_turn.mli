(** What goes into a Claude turn and what comes back: its session, images and tools, its usage, rate limits and result. *)

(** One image attached to a turn's user message. [base64_data] is the raw
    base64 payload with no data-URL prefix and no newlines, the shape the
    stream-json image block takes. *)
type image_input = Runtime_official_client_tool.image_input =
  { media_type : string
  ; base64_data : string
  }

(** How a launch meets its session. A caller that names none gets
    [Start_unsaved]: only one that will resume the session leaves a transcript
    in the account home. *)
type session_mode =
  | Start
      (** A new session, which the client saves as a transcript in the
          account home so a later launch can resume it. *)
  | Start_unsaved
      (** A new session that is never resumed. It adds
          [--no-session-persistence], so the client writes no transcript of
          it to the account home: a later [--resume] of its id finds
          nothing. *)
  | Resume of { session_id : string }
      (** The saved session [session_id]. *)

(** A rate-limit window a [rate_limit_event] spoke for: the event's
    [rateLimitType], or [Unnamed_window] when the event named none. Every
    event without a name speaks for the same unnamed window. *)
type rate_limit_window =
  | Named_window of string
  | Unnamed_window

(** Why the client blocked a turn, read once from the turn's rate-limit
    events so that no consumer reads an event's status itself.

    A turn is blocked only when it ended in a rate-limit refusal: the result
    frame reports a 429, or the last rate-limit event of the turn was
    [rejected]. Any other turn ends as its result frame says, even while an
    earlier window is still [rejected]: a success completes and an overflow
    is an overflow.

    A blocked turn reads each window by the last event the turn saw for it.
    - [Quota_spent]: at least one window's last event was [rejected], so
      the account's window is used up. [resets_at] is the latest reset
      among the rejected windows, when all of them are open again, and
      [None] when any window omitted the reset or gave seconds outside
      the supported calendar. [windows] lists every
      rejected window, the unnamed one included, named ones first in name
      order.
    - [Rate_throttled]: the client reported a 429 and no window's last
      event was [rejected]. Nothing states how long it lasts. *)
type quota_block =
  | Quota_spent of
      { resets_at : int option
      ; windows : rate_limit_window list
      }
  | Rate_throttled

val quota_windows_label : rate_limit_window list -> string
(** The windows of a [Quota_spent] as one word for a log or report line:
    each name, [unnamed] for {!Unnamed_window}, joined with [+]. *)

(** Input side of one provider request, read from an assistant frame, in
    the same exclusive wire convention as {!turn_usage}. The frame's
    output_tokens is a streaming snapshot, not the request's final count, so
    it is not carried. *)
type request_input =
  { input_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; reported_cache_creation_input_tokens : int option
  ; reported_cache_read_input_tokens : int option
  }

(** Usage counts read from a CLI frame. The CLI mirrors Anthropic
    Messages semantics: [input_tokens] is the exclusive wire count (tokens
    after the last cache breakpoint); absent cache fields read as 0 in the
    normalized accounting fields while [reported_cache_*] preserve wire field
    presence ([None] when omitted, [Some 0] when explicitly zero). The
    keeper mapping builds the canonical inclusive
    {!Agent_core.Types.api_usage} from these via
    [Backend_anthropic.usage_of_wire_counts]. *)
type turn_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; reported_cache_creation_input_tokens : int option
  ; reported_cache_read_input_tokens : int option
  }

(** The observed root inputs and the result-frame total have different scopes. *)
type observed_usage =
  { latest_request_input : request_input option
        (** Newest root assistant request, deduplicated by message id: the
            context that request occupied. Child tool envelopes carry their
            own model and usage and cannot replace this root observation.
            Not what the turn spent. *)
  ; first_request_input : request_input option
        (** Input of the first identified root request, if measured.
            A missing or rejected counter does not promote a later request.
            Repeated frames for that same message can supply the count. *)
  ; turn_total : turn_usage option
        (** Result-frame sum over this client turn's provider calls: what
            the turn spent. Not a context window size. *)
  }

type turn_result =
  { session_id : string
  ; turn_id : string
  ; model : string
  ; text : string
  ; dynamic_tool_calls : int
  ; subscription : Runtime_claude_account.subscription
  ; resumed : bool
  ; usage : observed_usage
  }

type terminal_boundary_outcome = Runtime_official_client_tool.terminal_boundary_outcome =
  | Terminal_completed
  | Durable_stimulus_deferred
  | Terminal_failed of
      { failure_class : Tool_result.tool_failure_class
      ; effect_disposition : Tool_result.failure_effect_disposition
      ; detail : Keeper_terminal_effect_detail.t
      }

type host_stop = Runtime_official_client_tool.host_stop =
  | Terminal_tool_boundary of
      { tool_name : string
      ; outcome : terminal_boundary_outcome
      }

type dynamic_tool_result = Runtime_official_client_tool.dynamic_tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; abort_turn : host_stop option
  ; on_response_sent : (unit -> unit) option
  }

type dynamic_tool = Runtime_official_client_tool.dynamic_tool =
  { name : string
  ; description : string
  ; input_schema : Yojson.Safe.t
  ; loading : Runtime_official_client_tool.loading
  ; result_bound : Runtime_official_client_tool.result_bound
  ; execution_mode : Yojson.Safe.t -> Agent_core.Tool_contract.execution_mode
  ; call_effect : Agent_core.Tool.effect_contract
  ; call : call_id:string -> Yojson.Safe.t -> dynamic_tool_result
  }

(** The cause Claude Code names on an API diagnostic envelope, in the
    [error] member next to [is_api_error_message]. *)
type api_error_cause =
  | Authentication_failed
      (** The client's credential was refused or could not be renewed. The
          result frame of such a turn can carry no HTTP status: measured
          with a login past its time limit. *)
  | Billing_error
      (** The provider refused the account for billing, subscription, or
          credit exhaustion (SDKAssistantMessage.error = ["billing_error"]). *)
  | Oauth_org_not_allowed
      (** The client refused OAuth subscription access for the organization
          (measured on Claude Code 2.1.352: [error = "oauth_org_not_allowed"],
          [api_error_code = "oauth_not_allowed_for_organization"],
          [api_error_status = 403] with subscription ended/past-due guidance;
          not ["billing_error"]). *)
  | Rate_limit
      (** The provider rate-limited the request
          (SDKAssistantMessage.error = ["rate_limit"]). *)
  | Other_api_error_cause  (** Any other value the client sent. *)

val mcp_server_name : string

type rate_limit_status =
  | Allowed
  | Allowed_warning
  | Rejected

type rate_limit =
  { status : rate_limit_status
  ; window : rate_limit_window
  ; resets_at : int option
  }

val same_window : rate_limit_window -> rate_limit_window -> bool

val compare_window : rate_limit_window -> rate_limit_window -> int

type assistant_usage =
  { seen_message_ids : (string, int) Hashtbl.t
  ; mutable request_count : int
  ; mutable first_input : request_input option
  ; mutable newest_input : request_input option
  }

val allowed_tool_name : dynamic_tool -> string
