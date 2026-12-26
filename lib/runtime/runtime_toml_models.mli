(** Layer 2 of the Runtime TOML parser: a model's capabilities, its
    thinking-control format and its sampling bounds. *)

open Runtime_toml_base

val exact_non_empty_string_opt_field :
  path:string ->
  Otoml.t ->
  string -> (string option, parse_error list) result

val thinking_control_format_key : string
(** The capability that says how a wire switches reasoning on and off. *)

val thinking_control_format_name : Runtime_schema.thinking_control_format -> string
(** The word a file writes for it. *)

val thinking_control_token_key : string
(** The word of the chat template that turns reasoning on, for the control that
    needs one. *)

val accepted_reasoning_efforts_key : string
(** The capability that lists the efforts the model takes. *)

val anthropic_thinking_control_key : string
(** The capability that says how Claude's API is told to think, for a model the
    catalog does not say it of. *)

val speed_key : string
(** The key of a step that says how fast it asks to be answered. *)

val supports_image_input_key : string
val supports_image_output_key : string
(** The capabilities that say a model reads or makes images. *)

val parse_model_capabilities :
  path:string -> Otoml.t -> (Runtime_schema.model_capabilities, parse_error list) result
(** Read the capabilities table of a model. *)

val sampling_capability_errors :
  path:string ->
  described_at:string ->
  capabilities:Runtime_schema.model_capabilities option ->
  top_k:int option -> min_p:float option -> parse_error list
(** The sampling values set at [path] that the model's table, [described_at],
    does not say it takes. A model with no declared capabilities refuses none
    of them here. *)

val parse_model_row :
  path:string -> string -> Otoml.t -> (Runtime_schema.model_spec, parse_error list) result
(** Read the values of a model stated at [path], under the id given. *)
