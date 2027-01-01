type 'a context = 'a Tool_operator.context

val operator_dir : Workspace.config -> string
val pending_confirms_path : Workspace.config -> string
val trace_id : string -> string
val normalized_actor : context_actor:string -> string option -> string

type pending_confirm = Workspace_hooks.operator_pending_confirm_request = {
  confirm_token : string;
  trace_id : string;
  actor : string;
  actor_source : Workspace_hooks.operator_actor_source;
  action_type : string;
  target_type : string;
  target_id : string option;
  payload : Yojson.Safe.t;
  delegated_tool : string;
  created_at : string;
  expires_at : string option;
}

type pending_confirm_scope = {
  actor_filter : string option;
  all_entries : pending_confirm list;
  visible_entries : pending_confirm list;
  hidden_entries : pending_confirm list;
}

exception Store_error of string

type available_action = {
  action_type : string;
  tool_name : string;
  target_type : string;
  description : string;
  confirm_required : bool;
}

type target =
  { target_type : Operator_action_constants.target_type
  ; target_id : string option
  }

val register_target_gate :
  (Workspace.config -> target -> (unit, string) result) -> unit

val install_change_observer : (base_path:string -> unit) -> unit
(** Install a short, non-yielding callback for an attempted pending-confirm
    publication. Calls made through the store lock notify after releasing it;
    rejected validation and reads without expiry cleanup do not notify. *)
val replace_change_observer_if_current :
  current:(base_path:string -> unit) -> replacement:(base_path:string -> unit) -> bool
(** Restore a switch-owned observer only if it has not been replaced. *)

val pending_confirm_to_yojson : pending_confirm -> Yojson.Safe.t
val pending_confirm_of_yojson : Yojson.Safe.t -> (pending_confirm, string) result
val raw_pending_confirms_result : Workspace.config -> (pending_confirm list, string) result
val raw_pending_confirms : Workspace.config -> pending_confirm list
val write_pending_confirms :
  Workspace.config -> pending_confirm list -> (unit, string) result
(** Like all pending changes, a filesystem publication requires an Eio
    fiber to carry the lease until commit. Refusal to take the lease does
    not notify the observer. *)
val pending_confirm_expired : pending_confirm -> bool
val read_pending_confirms_result :
  Workspace.config -> (pending_confirm list, string) result
val read_pending_confirms : Workspace.config -> pending_confirm list
val upsert_pending_confirm :
  Workspace.config -> pending_confirm -> (unit, string) result
val consume_pending_confirm : Workspace.config -> pending_confirm -> (unit, string) result
(** Remove the exact live entry that was reviewed. A competing decision, a
    changed entry or expiration prevents execution. *)
val remove_pending_confirm : Workspace.config -> string -> (unit, string) result
val remove_pending_confirms_by_target :
  Workspace.config -> target_type:string -> target_id:string option -> (int, string) result
val remove_pending_confirms_by_typed_target :
  Workspace.config -> target -> (int, string) result
val pending_confirm_scope_of_entries : ?actor:string -> pending_confirm list -> pending_confirm_scope
val pending_confirm_scope :
  ?actor:string -> caller:Keeper_access.caller -> Workspace.config -> pending_confirm_scope
(** The staged actions that [caller] sees
    ({!Server_keeper_waiting_inventory.confirm_shown_to}). The entries and every
    count speak of those alone, and [actor] parts them into visible and hidden.
    Without {!Keeper_access.holds_admin} there are none and the store is not
    read.
    @raise Store_error when the store does not read. *)

val delegated_tool_name : Operator_action_catalog.t -> string
(** The tool name an action is recorded under: what a pending confirm stores
    as [delegated_tool] and what a result reports as [tool_name]. It is a
    label, not always a tool that is dispatched. *)

val available_actions : available_action list
(** One row per catalog action, in catalog order. *)

val available_actions_json : Yojson.Safe.t
val pending_confirm_summary_json_of_scope : pending_confirm_scope -> Yojson.Safe.t

val operator_dirname : string
(** The directory {!operator_dir} names below [<base>/.masc]. *)
