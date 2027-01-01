open Test_graphql_api_fixture

module Graphql_response_cache = Masc.Graphql_response_cache
module Graphql_node_ref = Masc.Graphql_node_ref
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

let test_world_constitution () =
  with_workspace @@ fun ~base_path ~config ->
  let module Norm = Masc.World_constitution_types in
  let open Yojson.Safe.Util in
  let query =
    {|{ worldConstitution {
       current restricted isolatedLines unreadableLines
       records { sequence kind previous by at reason
         article { articleId author text writtenAt evidence { reference boardNodeId } } }
    } }|}
  in
  let read reads_keeper =
    let response = exec_ok ~config ~reads_keeper query in
    if member "errors" response <> `Null then Alcotest.fail (Yojson.Safe.to_string response);
    response |> member "data" |> member "worldConstitution"
  in
  let numbers key data = member key data |> to_list |> List.map to_int in
  let all = Fun.const true in
  Alcotest.(check (list int)) "a new world holds no articles" [] (read all |> numbers "current");
  List.iter (fun name ->
    Yojson.Safe.to_file (Masc.Keeper_types_profile.keeper_meta_path config name)
      (`Assoc [ "name", `String name ])) [ "alice"; "bob" ];
  let article ?(id = Norm.Article_id.generate ()) author text evidence =
    match Norm.make ~id ~author ~text ~at:10.
            ~evidence:(List.map (fun uri -> { Norm.uri }) evidence) with
    | Ok a -> a
    | Error invalid -> Alcotest.fail (Norm.invalid_to_string invalid)
  in
  let post = Board_types.Post_id.generate () in
  let comment = Board_types.Comment_id.generate () in
  let first = article "alice" "first" [ Board_types.Post_id.to_string post ^ " (notes)" ] in
  let second = article "bob" "second" [] in
  let merged = article "bob" "merged"
      [ "board:" ^ Board_types.Comment_id.to_string comment; "https://example.org" ] in
  let held = article ~id:first.id "alice" "adopted again" [] in
  let path = Masc.World_constitution_store.ledger_path ~base_path in
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_text path (fun out ->
    let put entry =
      Out_channel.output_string out
        (Yojson.Safe.to_string (Masc.World_constitution_wire.entry_to_json entry) ^ "\n")
    in
    put (Norm.Added first);
    put (Norm.Added second);
    put (Norm.Replaced { superseded = [ first.id; second.id ]; article = merged;
                         by = "alice"; at = 11.; reason = Some "both cover the same decision" });
    put (Norm.Removed { id = merged.id; by = "bob"; at = 12.; reason = Some "rescinded" });
    put (Norm.Added first);
    Out_channel.output_string out "\n";
    put (Norm.Removed { id = first.id; by = "unknown"; at = 13.; reason = Some "untrusted" });
    put (Norm.Added second);
    put (Norm.Added held);
    Out_channel.output_string out "\nnot-json\n";
    put (Norm.Added first);
    Out_channel.output_string out "\n";
    put (Norm.Added held));
  let book = read all in
  let rows = book |> member "records" |> to_list in
  let row seq = List.find (fun r -> member "sequence" r |> to_int = seq) rows in
  let check_numbers = Alcotest.(check (list int)) in
  check_numbers "the gap does not revoke a held norm" [ 7; 10 ] (numbers "current" book);
  check_numbers "bad line" [ 11 ] (numbers "unreadableLines" book);
  check_numbers "unknown actor" [ 7 ] (numbers "isolatedLines" book);
  check_numbers "the amendment names both previous editions" [ 1; 2 ] (numbers "previous" (row 3));
  check_numbers "removal points back to the amended text" [ 3 ] (numbers "previous" (row 4));
  check_numbers "no link across isolation" [] (numbers "previous" (row 8));
  check_numbers "no link across an undecodable move" [] (numbers "previous" (row 9));
  check_numbers "links resume after the gap and skip blanks" [ 9 ] (numbers "previous" (row 10));
  Alcotest.(check string) "reason belongs to the remover" "rescinded"
    (row 4 |> member "reason" |> to_string);
  let citations seq = row seq |> member "article" |> member "evidence" |> to_list
      |> List.map (fun ref -> member "boardNodeId" ref |> to_string_option) in
  Alcotest.(check (list (option string))) "literal post" [ Some Graphql_node_ref.(encode (Board (Post post))) ]
    (citations 1);
  Alcotest.(check (list (option string))) "comment and unlinked external text"
    [ Some Graphql_node_ref.(encode (Board (Comment comment))); None ] (citations 3);
  let limited = read (String.equal "alice") in
  Alcotest.(check bool) "partial history is labelled" true (member "restricted" limited |> to_bool);
  check_numbers "a hidden actor cannot make an old edition current" [ 10 ] (numbers "current" limited);
  check_numbers "no hidden author, remover or unresolved subject" [ 1; 5; 8; 9; 10 ]
    (limited |> member "records" |> to_list |> List.map (fun r -> member "sequence" r |> to_int))

let test_world_constitution_unavailable () =
  with_workspace @@ fun ~base_path ~config ->
  mkdir_p (Masc.World_constitution_store.ledger_path ~base_path);
  let open Yojson.Safe.Util in
  let response = exec_ok ~config ~reads_keeper:(Fun.const true) "{ worldConstitution { current } }" in
  Alcotest.(check bool) "unreadable ledger does not become an empty constitution" true
    (response |> member "errors" |> to_list <> [])

(* A folder where the database file should be: the read fails, and does not
   answer as a workspace that has no World Memory yet. *)
let test_an_unreadable_world_memory_is_an_error () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  mkdir_p (Masc.World_memory_db.db_path ~base_path);
  let answer =
    exec_ok ~config ~reads_keeper:(fun _ -> true) "{ worldMemory { state } }"
  in
  match answer |> member "errors" with
  | `List [ error ] ->
      Alcotest.(check bool) "the error names the database" true
        (String.starts_with ~prefix:"world memory db unavailable: "
           (error |> member "message" |> to_string))
  | other ->
      Alcotest.failf "expected one error, got %s" (Yojson.Safe.to_string other)

let test_current_world_proposal_sources () =
  with_workspace @@ fun ~base_path ~config ->
  let module Ledger = Masc.Workspace_memory_ledger in
  let module Types = Masc.Keeper_memory_os_types in
  let module Current = Masc.Keeper_memory_os_current in
  let module World = Masc.World_memory_types in
  let open Yojson.Safe.Util in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  let original = "Only small vessels enter at low tide" in
  let description = "Harbour rule" in
  let keeper_id = "east" in
  let observed = Types.observed ~claim:original ~category:Types.Fact ~now:1.
      ~origin:{ kind = Types.Authored; trace_id = "trace" } in
  let snapshot : Current.t =
    { revision = 1; updated_at = 1.; source = { kind = Current.Explicit_write; trace_id = "trace" }
    ; facts = [ observed ]; change = { added = [ observed ]; removed = []; retained = 0; invalidated = [] } }
  in
  write_raw (Filename.concat keepers_dir "east.toml") "";
  write_raw (Current.path_for_keepers_dir ~keepers_dir ~keeper_id)
    (Yojson.Safe.to_string (Current.to_json snapshot));
  let pending keeper_id claim : Ledger.pending_fact =
    { fact = Ledger.Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex claim }; claim }
  in
  let east = pending "east" original and west = pending "west" original
  and other = pending "other" "Low tide restricts large vessels" in
  let ledger =
    Ledger.apply Ledger.empty ~selected:[ east; west; other ]
      [ { fact = east.fact; decision = Ledger.Create_claim description }
      ; { fact = west.fact; decision = Ledger.Create_claim description }
      ; { fact = other.fact; decision = Ledger.Join_new_claim east.fact } ]
    |> Result.map_error Ledger.apply_error_to_string |> ok_or_fail "classify sources"
  in
  Ledger.save ~base_path ledger |> ok_or_fail "store classifications";
  let fact_id = "wf-harbour" in
  let proposal keeper_id : World.proposal = { keeper_id; source_fact_ids = [ Types.memory_id observed ]; board_threads = [] } in
  let put ~scope provenance =
    Masc.World_memory_facts.put ~base_path ~now:20. ~actor:"east" ~fact_id
      ~claim:"Check the harbour before entering" ~category:Types.Fact ~facets:[] ~scope
      ~provenance ~lifecycle:World.Working
    |> Result.map_error Masc.World_memory_db.error_to_string |> ok_or_fail "write World observation"
  in
  let comparison (fact : World.world_fact) =
    Printf.sprintf {|worldProposal(factId: "%s", revision: %d) {
        factId revision commonClaim proposers {
          keeperId complete members { currentClaim sourceState disposition { kind } }
        }
      }|} fact.fact_id fact.revision
  in
  let read ?(reads_keeper = Fun.const true) fact =
    let query = "{ workspaceMemoryLedger { " ^ comparison fact ^ " } }" in
    let answer = exec_ok ~config ~reads_keeper query in
    Alcotest.(check bool) "proposal read has no errors" true (member "errors" answer = `Null);
    answer |> member "data" |> member "workspaceMemoryLedger" |> member "worldProposal"
  in
  let proposers row = member "proposers" row |> to_list in
  let members row = member "members" row |> to_list in
  let first = put ~scope:"workspace" (World.Proposed_by (proposal "east")) in
  let full = read first in
  let source_id = Types.memory_id observed in
  let allowed = ref [] in
  write_raw (Filename.concat keepers_dir "unrelated.toml") "";
  let statements =
    Masc.Workspace_memory_context.observe_statements ~base_path
      ~reads_keeper:(fun id -> allowed := id :: !allowed; true)
      ~sources:[ keeper_id, source_id; keeper_id, source_id ]
  in
  Alcotest.(check (list string)) "request visits one named store once" [ keeper_id ] !allowed;
  let module Context = Masc.Workspace_memory_context in
  Alcotest.(check bool) "an unrelated Keeper cannot supply the same statement" true
    (statements ~keeper_id ~memory_id:source_id = Context.Available original
     && match statements ~keeper_id:"unrelated" ~memory_id:source_id with
        | Context.Unavailable _ -> true
        | Context.Missing | Context.Available _ -> false);
  Alcotest.(check string) "the classification is distinct from the World wording" description
    (member "commonClaim" full |> to_string);
  let writer = List.hd (proposers full) in
  Alcotest.(check string) "the current statement comes from the Keeper store" original
    (List.hd (members writer) |> member "currentClaim" |> to_string);
  let limited = read ~reads_keeper:(String.equal "east") first in
  let cut = List.hd (proposers limited) in
  Alcotest.(check bool) "an unreadable member takes the whole classification away" true
    (member "commonClaim" limited = `Null && member "complete" cut = `Bool false && members cut = []);
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  write_raw path "not a snapshot";
  let unreadable = List.hd (members (List.hd (proposers (read first)))) in
  Alcotest.(check bool) "a scoped result is never installed as a complete cache hit" true
    (member "sourceState" unreadable = `String "UNAVAILABLE" && member "currentClaim" unreadable = `Null);
  write_raw path (Yojson.Safe.to_string (Current.to_json snapshot));
  let invalidate () = Masc.Graphql_workspace_memory.invalidate_workspace_memory_cache ~base_path () in
  let mixed ~first_field ~last_field ~include_inventory =
    invalidate ();
    (* Once the reader projection begins, the file is no longer readable.
       A second lookup would disagree with the already captured inventory. *)
    let changed = ref false in
    let reads_keeper name =
      if not !changed && String.equal name keeper_id then (
        changed := true;
        write_raw path "keeper no longer readable");
      true
    in
    let query = Printf.sprintf {|
      query Sources($inventory: Boolean!) {
        workspaceMemoryLedger {
          ...Items @skip(if: true)
          %s
          %s
        }
      }
      fragment Items on WorkspaceMemoryLedger {
        rows: claims @include(if: $inventory) { members { currentClaim } }
      }|} first_field last_field
    in
    let answer = Fun.protect ~finally:(fun () ->
      write_raw path (Yojson.Safe.to_string (Current.to_json snapshot));
      invalidate ())
      (fun () -> exec_ok ~config ~reads_keeper
        ~variables_json:(`Assoc [ "inventory", `Bool include_inventory ]) query)
    in
    Alcotest.(check bool) "the store changed during the request" true !changed;
    Alcotest.(check bool) "the mixed read has no errors" true (member "errors" answer = `Null);
    let result = answer |> member "data" |> member "workspaceMemoryLedger" in
    let source = List.hd (members (List.hd (proposers (member "worldProposal" result)))) in
    if include_inventory then (
      let rows = member "rows" result |> to_list |> List.concat_map members in
      Alcotest.(check bool) "classification contains the original source" true
        (List.exists (fun row -> member "currentClaim" row = `String original) rows);
      Alcotest.(check bool) "proposal uses that inventory even after the source changes" true
        (member "currentClaim" source = `String original))
    else
      Alcotest.(check bool) "a skipped inventory still uses only the requested source" true
        (member "rows" result = `Null && member "sourceState" source = `String "UNAVAILABLE")
  in
  let inventory = "... on WorkspaceMemoryLedger { ...Items }" in
  mixed ~first_field:(comparison first) ~last_field:inventory ~include_inventory:true;
  mixed ~first_field:inventory ~last_field:(comparison first) ~include_inventory:true;
  mixed ~first_field:(comparison first) ~last_field:inventory ~include_inventory:false;
  let pair = put ~scope:"workspace" (World.Proposed_by_keepers [proposal "east"; proposal "west"]) in
  Alcotest.(check bool) "stale version yields no sources" true (read first = `Null);
  Alcotest.(check bool) "an unreadable proposer withholds the entire World record" true
    (read ~reads_keeper:(fun name -> name <> "west") pair = `Null);
  let both = read pair in
  Alcotest.(check bool) "identical statements and identical descriptions still name two claims" true
    (member "commonClaim" both = `Null);
  Alcotest.(check (list (triple string bool string))) "membership differs from availability"
    [ "east", true, "PRESENT"; "west", true, "ABSENT" ]
    (List.map (fun p -> member "keeperId" p |> to_string, member "complete" p |> to_bool,
      List.hd (members p) |> member "sourceState" |> to_string) (proposers both));
  let partial = { (proposal "east") with source_fact_ids = [ Types.memory_id observed; "not-in-the-ledger" ] } in
  let current_fact = put ~scope:"workspace" (World.Proposed_by partial) in
  let current = read current_fact in
  let visible = List.hd (proposers current) in
  Alcotest.(check bool) "a partial mapping keeps the visible source without claiming agreement" true
    (List.length (members visible) = 1 && member "complete" visible = `Bool false
     && member "commonClaim" current = `Null);
  (* A request for all rows still resolves every source, including one
     that did not exist when the preceding proposal read was served. *)
  write_raw (Filename.concat keepers_dir "west.toml") "";
  write_raw (Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"west")
    (Yojson.Safe.to_string (Current.to_json snapshot));
  let ledger_rows = exec_ok ~config ~reads_keeper:(Fun.const true)
      "{ workspaceMemoryLedger { status facts { currentClaim sourceState } } }"
    |> member "data" |> member "workspaceMemoryLedger" |> member "facts" |> to_list in
  Alcotest.(check int) "the full view has every classification" 3 (List.length ledger_rows);
  Alcotest.(check int) "the full view saw both current stores" 2
    (List.length (List.filter (fun row -> member "currentClaim" row = `String original) ledger_rows));
  let warm = read current_fact in
  Alcotest.(check bool) "the complete hit preserves partial source membership" true
    (warm = current);
  let private_fact = put ~scope:"keeper:east" (World.Proposed_by (proposal "east")) in
  Alcotest.(check bool) "private facts cannot supply proposal evidence" true (read private_fact = `Null)
;;

let test_world_memory_query () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let query =
    {|{
        worldMemory {
          state
          digest {
            text
            factCount
            digestRevision
            wikiCount
          }
          claims {
            claimId
            claim
            stage
            facets
            revision
            supportingKeepers
          }
          edges {
            fromFactId
            toFactId
            kind
            reason
            createdSeq
          }
          log {
            __typename
            ... on WorldMemoryLogAvailable {
              lastCommittedSeq
            }
            ... on WorldMemoryLogUnavailable {
              error
            }
          }
        }
      }|}
  in
  let run_wm ?(reads_keeper = Fun.const true) () =
    let resp =
      Masc_test_graphql.handle_query ~config
        ~caller:(Masc_test_deps.operator_caller ())
        ~reads_keeper ~allow_mutations:false ~query ()
    in
    (match resp.status with
     | `OK -> ()
     | `Bad_request ->
         Alcotest.failf "worldMemory expected 200 OK, got 400: %s" resp.body);
    let json = Yojson.Safe.from_string resp.body in
    Alcotest.(check bool) "worldMemory no errors" true (member "errors" json = `Null);
    json |> member "data" |> member "worldMemory"
  in
  let missing_wm = run_wm () in
  Alcotest.(check string) "missing state" "MISSING"
    (missing_wm |> member "state" |> to_string);
  Alcotest.(check bool) "missing log is null" true
    (member "log" missing_wm = `Null);
  Alcotest.(check bool) "missing digest is null" true
    (member "digest" missing_wm = `Null);
  let scope_str = "workspace" in
  let scope =
    match Masc.World_memory_types.scope_of_string scope_str with
    | Ok s -> s
    | Error msg -> Alcotest.fail msg
  in
  let unwrap_store label = function
    | Ok v -> v
    | Error err ->
        Alcotest.failf "%s: %s" label
          (Masc.World_memory_db.error_to_string err)
  in
  let claim1 = "Primary port is 8935" in
  let f1 = Masc.World_memory_types.fact_id_of_claim ~scope ~claim:claim1 in
  ignore
    (unwrap_store "upsert f1"
       (Masc.World_memory_facts.put ~base_path ~now:100.
          ~actor:"wm-fixture-keeper" ~fact_id:f1 ~claim:claim1
          ~category:Masc.Keeper_memory_os_types.Fact
          ~facets:[ "ops"; "runtime" ] ~scope:scope_str
          ~provenance:
            (Masc.World_memory_types.Proposed_by
               { keeper_id = "wm-fixture-keeper"; source_fact_ids = [ "local-secret-1" ]; board_threads = [] })
          ~lifecycle:Masc.World_memory_types.Canonical));
  let claim2 = "Primary port is 8935 with TLS" in
  let f2 = Masc.World_memory_types.fact_id_of_claim ~scope ~claim:claim2 in
  ignore
    (unwrap_store "upsert f2"
       (Masc.World_memory_facts.put ~base_path ~now:101.
          ~actor:"helen" ~fact_id:f2 ~claim:claim2
          ~category:Masc.Keeper_memory_os_types.Fact
          ~facets:[ "ops" ] ~scope:scope_str
          ~provenance:
            (Masc.World_memory_types.Proposed_by
               { keeper_id = "helen"; source_fact_ids = [ "local-secret-2" ]; board_threads = [] })
          ~lifecycle:Masc.World_memory_types.Working));
  ignore
    (unwrap_store "add edge"
       (Masc.World_memory_facts.add_edge ~base_path ~now:102.
          ~actor:"helen" ~from_fact_id:f2 ~to_fact_id:f1
          ~kind:Masc.World_memory_types.Refines ~reason:"adds TLS detail"));
  ignore
    (unwrap_store "upsert index"
       (Masc.World_memory_index.put ~base_path ~now:103. ~actor:"wm-fixture-keeper"
          { entry_id = "wiki:ops"
          ; kind = Masc.World_memory_types.Wiki_page
          ; title = "Ops Guide"
          ; uri = "wiki://ops"
          ; summary = "Port configuration"
          ; facets = [ "ops" ]
          ; sha256 = None
          }));
  ignore
    (unwrap_store "commit digest"
       (Masc.World_memory_digest.commit ~base_path ~now:104.
          ~actor:"wm-fixture-keeper" ()));
  let wm = run_wm () in
  Alcotest.(check string) "available state" "AVAILABLE"
    (wm |> member "state" |> to_string);
  let digest = member "digest" wm in
  Alcotest.(check int) "digest factCount" 2 (digest |> member "factCount" |> to_int);
  Alcotest.(check bool) "digestRevision >= 1" true
    (digest |> member "digestRevision" |> to_int >= 1);
  Alcotest.(check int) "digest wikiCount" 1
    (digest |> member "wikiCount" |> to_int);
  let claims = wm |> member "claims" |> to_list in
  let c1 =
    List.find (fun c -> member "claimId" c |> to_string = f1) claims
  in
  Alcotest.(check (list string)) "claim facets" [ "ops"; "runtime" ]
    (c1 |> member "facets" |> to_list |> List.map to_string);
  Alcotest.(check int) "claim revision" 1 (c1 |> member "revision" |> to_int);
  Alcotest.(check (list string)) "a claim names the Keeper who proposed it"
    [ "wm-fixture-keeper" ]
    (c1 |> member "supportingKeepers" |> to_list |> List.map to_string);
  let edges = wm |> member "edges" |> to_list in
  (match edges with
   | [ edge ] ->
       Alcotest.(check string) "edge kind" "REFINES"
         (edge |> member "kind" |> to_string);
       Alcotest.(check bool) "edge createdSeq > 0" true
         (edge |> member "createdSeq" |> to_int > 0)
   | [] | _ :: _ :: _ -> Alcotest.fail "expected one edge");
  let log = member "log" wm in
  Alcotest.(check string) "log is WorldMemoryLogAvailable"
    "WorldMemoryLogAvailable"
    (log |> member "__typename" |> to_string);
  Alcotest.(check bool) "log lastCommittedSeq > 0" true
    (log |> member "lastCommittedSeq" |> to_int > 0);
  let cut = Yojson.Safe.to_string (run_wm ~reads_keeper:(String.equal "helen") ()) in
  Alcotest.(check (pair bool bool))
    "a reader of one Keeper gets its fact and no trace of the other Keeper's"
    (true, false)
    (String_util.contains_substring cut f2, String_util.contains_substring cut f1)

(* 17a. Query.skills answers with one of the two catalog members. Which one
       depends on whether this process has published a snapshot for the
       workspace, so the test selects both and checks the answer is a member. *)
let test_skills_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let query =
    {|{
        skills {
          __typename
          ... on SkillCatalogUnready { state }
          ... on SkillCatalogReady {
            snapshotRevision
            surfaces { __typename }
            shadows { winner { name } shadowed { name } }
            rejections { sourceId packageId kind }
          }
        }
      }|}
  in
  let open Yojson.Safe.Util in
  let json = exec_ok ~config ~allow_mutations:false query in
  Alcotest.(check bool) "no errors" true (member "errors" json = `Null);
  let typename =
    json |> member "data" |> member "skills" |> member "__typename" |> to_string
  in
  Alcotest.(check bool) "a catalog member" true
    (List.mem typename [ "SkillCatalogReady"; "SkillCatalogUnready" ])

(* A Skill whose SKILL.md the catalog refused is listed with the sentence that
   says what to fix. *)
let test_a_rejected_skill_says_why () =
  with_workspace @@ fun ~base_path ~config ->
  let folder = Filename.concat base_path "skills/directory-name" in
  mkdir_p folder;
  write_raw (Filename.concat folder "SKILL.md")
    "---\nname: declared-name\ndescription: A Skill in the wrong folder.\n---\nbody";
  (match
     Masc.Server_skill_snapshot_runtime.refresh_from_observation ~base_path
       (Runtime_config_projection.config_observation
          ~path:(Filename.concat base_path "runtime.toml")
          "[skills]\n\
           resource-read-max-bytes = 16384\n\n\
           [[skills.sources]]\n\
           id = \"workspace\"\n\
           anchor = \"base-path\"\n\
           path = \"skills\"\n\
           access = \"read-write\"\n")
   with
   | Ok _ -> ()
   | Error error ->
       Alcotest.fail (Masc.Server_skill_snapshot_runtime.error_to_string error));
  let open Yojson.Safe.Util in
  Alcotest.(check string) "the refused document and its reason"
    {|[{"sourceId":"workspace","packageId":"directory-name","kind":"DOCUMENT_REJECTED","diagnostics":["SKILL.md name \"declared-name\" does not match directory \"directory-name\""]}]|}
    (exec_ok ~config ~allow_mutations:false
       "{ skills { ... on SkillCatalogReady { rejections { sourceId packageId \
        kind diagnostics } } } }"
     |> member "data" |> member "skills" |> member "rejections"
     |> Yojson.Safe.to_string)

let registered_repository id : Repo_manager_types.repository =
  {
    id;
    name = "MASC";
    url =
      ok_or_fail "address"
        (Repo_manager_types.Git_url.of_string "https://github.com/example/masc");
    local_path = "repos/masc";
    aliases = [];
    default_branch = None;
    keepers = [ "alpha" ];
    status = Repo_manager_types.Active;
    auto_sync = true;
    sync_interval =
      ok_or_fail "interval" (Repo_manager_types.Sync_interval.of_int 420);
    created_at = 1790000000L;
    updated_at = 1790000123L;
  }

let test_repositories_and_repository_pulls_fields () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let repo = registered_repository "repo-b1b" in
  ok_or_fail "save repository" (Repo_store.save_all ~base_path [ repo ]);
  let repos_resp =
    exec_ok ~config
      "{ repositories { id repositoryId name updatedAt } }"
  in
  Alcotest.(check int) "repositories has no errors" 0
    (match repos_resp |> member "errors" with
     | `Null -> 0
     | e -> List.length (to_list e));
  let rows = repos_resp |> member "data" |> member "repositories" |> to_list in
  Alcotest.(check int) "one repository returned" 1 (List.length rows);
  let row = List.hd rows in
  let node_id = Graphql_node_ref.(encode (Repository "repo-b1b")) in
  Alcotest.(check string) "repo id" node_id (row |> member "id" |> to_string);
  let read_node () =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String node_id) ])
      "query Q($id: ID!) { node(id: $id) { ... on Repository { id repositoryId \
       name updatedAt } } }"
  in
  Alcotest.(check string) "node gives the listed row"
    (Yojson.Safe.to_string row)
    (read_node () |> member "data" |> member "node" |> Yojson.Safe.to_string);
  Alcotest.(check string) "repo repositoryId" "repo-b1b"
    (row |> member "repositoryId" |> to_string);
  Alcotest.(check (float 0.0)) "repo updatedAt" 1790000123.0
    (row |> member "updatedAt" |> to_float);
  let error_messages json =
    match json |> member "errors" with
    | `Null -> []
    | errors ->
        to_list errors |> List.map (fun e -> e |> member "message" |> to_string)
  in
  Fs_compat.save_file (Config_dir_resolver.repositories_toml_path ~base_path) "[repository";
  let unreadable_list = exec_ok ~config "{ repositories { id } }" in
  let unreadable_node = read_node () in
  Alcotest.(check bool) "an unreadable file is an error, not a missing one" true
    (error_messages unreadable_list <> []);
  Alcotest.(check (list string)) "node fails as the list does"
    (error_messages unreadable_list) (error_messages unreadable_node);
  ok_or_fail "save repository again" (Repo_store.save_all ~base_path [ repo ]);
  let catalog_path = Config_dir_resolver.repositories_toml_path ~base_path in
  write_raw catalog_path
    (In_channel.with_open_bin catalog_path In_channel.input_all
     ^ "\n[repository.half-written]\ndefault_branch = \"\"\n");
  let listed =
    exec_ok ~config
      "{ repositories { repositoryId status errorMessage updatedAt } }"
    |> member "data" |> member "repositories" |> to_list
  in
  Alcotest.(check (list (pair string string)))
    "a row that is not read is listed beside the others"
    [ ("repo-b1b", "ACTIVE"); ("half-written", "ERROR") ]
    (List.map
       (fun row ->
         ( row |> member "repositoryId" |> to_string
         , row |> member "status" |> to_string ))
       listed);
  Alcotest.(check (list bool)) "its reason names it" [ false; true ]
    (List.map
       (fun row ->
         match row |> member "errorMessage" |> to_string_option with
         | Some reason ->
             String_util.contains_substring reason "repository.half-written."
         | None -> false)
       listed);
  Alcotest.(check (list (option (float 0.0)))) "and it has no time to tell"
    [ Some 1790000123.0; None ]
    (List.map (fun row -> row |> member "updatedAt" |> to_float_option) listed);
  let prev = Masc.Repository_pulls.current () in
  Fun.protect
    ~finally:(fun () -> Masc.Repository_pulls.publish prev)
    (fun () ->
      let pulls_query =
        "{ repositoryPulls { keepers { __typename ... on PullsKeepersNotListed \
         { notListed } ... on PullsKeepersListed { listed } ... on \
         PullsKeepersListFailed { reason } } } }"
      in
      let read_keepers keepers =
        Masc.Repository_pulls.publish
          { Masc.Repository_pulls.initial with keepers };
        let resp = exec_ok ~config pulls_query in
        Alcotest.(check int) "repositoryPulls has no errors" 0
          (match resp |> member "errors" with
           | `Null -> 0
           | e -> List.length (to_list e));
        resp |> member "data" |> member "repositoryPulls" |> member "keepers"
      in
      let not_listed = read_keepers Masc.Repository_pulls.Keepers_not_listed in
      Alcotest.(check string) "not_listed typename" "PullsKeepersNotListed"
        (not_listed |> member "__typename" |> to_string);
      Alcotest.(check bool) "notListed flag" true
        (not_listed |> member "notListed" |> to_bool);
      let listed =
        read_keepers (Masc.Repository_pulls.Keepers_listed [ "secret-keeper" ])
      in
      Alcotest.(check string) "listed typename" "PullsKeepersListed"
        (listed |> member "__typename" |> to_string);
      Alcotest.(check bool) "listed flag" true
        (listed |> member "listed" |> to_bool);
      let failed =
        read_keepers
          (Masc.Repository_pulls.Keepers_list_failed "permission denied")
      in
      Alcotest.(check string) "list_failed typename" "PullsKeepersListFailed"
        (failed |> member "__typename" |> to_string);
      Alcotest.(check string) "list_failed reason" "permission denied"
        (failed |> member "reason" |> to_string))

(* The pull requests of a repository. An author is a Keeper only while the
   Keeper list is read and the names are equal, and a pull request whose reviews
   were not read does not answer that nobody reviewed it. *)
let test_repository_pulls_rows () =
  let module Pulls = Masc.Repository_pulls in
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let repo = registered_repository "masc" in
  ok_or_fail "save repository" (Repo_store.save_all ~base_path [ repo ]);
  let pull ~number ~author ~mergeable ~reviews : Pulls.pull_request =
    { number
    ; draft = false
    ; checks = Pulls.Checks_passing
    ; review = Pulls.Review_waiting
    ; mergeable
    ; author
    ; title = None
    ; head_oid = Some "head"
    ; reviews
    ; opened_by = Pulls.Actor_user "author"
    ; writer_verdicts = reviews
    }
  in
  let review verdict commit_oid : Pulls.latest_review =
    { reviewer = Pulls.Actor_user "reviewer"; verdict; commit_oid = Some commit_oid }
  in
  let read ~truncated reviews = Pulls.Reviews_read { reviews; truncated } in
  let pulls =
    [ pull ~number:1 ~author:(Some "edgar") ~mergeable:Pulls.Mergeable
        ~reviews:
          (read ~truncated:false
             [ review Pulls.Verdict_approved "head" ])
    ; pull ~number:2 ~author:(Some "Edgar") ~mergeable:Pulls.Conflicting
        ~reviews:(read ~truncated:false [ review Pulls.Verdict_approved "old" ])
    ; pull ~number:3 ~author:None ~mergeable:Pulls.Mergeable_unknown
        ~reviews:(read ~truncated:true [])
    ; pull ~number:4 ~author:(Some "edgar") ~mergeable:Pulls.Mergeable
        ~reviews:Pulls.Reviews_not_read
    ]
  in
  let read_from url keepers =
    Pulls.publish
      { Pulls.initial with
        keepers
      ; repositories =
          [ { Pulls.repository_id = "masc"
            ; url
            ; slug = Some "example/masc"
            ; pulls =
                Pulls.Pulls_read { observed_at = 1.; pulls; undecodable = 0 }
            }
          ]
      };
    exec_ok ~config
      "{ repositories { slug pulls { __typename ... on PullsRead { pulls { \
       number keeper mergeable headReview headApproved } } } } }"
    |> member "data" |> member "repositories" |> index 0
  in
  let rows keepers =
    read_from (repo.url :> string) keepers
    |> member "pulls" |> member "pulls" |> to_list
  in
  let keeper row = row |> member "keeper" |> to_string_option in
  let text field row = row |> member field |> to_string in
  let previous = Pulls.current () in
  Fun.protect
    ~finally:(fun () -> Pulls.publish previous)
    (fun () ->
      let listed = rows (Pulls.Keepers_listed [ "edgar" ]) in
      Alcotest.(check (list int)) "every pull request, in order" [ 1; 2; 3; 4 ]
        (List.map (fun row -> row |> member "number" |> to_int) listed);
      Alcotest.(check (list (option string))) "only the exact name is a Keeper"
        [ Some "edgar"; None; None; Some "edgar" ]
        (List.map keeper listed);
      Alcotest.(check (list string)) "whether each one merges"
        [ "MERGEABLE"; "CONFLICTING"; "UNKNOWN"; "MERGEABLE" ]
        (List.map (text "mergeable") listed);
      Alcotest.(check (list string)) "a review counts by its commit alone"
        [ "REVIEWED_ON_HEAD"
        ; "NOT_REVIEWED_ON_HEAD"
        ; "REVIEW_HISTORY_INCOMPLETE"
        ; "UNKNOWN"
        ]
        (List.map (text "headReview") listed);
      Alcotest.(check (list (option bool))) "approval on this commit, older, partial and unread"
        [Some true; Some false; None; None]
        (List.map (fun row -> row |> member "headApproved" |> to_bool_option) listed);
      Alcotest.(check (list (option string)))
        "no author is a Keeper while the Keeper list is unread"
        [ None; None; None; None ]
        (List.map keeper (rows (Pulls.Keepers_list_failed "permission denied")));
      let moved =
        read_from "https://github.com/example/before" (Pulls.Keepers_listed [])
      in
      Alcotest.(check (pair string (option string)))
        "what was read at the address before is not this repository's"
        ("PullsNotRead", None)
        ( moved |> member "pulls" |> member "__typename" |> to_string
        , moved |> member "slug" |> to_string_option ))

let test_cross_entity_edges_and_per_request_memoization () =
  with_workspace @@ fun ~base_path ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Entity graph OK"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
         ~id:"eg-goal-1" ~title:"Entity Graph Goal" ~measure
         ~procedure:"Traverse edges" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let t1 =
    make_test_task ~id:"eg-task-1" ~title:"Awaiting task 1"
      ~created_at:"2026-01-01T00:00:01Z"
      (Masc_domain.AwaitingVerification
         {
           assignee = "eg-keeper";
           started_at = "2026-01-01T00:01:00Z";
           submitted_at = "2026-01-01T00:02:00Z";
           verification_id = "eg-vr-1";
         })
  in
  let t2 =
    make_test_task ~id:"eg-task-2" ~title:"Awaiting task 2"
      ~created_at:"2026-01-01T00:00:02Z"
      (Masc_domain.AwaitingVerification
         {
           assignee = "eg-keeper";
           started_at = "2026-01-01T00:03:00Z";
           submitted_at = "2026-01-01T00:04:00Z";
           verification_id = "eg-vr-2";
         })
  in
  write_test_tasks config [ t1; t2 ];
  Masc_test_deps.write_goal_links config [ "eg-goal-1", [ "eg-task-1"; "eg-task-2" ] ];
  let module Vrr = Masc.Verification_run_registry in
  let vreg = Vrr.global () in
  Vrr.register_running vreg ~verification_id:"eg-vr-1" ~task_id:"eg-task-1"
    ~producer:"eg-keeper" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-1" ~started_at:1700001001.0;
  Vrr.register_running vreg ~verification_id:"eg-vr-2" ~task_id:"eg-task-2"
    ~producer:"eg-keeper" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-2" ~started_at:1700001002.0;
  let module Gvrr = Masc.Goal_verification_run_registry in
  let gvreg = Gvrr.global () in
  let criterion =
    Goal_store.Criterion
      {
        revision = "rev-eg";
        title = "Entity Graph Goal";
        measure;
        procedure = "Traverse edges";
      }
  in
  Gvrr.register_running gvreg ~run_id:"eg-gvr-1" ~goal_id:"eg-goal-1"
    ~request_id:"eg-req-1" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-verifier" ~started_at:1700001003.0;
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  write_raw (Filename.concat keepers_dir "eg-keeper.toml")
    "[keeper]\nname = \"eg-keeper\"\ngroup = \"ops\"\n";
  let agents_dir = Workspace.agents_dir config in
  if not (Sys.file_exists agents_dir) then Unix.mkdir agents_dir 0o755;
  let eg_meta : Masc_domain.agent_meta =
    {
      session_id = "sess-eg";
      agent_type = "mcp";
      pid = None;
      hostname = None;
      tty = None;
      parent_task = None;
      keeper_name = Some "eg-keeper";
      keeper_id = Some "eg-kid-1";
    }
  in
  let eg_agent : Masc_domain.agent =
    {
      id = None;
      name = "eg-client";
      agent_type = "mcp";
      status = Masc_domain.Active;
      capabilities = [ "code" ];
      current_task = Some "eg-task-1";
      session_bound_at = "2026-01-01T00:00:00Z";
      last_seen = "2026-01-01T00:05:00Z";
      meta = Some eg_meta;
    }
  in
  write_raw
    (Filename.concat agents_dir "eg-client.json")
    (Yojson.Safe.to_string (Masc_domain.agent_to_yojson eg_agent));
  let ws_state = Workspace.read_state config in
  Workspace.write_state config
    { ws_state with Masc_domain.active_agents = [ "eg-plain-client" ] };
  let gid = Graphql_node_ref.(encode (Goal "eg-goal-1")) in
  let vr1_id =
    Graphql_node_ref.(encode (Verification_run "eg-vr-1"))
  in
  let vr2_id =
    Graphql_node_ref.(encode (Verification_run "eg-vr-2"))
  in
  let query =
    Printf.sprintf
      {|{
          goalNode: node(id: %S) {
            ... on Goal {
              id
              goalId
              tasks {
                id
                taskId
                goal { id goalId }
                lifecycle {
                  __typename
                  ... on TaskAwaitingVerification {
                    verificationId
                    verificationRun {
                      __typename
                      ... on VerificationRun { id verificationId }
                      ... on VerificationRunUnavailable { reason }
                    }
                  }
                }
              }
            }
          }
          vr1: node(id: %S) {
            ... on VerificationRun {
              id
              verificationId
              task {
                id
                taskId
                lifecycle {
                  __typename
                  ... on TaskAwaitingVerification {
                    verificationRun {
                      __typename
                      ... on VerificationRun { id verificationId }
                      ... on VerificationRunUnavailable { reason }
                    }
                  }
                }
              }
            }
          }
          vr2: node(id: %S) {
            ... on VerificationRun {
              id
              verificationId
              task { id taskId }
            }
          }
          reviewRun: node(id: %S) {
            ... on GoalVerificationReviewRun { goal { id goalId } }
          }
          mcpClients {
            clients {
              name
              keeperGroup { id name keepers }
            }
          }
        }|}
      gid vr1_id vr2_id
      Graphql_node_ref.(encode (Goal_verification_review_run "eg-gvr-1"))
  in
  let load_counts : (string, int) Hashtbl.t = Hashtbl.create 8 in
  let resp =
    Graphql_response_cache.For_testing.with_memo_load_observer
      (fun label ->
        let prev =
          match Hashtbl.find_opt load_counts label with
          | Some n -> n
          | None -> 0
        in
        Hashtbl.replace load_counts label (prev + 1))
      (fun () -> exec_ok ~config query)
  in
  let open Yojson.Safe.Util in
  let data = resp |> member "data" in
  (* Goal -> tasks -> goal + lifecycle.verificationRun *)
  let goal_node = data |> member "goalNode" in
  let goal_tasks = goal_node |> member "tasks" |> to_list in
  Alcotest.(check int) "goal has 2 canonical tasks" 2 (List.length goal_tasks);
  let gt1 =
    List.find (fun r -> r |> member "taskId" |> to_string = "eg-task-1")
      goal_tasks
  in
  Alcotest.(check string) "Goal.tasks[0].id matches Task global id"
    Graphql_node_ref.(encode (Task "eg-task-1"))
    (gt1 |> member "id" |> to_string);
  Alcotest.(check string) "Goal.tasks[0].goal.id round-trips to Goal global id"
    gid
    (gt1 |> member "goal" |> member "id" |> to_string);
  Alcotest.(check string) "TaskAwaitingVerification.verificationRun.id matches"
    vr1_id
    (gt1 |> member "lifecycle" |> member "verificationRun" |> member "id"
     |> to_string);
  (* VerificationRun -> task -> lifecycle -> verificationRun *)
  let vr1 = data |> member "vr1" in
  Alcotest.(check string) "VerificationRun.task.taskId" "eg-task-1"
    (vr1 |> member "task" |> member "taskId" |> to_string);
  Alcotest.(check string) "VerificationRun -> task -> verificationRun round-trip"
    vr1_id
    (vr1 |> member "task" |> member "lifecycle" |> member "verificationRun"
     |> member "id" |> to_string);
  (* GoalVerificationReviewRun -> goal *)
  Alcotest.(check string) "GoalVerificationReviewRun.goal.id" gid
    (data |> member "reviewRun" |> member "goal" |> member "id" |> to_string);
  (* McpClient -> keeperGroup *)
  let clients = data |> member "mcpClients" |> member "clients" |> to_list in
  let eg_c =
    List.find (fun r -> r |> member "name" |> to_string = "eg-client") clients
  in
  Alcotest.(check string) "McpClient.keeperGroup.id"
    Graphql_node_ref.(encode (Keeper_group (Keeper_group_ref.Named "ops")))
    (eg_c |> member "keeperGroup" |> member "id" |> to_string);
  Alcotest.(check (option string)) "McpClient.keeperGroup.name" (Some "ops")
    (eg_c |> member "keeperGroup" |> member "name" |> to_string_option);
  let plain_c =
    List.find (fun r -> r |> member "name" |> to_string = "eg-plain-client")
      clients
  in
  Alcotest.(check bool) "non-keeper McpClient.keeperGroup is null" true
    (plain_c |> member "keeperGroup" = `Null);
  (* Per-request memoization: every entity store loaded AT MOST ONCE! *)
  List.iter
    (fun label ->
      let count =
        match Hashtbl.find_opt load_counts label with
        | Some n -> n
        | None -> 0
      in
      Alcotest.(check int)
        (Printf.sprintf "per-request memoized load count for %s" label)
        1 count)
    [ "goals"
    ; "tasks"
    ; "task_goal_map"
    ; "verification_runs"
    ; "goal_verification_runs"
    ; "keeper_groups"
    ];
  (* An edge whose store read raises fails the field with the detail the
     root of the edge's type names, as node(id:) does. *)
  let failure label = Failure (label ^ " store down") in
  let raising_resp =
    Graphql_response_cache.For_testing.with_memo_load_observer
      (fun label ->
        match label with
        | "verification_runs" | "keeper_groups" -> raise (failure label)
        | _ -> ())
      (fun () ->
        exec_ok ~config
          (Printf.sprintf
             {|{
                 goalNode: node(id: %S) {
                   ... on Goal {
                     tasks {
                       lifecycle {
                         ... on TaskAwaitingVerification {
                           verificationRun { __typename }
                         }
                       }
                     }
                   }
                 }
                 mcpClients { clients { name keeperGroup { id } } }
               }|}
             gid))
  in
  Alcotest.(check (list string)) "each failed edge names its store's failure"
    (List.sort_uniq String.compare
       [ Printexc.to_string (failure "verification_runs")
       ; Printexc.to_string (failure "keeper_groups")
       ])
    (raising_resp |> member "errors" |> to_list
     |> List.map (fun e -> e |> member "message" |> to_string)
     |> List.sort_uniq String.compare);
  let raising_clients =
    raising_resp |> member "data" |> member "mcpClients" |> member "clients"
    |> to_list
  in
  Alcotest.(check (list string)) "the clients still list" [ "eg-client"; "eg-plain-client" ]
    (List.sort String.compare
       (List.filter_map
          (fun c ->
            match c |> member "name" |> to_string with
            | ("eg-client" | "eg-plain-client") as name -> Some name
            | _ -> None)
          raising_clients));
  (* A run whose Task the archive pass moved out of the backlog reaches that
     Task, as node(id:) does. *)
  ok_or_fail "archive a task"
    (Workspace_task_id.append_archive_tasks config
       [ make_test_task ~id:"eg-task-archived" ~title:"Archived task"
           ~created_at:"2026-01-01T00:00:03Z"
           (Masc_domain.Done
              { assignee = "eg-keeper"
              ; completed_at = "2026-01-02T00:00:00Z"
              ; notes = None
              })
       ]);
  Vrr.register_running vreg ~verification_id:"eg-vr-archived"
    ~task_id:"eg-task-archived" ~producer:"eg-keeper"
    ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-3" ~started_at:1700001003.0;
  let archived_resp =
    exec_ok ~config
      (Printf.sprintf
         {|{
             run: node(id: %S) { ... on VerificationRun { task { taskId } } }
             task: node(id: %S) { ... on Task { taskId } }
           }|}
         Graphql_node_ref.(encode (Verification_run "eg-vr-archived"))
         Graphql_node_ref.(encode (Task "eg-task-archived")))
  in
  let archived_data = archived_resp |> member "data" in
  Alcotest.(check (option string)) "node(id:) finds the archived Task"
    (Some "eg-task-archived")
    (archived_data |> member "task" |> member "taskId" |> to_string_option);
  Alcotest.(check (option string)) "VerificationRun.task finds it too"
    (Some "eg-task-archived")
    (archived_data |> member "run" |> member "task" |> member "taskId"
     |> to_string_option)

let test_entity_edge_resolution_budget_caps_cyclic_expansion () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Cyclic cap OK"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
         ~id:"budget-goal-1" ~title:"Cyclic Cap Goal" ~measure
         ~procedure:"Bound cyclic entity edges" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let tasks =
    List.init 15 (fun i ->
      let idx = i + 1 in
      make_test_task
        ~id:(Printf.sprintf "budget-task-%02d" idx)
        ~title:(Printf.sprintf "Budget task %d" idx)
        ~created_at:(Printf.sprintf "2026-01-01T00:00:%02dZ" idx)
        Masc_domain.Todo)
  in
  write_test_tasks config tasks;
  Masc_test_deps.write_goal_links config
    [ "budget-goal-1", List.map (fun (t : Masc_domain.task) -> t.id) tasks ];
  let contains_substr ~needle haystack =
    let nlen = String.length needle in
    let hlen = String.length haystack in
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    nlen = 0 || loop 0
  in
  let has_budget_error resp =
    match resp |> member "errors" with
    | `List errs ->
        List.exists
          (fun e ->
            match e |> member "message" with
            | `String msg ->
                contains_substr ~needle:"entity edge resolution limit exceeded"
                  msg
            | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _
            | `List _ ->
                false)
          errs
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
        false
  in
  let gid = Graphql_node_ref.(encode (Goal "budget-goal-1")) in
  (* Shallow round-trip (15 tasks + 15 goal hops = 30 <= 2000) succeeds. *)
  let shallow_query =
    Printf.sprintf
      {|{ node(id: %S) { ... on Goal { id tasks { id goal { id } } } } }|}
      gid
  in
  let shallow_resp = exec_ok ~config shallow_query in
  Alcotest.(check bool) "shallow round-trip has no errors" true
    (shallow_resp |> member "errors" = `Null);
  Alcotest.(check int) "shallow round-trip returns 15 tasks" 15
    (shallow_resp |> member "data" |> member "node" |> member "tasks"
    |> to_list |> List.length);
  (* Deep cyclic Goal.tasks <-> Task.goal (15 + 225 + 3375 > 2000, depth 7 <= 16)
     must fail closed with the per-request entity edge budget error. *)
  let cyclic_tasks_query =
    Printf.sprintf
      {|{
          node(id: %S) {
            ... on Goal {
              tasks {
                goal {
                  tasks {
                    goal {
                      tasks { id }
                    }
                  }
                }
              }
            }
          }
        }|}
      gid
  in
  let cyclic_tasks_resp = exec_ok ~config cyclic_tasks_query in
  Alcotest.(check bool) "cyclic Goal.tasks trips entity edge budget" true
    (has_budget_error cyclic_tasks_resp)

let save_wiki_page ~config ~now ~slug ~title ~source ~tags ~body () =
  match
    Masc.Wiki_page_save.save ~now ~config ~actor:"tester" ~slug
      { Masc.Wiki_page_save.expected_sha256 = None
      ; expected_revision = None
      ; title = Some title
      ; summary = Some (title ^ " summary")
      ; source = Some source
      ; tags = Some tags
      ; body
      ; note = None
      }
  with
  | Masc.Wiki_page_save.Saved _ -> ()
  | Masc.Wiki_page_save.Conflict_cas _ ->
      Alcotest.failf "wiki fixture %s is there already" slug
  | Masc.Wiki_page_save.Validation_failed message
  | Masc.Wiki_page_save.Unavailable message ->
      Alcotest.fail ("wiki fixture save failed: " ^ message)

let create_wiki_connection_fixture ~base_path ~config =
  let alpha_body = "needle-alpha\n[Beta](beta.md)\n[Gamma](gamma.md)" in
  save_wiki_page ~config ~now:1_700_000_000. ~slug:"alpha" ~title:"Alpha"
    ~source:Masc.Wiki_page.Research ~tags:[ "shared" ] ~body:alpha_body ();
  save_wiki_page ~config ~now:1_700_086_400. ~slug:"beta" ~title:"Beta"
    ~source:Masc.Wiki_page.Observation ~tags:[ "Ops" ]
    ~body:"needle-beta\n[Gamma](gamma.md)" ();
  save_wiki_page ~config ~now:1_700_172_800. ~slug:"gamma" ~title:"Gamma"
    ~source:Masc.Wiki_page.Research ~tags:[ "shared" ] ~body:"needle-gamma" ();
  let gamma_path =
    match Masc.Wiki_pages.load ~base_path with
    | Error msg -> Alcotest.fail ("wiki fixture path read failed: " ^ msg)
    | Ok loaded ->
      (match
         List.find_map
           (function
             | Masc.Wiki_pages.Loaded_readable page when String.equal page.slug "gamma" ->
                 Some page.file
             | Masc.Wiki_pages.Loaded_readable _ | Masc.Wiki_pages.Loaded_unreadable _ -> None)
           loaded
       with
       | Some path -> path
       | None -> Alcotest.fail "wiki fixture gamma is missing")
  in
  alpha_body, gamma_path

let wiki_connection_slugs pages =
  let open Yojson.Safe.Util in
  pages |> member "edges" |> to_list
  |> List.map (fun edge -> edge |> member "node" |> member "slug" |> to_string)

let test_wiki_page_connection_keyset_filters_and_facets () =
  with_workspace @@ fun ~base_path ~config ->
  ignore (create_wiki_connection_fixture ~base_path ~config);
  let open Yojson.Safe.Util in
  let index =
    exec_ok ~config
      {|{
        wikiIndex {
          pagesTotal
          pages(first: 2, sort: UPDATED) {
            totalCount
            edges { cursor node { slug } }
            pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
          }
          tags { tag count }
          sources { source count }
        }
      }|}
    |> member "data" |> member "wikiIndex"
  in
  let first = index |> member "pages" in
  Alcotest.(check int) "every readable page" 3 (index |> member "pagesTotal" |> to_int);
  Alcotest.(check int) "unfiltered connection total" 3 (first |> member "totalCount" |> to_int);
  Alcotest.(check (list string)) "newest two first" [ "gamma"; "beta" ]
    (wiki_connection_slugs first);
  Alcotest.(check bool) "another page exists" true
    (first |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let beta_cursor =
    first |> member "edges" |> to_list |> List.tl |> List.hd |> member "cursor" |> to_string
  in
  let after =
    exec_ok ~config
      ~variables_json:(`Assoc [ "cursor", `String beta_cursor ])
      {|query WikiAfter($cursor: String) {
          wikiIndex { pages(first: 2, after: $cursor, sort: UPDATED) {
            edges { node { slug } }
            pageInfo { hasNextPage hasPreviousPage }
          } }
        }|}
    |> member "data" |> member "wikiIndex" |> member "pages"
  in
  Alcotest.(check (list string)) "after continues without duplication" [ "alpha" ]
    (wiki_connection_slugs after);
  Alcotest.(check bool) "the older page has no successor" false
    (after |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  Alcotest.(check bool) "the older page has a predecessor" true
    (after |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);
  let backward =
    exec_ok ~config
      ~variables_json:(`Assoc [ "cursor", `String beta_cursor ])
      {|query WikiBefore($cursor: String) {
          wikiIndex { pages(last: 1, before: $cursor, sort: UPDATED) {
            edges { node { slug } }
          } }
        }|}
    |> member "data" |> member "wikiIndex" |> member "pages"
  in
  Alcotest.(check (list string)) "before selects the preceding window" [ "gamma" ]
    (wiki_connection_slugs backward);
  let slugs_for query =
    exec_ok ~config query
    |> member "data" |> member "wikiIndex" |> member "pages"
    |> wiki_connection_slugs
  in
  Alcotest.(check (list string)) "title order" [ "alpha"; "beta"; "gamma" ]
    (slugs_for {|{ wikiIndex { pages(first: 3, sort: TITLE) { edges { node { slug } } } } }|});
  Alcotest.(check (list string)) "rank order with slug ties" [ "gamma"; "beta"; "alpha" ]
    (slugs_for {|{ wikiIndex { pages(first: 3, sort: RANK) { edges { node { slug } } } } }|});
  Alcotest.(check (list string)) "tag is case insensitive" [ "beta" ]
    (slugs_for {|{ wikiIndex { pages(first: 3, tag: "OPS") { edges { node { slug } } } } }|});
  Alcotest.(check (list string)) "source is exact" [ "beta" ]
    (slugs_for {|{ wikiIndex { pages(first: 3, source: OBSERVATION) { edges { node { slug } } } } }|});
  Alcotest.(check (list (pair string int))) "facets span the unfiltered wiki"
    [ "Ops", 1; "shared", 2 ]
    (index |> member "tags" |> to_list
     |> List.map (fun row -> row |> member "tag" |> to_string, row |> member "count" |> to_int)
     |> List.sort compare);
  Alcotest.(check (list (pair string int))) "source facets span the unfiltered wiki"
    [ "DIRECT_EXPERIENCE", 0; "RESEARCH", 2; "EXPERIMENT", 0; "OBSERVATION", 1 ]
    (index |> member "sources" |> to_list
     |> List.map (fun row -> row |> member "source" |> to_string, row |> member "count" |> to_int));
  let invalid =
    exec_ok ~config
      {|{ wikiIndex { pages(first: 1, after: "not-a-cursor") { edges { node { slug } } } } }|}
  in
  Alcotest.(check bool) "a malformed cursor is refused" true
    (invalid |> member "errors" |> to_list |> List.length > 0)

(* What these fields read is held in memory behind a lock or comes from files,
   and a worker reads it as the request's own fiber does. The answers are made
   there too: a page of the Wiki, the payloads of a run, the lines of the log. *)
let test_a_worker_answers_what_it_can_read_itself () =
  with_workspace_env @@ fun ~env ~base_path ~config ->
  ignore (create_wiki_connection_fixture ~base_path ~config);
  let runs = Masc.Exact_lane_run_registry.global () in
  let run_id = "answered-on-a-worker" in
  Masc.Exact_lane_run_registry.register_running runs ~run_id
    ~lane:Masc.Exact_lane_run_registry.Librarian ~actor:"worker-answer"
    ~started_at:(Unix.gettimeofday ())
    ~input:(Masc.Exact_lane_run_registry.Exact_input (`Assoc [ ("q", `String "first") ]));
  Log.emit Log.Warn ~module_name:"WorkerAnswer" "one line for the worker";
  let module Channels = Masc.Keeper_slack_channel_names in
  let book = Channels.open_app ~keeper_name:"alpha" ~team_id:"TWORKER" in
  Fun.protect ~finally:(fun () -> Channels.close book) @@ fun () ->
  Channels.remember book ~channel_id:"C0WORKER" ~name:"worker-answers";
  let documents =
    [ {|{ wikiIndex { pagesTotal pages(first: 2, sort: TITLE) {
            edges { node { slug title detail { bodyMarkdown } } } } } }|}
    ; {|{ wikiPages(slugs: ["beta", "missing"]) { slug } wikiLint { pagesTotal } }|}
    ; Printf.sprintf
        {|{ laneRun(runId: "%s") { ... on LaneRunDetailFound { run { runId } inputJson } }
            laneRunsPage(runKind: EXACT_OUTPUT, limit: 200) { runs { runId } } }|}
        run_id
    ; {|{ dashboardLogs(module: "WorkerAnswer", limit: 5) { entries { message } } }|}
    ; {|{ keeperMemoryFacts(keeper: "alpha") { keeper }
          taskInspection(taskId: "missing") { __typename }
          candleLedger { __typename }
          publishedArtifacts { __typename }
          repositories { repositoryId }
          skills { __typename } }|}
    ; {|{ gateSlackAppChannels(keeper: "alpha") { id name }
          keeperAddonSubscriptions { keeperName }
          keeperIdentityConnections(keepers: ["alpha"]) { keeper }
          graphqlHiveStatus { __typename } }|}
    ]
  in
  let answer document =
    exec_ok ~config ~reads_keeper:(fun _ -> true) document |> Yojson.Safe.to_string
  in
  let expected = List.map answer documents in
  with_worker env @@ fun () ->
  List.iter2
    (fun document expected ->
      let jobs = pool_jobs_named "Graphql_api.execute" in
      Alcotest.(check string) ("a worker gives the same answer to " ^ document) expected
        (answer document);
      Alcotest.(check int) ("in one job: " ^ document) 1
        (pool_jobs_named "Graphql_api.execute" - jobs))
    documents expected

(* The Lane Add-on runtime belongs to the main domain, and a tool series is a
   scan with a CPU job of its own. The request's own fiber asks both, once, and
   the job on the worker answers from what they said. *)
let test_the_requests_fiber_asks_first () =
  with_workspace_env @@ fun ~env ~base_path:_ ~config ->
  let readers = ref [] in
  let asked name = readers := (name, Domain.is_main_domain ()) :: !readers in
  let exported (_ : Workspace.config) = asked "add-ons"; [] in
  let tool_series ~since_hours:_ ~width:_ ?utc_offset_min:_ ?tool_name:_ () =
    asked "series";
    Error "no series in this test"
  in
  (* Two documents: a refused series leaves the whole of its answer null. *)
  let answer () =
    List.map
      (fun document ->
        exec_ok ~config ~tool_series document |> Yojson.Safe.to_string)
      [ "{ dashboardTools { tools { name } } runtimeMetrics { __typename } }"
      ; "{ toolSeries(bucket: HOUR) { generatedAt } }"
      ]
  in
  Masc.Graphql_runtime_tools_usage.For_testing.with_lane_addon_exported_tools_reader
    (Some exported)
  @@ fun () ->
  let expected = answer () in
  with_worker env @@ fun () ->
  readers := [];
  let jobs = pool_jobs_named "Graphql_api.execute" in
  Alcotest.(check (list string)) "the answers are the same" expected (answer ());
  Alcotest.(check int) "one job makes each" 2 (pool_jobs_named "Graphql_api.execute" - jobs);
  Alcotest.(check (list (pair string bool))) "each is asked once, on the main domain"
    [ ("add-ons", true); ("series", true) ]
    (List.sort compare !readers)

(* The process keeps a summary it could make, not a refusal. The request keeps
   both, so its job on the worker says what its own fiber was told. *)
let test_a_refused_tool_quality_is_read_once () =
  with_workspace_env @@ fun ~env ~base_path:_ ~config ->
  Masc.Keeper_tool_call_log.reset_for_testing ();
  let answer () =
    exec_ok ~config
      "{ first: toolQuality(windowHours: 3.0) { total } \
         second: toolQuality(windowHours: 3.0) { total } }"
  in
  let expected = answer () in
  Alcotest.(check bool) "there is no ledger to read" true
    Yojson.Safe.Util.(expected |> member "errors" |> to_list <> []);
  with_worker env @@ fun () ->
  let reads = pool_jobs_named "Graphql_tool_quality_cache.read" in
  Alcotest.(check string) "a worker gives the same answer"
    (Yojson.Safe.to_string expected)
    (Yojson.Safe.to_string (answer ()));
  Alcotest.(check int) "the ledger is asked once" 1
    (pool_jobs_named "Graphql_tool_quality_cache.read" - reads)

let test_wiki_page_connection_evicted_cursor_anchor () =
  with_workspace @@ fun ~base_path ~config ->
  let _, gamma_path = create_wiki_connection_fixture ~base_path ~config in
  let open Yojson.Safe.Util in
  let first =
    exec_ok ~config
      {|{ wikiIndex { pages(first: 1, sort: UPDATED) {
            edges { cursor node { slug } }
          } } }|}
    |> member "data" |> member "wikiIndex" |> member "pages"
  in
  let gamma_cursor =
    first |> member "edges" |> to_list |> List.hd |> member "cursor" |> to_string
  in
  Unix.unlink (Filename.concat (Masc.Tool_wiki.wiki_root ~base_path) gamma_path);
  let after =
    exec_ok ~config
      ~variables_json:(`Assoc [ "cursor", `String gamma_cursor ])
      {|query WikiEvictedAfter($cursor: String) {
          wikiIndex { pages(first: 2, after: $cursor, sort: UPDATED) {
            edges { node { slug } }
          } }
        }|}
    |> member "data" |> member "wikiIndex" |> member "pages"
  in
  Alcotest.(check (list string)) "keyset survives anchor eviction" [ "beta"; "alpha" ]
    (wiki_connection_slugs after)

let test_wiki_page_node_batch_search_and_detail () =
  with_workspace @@ fun ~base_path ~config ->
  let alpha_body, _ = create_wiki_connection_fixture ~base_path ~config in
  let open Yojson.Safe.Util in
  let direct =
    exec_ok ~config
      {|{ wikiPage(slug: "alpha") {
            id slug title
            detail {
              bodyMarkdown
              outgoingLinks { kind target }
              backlinks
              lintFindings { subject }
            }
          } }|}
    |> member "data" |> member "wikiPage"
  in
  let alpha_id = direct |> member "id" |> to_string in
  Alcotest.(check string) "detail keeps the body" (alpha_body ^ "\n")
    (direct |> member "detail" |> member "bodyMarkdown" |> to_string);
  Alcotest.(check (list string)) "detail resolves outgoing pages" [ "beta"; "gamma" ]
    (direct |> member "detail" |> member "outgoingLinks" |> to_list
     |> List.map (fun link -> link |> member "target" |> to_string));
  let refetched =
    exec_ok ~config
      ~variables_json:(`Assoc [ "id", `String alpha_id ])
      {|query WikiNode($id: ID!) {
          node(id: $id) {
            __typename
            ... on WikiPage { id slug detail { bodyMarkdown } }
          }
        }|}
    |> member "data" |> member "node"
  in
  Alcotest.(check string) "Node typename" "WikiPage" (refetched |> member "__typename" |> to_string);
  Alcotest.(check string) "Node keeps the canonical id" alpha_id (refetched |> member "id" |> to_string);
  Alcotest.(check string) "Node resolves detail" (alpha_body ^ "\n")
    (refetched |> member "detail" |> member "bodyMarkdown" |> to_string);
  let batch =
    exec_ok ~config
      {|{ wikiPages(slugs: ["beta", "missing", "alpha"]) { id slug title } }|}
    |> member "data" |> member "wikiPages" |> to_list
  in
  Alcotest.(check (list (option string))) "batch preserves order and absence"
    [ Some "beta"; None; Some "alpha" ]
    (List.map (fun page ->
       if page = `Null then None else Some (page |> member "slug" |> to_string)) batch);
  Alcotest.(check string) "batch and detail normalize to one id" alpha_id
    (List.nth batch 2 |> member "id" |> to_string);
  let search =
    exec_ok ~config
      {|{ wikiSearch(query: "needle-alpha") {
            results { page { id slug title } score matchTier snippets { line text } }
          } }|}
    |> member "data" |> member "wikiSearch" |> member "results" |> to_list
  in
  Alcotest.(check int) "one canonical search hit" 1 (List.length search);
  let hit = List.hd search in
  Alcotest.(check string) "search references the same page" alpha_id
    (hit |> member "page" |> member "id" |> to_string);
  Alcotest.(check string) "search keeps its match tier" "WHOLE_QUERY"
    (hit |> member "matchTier" |> to_string);
  let malformed =
    exec_ok ~config {|{ node(id: "not-a-global-id") { id } }|}
    |> member "data" |> member "node"
  in
  Alcotest.(check bool) "malformed Node ids are absent" true (malformed = `Null);
  let old_summary =
    exec_ok ~config {|{ __type(name: "WikiPageSummary") { name } }|}
    |> member "data" |> member "__type"
  in
  Alcotest.(check bool) "the duplicate summary type is gone" true (old_summary = `Null)

(* A reader never takes a page whose file does not read for one that is not
   there. *)
let test_a_missing_wiki_page_is_null () =
  with_workspace @@ fun ~base_path ~config ->
  let (_ : string * string) = create_wiki_connection_fixture ~base_path ~config in
  let open Yojson.Safe.Util in
  let ask slug =
    exec_ok ~config
      ~variables_json:(`Assoc [ "slug", `String slug ])
      {|query Page($slug: String!) { wikiPage(slug: $slug) { slug } }|}
  in
  List.iter
    (fun (label, slug) ->
      let answer = ask slug in
      Alcotest.(check bool) (label ^ " is null") true
        (answer |> member "data" |> member "wikiPage" = `Null);
      Alcotest.(check bool) (label ^ " is no error") true
        (answer |> member "errors" = `Null))
    [ "a page nobody wrote", "missing"; "a name no page can have", "../alpha" ];
  Fs_compat.save_file (Masc.Tool_wiki.page_path ~base_path "gamma") "no frontmatter";
  Alcotest.(check bool) "a page that does not read is an error" true
    (ask "gamma" |> member "errors" |> to_list <> [])

let test_wiki_save_mutation () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let operation =
    {|mutation Save($input: SaveWikiPageInput!) {
        saveWikiPage(input: $input) {
          __typename
          ... on SaveWikiPageSuccess {
            action revision sha256 warnings
            page { id slug revision sha256 detail { bodyMarkdown } }
          }
          ... on SaveWikiPageConflict {
            page { id slug revision detail { bodyMarkdown } }
          }
          ... on SaveWikiPageValidationFailure { message }
          ... on SaveWikiPageUnavailable { message }
        }
      }|}
  in
  let input ?expected_revision ?expected_sha256 ?(source = "RESEARCH") ?(body = "second") slug =
    `Assoc
      ([ "slug", `String slug
       ; "title", `String (slug ^ " title")
       ; "summary", `String (slug ^ " summary")
       ; "source", `String source
       ; "tags", `List [ `String "ops" ]
       ; "body", `String body
       ; "note", `String "mutation test"
       ]
       @ (match expected_revision with
          | None -> []
          | Some revision -> [ "expectedRevision", `Int revision ])
       @ (match expected_sha256 with
          | None -> []
          | Some sha -> [ "expectedSha256", `String sha ]))
  in
  let save ?(caller = Masc_test_deps.operator_caller ()) value =
    exec_ok ~config ~caller ~variables_json:(`Assoc [ "input", value ]) operation
    |> member "data" |> member "saveWikiPage"
  in
  let created = save (input ~body:"first" "relay-save") in
  Alcotest.(check string) "create returns success" "SaveWikiPageSuccess"
    (created |> member "__typename" |> to_string);
  Alcotest.(check string) "create action" "CREATED" (created |> member "action" |> to_string);
  Alcotest.(check int) "create revision" 1 (created |> member "revision" |> to_int);
  Alcotest.(check string) "create returns canonical detail" "first\n"
    (created |> member "page" |> member "detail" |> member "bodyMarkdown" |> to_string);
  let created_sha = created |> member "sha256" |> to_string in
  Alcotest.(check string) "the digest of the write is the page's" created_sha
    (created |> member "page" |> member "sha256" |> to_string);
  let without_cas = save (input "relay-save") in
  Alcotest.(check string) "update without CAS conflicts" "SaveWikiPageConflict"
    (without_cas |> member "__typename" |> to_string);
  Alcotest.(check int) "conflict includes current page" 1
    (without_cas |> member "page" |> member "revision" |> to_int);
  Alcotest.(check string) "conflict includes current body" "first\n"
    (without_cas |> member "page" |> member "detail" |> member "bodyMarkdown" |> to_string);
  let stale =
    save
      (input ~expected_revision:1
         ~expected_sha256:Agent_core_sha256.(to_hex (digest_string "stale"))
         "relay-save")
  in
  Alcotest.(check string) "stale CAS conflicts" "SaveWikiPageConflict"
    (stale |> member "__typename" |> to_string);
  let malformed = save (input ~expected_revision:1 ~expected_sha256:"stale" "relay-save") in
  Alcotest.(check string) "a malformed digest does not read as a changed page"
    "SaveWikiPageValidationFailure" (malformed |> member "__typename" |> to_string);
  Alcotest.(check bool) "the malformed value is named" true
    (String_util.contains_substring (malformed |> member "message" |> to_string)
       "expectedSha256");
  let updated = save (input ~expected_revision:1 ~expected_sha256:created_sha "relay-save") in
  Alcotest.(check string) "valid update succeeds" "SaveWikiPageSuccess"
    (updated |> member "__typename" |> to_string);
  Alcotest.(check string) "update action" "UPDATED" (updated |> member "action" |> to_string);
  Alcotest.(check int) "update revision" 2 (updated |> member "revision" |> to_int);
  Alcotest.(check string) "update returns new body" "second\n"
    (updated |> member "page" |> member "detail" |> member "bodyMarkdown" |> to_string);
  let updated_sha = updated |> member "sha256" |> to_string in
  let changed_source =
    save (input ~source:"OBSERVATION" ~expected_revision:2 ~expected_sha256:updated_sha "relay-save")
  in
  Alcotest.(check string) "source change is validation failure" "SaveWikiPageValidationFailure"
    (changed_source |> member "__typename" |> to_string);
  let invalid_body = save (input ~body:"" ~expected_revision:2 ~expected_sha256:updated_sha "relay-save") in
  Alcotest.(check string) "empty body is validation failure" "SaveWikiPageValidationFailure"
    (invalid_body |> member "__typename" |> to_string);
  let unexpected_create_cas = save (input ~expected_revision:1 "other") in
  Alcotest.(check string) "create with CAS conflicts" "SaveWikiPageConflict"
    (unexpected_create_cas |> member "__typename" |> to_string);
  Alcotest.(check bool) "create conflict has no current page" true
    (unexpected_create_cas |> member "page" = `Null);
  let player =
    { (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.role = Masc_domain.Player }
  in
  let denied =
    exec_ok ~config ~caller:player
      ~variables_json:(`Assoc [ "input", input "denied" ]) operation
  in
  Alcotest.(check bool) "player receives FORBIDDEN" true
    (denied |> member "errors" |> to_list |> List.exists (fun error ->
       error |> member "extensions" |> member "code" |> to_string = "FORBIDDEN"));
  let get_refusal =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~variables_json:(`Assoc [ "input", input "get-refusal" ])
      ~query:operation ()
  in
  Alcotest.(check bool) "GET refuses mutation" true (get_refusal.status = `Bad_request);
  let root = Masc.Tool_wiki.wiki_root ~base_path in
  Unix.rename root (root ^ ".bak");
  let descriptor = Unix.openfile root [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600 in
  Unix.close descriptor;
  let unavailable = save (input "unavailable") in
  Alcotest.(check string) "storage failure is typed" "SaveWikiPageUnavailable"
    (unavailable |> member "__typename" |> to_string)

let suites =
  let open Alcotest in
  [ ( "wiki"
    , [ test_case "Connection keyset filters facets and malformed cursors" `Quick
            test_wiki_page_connection_keyset_filters_and_facets
      ; test_case "Connection cursor survives anchor eviction" `Quick
            test_wiki_page_connection_evicted_cursor_anchor
      ; test_case "canonical Node batch search and nested detail" `Quick
            test_wiki_page_node_batch_search_and_detail
      ; test_case "a missing page is null and an unreadable one an error" `Quick
            test_a_missing_wiki_page_is_null
      ; test_case "CAS save mutation, validation, authorization and storage outcomes" `Quick
            test_wiki_save_mutation
      ] )
  ; ( "worker"
    , [ test_case "answers what it can read itself" `Quick
            test_a_worker_answers_what_it_can_read_itself
      ; test_case "answers from what the request's fiber asked first" `Quick
            test_the_requests_fiber_asks_first
      ; test_case "asks once for a tool quality it is refused" `Quick
            test_a_refused_tool_quality_is_read_once
      ] )
  ; ( "worldConstitution"
    , [ test_case "amendment lineage, roster, citations and read scope" `Quick test_world_constitution
      ; test_case "ledger read failure" `Quick test_world_constitution_unavailable
      ] )
  ; ( "worldMemory"
    , [ test_case "renders log union, digest counts, claim facets/revision/supporting Keepers, and edge createdSeq"
            `Quick test_world_memory_query
      ; test_case "traces each current proposal through the reader's visible ledger"
            `Quick test_current_world_proposal_sources
      ; test_case "an unreadable database is an error, not an empty memory"
            `Quick test_an_unreadable_world_memory_is_an_error
      ] )
  ; ( "repositories"
    , [ test_case "exposes updatedAt and RepositoryPulls.keepers union"
            `Quick test_repositories_and_repository_pulls_fields
      ; test_case "a repository gives its pull requests with Keepers and reviews" `Quick
            test_repository_pulls_rows
      ] )
  ; ( "skills"
    , [ test_case "answers with a catalog member" `Quick test_skills_query
      ; test_case "a rejected Skill says why" `Quick
            test_a_rejected_skill_says_why
      ] )
  ; ( "entityGraph"
    , [ test_case "cross-entity edges (Goal<->Task<->VerificationRun, GoalVerificationReviewRun->Goal, McpClient->KeeperGroup) and per-request memoization"
            `Quick test_cross_entity_edges_and_per_request_memoization
      ; test_case "per-request entity edge budget caps cyclic Goal.tasks expansion"
            `Quick test_entity_edge_resolution_budget_caps_cyclic_expansion
      ] )
  ]
