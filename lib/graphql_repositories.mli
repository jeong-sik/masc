(** The registered repositories and their open pull requests. *)

val repository_pulls_typ :
  (Graphql_request_context.ctx, Repository_pulls.snapshot option) Gql_field_error.Schema.typ

type repository_row = {
  repository : Repo_manager_types.repository;
  repository_resolved_local_path : string;
}

val read_repository_rows : base_path:string -> (repository_row list, string) result

val repository_typ :
  (Graphql_request_context.ctx, repository_row option) Gql_field_error.Schema.typ
