(** Workspace-scoped authorization for a local Music Studio handoff. *)
type capabilities = {
  revision : string option;
  base_path : string;
  masc_root : string;
  lanes : (string * string) list;  (** (instance id, incarnation) *)
}

val capabilities_path : string
val decode_capabilities : Yojson.Safe.t -> (capabilities, string) result

val studio_instance : Wire_lane_addons.addon_instance -> string option
(** The selected live Music Studio declaration and package. Fresh capabilities
    must still admit this exact incarnation before entering the editor. *)
