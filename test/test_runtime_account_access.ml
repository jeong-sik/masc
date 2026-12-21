(* Whether a CLI may start on an account, by the access a process published.
   The access is published once per process, so the executable has one case
   and it runs in order: before the publication, the publication, after it.
   The single user comes from the real tool judgment of a fresh temporary
   base path, and the account is a real capture of a temporary home. *)

module Access = Runtime_account_access
module Account = Runtime_official_account
module Layout = Runtime_account_home_layout

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Sys.remove path
;;

let requests =
  [ ( "Keeper turn"
    , Access.Operator_keeper_turn { keeper_name = "keeper-1"; runtime_id = Some "runtime-1" } )
  ; "operator call", Access.Operator_call
  ]
;;

let hosts =
  [ "Antigravity ACP", Access.Acp_client Runtime_acp_client.Antigravity
  ; "An API provider of the runtime table", Access.Api_provider
  ; "The Files API", Access.Files_api
  ; "The replacement catalog", Access.Replacement_catalog
  ; "A web search provider", Access.Web_search
  ; "The cloud backend of SystemOne", Access.Systemone_cloud
  ; "A voice endpoint", Access.Voice_endpoint
  ]
;;

let postures =
  Runtime_native_tools.[ Native_none; Native_read; Native_full ]
;;

let check_prompt_route (type c) (client : c Account.client) ~home ~directory ~endpoint ~key =
  let save name = name, Sys.getenv_opt name in
  let saved = List.map save [ directory; endpoint; key ] in
  let restore = function
    | name, Some value -> Unix.putenv name value
    | name, None -> Unix.unsetenv name
  in
  Fun.protect ~finally:(fun () -> List.iter restore saved) @@ fun () ->
  let capture declaration =
    match Account.capture ~client ~declaration with
    | Ok captured -> Access.seal captured
    | Error detail -> Alcotest.failf "account capture failed: %s" detail
  in
  Unix.putenv directory home;
  Unix.putenv endpoint "https://first.invalid";
  Unix.putenv key "synthetic-one";
  let original = capture None in
  let fingerprint = Access.prompt_route_fingerprint in
  let before = fingerprint original in
  let explicit = capture (Some home) in
  Alcotest.(check string) "same directory" (Access.home original) (Access.home explicit);
  let same sealed = String.equal before (fingerprint sealed) in
  Alcotest.(check bool) "different home selection" false (same explicit);
  Unix.putenv key "synthetic-two";
  Alcotest.(check bool) "no credentials in the size key" true (same (capture None));
  Unix.putenv endpoint "https://second.invalid";
  Alcotest.(check bool) "the existing capture is frozen" true (same original);
  Alcotest.(check bool) "different projected endpoint" false (same (capture None));
  Alcotest.(check bool) "the explicit home still excludes the inherited endpoint" true
    (String.equal (fingerprint explicit) (fingerprint (capture (Some home))))
;;

let check_header_overlap home =
  let profile = "AWS_PROFILE" in
  let region = "AWS_REGION" in
  let inherited = List.map (fun name -> name, Sys.getenv_opt name) [ profile; region ] in
  let config = Filename.concat home "config.toml" in
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (function name, None -> Unix.unsetenv name | name, Some v -> Unix.putenv name v)
        inherited;
      Sys.remove config)
  @@ fun () ->
  Out_channel.with_open_bin config (fun channel ->
    Out_channel.output_string channel
      {|[model_providers.fixture]
env_key = "AWS_REGION"
env_http_headers = { "X-Fixture" = "AWS_PROFILE" }
|});
  let capture a b =
    Unix.putenv profile a;
    Unix.putenv region b;
    match Account.capture ~client:Account.Codex ~declaration:(Some home) with
    | Error detail -> Alcotest.failf "account capture failed: %s" detail
    | Ok captured ->
      List.iter
        (fun (name, expected) ->
          Alcotest.(check bool) "the synthetic override was captured" true
            (Option.equal String.equal (Some expected) (Account.environment_value captured name)))
        [ profile, a; region, b ];
      Access.seal captured
  in
  let original = capture "header-one" "key-one" in
  List.iter
    (fun changed ->
      Alcotest.(check bool) "dispatch still detects the rotation" false (Access.same original changed);
      Alcotest.(check bool) "home-selected keys and headers are excluded" true
        (String.equal (Access.prompt_route_fingerprint original)
           (Access.prompt_route_fingerprint changed)))
    [ capture "header-two" "key-one"; capture "header-one" "key-two" ]
;;

let test_published_once () =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "runtime-account-access-" "" in
    Fun.protect
      ~finally:(fun () -> remove_tree root)
      (fun () ->
        let base_path = Filename.concat root "base" in
        let home = Filename.concat root "claude-home" in
        Unix.mkdir base_path 0o700;
        Unix.mkdir home 0o700;
        check_prompt_route Account.Claude_code ~home ~directory:"CLAUDE_CONFIG_DIR"
          ~endpoint:"ANTHROPIC_BASE_URL" ~key:"ANTHROPIC_API_KEY";
        check_prompt_route Account.Codex ~home ~directory:"CODEX_HOME"
          ~endpoint:"OPENAI_BASE_URL" ~key:"OPENAI_API_KEY";
        check_header_overlap home;
        let host_base =
          match
            Authz_boot_mode_read.tool
              ~base_path
              ~config_dir:(Some (Filename.concat root "config"))
          with
          | Ok base -> base
          | Error (first, _) -> Alcotest.failf "the tool judgment refused: %s" first
        in
        let captured =
          match Account.capture ~client:Account.Claude_code ~declaration:(Some home) with
          | Ok captured -> captured
          | Error detail -> Alcotest.failf "the capture failed: %s" detail
        in
        let sealed = Access.seal captured in
        let native_answer posture =
          let answer = Access.authorize_native posture in
          Alcotest.(check bool) "the named operator and single caller agree" true
            (Access.authorize_native_for Access.Operator_call posture = answer);
          Alcotest.(check bool) "engine preflight keeps publication and home checks" true
            (Result.map_error snd (Access.authorize_native_for_keeper ~keeper_name:"keeper-1" posture)
             = answer);
          (match Access.authorize Access.Operator_call sealed with
           | Ok account ->
             Alcotest.(check bool) "launch rechecks the same rule" true
               (Access.authorize_native_for_account account posture = answer)
           | Error Access.Not_published ->
             Alcotest.(check bool) "nothing starts before publication" true
               (answer = Error Access.Native_unpublished)
           | Error refusal -> Alcotest.fail (Access.refusal_to_string refusal));
          answer
        in
        List.iter
          (fun (label, request) ->
            match Access.authorize request sealed with
            | Error Access.Not_published -> ()
            | Error refusal ->
              Alcotest.failf
                "a %s was refused for another reason: %s"
                label
                (Access.refusal_to_string refusal)
            | Ok (_ : Account.claude_code Access.authorized) ->
              Alcotest.failf "a %s was authorized before the publication" label)
          requests;
        List.iter
          (fun (label, client) ->
            match Access.authorize_host_without_request client with
            | Error Access.Not_published -> ()
            | Error refusal ->
              Alcotest.failf
                "%s was refused for another reason: %s"
                label
                (Access.refusal_to_string refusal)
            | Ok (_ : Access.host_account) ->
              Alcotest.failf "%s was allowed before the publication" label)
          hosts;
        (match Access.host_access_for Access.Operator_call with
         | Error Access.Host_unpublished -> ()
         | Error Access.Host_not_shared ->
           Alcotest.fail "the accounts of the host were not shared before the publication"
         | Ok (_ : Access.host_account) ->
           Alcotest.fail "the accounts of the host were shared before the publication");
        List.iter
          (fun posture ->
            match native_answer posture with
            | Error Access.Native_unpublished -> ()
            | Error refusal ->
              Alcotest.failf
                "a turn with native %s tools was refused for another reason: %s"
                (Runtime_native_tools.to_string posture)
                (Access.native_refusal_to_string refusal)
            | Ok () ->
              Alcotest.failf
                "a turn with native %s tools was allowed before the publication"
                (Runtime_native_tools.to_string posture))
          postures;
        (match Access.publish (Access.Host_tool { base_path = host_base }) with
         | Ok published ->
           Alcotest.(check string)
             "the published access is of the base path the judgment gave"
             host_base
             (Access.published_base_path published);
           (match Access.published_access published with
            | Access.Host_tool { base_path = (_ : string) } -> ()
            | Access.Multi_account _ ->
              Alcotest.fail "the published access is not the host tool that was published")
         | Error error -> Alcotest.fail (Access.publish_error_to_string error));
        let allowed_but_native () =
          (match Access.authorize Access.Operator_call sealed with
           | Ok authorized ->
             Alcotest.(check bool)
               "operator call starts on the sealed account"
               true
               (Account.same (Access.account authorized) captured)
           | Error refusal ->
             Alcotest.failf "operator call was refused: %s" (Access.refusal_to_string refusal));
          (match
             Access.authorize
               (Access.Operator_keeper_turn { keeper_name = "keeper-1"; runtime_id = Some "runtime-1" })
               sealed
           with
           | Error (Access.No_operator_keeper "keeper-1") -> ()
           | Ok (_ : Account.claude_code Access.authorized) ->
             Alcotest.fail "Host_tool allowed an unregistered Operator_keeper_turn"
           | Error refusal ->
             Alcotest.failf
               "Host_tool refused Operator_keeper_turn with unexpected error: %s"
               (Access.refusal_to_string refusal));
          List.iter
            (fun (label, client) ->
              match Access.authorize_host_without_request client with
              | Ok (_ : Access.host_account) -> ()
              | Error refusal ->
                Alcotest.failf "%s was refused: %s" label (Access.refusal_to_string refusal))
            hosts;
          (match Access.host_access_for Access.Operator_call with
           | Ok (_ : Access.host_account) -> ()
           | Error (Access.Host_unpublished | Access.Host_not_shared) ->
             Alcotest.fail "Host_tool does not share the accounts of the host")
        in
        let allowed () =
          allowed_but_native ();
          List.iter
            (fun posture ->
              match native_answer posture with
              | Ok () -> ()
              | Error refusal ->
                Alcotest.failf
                  "a turn with native %s tools was refused: %s"
                  (Runtime_native_tools.to_string posture)
                  (Access.native_refusal_to_string refusal))
            postures
        in
        allowed ();
        (match Access.publish (Access.Host_tool { base_path = host_base }) with
         | Error Access.Already_published -> ()
         | Ok (_ : Access.published) -> Alcotest.fail "a second publication was taken");
        allowed ();
        (* Plan F3a-3: what a person left under the workspace is read at each
           start. The same published process answers by the directory. *)
        let person_root =
          match Authz_types.Account_home_namespace.of_string "ns-left-behind" with
          | Ok namespace -> Layout.person_runtime_root ~base_path ~namespace
          | Error (_ : Authz_id.error) -> Alcotest.fail "the namespace is no id"
        in
        let persons = Filename.dirname person_root in
        let native label expected =
          List.iter
            (fun posture ->
              let answer =
                match native_answer posture with
                | Ok () -> `Allowed
                | Error (Access.Native_tools_reach_person_homes refused) ->
                  Alcotest.(check string)
                    (label ^ ": the refusal names the posture it refused")
                    (Runtime_native_tools.to_string posture)
                    (Runtime_native_tools.to_string refused);
                  `Homes_remain
                | Error (Access.Person_homes_unread { posture = refused; unread = (_ : Unix.error) }) ->
                  Alcotest.(check string)
                    (label ^ ": the refusal names the posture it refused")
                    (Runtime_native_tools.to_string posture)
                    (Runtime_native_tools.to_string refused);
                  `Unread
                | Error
                    ((Access.Native_unpublished | Access.Native_tools_reach_other_homes _) as
                     refusal) ->
                  Alcotest.failf
                    "%s: a single user got the refusal of another process: %s"
                    label
                    (Access.native_refusal_to_string refusal)
              in
              let wanted =
                match posture with
                | Runtime_native_tools.Native_none -> `Allowed
                | Runtime_native_tools.Native_read | Runtime_native_tools.Native_full -> expected
              in
              if answer <> wanted
              then
                Alcotest.failf
                  "%s: a turn with native %s tools was judged otherwise"
                  label
                  (Runtime_native_tools.to_string posture))
            postures
        in
        let masc_dir = Filename.dirname persons in
        (match Unix.mkdir masc_dir 0o700 with
         | () -> ()
         | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
        Unix.mkdir persons 0o700;
        native "the directory of the persons, empty" `Allowed;
        Unix.mkdir person_root 0o700;
        native "an empty runtime root of a person" `Allowed;
        (* A person who removed their last key leaves its folders empty: they
           hold nothing a CLI could read. *)
        let keys = Filename.concat person_root Layout.api_keys_dir in
        Unix.mkdir keys 0o700;
        native "the empty folder of the keys a person removed" `Allowed;
        let key = Filename.concat keys "1" in
        Out_channel.with_open_bin key (fun (_ : Out_channel.t) -> ());
        native "a key file of a person" `Homes_remain;
        (* The other decisions of a single user do not change with it. *)
        allowed_but_native ();
        Sys.remove key;
        let link = Filename.concat person_root "login" in
        Unix.symlink "nowhere" link;
        native "a link under a runtime root, not followed" `Homes_remain;
        Sys.remove link;
        Unix.rmdir keys;
        Unix.rmdir person_root;
        native "the root removed and the directory left" `Allowed;
        Unix.rmdir persons;
        native "the directory removed" `Allowed;
        Out_channel.with_open_bin persons (fun (_ : Out_channel.t) -> ());
        native "a file of that name" `Homes_remain;
        Sys.remove persons;
        (* A path to the name that cannot be read gives no answer. *)
        let aside = masc_dir ^ ".aside" in
        Unix.rename masc_dir aside;
        Out_channel.with_open_bin masc_dir (fun (_ : Out_channel.t) -> ());
        native "a file where the directory of MASC is" `Unread;
        Sys.remove masc_dir;
        Unix.rename aside masc_dir;
        allowed ()))
;;

let () =
  Alcotest.run
    "runtime_account_access"
    [ "access", [ Alcotest.test_case "published once" `Quick test_published_once ] ]
;;
