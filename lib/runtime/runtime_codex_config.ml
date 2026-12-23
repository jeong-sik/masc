type subscription =
  | Chatgpt of { plan_type : string; email : string option }
  | Api_key
  | Provider_managed
  | Amazon_bedrock

let authentication_to_string = function
  | Chatgpt _ -> "chatgpt" | Api_key -> "api_key"
  | Provider_managed -> "provider_managed" | Amazon_bedrock -> "amazon_bedrock"

type probe_result =
  { subscription : subscription
  ; user_agent : string option
  }

type authorized_account =
  Runtime_official_account.codex Runtime_account_access.authorized

type full_shell_boundary =
  { refused : string list
  ; reopened : string list
  }

type config =
  { cli_path : string
  ; isolated_home : string option
  ; model : string option
  ; context_window : int option
  ; developer_instructions : string option
  ; native : Runtime_native_tools.posture
  ; admission_timeout_s : float
  ; output_schema : Yojson.Safe.t option
  ; git_author_environment : (string * string) list
  ; user_home : string option
  ; full_shell_boundary : full_shell_boundary option
  }

let default_admission_timeout_s = Runtime_timeout_budget.codex_default_admission_timeout_s

let default_config () =
  { cli_path = "codex"
  ; isolated_home = None
  ; model = None
  ; context_window = None
  ; developer_instructions = None
  ; native = Runtime_native_tools.codex_default
  ; admission_timeout_s = default_admission_timeout_s
  ; output_schema = None
  ; git_author_environment = []
  ; user_home = None
  ; full_shell_boundary = None
  }
;;

(* Only admission has a window. Until the complete [turn/start] write the
   client is being admitted, and each read waits under
   [admission_timeout_s]. Once the request is out the turn ends on
   [turn/completed], the client's exit, the owner's cancel or a protocol
   error: Codex owns its provider stream, its idle detection and its
   reconnects. *)
type receive_phase =
  | Awaiting_admission
  | Turn_dispatched

let window_for_phase config = function
  | Awaiting_admission -> Some config.admission_timeout_s
  | Turn_dispatched -> None
;;

type thread_mode =
  | Start
  | Resume of { thread_id : string }

type thread =
  | Ephemeral
  | Persistent of thread_mode

let thread_is_ephemeral = function
  | Ephemeral -> true
  | Persistent (Start | Resume _) -> false
;;
