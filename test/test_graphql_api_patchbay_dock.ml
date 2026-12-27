open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions

module Graphql_mounted_fields = Masc.Graphql_mounted_fields


(* Query.patchbayDock: one drop on the editor's unsaved document. *)
let test_patchbay_dock () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let query =
    {|query($patchId: String!, $toml: String!,
            $subject: PatchbayDockSubjectInput!,
            $target: PatchbayDockTargetInput!,
            $answers: [PatchbayDockAnswerInput!]!) {
        patchbayDock(patchId: $patchId, toml: $toml, subject: $subject,
                     target: $target, answers: $answers) {
          __typename
          ... on PatchbayDocked {
            focusModule
            patch {
              id mounted
              cables { fromJack toJack whenFilter }
              layout { bays { modules { address } } }
            }
          }
          ... on PatchbayDockNeedsAnswers {
            questions {
              __typename
              ... on PatchbayDockTextQuestion { fieldId required suggestions slug }
              ... on PatchbayDockSelectQuestion { fieldId defaultKey options { key } }
              ... on PatchbayDockNumberQuestion { fieldId minNumber defaultNumber }
              ... on PatchbayDockListQuestion { fieldId minItems defaultItems }
              ... on PatchbayDockFlagQuestion { fieldId defaultFlag }
              ... on PatchbayDockAuthorityQuestion { fieldId detail }
            }
            rejected { fieldId refusal detail }
          }
          ... on PatchbayDockRefused { code detail }
          ... on PatchValidationFailure { reason }
        }
      }|}
  in
  let draft =
    "[patch]\nname = \"Draft\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n"
  in
  let run ?(caller = worker) ?(toml = draft) ?(answers = []) subject target =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc
           [ ("patchId", `String "draft")
           ; ("toml", `String toml)
           ; ("subject", `Assoc subject)
           ; ("target", `Assoc target)
           ; ("answers", `List answers)
           ])
      query
  in
  let dock ?caller ?toml ?answers subject target =
    run ?caller ?toml ?answers subject target
    |> gql_member "data" |> gql_member "patchbayDock"
  in
  let typename reply = gql_string (gql_member "__typename" reply) in
  let error_count response = List.length (gql_list (gql_member "errors" response)) in
  (* A cable from a jack to a jack needs no answer. *)
  let wired =
    dock
      [ ("cableFromJack", `String "keeper:scout.out.turn_closed") ]
      [ ("inJack", `String "keeper:reader.in.inbox") ]
  in
  Alcotest.(check string) "a cable docks at once" "PatchbayDocked" (typename wired);
  Alcotest.(check (list (pair string string)))
    "the docked document has the cable"
    [ ("keeper:scout.out.turn_closed", "keeper:reader.in.inbox") ]
    (List.map
       (fun cable ->
         ( gql_string (gql_member "fromJack" cable)
         , gql_string (gql_member "toJack" cable) ))
       (gql_list (gql_member "cables" (gql_member "patch" wired))));
  (* A card asks which output first, then the app's channels. Carry the
     returned field through the GraphQL adapter into the unsaved cable. *)
  let operator = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let mentions answers =
    dock ~caller:operator ~answers
      [ "cableFromCard", `String "keeper:scout" ] [ "inCard", `String "keeper:scout" ]
  in
  let text field value = `Assoc [ "fieldId", `String field; "text", `String value ] in
  let port = text "out_port" "owner_mention" in
  let waiting = mentions [ port ] in
  let fields = gql_list (gql_member "questions" waiting) in
  Alcotest.(check bool) "the channel selector is available before storing the patch" true
    (List.exists (fun q -> gql_string (gql_member "fieldId" q) = "channel_filter"
                           && typename q = "PatchbayDockTextQuestion") fields);
  let answer =
    mentions
      [ port; text "channel_filter" "channel:C12"
      ; `Assoc [ "fieldId", `String "confirm_operator_authority"; "flag", `Bool true ] ]
  in
  Alcotest.(check (list string)) "the draft reaches the editor with its selected channels"
    [ "channel:C12" ]
    (List.map (fun c -> gql_member "whenFilter" c |> gql_string)
       (gql_list (gql_member "cables" (gql_member "patch" answer))));
  let stored =
    exec_ok ~config ~caller:worker "{ patchbay { patches { id } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  Alcotest.(check int) "nothing is stored" 0 (List.length stored);
  (* A new keeper is asked for by name, then mounted on its own stage. *)
  let template = [ ("template", `String "KEEPER") ] in
  let gap = [ ("bayGap", `Int 0) ] in
  let asked = dock template gap in
  Alcotest.(check string)
    "a template waits for its name" "PatchbayDockNeedsAnswers" (typename asked);
  Alcotest.(check (list (pair string string)))
    "with one text question"
    [ ("PatchbayDockTextQuestion", "keeper_name") ]
    (List.map
       (fun question ->
         (typename question, gql_string (gql_member "fieldId" question)))
       (gql_list (gql_member "questions" asked)));
  Alcotest.(check bool)
    "and nothing rejected yet" true
    (gql_member "rejected" asked = `Null);
  let named =
    dock template gap
      ~answers:
        [ `Assoc [ ("fieldId", `String "keeper_name"); ("text", `String "writer") ] ]
  in
  Alcotest.(check string) "the answer docks it" "PatchbayDocked" (typename named);
  Alcotest.(check (option string))
    "the new card is the one to show" (Some "keeper:writer")
    (gql_string_opt (gql_member "focusModule" named));
  Alcotest.(check (list string))
    "it is mounted" [ "keeper:writer" ]
    (List.map gql_string
       (gql_list (gql_member "mounted" (gql_member "patch" named))));
  Alcotest.(check (list (list string)))
    "and laid out on a stage of its own"
    [ [ "keeper:writer" ] ]
    (List.map
       (fun bay ->
         List.map
           (fun placed -> gql_string (gql_member "address" placed))
           (gql_list (gql_member "modules" bay)))
       (gql_list
          (gql_member "bays" (gql_member "layout" (gql_member "patch" named)))));
  (* An answer of the wrong kind keeps the question open and says which. *)
  let wrong =
    dock template gap
      ~answers:[ `Assoc [ ("fieldId", `String "keeper_name"); ("flag", `Bool true) ] ]
  in
  Alcotest.(check string)
    "a wrong answer still waits" "PatchbayDockNeedsAnswers" (typename wrong);
  Alcotest.(check (option string))
    "on the question it was for" (Some "keeper_name")
    (gql_string_opt (gql_member "fieldId" (gql_member "rejected" wrong)));
  (* A tool card only sends. *)
  let refused =
    dock
      [ ("cableFromJack", `String "keeper:scout.out.turn_closed") ]
      [ ("inCard", `String "tool:masc_transition") ]
  in
  Alcotest.(check (pair string string))
    "a cable into a tool card is refused"
    ("PatchbayDockRefused", "OUTPUT_ONLY_TARGET")
    (typename refused, gql_string (gql_member "code" refused));
  (* A drag asks once which of its targets take it. *)
  let checks =
    exec_ok ~config ~caller:worker
      ~variables_json:
        (`Assoc
           [ ("patchId", `String "draft")
           ; ("toml", `String draft)
           ; ( "subject"
             , `Assoc
                 [ ("cableFromJack", `String "keeper:scout.out.turn_closed") ] )
           ; ( "targets"
             , `List
                 [ `Assoc [ ("inJack", `String "keeper:reader.in.inbox") ]
                 ; `Assoc [ ("inCard", `String "tool:masc_transition") ]
                 ] )
           ])
      {|query($patchId: String!, $toml: String!,
              $subject: PatchbayDockSubjectInput!,
              $targets: [PatchbayDockTargetInput!]!) {
          patchbayDockTargets(patchId: $patchId, toml: $toml, subject: $subject,
                              targets: $targets) {
            __typename
            ... on PatchbayDockTargets { checks { refusal detail } }
            ... on PatchValidationFailure { reason }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbayDockTargets"
  in
  Alcotest.(check string)
    "targets are checked" "PatchbayDockTargets" (typename checks);
  Alcotest.(check (list (option string)))
    "in the order sent: the jack takes the cable, the tool card does not"
    [ None; Some "OUTPUT_ONLY_TARGET" ]
    (List.map
       (fun check -> gql_string_opt (gql_member "refusal" check))
       (gql_list (gql_member "checks" checks)));
  (* A document that is not a patch is said to be one, not dropped on. *)
  let broken =
    dock ~toml:"[patch"
      [ ("module", `String "keeper:scout") ]
      gap
  in
  Alcotest.(check string)
    "a draft that does not parse" "PatchValidationFailure" (typename broken);
  (* Exactly one field of a one-of input. *)
  Alcotest.(check bool)
    "a subject with two fields set is an error" true
    (error_count
       (run
          [ ("module", `String "keeper:scout"); ("template", `String "KEEPER") ]
          gap)
     >= 1);
  Alcotest.(check bool)
    "a target with no field set is an error" true
    (error_count (run [ ("module", `String "keeper:scout") ] []) >= 1);
  (* Docking is for callers who may save a patch. *)
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-read-only-dock")
  in
  let read_only =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "read-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanReadState ];
           })
      ()
  in
  Alcotest.(check bool)
    "a read-only caller is denied" true
    (error_count (run ~caller:read_only [ ("module", `String "keeper:scout") ] gap)
     >= 1);
  Alcotest.(check bool)
    "field_permissions declares both dock queries" true
    (List.for_all
       (fun dock_field ->
         List.exists
           (fun (parent, field, perm) ->
             parent = "Query" && field = dock_field
             && perm = Graphql_field_permissions.Holds Masc_domain.CanBroadcast)
           Graphql_field_permissions.field_permissions)
       [ "patchbayDock"; "patchbayDockTargets" ])

let test_patchbay_draft () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let query =
    {|query($patchId: String!, $toml: String!) {
        patchbayDraft(patchId: $patchId, toml: $toml) {
          __typename
          ... on PatchbayDraftView {
            patch {
              id
              cables { fromJack toJack }
              layout {
                bays { index pinned modules { address slotIndex } }
                cables { cableId geometry fromBay toBay }
              }
            }
          }
          ... on PatchValidationFailure { reason }
        }
      }|}
  in
  let run ?(caller = worker) ?(patch_id = "draft") toml =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc [ ("patchId", `String patch_id); ("toml", `String toml) ])
      query
  in
  let view ?caller ?patch_id toml =
    run ?caller ?patch_id toml |> gql_member "data" |> gql_member "patchbayDraft"
  in
  let typename reply = gql_string (gql_member "__typename" reply) in
  let cable id from_jack to_jack =
    Printf.sprintf
      "\n[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"now\"\n\
       when = \"any\"\nexclude_actor = false\n"
      id from_jack to_jack
  in
  let header =
    "[patch]\nname = \"Draft\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n"
  in
  (* Two keepers side by side between a source and a keeper that hears both. *)
  let fan_out =
    header
    ^ cable "f1" "domain:tasks.out.task_submitted" "keeper:a.in.inbox"
    ^ cable "f2" "domain:tasks.out.task_submitted" "keeper:b.in.inbox"
    ^ cable "j1" "keeper:a.out.turn_closed" "keeper:na.in.inbox"
    ^ cable "j2" "keeper:b.out.turn_closed" "keeper:na.in.inbox"
  in
  let stages reply =
    List.map
      (fun bay ->
        ( gql_int (gql_member "index" bay),
          List.map
            (fun card ->
              ( gql_string (gql_member "address" card),
                gql_int (gql_member "slotIndex" card) ))
            (gql_list (gql_member "modules" bay)) ))
      (gql_list
         (gql_member "bays" (gql_member "layout" (gql_member "patch" reply))))
  in
  let drawn = view fan_out in
  Alcotest.(check string)
    "an unsaved document comes back as a patch" "PatchbayDraftView"
    (typename drawn);
  Alcotest.(check string) "under the id it was sent with" "draft"
    (gql_string (gql_member "id" (gql_member "patch" drawn)));
  Alcotest.(check (list (pair int (list (pair string int)))))
    "its cards stand on three stages, the two keepers one above the other"
    [
      (0, [ ("domain:tasks", 0) ]);
      (1, [ ("keeper:a", 0); ("keeper:b", 1) ]);
      (2, [ ("keeper:na", 0) ]);
    ]
    (stages drawn);
  Alcotest.(check (list (triple string int int)))
    "each cable is routed between the stages of its two cards"
    [ ("f1", 0, 1); ("f2", 0, 1); ("j1", 1, 2); ("j2", 1, 2) ]
    (List.sort compare
       (List.map
          (fun routed ->
            ( gql_string (gql_member "cableId" routed),
              gql_int (gql_member "fromBay" routed),
              gql_int (gql_member "toBay" routed) ))
          (gql_list
             (gql_member "cables"
                (gql_member "layout" (gql_member "patch" drawn))))));
  (* The view follows the document sent, not a stored one. *)
  let shorter =
    view (header ^ cable "f1" "domain:tasks.out.task_submitted" "keeper:a.in.inbox")
  in
  Alcotest.(check (list (pair int (list (pair string int)))))
    "a document with one cable has two stages"
    [ (0, [ ("domain:tasks", 0) ]); (1, [ ("keeper:a", 0) ]) ]
    (stages shorter);
  let stored =
    exec_ok ~config ~caller:worker "{ patchbay { patches { id } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  Alcotest.(check int) "nothing is stored" 0 (List.length stored);
  (* What is not a patch is said so, not drawn. *)
  Alcotest.(check string)
    "a document that does not parse" "PatchValidationFailure"
    (typename (view "[patch"));
  Alcotest.(check string)
    "an id no patch file may have" "PatchValidationFailure"
    (typename (view ~patch_id:"../escape" fan_out));
  (* Reading a draft needs no more than reading the patchbay does. *)
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-read-only-draft")
  in
  let read_only =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "read-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanReadState ];
           })
      ()
  in
  Alcotest.(check string)
    "a read-only caller reads a draft" "PatchbayDraftView"
    (typename (view ~caller:read_only fan_out));
  Alcotest.(check bool)
    "field_permissions declares the draft query as a read" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "patchbayDraft"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions)

let test_patchbay_reseat () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let query =
    {|query($patchId: String!, $toml: String!, $seat: String!, $occupant: String!) {
        patchbayReseat(patchId: $patchId, toml: $toml, seat: $seat, occupant: $occupant) {
          __typename
          ... on PatchbayDraftView {
            patch {
              id
              toml
              cables { fromJack toJack gate }
              layout { bays { modules { address } } }
            }
          }
          ... on PatchValidationFailure { reason }
        }
      }|}
  in
  (* The shape of a shipped template: role seats, and a gate that names one. *)
  let draft =
    "[patch]\nname = \"Seats\"\ndescription = \"\"\nenabled = false\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"approved\"\nfrom = \"group:workers.out.verdict_approved\"\n\
     to = \"keeper:coordinator.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\ngate = \"group_has_idle:workers\"\n"
  in
  let reseat ?(caller = worker) ?(toml = draft) seat occupant =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc
           [ ("patchId", `String "seats")
           ; ("toml", `String toml)
           ; ("seat", `String seat)
           ; ("occupant", `String occupant)
           ])
      query
    |> gql_member "data" |> gql_member "patchbayReseat"
  in
  let typename reply = gql_string (gql_member "__typename" reply) in
  let cables reply =
    List.map
      (fun cable ->
        ( gql_string (gql_member "fromJack" cable),
          gql_string (gql_member "toJack" cable),
          gql_string_opt (gql_member "gate" cable) ))
      (gql_list (gql_member "cables" (gql_member "patch" reply)))
  in
  let cards reply =
    List.concat_map
      (fun bay ->
        List.map
          (fun card -> gql_string (gql_member "address" card))
          (gql_list (gql_member "modules" bay)))
      (gql_list
         (gql_member "bays" (gql_member "layout" (gql_member "patch" reply))))
  in
  (* A Keeper takes the coordinator's seat: the cable end and the card follow. *)
  let with_alice = reseat "keeper:coordinator" "keeper:alice" in
  Alcotest.(check string)
    "the reseated document comes back as a patch" "PatchbayDraftView"
    (typename with_alice);
  Alcotest.(check (list (triple string string (option string))))
    "the cable ends at the occupant"
    [ ( "group:workers.out.verdict_approved",
        "keeper:alice.in.inbox",
        Some "group_has_idle:workers" ) ]
    (cables with_alice);
  Alcotest.(check (list string))
    "the card on the stage is the occupant's"
    [ "group:workers"; "keeper:alice" ]
    (List.sort String.compare (cards with_alice));
  (* A group takes the workers' seat: the gate that named the seat follows. *)
  let with_builders = reseat "group:workers" "group:builders" in
  Alcotest.(check (list (triple string string (option string))))
    "the cable start and the gate name the occupant"
    [ ( "group:builders.out.verdict_approved",
        "keeper:coordinator.in.inbox",
        Some "group_has_idle:builders" ) ]
    (cables with_builders);
  (* The answer is a document: sent back, the next seat is filled on top of it. *)
  let both =
    reseat
      ~toml:(gql_string (gql_member "toml" (gql_member "patch" with_builders)))
      "keeper:coordinator" "keeper:alice"
  in
  Alcotest.(check (list (triple string string (option string))))
    "two seats filled one after the other"
    [ ( "group:builders.out.verdict_approved",
        "keeper:alice.in.inbox",
        Some "group_has_idle:builders" ) ]
    (cables both);
  let stored =
    exec_ok ~config ~caller:worker "{ patchbay { patches { id } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  Alcotest.(check int) "nothing is stored" 0 (List.length stored);
  (* What cannot be done is said, with the reason. *)
  let reason reply =
    Alcotest.(check string)
      "refused as a validation failure" "PatchValidationFailure" (typename reply);
    gql_string (gql_member "reason" reply)
  in
  Alcotest.(check string)
    "a seat the patch does not name"
    "nothing in this patch names keeper:nobody"
    (reason (reseat "keeper:nobody" "keeper:alice"));
  Alcotest.(check bool)
    "a group in a Keeper's seat has no in.inbox" true
    (String.length (reason (reseat "keeper:coordinator" "group:builders")) > 0);
  Alcotest.(check bool)
    "an occupant that is not a module address" true
    (String.length (reason (reseat "keeper:coordinator" "alice")) > 0);
  Alcotest.(check bool)
    "a draft that does not parse" true
    (String.length (reason (reseat ~toml:"[patch" "keeper:coordinator" "keeper:alice")) > 0);
  (* Reading a reseated draft needs no more than reading the patchbay does. *)
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-read-only-reseat")
  in
  let read_only =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "read-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanReadState ];
           })
      ()
  in
  Alcotest.(check string)
    "a read-only caller reads a reseated draft" "PatchbayDraftView"
    (typename (reseat ~caller:read_only "keeper:coordinator" "keeper:alice"));
  Alcotest.(check bool)
    "field_permissions declares the reseat query as a read" true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "patchbayReseat"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions)

let test_patchbay_ai_cover_generation () =
  with_workspace @@ fun ~base_path ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let gen_mutation =
    {|mutation($title: String!, $archetype: PatchbayLaneArchetype) {
        generateLaneCover(archetype: $archetype, title: $title) {
          __typename
          ... on GenerateLaneCoverSuccess { coverUrl runtimeId }
          ... on LaneCoverGeneratorUnavailable { reason }
          ... on LaneCoverValidationFailure { reason }
        }
      }|}
  in
  let avail_query = "{ patchbay { aiCoverAvailable } }" in
  let query_avail caller =
    exec_ok ~config ~caller ~allow_mutations:false avail_query
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "aiCoverAvailable" |> gql_bool
  in
  let image = Agent_core_sha256.digest_string "a cover" in
  let captured_prompt = ref "" in
  (* 1. With available stub generator: worker still sees false and is denied mutation;
        admin sees true, validates the title, sanitizes prompt, and succeeds. *)
  Graphql_mounted_fields.with_lane_cover_generator_for_test
    ~is_available:(fun () -> true)
    ~generate:(fun ~base_path:_ ~prompt ->
      captured_prompt := prompt;
      Ok (image, "gemini-image"))
    (fun () ->
      Alcotest.(check bool)
        "worker sees aiCoverAvailable=false even when generator is ready" false
        (query_avail worker);
      let worker_denied =
        exec_ok ~config ~caller:worker ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String "IT Studio") ])
          gen_mutation
      in
      Alcotest.(check bool)
        "worker denied Mutation.generateLaneCover (CanAdmin)" true
        (List.length (gql_list (gql_member "errors" worker_denied)) >= 1);
      Alcotest.(check bool)
        "admin sees aiCoverAvailable=true" true (query_avail admin);
      let blank_res =
        exec_ok ~config ~caller:admin ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String "   ") ])
          gen_mutation
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "blank title -> LaneCoverValidationFailure" "LaneCoverValidationFailure"
        (gql_string (gql_member "__typename" blank_res));
      let long_title_res =
        exec_ok ~config ~caller:admin ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String (String.make 161 'x')) ])
          gen_mutation
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "overlong title -> LaneCoverValidationFailure"
        "LaneCoverValidationFailure"
        (gql_string (gql_member "__typename" long_title_res));
      let ok_res =
        exec_ok ~config ~caller:admin ~allow_mutations:true
          ~variables_json:
            (`Assoc
              [ ("title", `String "Release `Ops`\n\"Pipe's\"")
              ; ("archetype", `String "PIPELINE")
              ])
          gen_mutation
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "admin generateLaneCover succeeds" "GenerateLaneCoverSuccess"
        (gql_string (gql_member "__typename" ok_res));
      Alcotest.(check string)
        "coverUrl preserved"
        ("/api/v1/attachments/att_" ^ Agent_core_sha256.to_hex image)
        (gql_string (gql_member "coverUrl" ok_res));
      Alcotest.(check string)
        "runtimeId preserved" "gemini-image"
        (gql_string (gql_member "runtimeId" ok_res));
      Alcotest.(check bool)
        "the prompt has the motif of the lane's archetype" true
        (String_util.contains_substring !captured_prompt
           (String.trim
              (Prompt_registry.get_prompt
                 Prompt_names.patchbay_lane_cover_motif_pipeline)));
      Alcotest.(check bool)
        "and the title of the lane" true
        (String_util.contains_substring !captured_prompt "Release Ops");
      Alcotest.(check bool)
        "prompt strips newlines, backticks, and quotes" false
        (String.contains !captured_prompt '\n'
         || String.contains !captured_prompt '`'
         || String.contains !captured_prompt '"'
         || String.contains !captured_prompt '\''));
  (* 2. No configured image generator -> aiCoverAvailable=false and graceful unavailable. *)
  Graphql_mounted_fields.with_lane_cover_generator_for_test
    ~is_available:(fun () -> false)
    ~generate:(fun ~base_path:_ ~prompt:_ ->
      Alcotest.fail "generate should not run when unavailable")
    (fun () ->
      Alcotest.(check bool)
        "admin sees aiCoverAvailable=false when unconfigured" false
        (query_avail admin);
      let unavail_res =
        exec_ok ~config ~caller:admin ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String "Release") ])
          gen_mutation
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "no generator -> LaneCoverGeneratorUnavailable"
        "LaneCoverGeneratorUnavailable"
        (gql_string (gql_member "__typename" unavail_res)));
  (* 3. Quota exhaustion error returns graceful LaneCoverGeneratorUnavailable (HTTP 200)
        and scrubs raw host base_path. *)
  Graphql_mounted_fields.with_lane_cover_generator_for_test
    ~is_available:(fun () -> true)
    ~generate:(fun ~base_path:_ ~prompt:_ ->
      Error (Printf.sprintf "quota_exhausted at %s/cache" base_path))
    (fun () ->
      let resp =
        Masc_test_graphql.handle_query ~config ~caller:admin ~allow_mutations:true
          ~variables_json:(`Assoc [ ("title", `String "Campaign") ])
          ~query:gen_mutation ()
      in
      Alcotest.(check bool) "HTTP 200 on quota_exhausted" true (resp.status = `OK);
      let quota_res =
        Yojson.Safe.from_string resp.body
        |> gql_member "data" |> gql_member "generateLaneCover"
      in
      Alcotest.(check string)
        "quota error -> LaneCoverGeneratorUnavailable"
        "LaneCoverGeneratorUnavailable"
        (gql_string (gql_member "__typename" quota_res));
      let reason = gql_string (gql_member "reason" quota_res) in
      let contains_substr ~needle text =
        let nlen = String.length needle and tlen = String.length text in
        let rec loop i =
          if i > tlen - nlen then false
          else if String.equal (String.sub text i nlen) needle then true
          else loop (i + 1)
        in
        nlen > 0 && loop 0
      in
      Alcotest.(check bool)
        "quota reason scrubs raw host base_path" false
        (contains_substr ~needle:base_path reason))

let suites =
  let open Alcotest in
  [ ( "patchbay dock"
    , [ test_case "patchbayDock: drop, questions, targets, refusal, one-of inputs, RBAC"
            `Quick test_patchbay_dock
      ; test_case "patchbayDraft draws an unsaved document as a patch"
            `Quick test_patchbay_draft
      ; test_case "patchbayReseat puts a module in a seat an unsaved document names"
            `Quick test_patchbay_reseat
      ; test_case "aiCoverAvailable and generateLaneCover RBAC, validation, stubbed gen, quota fallback"
            `Quick test_patchbay_ai_cover_generation
      ] )
  ]
