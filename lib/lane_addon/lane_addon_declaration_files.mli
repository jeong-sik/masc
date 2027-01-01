(** Reads, saves and removes the declaration files of a workspace. *)

val configuration_directory : Workspace.config -> string

val read_declaration :
  ?access:Lane_addon_sources.access -> config:Workspace.config -> Yojson.Safe.t ->
  (Yojson.Safe.t, Lane_addon_declaration.error) result

val save_declaration :
  ?access:Lane_addon_sources.access -> config:Workspace.config -> Yojson.Safe.t ->
  (Yojson.Safe.t, Lane_addon_declaration.error) result
(** Carries out one request: create, save or remove a file. *)

type publication =
  | Verified of Lane_addon_declaration.receipt
  | Owner_unconfirmed of Lane_addon_declaration.receipt

val save_declaration_receipt :
  ?access:Lane_addon_sources.access -> config:Workspace.config -> Yojson.Safe.t ->
  (publication, Lane_addon_declaration.error) result
(** A failure after publication preserves the write receipt. [Owner_unconfirmed]
    cannot be shown with document text to a non-operator. *)

val declaration_writer_key :
  (packages:string -> workspace:string -> directory:string -> Lane_addon_declaration.write_request -> (Lane_addon_declaration.receipt, Lane_addon_declaration.error) result) Eio.Fiber.key

type removal
(** Bound to the one file checked before stopping, including its exact text.
    An absent declaration grants no later deletion. *)

val check_configuration_removable :
  packages:string -> access:Lane_addon_sources.access -> workspace:string ->
  directory:string -> observed:Agent_core_sha256.t option ->
  Lane_addon_retained_binding.configuration_owner -> (removal, string) result

type declaration_kept = Instance_already_detached | Applied_by_another_instance
  | Changed_during_cleanup | Recheck_failed

type declaration_outcome =
  | Not_declared  (* attached by request; no declaration wanted it *)
  | Declaration_removed of string  (* this Detach deleted the file at this path *)
  | Declaration_absent  (* declared, but no file declares it any more *)
  | Declaration_kept of declaration_kept

type declaration_plan = Remove_declaration of Lane_addon_retained_binding.configuration_owner | Leave_declaration of declaration_outcome

val declaration_outcome_json : declaration_outcome -> Yojson.Safe.t
(** A kept declaration includes the reason and a next action. An enabled
    installation may start again even though this instance has ended. *)

val remove_configuration_file :
  packages:string -> access:Lane_addon_sources.access -> workspace:string ->
  directory:string -> removal ->
  (declaration_outcome, string) result
