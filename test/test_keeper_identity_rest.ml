(* keeper_identity_rest: the REST reads a service's declaration offers, sent
    with a key out of the Keeper's own secrets (RFC
    a-keeper-reads-a-services-rest-api-with-a-key-of-its-own, sections 2.2
    to 2.5 and 2.8).

    Every claim runs against real files under a temp base path and a
    recorded transport. Nothing reaches a network: the declared base address
    is a closed port of this machine, so a call that wrongly went past the
    recorded transport would leave nothing but a refused connection. *)

module Declarations = Keeper_oauth_declarations
module Execution = Masc.Keeper_tool_execution
module Http = Masc_http_client
module Pool = Http.Pool
module Projection = Masc.Keeper_secret_projection
module Rest = Masc.Keeper_identity_rest
module Switch = Masc.Keeper_identity_switch

let check = Alcotest.check
let str = Alcotest.string
let bool = Alcotest.bool
let int = Alcotest.int

let keeper = "rest-fixture"

(* Far above any answer here but the ones that name their own ceiling. *)
let inline_ceiling_bytes = 65_536

(* A made-up key, long enough for the Keeper's redaction to hold on to. *)
let key = "the-keepers-own-key-0123456789"
let own_value = "the-keepers-own-value-0123456789"
let another_secret = "another-secret-value-0123456789"
let scrubbed = "[REDACTED]"

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  n = 0 || scan 0
;;

let absent ~needle haystack = not (contains ~needle haystack)

let rec remove_tree path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then (mkdir_p (Filename.dirname dir); Unix.mkdir dir 0o700)
;;

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel content)
;;

(* A service that declares REST reads. Its base address is a closed port of
   this machine. The key goes in the default header, [Authorization], and
   [read] takes a path argument; [whoami] takes none. [whoami] is the lines
   its table has beside those. *)
let declaration ?(rest = []) ?(token_env = "ACME_API_KEY") ?(whoami = []) () =
  String.concat "\n"
    ( [ {|id = "acme"|}
      ; {|label = "Acme"|}
      ; {|mcp_url = "https://mcp.acme.test/mcp"|}
      ; {|access_token_env = "ACME_ACCESS_TOKEN"|}
      ; {|expires_at_env = "ACME_ACCESS_TOKEN_EXPIRES_AT"|}
      ; {|refresh_token_file = "/home/keeper/.acme/refresh_token"|}
      ; {|renew_before_sec = 600|}
      ; "[rest]"
      ; {|base_url = "https://127.0.0.1:9"|}
      ; Printf.sprintf {|token_env = "%s"|} token_env
      ]
    @ rest
    @ [ "[[rest.reads]]"
      ; {|name = "list_things"|}
      ; {|description = "The things of one account."|}
      ; {|path = "/v2/accounts/{account_id}/things"|}
      ; "[[rest.reads.params]]"
      ; {|name = "account_id"|}
      ; {|in = "path"|}
      ; {|description = "The account's numeric ID."|}
      ; "[[rest.reads]]"
      ; {|name = "whoami"|}
      ; {|description = "Who the key's owner is."|}
      ; {|path = "/v1/me"|}
      ]
    @ whoami )
;;

(* A service that declares no REST read. *)
let plain id =
  String.concat "\n"
    [ Printf.sprintf {|id = "%s"|} id
    ; {|label = "Plain"|}
    ; {|mcp_url = "https://mcp.plain.test/mcp"|}
    ; {|access_token_env = "PLAIN_ACCESS_TOKEN"|}
    ; {|expires_at_env = "PLAIN_ACCESS_TOKEN_EXPIRES_AT"|}
    ; {|refresh_token_file = "/home/keeper/.plain/refresh_token"|}
    ; {|renew_before_sec = 600|}
    ]
;;

(* A base path with a declarations directory beside it, inside an Eio
   context. The declarations are read from that directory until the call
   returns, and what was set before is put back. A service masc ships with
   REST reads is declared again there without them, so [acme] is the only one
   that has any, and [acme] left out leaves none. *)
let with_declarations ?(acme = true) ?rest ?token_env ?whoami f =
  let base_path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-identity-rest-%d-%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Unix.mkdir base_path 0o700;
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let previous = Declarations.runtime_dirs () in
       Fun.protect
         ~finally:(fun () ->
            match previous with
            | Some dirs -> Declarations.set_runtime_dirs dirs
            | None -> Declarations.clear_runtime_dirs ())
         (fun () ->
            let identity_dir = Filename.concat base_path "identity" in
            let overrides_dir = Filename.concat base_path "identity-overrides" in
            Unix.mkdir identity_dir 0o700;
            Unix.mkdir overrides_dir 0o700;
            Declarations.clear_runtime_dirs ();
            List.iter
              (function
                | Declarations.Declared { Keeper_oauth_provider.id; rest = Some _; _ } ->
                  write_file (Filename.concat identity_dir (id ^ ".toml")) (plain id)
                | Declarations.Declared { Keeper_oauth_provider.rest = None; _ } | Declarations.Unreadable _ -> ())
              (Declarations.all ());
            Declarations.set_runtime_dirs
              { Declarations.identity_dir = Some identity_dir
              ; overrides_dir
              ; client_setup_dir = None
              };
            if acme then
              write_file (Filename.concat identity_dir "acme.toml") (declaration ?rest ?token_env ?whoami ());
            write_file (Filename.concat identity_dir "plain.toml") (plain "plain");
            if acme then
              write_file (Filename.concat identity_dir "broken.toml")
                {|id = "broken"
label = "Broken"
not_a_field = true
|};
            f base_path (Eio.Stdenv.clock env)))
;;

(* The Keeper's file. A docker Keeper names no endpoint; a remote_ssh Keeper
   names one that runtime.toml declares. *)
let seed_keeper ~base_path ?(keeper_name = keeper) ?(profile = "docker") ?remote_endpoint () =
  let endpoint =
    match remote_endpoint with
    | None -> ""
    | Some name -> Printf.sprintf "\nremote_endpoint = \"%s\"" name
  in
  let text =
    Printf.sprintf
      "[keeper]\nactivation_mode = \"manual\"\nsandbox_profile = \"%s\"\ninstructions = \"Test \
       keeper.\"%s"
      profile endpoint
  in
  let image = if String.equal profile "remote_ssh" then "" else "\nsandbox_image = \"base\"" in
  write_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name) (text ^ image)
;;

(* The runtime's endpoint registry: one endpoint, admitting [env_allowlist]. *)
let seed_endpoint ~base_path ~env_allowlist =
  write_file
    (Filename.concat (Filename.concat base_path ".masc/config") "runtime.toml")
    (Exec_ssh_endpoint.to_toml
       Exec_ssh_endpoint.
         { name = "box"
         ; host = "box.invalid"
         ; user = "masc"
         ; port = default_port
         ; identity_file = default_identity_file ~name:"box"
         ; known_hosts_file = default_known_hosts_file ~name:"box"
         ; remote_root = "/srv/masc/playground"
         ; connect_timeout_sec = 1
         ; max_concurrent_sessions = 2
         ; env_allowlist
         ; tenant = None
         ; private_home = false
         ; allowed_paths = []
         })
;;

let set_entry ~base_path ?(keeper_name = keeper) scope ~name ~value =
  match Projection.set_env_entry ~base_path ~keeper_name ~scope ~name ~value with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store an entry: %s" message
;;

let set_key ~base_path scope value = set_entry ~base_path scope ~name:"ACME_API_KEY" ~value

let unset_key ~base_path scope =
  match Projection.delete_env_entry ~base_path ~keeper_name:keeper ~scope ~name:"ACME_API_KEY" with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not remove a key: %s" message
;;

let switch_off ~base_path =
  match
    Switch.set (Masc.Workspace.default_config base_path) ~actor:"rest-test" ~keeper_name:keeper
      ~provider_id:"acme" ~enabled:false
  with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not throw the switch: %s" message
;;

let handle ~base_path ?(keeper_name = keeper) ?transport ?clock
    ?(ceiling = fun () -> inline_ceiling_bytes) args =
  Rest.handle ~config:(Masc.Workspace.default_config base_path) ~keeper_name ?transport ?clock
    ~inline_ceiling_bytes:ceiling ~args ()
;;

(* A call of the tool: a read of one operation, with its arguments when it
   gives any. *)
let read ?(provider = "acme") operation ?(arguments = `Assoc []) () =
  `Assoc
    ([ ("provider", `String provider); ("action", `String "read"); ("operation", `String operation) ]
    @ (match arguments with `Assoc [] -> [] | given -> [ ("arguments", given) ]))
;;

let listing provider = `Assoc [ ("provider", `String provider); ("action", `String "list") ]

(* The service on the wire, recorded: what each request carried, oldest
   first, and the answer the case gave. *)
let recording answer =
  let sent = ref [] in
  let transport ~url ~headers ~timeout_sec =
    sent := (url, headers, timeout_sec) :: !sent;
    answer ()
  in
  transport, sent
;;

let ok ?(headers = []) status body : (Http.response, Http.failure) result =
  Ok { Http.status; headers; body }
;;

let sent_count sent = List.length !sent

(* The one header the last request a case sent, its name and its value: the
   key under the declared name, behind the declared prefix. The record
   holds the newest request first. *)
let sent_header sent =
  match !sent with
  | (_url, [ (name, value) ], _timeout_sec) :: _ -> (name, value)
  | _ -> Alcotest.failf "the last request did not carry exactly one header"
;;

let header = Alcotest.pair str str

let sent_address sent =
  match !sent with
  | (url, _headers, _timeout_sec) :: _ -> url
  | [] -> Alcotest.failf "no request was sent"
;;

let text_of = function
  | Agent_core.Types.Text text -> text
  | _ -> Alcotest.fail "a block that is not text"
;;

let blocks_of execution =
  match execution.Execution.content_blocks with
  | Some blocks -> List.map text_of blocks
  | None -> Alcotest.fail "the execution carried no blocks for the model"
;;

let completed execution =
  (match execution.Execution.disposition with
   | Tool_result.Completed () -> ()
   | Tool_result.Failed class_ ->
       Alcotest.failf "the read failed (%s): %s" (Tool_result.tool_failure_class_to_string class_)
         execution.Execution.raw_output
   | Tool_result.Deferred () -> Alcotest.fail "the read was deferred");
  execution
;;

(* A call that did not answer. Every failure of a read proves no effect. *)
let failed_with ~class_ execution =
  (match execution.Execution.disposition with
   | Tool_result.Failed recorded when recorded = class_ -> ()
   | Tool_result.Failed other ->
       Alcotest.failf "it failed with another class: %s: %s"
         (Tool_result.tool_failure_class_to_string other) execution.Execution.raw_output
   | Tool_result.Completed () | Tool_result.Deferred () -> Alcotest.fail "the call was not refused");
  check bool "a failure of a read proves no effect" true
    (execution.Execution.failure_effect_disposition = Tool_result.Proven_pre_effect);
  execution
;;

(* masc refused it, and nothing of the read reached the service. *)
let refused execution =
  (failed_with ~class_:Tool_result.Policy_rejection execution).Execution.raw_output
;;

(* The request went out, and the service or the way to it did not answer.
   It is recorded under [class_]: a dependency that did not answer when the
   way to the service failed, a runtime failure when the service answered or
   refused the body. *)
let not_answered_as ~class_ execution = (failed_with ~class_ execution).Execution.raw_output

let not_answered execution = not_answered_as ~class_:Tool_result.Runtime_failure execution

let fetch ~base_path sha256 =
  match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256 with
  | Ok (Some bytes) -> bytes
  | Ok None -> Alcotest.fail "nothing is stored at that address"
  | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error)
;;

(* Everything a call stored: what it retained, and the artifact the model was
   pointed to when there was one. *)
let stored ~base_path execution =
  let references =
    execution.Execution.retained_artifacts
    @ (match execution.Execution.model_artifact with Some reference -> [ reference ] | None -> [])
  in
  List.map
    (fun (reference : Tool_output.artifact_ref) -> fetch ~base_path reference.Tool_output.sha256)
    references
;;

(* Whether the same read may answer later, as the handler decides it. *)
let later_of answer =
  match Keeper_rest_answer.outcome_of ~fields:None answer with
  | Keeper_rest_answer.Failed failure -> (Rest.failure_of failure ~shown:None).Rest.later
  | Keeper_rest_answer.Answered _ -> Alcotest.fail "an answer has no failure to classify"
;;

(* ---- admission: nothing is sent ---- *)

let test_the_arguments_are_read_strictly () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, sent = recording (fun () -> ok 200 "{}") in
  let refusal args = refused (handle ~base_path ~transport args) in
  check bool "an argument that would choose an address" true
    (contains ~needle:"takes no url argument"
       (refusal
          (`Assoc
             [ ("provider", `String "acme"); ("action", `String "read"); ("operation", `String "whoami")
             ; ("url", `String "https://elsewhere.test/me")
             ])));
  check bool "an argument given twice" true
    (contains ~needle:"takes each argument once"
       (refusal (`Assoc [ ("provider", `String "acme"); ("provider", `String "acme"); ("action", `String "list") ])));
  check bool "a read with no operation" true
    (contains ~needle:"operation is required with action read"
       (refusal (`Assoc [ ("provider", `String "acme"); ("action", `String "read") ])));
  check bool "a list that carries an operation" true
    (contains ~needle:"action list, which takes neither"
       (refusal (`Assoc [ ("provider", `String "acme"); ("action", `String "list"); ("operation", `String "whoami") ])));
  check bool "arguments that are not an object" true
    (contains ~needle:"arguments must be an object"
       (refusal
          (`Assoc
             [ ("provider", `String "acme"); ("action", `String "read"); ("operation", `String "whoami")
             ; ("arguments", `List [])
             ])));
  check bool "a service that is not named" true
    (contains ~needle:"provider is required" (refusal (`Assoc [ ("action", `String "list") ])));
  check bool "another action" true
    (contains ~needle:"action must be read or list, not \"write\""
       (refusal (`Assoc [ ("provider", `String "acme"); ("action", `String "write") ])));
  check bool "arguments that are not an object at the top" true
    (contains ~needle:"takes an object" (refusal (`List [])));
  check int "nothing was sent for any of them" 0 (sent_count sent)
;;

let test_a_service_that_declares_no_rest_read_is_refused_before_any_request () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, sent = recording (fun () -> ok 200 "{}") in
  let refusal provider = refused (handle ~base_path ~transport (read "whoami" ~provider ())) in
  check bool "a service nobody declared" true
    (contains ~needle:"No service is declared as \"nope\"" (refusal "nope"));
  check bool "a service declared without a [rest] table" true
    (contains ~needle:"No REST read is declared for plain" (refusal "plain"));
  check bool "a declaration that does not read" true
    (contains ~needle:"The declaration of broken cannot be read" (refusal "broken"));
  check bool "and the refusal names what this Keeper can read" true
    (contains ~needle:"Services this Keeper can read over REST: acme." (refusal "nope"));
  check int "nothing was sent" 0 (sent_count sent)
;;

(* What a refusal names depends on what is declared and on the switch
   store. *)
let test_the_refusal_names_what_can_be_read () =
  let transport, _sent = recording (fun () -> ok 200 "{}") in
  with_declarations ~acme:false @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  check str "no service declares REST reads"
    "No service is declared as \"acme\". No service declares REST reads."
    (refused (handle ~base_path ~transport (read "whoami" ())));
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  write_file (Switch.path ~base_path) "{ this is not json";
  check str "a switch store that does not read leaves the declaring services named"
    "No service is declared as \"nope\". Services that declare REST reads: acme."
    (refused (handle ~base_path ~transport (read "whoami" ~provider:"nope" ())));
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  switch_off ~base_path;
  check str "every declaring service switched off"
    "No service is declared as \"nope\". Every service that declares REST reads is switched off \
     for this Keeper."
    (refused (handle ~base_path ~transport (read "whoami" ~provider:"nope" ())))
;;

let test_a_switched_off_service_is_not_read () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  switch_off ~base_path;
  let transport, sent = recording (fun () -> ok 200 "{}") in
  check str "a read" "An operator switched acme off for this Keeper"
    (refused (handle ~base_path ~transport (read "whoami" ())));
  check str "a listing too" "An operator switched acme off for this Keeper"
    (refused (handle ~base_path ~transport (listing "acme")));
  check int "nothing was sent" 0 (sent_count sent)
;;

let test_a_switch_store_that_does_not_read_refuses_the_read () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  write_file (Switch.path ~base_path) "{ this is not json";
  let transport, sent = recording (fun () -> ok 200 "{}") in
  check bool "the read is refused, and the refusal says why" true
    (contains ~needle:"acme cannot be read now: identity switch store read failed"
       (refused (handle ~base_path ~transport (read "whoami" ()))));
  check int "nothing was sent" 0 (sent_count sent)
;;

let test_a_read_without_a_key_is_refused_and_names_the_entry () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  let transport, sent = recording (fun () -> ok 200 "{}") in
  check str "a docker Keeper holds no key"
    "This Keeper's commands do not receive ACME_API_KEY, so set `ACME_API_KEY` in this Keeper's \
     own secrets."
    (refused (handle ~base_path ~transport (read "whoami" ())));
  set_key ~base_path Projection.Keeper_secret "";
  check str "a key that is set but empty"
    "ACME_API_KEY is set in this Keeper's secrets but is empty: put the key there."
    (refused (handle ~base_path ~transport (read "whoami" ())));
  unset_key ~base_path Projection.Keeper_secret;
  seed_keeper ~base_path ~profile:"remote_ssh" ~remote_endpoint:"box" ();
  seed_endpoint ~base_path ~env_allowlist:[];
  check str "a remote_ssh Keeper is told where a shared entry has to be listed"
    "This Keeper's commands do not receive ACME_API_KEY, so set `ACME_API_KEY` in this Keeper's \
     own secrets. On a remote_ssh Keeper a shared entry reaches the commands only when the \
     endpoint's env_allowlist lists the name."
    (refused (handle ~base_path ~transport (read "whoami" ())));
  check int "nothing was sent" 0 (sent_count sent)
;;

let test_a_secret_store_that_does_not_read_refuses_the_read () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  (* [env] must be a directory of one file per name. *)
  write_file
    (Filename.concat (Projection.secret_root ~base_path ~keeper_name:keeper) "env")
    "NOT_A_DIRECTORY=1\n";
  let transport, sent = recording (fun () -> ok 200 "{}") in
  check bool "the refusal names the entry and the store" true
    (contains ~needle:"This Keeper's secrets cannot be read, so ACME_API_KEY cannot be read: "
       (refused (handle ~base_path ~transport (read "whoami" ()))));
  check int "nothing was sent" 0 (sent_count sent)
;;

(* The key is read last. Every check that can refuse the call comes first,
   and the read has to have a way to the service. The secret store is not
   read for a call that is refused for another reason, and a secret is read
   only when a request is about to be sent. The store is made unreadable
   here, so that a read of it shows. *)
let test_the_key_is_read_only_when_a_request_would_be_sent () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  (* [env] must be a directory of one file per name. *)
  write_file
    (Filename.concat (Projection.secret_root ~base_path ~keeper_name:keeper) "env")
    "NOT_A_DIRECTORY=1\n";
  let transport, sent = recording (fun () -> ok 200 "{}") in
  check str "a wrong operation is named, and the store is not read for it"
    "The service declares no read named \"delete_everything\"; its reads are: list_things, whoami"
    (refused (handle ~base_path ~transport (read "delete_everything" ())));
  check str "an argument that does not fit is named, and the store is not read for it either"
    "the read whoami takes no argument depth; it takes none"
    (refused
       (handle ~base_path ~transport
          (read "whoami" ~arguments:(`Assoc [ ("depth", `String "2") ]) ())));
  check str "with no way to the service the clock is named, and the store is not read"
    "this process has no clock to bound the read with; nothing was sent"
    (refused (handle ~base_path (read "whoami" ())));
  check bool "with a way to the service the store is read, and its refusal names the entry" true
    (contains ~needle:"This Keeper's secrets cannot be read, so ACME_API_KEY cannot be read: "
       (refused (handle ~base_path ~transport (read "whoami" ()))));
  check int "nothing was sent for any of them" 0 (sent_count sent)
;;

(* The secret store admits a value with any control character but CR, LF
   and NUL. A header line cannot carry one, so such a key is refused
   before anything is sent, and the refusal names the entry. *)
let test_a_key_that_holds_a_control_character_is_refused () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  let transport, sent = recording (fun () -> ok 200 "{}") in
  List.iter
    (fun value ->
       set_key ~base_path Projection.Keeper_secret value;
       check str "the refusal names the entry"
         "ACME_API_KEY holds a control character, which cannot travel in an HTTP header. Put the \
          key in this Keeper's secrets without one."
         (refused (handle ~base_path ~transport (read "whoami" ())));
       check int "nothing was sent" 0 (sent_count sent))
    [ key ^ "\t"; key ^ "\001"; "\127" ^ key ]
;;

let test_an_undeclared_read_or_arguments_that_do_not_fit_are_refused_before_any_request () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, sent = recording (fun () -> ok 200 "{}") in
  let refusal operation arguments =
    refused (handle ~base_path ~transport (read operation ~arguments ()))
  in
  check str "a read the service does not declare"
    "The service declares no read named \"delete_everything\"; its reads are: list_things, whoami"
    (refusal "delete_everything" (`Assoc []));
  check str "an argument the read does not take" "the read whoami takes no argument depth; it takes none"
    (refusal "whoami" (`Assoc [ ("depth", `String "2") ]));
  check str "a required argument that is not given" "the argument account_id is required; it takes account_id"
    (refusal "list_things" (`Assoc []));
  check str "a path argument that is .." "the path argument account_id must not be . or .."
    (refusal "list_things" (`Assoc [ ("account_id", `String "..") ]));
  check str "a path argument that is empty" "the path argument account_id must not be empty"
    (refusal "list_things" (`Assoc [ ("account_id", `String "") ]));
  check str "a value that is not a string" "the argument account_id must be a string"
    (refusal "list_things" (`Assoc [ ("account_id", `Int 7) ]));
  check str "an argument given twice" "the argument account_id is given twice"
    (refusal "list_things" (`Assoc [ ("account_id", `String "1"); ("account_id", `String "2") ]));
  check int "nothing was sent" 0 (sent_count sent)
;;

(* ---- the read ---- *)

let test_a_read_reaches_the_declared_address_with_the_key_in_its_header () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, sent =
    recording (fun () -> ok ~headers:[ ("Content-Type", "application/json") ] 200 {|{"id":"1234"}|})
  in
  let execution =
    completed
      (handle ~base_path ~transport
         (read "list_things" ~arguments:(`Assoc [ ("account_id", `String "12+34") ]) ()))
  in
  (* A slash in a path argument is refused, so the value holds a plus, which
     must reach the service escaped. *)
  check str "the address is the declaration's, with the argument encoded into its place"
    "https://127.0.0.1:9/v2/accounts/12%2B34/things" (sent_address sent);
  check header "one header: the key, under the declared name" ("Authorization", "Bearer " ^ key)
    (sent_header sent);
  check bool "the timeout is the attached services'" true
    (match List.rev !sent with
     | [ (_url, _headers, timeout_sec) ] ->
         Float.equal timeout_sec (Env_config_runtime.Keeper_oauth.request_timeout_sec.read ())
     | _ -> false);
  check (Alcotest.list str) "the model reads the body" [ {|{"id":"1234"}|} ] (blocks_of execution);
  check bool "and a person does too" true
    (contains ~needle:{|{"id":"1234"}|} execution.Execution.raw_output)
;;

let test_the_header_is_the_one_the_declaration_names () =
  with_declarations ~rest:[ {|token_header = "X-Acme-Token"|} ] @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, sent = recording (fun () -> ok 200 "{}") in
  ignore (completed (handle ~base_path ~transport (read "whoami" ())));
  check header "the declared header, by its name and with no prefix" ("X-Acme-Token", key)
    (sent_header sent)
;;

let json_testable =
  Alcotest.testable
    (fun formatter value -> Format.fprintf formatter "%s" (Yojson.Safe.to_string value))
    Yojson.Safe.equal
;;

let test_a_listing_names_the_reads_and_sends_nothing () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  let transport, sent = recording (fun () -> ok 200 "{}") in
  let execution = completed (handle ~base_path ~transport (listing "acme")) in
  check int "nothing was sent, and no key was needed" 0 (sent_count sent);
  check json_testable "every read with its description, its path and its arguments"
    (`List
       [ `Assoc
           [ ("name", `String "list_things")
           ; ("description", `String "The things of one account.")
           ; ("path", `String "/v2/accounts/{account_id}/things")
           ; ("params",
              `List
                [ `Assoc
                    [ ("name", `String "account_id"); ("in", `String "path"); ("required", `Bool true)
                    ; ("description", `String "The account's numeric ID.")
                    ] ])
           ]
       ; `Assoc
           [ ("name", `String "whoami")
           ; ("description", `String "Who the key's owner is.")
           ; ("path", `String "/v1/me")
           ; ("params", `List [])
           ]
       ])
    (Yojson.Safe.from_string (List.hd (blocks_of execution)));
  check bool "the base address is not told" false
    (contains ~needle:"127.0.0.1" execution.Execution.raw_output)
;;

(* A read that declares the fields of its answer: what it did not declare is
   neither shown nor stored, the original of a long answer included, and a
   listing says which fields come back. *)
let test_only_the_declared_fields_of_an_answer_reach_the_model_and_the_store () =
  with_declarations ~whoami:[ {|fields = ["files", "name"]|} ] @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let image = "https://images.test/preview" and person = "A Person" in
  let body files =
    Yojson.Safe.to_string
      (`Assoc
        [ ( "files",
            `List
              (List.init files (fun index ->
                 `Assoc
                   [ ("name", `String (Printf.sprintf "file %d" index)); ("thumbnail_url", `String image) ])) )
        ; ("creator", `Assoc [ ("name", `String person) ])
        ])
  in
  let nothing_else text = absent ~needle:image text && absent ~needle:person text in
  let answered ?ceiling files =
    let transport, _sent = recording (fun () -> ok 200 (body files)) in
    completed (handle ~base_path ~transport ?ceiling (read "whoami" ()))
  in
  check (Alcotest.list str) "the declared fields alone" [ {|{"files":[{"name":"file 0"}]}|} ]
    (blocks_of (answered 1));
  let long = answered ~ceiling:(fun () -> 1_024) 200 in
  let kept = stored ~base_path long in
  check bool "a long answer is stored" true (kept <> []);
  check bool "and holds nothing else either" true
    (List.for_all nothing_else (kept @ blocks_of long @ [ long.Execution.raw_output ]));
  let transport, _sent = recording (fun () -> ok 200 "{}") in
  let listed = String.concat "" (blocks_of (completed (handle ~base_path ~transport (listing "acme")))) in
  check bool "a listing says which fields come back" true (contains ~needle:{|"fields":["files","name"]|} listed)
;;

(* ---- the key ---- *)

(* What this Keeper's commands receive decides what the read may use: a
   shared key reaches a docker Keeper's container, reaches a remote_ssh
   Keeper only through its endpoint's allowlist, and reaches a micro_vm
   guest never. The Keeper's own key is the Keeper's on every runtime. *)
let test_the_key_is_the_one_this_keepers_commands_receive () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  let transport, sent = recording (fun () -> ok 200 "{}") in
  set_key ~base_path Projection.Shared_secret key;
  ignore (completed (handle ~base_path ~transport (read "whoami" ())));
  check header "a docker Keeper reads with a shared key" ("Authorization", "Bearer " ^ key)
    (sent_header sent);
  set_key ~base_path Projection.Keeper_secret own_value;
  ignore (completed (handle ~base_path ~transport (read "whoami" ())));
  check header "the Keeper's own entry is read before the shared one" ("Authorization", "Bearer " ^ own_value)
    (sent_header sent);
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ~profile:"remote_ssh" ~remote_endpoint:"box" ();
  seed_endpoint ~base_path ~env_allowlist:[ "TERM" ];
  set_key ~base_path Projection.Shared_secret key;
  let transport, sent = recording (fun () -> ok 200 "{}") in
  let refusal_with_shared_entry = refused (handle ~base_path ~transport (read "whoami" ())) in
  check str "a shared key the endpoint does not list is refused, and the refusal says what to do"
    "This Keeper's commands do not receive ACME_API_KEY, so set `ACME_API_KEY` in this Keeper's \
     own secrets. On a remote_ssh Keeper a shared entry reaches the commands only when the \
     endpoint's env_allowlist lists the name."
    refusal_with_shared_entry;
  (* The same words when the store holds no entry at all. A refusal tells
     this Keeper nothing about what the shared store holds or about what the
     endpoint's allowlist lacks. *)
  unset_key ~base_path Projection.Shared_secret;
  check str "the same words whether the shared store holds the entry or not"
    refusal_with_shared_entry (refused (handle ~base_path ~transport (read "whoami" ())));
  check bool "nothing of the shared store or of the allowlist" true
    (absent ~needle:"shared secrets" refusal_with_shared_entry
    && absent ~needle:"does not list" refusal_with_shared_entry);
  set_key ~base_path Projection.Shared_secret key;
  check int "nothing was sent" 0 (sent_count sent);
  set_key ~base_path Projection.Keeper_secret own_value;
  ignore (completed (handle ~base_path ~transport (read "whoami" ())));
  check header "the Keeper's own key is read on a remote_ssh Keeper whose endpoint does not list the name"
    ("Authorization", "Bearer " ^ own_value) (sent_header sent);
  unset_key ~base_path Projection.Keeper_secret;
  seed_endpoint ~base_path ~env_allowlist:[ "ACME_API_KEY" ];
  ignore (completed (handle ~base_path ~transport (read "whoami" ())));
  check header "a shared key is read once the endpoint lists the name" ("Authorization", "Bearer " ^ key)
    (sent_header sent);
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ~profile:"microvm" ();
  set_key ~base_path Projection.Shared_secret key;
  let transport, sent = recording (fun () -> ok 200 "{}") in
  check str "a shared key is refused for a micro_vm Keeper"
    "This Keeper's commands do not receive ACME_API_KEY, so set `ACME_API_KEY` in this Keeper's \
     own secrets."
    (refused (handle ~base_path ~transport (read "whoami" ())));
  check int "nothing was sent" 0 (sent_count sent);
  set_key ~base_path Projection.Keeper_secret own_value;
  ignore (completed (handle ~base_path ~transport (read "whoami" ())));
  check header "its own key is still the Keeper's" ("Authorization", "Bearer " ^ own_value) (sent_header sent)
;;

(* A shared store that does not read stops only a Keeper that reads with its
   entry. The Keeper's own key is read all the same, and a Keeper whose
   commands do not receive the name is refused with the words it gets when
   the store reads, so the error of the store tells it nothing. *)
let test_a_shared_store_that_does_not_read_stops_only_a_keeper_that_reads_with_it () =
  let break_shared_store ~base_path =
    (* [env] must be a directory of one file per name. *)
    write_file
      (Filename.concat (Projection.secret_root ~base_path ~keeper_name:Projection.shared_scope_dirname) "env")
      "NOT_A_DIRECTORY=1\n"
  in
  let transport, sent = recording (fun () -> ok 200 "{}") in
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ~profile:"microvm" ();
  let refusal () = refused (handle ~base_path ~transport (read "whoami" ())) in
  let refusal_of_a_store_that_reads = refusal () in
  break_shared_store ~base_path;
  check str "the same words for a Keeper whose commands do not receive the name"
    refusal_of_a_store_that_reads (refusal ());
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  break_shared_store ~base_path;
  check bool "a docker Keeper is told its secrets cannot be read" true
    (contains ~needle:"This Keeper's secrets cannot be read, so ACME_API_KEY cannot be read: "
       (refused (handle ~base_path ~transport (read "whoami" ()))));
  check int "nothing was sent" 0 (sent_count sent);
  set_key ~base_path Projection.Keeper_secret own_value;
  ignore (completed (handle ~base_path ~transport (read "whoami" ())));
  check header "its own key is read all the same" ("Authorization", "Bearer " ^ own_value) (sent_header sent)
;;

let test_no_keeper_reads_with_a_name_the_login_or_the_wire_owns () =
  let transport, sent = recording (fun () -> ok 200 "{}") in
  with_declarations ~token_env:"GITHUB_TOKEN" @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_entry ~base_path Projection.Keeper_secret ~name:"GITHUB_TOKEN" ~value:key;
  check bool "a GitHub token name" true
    (contains ~needle:"GITHUB_TOKEN is a GitHub token name"
       (refused (handle ~base_path ~transport (read "whoami" ()))));
  check int "nothing was sent" 0 (sent_count sent);
  with_declarations ~token_env:"LD_PRELOAD" @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_entry ~base_path Projection.Keeper_secret ~name:"LD_PRELOAD" ~value:key;
  check bool "a name the wire refuses" true
    (contains ~needle:"LD_PRELOAD is a name the remote wire refuses"
       (refused (handle ~base_path ~transport (read "whoami" ()))));
  check int "nothing was sent" 0 (sent_count sent)
;;

(* ---- the request ---- *)

let test_the_production_transport_sends_one_get_with_the_key_in_its_header () =
  with_declarations @@ fun _base_path clock ->
  let seen = ref [] in
  let request ?clock:_clock ?timeout_sec ?max_body_bytes ?resolved_addresses ?path_encoding ~method_ ~url
      ~headers ?body () =
    ignore (resolved_addresses, body);
    seen := (path_encoding, method_, url, headers, max_body_bytes, timeout_sec) :: !seen;
    Ok { Http.status = 204; headers = []; body = "" }
  in
  let transport = Rest.production ~clock ~request () in
  (match transport ~url:"https://127.0.0.1:9/v1/me" ~headers:[ ("Authorization", "Bearer x") ] ~timeout_sec:3.0 with
   | Ok response -> check int "the typed result of the request function comes back" 204 response.Http.status
   | Error _ -> Alcotest.fail "the recorded request did not answer");
  match !seen with
  | [ (path_encoding, method_, url, headers, max_body_bytes, timeout_sec) ] ->
      check bool "path_encoding is Unreserved, so an argument's %2B stays escaped" true
        (path_encoding = Some `Unreserved);
      check bool "one GET" true (method_ = `GET);
      check str "the address it was given" "https://127.0.0.1:9/v1/me" url;
      check (Alcotest.list (Alcotest.pair str str)) "the headers it was given" [ ("Authorization", "Bearer x") ] headers;
      check bool "the body is bounded by what a reader can open" true
        (max_body_bytes = Some Tool_blob_store.max_served_bytes);
      check bool "the timeout it was given" true (timeout_sec = Some 3.0)
  | _ -> Alcotest.failf "%d requests, not one" (List.length !seen)
;;

(* That the pooled client follows no redirect, so the key in a header is
   not sent on to another host, is read from the pool's own configuration
   by test_pool_client_config. *)

let test_a_process_without_a_clock_makes_no_request () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  check str "the refusal" "this process has no clock to bound the read with; nothing was sent"
    (refused (handle ~base_path (read "whoami" ())))
;;

(* ---- the answer ---- *)

let test_nothing_of_the_key_or_of_another_secret_reaches_the_model_or_the_store () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  set_entry ~base_path Projection.Keeper_secret ~name:"ANOTHER_SECRET" ~value:another_secret;
  (* The service repeats the key it was sent twice and another secret of
     this Keeper. *)
  let transport, _sent =
    recording (fun () ->
        ok ~headers:[ ("Content-Type", "application/json") ] 200
          (Printf.sprintf {|{"echo":"%s","again":"%s","other":"%s"}|} key key another_secret))
  in
  let execution = completed (handle ~base_path ~transport (read "whoami" ())) in
  let clean = Printf.sprintf {|{"echo":"%s","again":"%s","other":"%s"}|} scrubbed scrubbed scrubbed in
  check (Alcotest.list str) "the model's text" [ clean ] (blocks_of execution);
  check bool "what a person reads" true (contains ~needle:clean execution.Execution.raw_output);
  let kept = stored ~base_path execution in
  check bool "the answer was kept" true (List.length kept >= 1);
  List.iteri
    (fun index bytes ->
       check bool (Printf.sprintf "stored %d holds neither the key nor the other secret" index) true
         (absent ~needle:key bytes && absent ~needle:another_secret bytes))
    kept
;;

(* The order of the two redactions. A longer secret of this Keeper that
   holds the key has to go whole. With the key scrubbed first, the longer
   secret is split, and its start stays for the model to read. So the
   Keeper's other secrets are redacted first and the key second. *)
let test_a_secret_of_the_keeper_that_holds_the_key_goes_whole () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let longer = "sk-start-" ^ key in
  set_entry ~base_path Projection.Keeper_secret ~name:"LONGER_SECRET" ~value:longer;
  let transport, _sent =
    recording
      (fun () ->
         ok ~headers:[ ("Content-Type", "text/plain") ] 200
           (Printf.sprintf "%s and again %s" longer key))
  in
  let execution = completed (handle ~base_path ~transport (read "whoami" ())) in
  check (Alcotest.list str) "the model's text" [ "[REDACTED] and again [REDACTED]" ]
    (blocks_of execution);
  check bool "neither the start of the longer secret nor the key is in what a person reads" true
    (absent ~needle:"sk-start-" execution.Execution.raw_output
    && absent ~needle:key execution.Execution.raw_output);
  List.iteri
    (fun index bytes ->
       check bool (Printf.sprintf "stored %d holds neither" index) true
         (absent ~needle:"sk-start-" bytes && absent ~needle:key bytes))
    (stored ~base_path execution)
;;

let test_a_long_answer_is_stored_and_its_beginning_is_given_to_the_model () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  (* The key is repeated near the start, inside the head the model is
     given, and far inside the stored answer. *)
  let lines =
    List.init 2_000 (fun line ->
        if line = 5 || line = 1_000 then "the key is " ^ key else Printf.sprintf "%04d 한 줄" line)
  in
  let transport, _sent = recording (fun () -> ok 200 (String.concat "\n" lines)) in
  let execution =
    completed (handle ~base_path ~transport ~ceiling:(fun () -> 256) (read "whoami" ()))
  in
  let marker = execution.Execution.raw_output in
  let sha256 =
    match Tool_output.decode_from_agent_core marker with
    | Tool_output.Decoded reference -> reference.Tool_output.sha256
    | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
        Alcotest.failf "the person's text is no marker: %S" (String.sub marker 0 80)
  in
  let whole = fetch ~base_path sha256 in
  check bool "the stored answer is the whole redacted body" true
    (contains ~needle:("the key is " ^ scrubbed) whole);
  check bool "and holds no key" true (absent ~needle:key whole);
  (match blocks_of execution with
   | [ beginning; stored_marker ] ->
       check bool "the model's second block is the marker" true (String.equal marker stored_marker);
       check bool "its first is the beginning of the stored text" true
         (String.starts_with ~prefix:beginning whole);
       check bool "no more than 4,096 bytes of it" true (String.length beginning <= 4_096);
       check bool "the beginning holds the key scrubbed, and no key" true
         (contains ~needle:("the key is " ^ scrubbed) beginning && absent ~needle:key beginning)
   | _ -> Alcotest.fail "the model was not given a beginning and a marker");
  check bool "what a person reads holds no key" true (absent ~needle:key execution.Execution.raw_output)
;;

(* The Keeper's redaction holds no value shorter than eight bytes. A key
   that short is still scrubbed from the answer: the scrub is the key's own
   and does not rest on what the redaction happens to hold. *)
let test_a_key_the_redaction_does_not_hold_is_still_scrubbed () =
  with_declarations ~token_env:"SHORT_KEY" @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_entry ~base_path Projection.Keeper_secret ~name:"SHORT_KEY" ~value:"k3y";
  let transport, _sent = recording (fun () -> ok 200 {|{"echo":"k3y","tail":"k3y"}|}) in
  let execution = completed (handle ~base_path ~transport (read "whoami" ())) in
  check (Alcotest.list str) "the model's text" [ {|{"echo":"[REDACTED]","tail":"[REDACTED]"}|} ]
    (blocks_of execution);
  List.iteri
    (fun index bytes ->
       check bool (Printf.sprintf "stored %d holds no key" index) true (absent ~needle:"k3y" bytes))
    (stored ~base_path execution)
;;

let test_bytes_that_are_not_text_are_kept_as_an_artifact_and_read_by_address () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let magic = "\x89PNG\r\n\x1a\n" in
  let transport, _sent =
    recording (fun () -> ok ~headers:[ ("Content-Type", "application/octet-stream") ] 200 (magic ^ key ^ "\000\255\254"))
  in
  let execution = completed (handle ~base_path ~transport (read "whoami" ())) in
  let blocks = blocks_of execution in
  check bool "the model is pointed to an address of the read's answer" true
    (List.exists (fun block -> contains ~needle:"[masc:blob sha256=" block && contains ~needle:"whoami" block) blocks);
  check bool "and is given no bytes of it" true
    (List.for_all (fun block -> absent ~needle:key block && absent ~needle:magic block) blocks);
  let kept = stored ~base_path execution in
  check bool "the scrubbed bytes are kept" true (List.mem (magic ^ scrubbed ^ "\000\255\254") kept);
  List.iteri
    (fun index bytes -> check bool (Printf.sprintf "stored %d holds no key" index) true (absent ~needle:key bytes))
    kept;
  (* The blocks name where the bytes came from. The answer travelled over
     REST and is no MCP resource, which is what the projection calls a
     resource block unless the producer names itself. *)
  check str "the resource's description names a REST read"
    {|REST read resource reference: {"uri":"whoami","mimeType":"application/octet-stream"}|}
    (List.hd blocks);
  check bool "the block that gives the address of the kept bytes names it too" true
    (List.exists
       (fun block ->
          String.starts_with ~prefix:"REST read resource whoami (application/octet-stream):\n[masc:blob sha256=" block)
       blocks);
  check bool "no block calls the answer MCP's" true
    (List.for_all (fun block -> absent ~needle:"MCP" block) blocks);
  (* A type the projection reads as media is named the same way. *)
  let transport, _sent = recording (fun () -> ok ~headers:[ ("Content-Type", "image/png") ] 200 (magic ^ key)) in
  let blocks = blocks_of (completed (handle ~base_path ~transport (read "whoami" ()))) in
  check str "the media's description names a REST read"
    {|REST read resource reference: {"uri":"whoami","mimeType":"image/png"}|}
    (List.hd blocks);
  check bool "the block that gives the address of the kept media names it too" true
    (List.exists (fun block -> String.starts_with ~prefix:"REST read media (image/png):\n[masc:blob sha256=" block) blocks);
  check bool "and no block calls the answer MCP's" true
    (List.for_all (fun block -> absent ~needle:"MCP" block) blocks)
;;

(* The service's Content-Type reaches the model, a person and the store as
   the type and subtype alone. What it wrote in the parameters goes nowhere,
   and a service may write anything there. *)
let test_a_byte_answer_s_content_type_reaches_the_model_as_its_type_and_subtype_alone () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, _sent =
    recording
      (fun () ->
         ok ~headers:[ ("Content-Type", Printf.sprintf {|application/octet-stream; name="%s"|} key) ] 200 "bytes")
  in
  let execution = completed (handle ~base_path ~transport (read "whoami" ())) in
  let blocks = blocks_of execution in
  check str "the resource is described by its type and subtype"
    {|REST read resource reference: {"uri":"whoami","mimeType":"application/octet-stream"}|}
    (List.hd blocks);
  check bool "the parameter, which holds the key, is in no block" true
    (List.for_all (fun block -> absent ~needle:key block) blocks);
  check bool "nor in what a person reads" true (absent ~needle:key execution.Execution.raw_output);
  List.iteri
    (fun index bytes ->
       check bool (Printf.sprintf "stored %d holds no key" index) true (absent ~needle:key bytes))
    (stored ~base_path execution);
  (* A key a service writes as the subtype is scrubbed there too, in the case
     it is written in, and no lowercased copy of it is left. *)
  let mixed_case_key = "Acme-Key-0123456789" in
  set_key ~base_path Projection.Keeper_secret mixed_case_key;
  let transport, _sent =
    recording (fun () -> ok ~headers:[ ("Content-Type", "application/" ^ mixed_case_key) ] 200 "bytes")
  in
  let execution = completed (handle ~base_path ~transport (read "whoami" ())) in
  let no_key text =
    absent ~needle:(String.lowercase_ascii mixed_case_key) (String.lowercase_ascii text)
  in
  check bool "a key written as the subtype is in no block" true (List.for_all no_key (blocks_of execution));
  check bool "nor in what is stored" true (List.for_all no_key (stored ~base_path execution))
;;

let test_a_body_with_no_content_type_is_text_and_an_empty_body_is_empty_text () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, _sent = recording (fun () -> ok 200 "<plain>&text") in
  check (Alcotest.list str) "no content type is text" [ "<plain>&text" ]
    (blocks_of (completed (handle ~base_path ~transport (read "whoami" ()))));
  let transport, _sent = recording (fun () -> ok ~headers:[ ("Content-Type", "image/png") ] 204 "") in
  check (Alcotest.list str) "an empty body is empty text" [ "" ]
    (blocks_of (completed (handle ~base_path ~transport (read "whoami" ()))))
;;

(* ---- failures ---- *)

(* The design's table, one answer each, with whether the same read may
   answer later. The execution that handle returns is read for the class it
   is recorded under and for the proof that nothing was changed: a
   dependency that did not answer when the same read may answer later, and a
   runtime failure when it cannot. *)
let test_every_failure_is_recorded_as_proving_no_effect_under_its_class () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let origin : Pool.origin = { Pool.scheme = "https"; host = "127.0.0.1"; port = 9 } in
  let cases =
    [ ( "a redirect"
      , ok ~headers:[ ("Location", "https://elsewhere.test/me") ] 301 ""
      , false
      , [ "301, a redirect. The declared address is wrong." ] )
    ; ( "401"
      , ok 401 {|{"error":"invalid_token"}|}
      , false
      , [ "The service answered 401: this Keeper's key was refused."; "The service said: {\"error\":\"invalid_token\"}" ] )
    ; ( "403"
      , ok 403 "no folders for you"
      , false
      , [ "403: the key's scope may be short for this read, or the key was refused."; "The service said: no folders for you" ] )
    ; ("404", ok 404 "", false, [ "The service answered 404." ])
    ; ( "429"
      , ok ~headers:[ ("Retry-After", "120"); ("X-Rate-Limit-Remaining", "not-for-the-model") ] 429 "slow down"
      , true
      , [ "The service answered 429 and asks to wait. It asks to wait: Retry-After 120."
        ; "The service said: slow down"
        ] )
    ; ( "5xx"
      , ok 500 "the server said no"
      , true
      , [ "The service answered 500. The service said: the server said no" ] )
    ; ( "a timeout"
      , Error (Http.Request_failed (Pool.Timed_out { after_seconds = 12.0 }))
      , true
      , [ "The service did not answer within 12 seconds." ] )
    ; ( "a connection failure"
      , Error
          (Http.Request_failed
             (Pool.Connect_failed
                { origin
                ; failure = Pool.Tcp_failure (Unix.Unix_error (Unix.ECONNREFUSED, "connect", ""))
                ; retry = Pool.Retry_unblocked
                }))
      , true
      , [ "The service could not be reached: TCP connect failed" ] )
    ; ( "an exchange that failed"
      , Error (Http.Request_failed (Pool.Exchange_failed "connection closed"))
      , true
      , [ "The service could not be reached: connection closed" ] )
    ; ( "a body over the limit"
      , Error (Http.Request_failed (Pool.Body_limit_exceeded { status = 200; limit = Tool_blob_store.max_served_bytes }))
      , false
      , [ Printf.sprintf "more than %d bytes, the limit of one answer" Tool_blob_store.max_served_bytes ] )
    ; ( "a request the client did not send"
      , Error (Http.Request_failed (Pool.Invalid_request (Pool.Negative_body_limit 1)))
      , false
      , [ "The request was not sent: max_body_bytes must be non-negative" ] )
    ; ("no pool", Error Http.Pool_unavailable, false, [ "This process has no HTTP client pool, so the request was not sent." ])
    ; ( "a body the service compressed"
      , ok ~headers:[ ("Content-Type", "text/plain"); ("Content-Encoding", "gzip") ] 200 "compressed"
      , false
      , [ "The service sent its body compressed, with a coding this client does not decode. Nothing \
           of the body was kept." ] )
    ]
  in
  List.iter
    (fun (name, answer, later, phrases) ->
       let transport, sent = recording (fun () -> answer) in
       let class_ =
         if later then Tool_result.Dependency_unavailable else Tool_result.Runtime_failure
       in
       let execution = handle ~base_path ~transport (read "whoami" ()) in
       check bool (name ^ ": recorded under the class its row decides") true
         (execution.Execution.disposition = Tool_result.Failed class_);
       check bool (name ^ ": proves no effect") true
         (execution.Execution.failure_effect_disposition = Tool_result.Proven_pre_effect);
       let message = (failed_with ~class_ execution).Execution.raw_output in
       check bool (name ^ ": whether the same read may answer later") later (later_of answer);
       check int (name ^ ": one request went out") 1 (sent_count sent);
       check bool (name ^ ": no response header but a Retry-After is told") true
         (absent ~needle:"not-for-the-model" message && absent ~needle:"elsewhere.test" message);
       List.iter
         (fun phrase -> check bool (name ^ ": says what happened") true (contains ~needle:phrase message))
         phrases)
    cases
;;

(* The start of the service's body as the model is given it. *)
let failure_head ~base_path body =
  let transport, _sent = recording (fun () -> ok 404 body) in
  let message = not_answered (handle ~base_path ~transport (read "whoami" ())) in
  let prefix = "The service answered 404. The service said: " in
  check bool "the body follows the status" true (String.starts_with ~prefix message);
  String.sub message (String.length prefix) (String.length message - String.length prefix)
;;

let test_a_failure_s_body_is_redacted_before_it_is_cut () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  (* A key that straddles the cut is scrubbed whole first, so no fragment
     of it is left where the cut falls. *)
  let straddling = failure_head ~base_path (String.make 500 'a' ^ key ^ String.make 200 'b') in
  check int "no more than 512 bytes of the body" 512 (String.length straddling);
  check str "the key is gone whole, and the rest of the head is kept"
    (String.make 500 'a' ^ scrubbed ^ "bb") straddling;
  (* A key that starts at byte 512 is beyond the cut. *)
  check str "the head is the first 512 bytes" (String.make 512 'a')
    (failure_head ~base_path (String.make 512 'a' ^ key));
  (* The cut lands on a character boundary. *)
  check int "510 bytes, before a three-byte letter" 510
    (String.length (failure_head ~base_path (String.make 510 'a' ^ "한" ^ key)))
;;

(* The service compressed its body. The client decodes only what the request
   asked for, and this read does not ask, so the bytes came as they were
   sent and may hold the key whole, where the redaction cannot see it. The
   answer is refused and nothing of it reaches the model or the store. *)
let test_a_compressed_answer_keeps_nothing_of_its_body () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, sent =
    recording
      (fun () ->
         ok ~headers:[ ("Content-Type", "text/plain"); ("Content-Encoding", "gzip") ] 200
           ("the key as it was sent: " ^ key))
  in
  let execution =
    failed_with ~class_:Tool_result.Runtime_failure (handle ~base_path ~transport (read "whoami" ()))
  in
  check str "the model is told that the service compressed its body"
    "The service sent its body compressed, with a coding this client does not decode. Nothing of \
     the body was kept."
    execution.Execution.raw_output;
  check bool "and nothing of the body" true (absent ~needle:key execution.Execution.raw_output);
  check int "nothing was stored" 0 (List.length (stored ~base_path execution));
  check int "one request went out" 1 (sent_count sent)
;;

(* A Retry-After reaches the model only as delay-seconds, digits alone. Any
   other value is not shown and not cut: cut, the bytes of the key that
   fit would reach the model, since the whole key would no longer be there
   to scrub. *)
let test_a_retry_after_that_is_not_delay_seconds_is_not_shown () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let said ~retry_after =
    let transport, _sent = recording (fun () -> ok ~headers:[ ("Retry-After", retry_after) ] 429 "") in
    (* A rate limit may answer later, so it is recorded as a dependency that did not answer. *)
    not_answered_as ~class_:Tool_result.Dependency_unavailable
      (handle ~base_path ~transport (read "whoami" ()))
  in
  (* 37 other bytes, then the key. *)
  check str "other bytes before the key" "The service answered 429 and asks to wait."
    (said ~retry_after:(String.make 37 'x' ^ key));
  check str "digits before the key" "The service answered 429 and asks to wait."
    (said ~retry_after:("120" ^ key));
  check str "an HTTP-date" "The service answered 429 and asks to wait."
    (said ~retry_after:"Wed, 21 Oct 2015 07:28:00 GMT");
  check str "delay-seconds, shown whole"
    "The service answered 429 and asks to wait. It asks to wait: Retry-After 120."
    (said ~retry_after:"120")
;;

let test_an_exception_inside_the_handler_is_recorded_as_proving_no_effect () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let transport, _sent = recording (fun () -> failwith ("a library broke on " ^ key)) in
  let message = not_answered (handle ~base_path ~transport (read "whoami" ())) in
  check bool "the exception is recorded where a failure is" true
    (contains ~needle:("a library broke on " ^ scrubbed) message);
  check bool "and holds no key" true (absent ~needle:key message);
  let transport, _sent = recording (fun () -> ok 200 "{}") in
  let message =
    not_answered (handle ~base_path ~transport ~ceiling:(fun () -> failwith "no ceiling") (read "whoami" ()))
  in
  check bool "one raised before the answer is shown too" true (contains ~needle:"no ceiling" message)
;;

(* ---- rules the cases above do not fail for ---- *)

(* The fingerprint a Gate approval is bound to does not follow the [rest]
   table. A REST read asks for no approval, so a changed description of a
   read must not make the service's approvals void. *)
let test_the_approval_fingerprint_does_not_follow_the_rest_table () =
  let loaded contents =
    match Keeper_oauth_provider.load ~file_name:"acme" ~contents with
    | Error error ->
        Alcotest.failf "declaration rejected: %s" (Keeper_oauth_provider.error_to_string error)
    | Ok provider -> provider
  in
  let without_rest =
    String.concat "\n"
      [ {|id = "acme"|}
      ; {|label = "Acme"|}
      ; {|mcp_url = "https://mcp.acme.test/mcp"|}
      ; {|access_token_env = "ACME_ACCESS_TOKEN"|}
      ; {|expires_at_env = "ACME_ACCESS_TOKEN_EXPIRES_AT"|}
      ; {|refresh_token_file = "/home/keeper/.acme/refresh_token"|}
      ; {|renew_before_sec = 600|}
      ]
  in
  check bool "two declarations that differ only in their [rest] table have one fingerprint" true
    (Masc.Keeper_identity_tools.provider_authority_sha256 (loaded (declaration ()))
     = Masc.Keeper_identity_tools.provider_authority_sha256 (loaded without_rest))
;;

(* The key is read from the store once per call, and the value in the header
   is the value scrubbed from the answer. The service changes the stored key
   while it answers and echoes the key it was sent. Were the handler to read
   the store again to scrub with, it would scrub the new key, and the one it
   sent would reach the model: the redaction does not hold it any more. *)
let test_the_key_is_read_from_the_store_once_per_call () =
  (* The header holds the key and nothing before it: the redaction knows a
     Bearer header by its shape, and would scrub one it holds no key for. *)
  with_declarations ~rest:[ {|token_header = "X-Acme-Key"|}; {|token_prefix = ""|} ]
  @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  let sent_value = ref "" in
  let transport ~url:_ ~headers ~timeout_sec:_ =
    (match headers with [ (_name, value) ] -> sent_value := value | _ -> ());
    set_key ~base_path Projection.Keeper_secret "a-key-stored-while-answering-0123456789";
    Ok { Http.status = 200; headers = []; body = "the key as it was sent: " ^ !sent_value }
  in
  let execution = completed (handle ~base_path ~transport (read "whoami" ())) in
  check (Alcotest.list str) "the model reads the answer with the key it was sent scrubbed"
    [ "the key as it was sent: " ^ scrubbed ] (blocks_of execution)
;;

(* A failure's body holds another secret of the Keeper and the key. The
   model reads neither. *)
let test_a_failure_s_body_holds_neither_another_secret_nor_the_key () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ();
  set_key ~base_path Projection.Keeper_secret key;
  set_entry ~base_path Projection.Keeper_secret ~name:"ANOTHER_SECRET" ~value:another_secret;
  let transport, _sent =
    recording (fun () -> ok 404 (Printf.sprintf "sent with %s and with %s" key another_secret))
  in
  check str "both are scrubbed from the body the model is shown"
    ("The service answered 404. The service said: sent with " ^ scrubbed ^ " and with " ^ scrubbed)
    (not_answered (handle ~base_path ~transport (read "whoami" ())))
;;

(* The Keeper named base has the shared directory for its own, and its entry
   is read there. *)
let test_the_keeper_named_base_reads_its_own_entry () =
  with_declarations @@ fun base_path _clock ->
  seed_keeper ~base_path ~keeper_name:"base" ();
  set_entry ~base_path ~keeper_name:"base" Projection.Shared_secret ~name:"ACME_API_KEY" ~value:key;
  let transport, sent = recording (fun () -> ok 200 "{}") in
  ignore (completed (handle ~base_path ~keeper_name:"base" ~transport (read "whoami" ())));
  check header "the entry in the shared directory is this Keeper's own" ("Authorization", "Bearer " ^ key)
    (sent_header sent)
;;

(* A Keeper whose declaration does not read: which names its commands
   receive cannot be told, so a shared key is refused. Its own entry is read
   all the same, because it is the Keeper's own. *)
let test_a_keeper_whose_declaration_does_not_read_is_refused_for_a_shared_key () =
  with_declarations @@ fun base_path _clock ->
  (* No Keeper file is written. *)
  let transport, sent = recording (fun () -> ok 200 "{}") in
  set_key ~base_path Projection.Shared_secret key;
  check str "a shared key is refused, and the refusal says what to do"
    "This Keeper's commands do not receive ACME_API_KEY, so set `ACME_API_KEY` in this Keeper's \
     own secrets."
    (refused (handle ~base_path ~transport (read "whoami" ())));
  check int "nothing was sent" 0 (sent_count sent);
  set_key ~base_path Projection.Keeper_secret own_value;
  ignore (completed (handle ~base_path ~transport (read "whoami" ())));
  check header "its own entry is read all the same" ("Authorization", "Bearer " ^ own_value)
    (sent_header sent)
;;

(* The words of an exception the handler caught, when the redaction itself
   raises. The words may hold the key and cannot be cleaned, so they are left
   out, and no second exception leaves the handler. *)
let test_the_words_of_an_exception_when_the_redaction_raises () =
  check str "the exception's text, redacted" {|cleaned: Failure("a library broke")|}
    (Rest.exception_words ~redacted:(fun text -> "cleaned: " ^ text) (Failure "a library broke"));
  check str "the exception's name alone, when the redaction raises"
    "Failure inside masc: its words are left out, and nothing was changed on the service"
    (Rest.exception_words ~redacted:(fun _ -> failwith "the redaction broke") (Failure key))
;;

(* The declaration masc ships for Figma, through the tool: each read goes to
   Figma's own address with the key in the header Figma reads it from. *)
let test_the_shipped_figma_reads_go_to_figma_with_the_key_in_its_header () =
  with_declarations @@ fun base_path _clock ->
  Declarations.clear_runtime_dirs ();
  set_entry ~base_path Projection.Keeper_secret ~name:"FIGMA_API_KEY" ~value:key;
  let image = "https://images.test/preview" and person = "A Person" in
  (* What Figma's specification says the four answers hold, in one body. *)
  let body =
    Printf.sprintf
      {|{"name":"Design","folders":[{"id":"1","name":"Home"}],"files":[{"key":"k","name":"Page","thumbnail_url":"%s"}],"file":{"name":"Page","creator":{"id":"2","handle":"%s","img_url":"%s"},"last_touched_by":{"id":"2","handle":"%s","img_url":"%s"},"thumbnail_url":"%s"}}|}
      image person image person image image
  in
  let transport, sent = recording (fun () -> ok 200 body) in
  List.iter
    (fun (operation, argument, address) ->
       let blocks =
         blocks_of
           (completed
              (handle ~base_path ~transport
                 (read ~provider:"figma" operation ~arguments:(`Assoc [ (argument, `String "42") ]) ())))
       in
       check bool (operation ^ ": no preview image and no person") true
         (List.for_all (fun block -> absent ~needle:image block && absent ~needle:person block) blocks);
       check bool (operation ^ ": the names are there") true
         (List.exists (contains ~needle:{|"name":|}) blocks);
       check str operation address (sent_address sent);
       check header "the key goes in Figma's header" ("X-Figma-Token", key) (sent_header sent))
    [ "list_team_folders", "team_id", "https://api.figma.com/v2/teams/42/folders"
    ; "list_folder_folders", "folder_id", "https://api.figma.com/v2/folders/42/folders"
    ; "list_folder_files", "folder_id", "https://api.figma.com/v2/folders/42/files"
    ; "file_metadata", "file_key", "https://api.figma.com/v1/files/42/meta"
    ]
;;

let () =
  Alcotest.run "keeper_identity_rest"
    [ ( "admission",
        [ Alcotest.test_case "the arguments are read strictly" `Quick test_the_arguments_are_read_strictly
        ; Alcotest.test_case "a service that declares no REST read is refused before any request" `Quick
            test_a_service_that_declares_no_rest_read_is_refused_before_any_request
        ; Alcotest.test_case "the refusal names what can be read" `Quick test_the_refusal_names_what_can_be_read
        ; Alcotest.test_case "a switched off service is not read" `Quick test_a_switched_off_service_is_not_read
        ; Alcotest.test_case "a switch store that does not read refuses the read" `Quick
            test_a_switch_store_that_does_not_read_refuses_the_read
        ; Alcotest.test_case "a read without a key is refused and names the entry" `Quick
            test_a_read_without_a_key_is_refused_and_names_the_entry
        ; Alcotest.test_case "a secret store that does not read refuses the read" `Quick
            test_a_secret_store_that_does_not_read_refuses_the_read
        ; Alcotest.test_case "the key is read only when a request would be sent" `Quick
            test_the_key_is_read_only_when_a_request_would_be_sent
        ; Alcotest.test_case "a key that holds a control character is refused" `Quick
            test_a_key_that_holds_a_control_character_is_refused
        ; Alcotest.test_case "an undeclared read or arguments that do not fit are refused before any request" `Quick
            test_an_undeclared_read_or_arguments_that_do_not_fit_are_refused_before_any_request
        ] )
    ; ( "read",
        [ Alcotest.test_case "a read reaches the declared address with the key in its header" `Quick
            test_a_read_reaches_the_declared_address_with_the_key_in_its_header
        ; Alcotest.test_case "the header is the one the declaration names" `Quick
            test_the_header_is_the_one_the_declaration_names
        ; Alcotest.test_case "a listing names the reads and sends nothing" `Quick
            test_a_listing_names_the_reads_and_sends_nothing
        ; Alcotest.test_case "only the declared fields of an answer reach the model and the store" `Quick
            test_only_the_declared_fields_of_an_answer_reach_the_model_and_the_store
        ; Alcotest.test_case "the key is the one this Keeper's commands receive" `Quick
            test_the_key_is_the_one_this_keepers_commands_receive
        ; Alcotest.test_case "a shared store that does not read stops only a Keeper that reads with it" `Quick
            test_a_shared_store_that_does_not_read_stops_only_a_keeper_that_reads_with_it
        ; Alcotest.test_case "no Keeper reads with a name the login or the wire owns" `Quick
            test_no_keeper_reads_with_a_name_the_login_or_the_wire_owns
        ; Alcotest.test_case "the shipped Figma reads go to Figma with the key in its header" `Quick
            test_the_shipped_figma_reads_go_to_figma_with_the_key_in_its_header
        ] )
    ; ( "request",
        [ Alcotest.test_case "the production transport sends one GET with the key in its header" `Quick
            test_the_production_transport_sends_one_get_with_the_key_in_its_header
        ; Alcotest.test_case "a process without a clock makes no request" `Quick
            test_a_process_without_a_clock_makes_no_request
        ] )
    ; ( "answer",
        [ Alcotest.test_case "nothing of the key or of another secret reaches the model or the store" `Quick
            test_nothing_of_the_key_or_of_another_secret_reaches_the_model_or_the_store
        ; Alcotest.test_case "a secret of the Keeper that holds the key goes whole" `Quick
            test_a_secret_of_the_keeper_that_holds_the_key_goes_whole
        ; Alcotest.test_case "a long answer is stored and its beginning is given to the model" `Quick
            test_a_long_answer_is_stored_and_its_beginning_is_given_to_the_model
        ; Alcotest.test_case "bytes that are not text are kept as an artifact and read by address" `Quick
            test_bytes_that_are_not_text_are_kept_as_an_artifact_and_read_by_address
        ; Alcotest.test_case "a byte answer's content type reaches the model as its type and subtype alone" `Quick
            test_a_byte_answer_s_content_type_reaches_the_model_as_its_type_and_subtype_alone
        ; Alcotest.test_case "a key the redaction does not hold is still scrubbed" `Quick
            test_a_key_the_redaction_does_not_hold_is_still_scrubbed
        ; Alcotest.test_case "a body with no content type is text and an empty body is empty text" `Quick
            test_a_body_with_no_content_type_is_text_and_an_empty_body_is_empty_text
        ] )
    ; ( "failure",
        [ Alcotest.test_case "every failure is recorded as proving no effect, under the class its row decides" `Quick
            test_every_failure_is_recorded_as_proving_no_effect_under_its_class
        ; Alcotest.test_case "a failure's body is redacted before it is cut" `Quick
            test_a_failure_s_body_is_redacted_before_it_is_cut
        ; Alcotest.test_case "a Retry-After that is not delay-seconds is not shown" `Quick
            test_a_retry_after_that_is_not_delay_seconds_is_not_shown
        ; Alcotest.test_case "a compressed answer keeps nothing of its body" `Quick
            test_a_compressed_answer_keeps_nothing_of_its_body
        ; Alcotest.test_case "an exception inside the handler is recorded as proving no effect" `Quick
            test_an_exception_inside_the_handler_is_recorded_as_proving_no_effect
        ] )
    ; ( "rules",
        [ Alcotest.test_case "the approval fingerprint does not follow the [rest] table" `Quick
            test_the_approval_fingerprint_does_not_follow_the_rest_table
        ; Alcotest.test_case "the key is read from the store once per call" `Quick
            test_the_key_is_read_from_the_store_once_per_call
        ; Alcotest.test_case "a failure's body holds neither another secret nor the key" `Quick
            test_a_failure_s_body_holds_neither_another_secret_nor_the_key
        ; Alcotest.test_case "the Keeper named base reads its own entry" `Quick
            test_the_keeper_named_base_reads_its_own_entry
        ; Alcotest.test_case "a Keeper whose declaration does not read is refused for a shared key" `Quick
            test_a_keeper_whose_declaration_does_not_read_is_refused_for_a_shared_key
        ; Alcotest.test_case "the words of an exception when the redaction raises" `Quick
            test_the_words_of_an_exception_when_the_redaction_raises
        ] )
    ]
;;
