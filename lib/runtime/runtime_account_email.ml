type t = Runtime_account_email_text.t

let of_string = Runtime_account_email_text.of_string

let to_string = Runtime_account_email_text.to_string

type missing =
  | Source_unavailable
  | Source_unrecognized
  | Not_reported
  | Invalid_email
  | Environment_credential
[@@deriving enumerate]

let missing_to_string = function
  | Source_unavailable -> "the client's login file could not be read"
  | Source_unrecognized -> "the client's login file has an unrecognized shape"
  | Not_reported -> "the client's login file names no account email"
  | Invalid_email -> "the client's reported account email is not displayable text"
  | Environment_credential ->
    "the client runs on a credential from its environment, not on its login file's account"

let missing_to_wire = function
  | Source_unavailable -> "source_unavailable"
  | Source_unrecognized -> "source_unrecognized"
  | Not_reported -> "not_reported"
  | Invalid_email -> "invalid_email"
  | Environment_credential -> "environment_credential"

open Result.Syntax

let parse bytes =
  try Ok (Yojson.Safe.from_string bytes) with Yojson.Json_error _ -> Error Source_unrecognized

(* [null] and an absent key both mean the client did not report the value. *)
let member name = function
  | `Assoc fields ->
    (match List.filter (fun (key, _) -> String.equal key name) fields with
     | [] | [ (_, `Null) ] -> Ok None
     | [ (_, value) ] -> Ok (Some value)
     | _ :: _ :: _ -> Error Source_unrecognized)
  | _ -> Error Source_unrecognized

let rec at path json =
  match path with
  | [] -> Ok (Some json)
  | name :: rest ->
    let* child = member name json in
    (match child with
     | None -> Ok None
     | Some child -> at rest child)

let email_at path json =
  let* value = at path json in
  match value with
  | None -> Error Not_reported
  | Some (`String text) ->
    (match of_string text with
     | Some email -> Ok email
     | None -> Error Invalid_email)
  | Some _ -> Error Source_unrecognized

(* Only the claims segment is decoded, to read a display value. This is not
   ID-token verification and grants nothing. *)
let id_token_claims = function
  | `String token ->
    (match String.split_on_char '.' token with
     | [ header; payload; signature ] when header <> "" && signature <> "" ->
       (match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet payload with
        | Ok claims -> parse claims
        | Error _ -> Error Source_unrecognized)
     | _ -> Error Source_unrecognized)
  | _ -> Error Source_unrecognized

let email_in_id_token path json =
  let* token = at path json in
  match token with
  | None -> Error Not_reported
  | Some token ->
    let* claims = id_token_claims token in
    email_at [ "email" ] claims

(* A plan label is the client's own word for the account's plan (for example
   Codex [promax] or Claude [claude_max]), shown as reported. It is display
   text only, so it passes the same displayable-text check as an email. *)
let plan_at paths json =
  List.filter_map (fun path ->
    match at path json with
    | Ok (Some (`String text)) -> Option.map to_string (of_string text)
    | Ok (None | Some _) | Error _ -> None) paths

type login =
  | Codex_login of
      { workspace : string
      ; user : string
      }
  | Claude_login of
      { organization : string
      ; person : string
      }
  | Google_login of string

let same_login left right =
  match left, right with
  | Codex_login left, Codex_login right ->
    String.equal left.workspace right.workspace && String.equal left.user right.user
  | Claude_login left, Claude_login right ->
    String.equal left.organization right.organization && String.equal left.person right.person
  | Google_login left, Google_login right -> String.equal left right
  | (Codex_login _ | Claude_login _ | Google_login _), _ -> false

type account = { email : t; plan : string list; login : login option }

(* Both ids or nothing: one of them alone is shared by logins with limits of
   their own, as two people of one workspace have. *)
let ids_at first second json ~login =
  let id path =
    match at path json with
    | Ok (Some (`String id)) when String.trim id <> "" -> Some id
    | Ok (None | Some _) | Error _ -> None
  in
  match id first, id second with
  | Some first, Some second -> Some (login first second)
  | Some _, None | None, (Some _ | None) -> None

let codex_claim key = [ "https://api.openai.com/auth"; key ]
let codex_plan_paths = [ codex_claim "chatgpt_plan_type" ]

let claude_plan_paths =
  List.map (fun key -> [ "oauthAccount"; key ])
    [ "organizationType"; "organizationRateLimitTier"; "userRateLimitTier" ]

let codex_account bytes =
  let* json = parse bytes in
  let* token = at [ "tokens"; "id_token" ] json in
  match token with
  | None -> Error Not_reported
  | Some token ->
    let* claims = id_token_claims token in
    let* email = email_at [ "email" ] claims in
    Ok
      { email
      ; plan = plan_at codex_plan_paths claims
      ; login =
          ids_at
            (codex_claim "chatgpt_account_id")
            (codex_claim "chatgpt_user_id")
            claims
            ~login:(fun workspace user -> Codex_login { workspace; user })
      }

let claude_account bytes =
  let* json = parse bytes in
  let* email = email_at [ "oauthAccount"; "emailAddress" ] json in
  Ok
    { email
    ; plan = plan_at claude_plan_paths json
    ; login =
        ids_at
          [ "oauthAccount"; "organizationUuid" ]
          [ "oauthAccount"; "accountUuid" ]
          json
          ~login:(fun organization person -> Claude_login { organization; person })
    }

let of_codex_auth bytes =
  let* json = parse bytes in
  email_in_id_token [ "tokens"; "id_token" ] json

let of_claude_account bytes =
  let* json = parse bytes in
  email_at [ "oauthAccount"; "emailAddress" ] json

(* The reader that names the account generation reads the email too, so the
   email shown and the account selected come from one parse. *)
let of_google_oauth bytes =
  let module Login = Runtime_antigravity_oauth_credential in
  match Login.account_email bytes with
  | Ok email -> Ok email
  | Error (Login.No_account_key | Login.Invalid_id_token Login.No_email_claim) ->
    Error Not_reported
  | Error (Login.Not_email_text _) -> Error Invalid_email
  | Error
      ( Login.Not_json_object | Login.Repeated_account_key | Login.Both_account_keys
      | Login.Unreadable_email _
      | Login.Invalid_id_token
          ( Login.Not_a_jwt | Login.Claims_not_base64url | Login.Claims_not_json_object
          | Login.Issuer_not_google ) ) ->
    Error Source_unrecognized

type login_file_stamp =
  { lfs_dev : int
  ; lfs_ino : int
  ; lfs_size : int
  ; lfs_mtime : float
  ; lfs_ctime : float
  ; lfs_perm : int
  ; lfs_uid : int
  ; lfs_gid : int
  }

let equal_login_file_stamp a b =
  a.lfs_dev = b.lfs_dev
  && a.lfs_ino = b.lfs_ino
  && a.lfs_size = b.lfs_size
  && Float.equal a.lfs_mtime b.lfs_mtime
  && Float.equal a.lfs_ctime b.lfs_ctime
  && a.lfs_perm = b.lfs_perm
  && a.lfs_uid = b.lfs_uid
  && a.lfs_gid = b.lfs_gid

let login_lstat_regular path =
  match Unix.lstat path with
  | st ->
    (match st.Unix.st_kind with
     | Unix.S_REG ->
       Some
         { lfs_dev = st.Unix.st_dev
         ; lfs_ino = st.Unix.st_ino
         ; lfs_size = st.Unix.st_size
         ; lfs_mtime = st.Unix.st_mtime
         ; lfs_ctime = st.Unix.st_ctime
         ; lfs_perm = st.Unix.st_perm
         ; lfs_uid = st.Unix.st_uid
         ; lfs_gid = st.Unix.st_gid
         }
     | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> None)
  | exception Unix.Unix_error _ -> None

let login_stamp_is_settled ~now stamp =
  now -. stamp.lfs_mtime > 0.05 && now -. stamp.lfs_ctime > 0.05

let login_cache_max_entries = 32
let login_cache_mu = Stdlib.Mutex.create ()

let email_login_cache : (string, login_file_stamp * t) Hashtbl.t = Hashtbl.create 8
let account_login_cache : (string, login_file_stamp * account) Hashtbl.t = Hashtbl.create 8

(* A regular file only: opening a FIFO would block the reading thread. The
   bytes are parsed on that thread too. *)
let read_login_file path parse =
  match
    Eio_guard.run_in_systhread ~label:"account-email" (fun () ->
      match (Unix.stat path).st_kind with
      | Unix.S_REG ->
        (match Fs_compat.load_file_opt path with
         | Some bytes -> parse bytes
         | None -> Error Source_unavailable)
      | Unix.S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK -> Error Source_unavailable)
  with
  | read -> read
  | exception (Unix.Unix_error _ | Sys_error _ | End_of_file) -> Error Source_unavailable

let read_login_file_cached ~cache ~tag path parse =
  (match Eio_guard.execution_context () with
   | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
   | Eio_guard.Non_eio -> ());
  let key = tag ^ "\000" ^ path in
  let now_before = Unix.gettimeofday () in
  let before = login_lstat_regular path in
  let cached =
    match before with
    | Some stamp when login_stamp_is_settled ~now:now_before stamp ->
      Stdlib.Mutex.protect login_cache_mu (fun () ->
        match Hashtbl.find_opt cache key with
        | Some (cached_stamp, value) when equal_login_file_stamp cached_stamp stamp ->
          Some value
        | Some _ | None -> None)
    | Some _ | None -> None
  in
  match cached with
  | Some value -> Ok value
  | None ->
    (match read_login_file path parse with
     | Error _ as err -> err
     | Ok value ->
       (match before, login_lstat_regular path with
        | Some s1, Some s2
          when login_stamp_is_settled ~now:now_before s1
               && equal_login_file_stamp s1 s2
               && login_stamp_is_settled ~now:(Unix.gettimeofday ()) s2 ->
          Stdlib.Mutex.protect login_cache_mu (fun () ->
            if Hashtbl.length cache >= login_cache_max_entries && not (Hashtbl.mem cache key)
            then Hashtbl.clear cache;
            Hashtbl.replace cache key (s2, value))
        | (Some _ | None), (Some _ | None) -> ());
       Ok value)

type login_source =
  | Codex_auth of string
  | Claude_account of string
  | Google_oauth of string

let read_source = function
  | Codex_auth path ->
    read_login_file_cached ~cache:email_login_cache ~tag:"codex_email" path of_codex_auth
  | Claude_account path ->
    read_login_file_cached ~cache:email_login_cache ~tag:"claude_email" path of_claude_account
  | Google_oauth path ->
    read_login_file_cached ~cache:email_login_cache ~tag:"google_email" path of_google_oauth

let resolve_provider (provider : Runtime_schema.provider) =
  let native path source =
    match path with
    | Some path -> Some (Ok (source path))
    | None -> Some (Error Source_unavailable)
  in
  match provider.api_format, provider.credentials with
  | Runtime_schema.Codex_app_server_runtime, _ ->
    native
      (Option.map
         (fun codex_home -> Runtime_verification_codex_home.auth_path ~codex_home)
         (Runtime_official_account.resolve_home ~client:Codex ~declaration:provider.account_home
          |> Result.to_option))
      (fun path -> Codex_auth path)
  | Claude_code_runtime, Some (Runtime_schema.File _) ->
    (* The key of the file reaches the client in its environment, and a
       non-interactive session uses it before the account signed in to the
       home. *)
    Some (Error Environment_credential)
  | Claude_code_runtime, _ when Runtime_claude_account.runs_on_environment_credential
      (Runtime_official_account.Current provider.account_home) ->
    Some (Error Environment_credential)
  | Claude_code_runtime, _ ->
    native (Runtime_claude_account.account_file (Runtime_official_account.Current provider.account_home))
      (fun path -> Claude_account path)
  | (Acp_runtime), Some (Runtime_schema.File path) ->
    Some (Ok (Google_oauth path))
  | (Acp_runtime), (Some (Runtime_schema.Env _ | Inline _) | None) -> None
  | (Messages_api | Chat_completions_api | Ollama_api | Gemini_api | Vertex_gemini_api), _ ->
    None

let of_provider provider =
  Option.map (fun selected -> Result.bind selected read_source) (resolve_provider provider)

let has_no_login_file provider =
  match resolve_provider provider with
  | Some (Ok (Codex_auth path | Claude_account path | Google_oauth path)) ->
    (match Unix.stat path with
     | (_ : Unix.stats) -> false
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
     | exception Unix.Unix_error _ -> false)
  | Some (Error _) | None -> false

(* A provider declaring [account_home] would read this source: a Codex home
   holds its auth.json, and Claude Code finds its account file there. A named
   home is given none of the server's CLI credentials
   ([Runtime_claude_environment_projection.inherited_names ~explicit_account]),
   so its login file is the account it runs on. *)
let home_source client ~account_home =
  match client with
  | Runtime_account_home_layout.Codex_home ->
    Ok (Codex_auth (Runtime_verification_codex_home.auth_path ~codex_home:account_home))
  | Runtime_account_home_layout.Claude_home ->
    (match Runtime_claude_account.account_file (Runtime_official_account.Current (Some account_home)) with
     | Some path -> Ok (Claude_account path)
     | None -> Error Source_unavailable)

let read_account = function
  | Codex_auth path ->
    read_login_file_cached ~cache:account_login_cache ~tag:"codex_acct" path codex_account
  | Claude_account path ->
    read_login_file_cached ~cache:account_login_cache ~tag:"claude_acct" path claude_account
  | Google_oauth path ->
    read_login_file_cached
      ~cache:account_login_cache
      ~tag:"google_acct"
      path
      (fun bytes ->
         Result.map
           (fun email -> { email; plan = []; login = Some (Google_login (to_string email)) })
           (of_google_oauth bytes))

let read_home client ~account_home = Result.bind (home_source client ~account_home) read_account

module Source_map = Map.Make (struct
  type nonrec t = login_source
  let source_rank = function
    | Codex_auth _ -> 0
    | Claude_account _ -> 1
    | Google_oauth _ -> 2
  let compare a b =
    match a, b with
    | Codex_auth x, Codex_auth y
    | Claude_account x, Claude_account y
    | Google_oauth x, Google_oauth y -> String.compare x y
    | (Codex_auth _ | Claude_account _ | Google_oauth _),
      (Codex_auth _ | Claude_account _ | Google_oauth _) ->
      Int.compare (source_rank a) (source_rank b)
end)

type 'a observation = {
  integration_id : string;
  email : ('a, missing) result;
}

let observe_providers ~read providers =
  let selected = List.filter_map (fun (provider : Runtime_schema.provider) ->
    Option.map (fun source -> provider.id, source) (resolve_provider provider)) providers in
  let _, observations = List.fold_left (fun (observed, observations) (integration_id, source) ->
    let observed, email = match source with
      | Error missing -> observed, Error missing
      | Ok source ->
          (match Source_map.find_opt source observed with
           | Some email -> observed, email
           | None -> let email = read source in Source_map.add source email observed, email) in
    observed, {integration_id; email} :: observations) (Source_map.empty, []) selected in
  List.rev observations

let account_fields = function
  | Ok { email; plan; login = _ } ->
    [ "state", `String "read"; "email", `String (to_string email)
    ; "plan", `List (List.map (fun label -> `String label) plan) ]
  | Error missing -> [ "state", `String "not_read"; "cause", `String (missing_to_wire missing) ]

let account_json read = `Assoc (account_fields read)

let row_json ~integration_id read =
  `Assoc (("integration_id", `String integration_id) :: account_fields read)

let providers_json providers =
  `List (List.map (fun observation -> row_json ~integration_id:observation.integration_id observation.email)
    (observe_providers ~read:read_account providers))

let inventory_json (config : Runtime_schema.config) = providers_json config.providers
