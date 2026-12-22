(** Layer 2 of the Runtime TOML parser: the model tables. It reads each
    model's capabilities, thinking-control format, sampling bounds and
    reasoning effort. *)

open Runtime_toml_base

val exact_non_empty_string_opt_field :
  path:string ->
  Otoml.t ->
  string -> (string option, parse_error list) result

val legacy_model_capability_keys : string list

val legacy_model_keys : string list

val thinking_control_format_key : string
(** The capability that says how a wire switches reasoning on and off. *)

val accepted_reasoning_efforts_key : string
(** The capability that lists the efforts the model takes. *)

val supports_image_input_key : string
val supports_image_output_key : string
(** The capabilities that say a model reads or makes images. *)

val sampling_capability_errors :
  path:string ->
  described_at:string ->
  capabilities:Runtime_schema.model_capabilities option ->
  top_k:int option -> min_p:float option -> parse_error list
(** The sampling values set at [path] that the model's table, [described_at],
    does not say it takes. A model with no declared capabilities refuses none
    of them here. *)

val parse_model_row :
  path:string -> string -> Otoml.t -> (Runtime_schema.model_spec list, parse_error list) result
(** Read one model table that stands at [path], under the id given. *)

val parse_models :
  Otoml.t ->
  (Runtime_schema.model_spec list, parse_error list) result
