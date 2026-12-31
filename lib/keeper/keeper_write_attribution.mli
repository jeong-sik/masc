(** Measured write attribution: catalog URLs own codebase identity; Git owns
    the checkout root and origin. No directory name carries repository identity. *)

val resolve :
  base_dir:string -> file_path:string -> Agent_observation.file_attribution
(** Inspect the actual checkout afresh using one shared Git inspection budget.
    A remote origin must match a registered canonical URL. A local origin is
    resolved from the measured checkout root and must share Git identity with
    a registered local checkout, including its linked worktrees. Conflicting
    catalog identities and unavailable observations remain typed [Unaddressed]
    facts. The path is
    relative to the actual checkout; every measured checkout carries its root
    as projection metadata. Eio cancellation propagates. *)

val resolve_for_keeper :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  base_dir:string ->
  file_path:string ->
  Agent_observation.file_attribution
(** Where a Keeper's file belongs, asked where the Keeper's tree is. A Docker
    Keeper's tree is a host directory: {!resolve}. A microVM or remote_ssh
    Keeper's tree is on its endpoint, and [file_path] is the host path its
    playground would give the file: the endpoint's Git, through the sandbox
    read lane, finds the checkout owning the file's directory and prints
    its origin, which must match a registered canonical URL. A local origin
    on the endpoint is [Unregistered_origin]. A lane that cannot answer is
    [Checkout_unavailable], and so is one that has just failed to deliver the
    Keeper's request, which is not asked. A Git that ran and failed is
    [Origin_lookup_failed]. Nothing starts a stopped sandbox. Eio
    cancellation propagates. *)

val endpoint_origin_args : string list
(** The Git arguments that print the address of a checkout's origin on the
    endpoint, and nothing where it has none. *)

module For_testing : sig
  val resolve_on_endpoint_with :
    ask:
      (host_dir:string ->
       ( Keeper_sandbox_tree_search.git_answer,
         Keeper_sandbox_tree_search.refusal Keeper_sandbox_tree_read.error )
       result) ->
    catalog:Repo_store.catalog ->
    host_root:string ->
    file_path:string ->
    (Agent_observation.addressed, Agent_observation.Unattributed.reason) result
  (** The endpoint resolution with [ask] in place of the lane: [ask] answers
      for the directory of [file_path], whose checkout lies under
      [host_root]. *)
end
