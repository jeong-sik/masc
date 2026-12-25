module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Open pull requests of the registered repositories                         *)
(* ------------------------------------------------------------------------- *)

let pull_check_state_name = function
  | Repository_pulls.Checks_passing -> "PASSING"
  | Repository_pulls.Checks_failing -> "FAILING"
  | Repository_pulls.Checks_running -> "RUNNING"
  | Repository_pulls.Checks_none -> "NONE"

let pull_check_state_typ =
  Schema.enum "PullCheckState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pull_check_state_name v) ~value:v)
         [ Repository_pulls.Checks_passing
         ; Repository_pulls.Checks_failing
         ; Repository_pulls.Checks_running
         ; Repository_pulls.Checks_none
         ])

let pull_review_state_name = function
  | Repository_pulls.Review_approved -> "APPROVED"
  | Repository_pulls.Review_changes_requested -> "CHANGES_REQUESTED"
  | Repository_pulls.Review_waiting -> "WAITING"
  | Repository_pulls.Review_none -> "NONE"

let pull_review_state_typ =
  Schema.enum "PullReviewState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pull_review_state_name v) ~value:v)
         [ Repository_pulls.Review_approved
         ; Repository_pulls.Review_changes_requested
         ; Repository_pulls.Review_waiting
         ; Repository_pulls.Review_none
         ])

let pull_mergeable_name = function
  | Repository_pulls.Mergeable -> "MERGEABLE"
  | Repository_pulls.Conflicting -> "CONFLICTING"
  | Repository_pulls.Mergeable_unknown -> "UNKNOWN"

let pull_mergeable_typ =
  Schema.enum "PullMergeable"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pull_mergeable_name v) ~value:v)
         [ Repository_pulls.Mergeable
         ; Repository_pulls.Conflicting
         ; Repository_pulls.Mergeable_unknown
         ])

let pull_head_review_name = function
  | Repository_pulls.Reviewed_on_head -> "REVIEWED_ON_HEAD"
  | Repository_pulls.Not_reviewed_on_head -> "NOT_REVIEWED_ON_HEAD"
  | Repository_pulls.Review_history_incomplete -> "REVIEW_HISTORY_INCOMPLETE"
  | Repository_pulls.Head_review_unknown -> "UNKNOWN"

let pull_head_review_typ =
  Schema.enum "PullHeadReview"
    ~doc:
      "Whether some account's last review sits on the pull request's head \
       commit. Who wrote the review and what it said do not count."
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pull_head_review_name v) ~value:v)
         [ Repository_pulls.Reviewed_on_head
         ; Repository_pulls.Not_reviewed_on_head
         ; Repository_pulls.Review_history_incomplete
         ; Repository_pulls.Head_review_unknown
         ])

let pulls_token_file_error_name = function
  | Runtime_api_key_file.Relative_path -> "RELATIVE_PATH"
  | Runtime_api_key_file.Not_an_owned_regular_file -> "NOT_AN_OWNED_REGULAR_FILE"
  | Runtime_api_key_file.Missing -> "MISSING"
  | Runtime_api_key_file.Not_private -> "NOT_PRIVATE"
  | Runtime_api_key_file.Empty -> "EMPTY"
  | Runtime_api_key_file.Control_character -> "CONTROL_CHARACTER"
  | Runtime_api_key_file.Json_document -> "JSON_DOCUMENT"

let pulls_token_file_error_typ =
  Schema.enum "PullsTokenFileError"
    ~doc:
      "The check that the declared GitHub token file failed. Neither the \
       path nor the content is carried."
    ~values:
      (List.map
         (fun v -> Schema.enum_value (pulls_token_file_error_name v) ~value:v)
         [ Runtime_api_key_file.Relative_path
         ; Runtime_api_key_file.Not_an_owned_regular_file
         ; Runtime_api_key_file.Missing
         ; Runtime_api_key_file.Not_private
         ; Runtime_api_key_file.Empty
         ; Runtime_api_key_file.Control_character
         ; Runtime_api_key_file.Json_document
         ])

(* A pull request with the Keeper whose name is the author of its newest
   single-parent commit. [None] for a pull request no Keeper authored and
   while the Keeper list is unread. *)
type pull_request_view = {
  prq_pull : Repository_pulls.pull_request;
  prq_keeper : string option;
}

let pull_request_typ =
  Schema.obj "PullRequest"
    ~fields:
      [ Schema.field "repoSlug"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.repo_slug)
      ; Schema.field "number"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.number)
      ; Schema.field "draft"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.draft)
      ; Schema.field "checks"
          ~typ:(Schema.non_null pull_check_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.checks)
      ; Schema.field "review"
          ~typ:(Schema.non_null pull_review_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.review)
      ; Schema.field "mergeable"
          ~typ:(Schema.non_null pull_mergeable_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.mergeable)
      ; Schema.field "author" ~typ:Schema.string
          ~args:Arg.[]
          ~doc:
            "The git author name of the newest single-parent commit of the \
             pull request. For display, not an identity."
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.author)
      ; Schema.field "keeper" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) -> v.prq_keeper)
      ; Schema.field "title" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.title)
      ; Schema.field "headOid" ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            v.prq_pull.Repository_pulls.head_oid)
      ; Schema.field "headReview"
          ~typ:(Schema.non_null pull_head_review_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : pull_request_view) ->
            Repository_pulls.head_review_of v.prq_pull)
      ]

(* Why GitHub gave no pull request list for a repository. *)
let pulls_failure_typ : (Graphql_request_context.ctx, [ `PullsFailure ]) Schema.abstract_typ =
  Schema.union "PullsFailure"

let pulls_failure_as_not_visible =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsRepositoryNotVisible"
       ~doc:
         "The reader's account cannot see the repository, or the remote no \
          longer exists."
       ~fields:
         [ Schema.field "notVisible"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_failure_as_token_rejected =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsTokenRejected"
       ~doc:"GitHub answered 401 for the token."
       ~fields:
         [ Schema.field "rejected"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_failure_as_rate_limited =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsRateLimited"
       ~fields:
         [ Schema.field "resetAt" ~typ:Schema.float
             ~args:Arg.[]
             ~doc:
               "The unix time GitHub said to wait until. Absent when GitHub \
                sent no reset header."
             ~resolve:(fun _ (reset_at : float option) -> reset_at)
         ])

let pulls_failure_as_forbidden =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsForbidden"
       ~doc:"403 with neither an exhausted rate limit nor retry-after."
       ~fields:
         [ Schema.field "status"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~resolve:(fun _ (status : int) -> status)
         ])

let pulls_failure_as_http_status =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsHttpStatus"
       ~fields:
         [ Schema.field "status"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~resolve:(fun _ (status : int) -> status)
         ])

let pulls_failure_as_graphql_errors =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsGraphqlErrors"
       ~fields:
         [ Schema.field "messages"
             ~typ:
               (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
             ~args:Arg.[]
             ~resolve:(fun _ (messages : string list) -> messages)
         ])

let pulls_failure_as_transport_failed =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsTransportFailed"
       ~fields:
         [ Schema.field "message"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (message : string) -> message)
         ])

let pulls_failure_as_response_unreadable =
  Schema.add_type pulls_failure_typ
    (Schema.obj "PullsResponseUnreadable"
       ~doc:"The body was not the GraphQL shape the reader asks for."
       ~fields:
         [ Schema.field "message"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (message : string) -> message)
         ])

let pulls_failure_value = function
  | Repository_pulls.Repository_not_visible -> pulls_failure_as_not_visible ()
  | Repository_pulls.Token_rejected -> pulls_failure_as_token_rejected ()
  | Repository_pulls.Rate_limited { reset_at } ->
      pulls_failure_as_rate_limited reset_at
  | Repository_pulls.Forbidden { status } -> pulls_failure_as_forbidden status
  | Repository_pulls.Http_status { status } ->
      pulls_failure_as_http_status status
  | Repository_pulls.Graphql_errors { messages } ->
      pulls_failure_as_graphql_errors messages
  | Repository_pulls.Transport_failed message ->
      pulls_failure_as_transport_failed message
  | Repository_pulls.Response_unreadable message ->
      pulls_failure_as_response_unreadable message

let pulls_failure_union_typ = Schema.non_null pulls_failure_typ

type pulls_read_view = {
  prd_observed_at : float;
  prd_pulls : pull_request_view list;
  prd_undecodable : int;
}

type pulls_failed_view = {
  pfd_observed_at : float;
  pfd_failure : Repository_pulls.failure;
}

(* What the reader last found for one repository. *)
let repository_pulls_state_typ :
    (Graphql_request_context.ctx, [ `RepositoryPullsState ]) Schema.abstract_typ =
  Schema.union "RepositoryPullsState"

let pulls_state_as_not_read =
  Schema.add_type repository_pulls_state_typ
    (Schema.obj "PullsNotRead"
       ~doc:"Not read since this server started."
       ~fields:
         [ Schema.field "notRead"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_state_as_not_github =
  Schema.add_type repository_pulls_state_typ
    (Schema.obj "PullsNotGithub"
       ~doc:"The remote is not on the configured GitHub host, so it is not read."
       ~fields:
         [ Schema.field "notGithub"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_state_as_read =
  Schema.add_type repository_pulls_state_typ
    (Schema.obj "PullsRead"
       ~fields:
         [ Schema.field "observedAt"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ (r : pulls_read_view) -> r.prd_observed_at)
         ; Schema.field "pulls"
             ~typ:
               (Schema.non_null
                  (Schema.list (Schema.non_null pull_request_typ)))
             ~args:Arg.[]
             ~resolve:(fun _ (r : pulls_read_view) -> r.prd_pulls)
         ; Schema.field "undecodable"
             ~typ:(Schema.non_null Schema.int)
             ~args:Arg.[]
             ~doc:
               "Pull request rows carrying a value this build does not know. \
                They are counted, never folded into a known state."
             ~resolve:(fun _ (r : pulls_read_view) -> r.prd_undecodable)
         ])

let pulls_state_as_failed =
  Schema.add_type repository_pulls_state_typ
    (Schema.obj "PullsFailed"
       ~fields:
         [ Schema.field "observedAt"
             ~typ:(Schema.non_null Schema.float)
             ~args:Arg.[]
             ~resolve:(fun _ (f : pulls_failed_view) -> f.pfd_observed_at)
         ; Schema.field "failure"
             ~typ:pulls_failure_union_typ
             ~args:Arg.[]
             ~resolve:(fun _ (f : pulls_failed_view) ->
               pulls_failure_value f.pfd_failure)
         ])

let pull_keeper (keepers : Repository_pulls.keeper_names)
    (pull : Repository_pulls.pull_request) : string option =
  match keepers with
  | Repository_pulls.Keepers_listed names ->
      Repository_pulls.keeper_of_author ~keepers:names pull
  | Repository_pulls.Keepers_not_listed
  | Repository_pulls.Keepers_list_failed _ ->
      None

let pulls_state_value (keepers : Repository_pulls.keeper_names) = function
  | Repository_pulls.Pulls_not_read -> pulls_state_as_not_read ()
  | Repository_pulls.Pulls_not_github -> pulls_state_as_not_github ()
  | Repository_pulls.Pulls_read { observed_at; pulls; undecodable } ->
      pulls_state_as_read
        {
          prd_observed_at = observed_at;
          prd_pulls =
            List.map
              (fun pull ->
                { prq_pull = pull; prq_keeper = pull_keeper keepers pull })
              pulls;
          prd_undecodable = undecodable;
        }
  | Repository_pulls.Pulls_failed { observed_at; failure } ->
      pulls_state_as_failed
        { pfd_observed_at = observed_at; pfd_failure = failure }

type repository_pulls_entry_view = {
  rpe_keepers : Repository_pulls.keeper_names;
  rpe_entry : Repository_pulls.repository_entry;
}

let repository_pulls_entry_typ =
  Schema.obj "RepositoryPullsEntry"
    ~fields:
      [ Schema.field "repositoryId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : repository_pulls_entry_view) ->
            e.rpe_entry.Repository_pulls.repository_id)
      ; Schema.field "url"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : repository_pulls_entry_view) ->
            e.rpe_entry.Repository_pulls.url)
      ; Schema.field "slug" ~typ:Schema.string
          ~args:Arg.[]
          ~doc:"owner/repo when the remote is on the configured host."
          ~resolve:(fun _ (e : repository_pulls_entry_view) ->
            e.rpe_entry.Repository_pulls.slug)
      ; Schema.field "pulls"
          ~typ:(Schema.non_null repository_pulls_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : repository_pulls_entry_view) ->
            pulls_state_value e.rpe_keepers e.rpe_entry.Repository_pulls.pulls)
      ]

(* Whether the server can read GitHub at all. *)
let pulls_reader_typ : (Graphql_request_context.ctx, [ `PullsReader ]) Schema.abstract_typ =
  Schema.union "PullsReader"

let pulls_reader_as_not_declared =
  Schema.add_type pulls_reader_typ
    (Schema.obj "PullsReaderNotDeclared"
       ~doc:"runtime.toml declares no github_token_file."
       ~fields:
         [ Schema.field "notDeclared"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_reader_as_declaration_invalid =
  Schema.add_type pulls_reader_typ
    (Schema.obj "PullsReaderDeclarationInvalid"
       ~fields:
         [ Schema.field "reason"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (reason : string) -> reason)
         ])

let pulls_reader_as_token_unreadable =
  Schema.add_type pulls_reader_typ
    (Schema.obj "PullsReaderTokenUnreadable"
       ~fields:
         [ Schema.field "error"
             ~typ:(Schema.non_null pulls_token_file_error_typ)
             ~args:Arg.[]
             ~resolve:(fun _ (error : Runtime_api_key_file.file_error) -> error)
         ])

let pulls_reader_as_ready =
  Schema.add_type pulls_reader_typ
    (Schema.obj "PullsReaderReady"
       ~fields:
         [ Schema.field "ready"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_reader_value = function
  | Repository_pulls.Reader_not_declared -> pulls_reader_as_not_declared ()
  | Repository_pulls.Reader_declaration_invalid reason ->
      pulls_reader_as_declaration_invalid reason
  | Repository_pulls.Reader_token_unreadable error ->
      pulls_reader_as_token_unreadable error
  | Repository_pulls.Reader_ready -> pulls_reader_as_ready ()

(* Whether the server could match pull request authors to Keepers.
   [Keepers_listed] carries no Keeper name list, so the names of unshared
   personal Keepers stay private. *)
let pulls_keepers_typ : (Graphql_request_context.ctx, [ `PullsKeepers ]) Schema.abstract_typ =
  Schema.union "PullsKeepers"

let pulls_keepers_as_not_listed =
  Schema.add_type pulls_keepers_typ
    (Schema.obj "PullsKeepersNotListed"
       ~fields:
         [ Schema.field "notListed"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_keepers_as_listed =
  Schema.add_type pulls_keepers_typ
    (Schema.obj "PullsKeepersListed"
       ~fields:
         [ Schema.field "listed"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ () -> true)
         ])

let pulls_keepers_as_list_failed =
  Schema.add_type pulls_keepers_typ
    (Schema.obj "PullsKeepersListFailed"
       ~fields:
         [ Schema.field "reason"
             ~typ:(Schema.non_null Schema.string)
             ~args:Arg.[]
             ~resolve:(fun _ (reason : string) -> reason)
         ])

let pulls_keepers_value = function
  | Repository_pulls.Keepers_not_listed -> pulls_keepers_as_not_listed ()
  | Repository_pulls.Keepers_listed _ -> pulls_keepers_as_listed ()
  | Repository_pulls.Keepers_list_failed reason ->
      pulls_keepers_as_list_failed reason

let repository_pulls_typ =
  Schema.obj "RepositoryPulls"
    ~doc:
      "The server's latest reading of the open pull requests of the \
       registered GitHub repositories. Nothing is persisted: a restart \
       starts unread and the next refresh replaces it."
    ~fields:
      [ Schema.field "reader"
          ~typ:(Schema.non_null pulls_reader_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Repository_pulls.snapshot) ->
            pulls_reader_value s.Repository_pulls.reader)
      ; Schema.field "repositoriesError" ~typ:Schema.string
          ~args:Arg.[]
          ~doc:
            "The rows are from an earlier refresh, and why: the registered \
             repository list could not be read, or the refresh raised."
          ~resolve:(fun _ (s : Repository_pulls.snapshot) ->
            s.Repository_pulls.repositories_error)
      ; Schema.field "repositories"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null repository_pulls_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Repository_pulls.snapshot) ->
            List.map
              (fun entry ->
                {
                  rpe_keepers = s.Repository_pulls.keepers;
                  rpe_entry = entry;
                })
              s.Repository_pulls.repositories)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null pulls_keepers_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Repository_pulls.snapshot) ->
            pulls_keepers_value s.Repository_pulls.keepers)
      ]

(* The repositories the workspace manages. [Repo_manager_types.Error] carries
   its reason, and [Schema.enum] takes only constructors without an argument, so
   the status is the word here and the reason is [errorMessage]. *)
type repository_status_word =
  | Repository_active
  | Repository_paused
  | Repository_cloning
  | Repository_error

let repository_status_word = function
  | Repo_manager_types.Active -> Repository_active
  | Repo_manager_types.Paused -> Repository_paused
  | Repo_manager_types.Cloning -> Repository_cloning
  | Repo_manager_types.Error _ -> Repository_error

let repository_status_word_name = function
  | Repository_active -> "ACTIVE"
  | Repository_paused -> "PAUSED"
  | Repository_cloning -> "CLONING"
  | Repository_error -> "ERROR"

let repository_status_typ =
  Schema.enum "RepositoryStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (repository_status_word_name v) ~value:v)
         [ Repository_active; Repository_paused; Repository_cloning;
           Repository_error ])

type repository_row = {
  repository_id : string;
  repository_name : string;
  repository_url : string;
  repository_resolved_local_path : string;
  repository_default_branch : string;
  repository_status : Repo_manager_types.repository_status;
  repository_keepers : string list;
  repository_auto_sync : bool;
  repository_sync_interval : int;
  repository_updated_at : float;
  repository_aliases : string list;
}

(* [local_path] is the persisted declaration and may be relative. Only the
   server knows the base path that resolves it, so the resolved path is read
   once with the row and clients do not repeat the resolution. *)
let row_of_repository ~base_path (r : Repo_manager_types.repository) =
  { repository_id = r.id
  ; repository_name = r.name
  ; repository_url = (r.url :> string)
  ; repository_resolved_local_path = Repo_store.local_path ~base_path r
  ; repository_default_branch = (r.default_branch :> string)
  ; repository_status = r.status
  ; repository_keepers = r.keepers
  ; repository_auto_sync = r.auto_sync
  ; repository_sync_interval = (r.sync_interval :> int)
  ; repository_updated_at = Int64.to_float r.updated_at
  ; repository_aliases = r.aliases
  }

(* A row of the store file that could not be read. Its id is known and nothing
   uses the rest of it, so the rest is blank here and the reason stands where
   the one of a failed sync does. *)
let row_of_unreadable (row : Repo_store.unreadable_row) =
  { repository_id = row.row_id
  ; repository_name = row.row_id
  ; repository_url = ""
  ; repository_resolved_local_path = ""
  ; repository_default_branch = ""
  ; repository_status = Repo_manager_types.Error row.reason
  ; repository_keepers = []
  ; repository_auto_sync = false
  ; repository_sync_interval = 0
  ; repository_updated_at = 0.
  ; repository_aliases = []
  }

let repository_row_id row = row.repository_id

(* Every registered repository. Reads the repository store file. *)
let read_repository_rows ~base_path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Repo_store.load_all ~base_path
      |> Result.map (fun (catalog : Repo_store.catalog) ->
             List.map (row_of_repository ~base_path) catalog.repositories
             @ List.map row_of_unreadable catalog.unreadable))

let repository_typ =
  Schema.obj "Repository"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            Graphql_node_ref.encode (Graphql_node_ref.Repository r.repository_id))
      (* The key of the [repositories.toml] entry. The routes and the
         repository tools take this one. *)
      ; Schema.field "repositoryId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_id)
      ; Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_name)
      ; Schema.field "url"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_url)
      ; Schema.field "codebase"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            Agent_observation.canonical_url_of_remote r.repository_url)
      ; Schema.field "resolvedLocalPath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            r.repository_resolved_local_path)
      ; Schema.field "defaultBranch"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_default_branch)
      ; Schema.field "status"
          ~typ:(Schema.non_null repository_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            repository_status_word r.repository_status)
      ; Schema.field "errorMessage"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) ->
            Repo_manager_types.status_error_message r.repository_status)
      ; Schema.field "keepers"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_keepers)
      ; Schema.field "autoSync"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_auto_sync)
      ; Schema.field "syncInterval"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_sync_interval)
      ; Schema.field "updatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_updated_at)
      ; Schema.field "aliases"
          ~typ:
            (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : repository_row) -> r.repository_aliases)
      ]
