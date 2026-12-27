(** Where one Execute call runs. *)

type t =
  { target : Masc_exec.Sandbox_target.t
  ; endpoint : Exec_ssh_endpoint.t option
      (** The declaration an SSH target was built from; [None] in a guest. *)
  ; profile : Keeper_types_profile_sandbox.sandbox_profile
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; conditions : (string * Yojson.Safe.t) list
      (** What the call runs under. The model reads them in the result of a
          command that ran, beside its exit, as it does in a failure carrying
          the typed context: [gh] without a network calls a good token invalid,
          and only the network mode says why (#32799). *)
  ; labels : (string * Yojson.Safe.t) list
      (** Which route ran the call. A failure carrying the typed context shows
          them to the model; a command that ran records them only as ledger
          evidence, because they are the same on every call (#39035). *)
  ; prepare_secret_files :
      unit ->
      (string list, Keeper_turn_sandbox_runtime.github_identity_preparation_error) result
  ; bound_secret_files : unit -> string list
  ; observe_route : unit -> Keeper_sandbox_shell_ir_target.observe_route
      (** Where this call can run boxed before the judge is asked. Lazy:
          resolving it may acquire the guest. *)
  }

val resolve :
  factory:Keeper_sandbox_factory.t option ->
  base_path:string ->
  meta:Keeper_meta_contract.keeper_meta ->
  endpoint:Exec_ssh_endpoint.t option ->
  cwd:string ->
  intent:Keeper_tool_execute_typed_input.intent ->
  timeout_sec:float ->
  on_receipt:(Keeper_sandbox_remote.execution_observation -> unit) ->
  (t, Keeper_sandbox_shell_ir_target.target_error) result
(** The factory's answer is the sole route authority. Its frozen guest profile
    selects both the concrete target and the labels, so a later meta snapshot
    cannot split execution from observability. *)

val declared_conditions :
  Keeper_meta_contract.keeper_meta -> (string * Yojson.Safe.t) list
(** {!field-conditions} by the Keeper's declaration, for a call no route was
    resolved for. *)

val location_fields :
  remote_workspace_root:string option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  cwd:string ->
  (string * Yojson.Safe.t) list
(** Where the model is told the call ran, as [execution_location]. *)

val remote_workspace_root : t -> string option
(** The Keeper's root on the machine that runs the call, when that is not this
    host's own tree. *)

val target_label : t -> string
(** The target as the Gate input names it. *)

val secret_files_for_source :
  source:Keeper_gate.authorization_source ->
  observed:(unit -> string list) ->
  prepare:(unit -> (string list, 'error) result) ->
  (string list, 'error) result
(** A boxed call already acquired a running guest and its identity. Preparing
    again can fail a token refresh or replace that guest after a partial write,
    discarding the real result as pre-effect. So its files are the bound ones,
    [observed], and only a call that still needs dispatch is prepared. *)
