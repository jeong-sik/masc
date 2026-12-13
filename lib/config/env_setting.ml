(** Env_setting — the declared environment knobs, as closed vocabularies.

    A knob is a constructor. Its wire name, default, operator-facing category
    and description come from one exhaustive [spec] match, and the row list the
    snapshot reports is that spec mapped over [all], so a knob cannot be
    readable by the process and absent from [masc_config].

    The list is static rather than filled by declaration-time side effects.
    A registry populated at module initialization is complete only in a binary
    that links the declaring modules: [Env_config_snapshot] links before them
    (masc_config.cmxa order 683 vs 752), and a test executable that never
    mentions them does not link them at all, so the catalogue would report
    nothing. *)

type row =
  { env_name : string
  ; default_display : string
  ; category : string
  ; description : string
  }

module Int_knob = struct
  type t =
    | Sse_connect_max_in_window
    | Board_flusher_inbox_capacity
    | Executor_domain_count
    | Full_health_critical_failure_threshold
    | Workspace_file_max_read_bytes
    | Tcp_listen_backlog
    | Gc_space_overhead
    | Channel_gate_max_content_bytes
  [@@deriving enumerate]

  let spec = function
    | Sse_connect_max_in_window ->
      ( "MASC_SSE_CONNECT_MAX_IN_WINDOW"
      , "transport.sse_connect_max_in_window"
      , "runtime"
      , "SSE reconnects admitted inside one window; <= 0 disables the window limit" )
    | Board_flusher_inbox_capacity ->
      ( "MASC_BOARD_FLUSHER_INBOX_CAPACITY"
      , "board.flusher_inbox_capacity"
      , "runtime"
      , "Board flusher inbox capacity" )
    | Executor_domain_count ->
      ( "MASC_EXECUTOR_DOMAIN_COUNT"
      , "operator.executor_domain_count"
      , "runtime"
      , "Executor domain count override; 0 keeps the host-aware recommendation" )
    | Full_health_critical_failure_threshold ->
      ( "MASC_FULL_HEALTH_CRITICAL_FAILURE_THRESHOLD"
      , "maintenance.full_health_critical_failure_threshold"
      , "runtime"
      , "Consecutive /health?full=1 refresh failures before the critical counter \
         fires; floored at 1" )
    | Workspace_file_max_read_bytes ->
      ( "MASC_WORKSPACE_FILE_MAX_READ_BYTES"
      , "operator.workspace_file_max_read_bytes"
      , "runtime"
      , "Maximum bytes the IDE workspace file endpoint serves in one response" )
    | Tcp_listen_backlog ->
      ( "MASC_TCP_LISTEN_BACKLOG"
      , "transport.tcp_listen_backlog"
      , "server"
      , "TCP listen backlog" )
    | Gc_space_overhead ->
      ( "MASC_GC_SPACE_OVERHEAD"
      , "operator.gc_space_overhead"
      , "runtime"
      , "OCaml GC space_overhead the server sets at boot" )
    (* A message past this bound is dropped, so it has to stay above the largest
       message any connector can deliver: Slack accepts up to 40,000 characters
       of text, four bytes each in UTF-8, plus the lines naming attached files.
       Discord (4,000 characters) and Telegram (4,096) are far below it. *)
    | Channel_gate_max_content_bytes ->
      ( "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH"
      , "transport.channel_gate_max_content_bytes"
      , "channel"
      , "Largest inbound connector message in bytes; floored at 1" )
  ;;

  let env_name t = let n, _, _, _ = spec t in n
  let toml_key t = let _, k, _, _ = spec t in k
  let default t = Shipped_runtime_toml.int (toml_key t)

  let row t =
    let env_name, _, category, description = spec t in
    { env_name; default_display = string_of_int (default t); category; description }
  ;;

  let get t = Env_config_core.get_int ~default:(default t) (env_name t)
end

module String_opt_knob = struct
  (* Optional overrides: unset or blank reads as [None] and the caller resolves
     what to do. [default_display] is what the operator surface should show for
     that absence, which is why it is spelled here rather than derived. *)
  type t =
    | Imessage_chat_db_path
    | Imessage_reply_mode
    | Imessage_self_chat_guid
    | Imessage_poll_interval_sec
    | Imessage_cursor_path
  [@@deriving enumerate]

  let spec = function
    | Imessage_chat_db_path ->
      ( "MASC_IMESSAGE_CHAT_DB_PATH"
      , "$HOME/Library/Messages/chat.db"
      , "channel"
      , "Messages.app SQLite store; unset resolves under the account's home" )
    | Imessage_reply_mode ->
      ( "MASC_IMESSAGE_REPLY_MODE"
      , "(none)"
      , "channel"
      , "iMessage reply mode; parsed by the channel gate" )
    | Imessage_self_chat_guid ->
      ( "MASC_IMESSAGE_SELF_CHAT_GUID"
      , "(derived)"
      , "channel"
      , "Explicit note-to-self chat handle; unset resolves from chat.db" )
    | Imessage_poll_interval_sec ->
      ( "MASC_IMESSAGE_POLL_INTERVAL_SEC"
      , "(none)"
      , "channel"
      , "iMessage poll interval in seconds; parsed by the gateway" )
    | Imessage_cursor_path ->
      ( "MASC_IMESSAGE_CURSOR_PATH"
      , "(derived)"
      , "channel"
      , "Where the last delivered message ROWID is kept" )
  ;;

  let env_name t = let n, _, _, _ = spec t in n

  let row t =
    let env_name, default_display, category, description = spec t in
    { env_name; default_display; category; description }
  ;;

  let get t = Env_config_core.trim_opt (Env_config_core.raw_value_opt (env_name t))
end

module Float_knob = struct
  type t =
    | Sse_reconnect_min_interval_s
    | Sse_connect_window_s
    | Full_health_refresh_timeout_sec
  [@@deriving enumerate]

  let spec = function
    | Sse_reconnect_min_interval_s ->
      ( "MASC_SSE_RECONNECT_MIN_INTERVAL_S"
      , "transport.sse_reconnect_min_interval_s"
      , "runtime"
      , "Minimum interval between SSE reconnects for one session; <= 0 disables \
         the cooldown" )
    | Sse_connect_window_s ->
      ( "MASC_SSE_CONNECT_WINDOW_S"
      , "transport.sse_connect_window_s"
      , "runtime"
      , "Sliding window over which SSE reconnects are counted; <= 0 disables \
         the window limit" )
    | Full_health_refresh_timeout_sec ->
      ( "MASC_FULL_HEALTH_REFRESH_TIMEOUT_SEC"
      , "maintenance.full_health_refresh_timeout_sec"
      , "runtime"
      , "Timeout for a /health?full=1 cache refresh; floored at 1s" )
  ;;

  let env_name t = let n, _, _, _ = spec t in n
  let toml_key t = let _, k, _, _ = spec t in k
  let default t = Shipped_runtime_toml.float (toml_key t)

  let row t =
    let env_name, _, category, description = spec t in
    { env_name
    ; default_display = Printf.sprintf "%g" (default t)
    ; category
    ; description
    }
  ;;

  let get t = Env_config_core.get_float ~default:(default t) (env_name t)
end

let all_rows =
  List.map Int_knob.row Int_knob.all
  @ List.map Float_knob.row Float_knob.all
  @ List.map String_opt_knob.row String_opt_knob.all
;;
let rows_in ~category = List.filter (fun r -> String.equal r.category category) all_rows
