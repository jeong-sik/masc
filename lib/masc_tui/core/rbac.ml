type auth_methods = {
  google : bool;
  github : bool;
  dev_token : bool;
  local_operator : bool;
}

let default_auth_methods =
  { google = false; github = false; dev_token = false; local_operator = false }

type role =
  | Admin
  | Worker
  | Player

type principal_kind =
  | Human
  | Service
  | Host_agent

type principal = {
  kind : principal_kind;
  id : string;
}

type local_operator_access = Local_admin | No_local_admin

type host_binding =
  | Host_local of local_operator_access
  | Host_bearer of local_operator_access
  | Host_required_bearer of { effective_admin : bool }

type binding_kind =
  | Session
  | Pat
  | Service_credential
  | Host of host_binding

type credential_binding = {
  kind : binding_kind;
  id : string;
}

type auth_gate_reason =
  | Token_required
  | Token_invalid of string
  | Signed_out of string option
  | Forbidden_credential of string
  | Auth_unavailable of string

type auth_session =
  | Probing_health
  | Probing_identity of { auth_methods : auth_methods }
  | Signed_out of {
      auth_methods : auth_methods;
      reason : auth_gate_reason;
    }
  | Signed_in of {
      principal : principal;
      role : role;
      binding : credential_binding;
      auth_methods : auth_methods;
    }
  | Auth_unavailable of { reason : string }

type route_access =
  | Always_public
  | Identity_probe
  | Workspace_read
  | Workspace_write
  | Host_workspace_read
  | Host_workspace_write
  | Host_admin
  | Member_read
  | Keeper_operator_decision
  | Admin_only
  | Manage_own_provider
  | Provider_login
  | Infra_operator_read
  | Artifact_catalog_read
  | Manage_own_keeper
  | Own_keeper_sandbox_read
  | Observer_sse
  | Machine_play

type deny_reason =
  | Probing_auth
  | Auth_required of auth_gate_reason
  | Requires_admin
  | Pat_cannot_admin
  | Human_credential_required
  | Requires_worker_or_admin
  | Session_credential_required
  | Requires_host_runtime

type access_verdict =
  | Allowed
  | Denied of deny_reason

let role_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "admin" -> Ok Admin
  | "worker" -> Ok Worker
  | "player" -> Ok Player
  | other ->
      Error
        (Printf.sprintf "unknown role %S (expected admin, worker, or player)"
           other)

let role_to_string = function
  | Admin -> "admin"
  | Worker -> "worker"
  | Player -> "player"

let principal_kind_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "human" -> Ok Human
  | "service" -> Ok Service
  | other ->
      Error
        (Printf.sprintf "unknown principal.kind %S (expected human or service)"
           other)

let principal_kind_to_string = function
  | Human -> "human"
  | Service -> "service"
  | Host_agent -> "host_agent"

let binding_kind_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "session" -> Ok Session
  | "pat" -> Ok Pat
  | "service_credential" -> Ok Service_credential
  | other ->
      Error
        (Printf.sprintf
           "unknown binding.kind %S (expected session, pat, or service_credential)"
           other)

let binding_kind_to_string = function
  | Session -> "session"
  | Pat -> "pat"
  | Service_credential -> "service_credential"
  | Host (Host_local _) -> "host_local"
  | Host (Host_bearer _ | Host_required_bearer _) -> "host_bearer"

let admin_session =
  Signed_in
    {
      principal = { kind = Human; id = "operator-admin" };
      role = Admin;
      binding = { kind = Session; id = "ses-admin" };
      auth_methods = default_auth_methods;
    }

let admin_pat =
  Signed_in
    {
      principal = { kind = Human; id = "operator-admin" };
      role = Admin;
      binding = { kind = Pat; id = "pat-admin" };
      auth_methods = default_auth_methods;
    }

let worker_session =
  Signed_in
    {
      principal = { kind = Human; id = "member-worker" };
      role = Worker;
      binding = { kind = Session; id = "ses-worker" };
      auth_methods = default_auth_methods;
    }

let worker_pat =
  Signed_in
    {
      principal = { kind = Human; id = "member-worker" };
      role = Worker;
      binding = { kind = Pat; id = "pat-worker" };
      auth_methods = default_auth_methods;
    }

let service_worker =
  Signed_in
    {
      principal = { kind = Service; id = "svc-worker" };
      role = Worker;
      binding = { kind = Service_credential; id = "svc-cred-1" };
      auth_methods = default_auth_methods;
    }

let player_session =
  Signed_in
    {
      principal = { kind = Human; id = "guest-player" };
      role = Player;
      binding = { kind = Session; id = "ses-player" };
      auth_methods = default_auth_methods;
    }

let nonblank_opt = function
  | None -> None
  | Some s ->
      let t = String.trim s in
      if String.equal t "" then None else Some t

let auth_methods_of_session = function
  | Probing_health | Auth_unavailable _ -> default_auth_methods
  | Probing_identity { auth_methods }
  | Signed_out { auth_methods; _ }
  | Signed_in { auth_methods; _ } ->
      auth_methods

let role_of_session = function
  | Signed_in { role; _ } -> Some role
  | Probing_health
  | Probing_identity _
  | Signed_out _
  | Auth_unavailable _ ->
      None

let is_authenticated = function
  | Signed_in _ -> true
  | Probing_health
  | Probing_identity _
  | Signed_out _
  | Auth_unavailable _ ->
      false

let requires_auth_gate = function
  | Signed_out _ | Auth_unavailable _ -> true
  | Probing_health | Probing_identity _ | Signed_in _ -> false

let is_host_session = function
  | Signed_in { binding = { kind = Host _; _ }; _ } -> true
  | Signed_in { binding = { kind = (Session | Pat | Service_credential); _ }; _ }
  | Probing_health | Probing_identity _ | Signed_out _ | Auth_unavailable _ -> false

let decide_signed_in ~(principal : principal) ~role
    ~(binding : credential_binding) (req : route_access) =
  let workspace_access =
    match role with
    | Admin | Worker -> Allowed
    | Player -> Denied Requires_worker_or_admin
  in
  let account_member_access =
    match principal.kind with
    | Human -> workspace_access
    | Service | Host_agent -> Denied Human_credential_required
  in
  let admin_access =
    match role, binding.kind with
    | Admin, (Session | Host (Host_required_bearer { effective_admin = true })) ->
        Allowed
    | Admin, Pat -> Denied Pat_cannot_admin
    | Admin, Host (Host_local _ | Host_bearer _) ->
        Denied (Auth_required Token_required)
    | Admin, (Service_credential | Host (Host_required_bearer { effective_admin = false }))
    | (Worker | Player), (Session | Pat | Service_credential | Host _) ->
        Denied Requires_admin
  in
  let by_router ~host ~account =
    match binding.kind with
    | Host _ -> host
    | Session | Pat | Service_credential -> account
  in
  match req with
  | Always_public | Identity_probe -> Allowed
  | Workspace_read | Workspace_write | Own_keeper_sandbox_read -> workspace_access
  | Host_workspace_read | Host_workspace_write ->
      by_router ~host:workspace_access ~account:(Denied Requires_host_runtime)
  | Host_admin ->
      by_router ~host:admin_access ~account:(Denied Requires_host_runtime)
  | Infra_operator_read -> by_router ~host:workspace_access ~account:admin_access
  | Artifact_catalog_read | Provider_login ->
      by_router ~host:admin_access ~account:account_member_access
  | Member_read ->
      by_router ~account:account_member_access
        ~host:(match principal.kind with
          | Host_agent -> workspace_access
          | Human | Service -> Denied Human_credential_required)
  | Manage_own_provider | Manage_own_keeper ->
      by_router ~host:(Denied Human_credential_required) ~account:account_member_access
  | Admin_only -> admin_access
  | Keeper_operator_decision -> (
      match binding.kind with
      | Host (Host_local Local_admin | Host_bearer Local_admin) -> (
          match role with Admin -> Allowed | Worker | Player -> Denied Requires_admin)
      | Host (Host_local No_local_admin | Host_bearer No_local_admin | Host_required_bearer _)
      | Session | Pat | Service_credential -> admin_access)
  | Observer_sse -> (
      match (role, binding.kind) with
      | (Admin | Worker), (Session | Host _) -> Allowed
      | (Admin | Worker), (Pat | Service_credential) -> Denied Session_credential_required
      | Player, (Session | Pat | Service_credential | Host _) -> Denied Requires_worker_or_admin)
  | Machine_play -> (
      match binding.kind with
      | Host (Host_required_bearer _) -> Allowed
      | Host (Host_local _ | Host_bearer _) -> Denied (Auth_required Token_required)
      | Session | Pat | Service_credential -> Denied Requires_host_runtime)

let decide (session : auth_session) (req : route_access) : access_verdict =
  match req with
  | Always_public -> Allowed
  | Identity_probe | Workspace_read | Workspace_write | Host_workspace_read
  | Host_workspace_write | Host_admin | Member_read | Keeper_operator_decision
  | Admin_only | Manage_own_provider | Provider_login | Infra_operator_read
  | Artifact_catalog_read | Manage_own_keeper | Own_keeper_sandbox_read
  | Observer_sse | Machine_play -> (
      match session with
      | Probing_identity _ when req = Identity_probe -> Allowed
      | Probing_health | Probing_identity _ -> Denied Probing_auth
      | Signed_out { reason; _ } -> Denied (Auth_required reason)
      | Auth_unavailable { reason } -> Denied (Auth_required (Auth_unavailable reason))
      | Signed_in { principal; role; binding; _ } ->
          decide_signed_in ~principal ~role ~binding req)

let is_allowed session req =
  match decide session req with Allowed -> true | Denied _ -> false

let can_admin session = is_allowed session Admin_only

let tracked_capabilities =
  [
    Workspace_read;
    Workspace_write;
    Host_workspace_read;
    Host_workspace_write;
    Host_admin;
    Member_read;
    Keeper_operator_decision;
    Admin_only;
    Manage_own_provider;
    Provider_login;
    Infra_operator_read;
    Artifact_catalog_read;
    Manage_own_keeper;
    Own_keeper_sandbox_read;
    Observer_sse;
    Machine_play;
  ]

let is_privilege_demotion ~prev ~next =
  is_authenticated prev
  && ((not (is_authenticated next))
      || List.exists
           (fun cap -> is_allowed prev cap && not (is_allowed next cap))
           tracked_capabilities)

let equal_auth_methods a b =
  Bool.equal a.google b.google
  && Bool.equal a.github b.github
  && Bool.equal a.dev_token b.dev_token
  && Bool.equal a.local_operator b.local_operator

let role_rank = function Admin -> 0 | Worker -> 1 | Player -> 2
let equal_role a b = Int.equal (role_rank a) (role_rank b)

let principal_kind_rank = function Human -> 0 | Service -> 1 | Host_agent -> 2
let equal_principal_kind a b =
  Int.equal (principal_kind_rank a) (principal_kind_rank b)

let equal_principal (a : principal) (b : principal) =
  equal_principal_kind a.kind b.kind && String.equal a.id b.id

let equal_binding_kind (a : binding_kind) b = a = b

let equal_credential_binding a b =
  equal_binding_kind a.kind b.kind && String.equal a.id b.id

let equal_auth_gate_reason a b =
  match (a, b) with
  | Token_required, Token_required -> true
  | Token_invalid x, Token_invalid y -> String.equal x y
  | Signed_out x, Signed_out y -> Option.equal String.equal x y
  | Forbidden_credential x, Forbidden_credential y -> String.equal x y
  | Auth_unavailable x, Auth_unavailable y -> String.equal x y
  | ( Token_required
    , (Token_invalid _ | Signed_out _ | Forbidden_credential _ | Auth_unavailable _) )
  | ( Token_invalid _
    , (Token_required | Signed_out _ | Forbidden_credential _ | Auth_unavailable _) )
  | ( Signed_out _
    , (Token_required | Token_invalid _ | Forbidden_credential _ | Auth_unavailable _) )
  | ( Forbidden_credential _
    , (Token_required | Token_invalid _ | Signed_out _ | Auth_unavailable _) )
  | ( Auth_unavailable _
    , (Token_required | Token_invalid _ | Signed_out _ | Forbidden_credential _) ) ->
      false

let equal_auth_session a b =
  match (a, b) with
  | Probing_health, Probing_health -> true
  | Probing_identity x, Probing_identity y ->
      equal_auth_methods x.auth_methods y.auth_methods
  | Signed_out x, Signed_out y ->
      equal_auth_methods x.auth_methods y.auth_methods
      && equal_auth_gate_reason x.reason y.reason
  | Signed_in x, Signed_in y ->
      equal_principal x.principal y.principal
      && equal_role x.role y.role
      && equal_credential_binding x.binding y.binding
      && equal_auth_methods x.auth_methods y.auth_methods
  | Auth_unavailable x, Auth_unavailable y -> String.equal x.reason y.reason
  | ( Probing_health
    , (Probing_identity _ | Signed_out _ | Signed_in _ | Auth_unavailable _) )
  | ( Probing_identity _
    , (Probing_health | Signed_out _ | Signed_in _ | Auth_unavailable _) )
  | ( Signed_out _
    , (Probing_health | Probing_identity _ | Signed_in _ | Auth_unavailable _) )
  | ( Signed_in _
    , (Probing_health | Probing_identity _ | Signed_out _ | Auth_unavailable _) )
  | ( Auth_unavailable _
    , (Probing_health | Probing_identity _ | Signed_out _ | Signed_in _) ) ->
      false

let route_access_rank = function
  | Always_public -> 0
  | Identity_probe -> 1
  | Workspace_read -> 2
  | Workspace_write -> 3
  | Member_read -> 4
  | Admin_only -> 5
  | Manage_own_provider -> 6
  | Manage_own_keeper -> 7
  | Own_keeper_sandbox_read -> 8
  | Observer_sse -> 9
  | Machine_play -> 10
  | Keeper_operator_decision -> 11
  | Host_workspace_read -> 12
  | Host_workspace_write -> 13
  | Host_admin -> 14
  | Provider_login -> 15
  | Infra_operator_read -> 16
  | Artifact_catalog_read -> 17

let equal_route_access a b =
  Int.equal (route_access_rank a) (route_access_rank b)

let equal_deny_reason (a : deny_reason) b = a = b

let equal_access_verdict a b =
  match (a, b) with
  | Allowed, Allowed -> true
  | Denied x, Denied y -> equal_deny_reason x y
  | Allowed, Denied _ | Denied _, Allowed -> false

let session_identity_changed ~prev ~next =
  match (prev, next) with
  | Signed_in a, Signed_in b ->
      not
        (equal_principal a.principal b.principal
        && equal_role a.role b.role
        && equal_credential_binding a.binding b.binding)
  | ( Signed_in _
    , (Probing_health | Probing_identity _ | Signed_out _ | Auth_unavailable _) ) ->
      true
  | ( (Probing_health | Probing_identity _ | Signed_out _ | Auth_unavailable _)
    , ( Probing_health
      | Probing_identity _
      | Signed_out _
      | Signed_in _
      | Auth_unavailable _ ) ) ->
      false

let role_label_upper = function
  | Admin -> "ADMIN"
  | Worker -> "WORKER"
  | Player -> "PLAYER"

let binding_label_short = function
  | Session -> "SES"
  | Pat -> "PAT"
  | Service_credential -> "SVC"
  | Host (Host_local _) -> "LOCAL"
  | Host (Host_bearer _ | Host_required_bearer _) -> "TOKEN"

let session_badge ~compact = function
  | Probing_health | Probing_identity _ ->
      if compact then Say.make ~ko:"인증…" ~en:"AUTH…"
      else Say.make ~ko:"인증 확인 중" ~en:"AUTH PROBING"
  | Signed_out _ ->
      if compact then Say.make ~ko:"미로그인" ~en:"OUT"
      else Say.make ~ko:"미로그인" ~en:"SIGNED OUT"
  | Signed_in { role; binding; _ } ->
      let r = role_label_upper role in
      let b = binding_label_short binding.kind in
      Say.literal (Printf.sprintf "%s·%s" r b)
  | Auth_unavailable _ ->
      if compact then Say.make ~ko:"인증오류" ~en:"AUTH ERR"
      else Say.make ~ko:"인증 불가" ~en:"AUTH UNAVAIL"

let deny_reason_say = function
  | Probing_auth ->
      Say.make
        ~ko:"서버 인증 상태를 확인하는 중입니다. 잠시 후 다시 시도하세요."
        ~en:"Checking server authentication state. Try again shortly."
  | Auth_required Token_required ->
      Say.make
        ~ko:"인증 자격 증명이 필요합니다 (MASC_TOKEN 설정 또는 로컬 운영자 자격 증명 다시 불러오기)"
        ~en:"Credential required (set MASC_TOKEN or reload the local operator credential)"
  | Auth_required (Token_invalid detail) ->
      Say.make
        ~ko:("인증 자격 증명이 거부되었습니다: " ^ detail)
        ~en:("Credential rejected: " ^ detail)
  | Auth_required (Signed_out (Some detail)) ->
      Say.make
        ~ko:("로그인이 필요합니다: " ^ detail)
        ~en:("Sign-in required: " ^ detail)
  | Auth_required (Signed_out None) ->
      Say.make
        ~ko:"로그인이 필요합니다 (MASC_TOKEN을 설정하거나 로컬 자격 증명을 다시 불러오세요)"
        ~en:"Sign-in required (set MASC_TOKEN or reload the local credential)"
  | Auth_required (Forbidden_credential detail) ->
      Say.make
        ~ko:("현재 자격 증명으로 접근할 수 없습니다: " ^ detail)
        ~en:("Current credential is forbidden: " ^ detail)
  | Auth_required (Auth_unavailable detail) ->
      Say.make
        ~ko:("서버 인증 상태를 확인할 수 없습니다: " ^ detail)
        ~en:("Server auth status unavailable: " ^ detail)
  | Requires_admin ->
      Say.make
        ~ko:"관리자(Admin) 세션 권한이 필요한 기능입니다"
        ~en:"Admin role is required for this view or action"
  | Pat_cannot_admin ->
      Say.make
        ~ko:"PAT 토큰으로는 관리자 작업을 실행할 수 없습니다 (세션 쿠키 필요)"
        ~en:"PAT credentials cannot perform admin actions (session cookie required)"
  | Human_credential_required ->
      Say.make
        ~ko:"이 기능은 사용자 자격 증명이 필요합니다"
        ~en:"This feature requires a human credential"
  | Requires_worker_or_admin ->
      Say.make
        ~ko:"현재 역할(Player)에서는 워크스페이스 조회/작업이 제한됩니다"
        ~en:"Player role cannot access workspace views or mutations"
  | Session_credential_required ->
      Say.make
        ~ko:"이 스트림은 세션 쿠키 자격 증명이 필요합니다 (PAT/서비스 토큰 불가)"
        ~en:"This stream requires a session cookie credential (PAT/service token denied)"
  | Requires_host_runtime ->
      Say.make ~ko:"이 기능은 호스트 런타임에서 사용할 수 있습니다"
        ~en:"This action requires a host runtime"

let auth_gate_title = function
  | Signed_out _ ->
      Say.make ~ko:"계정 로그인 필요" ~en:"Sign-in Required"
  | Auth_unavailable _ ->
      Say.make ~ko:"인증 상태 확인 실패" ~en:"Authentication Unavailable"
  | Probing_health | Probing_identity _ | Signed_in _ ->
      Say.make ~ko:"인증 필요" ~en:"Authentication Required"

let auth_gate_detail = function
  | Signed_out { reason; _ } -> deny_reason_say (Auth_required reason)
  | Auth_unavailable { reason } ->
      deny_reason_say (Auth_required (Auth_unavailable reason))
  | Probing_health | Probing_identity _ -> deny_reason_say Probing_auth
  | Signed_in _ -> Say.make ~ko:"인증이 완료되었습니다" ~en:"Authenticated"

let auth_gate_remediation = function
  | Signed_out _ ->
      Say.make
        ~ko:"[t]로 토큰을 입력하거나 [f]로 로컬 운영자 자격 증명 또는 MASC_TOKEN을 다시 불러온 뒤 [r]로 재시도하세요."
        ~en:"Press [t] to enter a token or [f] to reload the local operator credential or MASC_TOKEN. Press [r] to retry."
  | Auth_unavailable _ ->
      Say.make
        ~ko:"서버 계정 저장소 또는 인증 응답이 복구되면 [r]로 재시도하거나 [t]로 토큰을 변경하세요."
        ~en:"Wait for server account auth to recover, press [r] to retry, or press [t] to set a token."
  | Probing_health | Probing_identity _ | Signed_in _ ->
      Say.make ~ko:"[t] 토큰 설정 · [r] 재시도 · [Ctrl+Q] 종료"
        ~en:"[t] Set Token · [r] Retry · [Ctrl+Q] Quit"

type binding_display =
  | Binding_session
  | Binding_pat
  | Binding_service_credential
  | Binding_host
  | Binding_none

let binding_display_rank = function
  | Binding_session -> 0
  | Binding_pat -> 1
  | Binding_service_credential -> 2
  | Binding_host -> 3
  | Binding_none -> 4

let equal_binding_display a b =
  Int.equal (binding_display_rank a) (binding_display_rank b)

let binding_display_to_string = function
  | Binding_session -> "session"
  | Binding_pat -> "pat"
  | Binding_service_credential -> "service_credential"
  | Binding_host -> "host"
  | Binding_none -> "none"

let binding_display_of_session = function
  | Signed_in { binding = { kind = Session; _ }; _ } -> Binding_session
  | Signed_in { binding = { kind = Pat; _ }; _ } -> Binding_pat
  | Signed_in { binding = { kind = Service_credential; _ }; _ } ->
      Binding_service_credential
  | Signed_in { binding = { kind = Host _; _ }; _ } -> Binding_host
  | Probing_health
  | Probing_identity _
  | Signed_out _
  | Auth_unavailable _ ->
      Binding_none

let binding_id_of_session = function
  | Signed_in { binding = { kind = (Session | Pat | Service_credential); id }; _ } -> Some id
  | Signed_in { binding = { kind = Host _; _ }; _ }
  | Probing_health
  | Probing_identity _
  | Signed_out _
  | Auth_unavailable _ ->
      None

let principal_display = function
  | Signed_in { principal; _ } ->
      Printf.sprintf "%s:%s" (principal_kind_to_string principal.kind)
        principal.id
  | Probing_health
  | Probing_identity _
  | Signed_out _
  | Auth_unavailable _ ->
      "none"

let role_display = function
  | Signed_in { role; _ } -> role_to_string role
  | Probing_health
  | Probing_identity _
  | Signed_out _
  | Auth_unavailable _ ->
      "unauthenticated"

let auth_error_detail_of_session = function
  | Signed_out { reason; _ } -> (
      match reason with
      | Token_required -> Some "token_required"
      | Token_invalid d -> Some d
      | Signed_out (Some d) -> Some d
      | Signed_out None -> Some "signed_out"
      | Forbidden_credential d -> Some d
      | Auth_unavailable d -> Some d)
  | Auth_unavailable { reason } -> nonblank_opt (Some reason)
  | Probing_health | Probing_identity _ | Signed_in _ -> None

type capability_matrix = {
  can_read : bool;
  can_write : bool;
  can_admin : bool;
  can_manage_own_provider : bool;
  can_manage_own_keeper : bool;
}

type capability_row = {
  key : string;
  label : Say.t;
  route : route_access;
  allowed : bool;
  verdict : access_verdict;
}

let capability_matrix_of_session session =
  {
    can_read = is_allowed session Workspace_read;
    can_write = is_allowed session Workspace_write;
    can_admin = is_allowed session Admin_only;
    can_manage_own_provider = is_allowed session Manage_own_provider;
    can_manage_own_keeper = is_allowed session Manage_own_keeper;
  }

let capability_rows_of_session session =
  let mk key ~ko ~en route =
    let verdict = decide session route in
    let allowed = match verdict with Allowed -> true | Denied _ -> false in
    { key; label = Say.make ~ko ~en; route; allowed; verdict }
  in
  [
    mk "can_read" ~ko:"워크스페이스 조회" ~en:"Workspace read" Workspace_read;
    mk "can_write" ~ko:"워크스페이스 쓰기" ~en:"Workspace write" Workspace_write;
    mk "can_admin" ~ko:"관리자 세션" ~en:"Admin session" Admin_only;
    mk "can_manage_own_provider" ~ko:"개인 프로바이더 관리"
      ~en:"Manage own provider" Manage_own_provider;
    mk "can_manage_own_keeper" ~ko:"개인 키퍼 관리"
      ~en:"Manage own keeper" Manage_own_keeper;
  ]

let short_deny_reason_say = function
  | Probing_auth -> Say.make ~ko:"확인 중" ~en:"probing"
  | Auth_required Token_required -> Say.make ~ko:"토큰 필요" ~en:"token required"
  | Auth_required (Token_invalid _) -> Say.make ~ko:"토큰 무효" ~en:"invalid token"
  | Auth_required (Signed_out _) -> Say.make ~ko:"미로그인" ~en:"signed out"
  | Auth_required (Forbidden_credential _) -> Say.make ~ko:"자격 거부" ~en:"forbidden"
  | Auth_required (Auth_unavailable _) -> Say.make ~ko:"인증 불가" ~en:"unavailable"
  | Requires_admin -> Say.make ~ko:"관리자 필요" ~en:"admin required"
  | Pat_cannot_admin -> Say.make ~ko:"PAT 관리자 불가" ~en:"PAT cannot admin"
  | Human_credential_required ->
      Say.make ~ko:"서비스 계정 불가" ~en:"service denied"
  | Requires_worker_or_admin ->
      Say.make ~ko:"Worker/Admin 필요" ~en:"worker/admin required"
  | Session_credential_required ->
      Say.make ~ko:"세션 쿠키 필요" ~en:"session cookie required"
  | Requires_host_runtime ->
      Say.make ~ko:"호스트 런타임 필요" ~en:"host runtime required"
