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

type get = Github_http.public_get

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

let signed repo event payload =
  let* event = event in
  let* repository = member "repository" payload in
  let* repo_id = public_repo repo repository in
  let* n = number "number" payload in
  let* pr = member "pull_request" payload in
  let* requested = pull repo pr in
  match member "action" payload with
  | Some (`String action)
    when String.equal (Lane_webhook_github_event.to_string event) "pull_request"
      && List.exists (String.equal action) repo.actions
      && requested.number = n && requested.repo_id = repo_id -> Some (action, requested)
  | _ -> None

type observation =
  | Read of { pull : pull; observed_at : float }
  | Unavailable
  | Invalid_response
  | Http_error of int
  | Rate_limited

type batch = {
  read : slug:string -> number:int -> Github_http.response option;
  observed : (string * int, observation) Hashtbl.t;
  mutable limited : bool;
}

let batch ?get () =
  {read = Github_http.public_pulls ?get (); observed = Hashtbl.create 1; limited = false}

let observe batch ~after_read repo number =
  let key = repo.slug, number in
  match Hashtbl.find_opt batch.observed key with
  | Some answer -> answer
  | None when batch.limited -> Rate_limited
  | None ->
      let response = batch.read ~slug:repo.slug ~number in
      after_read ();
      let answer = match response with
        | None -> Unavailable
        | Some response ->
            batch.limited <- Github_http.rate_limited response || response.rate_limit_remaining = Some 0;
            if response.status <> 200 then Http_error response.status else
            match Lane_webhook_http.parse_body response.body with
            | Error _ -> Invalid_response
            | Ok json ->
                match pull repo json with
                | Some pull -> Read {pull; observed_at = Time_compat.now ()}
                | None -> Invalid_response in
      Hashtbl.add batch.observed key answer;
      answer

let facts pr =
  [ "head", `String (pr.head :> string)
  ; "draft", `Bool pr.draft
  ; "state", `String (match pr.state with Open -> "open" | Closed -> "closed") ]

let describe batch repo ~after_read ~event ~payload =
  let status s fields = `Assoc (("status", `String s) :: fields) in
  match signed repo event payload with
  | None -> status "invalid_source" []
  | Some (action, request) ->
      let current = match observe batch ~after_read repo request.number with
        | Read {pull = now; observed_at} when now.repo_id = request.repo_id && now.number = request.number
                        && now.id = request.id ->
            status "observed"
              (("observed_at", `Float observed_at) ::
               ("same_head", `Bool (Commit.equal now.head request.head)) :: facts now)
        | Read _ -> status "identity_mismatch" []
        | Invalid_response -> status "invalid_response" []
        | Http_error code -> status "unavailable" ["http_status", `Int code]
        | Rate_limited -> status "rate_limited" []
        | Unavailable -> status "unavailable" [] in
      `Assoc [ "repository", `String repo.slug; "repository_id", `Int request.repo_id
             ; "number", `Int request.number; "pull_request_id", `Int request.id
             ; "action", `String action; "received", `Assoc (facts request)
             ; "current", current ]
