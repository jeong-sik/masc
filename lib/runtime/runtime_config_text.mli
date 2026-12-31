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

type workspace_pool =
  | No_pool
  | Managed_pool of { port : int; selected : bool; internet : bool }
  | Operator_pool of string

val workspace_pool_name : string
val workspace_pool_and_endpoints :
  string -> (workspace_pool * Exec_ssh_endpoint.t list, string) result
(** Pool preference and the SSH catalog from the same configuration read. *)

val workspace_pool : string -> (workspace_pool, string) result
(** Read the installed pool or the operator's preferred pool. A collision
    with an unrelated endpoint or key refuses automatic installation. *)

val managed_workspace_pool_port : string -> (int option, string) result
(** The installed worker still serves its Keepers when another pool is the default. *)

val set_workspace_pool :
  string -> expected:workspace_pool -> port:int -> selected:bool -> (string, string) result
(** Recheck ownership at commit. Disabling a pool retains the endpoint for
    existing declarations. Enabling requires a port proved by the installer. *)

val set_workspace_internet :
  string -> expected:workspace_pool -> internet:bool -> (string, string) result
(** Turn the internet of the managed pool's guests on or off. Refuses a file
    whose managed pool is no longer [expected]. *)

(** A place in runtime.toml that names an order. *)
type route_reference =
  | Decision_order of Runtime_schema.system_one_job option
  | Keeper_assignment of string  (** [\[runtime.assignments\].<keeper>] *)
  | Default_runtime  (** [\[runtime\].default] *)
  | Spare_lane  (** [\[runtime\].spare] *)

val route_reference_to_string : route_reference -> string
(** The operator's name for the place. *)

val contains_newline : string -> bool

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

val order_references : Runtime_schema.config -> order:string -> route_reference list
(** The assignments, default, spare and System One routes that name this order. *)
