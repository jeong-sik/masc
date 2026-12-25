module Int_knob = struct
  type t =
    | Sse_connect_max_in_window
    | Board_flusher_inbox_capacity
    | Executor_domain_count
    | Workspace_file_max_read_bytes
    | Tcp_listen_backlog
    | Gc_space_overhead
    | Channel_gate_max_content_bytes
  [@@deriving enumerate]

  let env_name = function
    | Sse_connect_max_in_window -> "MASC_SSE_CONNECT_MAX_IN_WINDOW"
    | Board_flusher_inbox_capacity -> "MASC_BOARD_FLUSHER_INBOX_CAPACITY"
    | Executor_domain_count -> "MASC_EXECUTOR_DOMAIN_COUNT"
    | Workspace_file_max_read_bytes -> "MASC_WORKSPACE_FILE_MAX_READ_BYTES"
    | Tcp_listen_backlog -> "MASC_TCP_LISTEN_BACKLOG"
    | Gc_space_overhead -> "MASC_GC_SPACE_OVERHEAD"
    | Channel_gate_max_content_bytes -> "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH"
  ;;

  let toml_key = function
    | Sse_connect_max_in_window -> "transport.sse_connect_max_in_window"
    | Board_flusher_inbox_capacity -> "board.flusher_inbox_capacity"
    | Executor_domain_count -> "operator.executor_domain_count"
    | Workspace_file_max_read_bytes -> "operator.workspace_file_max_read_bytes"
    | Tcp_listen_backlog -> "transport.tcp_listen_backlog"
    | Gc_space_overhead -> "operator.gc_space_overhead"
    (* A message past this bound is dropped, so it has to stay above the largest
       message any connector can deliver: Slack accepts up to 40,000 characters
       of text, four bytes each in UTF-8, plus the lines naming attached files.
       Discord (4,000 characters) and Telegram (4,096) are far below it. *)
    | Channel_gate_max_content_bytes -> "transport.channel_gate_max_content_bytes"
  ;;

  let default t = Shipped_runtime_toml.int (toml_key t)
  let get t = Env_config_core.get_int ~default:(default t) (env_name t)
end

module Float_knob = struct
  type t =
    | Sse_reconnect_min_interval_s
    | Sse_connect_window_s
  [@@deriving enumerate]

  let env_name = function
    | Sse_reconnect_min_interval_s -> "MASC_SSE_RECONNECT_MIN_INTERVAL_S"
    | Sse_connect_window_s -> "MASC_SSE_CONNECT_WINDOW_S"
  ;;

  let toml_key = function
    | Sse_reconnect_min_interval_s -> "transport.sse_reconnect_min_interval_s"
    | Sse_connect_window_s -> "transport.sse_connect_window_s"
  ;;

  let default t = Shipped_runtime_toml.float (toml_key t)
  let get t = Env_config_core.get_float ~default:(default t) (env_name t)
end

module String_opt_knob = struct
  type t =
    | Imessage_chat_db_path
    | Imessage_reply_mode
    | Imessage_self_chat_guid
    | Imessage_poll_interval_sec
    | Imessage_cursor_path
  [@@deriving enumerate]

  let env_name = function
    | Imessage_chat_db_path -> "MASC_IMESSAGE_CHAT_DB_PATH"
    | Imessage_reply_mode -> "MASC_IMESSAGE_REPLY_MODE"
    | Imessage_self_chat_guid -> "MASC_IMESSAGE_SELF_CHAT_GUID"
    | Imessage_poll_interval_sec -> "MASC_IMESSAGE_POLL_INTERVAL_SEC"
    | Imessage_cursor_path -> "MASC_IMESSAGE_CURSOR_PATH"
  ;;

  let get t = String_util.option_trim (Env_config_core.raw_value_opt (env_name t))
end
