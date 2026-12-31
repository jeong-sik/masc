(* Phase 1 task 2: the [exec.ssh.endpoints.<name>] registry in runtime config
   parses into typed Exec_ssh_endpoint records, applies the spec defaults
   (port 22, connect_timeout_sec 10, max_concurrent_sessions 8,
   env_allowlist [], and name-derived base-relative
   identity_file / known_hosts_file paths), and fails closed on unknown keys,
   missing required keys, and invalid endpoint names — an endpoint that did not
   parse cleanly must never reach dispatch half-populated. *)

open Alcotest

let contains needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  scan 0

(* The name is always quoted so invalid characters exercise the registry's own
   name validation instead of dying earlier as TOML syntax errors. *)
let endpoint_toml ?(remote_root = "/srv/masc/playground") name extra =
  Printf.sprintf
    {|
[exec.ssh.endpoints."%s"]
host = "builder.local"
user = "masc-exec"
remote_root = "%s"
%s
|}
    name
    remote_root
    extra

let parse_cfg toml = Runtime_toml.parse_string toml

let render_errors (errors : Runtime_toml.parse_error list) =
  String.concat
    "\n"
    (List.map
       (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message)
       errors)

let endpoint_exn cfg name =
  match Runtime_schema.exec_ssh_endpoint cfg name with
  | Some endpoint -> endpoint
  | None -> fail (Printf.sprintf "endpoint %S not found in registry" name)

let test_parse_minimal_endpoint () =
  match parse_cfg (endpoint_toml "dev" "") with
  | Error errors -> fail (render_errors errors)
  | Ok cfg ->
    let endpoint = endpoint_exn cfg "dev" in
    check string "host" "builder.local" endpoint.Exec_ssh_endpoint.host;
    check string "user" "masc-exec" endpoint.Exec_ssh_endpoint.user;
    check int "port default" 22 endpoint.Exec_ssh_endpoint.port;
    check string "identity_file default" ".masc/ssh/dev.key"
      endpoint.Exec_ssh_endpoint.identity_file;
    check string "known_hosts_file default" ".masc/ssh/known_hosts.d/dev"
      endpoint.Exec_ssh_endpoint.known_hosts_file;
    check string "remote_root" "/srv/masc/playground"
      endpoint.Exec_ssh_endpoint.remote_root;
    check int "connect_timeout_sec default" 10
      endpoint.Exec_ssh_endpoint.connect_timeout_sec;
    check int "max_concurrent_sessions default" 8
      endpoint.Exec_ssh_endpoint.max_concurrent_sessions;
    check (list string) "env_allowlist default" []
      endpoint.Exec_ssh_endpoint.env_allowlist;
    check (list string) "allowed_paths default" []
      endpoint.Exec_ssh_endpoint.allowed_paths;
    check bool "unknown name absent" true
      (Option.is_none (Runtime_schema.exec_ssh_endpoint cfg "nope"))

let test_explicit_overrides () =
  let extra =
    {|
port = 2222
identity_file = "/keys/dev.key"
known_hosts_file = "/keys/dev.known_hosts"
connect_timeout_sec = 3
max_concurrent_sessions = 2
env_allowlist = ["PATH", "HOME"]
|}
  in
  match parse_cfg (endpoint_toml "dev" extra) with
  | Error errors -> fail (render_errors errors)
  | Ok cfg ->
    let endpoint = endpoint_exn cfg "dev" in
    check int "port" 2222 endpoint.Exec_ssh_endpoint.port;
    check string "identity_file" "/keys/dev.key"
      endpoint.Exec_ssh_endpoint.identity_file;
    check string "known_hosts_file" "/keys/dev.known_hosts"
      endpoint.Exec_ssh_endpoint.known_hosts_file;
    check int "connect_timeout_sec" 3
      endpoint.Exec_ssh_endpoint.connect_timeout_sec;
    check int "max_concurrent_sessions" 2
      endpoint.Exec_ssh_endpoint.max_concurrent_sessions;
    check (list string) "env_allowlist" [ "PATH"; "HOME" ]
      endpoint.Exec_ssh_endpoint.env_allowlist

(* --- R00 encoder roundtrip (task-888) ----------------------------------

   Exec_ssh_endpoint.to_toml is the type-derived mirror of the strict
   decoder in this suite: whatever the encoder emits must load back
   through Runtime_toml into the very record that produced it. A field
   rename or a stray key (for example a duplicated name entry) that drifts
   between encoder and decoder fails here instead of letting every fixture
   silently feed a dead table. *)

(* The operator's declaration that the account home is the
   keeper's alone. Absent is false, so a shared account keeps the judge for
   every write; anything but a boolean is a load error, not a guess. *)
let test_private_home_is_declared_or_false () =
  (match parse_cfg (endpoint_toml "dev" "") with
   | Error errors -> fail (render_errors errors)
   | Ok cfg -> check bool "absent is false" false (endpoint_exn cfg "dev").Exec_ssh_endpoint.private_home);
  (match parse_cfg (endpoint_toml "dev" "private_home = true") with
   | Error errors -> fail (render_errors errors)
   | Ok cfg -> check bool "declared" true (endpoint_exn cfg "dev").Exec_ssh_endpoint.private_home);
  match parse_cfg (endpoint_toml "dev" "private_home = \"yes\"") with
  | Ok _ -> fail "a string is not a declaration"
  | Error errors -> check bool "names the key" true (contains "private_home" (render_errors errors))
;;

let test_roundtrip_full_fields () =
  let endpoint =
    Exec_ssh_endpoint.
      { name = "build-box"
      ; host = "builder.local"
      ; user = "masc-exec"
      ; port = 2222
      ; identity_file = "/keys/dev.key"
      ; known_hosts_file = "/keys/dev.known_hosts"
      ; remote_root = "/srv/masc/playground"
      ; connect_timeout_sec = 3
      ; max_concurrent_sessions = 2
      ; env_allowlist = [ "PATH"; "HOME" ]
      ; channel = Exec_ssh_endpoint.Shell; tenant = None
      ; private_home = true
      ; allowed_paths = [ "/app"; "/srv/data" ]
      }
  in
  match parse_cfg (Exec_ssh_endpoint.to_toml endpoint) with
  | Error errors -> fail (render_errors errors)
  | Ok cfg ->
    let decoded = endpoint_exn cfg "build-box" in
    check bool "full-field roundtrip equal" true
      (Exec_ssh_endpoint.equal endpoint decoded)

let test_tenant_roundtrip () =
  let parse toml =
    match parse_cfg toml with
    | Error errors -> fail (render_errors errors)
    | Ok cfg -> endpoint_exn cfg "dev"
  in
  let declaration =
    {|tenant_id = "north"
tenant_remote_home = "/home/fixture"
|}
  in
  let endpoint = parse (endpoint_toml "dev" declaration) in
  check string "tenant root" "/srv/masc/playground/tenants/north"
    (Exec_ssh_endpoint.effective_remote_root endpoint);
  check string "Keeper parent" "/srv/masc/playground/tenants/north/keepers"
    (Exec_ssh_endpoint.keeper_parent endpoint);
  check bool "roundtrip preserves tenant" true
    (Exec_ssh_endpoint.equal endpoint (parse (Exec_ssh_endpoint.to_toml endpoint)));
  let sibling = {|allowed_paths = ["/srv/masc/playground/tenants/south"]|} in
  match parse_cfg (endpoint_toml "dev" (declaration ^ sibling)) with
  | Error errors ->
    check bool "reject shared playground extension" true
      (contains "tenant allowed_paths" (render_errors errors))
  | Ok _ -> fail "tenant endpoint accepted a sibling workspace in allowed_paths"

let test_tenant_allowed_paths_with_trailing_slashes () =
  let root = "/srv/masc/playground" in
  let declaration =
    {|tenant_id = "north"
tenant_remote_home = "/home/fixture"
|}
  in
  List.iter
    (fun remote_root ->
       let parse declaration allowed_path =
         let extra =
           declaration ^ Printf.sprintf "allowed_paths = [%S]" allowed_path
         in
         parse_cfg (endpoint_toml ~remote_root "dev" extra)
       in
       let check_rejected reason allowed_path =
         match parse declaration allowed_path with
         | Error errors ->
           check bool "reports the overlap" true (contains reason (render_errors errors))
         | Ok _ -> failf "accepted %S for tenant endpoint rooted at %S" allowed_path remote_root
       in
       check_rejected "tenant allowed_paths" (root ^ "/tenants/south");
       check_rejected "ancestor of it" "/srv/masc";
       check_rejected "ancestor of it" root;
       (match parse declaration (root ^ "-external") with
        | Ok _ -> ()
        | Error errors -> fail (render_errors errors));
       match parse "" (root ^ "/tenants/south") with
       | Ok cfg ->
         let endpoint = endpoint_exn cfg "dev" in
         check string "host-global root keeps its spelling" remote_root
           endpoint.Exec_ssh_endpoint.remote_root
       | Error errors -> fail (render_errors errors))
    [ root; root ^ "/"; root ^ "///" ]

let test_remote_root_components () =
  let declaration =
    {|tenant_id = "north"
tenant_remote_home = "/home/fixture"
allowed_paths = ["/srv/masc/playground/tenants/south"]|}
  in
  List.iter
    (fun remote_root ->
       List.iter
         (fun extra ->
            match parse_cfg (endpoint_toml ~remote_root "dev" extra) with
            | Ok _ -> failf "accepted ambiguous remote_root %S" remote_root
            | Error errors ->
              check bool "invalid playground root" true
                (List.exists
                   (fun (e : Runtime_toml.parse_error) ->
                      String.equal e.path "exec.ssh.endpoints.dev.remote_root")
                   errors))
         [ ""; declaration ])
    [ "/srv/masc/./playground"; "/srv/other/../masc/playground/"
    ; "/srv//masc/playground"; "//srv/masc/playground"; "//" ]

let test_roundtrip_defaults () =
  let endpoint =
    Exec_ssh_endpoint.
      { name = "dev"
      ; host = "builder.local"
      ; user = "masc-exec"
      ; port = default_port
      ; identity_file = default_identity_file ~name:"dev"
      ; known_hosts_file = default_known_hosts_file ~name:"dev"
      ; remote_root = "/srv/masc/playground"
      ; connect_timeout_sec = default_connect_timeout_sec
      ; max_concurrent_sessions = default_max_concurrent_sessions
      ; env_allowlist = []
      ; channel = Exec_ssh_endpoint.Shell; tenant = None
      ; private_home = false
      ; allowed_paths = []
      }
  in
  match parse_cfg (Exec_ssh_endpoint.to_toml endpoint) with
  | Error errors -> fail (render_errors errors)
  | Ok cfg ->
    let decoded = endpoint_exn cfg "dev" in
    check bool "defaults roundtrip equal" true
      (Exec_ssh_endpoint.equal endpoint decoded)

let test_roundtrip_no_stray_name_field () =
  (* The registry name is the table header key, never a body field: a
     duplicated name entry is an unknown key and fails the whole load. *)
  let endpoint =
    Exec_ssh_endpoint.
      { name = "dev"
      ; host = "builder.local"
      ; user = "masc-exec"
      ; port = default_port
      ; identity_file = default_identity_file ~name:"dev"
      ; known_hosts_file = default_known_hosts_file ~name:"dev"
      ; remote_root = "/srv/masc/playground"
      ; connect_timeout_sec = default_connect_timeout_sec
      ; max_concurrent_sessions = default_max_concurrent_sessions
      ; env_allowlist = []
      ; channel = Exec_ssh_endpoint.Shell; tenant = None
      ; private_home = false
      ; allowed_paths = []
      }
  in
  let text = Exec_ssh_endpoint.to_toml endpoint in
  check bool "no name body field" false (contains "name = " text);
  check bool "header names the endpoint" true (contains "endpoints.dev]" text)

(* [note] is the operator's words for whoever picks an endpoint. It is read
   as written and kept beside the endpoint, so the declaration that
   identifies the endpoint is the same with and without one. *)
let test_note_is_read_beside_the_endpoint () =
  let parsed extra =
    match parse_cfg (endpoint_toml "dev" extra) with
    | Error errors -> fail (render_errors errors)
    | Ok cfg -> cfg
  in
  let bare = parsed "" in
  check (option string) "absent is no note" None
    (Runtime_schema.exec_ssh_endpoint_note bare "dev");
  let noted = parsed {|note = "macOS, arm64. Xcode is installed"|} in
  check (option string) "read as written"
    (Some "macOS, arm64. Xcode is installed")
    (Runtime_schema.exec_ssh_endpoint_note noted "dev");
  check bool "a note does not change the endpoint's declaration" true
    (Exec_ssh_endpoint.equal (endpoint_exn bare "dev") (endpoint_exn noted "dev"));
  check string "the rendered declaration is the same with a note"
    (Exec_ssh_endpoint.to_toml (endpoint_exn bare "dev"))
    (Exec_ssh_endpoint.to_toml (endpoint_exn noted "dev"));
  (match parse_cfg (endpoint_toml "dev" "note = 3") with
   | Ok _ -> fail "a number is not a note"
   | Error errors ->
     check bool "names the key" true
       (contains "exec.ssh.endpoints.dev.note" (render_errors errors)));
  (* A table wrong in both ways reports both: the note's error does not hide
     the endpoint's, nor the other way round. *)
  match parse_cfg "[exec.ssh.endpoints.dev]\nhost = \"builder.local\"\nnote = 3\n" with
  | Ok _ -> fail "a table missing required keys with a numeric note must be rejected"
  | Error errors ->
    let rendered = render_errors errors in
    check bool "names the note" true (contains "exec.ssh.endpoints.dev.note" rendered);
    check bool "names a missing required key" true (contains "remote_root" rendered)
;;

let test_unknown_key_rejected () =
  match parse_cfg (endpoint_toml "dev" "bogus_key = 1") with
  | Ok _ -> fail "unknown endpoint key must be rejected"
  | Error errors ->
    check bool "names the key" true (contains "bogus_key" (render_errors errors))

let test_missing_required_rejected () =
  (* Only host: both user and remote_root are required, so both must be
     reported. *)
  let toml =
    {|
[exec.ssh.endpoints.dev]
host = "builder.local"
|}
  in
  match parse_cfg toml with
  | Ok _ -> fail "endpoint without user/remote_root must be rejected"
  | Error errors ->
    let rendered = render_errors errors in
    check bool "names user" true (contains "user" rendered);
    check bool "names remote_root" true (contains "remote_root" rendered)

let test_endpoint_name_validation () =
  match parse_cfg (endpoint_toml "bad name!" "") with
  | Ok _ -> fail "invalid endpoint name must be rejected"
  | Error errors ->
    check bool "names the id" true
      (contains "bad name!" (render_errors errors))

let test_stray_exec_key_rejected () =
  (* Fail-closed at the namespace level: [exec] owns exactly one key ([ssh]),
     [exec.ssh] owns exactly one key ([endpoints]). Anything else is a typo the
     load must name instead of silently dropping. *)
  let toml =
    {|
[exec.something_else]
foo = 1
|}
  in
  match parse_cfg toml with
  | Ok _ -> fail "unknown [exec] key must be rejected"
  | Error errors ->
    check bool "names the key" true
      (contains "something_else" (render_errors errors))

let test_scalar_endpoint_rejected () =
  (* A scalar at the endpoint position is a shape error, not a crash: the
     parser must fail closed with a named path. *)
  let toml = "[exec.ssh.endpoints]\ndev = \"oops\"\n" in
  match parse_cfg toml with
  | Ok _ -> fail "scalar endpoint must be rejected"
  | Error errors ->
    check bool "names table shape" true
      (contains "must be a TOML table" (render_errors errors))

let test_duplicate_endpoint_table_rejected () =
  (* otoml raises on the duplicate table header before the registry parser
     runs; the load must still fail closed. *)
  let toml = endpoint_toml "dev" "" ^ endpoint_toml "dev" "" in
  match parse_cfg toml with
  | Ok _ -> fail "duplicate endpoint table must be rejected"
  | Error _ -> ()

let test_port_bounds () =
  let reject extra expected =
    match parse_cfg (endpoint_toml "dev" extra) with
    | Ok _ -> fail (Printf.sprintf "port bound %S must be rejected" extra)
    | Error errors ->
      check bool "names the bound" true
        (contains expected (render_errors errors))
  in
  reject "port = 0" "positive integer";
  reject "port = 70000" "65535"

let test_padded_host_rejected () =
  let toml =
    {|
[exec.ssh.endpoints.dev]
host = " builder.local "
user = "masc-exec"
remote_root = "/srv/masc/playground"
|}
  in
  match parse_cfg toml with
  | Ok _ -> fail "padded host must be rejected"
  | Error errors ->
    check bool "names whitespace" true
      (contains "whitespace" (render_errors errors))

let test_destination_option_injection_rejected () =
  let reject ~field ~value =
    let host = if field = "host" then value else "builder.local" in
    let user = if field = "user" then value else "masc-exec" in
    let toml =
      Printf.sprintf
        {|
[exec.ssh.endpoints.dev]
host = %S
user = %S
remote_root = "/srv/masc/playground"
|}
        host user
    in
    match parse_cfg toml with
    | Ok _ -> failf "unsafe SSH %s %S must be rejected" field value
    | Error errors ->
      let rendered = render_errors errors in
      check bool "named endpoint error" true
        (contains "remote_ssh_endpoint_invalid" rendered);
      check bool "names option injection" true
        (contains "option injection" rendered)
  in
  reject ~field:"user" ~value:"-oProxyCommand=/bin/echo pwned #";
  reject ~field:"host" ~value:"-F"

let test_relative_remote_root_rejected () =
  let toml =
    {|
[exec.ssh.endpoints.dev]
host = "builder.local"
user = "masc-exec"
remote_root = "srv/masc"
|}
  in
  match parse_cfg toml with
  | Ok _ -> fail "relative remote_root must be rejected"
  | Error errors ->
    let rendered = render_errors errors in
    check bool "names the key" true (contains "remote_root" rendered);
    check bool "names absolute" true (contains "absolute" rendered)

(* [allowed_paths] names extra endpoint-side roots Execute may name. The path
   check compares them lexically, so each entry must already be absolute and
   normalized, and [/] would lift the boundary entirely; any other entry is a
   load error naming the entry. *)
let test_allowed_paths_parse () =
  (match parse_cfg (endpoint_toml "dev" {|allowed_paths = ["/app", "/srv/data"]|}) with
   | Error errors -> fail (render_errors errors)
   | Ok cfg ->
     let endpoint = endpoint_exn cfg "dev" in
     check (list string) "declared roots kept in order" [ "/app"; "/srv/data" ]
       endpoint.Exec_ssh_endpoint.allowed_paths;
     (match parse_cfg (Exec_ssh_endpoint.to_toml endpoint) with
      | Error errors -> fail (render_errors errors)
      | Ok cfg ->
        check bool "encoded endpoint loads back equal" true
          (Exec_ssh_endpoint.equal endpoint (endpoint_exn cfg "dev"))));
  let reject value expected =
    match
      parse_cfg (endpoint_toml "dev" (Printf.sprintf "allowed_paths = [%S]" value))
    with
    | Ok _ -> failf "allowed_paths entry %S must be rejected" value
    | Error errors ->
      let rendered = render_errors errors in
      check bool "names the entry" true (contains "allowed_paths[0]" rendered);
      check bool ("names why " ^ value) true (contains expected rendered)
  in
  reject "app" "absolute";
  reject "" "absolute";
  reject "/" "filesystem root";
  reject "/app/../etc" "normalized";
  reject "/app/./work" "normalized";
  reject "/app/" "normalized";
  reject "//app" "normalized";
  (* The fixture's remote_root is /srv/masc/playground: a root equal to it or
     above it would let every keeper on the endpoint name the others' areas. *)
  reject "/srv/masc/playground" "remote_root";
  reject "/srv/masc" "remote_root";
  reject "/srv" "remote_root";
  (match
     parse_cfg (endpoint_toml "dev" {|allowed_paths = ["/srv/masc/playground2"]|})
   with
   | Error errors -> fail (render_errors errors)
   | Ok _ -> ());
  match parse_cfg (endpoint_toml "dev" "allowed_paths = \"/app\"") with
  | Ok _ -> fail "a bare string is not an array of roots"
  | Error errors ->
    check bool "names the key" true (contains "allowed_paths" (render_errors errors))

let test_absent_section_is_empty_registry () =
  match parse_cfg "" with
  | Error errors -> fail (render_errors errors)
  | Ok cfg ->
    check int "no endpoints" 0 (List.length cfg.Runtime_schema.exec_ssh_endpoints)

let test_workspace_pool () =
  let pool name =
    endpoint_toml ~remote_root:"/masc-work" name
      {|workspace_pool = "firecracker"
default_for_new_keepers = true|}
  in
  let selected toml =
    match parse_cfg toml with
    | Error errors -> fail (render_errors errors)
    | Ok config ->
      (match Exec_ssh_endpoint.creation_default config.Runtime_schema.exec_ssh_endpoints with
       | Ok (Some endpoint) -> endpoint
       | Ok None -> fail "no pool selected"
       | Error error -> fail error)
  in
  let first = selected (endpoint_toml "other" "" ^ pool "vm") in
  check string "pool name" "vm" first.name;
  let internet (endpoint : Exec_ssh_endpoint.t) =
    match endpoint.channel with
    | Firecracker_pool { internet; _ } -> internet
    | Shell -> fail "not a pool"
  in
  check bool "a pool that says nothing keeps its VMs closed" false (internet first);
  let opened = selected (pool "vm" ^ "\ninternet = true\n") in
  check bool "a pool opens its VMs only when declared" true (internet opened);
  let guest_start (endpoint : Exec_ssh_endpoint.t) =
    match endpoint.channel with
    | Firecracker_pool { guest_start_timeout_sec; _ } -> guest_start_timeout_sec
    | Shell -> fail "not a pool"
  in
  check int "a pool that says nothing has the default time to boot"
    Exec_ssh_endpoint.default_guest_start_timeout_sec (guest_start first);
  let patient = selected (pool "vm" ^ "\nguest_start_timeout_sec = 300\n") in
  check int "a pool has the time it declares" 300 (guest_start patient);
  List.iter (fun endpoint ->
    let decoded = selected (Exec_ssh_endpoint.to_toml endpoint) in
    check bool "pool roundtrip" true (Exec_ssh_endpoint.equal endpoint decoded))
    [ first; opened; patient ];
  List.iter (fun toml ->
    match parse_cfg toml with
    | Error _ -> ()
    | Ok _ -> fail "invalid pool was accepted")
    [ pool "one" ^ pool "two"
    ; endpoint_toml "shell" "default_for_new_keepers = true"
    ; endpoint_toml "shell" "internet = true"
    ; endpoint_toml "shell" "guest_start_timeout_sec = 30"
    ; pool "vm" ^ "\nguest_start_timeout_sec = 0\n"
    ; pool "vm" ^ "\ninternet = \"yes\"\n"
    ; endpoint_toml "bad-root" {|workspace_pool = "firecracker"|}
    ; pool "vm" ^ "\nprivate_home = true\n"
    ; pool "vm" ^ "\nenv_allowlist = [\"TOKEN\"]\n"
    ; pool "vm" ^ "\nallowed_paths = [\"/srv\"]\n"
    ]
;;

let () =
  run "exec ssh endpoints"
    [ ( "parse"
      , [ test_case "minimal endpoint + defaults" `Quick test_parse_minimal_endpoint
        ; test_case "explicit overrides" `Quick test_explicit_overrides
        ; test_case "unique default pool and its constraints" `Quick test_workspace_pool
        ; test_case "absent section" `Quick test_absent_section_is_empty_registry
        ] )
    ; ( "roundtrip"
      , [ test_case "full-field roundtrip" `Quick test_roundtrip_full_fields
        ; test_case "tenant roundtrip and sibling rejection" `Quick test_tenant_roundtrip
        ; test_case "spec defaults roundtrip" `Quick test_roundtrip_defaults
        ; test_case "private_home is declared or false" `Quick
            test_private_home_is_declared_or_false
        ; test_case "note is read beside the endpoint" `Quick
            test_note_is_read_beside_the_endpoint
        ; test_case "no stray name field" `Quick test_roundtrip_no_stray_name_field
        ]
      )
    ; ( "fail-closed"
      , [ test_case "unknown key rejected" `Quick test_unknown_key_rejected
        ; test_case "missing required rejected" `Quick test_missing_required_rejected
        ; test_case "endpoint name validation" `Quick test_endpoint_name_validation
        ; test_case "stray exec key rejected" `Quick test_stray_exec_key_rejected
        ; test_case "scalar endpoint rejected" `Quick test_scalar_endpoint_rejected
        ; test_case "duplicate table rejected" `Quick
            test_duplicate_endpoint_table_rejected
        ; test_case "padded host rejected" `Quick test_padded_host_rejected
        ; test_case "destination option injection rejected" `Quick
            test_destination_option_injection_rejected
        ; test_case "relative remote_root rejected" `Quick
            test_relative_remote_root_rejected
        ; test_case "ambiguous playgrounds fail with or without a tenant" `Quick
            test_remote_root_components
        ; test_case "port bounds" `Quick test_port_bounds
        ; test_case "allowed_paths parse" `Quick test_allowed_paths_parse
        ; test_case "tenant allowed_paths overlap with trailing slashes" `Quick
            test_tenant_allowed_paths_with_trailing_slashes
        ] )
    ]
