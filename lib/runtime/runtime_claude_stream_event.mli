(** What a running Claude turn reports as it goes: text, tool calls, background tasks and finished content. *)

(** A partial block keeps the SDK message id and block index. A complete-only
    envelope has its own UUID and content ordinal; neither is a turn-wide text
    bucket. This identity is separate from native tool occurrence identity. *)
type content_block =
  | Partial_block of { message_id : string; index : int }
  | Assistant_block of { uuid : string; ordinal : int }

type content_channel = Text_content | Thinking_content

type complete_child_content =
  { invocation : Runtime_claude_input_attribution.ticket
  ; observation_id : string
  ; parent_tool_use_id : string
  ; parent_occurrence : Runtime_claude_native_work.native_agent_parent_witness option
  ; message_id : string option
  ; model : string
  ; block : content_block
  ; channel : content_channel
  ; text : string
  }
(** Validated complete-frame child model content from the actual runtime
    invocation. Only {!Runtime_claude_code.run_turn} builds this record; capturing a genuine
    parent witness cannot attach a different body or literal parent to it.
    [invocation] is the native registry's actual immutable Prepared ticket,
    even when the parent is unknown. [observation_id] is minted once per actual
    accepted complete child model envelope and shared by its body blocks. It is
    distinct across repeated accepted provider envelopes, including an unknown
    observation before its parent and a later known snapshot. It is an opaque
    observation identity, not a delivery/commit receipt or ordering clock.
    This proves observed provider provenance,
    not child consumption of a parent input group or Task/run ownership. *)

type stream_event =
  | Turn_started of
      { turn_id : string
      ; model : string
      }
  | Text_delta of
      { message_id : string option
      ; block : content_block
      ; text : string
      }
      (** A partial text delta or the missing suffix of a complete [assistant]
          block. [message_id] is the frame's
          [message.id]. The CLI writes each content block of a response as
          its own frame under the same id, so blocks sharing an id are one
          assistant message and a new id is the next one. [None] when the
          frame carries no id. Complete-envelope body isolation admits only
          root model responses here. Partial events rely on the SDK's
          main-session-only contract; their parser checks the session and
          event shape without independently validating parent scope. *)
  | Thinking_delta of
      { message_id : string option
      ; block : content_block
      ; text : string
      }
      (** Provider-exposed thinking text from partial or complete assistant
          blocks. Complete child envelopes use [Child_content_observed];
          partial attribution relies on the SDK main-session-only contract
          described on [Text_delta]. Opaque signatures and redacted payloads
          are not text. *)
  | Child_content_observed of complete_child_content
      (** Provider-exposed text or thinking from a complete child assistant
          envelope, retaining its literal parent call and [Assistant_block]
          UUID/content ordinal. [None] means the envelope has no message id.
          [model] is the child envelope's reported model, never a root model.
          Each accepted envelope reports a body snapshot, including empty
          text. The host observation ID distinguishes actual accepted frames,
          including repeated provider UUIDs; its original ordinal/channel owns
          each body. Redelivery of that observation can be applied idempotently;
          a separate accepted replay is not agreement of changed replay bodies. The
          parent call is provenance, not an inferred task owner.
          [parent_occurrence] is the registry's fact when this body is observed,
          even before task registration or after native return. [None] means
          the parent is unknown, ambiguous, not a root built-in Agent, or not
          admitted under Native_full. It preserves the supplied body and parent
          ID and never retroactively upgrades an earlier unknown observation.
          A later observation is not certification of the earlier binding. Child
          content cannot supply the root reply, root response-emitted evidence,
          model or usage. This is separate from root partial reconciliation.
          Keeper can deliver private content through its separate bound/rejected
          observation callback. Driver sinks, child display and persistence are
          not yet connected. *)
  | Content_block_stopped of { block : content_block; channel : content_channel }
      (** Published once after a partial block's stop and complete-envelope
          reconciliation, in either wire order. A late complete suffix precedes
          this event under the original identity. Complete-only blocks close
          after their content. Empty partial blocks close at their wire stop. *)
  | Dynamic_tool_started of
      { call_id : string
      ; tool_name : string
      ; arguments : Yojson.Safe.t
      }
  | Dynamic_tool_finished of { call_id : string }
  | Native_tool_started of Runtime_native_tools.observation
  | Native_tool_finished of Runtime_native_tools.finished
  | Native_tool_progress of
      { identity : Runtime_native_tools.action_identity
      ; progress : Runtime_native_tools.progress
      }
      (** A UUID-deduplicated root heartbeat or Agent retry notice matched to the literal parent call
          in this invocation. Invalid/unowned observations neither publish a
          tool row nor fail a healthy turn. Agent retry requires Native_full;
          clear matches an earlier notice's opaque progress id and agent type.
          No progress-id prefix is parsed. *)
  | Native_task_observed of Runtime_claude_native_work.native_task_observation
  | Usage_windows_reported of Runtime_provider_usage_window.report
      (** The windows a [rate_limit_event] reported. {!Runtime_claude_code.run_turn}
          records them for the account before the host hears of them. *)
  | Provider_retry_observed of Runtime_claude_api_retry.t
      (** A root API request retry in this exact session. Independent of native
          tool retries, fallback attempts and thinking. Malformed or other-session
          notices are ignored; no private error text is published. *)
  | Conversation_compacted
      (** The client reported a [compact_boundary]: it summarised the
          conversation during this turn, so the copies the session held of
          earlier prompts are no longer there as sent. *)
  | Usage_reported of
      { session_id : string
      ; turn_id : string
      ; model : string
      ; usage : Runtime_claude_turn.turn_usage
      }
      (** The turn's spend from the result frame of [session_id] ([turn_id]
          is its [uuid]),
          emitted once the frame is known to be this session's and before it
          decides whether the turn succeeded, so a failed turn still reports
          it. Absent when the frame carries no usage or no model response was
          measured. *)
  | Turn_finished of { text : string }

type complete_content_scope =
  | Root_model_content
  | Child_model_content of { parent_tool_use_id : string; observation_id : string }
  | Diagnostic_content

val emit_stream_event : ('a -> unit) option -> 'a -> unit
