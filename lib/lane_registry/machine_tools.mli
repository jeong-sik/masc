(** One set of tools for every shared machine.

    Each machine runs in its own worker, and a worker names its tools after
    itself ([masc_dos_press], [masc_msx_press]). A model is offered one
    [masc_machine_press] instead and names the machine in [machine]. Those
    worker tools stay what permissions, a Keeper's [addon:] allow and deny
    lists and the controller are about: a caller's tools are merged after
    they were narrowed for it, and a call goes to the worker tool it names
    (RFC one-set-of-tools-plays-every-machine). *)

type t =
  | Load
  | Eject
  | Screen
  | Press
  | Step
  | Save
  | Restore
  | Delete
  | Peek
  | Meta
  | Inventory
  | Click
  | Pass
  | Change_disk
  | Export_disk
  | Checkpoint_info
  | Ram_diff
  | Step_until_change
[@@deriving enumerate]

val name : t -> string
val of_name : string -> t option

val names : string list
(** Names no Add-on may export. *)

type worker =
  | Dos of Machine_controller_contract.dos_tool
  | Msx of Msx_tool.t

val worker_name : worker -> string

val workers : t -> Machine_lane.t -> worker list
(** The worker tools a call may reach on that machine: none when the machine
    has nothing of the kind. *)

val names_reaching : string list -> string list
(** The tools here that reach at least one of these worker tools. *)

type call = { worker : worker; arguments : Yojson.Safe.t }

val call : t -> Yojson.Safe.t -> (call, string) result
(** The worker's call that [arguments] ask for. An argument the named machine
    does not take is refused by its name, so nothing is silently left out. *)

(** A tool as one caller is offered it. *)
type served = private
  { tool : t
  ; definition : Mcp_protocol.Mcp_types.tool
      (** its [machine] lists only the machines this caller reaches *)
  ; exports : (worker * Lane_addon_tool_export.t) list
  }

val served_name : served -> string

val arguments_schema : served -> Yojson.Safe.t
(** What a call may say, with every machine in it. [definition] lists the ones
    this caller reaches; a call for another is left to {!route}, which knows
    why it does not get there. *)

val served_exports : served -> Lane_addon_tool_export.t list

val merges : Lane_addon_tool_export.t -> bool
(** Whether the export is one of a machine's, offered through a tool here. *)

val merge : Lane_addon_tool_export.t list -> served list
(** The tools the machines' exports among these make. The other exports, and
    the machines' own, stay with the caller ({!merges}). *)

val effect_kind : served -> Outside_text_laws.effect_kind
(** What a call does when its machine is not known: the exports' own kind when
    they agree, and otherwise that it may write anywhere. *)

type refusal =
  | Invalid of string
  | Not_served of { machine : Machine_lane.t; worker : string }

val route :
  served -> Yojson.Safe.t -> (Lane_addon_tool_export.t * Yojson.Safe.t, refusal) result

val not_serving :
  conflicts:Lane_addon_tool_export.conflict list -> unready:Lane_addon_unready.t list ->
  string -> string option
(** Why the worker tools behind a name cannot answer now. The name may be a
    tool's here or any Add-on's. *)

val refusal_message :
  conflicts:Lane_addon_tool_export.conflict list -> unready:Lane_addon_unready.t list ->
  served -> refusal -> string
