open Alcotest
open Masc

(* An attached service's answer, in the shape [Keeper_identity_tools] writes
   down when a Keeper attaches. *)
let provider () =
  let declaration =
    {|
id = "atlassian"
label = "Atlassian"
mcp_url = "https://mcp.atlassian.com/v2/mcp"
access_token_env = "ATLASSIAN_ACCESS_TOKEN"
expires_at_env = "ATLASSIAN_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.atlassian/refresh_token"
renew_before_sec = 600
|}
  in
  match Keeper_oauth_provider.load ~file_name:"atlassian" ~contents:declaration with
  | Ok provider -> provider
  | Error e ->
    failf "the declaration must parse: %s" (Keeper_oauth_provider.error_to_string e)
;;

(* Wide enough that the schemas are what costs, which is the thing being
   moved off the wire. *)
let wide_input_schema =
  `Assoc
    [ "type", `String "object"
    ; ( "properties"
      , `Assoc
          (List.init 12 (fun i ->
             ( Printf.sprintf "field_%d" i
             , `Assoc
                 [ "type", `String "string"
                 ; ( "description"
                   , `String
                       "A parameter whose description is the sort of prose an \
                        attached service writes for every field it takes." )
                 ] ))) )
    ]
;;

let offered ?(input_schema = wide_input_schema) tools =
  let catalog =
    { Keeper_identity_tools.provider_id = "atlassian"
    ; provider_label = "Atlassian"
    ; discovered_at = 0.0
    ; tools =
        List.map
          (fun (name, description) ->
             { Mcp_client.name; output = Mcp_output_contract.empty; description; input_schema; read_only = Some true })
          tools
    }
  in
  (Keeper_identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider:(provider ()) catalog)
    .Keeper_identity_tools.offered
;;

(* [build] stands in for the Gate wrapper the bundle supplies: what the
   listing does with the tool is the subject here, not what the tool does. *)
let build (offer : Keeper_identity_tools.offered_tool) =
  Agent_core.Tool.of_schema
    offer.Keeper_identity_tools.schema
    (Agent_core.Tool.ignoring_execution_env (fun _ ->
       Ok { Agent_core.Types.content = offer.Keeper_identity_tools.remote_name
          ; content_blocks = None; _meta = None
          }))
;;

module Load_receipts = Keeper_tool_load_receipts

let trace_id value =
  match Keeper_id.Trace_id.of_string value with
  | Ok id -> id
  | Error reason -> fail reason
;;

let task_id value =
  match Keeper_id.Task_id.of_string value with
  | Ok id -> id
  | Error reason -> fail reason
;;

let receipt_surface offering =
  List.map
    (fun (offer : Keeper_identity_tools.offered_tool) ->
       { Load_receipts.source =
           Attached
             { provider_id = offer.provider.id
             ; endpoint = offer.provider.mcp_url
             ; remote_name = offer.remote_name
             }
       ; schema = offer.schema
       })
    offering
;;

let restored_receipts ~source ~target =
  match Load_receipts.restore ~source ~target with
  | Ok restored -> restored
  | Error error -> fail (Load_receipts.error_to_string error)
;;

let make_receipts
      ?(trace = "search-test")
      ?task
      ?(keeper_turn = 1)
      ?(compaction_epoch = Load_receipts.No_epoch)
      ?current_compaction_epoch
      ?current_task_id
      ~context
      offering
  =
  let current_task_id =
    match current_task_id with Some read -> read | None -> fun () -> Ok task
  in
  let current_compaction_epoch =
    Option.value current_compaction_epoch ~default:(fun () -> compaction_epoch)
  in
  Load_receipts.create
    ~restored:(restored_receipts ~source:context ~target:context)
    ~trace_id:(trace_id trace)
    ~task_id:task
    ~keeper_turn
    ~current_compaction_epoch
    ~current_task_id
    ~surface:(receipt_surface offering)
;;

(* Persisted hashes are an upgrade boundary: a changed encoding would retire
   successfully loaded tools even when the offered surface has not changed. *)
let bind_digest_surface context surface =
  Load_receipts.create
    ~restored:(restored_receipts ~source:context ~target:context)
    ~trace_id:(trace_id "digest-compat")
    ~task_id:None
    ~keeper_turn:2
    ~current_compaction_epoch:(fun () -> Load_receipts.No_epoch)
    ~current_task_id:(fun () -> Ok None)
    ~surface
;;

let stored_load_snapshot context =
  match
    Agent_core.Context.get_session
      context "keeper_tool_loads_within_compaction_epoch"
  with
  | Some snapshot -> snapshot
  | None -> fail "binding must persist its load scope"
;;

let stored_surface_digest surface =
  let context = Agent_core.Context.create_sync () in
  ignore (bind_digest_surface context surface);
  Yojson.Safe.Util.(stored_load_snapshot context |> member "surface_sha256" |> to_string)
;;

let digest_builtin schema : Load_receipts.surface_entry =
  { source = Load_receipts.Builtin; schema }
;;

let digest_attached schema : Load_receipts.surface_entry =
  { source = Load_receipts.Attached
      { provider_id = "provider-a"; endpoint = "https://fixture.invalid/mcp"
      ; remote_name = "inspect" }
  ; schema
  }
;;

let digest_input_schema ?strict input_schema =
  match Agent_core.Types.tool_schema_of_input_schema ?strict
    ~name:"remote.inspect" ~description:"" ~input_schema () with
  | Ok schema -> schema
  | Error reason -> fail reason
;;

let digest_golden_attached () =
  digest_input_schema ~strict:true
    (`Assoc [ "type", `String "object"; "properties", `Assoc []
            ; "additionalProperties", `Bool false ])
  |> digest_attached
;;

(* Independent legacy whole-list serializer, using the real private schema
   converter. The candidate hashes per-entry chunks instead. *)
let legacy_surface_digest surface =
  `List (List.map (fun ({ source; schema } : Load_receipts.surface_entry) ->
    let identity = match source with
      | Load_receipts.Builtin -> `Assoc [ "kind", `String "builtin" ]
      | Load_receipts.Attached { provider_id; endpoint; remote_name } ->
        `Assoc [ "kind", `String "attached"; "provider_id", `String provider_id
               ; "endpoint", `String endpoint; "remote_name", `String remote_name ]
    in
    `Assoc [ "source", identity; "schema", Agent_core.Types.tool_schema_to_json schema ]) surface)
  |> Yojson.Safe.sort |> Yojson.Safe.to_string
  |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex
;;

let test_surface_digest_preserves_legacy_bytes () =
  let builtin = Agent_core.Types.tool_schema_of_params
    ~name:"noop" ~description:"" ~parameters:[] () |> digest_builtin in
  let attached = digest_golden_attached () in
  List.iter (fun (label, surface, expected) ->
    check string label expected (stored_surface_digest surface))
    [ "empty canonical bytes", [], "4f53cda18c2baa0c0354bb5f9a3ecbe5ed12ab4d8e11ba873c2f11161202b945"
    ; "builtin canonical bytes", [ builtin ], "11f42a0e73778149cc9fb0b5c9d6c7f768cf47c364da3d697b66b0f8a3ff67d3"
    ; "attached canonical bytes", [ attached ], "60bb24bfdcb8814dec7cab1de724320708a887242a303f86f351178c77e6133b"
    ];
  let input =
    [ "type", `String "object"
    ; "properties", `Assoc [ "value", `Assoc
        [ "type", `String "number"; "minimum", `Int 1; "maximum", `Int 9 ] ]
    ; "required", `List [ `String "value" ]; "additionalProperties", `Bool false
    ; "$defs", `Assoc [ "nested", `Assoc [ "enum", `List [ `String "a"; `String "b" ] ] ]
    ] in
  let constrained = digest_input_schema ~strict:false (`Assoc input) |> digest_attached in
  let reordered = digest_input_schema ~strict:false (`Assoc (List.rev input)) |> digest_attached in
  let description = Agent_core.Types.tool_schema_of_params
    ~name:"description.case" ~description:("quote\" slash\\ controls\000 한글 " ^ String.make 4096 'x')
    ~parameters:[] () |> digest_builtin in
  let moved = { attached with source = Load_receipts.Attached
      { provider_id = "provider-b"; endpoint = "https://other.invalid/mcp"
      ; remote_name = "other" } } in
  List.iteri (fun index surface ->
    check string (Printf.sprintf "typed legacy surface %d" index)
      (legacy_surface_digest surface) (stored_surface_digest surface))
    [ [ builtin; attached ]; [ attached; builtin ]; [ builtin; builtin; attached ]
    ; [ constrained ]; [ reordered ]; [ description; constrained; moved ]
    ; List.init 32 (fun index -> if index mod 2 = 0 then constrained else description)
    ];
  check string "object field permutation keeps the stored scope"
    (stored_surface_digest [ constrained ]) (stored_surface_digest [ reordered ]);
  check bool "surface order remains meaningful" false
    (String.equal (stored_surface_digest [ builtin; attached ])
       (stored_surface_digest [ attached; builtin ]))
;;

(* Jobs a pool worker took under [name]. Work run in place is not counted. *)
let pool_jobs_named name =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
       match member lane json with
       | `Null -> acc
       | lane_json ->
         List.fold_left
           (fun acc entry ->
              if String.ends_with ~suffix:name (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
           acc
           (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]
;;

let test_surface_digest_is_one_pool_job () =
  let surface = [ digest_golden_attached () ] in
  let in_place = stored_surface_digest surface in
  let name = "Keeper_tool_load_receipts.surface_digest" in
  let on_pool, jobs =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let previous_pool = Domain_pool_ref.get () in
    Fun.protect
      ~finally:(fun () ->
        match previous_pool with
        | None -> Domain_pool_ref.clear_for_tests ()
        | Some pool -> Domain_pool_ref.set pool)
    @@ fun () ->
    Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
    let before = pool_jobs_named name in
    let digest = stored_surface_digest surface in
    digest, pool_jobs_named name - before
  in
  check string "the pool computes the same scope" in_place on_pool;
  check int "one bind is one pool job" 1 jobs
;;

let stored_load_context () =
  let context = Agent_core.Context.create_sync () in
  Agent_core.Context.set_session context "keeper_tool_loads_within_compaction_epoch"
    (`Assoc
      [ "trace_id", `String "digest-compat"; "task_id", `Null
      ; "surface_sha256", `String "60bb24bfdcb8814dec7cab1de724320708a887242a303f86f351178c77e6133b"
      ; "compaction_epoch", `Assoc [ "kind", `String "none" ]
      ; "pending", `List [ `Assoc
          [ "name", `String "remote.inspect"; "keeper_turn", `Int 1
          ; "tool_use_id", `String "legacy-load"; "turn", `Int 1; "planned_index", `Int 0 ] ]
      ]);
  context
;;

let test_stored_digest_keeps_outstanding_load () =
  let context = stored_load_context () in
  let attached = digest_golden_attached () in
  let receipts = bind_digest_surface context [ attached ] in
  check (list string) "the stored load crosses the turn unchanged"
    [ "remote.inspect" ] (Load_receipts.pending_names receipts);
  let moved = { attached with source = Load_receipts.Attached
      { provider_id = "provider-a"; endpoint = "https://other.invalid/mcp"
      ; remote_name = "inspect" } } in
  let changed = bind_digest_surface context [ moved ] in
  check (list string) "changed identity retires the old load" []
    (Load_receipts.pending_names changed);
  let returned = bind_digest_surface context [ attached ] in
  check (list string) "returning cannot revive the retired load" []
    (Load_receipts.pending_names returned)
;;

(* The one-turn lifetime kept its loads under another key. That state is
   not read: a Keeper with a load stored there asks for the tool again. *)
let test_one_turn_key_is_not_read () =
  let context = Agent_core.Context.create_sync () in
  Agent_core.Context.set_session context "keeper_outstanding_tool_loads"
    (`Assoc
      [ "trace_id", `String "digest-compat"; "task_id", `Null
      ; "surface_sha256", `String "60bb24bfdcb8814dec7cab1de724320708a887242a303f86f351178c77e6133b"
      ; "pending", `List [ `Assoc
          [ "name", `String "remote.inspect"; "keeper_turn", `Int 1
          ; "tool_use_id", `String "one-turn-load"; "turn", `Int 1; "planned_index", `Int 0 ] ]
      ]);
  let receipts = bind_digest_surface context [ digest_golden_attached () ] in
  check (list string) "nothing is outstanding" [] (Load_receipts.pending_names receipts)
;;

let test_surface_serializer_error_preserves_context () =
  let context = stored_load_context () in
  let receipts = bind_digest_surface context [ digest_golden_attached () ] in
  let before = stored_load_snapshot context in
  let invalid = digest_input_schema (`Assoc
      [ "type", `String "object"; "x-nonfinite", `Float (0. /. 0.) ]) |> digest_attached in
  (match bind_digest_surface context [ invalid ] with
   | _ -> fail "a serializer error must not return a newly bound scope"
   | exception Yojson.Json_error message ->
     check string "original serializer failure" "NaN value not allowed in standard JSON" message);
  check bool "failed digest does not publish Context" true
    (before = stored_load_snapshot context);
  check (list string) "existing outstanding loads remain readable"
    [ "remote.inspect" ] (Load_receipts.pending_names receipts)
;;

let placement
      ?(agent_cell = ref None)
      ?(history = [])
      ?(conversation = Keeper_identity_tool_search.conversation_of_history history)
      ?(placement_policy = Keeper_identity_tool_search.History_carry)
      ?receipts
      offering
  =
  let receipts =
    match receipts with
    | Some receipts -> receipts
    | None -> make_receipts ~context:(Agent_core.Context.create_sync ()) offering
  in
  Keeper_identity_tool_search.make
    ~placement_policy
    ~keeper_name:"search-test"
    { Keeper_identity_tool_search.deferred =
        List.map
          (fun (offer : Keeper_identity_tools.offered_tool) ->
             let tool = build offer in
             { Keeper_identity_tool_search.tool
             ; summary =
                 Keeper_identity_tool_search.summary_of
                   tool.Agent_core.Tool.schema.description
             })
          offering
    ; agent_cell
    ; conversation
    ; receipts
    }
;;

let search ?agent_cell ?history ?receipts offering =
  Option.map
    (fun (p : Keeper_identity_tool_search.placement) ->
       p.Keeper_identity_tool_search.tool)
    (placement ?agent_cell ?history ?receipts offering)
;;

let the_tool offering =
  match search offering with
  | Some tool -> tool
  | None -> fail "an attached service was offered and produced no tool"
;;

let invocation ?(turn = 0) ?(planned_index = 0) id =
  Agent_core.Tool_contract.Invocation.create
    ~tool_use_id:id
    ~turn
    ~schedule:
      { planned_index
      ; batch_index = 0
      ; batch_size = 1
      ; execution_mode = Agent_core.Tool_contract.Concurrent
      }
    ~completion:Agent_core.Tool_contract.Continue_after_success
;;

let execute tool input =
  Agent_core.Tool.execute ~invocation:(invocation "toolu_execute") tool input
;;

let contains haystack needle =
  let n = String.length haystack
  and m = String.length needle in
  let rec at i = i + m <= n && (String.sub haystack i m = needle || at (i + 1)) in
  at 0
;;

(* Truncating a summary must not leave a half-written character behind. *)
let valid_utf8 s =
  let n = String.length s in
  let rec continuations i width k =
    k >= width || (Char.code s.[i + k] land 0xC0 = 0x80 && continuations i width (k + 1))
  in
  let rec scan i =
    if i >= n
    then true
    else (
      let byte = Char.code s.[i] in
      let width =
        if byte < 0x80
        then 1
        else if byte land 0xE0 = 0xC0
        then 2
        else if byte land 0xF0 = 0xE0
        then 3
        else if byte land 0xF8 = 0xF0
        then 4
        else 0
      in
      width > 0 && i + width <= n && continuations i width 1 && scan (i + width))
  in
  scan 0
;;

let names_input names =
  `Assoc [ "names", `List (List.map (fun n -> `String n) names) ]
;;

let test_nothing_attached_offers_no_tool () =
  check bool "no tool" true (Option.is_none (search []))
;;

let test_the_listing_names_every_attached_tool () =
  let offering = offered [ "jira_search", "Search issues"; "page_create", "Make a page" ] in
  let tool = the_tool offering in
  let description = tool.Agent_core.Tool.schema.description in
  check string "rediscovery order does not change the wire description" description
    (the_tool (List.rev offering)).Agent_core.Tool.schema.description;
  check bool "withdrawing a tool still changes the listing" false
    (String.equal description
       (the_tool (offered [ "jira_search", "Search issues" ])).Agent_core.Tool.schema.description);
  let mentions needle = contains description needle in
  check string "one name for the whole surface" "keeper_tool_search"
    tool.Agent_core.Tool.schema.name;
  check bool "the first is named" true (mentions "atlassian_jira_search");
  check bool "the second is named" true (mentions "atlassian_page_create");
  check bool "its summary is not on the wire" false (mentions "Search issues")
;;

(* The instructions half of what the model reads is declared in
   config/tools/keeper_tool_search.toml, and only the listing is built in
   OCaml. A wiring that dropped the declared half would still name every tool
   and still pass the test above, while telling the model nothing about how to
   ask for one. *)
let test_the_declared_prose_reaches_the_model () =
  let tool = the_tool (offered [ "jira_search", "Search issues" ]) in
  let description = tool.Agent_core.Tool.schema.description in
  let declared = Tools.identity_tool_search_schema.Masc_domain.description in
  check bool "the declaration is not empty" true (String.length declared > 0);
  check
    bool
    "the model reads the declared instructions before the listing"
    true
    (String.length description >= String.length declared
     && String.equal (String.sub description 0 (String.length declared)) declared);
  check
    bool
    "and they say how to name a tool"
    true
    (contains declared "names")
;;

(* The point of the listing is the bytes. A description that carried the
   argument schemas would name the tools and save nothing. *)
let test_the_listing_costs_less_than_the_schemas () =
  let offering =
    offered (List.init 40 (fun i -> Printf.sprintf "tool_%d" i, "Does a thing to a record"))
  in
  let full =
    List.fold_left
      (fun total (offer : Keeper_identity_tools.offered_tool) ->
         total
         + String.length
             (Yojson.Safe.to_string
                (Agent_core.Types.tool_schema_to_json offer.Keeper_identity_tools.schema)))
      0
      offering
  in
  let listing =
    String.length
      (Yojson.Safe.to_string
         (Agent_core.Types.tool_schema_to_json (the_tool offering).Agent_core.Tool.schema))
  in
  check bool
    (Printf.sprintf "listing %d bytes against %d of schemas" listing full)
    true
    (listing * 4 < full)
;;

let test_a_named_tool_becomes_callable_in_the_running_agent () =
  Eio_main.run
  @@ fun env ->
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~net:env#net
      ()
  in
  let agent_cell = ref (Some agent) in
  let tool =
    match search ~agent_cell (offered [ "jira_search", "Search issues" ]) with
    | Some tool -> tool
    | None -> fail "expected a listing tool"
  in
  check bool "the attached tool is not callable before it is asked for" false
    (Agent_core.Tool_set.mem "atlassian_jira_search" (Agent_core.Agent.tools agent));
  (match execute tool (names_input [ "atlassian_jira_search" ]) with
   | Ok { content; _ } ->
     check bool "the answer names what was loaded" true
       (String.length content > 0 && content <> "")
   | Error e -> failf "loading a named tool failed: %s" e.Agent_core.Types.message);
  check bool "the attached tool is callable afterwards" true
    (Agent_core.Tool_set.mem "atlassian_jira_search" (Agent_core.Agent.tools agent))
;;

let test_an_already_callable_tool_is_not_reported_missing () =
  Eio_main.run @@ fun env ->
  let agent = Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model") ~net:env#net () in
  let existing = List.hd (offered ["plan", "Record the execution plan"]) |> build in
  Agent_core.Agent.extend_tools agent [existing];
  let listing = match search ~agent_cell:(ref (Some agent))
      (offered ["jira_search", "Search issues"]) with
    | Some tool -> tool | None -> fail "expected listing" in
  (match execute listing (names_input ["atlassian_plan"]) with
   | Error e -> failf "existing callable refused: %s" e.Agent_core.Types.message
   | Ok {content; _} -> check string "reports existing capability"
       "already callable:\n- atlassian_plan: Record the execution plan" content);
  check int "lookup did not install another tool" 1
    (Agent_core.Tool_set.size (Agent_core.Agent.tools agent));
  match execute existing (`Assoc []) with
  | Ok {content; _} -> check string "original callable still executes" "plan" content
  | Error e -> fail e.Agent_core.Types.message
;;

let test_a_name_that_is_not_offered_is_refused () =
  Eio_main.run
  @@ fun env ->
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~net:env#net
      ()
  in
  let tool =
    match
      search ~agent_cell:(ref (Some agent)) (offered [ "jira_search", "Search issues" ])
    with
    | Some tool -> tool
    | None -> fail "expected a listing tool"
  in
  match execute tool (names_input [ "atlassian_nothing_like_it" ]) with
  | Ok { content; _ } -> failf "an unoffered name was accepted: %s" content
  | Error e ->
    check bool "the model can try again" true e.Agent_core.Types.recoverable;
    check bool "and is told which name" true
      (String.length e.Agent_core.Types.message > 0)
;;

(* Loading three when one of them is a typo should still load the two. *)
let test_the_names_that_exist_are_loaded_and_the_rest_reported () =
  Eio_main.run
  @@ fun env ->
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~net:env#net
      ()
  in
  let tool =
    match
      search
        ~agent_cell:(ref (Some agent))
        (offered [ "jira_search", "Search"; "page_create", "Create" ])
    with
    | Some tool -> tool
    | None -> fail "expected a listing tool"
  in
  match
    execute
      tool
      (names_input
         [ "atlassian_jira_search"; "atlassian_typo"; "atlassian_page_create" ])
  with
  | Error e -> failf "a partly valid request was refused: %s" e.Agent_core.Types.message
  | Ok _ ->
    let callable name = Agent_core.Tool_set.mem name (Agent_core.Agent.tools agent) in
    check bool "the first exists" true (callable "atlassian_jira_search");
    check bool "the second exists" true (callable "atlassian_page_create");
    check bool "the typo did not become a tool" false (callable "atlassian_typo")
;;

(* A cell with no agent means the turn was wired without one. Answering
   "nothing matched" would read to the model as a surface that is simply
   empty, and it would stop asking. *)
let test_a_turn_without_an_agent_fails_rather_than_answering_empty () =
  let tool = the_tool (offered [ "jira_search", "Search issues" ]) in
  match execute tool (names_input [ "atlassian_jira_search" ]) with
  | Ok { content; _ } -> failf "a turn with no agent answered: %s" content
  | Error e ->
    check bool "not something the model can retry into working" false
      e.Agent_core.Types.recoverable
;;

let test_arguments_of_the_wrong_shape_are_refused () =
  let tool = the_tool (offered [ "jira_search", "Search issues" ]) in
  let refused label input =
    match execute tool input with
    | Ok { content; _ } -> failf "%s was accepted: %s" label content
    | Error e -> check bool (label ^ " is retryable") true e.Agent_core.Types.recoverable
  in
  refused "a bare string" (`Assoc [ "names", `String "atlassian_jira_search" ]);
  refused "a list of numbers" (`Assoc [ "names", `List [ `Int 1 ] ]);
  refused "an empty list" (names_input []);
  refused "no names at all" (`Assoc []);
  refused "arguments that are not an object" (`String "atlassian_jira_search")
;;

(* Summaries are cut to a budget, and a service is free to write Korean. The
   summary rides in the answer to a load now, so that is where it is read. *)
let test_a_long_summary_is_cut_without_breaking_a_character () =
  Eio_main.run
  @@ fun env ->
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~net:env#net
      ()
  in
  let long = String.concat "" (List.init 40 (fun _ -> "설명")) in
  let tool =
    match search ~agent_cell:(ref (Some agent)) (offered [ "jira_search", long ]) with
    | Some tool -> tool
    | None -> fail "expected a listing tool"
  in
  match execute tool (names_input [ "atlassian_jira_search" ]) with
  | Error e -> failf "loading failed: %s" e.Agent_core.Types.message
  | Ok { content; _ } ->
    check bool "the whole answer survived encoding" true (valid_utf8 content);
    check bool "the summary was cut" false (contains content long);
    check bool "and what is left starts where the summary does" true
      (contains content (String.sub long 0 60))
;;

let discovery = Alcotest.testable
  (fun fmt -> function
    | Keeper_identity_tool_search.Listing_unused -> Format.fprintf fmt "Listing_unused"
    | Keeper_identity_tool_search.Loaded_and_used -> Format.fprintf fmt "Loaded_and_used"
    | Keeper_identity_tool_search.Loaded_unused names ->
      Format.fprintf fmt "Loaded_unused [%s]" (String.concat "; " names))
  ( = )
;;

(* Hiding the surface behind a name only pays off if the model finds what it
   needs through it. These three cases are what "it found something" and "it
   did not" look like from inside the turn. *)

let with_placement offering f =
  Eio_main.run
  @@ fun env ->
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~net:env#net
      ()
  in
  match placement ~agent_cell:(ref (Some agent)) offering with
  | None -> fail "expected a listing tool"
  | Some p -> f agent p
;;

let test_a_turn_that_never_asked_records_nothing () =
  with_placement (offered [ "jira_search", "Search" ]) (fun _agent p ->
    check discovery "the model never asked"
      Keeper_identity_tool_search.Listing_unused
      (p.Keeper_identity_tool_search.observe_turn ()))
;;

let test_a_turn_that_loaded_and_called_records_nothing () =
  with_placement (offered [ "jira_search", "Search" ]) (fun agent p ->
    (match
       execute p.Keeper_identity_tool_search.tool (names_input [ "atlassian_jira_search" ])
     with
     | Error e -> failf "loading failed: %s" e.Agent_core.Types.message
     | Ok _ -> ());
    (match Agent_core.Tool_set.find "atlassian_jira_search" (Agent_core.Agent.tools agent) with
     | None -> fail "the loaded tool is not callable"
     | Some (t : Agent_core.Tool.t) ->
       (match Agent_core.Tool.execute t (`Assoc []) with
        | Ok _ -> ()
        | Error e -> failf "the attached tool failed: %s" e.Agent_core.Types.message));
    check discovery "it asked and then called what it got"
      Keeper_identity_tool_search.Loaded_and_used
      (p.Keeper_identity_tool_search.observe_turn ()))
;;

(* The case the whole observation exists for. *)
let test_a_turn_that_loaded_and_called_nothing_names_what_it_loaded () =
  with_placement (offered [ "jira_search", "Search"; "page_create", "Create" ]) (fun _agent p ->
    (match
       execute
         p.Keeper_identity_tool_search.tool
         (names_input [ "atlassian_jira_search"; "atlassian_page_create" ])
     with
     | Error e -> failf "loading failed: %s" e.Agent_core.Types.message
     | Ok _ -> ());
    check discovery "it asked, got two, and used neither"
      (Keeper_identity_tool_search.Loaded_unused
         [ "atlassian_jira_search"; "atlassian_page_create" ])
      (p.Keeper_identity_tool_search.observe_turn ()))
;;

(* One assistant message calling [name], the shape the model leaves behind in
   history when it actually runs an attached tool. *)
let called tool_name_called =
  { origin = Llm_provider.Types.Conversation;  Agent_core.Types.role = Agent_core.Types.Assistant
  ; content =
      [ Agent_core.Types.ToolUse
          { id = "toolu_fixture"; name = tool_name_called; input = `Assoc [] }
      ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let reference_result tool_name =
  { origin = Llm_provider.Types.Conversation;  Agent_core.Types.role = Agent_core.Types.Tool
  ; content =
      [ Agent_core.Types.ToolResult
          { tool_use_id = "toolu_load"
          ; content = "now callable:\n- " ^ tool_name
          ; outcome = Agent_core.Types.Tool_succeeded
          ; json = None
          ; content_blocks = Some [ Agent_core.Types.ToolReference { tool_name } ]
          }
      ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

(* Asking for a tool through the listing, which is not the same as running it. *)
let asked_for names =
  { origin = Llm_provider.Types.Conversation;  Agent_core.Types.role = Agent_core.Types.Assistant
  ; content =
      [ Agent_core.Types.ToolUse
          { id = "toolu_ask"
          ; name = Keeper_identity_tool_search.tool_name
          ; input = `Assoc [ "names", `List (List.map (fun n -> `String n) names) ]
          }
      ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

(* A turn that falls back to another runtime builds its view again. The
   conversation did not change between the two, and reading it walks every
   message the turn holds. *)
let test_views_of_one_turn_read_the_conversation_once () =
  let offering = offered [ "jira_search", "Search"; "page_create", "Create" ] in
  let history = [ called "atlassian_jira_search" ] in
  let name = "Keeper_identity_tool_search.conversation_of_history" in
  let placed_by conversation =
    match placement ~conversation offering with
    | None -> fail "the offered tools were not listed"
    | Some view ->
      List.map
        (fun (tool : Agent_core.Tool.t) -> tool.schema.name)
        view.Keeper_identity_tool_search.already_used
  in
  let views, jobs =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let previous_pool = Domain_pool_ref.get () in
    Fun.protect
      ~finally:(fun () ->
        match previous_pool with
        | None -> Domain_pool_ref.clear_for_tests ()
        | Some pool -> Domain_pool_ref.set pool)
    @@ fun () ->
    Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
    let before = pool_jobs_named name in
    let conversation = Keeper_identity_tool_search.conversation_of_history history in
    let first = placed_by conversation in
    let second = placed_by conversation in
    [ first; second ], pool_jobs_named name - before
  in
  check
    (list (list string))
    "each view places the tool the conversation called"
    [ [ "atlassian_jira_search" ]; [ "atlassian_jira_search" ] ]
    views;
  check int "the messages were walked in one pool job" 1 jobs
;;

let already_used ?history ?receipts offering =
  match placement ?history ?receipts offering with
  | Some p ->
    List.map
      (fun (t : Agent_core.Tool.t) -> t.Agent_core.Tool.schema.name)
      p.Keeper_identity_tool_search.already_used
    |> List.sort String.compare
  | None -> fail "an attached service was offered and produced no placement"
;;

let two_offered =
  [ "jira_search", "Search issues"; "confluence_search", "Search pages" ]
;;

(* The listing sits in the tool array, the head of the provider's cache
   prefix. A tool loaded on one turn is placed on the next, so a listing that
   depended on what is placed would read differently across that boundary. *)
let test_the_listing_reads_the_same_whatever_is_placed () =
  let description_after history =
    match search ~history (offered two_offered) with
    | Some tool -> tool.Agent_core.Tool.schema.description
    | None -> fail "expected a listing tool"
  in
  let nothing_placed = description_after [] in
  check string "a carried tool leaves the listing as it was"
    nothing_placed
    (description_after [ called "atlassian_jira_search" ]);
  check bool "the carried tool is still named" true
    (contains nothing_placed "atlassian_jira_search")
;;

(* The rest of a turn that loads tools and the turn after it send the same
   tools in the same order. The bundle places an unranked always-loaded tool,
   then the listing, then the placed entries in offering order; a load mid-turn
   has to land in that slot rather than at the end, or the turn boundary
   changes the provider's cached prefix a second time. *)
let test_a_loaded_tool_takes_the_slot_the_next_turn_places_it_in () =
  Eio_main.run
  @@ fun env ->
  let offering =
    offered
      [ "jira_search", "Search issues"
      ; "confluence_search", "Search pages"
      ; "bitbucket_search", "Search code"
      ]
  in
  let always = build (List.hd (offered [ "plan", "Record the execution plan" ])) in
  let array_of (p : Keeper_identity_tool_search.placement) =
    always :: p.Keeper_identity_tool_search.tool :: p.Keeper_identity_tool_search.already_used
  in
  let placed ?agent_cell history =
    match placement ?agent_cell ~history offering with
    | Some p -> p
    | None -> fail "an attached service was offered and produced no placement"
  in
  let agent_cell = ref None in
  let this_turn = placed ~agent_cell [ called "atlassian_confluence_search" ] in
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~tools:(array_of this_turn)
      ~net:env#net
      ()
  in
  agent_cell := Some agent;
  (match
     execute
       this_turn.Keeper_identity_tool_search.tool
       (names_input [ "atlassian_bitbucket_search"; "atlassian_jira_search" ])
   with
   | Ok _ -> ()
   | Error e -> failf "loading two offered tools failed: %s" e.Agent_core.Types.message);
  let next_turn =
    placed
      [ called "atlassian_confluence_search"
      ; called "atlassian_bitbucket_search"
      ; called "atlassian_jira_search"
      ]
  in
  let names tools = List.map (fun (tool : Agent_core.Tool.t) -> tool.Agent_core.Tool.schema.name) tools in
  check (list string) "the loaded tools sit in offering order after the listing"
    [ "atlassian_plan"
    ; "keeper_tool_search"
    ; "atlassian_jira_search"
    ; "atlassian_confluence_search"
    ; "atlassian_bitbucket_search"
    ]
    (Agent_core.Tool_set.names (Agent_core.Agent.tools agent));
  check (list string) "the next turn sends the same array"
    (Agent_core.Tool_set.names (Agent_core.Agent.tools agent))
    (names (array_of next_turn))
;;

(* The listing names placed tools too. Asking for one the agent already holds
   answers that it is callable and records no load: a receipt would keep the
   tool placed with nothing having been loaded. *)
let test_naming_a_held_tool_records_no_load () =
  Eio_main.run
  @@ fun env ->
  let offering = offered two_offered in
  let receipts = make_receipts ~context:(Agent_core.Context.create_sync ()) offering in
  let agent_cell = ref None in
  let this_turn =
    match
      placement ~agent_cell ~receipts ~history:[ called "atlassian_jira_search" ] offering
    with
    | Some p -> p
    | None -> fail "an attached service was offered and produced no placement"
  in
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~tools:
        (this_turn.Keeper_identity_tool_search.tool
         :: this_turn.Keeper_identity_tool_search.already_used)
      ~net:env#net
      ()
  in
  agent_cell := Some agent;
  (match
     execute
       this_turn.Keeper_identity_tool_search.tool
       (names_input [ "atlassian_jira_search" ])
   with
   | Ok { content; _ } ->
     check bool "the answer says it is already callable" true
       (String.starts_with ~prefix:"already callable:" content)
   | Error e -> failf "naming a held tool was refused: %s" e.Agent_core.Types.message);
  check (list string) "no load was recorded" [] (Load_receipts.pending_names receipts)
;;

(* A model that names a tool this conversation carries must be answered, not
   refused, or a redundant request would turn into a dead end. *)
let test_a_carried_tool_can_still_be_named () =
  Eio_main.run
  @@ fun env ->
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~net:env#net
      ()
  in
  let agent_cell = ref (Some agent) in
  let tool =
    match
      search ~agent_cell ~history:[ called "atlassian_jira_search" ] (offered two_offered)
    with
    | Some tool -> tool
    | None -> fail "expected a listing tool"
  in
  match execute tool (names_input [ "atlassian_jira_search" ]) with
  | Ok _ -> ()
  | Error e ->
    failf "naming an already-carried tool was refused: %s" e.Agent_core.Types.message
;;

let test_a_tool_this_conversation_ran_comes_back_with_its_schema () =
  check
    (list string)
    "the tool this conversation ran is placed again"
    [ "atlassian_jira_search" ]
    (already_used ~history:[ called "atlassian_jira_search" ] (offered two_offered))
;;

let test_a_request_without_a_successful_load_grants_nothing () =
  check
    (list string)
    "a ToolUse request is not a successful load receipt"
    []
    (already_used
       ~history:[ asked_for [ "atlassian_jira_search" ] ]
       (offered two_offered))
;;

let test_a_conversation_that_ran_nothing_carries_nothing () =
  check
    (list string)
    "a Keeper that never reached its services pays nothing for this"
    []
    (already_used (offered two_offered))
;;

(* Detached service, renamed tool: the name no longer matches an entry. Same
   answer the listing itself gives for it. *)
let test_a_name_no_longer_offered_is_not_placed () =
  check
    (list string)
    "a name that is no longer offered is dropped"
    []
    (already_used
       ~history:[ called "atlassian_jira_search" ]
       (offered [ "confluence_search", "Search pages" ]))
;;

let test_repeated_calls_place_the_tool_once () =
  check
    (list string)
    "running a tool twice does not place it twice"
    [ "atlassian_jira_search" ]
    (already_used
       ~history:[ called "atlassian_jira_search"; called "atlassian_jira_search" ]
       (offered two_offered))
;;

(* A built-in the model ran shares the history with the attached ones and must
   not be mistaken for one -- only offered names match an entry. *)
let test_a_builtin_call_is_not_mistaken_for_an_attached_one () =
  check
    (list string)
    "a built-in tool call places nothing"
    []
    (already_used ~history:[ called "Read" ] (offered two_offered))
;;

(* [n] calls to a built-in, which are not carried themselves -- the shape a
   Keeper leaves between two pieces of attached work. *)
let filler n = List.init n (fun _ -> called "Read")

let three_offered =
  [ "jira_search", "Search issues"
  ; "confluence_search", "Search pages"
  ; "jira_create", "Create an issue"
  ]
;;

(* A called tool stays placed however far back its call is. Within a
   compaction span the carry only grows, so the tool array keeps the same
   bytes and the provider's cache prefix is not forfeited. *)
let test_a_called_tool_stays_placed_however_far_back () =
  check
    (list string)
    "both tools stay placed"
    [ "atlassian_confluence_search"; "atlassian_jira_search" ]
    (already_used
       ~history:
         ((called "atlassian_jira_search" :: filler 40)
          @ [ called "atlassian_confluence_search" ])
       (offered two_offered))
;;

(* The listing names every offered tool, placed or not. *)
let test_the_listing_names_a_placed_tool_too () =
  let tool =
    match
      search
        ~history:[ called "atlassian_jira_search" ]
        (offered two_offered)
    with
    | Some tool -> tool
    | None -> fail "expected a listing tool"
  in
  let description = tool.Agent_core.Tool.schema.description in
  check bool "the placed tool is named" true
    (contains description "atlassian_jira_search");
  check bool "the unplaced tool is named too" true
    (contains description "atlassian_confluence_search")
;;

(* The array is keyed by its exact bytes in the exact order sent, so placed
   tools follow offering order and not the order they were called in. *)
let test_placed_tools_follow_offering_order () =
  match
    placement
      ~history:
        [ called "atlassian_jira_create"
        ; called "atlassian_jira_search"
        ; called "atlassian_jira_create"
        ]
      (offered three_offered)
  with
  | None -> fail "an attached service was offered and produced no placement"
  | Some p ->
    check
      (list string)
      "the tools are placed in offering order"
      [ "atlassian_jira_search"; "atlassian_jira_create" ]
      (List.map
         (fun (t : Agent_core.Tool.t) -> t.Agent_core.Tool.schema.name)
         p.Keeper_identity_tool_search.already_used)
;;

let loaded_output result =
  match result with
  | Ok output -> output
  | Error error -> fail error.Agent_core.Types.message
;;

let placed_names (p : Keeper_identity_tool_search.placement) =
  List.map (fun (tool : Agent_core.Tool.t) -> tool.schema.name) p.already_used
;;

let require_placement value =
  match value with
  | Some placement -> placement
  | None -> fail "expected the deferred-tool listing"
;;

let with_receipt_fixture ?(task = Some (task_id "task-901")) ?current_task_id offering f =
  Eio_main.run
  @@ fun env ->
  let context = Agent_core.Context.create () in
  let receipts = make_receipts ?task ?current_task_id ~context offering in
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~context
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~net:env#net
      ()
  in
  let p =
    placement ~receipts ~agent_cell:(ref (Some agent)) offering |> require_placement
  in
  f env context receipts agent p
;;

let test_successful_sibling_loads_survive_and_consume_individually () =
  let offering =
    offered [ "jira_search", "Search"; "page_create", "Create"; "page_read", "Read" ]
  in
  with_receipt_fixture offering (fun _env context _receipts _agent p ->
    Eio.Fiber.List.iter
      (fun (index, name) ->
         Agent_core.Tool.execute
           ~invocation:(invocation ~turn:7 ~planned_index:index ("load-" ^ name))
           p.tool
           (names_input [ name ])
         |> loaded_output
         |> ignore)
      [ 2, "atlassian_page_read"; 0, "atlassian_jira_search"; 1, "atlassian_page_create" ];
    (* Repeating a successful load replaces its receipt; it does not grow the set. *)
    execute p.tool (names_input [ "atlassian_jira_search" ]) |> loaded_output |> ignore;
    let restored = make_receipts ~task:(task_id "task-901") ~context offering in
    let next =
      placement ~receipts:restored ~history:[ called "keeper_status" ] offering
      |> require_placement
    in
    check
      (list string)
      "all sibling loads reach the next request, in catalog order"
      [ "atlassian_jira_search"; "atlassian_page_create"; "atlassian_page_read" ]
      (placed_names next);
    let tool =
      List.find
        (fun (tool : Agent_core.Tool.t) -> tool.schema.name = "atlassian_jira_search")
        next.already_used
    in
    execute tool (`Assoc []) |> loaded_output |> ignore;
    check
      (list string)
      "dispatch consumes its own grant only"
      [ "atlassian_page_create"; "atlassian_page_read" ]
      (Load_receipts.pending_names restored);
    let after =
      placement ~receipts:restored ~history:[ called "atlassian_jira_search" ] offering
      |> require_placement
    in
    let wire p =
      p.Keeper_identity_tool_search.tool :: p.already_used
      |> List.map (fun (tool : Agent_core.Tool.t) ->
        Agent_core.Tool.wire_json_of_schema tool.schema)
      |> fun schemas -> Yojson.Safe.to_string (`List schemas)
    in
    check
      string
      "consuming a load into ordinary carry preserves the tool prefix bytes"
      (wire next)
      (wire after);
    let next_restored = make_receipts ~task:(task_id "task-901") ~context offering in
    check
      (list string)
      "consumption reaches the persisted Context snapshot"
      [ "atlassian_page_create"; "atlassian_page_read" ]
      (Load_receipts.pending_names next_restored))
;;

let test_sibling_load_waits_for_atomic_publication () =
  let offering = offered two_offered in
  with_receipt_fixture offering (fun _env context receipts agent p ->
    Eio.Switch.run (fun sw ->
      let entered, enter = Eio.Promise.create () in
      let release, finish = Eio.Promise.create () in
      Eio.Fiber.fork ~sw (fun () ->
        Load_receipts.loaded
          receipts
          ~invocation:(invocation "first-load")
          ~names:[ "atlassian_jira_search" ]
          ~apply:(fun () ->
            Eio.Promise.resolve enter ();
            Eio.Promise.await release;
            Agent_core.Agent.extend_tools agent [ build (List.hd offering) ])
        |> function Ok () -> () | Error error -> fail (Load_receipts.error_to_string error));
      Eio.Promise.await entered;
      Eio.Fiber.fork ~sw (fun () ->
        execute p.tool (names_input [ "atlassian_confluence_search" ])
        |> loaded_output
        |> ignore);
      Eio.Fiber.yield ();
      Eio.Promise.resolve finish ());
    let restored = make_receipts ~task:(task_id "task-901") ~context offering in
    check
      (list string)
      "a sibling blocked on publication does not overwrite the first load"
      [ "atlassian_confluence_search"; "atlassian_jira_search" ]
      (Load_receipts.pending_names restored);
    let before = Agent_core.Context.to_json context in
    let failure = Failure "extension failed before installation" in
    (try
       Load_receipts.loaded
         restored
         ~invocation:(invocation "failed-load")
         ~names:[ "atlassian_jira_search" ]
         ~apply:(fun () -> raise failure)
       |> ignore;
       fail "the extension failure was swallowed"
     with
     | Failure _ as observed ->
       check bool "the original extension exception propagates" true (observed == failure));
    check
      string
      "a failed extension cannot replace a successful receipt"
      (Yojson.Safe.to_string before)
      (Yojson.Safe.to_string (Agent_core.Context.to_json context));
    check (list string) "the same receipt state remains readable after the failure"
      [ "atlassian_confluence_search"; "atlassian_jira_search" ]
      (Load_receipts.pending_names restored);
    let retry =
      placement ~receipts:restored ~agent_cell:(ref (Some agent)) offering
      |> require_placement
    in
    execute retry.tool (names_input [ "atlassian_jira_search" ])
    |> loaded_output |> ignore;
    let reloaded =
      match List.find_opt
              (fun (tool : Agent_core.Tool.t) -> tool.schema.name = "atlassian_jira_search")
              retry.already_used with
      | Some tool -> tool
      | None -> fail "a load after the failed extension did not place its tool"
    in
    execute reloaded (`Assoc []) |> loaded_output |> ignore;
    check (list string) "later load and dispatch use the same unpoisoned receipt state"
      [ "atlassian_confluence_search" ] (Load_receipts.pending_names restored))
;;

let test_failed_and_unknown_loads_do_not_grant () =
  let offering = offered two_offered in
  with_receipt_fixture offering (fun _env _context receipts _agent p ->
    let refused label result =
      match result with
      | Error _ -> ()
      | Ok _ -> fail (label ^ " unexpectedly loaded a tool")
    in
    let no_agent = placement ~receipts offering |> require_placement in
    refused
      "missing agent"
      (execute no_agent.tool (names_input [ "atlassian_jira_search" ]));
    refused "unknown-only request" (execute p.tool (names_input [ "atlassian_typo" ]));
    refused "malformed request" (execute p.tool (`Assoc [ "names", `Int 1 ]));
    refused
      "missing invocation"
      (Agent_core.Tool.execute p.tool (names_input [ "atlassian_jira_search" ]));
    check
      (list string)
      "no unsuccessful request creates a receipt"
      []
      (Load_receipts.pending_names receipts);
    execute p.tool (names_input [ "atlassian_jira_search"; "atlassian_typo" ])
    |> loaded_output
    |> ignore;
    check
      (list string)
      "a partial load records only tools actually installed"
      [ "atlassian_jira_search" ]
      (Load_receipts.pending_names receipts))
;;

let test_load_survives_purge_checkpoint_and_resume () =
  let offering = offered two_offered in
  with_receipt_fixture offering (fun env _context _receipts agent p ->
    let output =
      Agent_core.Tool.execute
        ~invocation:(invocation "toolu_ask")
        p.tool
        (names_input [ "atlassian_jira_search" ])
      |> loaded_output
    in
    let checkpoint = Agent_core.Agent.checkpoint agent in
    let checkpoint =
      { checkpoint with
        messages =
          (* The later turn keeps this cycle out of the last atom, which a
             purge returns byte-exact; here the cycle is what has to be
             purged. *)
          [ asked_for [ "atlassian_jira_search" ]
          ; Agent_core.Types.tool_result_msg
              ~tool_use_id:"toolu_ask"
              ~content:output.content
              ()
          ; Agent_core.Types.user_msg "next turn"
          ]
      }
    in
    let checkpoint =
      match
        Keeper_checkpoint_purge.purge
          ~config:{ Keeper_checkpoint_purge.default_config with keep_recent_messages = 0 }
          ~named:Keeper_turn_log_writer.No_log
          checkpoint
      with
      | Ok (checkpoint, report) ->
        check
          int
          "the successful result body was really purged"
          1
          report.tool_results_cleared;
        checkpoint
      | Error _ -> fail "purge rejected the closed successful load cycle"
    in
    let checkpoint =
      match Agent_core.Checkpoint.of_json (Agent_core.Checkpoint.to_json checkpoint) with
      | Ok checkpoint -> checkpoint
      | Error error -> fail (Agent_core.Error.to_string error)
    in
    let fresh_context = Agent_core.Context.create () in
    Agent_core.Context.set fresh_context "unrelated-live-context" (`String "keep");
    let restored = restored_receipts ~source:checkpoint.context ~target:fresh_context in
    check
      (option string)
      "restoration preserves unrelated live Context"
      (Some "keep")
      (match Agent_core.Context.get fresh_context "unrelated-live-context" with
       | Some (`String value) -> Some value
       | _ -> None);
    let receipts =
      Load_receipts.create
        ~restored
        ~trace_id:(trace_id "search-test")
        ~task_id:(Some (task_id "task-901"))
        (* A later turn of the epoch the load was made in. *)
        ~keeper_turn:2
        ~current_compaction_epoch:(fun () -> Load_receipts.No_epoch)
        ~current_task_id:(fun () -> Ok (Some (task_id "task-901")))
        ~surface:(receipt_surface offering)
    in
    let agent_cell = ref None in
    let next =
      placement ~receipts ~agent_cell ~history:checkpoint.messages offering
      |> require_placement
    in
    let resumed =
      (Agent_core.Agent.resume ~media_store:(Agent_core.History.Memory_store.create ())
        ~net:env#net
        ~checkpoint
        ~context:fresh_context
        ~tools:(next.tool :: next.already_used)
        () |> Result.get_ok)
    in
    agent_cell := Some resumed;
    let tool =
      match
        Agent_core.Tool_set.find "atlassian_jira_search" (Agent_core.Agent.tools resumed)
      with
      | Some tool -> tool
      | None -> fail "restart lost the successful outstanding load"
    in
    execute tool (`Assoc []) |> loaded_output |> ignore;
    check
      (list string)
      "the resumed invocation consumes the grant"
      []
      (Load_receipts.pending_names receipts))
;;

let test_same_turn_claim_owns_its_successful_load () =
  let offering = offered (two_offered @ [ "page_read", "Read" ]) in
  let current = ref (Ok None) in
  with_receipt_fixture ~task:None ~current_task_id:(fun () -> !current) offering
    (fun _env context receipts agent p ->
      execute p.tool (names_input [ "atlassian_jira_search" ]) |> loaded_output |> ignore;
      current := Ok (Some (task_id "task-902"));
      execute p.tool (names_input [ "atlassian_confluence_search" ]) |> loaded_output |> ignore;
      check (list string) "the new Task owns only loads made for that Task"
        [ "atlassian_confluence_search" ] (Load_receipts.pending_names receipts);
      let before = Agent_core.Context.to_json context in
      current := Error "owner metadata temporarily unavailable";
      (match execute p.tool (names_input [ "atlassian_page_read" ]) with
       | Ok _ -> fail "unknown work ownership installed a deferred tool"
       | Error error ->
         check bool "work lookup failure can be retried" true error.recoverable;
         check bool "work lookup failure is infrastructure, not an argument error"
           true (error.error_class = Some Agent_core.Types.Transient));
      check bool "failed work lookup did not install its requested tool" false
        (Agent_core.Tool_set.mem "atlassian_page_read" (Agent_core.Agent.tools agent));
      check string "failed work lookup preserves existing receipts"
        (Yojson.Safe.to_string before) (Yojson.Safe.to_string (Agent_core.Context.to_json context));
      let next = make_receipts ~task:(task_id "task-902") ~context offering in
      check (list string) "the next turn retains the load made after the claim"
        [ "atlassian_confluence_search" ] (Load_receipts.pending_names next))
;;

let test_runtime_attempt_keeps_the_expanded_tool_set () =
  let offering = offered two_offered in
  with_receipt_fixture offering (fun env context receipts agent p ->
    execute p.tool (names_input [ "atlassian_jira_search" ]) |> loaded_output |> ignore;
    let tools = Keeper_agent_tool_surface.on_the_wire
        ~agent_cell:(ref (Some agent)) ~built:[ p.tool ] in
    let replacement = Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~context ~tools
        ~config:(Agent_core.Types.default_config ~model:"another-runtime") () in
    let tool = match Agent_core.Tool_set.find "atlassian_jira_search" (Agent_core.Agent.tools replacement) with
      | Some tool -> tool
      | None -> fail "the next runtime attempt dropped the tool the prior attempt loaded"
    in
    execute tool (`Assoc []) |> loaded_output |> ignore;
    check (list string) "replacement runtime uses the same receipt authority" []
      (Load_receipts.pending_names receipts))
;;

let test_work_and_surface_changes_retire_loads () =
  let offering = offered two_offered in
  with_receipt_fixture offering (fun _env context _receipts _agent p ->
    execute p.tool (names_input [ "atlassian_jira_search" ]) |> loaded_output |> ignore;
    let initial = Agent_core.Context.copy context in
    let changed label ?(trace = "search-test") ?(task = Some (task_id "task-901")) surface
      =
      let target = Agent_core.Context.create () in
      let receipts =
        Load_receipts.create
          ~restored:(restored_receipts ~source:initial ~target)
          ~trace_id:(trace_id trace)
          ~task_id:task
          ~keeper_turn:1
          ~current_compaction_epoch:(fun () -> Load_receipts.No_epoch)
          ~current_task_id:(fun () -> Ok task)
          ~surface
      in
      check (list string) label [] (Load_receipts.pending_names receipts);
      let returned =
        Load_receipts.create
          ~restored:(restored_receipts ~source:target ~target)
          ~trace_id:(trace_id "search-test")
          ~task_id:(Some (task_id "task-901"))
          ~keeper_turn:1
          ~current_compaction_epoch:(fun () -> Load_receipts.No_epoch)
          ~current_task_id:(fun () -> Ok (Some (task_id "task-901")))
          ~surface:(receipt_surface offering)
      in
      check
        (list string)
        "returning to an old scope does not revive retired loads"
        []
        (Load_receipts.pending_names returned)
    in
    changed "Task switched" ~task:(Some (task_id "task-902")) (receipt_surface offering);
    changed "Task ended" ~task:None (receipt_surface offering);
    changed "trace changed" ~trace:"next-conversation" (receipt_surface offering);
    changed
      "catalog changed"
      (receipt_surface (offered (two_offered @ [ "typo", "Now present" ])));
    changed
      "input schema changed"
      (receipt_surface
         (offered ~input_schema:(`Assoc [ "type", `String "object" ]) two_offered));
    let moved =
      receipt_surface offering
      |> List.map (fun (entry : Load_receipts.surface_entry) ->
        match entry.source with
        | Builtin -> entry
        | Attached attached ->
          { entry with
            source = Attached { attached with endpoint = "https://other.example/mcp" }
          })
    in
    changed "same named service moved endpoints" moved)
;;

(* An uncalled load stays placed for the rest of its compaction epoch.
   Retired at the turn boundary after the one that made it, it rewrote the
   tool array -- the front of the next turn's request -- and the provider
   wrote that whole request again (RFC a-request-part-sits-where-its-change-
   rate-fits §1.7, §3.7). The epoch changes only when the window front moves. *)
let test_an_uncalled_load_stays_for_its_compaction_epoch () =
  let offering = offered two_offered in
  with_receipt_fixture offering (fun _env context _receipts _agent p ->
    execute p.tool (names_input [ "atlassian_jira_search" ]) |> loaded_output |> ignore;
    let bind ?(compaction_epoch = Load_receipts.No_epoch) keeper_turn =
      make_receipts ~task:(task_id "task-901") ~keeper_turn ~compaction_epoch ~context offering
    in
    check (list string) "a resumed loading turn keeps its own load"
      [ "atlassian_jira_search" ] (Load_receipts.pending_names (bind 1));
    check (list string) "a later turn of the epoch is placed with it"
      [ "atlassian_jira_search" ]
      (placed_names (placement ~receipts:(bind 4) offering |> require_placement));
    Load_receipts.loaded
      (bind 3)
      ~invocation:(invocation "load-in-turn-3")
      ~names:[ "atlassian_confluence_search" ]
      ~apply:(fun () -> ())
    |> (function Ok () -> () | Error error -> fail (Load_receipts.error_to_string error));
    check (list string) "binding an earlier turn drops a load from a later one"
      [ "atlassian_jira_search" ] (Load_receipts.pending_names (bind 2));
    check (list string) "an epoch commit retires the uncalled load"
      [] (Load_receipts.pending_names (bind ~compaction_epoch:(Load_receipts.Epoch 1) 5));
    check (list string) "the old epoch does not revive it"
      [] (Load_receipts.pending_names (bind 5)))
;;

(* A turn that opens past the input limit commits its compaction with its first
   request, after its receipts were bound. The load it makes next is in the
   window the next turn opens with, as "now callable", so the next turn has to
   offer the tool. *)
let test_a_load_after_this_turns_compaction_reaches_the_next_turn () =
  let offering = offered two_offered in
  let context = Agent_core.Context.create_sync () in
  let epoch = ref (Load_receipts.Epoch 6) in
  let bind keeper_turn =
    make_receipts ~task:(task_id "task-901") ~keeper_turn
      ~current_compaction_epoch:(fun () -> !epoch) ~context offering
  in
  let load receipts name =
    Load_receipts.loaded receipts ~invocation:(invocation ("load-" ^ name)) ~names:[ name ]
      ~apply:(fun () -> ())
    |> function Ok () -> () | Error error -> fail (Load_receipts.error_to_string error)
  in
  load (bind 7) "atlassian_confluence_search";
  let turn_8 = bind 8 in
  epoch := Load_receipts.Epoch 7;
  load turn_8 "atlassian_jira_search";
  check (list string) "the next turn offers what was loaded after the commit, and only that"
    [ "atlassian_jira_search" ]
    (placed_names (placement ~receipts:(bind 9) offering |> require_placement));
  epoch := Load_receipts.Epoch 8;
  check (list string) "the next commit retires it uncalled"
    [] (Load_receipts.pending_names (bind 10))
;;

(* The store is unreadable for one load only. The epoch the turn holds stands
   for it, so neither that load nor the one before it is lost. When a
   compaction was committed unseen, both are dropped by the next bind. *)
let test_a_load_that_cannot_read_the_epoch_keeps_the_one_held () =
  let offering = offered two_offered in
  let after_the_load ~next =
    let context = Agent_core.Context.create_sync () in
    let epoch = ref (Load_receipts.Epoch 6) in
    let bind keeper_turn =
      make_receipts ~task:(task_id "task-901") ~keeper_turn
        ~current_compaction_epoch:(fun () -> !epoch) ~context offering
    in
    let load receipts name =
      Load_receipts.loaded receipts ~invocation:(invocation ("load-" ^ name)) ~names:[ name ]
        ~apply:(fun () -> ())
      |> function Ok () -> () | Error error -> fail (Load_receipts.error_to_string error)
    in
    let turn_8 = bind 8 in
    load turn_8 "atlassian_confluence_search";
    epoch := Load_receipts.Unreadable;
    load turn_8 "atlassian_jira_search";
    epoch := next;
    Load_receipts.pending_names (bind 9)
  in
  check (list string) "both reach the next turn of the same epoch"
    [ "atlassian_confluence_search"; "atlassian_jira_search" ]
    (after_the_load ~next:(Load_receipts.Epoch 6));
  check (list string) "neither crosses a compaction the load could not see"
    [] (after_the_load ~next:(Load_receipts.Epoch 7))
;;

(* A turn that never read its epoch cannot show that the window of its loads
   is still the one being bound. Inside that turn its loads still
   accumulate. *)
let test_an_unreadable_epoch_carries_no_load () =
  let offering = offered two_offered in
  let context = Agent_core.Context.create_sync () in
  let bind compaction_epoch =
    make_receipts ~task:(task_id "task-901") ~keeper_turn:1 ~compaction_epoch ~context offering
  in
  let unreadable = bind Load_receipts.Unreadable in
  let load name =
    Load_receipts.loaded unreadable ~invocation:(invocation ("load-" ^ name)) ~names:[ name ]
      ~apply:(fun () -> ())
    |> function Ok () -> () | Error error -> fail (Load_receipts.error_to_string error)
  in
  load "atlassian_jira_search";
  load "atlassian_confluence_search";
  check (list string) "sibling loads of the unreadable turn both stand"
    [ "atlassian_confluence_search"; "atlassian_jira_search" ]
    (Load_receipts.pending_names unreadable);
  check (list string) "the next unreadable bind carries none of them"
    [] (Load_receipts.pending_names (bind Load_receipts.Unreadable));
  check (list string) "nor does a readable one"
    [] (Load_receipts.pending_names (bind Load_receipts.No_epoch))
;;

let test_scoped_dispatch_survives_loading_and_preparation_refusal_keeps_receipt () =
  Eio_main.run @@ fun env ->
  let offering = offered [ "prepared", "Prepared fixture"; "unavailable", "Unavailable fixture" ] in
  let context = Agent_core.Context.create () in
  let receipts = make_receipts ~task:(task_id "task-901") ~context offering in
  let agent = Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~context
      ~config:(Agent_core.Types.default_config ~model:"test-model") ~net:env#net () in
  let ordinary_calls = ref 0 and prepared_calls = ref [] and live = ref false in
  let output text = Ok { Agent_core.Types.content = text; content_blocks = None; _meta = None } in
  let build_tool (offer : Keeper_identity_tools.offered_tool) =
    let name = offer.schema.name in
    let prepare ~sw input =
      if String.equal name "atlassian_unavailable" then
        Error { Agent_core.Types.message = "fixture resource unavailable"
              ; recoverable = false; error_class = Some Agent_core.Types.Deterministic }
      else begin
        live := true;
        Eio.Switch.on_release sw (fun () -> live := false);
        let occupied =
          Agent_core.Tool_contract.Resource_scope.identity
            ~namespace:"discovery-fixture" ~key:"prepared" |> Result.get_ok in
        let scope = Agent_core.Tool_contract.Resource_scope.create
            ~access:Agent_core.Tool_contract.Resource_scope.Write ~occupied ~ancestors:[] in
        Ok (Some (Agent_core.Tool.scoped_call ~scope (fun execution input' ->
          check bool "prepared capability remains live through dispatch" true !live;
          check bool "loading preserves exact prepared input" true (Yojson.Safe.equal input input');
          let invocation = match Agent_core.Tool.Execution_env.invocation execution with
            | Some value -> value | None -> fail "loaded prepared call lost invocation" in
          prepared_calls := Agent_core.Tool_contract.Invocation.tool_use_id invocation :: !prepared_calls;
          output "prepared-output")))
      end
    in
    Agent_core.Tool.of_schema ~descriptor:(Agent_core.Tool.ordinary_descriptor_scoped
      ~call_effect:Agent_core.Tool.(Always Effect_possible) ~prepare)
      offer.schema (fun _ _ -> incr ordinary_calls; output "ordinary-fallback")
  in
  let surface =
    { Keeper_identity_tool_search.deferred =
        List.map (fun offer ->
          { Keeper_identity_tool_search.tool = build_tool offer; summary = "fixture" }) offering
    ; agent_cell = ref (Some agent)
    ; conversation = Keeper_identity_tool_search.no_conversation
    ; receipts } in
  let placed = Keeper_identity_tool_search.make ~keeper_name:"search-test" surface
      |> require_placement in
  execute placed.tool (names_input [ "atlassian_prepared"; "atlassian_unavailable" ])
    |> loaded_output |> ignore;
  check (list string) "loading records both grants before any dispatch"
    [ "atlassian_prepared"; "atlassian_unavailable" ] (Load_receipts.pending_names receipts);
  let options = Agent_core.Agent.options agent in
  let calls = List.map (fun (id, name) ->
    Llm_provider.Types.ToolUse {id; name; input = `Assoc []})
      [ "prepared-dispatch", "atlassian_prepared"; "unavailable-preparation", "atlassian_unavailable" ] in
  let rows =
    Agent_core.Agent_tools.execute_tools ~context
      ~tools:(Agent_core.Tool_set.to_list (Agent_core.Agent.tools agent))
      ~hooks:Agent_core.Hooks.empty ~event_bus:options.event_bus ~tracer:options.tracer
      ~agent_name:(Agent_core.Agent.state agent).config.name ~turn_count:4
      ~usage:(Agent_core.Agent.state agent).usage calls
    |> function
    | Ok report -> report.Agent_core.Agent_tools.completed_results
    | Error _ -> fail "loaded prepared calls failed outside their tool results" in
  check int "ordinary fallback is not reached after loading" 0 !ordinary_calls;
  check (list string) "only actual prepared dispatch runs" [ "prepared-dispatch" ] !prepared_calls;
  check bool "prepared resources are released after batch observers" false !live;
  check (list string) "preparation refusal retains its own outstanding load"
    [ "atlassian_unavailable" ] (Load_receipts.pending_names receipts);
  (match rows with
   | [ prepared; unavailable ] ->
     check string "actual prepared output reaches the SDK result" "prepared-output" prepared.content;
     check bool "actual prepared schedule remains Concurrent" true
       ((Agent_core.Tool_contract.Invocation.schedule prepared.invocation).execution_mode
         = Agent_core.Tool_contract.Concurrent);
     check bool "unavailable preparation is a failed tool result" true
       (match unavailable.outcome with Agent_core.Types.Tool_failed _ -> true | Tool_succeeded -> false)
   | [] | [_] | _ :: _ :: _ :: _ -> fail "loaded SDK result occurrences changed");
  check bool "dispatch is visible to turn discovery" true
    (placed.observe_turn () = Keeper_identity_tool_search.Loaded_and_used)
;;

let test_invalid_restore_does_not_replace_live_state () =
  let source = Agent_core.Context.create_sync () in
  Agent_core.Context.set_session
    source
    "keeper_tool_loads_within_compaction_epoch"
    (`Assoc [ "pending", `List [] ]);
  let target = Agent_core.Context.create_sync () in
  let _ = make_receipts ~context:target (offered two_offered) in
  let before = Agent_core.Context.to_json target in
  (match Load_receipts.restore ~source ~target with
   | Error (Load_receipts.Invalid_snapshot _) -> ()
   | Error (Load_receipts.Work_scope_unavailable _) -> fail "restoration queried live work"
   | Ok _ -> fail "an incomplete snapshot was accepted as empty");
  check
    string
    "a malformed source leaves target state byte-for-byte unchanged"
    (Yojson.Safe.to_string before)
    (Yojson.Safe.to_string (Agent_core.Context.to_json target))
;;

(* task-3268 (#38824): the search tool answers in agent-core types and
   bypasses the exec handler, so without the handler-local observer emission
   tool_metric_events keeps zero keeper_tool_search rows. These tests pin the
   emission contract: exactly one [Handled (Some _)] per call, with the
   honest disposition. *)
let collect_dispatch_observations f =
  Tool_dispatch.clear_hooks ();
  let seen = ref [] in
  Tool_dispatch.register_dispatch_observer (fun outcome result ->
    seen := (outcome, result) :: !seen);
  Fun.protect
    ~finally:(fun () -> Tool_dispatch.clear_hooks ())
    (fun () ->
      f ();
      List.rev !seen)
;;

let check_single_handled ~label seen =
  match seen with
  | [ (outcome, Some result) ] ->
    check bool (label ^ ": outcome is Handled") true
      (match outcome with
       | Dispatch_outcome.Handled -> true
       | Dispatch_outcome.No_handler -> false);
    result
  | _ ->
    failf "%s: expected exactly one Handled (Some _) observation, got %d" label
      (List.length seen)
;;

let test_search_success_emits_one_completed_observation () =
  let seen =
    collect_dispatch_observations (fun () ->
      with_placement (offered [ "jira_search", "Search" ]) (fun _agent p ->
        (match
           execute p.Keeper_identity_tool_search.tool
             (names_input [ "atlassian_jira_search" ])
         with
         | Error e -> failf "loading failed: %s" e.Agent_core.Types.message
         | Ok _ -> ())))
  in
  let result = check_single_handled ~label:"search success" seen in
  check string "observed tool name" "keeper_tool_search"
    (Tool_result.tool_name result);
  check string "success maps to completed" "completed"
    (Tool_result.string_of_disposition result)
;;

let test_search_refusal_emits_one_failed_observation () =
  let seen =
    collect_dispatch_observations (fun () ->
      with_placement (offered [ "jira_search", "Search" ]) (fun _agent p ->
        (match execute p.Keeper_identity_tool_search.tool (names_input []) with
         | Ok { content; _ } -> failf "empty names were accepted: %s" content
         | Error _ -> ())))
  in
  let result = check_single_handled ~label:"search refusal" seen in
  check string "observed tool name" "keeper_tool_search"
    (Tool_result.tool_name result);
  check string "refusal maps to failed" "failed"
    (Tool_result.string_of_disposition result);
  (match Tool_result.failure_class result with
   | Some Tool_result.Policy_rejection -> ()
   | Some other ->
     failf "expected Policy_rejection, got %s"
       (Tool_result.tool_failure_class_to_string other)
   | None -> fail "refusal must carry a failure class")
;;

let test_load_result_has_unique_references_and_text_fallback () =
  with_placement (offered two_offered) (fun _agent p ->
    match
      execute
        p.Keeper_identity_tool_search.tool
        (names_input [ "atlassian_jira_search"; "atlassian_jira_search"; "atlassian_unknown" ])
    with
    | Error error -> fail error.Agent_core.Types.message
    | Ok { content; content_blocks = Some blocks; _ } ->
      check bool "the existing load summary remains" true (contains content "now callable");
      check bool "unknown names remain a text error" true (contains content "atlassian_unknown");
      let references =
        List.fold_left
          (fun names block ->
             match block with
             | Agent_core.Types.ToolReference { tool_name } -> tool_name :: names
             | _ -> names)
          []
          blocks
        |> List.rev
      in
      check
        (list string)
        "only the newly loaded name appears once"
        [ "atlassian_jira_search" ]
        references
    | Ok { content_blocks = None; _ } -> fail "the load must return typed references")
;;

let test_reference_history_places_tools_without_carry_or_receipts () =
  let policy = Keeper_identity_tool_search.Tool_references in
  let with_reference =
    placement
      ~placement_policy:policy
      ~history:[ reference_result "atlassian_jira_search" ]
      (offered two_offered)
    |> require_placement
  in
  check
    (list string)
    "the reference itself keeps the tool callable"
    [ "atlassian_jira_search" ]
    (placed_names with_reference);
  let without_reference =
    placement ~placement_policy:policy ~history:[] (offered two_offered)
    |> require_placement
  in
  check (list string) "losing the reference drops the next placement" [] (placed_names without_reference)
;;

let make_compaction_anchor_msg epoch_id =
  Keeper_compaction.anchor_to_message
    { Keeper_compaction.epoch_id
    ; coverage =
        { through =
            Some
              (Keeper_compaction_atom.Through_turn
                 { turn = Ids.Turn_id.of_string (Printf.sprintf "turn-ep-%d" epoch_id)
                 ; extent = Keeper_compaction_atom.Whole_turn
                 })
        ; beyond = []
        }
    ; archived_epochs_through = None
    ; active_intent = "post-compaction intent"
    ; observations = []
    }
;;

let test_compaction_anchor_resets_history_carry_while_keeping_epoch_append_only () =
  let anchor1 = make_compaction_anchor_msg 1 in
  let anchor2 = make_compaction_anchor_msg 2 in
  (* Pre-compaction calls are dropped at the compaction boundary while
     post-compaction calls stay placed. *)
  let history_after_compaction =
    [ called "atlassian_jira_search"
    ; called "atlassian_confluence_search"
    ; anchor1
    ; called "atlassian_jira_create"
    ]
  in
  check
    (list string)
    "inline compaction anchor resets pre-compaction History_carry tools"
    [ "atlassian_jira_create" ]
    (already_used ~history:history_after_compaction (offered three_offered));
  (* Within the post-compaction epoch, carry remains strictly append-only so
     prompt cache never busts mid-epoch. *)
  let history_same_epoch_grown =
    history_after_compaction @ filler 40 @ [ called "atlassian_jira_search" ]
  in
  check
    (list string)
    "post-compaction epoch stays append-only without mid-epoch eviction"
    [ "atlassian_jira_create"; "atlassian_jira_search" ]
    (already_used ~history:history_same_epoch_grown (offered three_offered));
  (* A second compaction anchor resets the carry again to empty when no tool
     calls follow it. *)
  let history_after_second_compaction = history_same_epoch_grown @ [ anchor2 ] in
  check
    (list string)
    "latest compaction anchor scopes carry strictly to the post-anchor tail"
    []
    (already_used
       ~history:history_after_second_compaction
       (offered three_offered))
;;

let () =
  run
    "keeper_identity_tool_search"
    [ ( "the listing"
      , [ test_case "is absent when nothing is attached" `Quick
            test_nothing_attached_offers_no_tool
        ; test_case "names every attached tool" `Quick
            test_the_listing_names_every_attached_tool
        ; test_case "carries the declared instructions" `Quick
            test_the_declared_prose_reaches_the_model
        ; test_case "costs less than the schemas" `Quick
            test_the_listing_costs_less_than_the_schemas
        ; test_case "cuts a long summary without breaking a character" `Quick
            test_a_long_summary_is_cut_without_breaking_a_character
        ] )
    ; ( "carried across turns"
      , [ test_case "a tool this conversation ran comes back with its schema" `Quick
            test_a_tool_this_conversation_ran_comes_back_with_its_schema
        ; test_case "a request without a successful load grants nothing" `Quick
            test_a_request_without_a_successful_load_grants_nothing
        ; test_case "a conversation that ran nothing carries nothing" `Quick
            test_a_conversation_that_ran_nothing_carries_nothing
        ; test_case "a name no longer offered is not placed" `Quick
            test_a_name_no_longer_offered_is_not_placed
        ; test_case "repeated calls place the tool once" `Quick
            test_repeated_calls_place_the_tool_once
        ; test_case "a built-in call is not mistaken for an attached one" `Quick
            test_a_builtin_call_is_not_mistaken_for_an_attached_one
        ; test_case "the listing reads the same whatever is placed" `Quick
            test_the_listing_reads_the_same_whatever_is_placed
        ; test_case "a loaded tool takes the slot the next turn places it in" `Quick
            test_a_loaded_tool_takes_the_slot_the_next_turn_places_it_in
        ; test_case "naming a held tool records no load" `Quick
            test_naming_a_held_tool_records_no_load
        ; test_case "a carried tool can still be named" `Quick
            test_a_carried_tool_can_still_be_named
        ] )
    ; ( "successful load continuity"
      , [ test_case "surface digest preserves legacy canonical bytes" `Quick
            test_surface_digest_preserves_legacy_bytes
        ; test_case "surface digest is one pool job" `Quick
            test_surface_digest_is_one_pool_job
        ; test_case "the views of one turn read the conversation once" `Quick
            test_views_of_one_turn_read_the_conversation_once
        ; test_case "stored digest keeps its outstanding load" `Quick
            test_stored_digest_keeps_outstanding_load
        ; test_case "loads stored under the one-turn key are not read" `Quick
            test_one_turn_key_is_not_read
        ; test_case "surface serializer error preserves Context" `Quick
            test_surface_serializer_error_preserves_context
        ; test_case "sibling loads survive and consume individually" `Quick
            test_successful_sibling_loads_survive_and_consume_individually
        ; test_case "sibling load waits for atomic publication" `Quick
            test_sibling_load_waits_for_atomic_publication
        ; test_case "failed and unknown loads grant nothing" `Quick
            test_failed_and_unknown_loads_do_not_grant
        ; test_case "load survives purge checkpoint and resume" `Quick
            test_load_survives_purge_checkpoint_and_resume
        ; test_case "a same-turn claim owns its successful load" `Quick
            test_same_turn_claim_owns_its_successful_load
        ; test_case "runtime attempt retains the expanded tool set" `Quick
            test_runtime_attempt_keeps_the_expanded_tool_set
        ; test_case "work and surface changes retire loads" `Quick
            test_work_and_surface_changes_retire_loads
        ; test_case "an uncalled load stays for its compaction epoch" `Quick
            test_an_uncalled_load_stays_for_its_compaction_epoch
        ; test_case "a load after this turn's compaction reaches the next turn" `Quick
            test_a_load_after_this_turns_compaction_reaches_the_next_turn
        ; test_case "a load that cannot read the epoch keeps the one held" `Quick
            test_a_load_that_cannot_read_the_epoch_keeps_the_one_held
        ; test_case "an unreadable epoch carries no load" `Quick
            test_an_unreadable_epoch_carries_no_load
        ; test_case "invalid restore preserves live state" `Quick
            test_invalid_restore_does_not_replace_live_state
        ] )
    ; ( "the carry"
      , [ test_case "keeps a called tool placed however far back it is" `Quick
            test_a_called_tool_stays_placed_however_far_back
        ; test_case "names a placed tool in the listing" `Quick
            test_the_listing_names_a_placed_tool_too
        ; test_case "places tools in offering order" `Quick
            test_placed_tools_follow_offering_order
        ; test_case "compaction anchor resets History_carry while keeping epoch append-only" `Quick
            test_compaction_anchor_resets_history_carry_while_keeping_epoch_append_only
        ] )
    ; ( "tool references"
      , [ test_case "load result has unique references and fallback" `Quick
            test_load_result_has_unique_references_and_text_fallback
        ; test_case "reference history places tools without carry or receipts" `Quick
            test_reference_history_places_tools_without_carry_or_receipts
        ] )
    ; ( "loading"
      , [ test_case "makes a named tool callable in the running agent" `Quick
            test_a_named_tool_becomes_callable_in_the_running_agent
        ; test_case "recognizes an already callable tool" `Quick
            test_an_already_callable_tool_is_not_reported_missing
        ; test_case "refuses a name that is not offered" `Quick
            test_a_name_that_is_not_offered_is_refused
        ; test_case "loads what exists and reports the rest" `Quick
            test_the_names_that_exist_are_loaded_and_the_rest_reported
        ; test_case "fails when the turn has no agent" `Quick
            test_a_turn_without_an_agent_fails_rather_than_answering_empty
        ; test_case "refuses arguments of the wrong shape" `Quick
            test_arguments_of_the_wrong_shape_are_refused
        ] )
    ; ( "what the turn found"
      , [ test_case "nothing when the model never asked" `Quick
            test_a_turn_that_never_asked_records_nothing
        ; test_case "nothing when it called what it loaded" `Quick
            test_a_turn_that_loaded_and_called_records_nothing
        ; test_case "names what it loaded and never called" `Quick
            test_a_turn_that_loaded_and_called_nothing_names_what_it_loaded
        ; test_case "preserves prepared dispatch and retains refused preparation loads" `Quick
            test_scoped_dispatch_survives_loading_and_preparation_refusal_keeps_receipt
        ] )
    ; ( "dispatch observers (task-3268)"
      , [ test_case "success emits one completed observation" `Quick
            test_search_success_emits_one_completed_observation
        ; test_case "refusal emits one failed observation" `Quick
            test_search_refusal_emits_one_failed_observation
        ] )
    ]
;;
