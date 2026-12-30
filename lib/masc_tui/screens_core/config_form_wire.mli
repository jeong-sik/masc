(** Pure projection of {!Masc_tui_protocol.Wire_config} schema fields into
    {!Masc_tui_ui.Form} values, provenance badges, and reload scopes.

    Shared by both {!Overlay_settings} and {!Masc_tui_screens_ops.Keeper_config_view}
    so Settings and Keeper Config tabs never diverge on secret masking,
    env-override provenance, numeric/string coercion, or localized JSON
    summaries. *)

open Masc_tui_core
open Masc_tui_ui
open Masc_tui_protocol

val is_secret_field : Wire_config.schema_field -> bool
(** [true] when [f.secret] is set or [f.kind] is {!Wire_config.Field_secret}. *)

val form_provenance_of_wire :
  target:Wire_config.config_target ->
  env:string option ->
  Wire_config.provenance ->
  Form.provenance

val reload_scope_of_wire : Wire_config.reload_scope -> Form.reload_scope

val summarize_structured_json : lang:Say.lang -> Yojson.Safe.t -> string

val form_value_of_wire_field :
  lang:Say.lang -> Wire_config.schema_field -> Form.field_value
(** Project a schema field's wire value into a {!Form.field_value}.
    Fields with {!is_secret_field} always stay masked or display their
    [[env:NAME]] binding rather than exposing raw values. *)
