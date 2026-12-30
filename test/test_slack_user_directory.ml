(* Slack_user_directory — cache, label precedence and mention rewriting
   (issue #28376). Fetch and clock are injected, so every case is
   deterministic: the fake fetch counts its calls and the fake clock is a
   mutable ref. *)

open Alcotest
module D = Slack_user_directory
module R = Slack_rest_client

let info ?name ?real_name ?display_name user_id : R.user_info_ok =
  { user_id; name; real_name; display_name; team_id = Some "T1"; is_bot = Some false; profile_bot_id = None }

(* The cache times this test runs with; the server reads its own from
   [slack_caches] in runtime.toml. *)
let success_ttl_sec = 3600.0
let failure_ttl_sec = 300.0

let directory ~now_ref responses =
  let calls = ref 0 in
  let fetch ~user_id =
    incr calls;
    match List.assoc_opt user_id responses with
    | Some result -> result
    | None -> Error (R.refusal_of_code "user_not_found")
  in
  ( D.create ~success_ttl_sec ~failure_ttl_sec ~fetch
      ~now:(fun () -> !now_ref)
      ()
  , calls )

let test_label_precedence () =
  check (option string) "display_name wins" (Some "Vincent")
    (D.label_of_user_info
       (info ~name:"vincent" ~real_name:"윤정식" ~display_name:"Vincent" "U1"));
  check (option string) "real_name next" (Some "윤정식")
    (D.label_of_user_info (info ~name:"vincent" ~real_name:"윤정식" "U1"));
  check (option string) "legacy handle last" (Some "vincent")
    (D.label_of_user_info (info ~name:"vincent" "U1"));
  check (option string) "no usable name" None (D.label_of_user_info (info "U1"))

let test_success_is_cached_within_ttl () =
  let now_ref = ref 1000.0 in
  let t, calls =
    directory ~now_ref [ ("U1", Ok (info ~display_name:"Vincent" "U1")) ]
  in
  check (option string) "first lookup fetches" (Some "Vincent")
    (D.display_label t ~user_id:"U1");
  check (option string) "second lookup serves cache" (Some "Vincent")
    (D.display_label t ~user_id:"U1");
  check int "one fetch for two lookups" 1 !calls;
  now_ref := 1000.0 +. success_ttl_sec +. 1.0;
  check (option string) "expired entry refetches" (Some "Vincent")
    (D.display_label t ~user_id:"U1");
  check int "expiry caused the second fetch" 2 !calls

let test_failure_is_cached_on_its_own_ttl () =
  let now_ref = ref 1000.0 in
  let t, calls =
    directory ~now_ref [ ("U1", Error (R.refusal_of_code "missing_scope")) ]
  in
  check (option string) "failed lookup renders raw id" None
    (D.display_label t ~user_id:"U1");
  check (option string) "failure serves from cache" None
    (D.display_label t ~user_id:"U1");
  check int "no refetch inside the failure ttl" 1 !calls;
  now_ref := 1000.0 +. failure_ttl_sec +. 1.0;
  ignore (D.display_label t ~user_id:"U1");
  check int "failure ttl expiry retries" 2 !calls

(* A reaction waits on this answer before its ACK. A failure the name cache
   remembers must not drop the event Slack sends again. *)
let test_user_info_shares_names_and_asks_again_after_a_failure () =
  let now_ref = ref 1000.0 in
  let answers = ref [ Error (R.Network (Masc_http_client.Request_failed (Masc_http_client.Pool.Timed_out { after_seconds = 5. }))); Ok (info ~display_name:"Vincent" "U1") ] in
  let t =
    D.create ~success_ttl_sec ~failure_ttl_sec
      ~fetch:(fun ~user_id:_ ->
        match !answers with
        | answer :: rest -> answers := rest; answer
        | [] -> fail "asked again for a known user")
      ~now:(fun () -> !now_ref) ()
  in
  check bool "the failure is given" true (Result.is_error (D.user_info t ~user_id:"U1"));
  check (option string) "asked again at once" (Some "T1")
    (match D.user_info t ~user_id:"U1" with
     | Ok user -> user.R.team_id
     | Error D.Different_user -> fail "the corrected answer names U1"
     | Error (D.Lookup_failed error) -> failf "unexpected error: %a" R.pp_error error);
  check (option string) "the name comes from the same answer" (Some "Vincent")
    (D.display_label t ~user_id:"U1")

let no_channels ~channel_id:_ = None

let test_mention_rewrite () =
  let now_ref = ref 0.0 in
  let t, _ =
    directory ~now_ref
      [ ("U09L0RHPW7P", Ok (info ~display_name:"Vincent" "U09L0RHPW7P"))
      ; ("U060QL6SV1V", Ok (info ~real_name:"KinoBot" "U060QL6SV1V"))
      ]
  in
  check string "resolved mention becomes a name"
    "@KinoBot 뭔데"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<@U060QL6SV1V> 뭔데");
  check string "multiple mentions in one message"
    "@Vincent님, @KinoBot 확인 부탁"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<@U09L0RHPW7P>님, <@U060QL6SV1V> 확인 부탁");
  check string "labelled escape uses the supplied label without a fetch"
    "@alice 안녕"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<@U000UNKNOWN0|alice> 안녕");
  check string "unresolvable mention keeps its exact wire form"
    "<@U000UNKNOWN0> ping"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<@U000UNKNOWN0> ping");
  check string "channel, special and link escapes read as Slack shows them"
    "#general @here [link](https://example.com)"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<#C123|general> <!here> <https://example.com|link>");
  check string "entities decode after the mentions are named"
    "a < b && @KinoBot > c"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "a &lt; b &amp;&amp; <@U060QL6SV1V> &gt; c");
  check string "text without mentions is unchanged"
    "plain @text < unrelated >"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "plain @text < unrelated >")

let test_empty_user_id_never_fetches () =
  let now_ref = ref 0.0 in
  let t, calls = directory ~now_ref [ ("U1", Ok (info ~display_name:"Vincent" "U1")) ] in
  check (option string) "empty id resolves to nothing" None (D.display_label t ~user_id:"");
  check int "empty id never fetches" 0 !calls;
  (* The guard must not poison the cache under the empty key: the next real id
     still reaches the fetch. *)
  check (option string) "a real id still resolves" (Some "Vincent")
    (D.display_label t ~user_id:"U1");
  check int "the real id is the first fetch" 1 !calls

let test_mention_rewrite_malformed_tokens_pass_through () =
  let now_ref = ref 0.0 in
  let t, calls = directory ~now_ref [] in
  check string "unterminated mention stays verbatim" "<@U123"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<@U123");
  check string "empty label keeps the wire form" "<@U000UNKNOWN0|> hi"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<@U000UNKNOWN0|> hi");
  check string "short id stays verbatim" "<@U> hi"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<@U> hi");
  check int "malformed tokens never fetch" 0 !calls

let test_mention_rewrite_other_keeper_app_bot () =
  let now_ref = ref 0.0 in
  let t, calls = directory ~now_ref [] in
  let known_keeper_of_bot = function
    | "UOTHERBOT" -> Some "luna"
    | _ -> None
  in
  check string "other Keeper app bot mention rewrites without users.info"
    "@sol 및 @luna 확인"
    (D.render_text (Some t) ~channel:no_channels
       ~self:(D.Bound_keeper { bot_user_id = "USELFBOT"; keeper_name = "sol" })
       ~known_keeper_of_bot
       "<@USELFBOT> 및 <@UOTHERBOT> 확인");
  check string "labelled other Keeper app bot mention prefers Keeper name"
    "@luna 안녕"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown ~known_keeper_of_bot
       "<@UOTHERBOT|LunaSlackBot> 안녕");
  check int "known keeper bots never call users.info" 0 !calls

(* The host is told what users.info answered for a mention and returns the
   name to write. *)
let test_mention_reads_by_what_the_host_remembers () =
  let now_ref = ref 0.0 in
  let t, _calls = directory ~now_ref
    [ ("U1", Ok (info ~display_name:"Vincent" "U1")); ("U2", Ok (info "U2")) ] in
  let told = ref [] in
  let remembered ~team_id ~user_id looked_up =
    told := (team_id, user_id, looked_up) :: !told;
    match looked_up with
    | Some _ -> looked_up
    | None -> if team_id = Some "T1" && String.equal user_id "U2" then Some "Ada" else None
  in
  check string "looked up, stored, or left as written"
    "@Vincent @Ada <@U3>"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown ~remembered
       "<@U1> <@U2> <@U3>");
  check (list (triple (option string) string (option string))) "an unnamed profile and a failed lookup are distinct"
    [ (Some "T1", "U1", Some "Vincent"); (Some "T1", "U2", None); (None, "U3", None) ]
    (List.rev !told)

let test_display_requires_matching_profile () =
  let t, calls = directory ~now_ref:(ref 0.)
    [ "U1", Ok (info ~display_name:"Alice" "U1")
    ; "U2", Ok (info ~display_name:"Alice" "U1") ] in
  check (option string) "live lookup on the right team" (Some "Alice")
    (D.display_label ~team_id:"T1" t ~user_id:"U1");
  check (option string) "cached profile of the wrong team" None
    (D.display_label ~team_id:"T2" t ~user_id:"U1");
  check int "one profile fetch" 1 !calls;
  check string "a mismatched profile cannot label a mention" "<@U2>"
    (D.render_text (Some t) ~channel:no_channels ~self:D.Bot_user_id_unknown "<@U2>")

let test_mentions_without_a_directory () =
  let remembered ~team_id ~user_id:_ = function
    | Some _ -> fail "nobody was looked up"
    | None -> check (option string) "a mention does not infer a workspace" None team_id; None
  in
  check string "itself, another Keeper, Slack's label, and unbound ids"
    "@sol @luna <@U2> @alice <@U4>"
    (D.render_text None ~channel:no_channels
       ~self:(D.Bound_keeper { bot_user_id = "USELFBOT"; keeper_name = "sol" })
       ~known_keeper_of_bot:(fun id -> if String.equal id "UOTHERBOT" then Some "luna" else None)
       ~remembered "<@USELFBOT> <@UOTHERBOT> <@U2> <@U3|alice> <@U4>")

let () =
  run "slack_user_directory"
    [
      ( "labels",
        [ test_case "precedence" `Quick test_label_precedence ] );
      ( "cache",
        [
          test_case "success ttl" `Quick test_success_is_cached_within_ttl;
          test_case "failure ttl" `Quick test_failure_is_cached_on_its_own_ttl;
          test_case "user info after a failure" `Quick
            test_user_info_shares_names_and_asks_again_after_a_failure;
        ] );
      ( "mentions",
        [
          test_case "rewrite" `Quick test_mention_rewrite;
          test_case "host remembers names" `Quick
            test_mention_reads_by_what_the_host_remembers;
          test_case "display profile matches user and workspace" `Quick
            test_display_requires_matching_profile;
          test_case "no directory" `Quick test_mentions_without_a_directory;
          test_case "rewrite other keeper app bot" `Quick
            test_mention_rewrite_other_keeper_app_bot;
          test_case "malformed tokens pass through" `Quick
            test_mention_rewrite_malformed_tokens_pass_through;
          test_case "empty user id never fetches" `Quick
            test_empty_user_id_never_fetches;
        ] );
    ]
