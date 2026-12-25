(** Env_setting — knobs whose names a closed type holds, so a reader names a
    constructor and never a string.

    What the operator sees of an {!Int_knob} or a {!Float_knob} is its row in
    {!Keeper_runtime_setting_registry}. The {!String_opt_knob} variables are
    the ones {!Env_config_imessage} reads behind the [\[imessage\]] table. *)

module Int_knob : sig
  type t =
    | Sse_connect_max_in_window
    | Board_flusher_inbox_capacity
    | Executor_domain_count
    | Workspace_file_max_read_bytes
    | Tcp_listen_backlog
    | Gc_space_overhead
    | Channel_gate_max_content_bytes
  [@@deriving enumerate]

  val env_name : t -> string
  val toml_key : t -> string
  val default : t -> int
  val get : t -> int
end

module Float_knob : sig
  type t =
    | Sse_reconnect_min_interval_s
    | Sse_connect_window_s
  [@@deriving enumerate]

  val env_name : t -> string
  val toml_key : t -> string
  val default : t -> float
  val get : t -> float
end

module String_opt_knob : sig
  type t =
    | Imessage_chat_db_path
    | Imessage_reply_mode
    | Imessage_self_chat_guid
    | Imessage_poll_interval_sec
    | Imessage_cursor_path
  [@@deriving enumerate]

  val env_name : t -> string

  val get : t -> string option
  (** The trimmed value, or [None] when the variable is unset or blank. *)
end
