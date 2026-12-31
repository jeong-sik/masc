(** What one call of a Keeper tool does, and whose text its result brings into
    the session: RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.4.

    The kind of the call is decided by the tool's closed vocabulary and its
    typed input, never by the handler alone: one handler runs tools of
    different kinds. A name the vocabulary does not have is {!Unresolved}.
    What the turn then does with the answer is the RFC's later layers: the
    session record (layer 2) keeps the writers, the ask (layer 5) reads the
    kind. *)

type 'a known = 'a Keeper_tool_effect_vocabulary.known =
  | Before_call of 'a
      (** The tool's name, its input and the turn decide it before the call. *)
  | At_handler
      (** Only the handler can say: it resolves where the call lands, or the
          rows it read name their writers. *)

type t = Keeper_tool_effect_vocabulary.t =
  | Known of
      { effect_kind : Outside_text_laws.effect_kind known
      ; writers : Outside_text_writer.identity list known
      }
  | Unresolved
      (** A name the handler's vocabulary does not have, or an input the tool
          cannot read: [Writes_outside] with [{Unknown}] (§3.4). *)

val of_call :
  sandbox:(Keeper_types_profile_sandbox.sandbox_profile * Keeper_types_profile_sandbox.network_mode) ->
  Keeper_tool_descriptor.t ->
  Yojson.Safe.t ->
  t
(** The call of a descriptor's tool with the input its handler receives
    ({!Keeper_tool_descriptor.translate_input_for_descriptor}).
    [sandbox] contains the effective profile and network mode together.
    A command's output is the workspace's alone only when
    {!Keeper_types_profile_sandbox.command_is_offline} holds and the call names
    no [stdin_result] ({!Outside_text_laws.command_writers}): a stored result
    is [Unknown_writer]'s here as [keeper_artifact_read] reads it.
    A file read is the workspace's, except one that names a path in /tmp of an
    SSH host ({!Keeper_sandbox_remote_lane.names_shared_tmp}): that is
    [Unknown_writer]'s, as the output of a command there is.

    - [keeper_surface_post], [keeper_surface_react] and
      [keeper_surface_slack_session] are [At_handler] in kind: the handler
      resolves where the call lands, and {!post_effect} compares it with the
      conversation the turn came from. [masc_ask] is the same, with
      {!ask_effect}.
    - A Lane Add-on tool is [Writes_outside] until its package declares an
      effect. Its result names the installation and the tool beside
      [Unknown], until the package declares who writes it (§3.8). *)

type destination = Surface of [ `Post | `Reaction | `Slack_session ] | Question

val with_destination :
  fixed:(Outside_text_laws.effect_kind -> 'a) ->
  resolve:(destination -> 'a) ->
  Keeper_tool_descriptor.t -> Yojson.Safe.t -> 'a
(** Resolve only calls whose effect depends on a destination. A caller can
    keep the destination with the effect for the whole human review. *)

(** Where a call leaves its words, when its tool or its input says so. The
    effect of these calls is the same wherever that is. *)
type place =
  | Discord_thread  (** The channel that [keeper_surface_start_thread] opens one in. *)
  | Document  (** What [keeper_artifact_publish] publishes. *)
  | Draft
      (** The draft of a published document. Only the action [publish] of
          [keeper_artifact_draft] leaves words that others read. *)
  | Speech  (** What [keeper_voice_speak] says. *)

val place : Keeper_tool_descriptor.t -> Yojson.Safe.t -> place option

val landing :
  continuation:Keeper_continuation_channel.t option ->
  Keeper_surface_post.post_target ->
  Outside_text_laws.landing
(** Where a post lands, seen from the conversation the turn came from.
    [In_the_conversation] for the same kind of channel, the same channel id and
    the same thread. The user id and the workspace are not compared. A reply
    built from the continuation itself ([To_native]) is that conversation.
    [Beside_it] for another thread of its channel, or that channel itself. The
    channel of another Discord thread is the one the gateway knows now: a
    thread it does not know counts as a channel of its own. Anything else, or
    a turn without a continuation, is [In_another_channel]. *)

val post_effect :
  continuation:Keeper_continuation_channel.t option ->
  Keeper_surface_post.post_target ->
  Outside_text_laws.effect_kind
(** [Answers_here] when the post lands in the conversation the turn came from
    ({!landing}), else [Posts_elsewhere]. A reaction or a Slack session change
    gives the target it resolved in the same form. *)

val slack_reaction_effect :
  base_path:string ->
  keeper_name:string ->
  continuation:Keeper_continuation_channel.t option ->
  channel_id:string ->
  message_ts:string ->
  Outside_text_laws.effect_kind
(** As {!post_effect}, for a reaction that names a Slack message. The Keeper's
    incoming messages establish the thread of a reply. An outbound receipt
    alone leaves that reply [Posts_elsewhere]. *)

val ask_effect :
  continuation:Keeper_continuation_channel.t option ->
  asked:Keeper_continuation_channel.t ->
  Outside_text_laws.effect_kind
(** [Answers_here] when the question goes to the conversation the turn came
    from ({!Keeper_continuation_channel.same_conversation}). A question of a
    Slack or Discord turn goes back to that conversation; any other goes to
    the Keeper's own ask queue, which is not the conversation of a dashboard
    turn. *)

val browser_url_writers : url:string -> Outside_text_writer.identity list
(** Writers whose text navigating the browser to [url] may bring into the
    session: [Unknown_writer], plus [Web_domain host] when [url] carries a
    readable host ({!Tool_misc_web_fetch.source_host}), with a backslash read
    as a slash, the way a browser reads it. *)

val browser_result_writers :
  tool_name:string -> Yojson.Safe.t -> Outside_text_writer.identity list
(** Writers whose text a completed browser result may bring into the session:
    [Unknown_writer], [Addon_output ("browser", tool_name)], and every
    readable [Web_domain host] named by top-level page/tab URL fields
    ([url], [finalUrl], [currentUrl], [pageUrl], top-level [page]/[tab]
    objects, or entries of top-level [tabs]). Nested page content and body
    links are never added. *)

val browser_tabs_result_writers :
  tool_name:string -> Yojson.Safe.t -> Outside_text_writer.identity list
(** Like {!browser_result_writers} for [masc_browser_tabs], returning [[]]
    when the payload contains no open tabs and no top-level web URLs (for
    example [mode = "connections"] host inventory or an empty tab list). *)

val attached_service : t
(** A tool of a connected service that its declaration does not name in
    [read_tools]: [Writes_outside], whatever the service says of it while it
    runs. A declared read is [Sends_to_network]
    ({!Keeper_tool_approval_policy.undescribed_effect}). The result of either
    is [{Unknown}] (§3.4). *)

val skill_reader : t
(** [Within]. A skill that came with the repository has no writer, and one a
    Keeper published has its record: the reader resolves which. *)

val tool_search : t
(** [Within]. It lists what connected services say of their tools:
    [{Unknown}]. *)

val writers_before_call : t -> Outside_text_writer.identity list
(** The writers whose text the call's result may bring in, as known before the
    call runs. A call whose handler names the writers ([At_handler]) and an
    [Unresolved] call are [{Unknown}]: the handler has not read its rows
    yet. *)
