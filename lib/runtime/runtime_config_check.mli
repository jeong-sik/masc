(** What a save of runtime.toml is refused for, judged against the file it replaces. *)

type key_files =
  | Are_here  (** An account whose key file is missing refuses the save. *)
  | May_follow
      (** It does not: the account answers nothing until its file arrives, as
          when the file goes away after a save. *)

val fusion_seats_on_no_order : string -> (string list, string) result
(** What is wrong with each Fusion seat of a runtime.toml text that names no
    order of it, one message a seat, whether or not [\[fusion\]] is on. Every
    run of its preset fails there. A save judges only the seats it adds, so
    {!Runtime_config_commit.validate_config_text} takes a text whose seats were broken on disk
    already. *)

val judged_orders : Runtime_schema.config -> Runtime_order_admission.judgement

val undeclared_seats :
  runtimes:Runtime_instance.t list -> Runtime_schema.exact_output_lane_decl list ->
  Runtime_config_error.exact_lane_cli_slot_seats_undeclared list

val parse_and_validate_config_text :
  config_path:string -> ?called:string -> ?order_names:(string * string) list -> string ->
  (Runtime_config_load.materialized_config * Runtime_schema.exact_output_lane_decl list, string) result

val validate_save_text :
  config_path:string -> ?called:string -> ?order_names:(string * string) list ->
  ?key_files:key_files -> string ->
  (Runtime_config_load.materialized_config * Runtime_schema.exact_output_lane_decl list, string) result
