(** A station is planned by the exact Patchbay companion that will ship
    in the package. Its command, bindings and report are checked before
    any caller can enter the publication transaction. *)

type previous = {
  commit : string;
  declaration : string;
  command : string list;
  inputs : (string * Yojson.Safe.t) list;
}

type t = {
  manifest : string;
  webhooks : string;
  patch : string option;
  ports : string;
  channels : string list;
  bindings : string list;
  added_cables : Yojson.Safe.t;
  removed_cables : Yojson.Safe.t;
  webhook_changes : string;
}

val previous :
  declaration:string -> installed:string -> releases:string ->
  (previous, string) result
(** Recover a verified package's previous inputs from its manifest and
    source record. Each staged checkout must include [commit]. *)

val make :
  options:Radio_install_options.t -> staging:string -> source:string ->
  previous:previous option -> declaration:string option -> patch:string option ->
  replacing:bool -> (t * (string * string) option, string) result
(** The checked MASC plan and, for a separate clock, its service document. *)

val review_routes :
  options:Radio_install_options.t -> package:string -> replacing:bool ->
  (Yojson.Safe.t, string) result
(** An opt-in patch review requires an enabled path to a walk. Reporting
    its destinations does not invoke a Keeper or send a signal. *)

val read : string -> (string, string) result
(** Require a bounded, owned configuration file. *)
