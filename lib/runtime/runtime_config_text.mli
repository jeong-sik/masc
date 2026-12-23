(** Pure runtime TOML transformations. Callers own file reads and commits. *)

val assignments_path : string list
(** The table of the Keeper assignments, as the keys of its path. *)

val edit_runtime_assignment_text :
  string -> keeper_name:string -> runtime_id:string option -> (string, string) result
(** Set or clear the assignment for one keeper, regardless of how the
    assignments table is written. The keeper name is one TOML key segment.
    Verifies the edited document before returning it to the caller to commit. *)

val put_on_order_text :
  string -> keeper_name:string -> order:string option -> (string, string) result
(** {!edit_runtime_assignment_text} for a choice somebody makes: [order] has
    to be the name of an order the same text declares, and the refusal says
    which ones it has. [None] clears the entry. *)

val update_egress_allow_text :
  string -> keeper_name:string -> allow:string list ->
  (string, Toml_line_editor.refusal) result
(** runtime.toml text with [keeper_name]'s [\[egress.keepers.<name>\]] table
    holding exactly [allow]. The table is replaced or appended,
    every other line is kept, and the replacement is wholesale rather than a
    merge: an allowlist is the complete statement of what a keeper may reach,
    so a write that kept unnamed entries would leave an operator unable to
    remove one. Pure; the commit is the caller's. *)

val remove_egress_allow_text :
  string -> keeper_name:string -> (string, Toml_line_editor.refusal) result
(** runtime.toml text without [keeper_name]'s egress table. The keeper then
    has no allowlist, which admits nothing rather than everything. Pure. *)

(** A place in runtime.toml that can name a lane. [\[runtime.media\]] overrides
    and [verifier_exact] slots name runtimes only and are not here. *)
type route_reference =
  | Keeper_assignment of string  (** [\[runtime.assignments\].<keeper>] *)
  | Default_runtime  (** [\[runtime\].default] *)
  | Spare_lane  (** [\[runtime\].spare] *)
  | Fusion_seat of
      { preset : string
      ; seat : Fusion_policy.seat_kind
      }  (** a seat of [\[fusion.presets.<preset>\]] *)

val route_reference_to_string : route_reference -> string
(** The operator's name for the place, e.g. [\[fusion.presets.trio\].judge]. *)

val route_references :
  Runtime_schema.config ->
  (string * Fusion_policy.seat_kind * string) list ->
  (route_reference * string) list
(** Every place the config can name a lane, with the route it names. Keeper
    assignments, then the default, then the Fusion seats as given, which are
    {!Fusion_config.seat_routes_of_toml}'s (preset, seat, route). Seat routes
    are trimmed, as a Fusion run trims them before it resolves them. The lane
    rename and remove writers read references from here. *)

val contains_newline : string -> bool
val update_runtime_scalar_text :
  string -> key:string -> runtime_id:string option ->
  (string, Toml_line_editor.nested_edit_error) result
(** Set [[runtime]].[key] to [runtime_id], or remove it for [None], in the
    declaration the file has: a [\[runtime\]] header, an inline
    [runtime = {...}] or dotted [runtime.key] keys. The result is read back;
    an edit the loader would read differently is refused. Removing a key the
    file does not hold returns the text unchanged. *)
val table_path_under : string -> string -> string
val lane_table_path : string -> string

(** Why an endpoint stayed in the registry when its Keeper was removed. *)
type own_endpoint_kept =
  | Endpoint_account_shared
      (** It is not declared [private_home = true]: any Keeper's call may name
          a shared account, so nothing here says it is unused. *)
  | Endpoint_account_named_again of string
      (** Another registry name reaches the same host, port and Unix user. *)
  | Endpoint_without_table_header
      (** It is declared inline or by dotted keys; the line editor removes
          only a table that has its own header. *)

type own_endpoint_edit =
  | Own_endpoint_removed of
      { text : string  (** The text without the endpoint's table. *)
      ; endpoint : Exec_ssh_endpoint.t  (** The entry that left. *)
      ; remaining : Exec_ssh_endpoint.t list  (** The entries [text] declares. *)
      }
  | Own_endpoint_undeclared  (** [\[exec.ssh.endpoints\]] has no such name. *)
  | Own_endpoint_kept of own_endpoint_kept

val own_endpoint_kept_to_string : own_endpoint_kept -> string

val remove_own_exec_ssh_endpoint_text :
  string -> Runtime_schema.config -> endpoint_name:string ->
  (own_endpoint_edit, Toml_line_editor.refusal) result
(** runtime.toml text without [\[exec.ssh.endpoints.<endpoint_name>\]], when
    the registry declares that endpoint [private_home = true] under the only
    name for its account. [config] is the parse of the given text. Whether
    another Keeper's declaration names the endpoint is the caller's to know:
    the registry does not hold it. Pure. *)

val validated_lane_id : string -> (string, string) result
val validated_lane_candidates : string list -> (string list, string) result
val lane_is_declared : Runtime_schema.config -> string -> bool
val write_lane_candidates :
  content:string -> lane_id:string -> runtime_ids:string list ->
  (string, Toml_line_editor.refusal) result
val lane_references :
  Runtime_schema.config -> (string * Fusion_policy.seat_kind * string) list ->
  lane_id:string -> route_reference list
val fusion_seats : route_reference list -> string list
(** The Fusion seats among them, each as [<preset>.<seat>], e.g.
    [trio.judge]. *)
val lane_edit_toml : string -> (Otoml.t, string) result
val lane_fusion_seats :
  Otoml.t -> lane_id:string -> ((string * Fusion_policy.seat_kind * string) list, string) result
val rename_fusion_seats :
  string -> Otoml.t -> route_reference list -> lane_id:string -> new_lane_id:string ->
  (string, string) result
