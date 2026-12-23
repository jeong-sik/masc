(** Run one CLI slot of an exact-output lane as an official-client one-shot.

    An exact-output lane may declare official-client runtime ids among the
    slots it walks ({!Exact_lane_slots}). This module runs one such slot. It
    mirrors the HTTP contract deliberately:

    - the prompt carries the lane schema in the exact Agent Core sentence
      ({!Agent_core.Exact_output.schema_instruction_text}), so the model gets
      the same words on both transports, except where the client does not
      accept a written value (see {!prompt_with_schema});
    - the answer is parsed with a strict [Yojson.Safe.from_string] — no fence
      stripping, no repair — because that is precisely what Agent Core does to
      a [Json_syntax_only] HTTP body. An unparseable answer is the CLI's
      [Invalid_json_output] and the walk advances, exactly like an HTTP slot.

    Domain validation stays with the lane consumer, as it does on the HTTP
    path. *)

type failure =
  | Unknown_runtime of { runtime_id : string }
      (** No configured runtime holds this id
          ([Runtime.get_runtime_by_id] answered [None]). A lane slot is a
          CLI slot only because its id named an official client when the
          registry was published, so through a lane this is a runtime the
          table lost since; it stays a distinct case from
          {!Not_an_official_client} for a caller that dispatches a
          [runtime_id] the loader never validated. *)
  | Not_an_official_client of { runtime_id : string }
      (** The id resolves to a configured runtime this module may not run: a
          provider-dispatched (HTTP / [Agent_core]) runtime rather than an
          official client. The registry makes a slot a CLI slot only when
          its runtime is an official client, so through a lane this is a
          runtime the table rebound since. *)
  | Execution_failed of
      { runtime_id : string
      ; cause : Fusion_official_client.failure
      }
      (** The client failed to produce an answer: admission, spawn, timeout,
          bridge, or an empty response. *)
  | Invalid_json_output of
      { runtime_id : string
      ; detail : string
      }
      (** The client answered, but the text is not one JSON value. *)
  | Invalid_domain_output of
      { runtime_id : string
      ; detail : string
      }
      (** JSON parsed, but the consumer rejected its domain value. *)
  | Held of
      { runtime_id : string
      ; until : float
      }
      (** Not called: the provider stated a time before which this runtime
          is not to be called -- its quota scope's stated reset, or the end of
          its own usable Retry-After, whichever is later
          (RFC-exact-lane-waits-for-a-stated-reset). [until] is that time in
          Unix epoch seconds. *)

val failure_to_string : failure -> string

val refused_for_binding_rest : failure -> bool
(** [true] only when the client refused for its account's standing: Claude
    [Quota_blocked], a Codex turn refused for spent usage
    ([Usage_limit_exceeded], [Session_budget_exceeded]), [Rate_limit_exceeded],
    or [Server_overloaded], or an ACP refusal classified as hard
    quota or rate-limited. Such a refusal says nothing about the prompt, so
    the same prompt can be served once the account frees. A [Held] slot is
    that refusal without the call, so it is [true] too. Every other failure is
    [false]. *)

val refused_for_input_size : failure -> bool
(** [true] only when the client refused for the prompt's size: the prompt
    exceeded the model's context window (Claude [Context_window_exceeded],
    Codex [Context_window_exceeded], or an ACP context-overflow RPC error), or
    the client refused before sending a message longer than its host keeps
    whole (ACP [Message_over_client_limit], #41906). *)

val output_schema_for_api_format
  :  Runtime_schema.api_format
  -> Yojson.Safe.t
  -> Yojson.Safe.t option
(** Return [Some output_schema] when the transport has an output-schema channel
    ([Holds_output_schema]) and [None] when it carries structured output via
    prompt instructions alone ([No_output_schema_channel], e.g. [Acp_runtime]). *)

val output_schema_for_runtime
  :  Runtime_instance.t
  -> Yojson.Safe.t
  -> Yojson.Safe.t option

(** Emitted only after runtime admission, just before the runner and just after
    its raw response. Observers retain failed syntax/semantic evidence without
    changing slot progression or output validation. *)
type attempt_observation =
  | Dispatching of { runtime_id : string }
  | Raw_response of { runtime_id : string; text : string }

type runner =
  runtime:Runtime_instance.t
  -> system_prompt:string
  -> output_schema:Yojson.Safe.t
  -> prompt:string
  -> (string, Fusion_official_client.failure) result
(** The effectful edge, injectable for tests. [runtime] is the exact object
    admitted by [run], retained across observer callbacks and catalog reloads.
    The default wraps
    {!Fusion_official_client.run_with_images} and preserves its typed failures.

    [output_schema] is the caller's own domain schema, handed to whatever
    channel the transport has so the client holds its own answer to the shape
    instead of only being asked for it in prose. Claude and Codex have one, by
    two routes: [--json-schema] on Claude, [outputSchema] on the Codex v2
    [turn/start] request. Muse
    Code has none ([No_output_schema_channel]), so the default runner omits
    [?output_schema] on Muse Code and relies on the prompt schema instruction
    plus strict JSON parsing. *)

val default_runner : base_dir:string -> images:Fusion_official_client.image_input list -> runner
(** Bind the ordered pictures to the same official-client dispatch as a
    text prompt. The client owns its quota observations and authorization. *)

val guarded_runner
  :  base_dir:string
  -> images:Fusion_official_client.image_input list
  -> model:string
  -> on_refusal:(string -> Fusion_official_client.model_refusal -> unit)
  -> runner
(** Require the configured model during selection and match its exact API
    identity against the answer before parsing it. [on_refusal] distinguishes
    a selection failure on this slot from a rerouted turn. *)

val run
  :  ?runner:runner
  -> ?observe:(attempt_observation -> unit)
  -> base_dir:string
  -> runtime_id:string
  -> system_prompt:string
  -> requirement:Agent_core.Exact_output.output_requirement
  -> prompt:string
  -> unit
  -> (Yojson.Safe.t, failure) result
(** Execute [prompt] (suffixed with the lane schema instruction) once on
    [runtime_id] and parse the answer as a single JSON value. *)

val run_selected
  :  ?runner:runner
  -> ?observe:(attempt_observation -> unit)
  -> base_dir:string
  -> runtime:Runtime_instance.t
  -> system_prompt:string
  -> requirement:Agent_core.Exact_output.output_requirement
  -> prompt:string
  -> unit
  -> (Yojson.Safe.t, failure) result
(** Use the runtime the exact walk admitted against its account seat.
    The runner still checks official-client ownership and authorization.
    A catalog reload during the walk cannot substitute another client. *)

val prompt_with_schema :
  requirement:Agent_core.Exact_output.output_requirement -> prompt:string -> string
(** The exact text [run] submits to a client that returns what the model
    writes (Claude Code, Codex, the ACP hosts), including its schema
    instructions. *)

type input_capacity =
  { runtime_id : string
  ; capacity : Runtime_codex_app_server.input_capacity
  }
val input_capacity : failure -> input_capacity option
(** Server-reported capacity for the failed official-client slot, never inferred
    from diagnostic prose or generic invalid parameters. *)
