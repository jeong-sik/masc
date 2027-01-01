(* Public github.com only. The configured repository and a positive integer
   are the entire input to the GET. In particular, never use a webhook URL,
   credentials from the machine or a URL returned by GitHub. *)
module Commit = Repo_manager_types.Commit_id

type repository = { slug : string; actions : string list }

let repository condition =
  let allowed = Lane_webhook_condition.allowed_strings condition in
  match allowed "/repository/full_name", allowed "/action" with
  | [slug], (_ :: _ as actions) ->
      Result.map (fun _ -> {slug; actions}) (Github_dotcom.repository slug)
  | _ -> Error "turn_context requires one /repository/full_name and declared /action values in deliver_when"

type state = Open | Closed
type pull = {
  repo_id : int;
  id : int;
  number : int;
  state : state;
  draft : bool;
  head : Commit.t;
}

(* Decode only the identifiers and state. An ambiguous field, even on the
   signed side, cannot select a pull or confer authority to read one. *)
let ( let* ) = Option.bind
let member = Json_util.assoc_member_opt

let number name obj =
  match member name obj with Some (`Int n) when n > 0 -> Some n | _ -> None

let public_repo repo json =
  match member "full_name" json, member "private" json with
  | Some (`String name), Some (`Bool false) when String.equal name repo.slug -> number "id" json
  | _ -> None

let pull repo json =
  let* base = member "base" json in
  let* base_repo = member "repo" base in
  let* repo_id = public_repo repo base_repo in
  let* head = member "head" json in
  let* head_repo = member "repo" head in
  let* head_id = public_repo repo head_repo in
  let* oid = Json_util.assoc_string_opt "sha" head in
  let* head = Commit.of_string oid in
  let* id = number "id" json in
  let* number = number "number" json in
  let* state = match member "state" json with
    | Some (`String "open") -> Some Open
    | Some (`String "closed") -> Some Closed
    | _ -> None in
  match member "draft" json with
  | Some (`Bool draft) when head_id = repo_id -> Some {repo_id; id; number; state; draft; head}
  | _ -> None

type request = { repo : repository; action : string; received : pull }

let request repo ~event ~payload =
  let* () = match event with
    | Some Lane_webhook_github_event.Pull_request -> Some ()
    | Some (Other _) | None -> None in
  let* repository = member "repository" payload in
  let* repo_id = public_repo repo repository in
  let* n = number "number" payload in
  let* pr = member "pull_request" payload in
  let* requested = pull repo pr in
  match member "action" payload with
  | Some (`String action)
    when List.exists (String.equal action) repo.actions
      && requested.number = n && requested.repo_id = repo_id ->
      Some {repo; action; received=requested}
  | _ -> None

let target request = request.repo.slug, request.received.number

type observation =
  | Read of { pull : pull; observed_at : float }
  | Unavailable
  | Invalid_response
  | Http_error of int
  | Rate_limited

let observation request ~observed_at = function
  | Github_http.Rate_limited -> Rate_limited
  | Unavailable -> Unavailable
  | Response response when response.status <> 200 -> Http_error response.status
  | Response response ->
    match Lane_webhook_http.parse_body response.body with
    | Error _ -> Invalid_response
    | Ok json ->
      match pull request.repo json with
      | Some pull -> Read {pull; observed_at}
      | None -> Invalid_response

let facts pr =
  [ "head", `String (pr.head :> string)
  ; "draft", `Bool pr.draft
  ; "state", `String (match pr.state with Open -> "open" | Closed -> "closed") ]

let status s fields = `Assoc (("status", `String s) :: fields)

let with_current { repo; action; received } current =
  `Assoc [ "repository", `String repo.slug; "repository_id", `Int received.repo_id
         ; "number", `Int received.number; "pull_request_id", `Int received.id
         ; "action", `String action; "received", `Assoc (facts received)
         ; "current", current ]

let receipt request = with_current request (status "not_requested" [])

let describe ({ received; _ } as request) observation =
  let current = match observation with
    | Read {pull = now; observed_at}
      when now.repo_id = received.repo_id && now.number = received.number && now.id = received.id ->
        status "observed"
          (("observed_at", `Float observed_at) ::
           ("same_head", `Bool (Commit.equal now.head received.head)) :: facts now)
    | Read _ -> status "identity_mismatch" []
    | Invalid_response -> status "invalid_response" []
    | Http_error code -> status "unavailable" ["http_status", `Int code]
    | Rate_limited -> status "rate_limited" []
    | Unavailable -> status "unavailable" [] in
  with_current request current
