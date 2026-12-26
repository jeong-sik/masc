(** The Patchbay part of a package preview or an installation inspection. *)

type reference = {
  name : string;  (** Stored patch id, for opening that patch. *)
  detail : string;  (** Patch title, state and the links to this installation. *)
}

type t = {
  inputs : string list;
  outputs : string list;
  references : reference list;
  complete : bool;
}

val preview : Lane_addon_types.package -> string list * string list
(** Port names without an address. Webhook bindings belong to an installation. *)

val read :
  config:Workspace.config ->
  visible:Patchbay_offered_jacks.visible_declarations ->
  declaration:Lane_addon_config.declaration ->
  t
(** The full jack addresses the editor offers, including those of a disabled
    installation. A listed jack does not promise delivery. References include
    disabled patches and remain in the patch files if the installation leaves.
    Only the operator reads those links here. A restricted or incomplete read
    has [complete = false]. Reads files synchronously, offload on a server fiber. *)
