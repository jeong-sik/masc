(** What a save of runtime.toml is refused for, judged against the file it replaces. *)

type key_files =
  | Are_here  (** An account whose key file is missing refuses the save. *)
  | May_follow
      (** It does not: the account answers nothing until its file arrives, as
          when the file goes away after a save. *)

val judged_orders : Runtime_schema.config -> Runtime_order_admission.judgement

val undeclared_seats :
  runtimes:Runtime_instance.t list -> Runtime_schema.exact_output_lane_decl list ->
  Runtime_config_error.exact_lane_cli_slot_seats_undeclared list

val parse_and_validate_config_text :
  config_path:string -> ?called:string -> string ->
  (Runtime_config_load.materialized_config * Runtime_schema.exact_output_lane_decl list, string) result

type checked =
  | Loads of Runtime_config_load.materialized_config * Runtime_schema.exact_output_lane_decl list
  | No_model_yet
      (** There is nothing to run, before the save as after it
          ({!Runtime_schema.has_no_model_yet}). *)

val validate_save_text :
  config_path:string -> ?called:string -> ?order_names:(string * string) list ->
  ?key_files:key_files -> string -> (checked, string) result
