module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)

(* ------------------------------------------------------------------------- *)
(* Node loads (RFC every-entity-is-a-node §3.1 point 2)                      *)
(*                                                                           *)
(* Each Node type answers in two steps: its [authorize] makes the check its  *)
(* root field makes and gives the read context, then its [load] reads one    *)
(* domain id with that context. The type check comes first, so a refused     *)
(* caller gets the same answer whether or not the object exists.             *)
(* [node(id:)] and every edge that points at the type call the same load.    *)
(* ------------------------------------------------------------------------- *)

let loaded_of_option = function
  | Some value -> Graphql_node_ref.Found value
  | None -> Graphql_node_ref.Hidden

let load_goal_node live goal_id =
  match Graphql_request_context.load_goals_memoized live with
  | Ok mg -> loaded_of_option (StringMap.find_opt goal_id mg.Graphql_request_context.mg_by_id)
  | Error unavailable ->
      Graphql_node_ref.Failed
        (Gql_field_error.Failed (Goal_store.unavailable_to_string unavailable))

(* [node(id:)] and every edge of the request share one reader, so the roster's
   names are listed once. The response cache never holds a Keeper: the fields
   it admits ([prepare_operation]) reach none. *)
let load_keeper_node (live : Graphql_request_context.live_ctx) keeper_name =
  (Graphql_request_context.memoize "keeper_reader" live.Graphql_request_context.keeper_reader_cache (fun () ->
       Graphql_keepers.keeper_reader ~auth:(Graphql_request_context.keepers_reader live)))
    keeper_name

let load_mcp_client_node (live : Graphql_request_context.live_ctx) name =
  let rows, read_failures =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Workspace.get_active_agent_sources_observed live.Graphql_request_context.workspace_config)
  in
  match
    List.find_opt
      (fun ((a : Masc_domain.agent), _) -> String.equal a.name name)
      rows
  with
  | Some row -> Graphql_node_ref.Found row
  | None ->
      (match read_failures with
       | [] -> Graphql_node_ref.Hidden
       | failures ->
           Graphql_node_ref.Failed (Gql_field_error.Failed (String.concat "; " failures)))

let load_task_node (live : Graphql_request_context.live_ctx) task_id =
  match Graphql_request_context.load_tasks_memoized live with
  | Error detail -> Graphql_node_ref.Failed (Gql_field_error.Failed detail)
  | Ok mt ->
      (match StringMap.find_opt task_id mt.Graphql_goal_ledgers.mt_by_id with
       | Some task -> Graphql_node_ref.Found task
       | None ->
           (* A finished Task moves from the backlog to the archive and keeps
              its id. The lookup taskInspection uses reads the backlog again
              after the archive misses: a Task restored from the archive is
              written to the backlog before its archive copy is dropped. *)
           (match
              Domain_pool_ref.submit_io_or_inline
                ~name:"Graphql_api.node.task_lookup" (fun () ->
                  Workspace_query.read_task_inspection_r live.Graphql_request_context.workspace_config
                    ~task_id)
            with
            | Ok (Workspace_query.Inspected_task { task; _ }) ->
                Graphql_node_ref.Found task
            | Ok
                ( Workspace_query.Task_unobserved
                | Workspace_query.Task_deletion_recorded _ ) ->
                Graphql_node_ref.Hidden
            | Error detail -> Graphql_node_ref.Failed (Gql_field_error.Failed detail)))

(* What these two readers catch is [Failed] for [node(id:)] and an error of
   [Task.verificationRuns], and [Unavailable] for [keeperGroups]. A field and
   [node(id:)] call the same reader, so they catch the same exceptions.
   Cancellation is not a store failure: it goes on to the fiber that was
   cancelled. *)
let read_verification_runs live =
  try Ok (Graphql_request_context.load_verification_runs_memoized live) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)

let read_keeper_groups live =
  try Ok (Graphql_request_context.load_keeper_groups_memoized live) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)

let load_verification_run_node live verification_id =
  match read_verification_runs live with
  | Error detail -> Graphql_node_ref.Failed (Gql_field_error.Failed detail)
  | Ok mvr -> loaded_of_option (StringMap.find_opt verification_id mvr.Graphql_request_context.mvr_by_id)

let load_keeper_group_node live group =
  match read_keeper_groups live with
  | Error detail -> Graphql_node_ref.Failed (Gql_field_error.Failed detail)
  | Ok kg ->
      loaded_of_option
        (match group with
         | Graphql_node_ref.Keeper_group_ref.Named name ->
             StringMap.find_opt name kg.Graphql_request_context.mkg_named
         | Graphql_node_ref.Keeper_group_ref.Ungrouped -> kg.Graphql_request_context.mkg_ungrouped)

let load_goal_verification_review_run_node live run_id =
  loaded_of_option (Graphql_request_context.retained_review_run live ~run_id)

(* ------------------------------------------------------------------------- *)
(* GraphQL schema types. Every add_type registration runs once: at top       *)
(* level, or inside the entity graph's [Schema.fix] closure, which runs once.*)
(* ------------------------------------------------------------------------- *)

let node_typ : (Graphql_request_context.ctx, [ `Node ]) Schema.abstract_typ =
  Schema.interface "Node" ~fields:(fun _ ->
      [ Schema.abstract_field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
      ])

(* One Node type (RFC every-entity-is-a-node §3.1 point 3). [node(id:)] and
   every edge that points at the type read this record. [authorize] makes the
   check of the type's root field and gives the read context ['reader];
   [load] reads one domain id ['id] with it; [as_node] puts a loaded value in
   the Node interface. *)
type ('reader, 'id, 'value) node_entry = {
  typ : (Graphql_request_context.ctx, 'value option) Schema.typ;
  as_node : 'value -> (Graphql_request_context.ctx, [ `Node ]) Schema.abstract_value;
  authorize : Graphql_request_context.ctx -> ('reader, Gql_field_error.t) result;
  load : 'reader -> 'id -> 'value Graphql_node_ref.loaded;
}

(* The record of a Node type whose read context is the request. [as_node] is
   made here, once per type: [Schema.add_type] appends the type to the
   interface's members each time it is called. *)
let make_node_entry node_type ~load typ =
  {
    typ;
    as_node = Schema.add_type node_typ typ;
    authorize = (fun ctx -> Graphql_field_permissions.authorize_node_type ctx node_type);
    load;
  }
