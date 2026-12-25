(** What MASC and an ACP host say to each other: the drivers and their profiles, the session data, prompt blocks and stream events, and the JSON readers they share. *)

val resolve_mode_for_posture
  :  driver:Runtime_acp_driver.driver
  -> posture:Runtime_native_tools.posture
  -> configured_mode:string option
  -> string
(** Resolve the ACP session mode bounded by [posture]:
    - [Native_none] always enforces [mode_for_native_none].
    - [Native_read] permits [configured_mode] only when it matches the driver's
      declared [mode_for_native_none] or [mode_for_native_read]; any other
      value is clamped to [mode_for_native_read].
    - [Native_full] accepts any non-empty [configured_mode], defaulting to
      [mode_for_native_full]. *)

(** {1 Configuration & wire types} *)

type mcp_http_server =
  { name : string
  ; url : string
  ; headers : (string * string) list
  ; tool_names : string list
    (** The tools the server lists. [muse acp] is told to offer the server's
        tools only when this is non-empty: its tool list fails the first turn
        on a name that matches nothing, and a server that lists no tool
        matches nothing. *)
  }

val mcp_http_server_of_bridge : Runtime_official_client_mcp_http.t -> mcp_http_server
(** The server a host is started with for [bridge]. The name, URL, headers and
    tool names are all read from the bridge, so they cannot disagree with what
    the bridge serves. *)

(** Where the operator wants the host to compact its session during a turn:
    [threshold] of [limit_tokens], from the model's [agent-compaction-threshold]
    and the lane's limit. *)
type agent_compaction =
  { limit_tokens : int
  ; threshold : float
  }

type config =
  { driver : Runtime_acp_driver.driver
  ; cli_path : string
      (** The client command, looked for at each start
          ({!Runtime_official_cli_install.spawn_path}). *)
  ; args : string list
  ; strip_env : string list
  ; skills_dirs : string list
  ; contributor_mode : Runtime_acp_driver.contributor_mode
      (** Passed to the host as [--contributor-mode] for [Muse_code]; the
          other drivers ignore it. *)
  ; start_effort : Llm_provider.Reasoning_effort.t option
      (** The effort an {!Runtime_acp_driver.Effort_at_start} host starts with. [None] leaves the
          host's own default. The other drivers ignore it: their session calls
          take [?effort]. *)
  ; cwd : string
  ; oauth_source : string option
      (** Optional Antigravity OAuth token file; when [None] on Antigravity,
          the user's existing [~/.gemini/antigravity-cli] directory is linked
          into the managed [--gemini-dir] without mutating Keychains. *)
  ; dangerously_skip_permissions : bool
  ; agent_compaction : agent_compaction option
      (** Passed to the host through its {!Runtime_acp_driver.compaction_point_channel} when it
          starts. [None] leaves the host's own default. {!Runtime_acp_client.start} refuses
          [Some _] for a driver whose host takes no compaction point. *)
  ; git_author_environment : (string * string) list
      (** Set on the host over the environment it inherits
          ({!Runtime_child_environment.set}): the names its git commits
          carry. A Keeper's turn gives the Keeper's names
          ([Keeper_official_client_host.git_author_environment]). [[]] leaves
          the host the git identity it inherits. *)
  }

val default_config : driver:Runtime_acp_driver.driver -> cwd:string -> config

type agent_capabilities =
  { load_session : bool
  ; resume_session : bool
  ; close_session : bool
  ; additional_directories : bool
  ; image_prompt : bool
  ; embedded_context : bool
  ; mcp_http : bool
  ; antigravity_system_prompt_append : bool
  ; antigravity_tier : string option
  }

type config_option =
  { id : string
  ; name : string
  ; category : string option
  ; current_value : string
  ; available_values : string list
  }

type session_info =
  { session_id : string
  ; current_mode_id : string option
  ; available_modes : string list
  ; current_model_id : string option
      (** Effective selection, including an acknowledged request. *)
  ; reported_model_id : string option
      (** A model identified by the session itself. An acknowledgement
          without an updated identity cannot supply this field. *)
  ; reported_effort : string option
      (** Last explicit effort in this selection. A model-only update does
          not retract it. A new selection starts without a reported level. *)
  ; available_models : string list
  ; config_options : config_option list
  ; antigravity_tier : string option
  ; replayed_context_used : int option
  ; replayed_context_size : int option
  }

type stop_reason =
  | End_turn
  | Max_tokens
  | Max_turn_requests
  | Refusal
  | Cancelled
  | Other_stop_reason of string

val stop_reason_to_string : stop_reason -> string

type prompt_block =
  | Text_block of string
  | Image_block of
      { mime_type : string
      ; base64_data : string
      }

(** Official ACP v1 [ToolKind] wire enum plus vendor ["mcp"] extension and
    diagnostic {!Tool_unknown}. Security policies treat {!Tool_unknown} as
    highest-restriction (always denied and effect-fenced). *)
type tool_kind =
  | Tool_read
  | Tool_edit
  | Tool_delete
  | Tool_move
  | Tool_search
  | Tool_execute
  | Tool_think
  | Tool_fetch
  | Tool_switch_mode
  | Tool_other
  | Tool_vendor_mcp
  | Tool_unknown of string
[@@deriving show, eq]

val tool_kind_of_string : string -> tool_kind

val tool_kind_to_string : tool_kind -> string

type mcp_server_qualifier =
  | Explicit_server of string
      (** Wire payload explicitly named an MCP server using a syntax declared
          in the active driver's {!Runtime_acp_driver.driver_profile.mcp_identifier_syntaxes} or
          structured [_meta]. *)
  | Implicit_mcp_kind
      (** Wire payload declared ACP tool kind {!Tool_vendor_mcp} with an
          unqualified tool name. *)

(** What a host does inside its own session. It leaves nothing outside, so a
    turn that did only this can be sent again. Grok Build asks before the first
    two once MASC's [ask] rule applies ({!Runtime_grok_home}). *)
type host_session_tool =
  | Plan_list
      (** The session's plan list: Grok Build [todo_write], Mistral Vibe
          [vibe.todo]. *)
  | Mcp_tool_search
      (** Reads the schemas of the session's MCP servers: Grok Build
          [search_tool], Mistral Vibe [search_tool_functions]. *)
  | Session_wait
      (** Waits for time to pass or for the session's next input: Mistral Vibe
          [self.sleep] and [self.wait]. *)
  | Saved_result_read
      (** Reads back a tool result the host saved in its own folder and showed
          the model as a path: Antigravity [read_file] inside
          {!Runtime_antigravity_kept_dir.brain}. *)
  | Context_compaction
      (** The host puts a summary in place of what the session held. The model
          calls the four tools above; the host does this one on its own, so it
          does not show that the model answered. Mistral Vibe marks it in
          [_meta.checkpoint_kind]. Muse Code marks it only in its journal
          ({!Runtime_muse_session_log.compaction_calls}), which {!Runtime_acp_client.prompt} reads
          when the prompt is over. *)

type tool_call_identity =
  | Mcp_tool of
      { server : mcp_server_qualifier
      ; tool_name : string
      }
  | Managed_mcp_schema_read of
      { mcp_server_name : string
      ; path : string
      }
      (** Read-only lazy MCP schema file lookup strictly inside this client's
          MASC-managed [<gemini_dir>/antigravity-cli/mcp/<server>] directory. *)
  | Host_session_tool of
      { tool : host_session_tool
      ; name : string option
          (** The host's own name for the tool. [None] when it named none, as
              for a compaction. *)
      }
      (** Recognized only from the host's structured name under a driver
          that has such tools, with no kind, [think] or [other]; a
          [Saved_result_read] from the paths it names, with kind [read]. A
          policy that
          admits MASC's MCP tools admits it; [Allow_host_image_generation]
          and [Deny_all] do not. *)
  | Native_tool of
      { name : string option
      ; kind : tool_kind option
      ; read_paths : string list option
          (** The paths the call names in [locations] and in its input's
              path keys. [None] when it names none, or when its input has
              fields but no path key or a path that is not a non-empty
              string. *)
      }

type tool_call_status =
  | Tool_pending
  | Tool_in_progress
  | Tool_completed
  | Tool_failed
  | Tool_other_status of string

type stream_event =
  | Text_delta of
      { text : string
      ; message_id : string option
        (** The [messageId] the host put on the chunk. Chunks of one assistant
            message share it; [None] when the host sends no id. *)
      }
  | Media_output of Runtime_acp_media.media_output
      (** Decoded [type = "image"] content chunk emitted in [agent_message_chunk]. *)
  | Thought_delta of string
  | Tool_call_started of
      { tool_call_id : string
      ; title : string
      ; kind : tool_kind option
      ; status : tool_call_status
      ; raw_input : Yojson.Safe.t option
      ; identity : tool_call_identity
      }
  | Tool_call_updated of
      { tool_call_id : string
      ; title : string option
      ; kind : tool_kind option
      ; status : tool_call_status option
      ; raw_input : Yojson.Safe.t option
      ; raw_output : Yojson.Safe.t option
      ; identity : tool_call_identity option
      ; media_outputs : Runtime_acp_media.media_output list
      }
      (** Incremental [tool_call_update] notification: [title], [status], and
          [raw_output] reflect the update frame's own delta fields, whereas
          [kind], [raw_input], and [identity] reflect the monotonically merged
          [tool_call] + [tool_call_update] wire state ([identity = None] only
          when neither tracked prior state nor this frame carries identity
          fields). {!Runtime_acp_client.prompt} also sends one for a call of the prompt that Muse
          Code's journal turned out to name as a compaction; it holds nothing
          but [tool_call_id] and [identity]. *)
  | Usage_updated of
      { used : int option
      ; size : int option
      ; prompt_tokens : int option
      ; completion_tokens : int option
      ; cached_tokens : int option
      ; cached_write_tokens : int option
      ; thought_tokens : int option
      ; total_tokens : int option
      }
  | Mode_updated of string
  | Config_options_updated of config_option list

val protocol_version : int

val parse_stop_reason : string -> stop_reason

val wire_text : string -> string

type 'a json_decoder = { decode : Yojson.Safe.t -> ('a, string) result }

val json_field : string -> Yojson.Safe.t -> Yojson.Safe.t option

val json_string_opt : string -> Yojson.Safe.t -> string option

val json_int_opt : string -> Yojson.Safe.t -> int option

val json_bool_or : default:bool -> string -> Yojson.Safe.t -> bool

val json_list_opt : string -> Yojson.Safe.t -> Yojson.Safe.t list option

val parse_tool_status : string -> tool_call_status

val config_snapshot : Yojson.Safe.t -> config_option list option

val parse_config_options : Yojson.Safe.t -> config_option list

val trim_nonempty_opt : string option -> string option

val first_non_empty_json_string : string list -> Yojson.Safe.t -> string option
