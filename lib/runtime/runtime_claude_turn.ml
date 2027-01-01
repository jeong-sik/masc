let mcp_server_name = Runtime_external_mcp_server.masc_server_name

type image_input = Runtime_official_client_tool.image_input =
  { media_type : string
  ; base64_data : string
  }

type session_mode =
  | Start
  | Start_unsaved
  | Resume of { session_id : string }

type rate_limit_status =
  | Allowed
  | Allowed_warning
  | Rejected

type rate_limit_window =
  | Named_window of string
  | Unnamed_window

type rate_limit =
  { status : rate_limit_status
  ; window : rate_limit_window
  ; resets_at : int option
  }

type quota_block =
  | Quota_spent of
      { resets_at : int option
      ; windows : rate_limit_window list
      }
  | Rate_throttled

let same_window left right =
  match left, right with
  | Named_window left, Named_window right -> String.equal left right
  | Unnamed_window, Unnamed_window -> true
  | Named_window _, Unnamed_window | Unnamed_window, Named_window _ -> false
;;

(* Named windows in name order, then the unnamed one. *)
let compare_window left right =
  match left, right with
  | Named_window left, Named_window right -> String.compare left right
  | Unnamed_window, Unnamed_window -> 0
  | Named_window _, Unnamed_window -> -1
  | Unnamed_window, Named_window _ -> 1
;;

let quota_windows_label windows =
  windows
  |> List.map (function
    | Named_window name -> name
    | Unnamed_window -> "unnamed")
  |> String.concat "+"
;;

type request_input =
  { input_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; reported_cache_creation_input_tokens : int option
  ; reported_cache_read_input_tokens : int option
  }

type turn_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; reported_cache_creation_input_tokens : int option
  ; reported_cache_read_input_tokens : int option
  }

(* Token counts over the assistant frames of one turn. Each assistant frame
   carries the usage of the API call that produced it, and parallel tool
   calls repeat one message id with identical usage, so ids are deduplicated
   (code.claude.com/docs/en/agent-sdk/cost-tracking, read 2026-09-03).

   An assistant frame's usage is a snapshot taken while the response
   streams: its input side is final (the request was already sent), its
   output_tokens is not. On Claude Code 2.1.280 a turn of two requests
   showed output 3 and 2 in its assistant frames and 270 in its result
   frame. So only the input side of the newest request is kept, as the
   context that request occupied; the turn's spend comes from the result
   frame. Neither stands in for the other: the sum of the requests' inputs
   is not a size any request had (a Keeper on a 1M-token model once
   recorded 3.75M input tokens for one turn that way), and the newest
   request's counts are not what the turn spent.

   Declared here, before handle_control_request reads the accumulator, so
   the field is in scope at its use site. *)
type assistant_usage =
  { seen_message_ids : (string, int) Hashtbl.t
  ; mutable request_count : int
  ; mutable first_input : request_input option
  ; mutable newest_input : request_input option
  }

type observed_usage =
  { latest_request_input : request_input option
  ; first_request_input : request_input option
  ; turn_total : turn_usage option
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

(* What Claude Code names as the cause on an API diagnostic envelope: the
   [error] member next to [is_api_error_message] (SDKAssistantMessage.error in
   code.claude.com/docs/en/agent-sdk/typescript, read 2026-11-11). Measured on
   Claude Code 2.1.322 with a login past its time limit: the envelope carried
   "error":"authentication_failed", and the result frame that followed said
   only terminal_reason "api_error" with a null api_error_status. No reader
   tells the other values apart, so they are one constructor. *)
type api_error_cause =
  | Authentication_failed
  | Billing_error
  | Oauth_org_not_allowed
  | Rate_limit
  | Other_api_error_cause

let allowed_tool_name (tool : dynamic_tool) =
  Printf.sprintf "mcp__%s__%s" mcp_server_name tool.name
;;
