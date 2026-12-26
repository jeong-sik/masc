(** The registered repositories and their open pull requests. *)

val repository_pulls_typ :
  (Graphql_request_context.ctx, Repository_pulls.snapshot option) Gql_field_error.Schema.typ

type repository_row
(** One row of the repository store. A row that could not be read is one of
    status [ERROR]. *)

val repository_row_id : repository_row -> string

val read_repository_rows : base_path:string -> (repository_row list, string) result

val repository_typ :
  (Graphql_request_context.ctx, repository_row option) Gql_field_error.Schema.typ
