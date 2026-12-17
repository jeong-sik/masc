(** Every section a review prompt computes must be rendered by the template it
    renders into.

    [Prompt_registry.render_template] rejects a variable the template needs and
    the caller did not supply, but a variable the caller supplies and the
    template does not use is dropped without a word. So a computed section can
    stop reaching the model while every test still passes and the review still
    produces a verdict.

    That is not hypothetical. [lookup_section] carries the only description the
    evaluator gets of the filesystem tools it holds: which root they resolve
    against. A template that received it and rendered nothing left the verifier
    holding read tools it was never told about (masc #29250).

    Task and Goal render different templates from different variables. Each is
    checked against its own lane here; neither can shrink the other's prompt. *)

open Alcotest
module AR = Masc.Task.Anti_rationalization

let prompt_dir () =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root -> Filename.concat root "config/prompts"
  | None -> Filename.concat (Sys.getcwd ()) "config/prompts"
;;

(* A value distinctive enough that finding it in the rendered prompt proves the
   template placed that variable, not that the word happened to appear in the
   template's own prose. *)
let marker name = Printf.sprintf "@@SECTION_%s_REACHED@@" (String.uppercase_ascii name)

let request : AR.review_request =
  { agent_name = "keeper-fixture-agent"
  ; task_title = marker "task_title"
  ; task_description = marker "task_description"
  ; completion_notes = marker "completion_notes"
  ; task_id = "task-403"
  ; evidence_refs = [ marker "evidence_refs" ]
  ; evidence_images = []
  }
;;

let init () =
  Prompt_registry.set_markdown_dir (prompt_dir ());
  Masc.Prompt_defaults.init ()
;;

let schemas =
  [ { Types_core.name = "tool_read_file"; description = "read"; input_schema = `Assoc [] } ]
;;

let dispatch ~name ~args:_ = Tool_result.ok ~tool_name:name ~start_time:(Tool_timing.start ()) ""

let lookup = { AR.schemas; dispatch }

(* The status block inside each lookup section names the slot that rendered.
   It is data, so checking it pins which slot a root chose without pinning a
   sentence. *)
let lookup_status slot =
  Printf.sprintf {|{"lookup_surface":"%s","evidence_lookup_succeeded":false}|} slot
;;

let flaw_list named =
  match
    Rejection_flaws.of_list
      (List.map (fun (id, description) -> { Rejection_flaws.id; description }) named)
  with
  | Ok flaws -> flaws
  | Error refusal -> failf "flaw list: %s" (Rejection_flaws.refusal_to_string refusal)
;;

let new_flaw = { Rejection_flaws.id = marker "new_id"; description = marker "new_description" }

let confirmation ~new_flaws =
  match
    Flaw_rejection_chain.confirmation_of
      ~baseline:(flaw_list [ marker "baseline_id", marker "baseline_description" ])
      ~new_flaws
  with
  | Ok confirmation -> confirmation
  | Error detail -> failf "confirmation: %s" detail
;;

let render_task_prompt lookup_root req =
  AR.build_prompt
    ~question:{ AR.completion_contract = None
       ; required_evidence = []
       ; evidence_posture = AR.Note_only
       ; few_shot_block = ""; confirmation = None
       }
    ~lookup
    ~lookup_root
    req
;;

let render_review confirmation =
  AR.build_prompt
    ~question:{ AR.completion_contract = None
       ; required_evidence = []
       ; evidence_posture = AR.Note_only
       ; few_shot_block = ""; confirmation
       }
    ~lookup
    ~lookup_root:(AR.Producer_tree [ marker "root_layout" ])
    request
;;

let rendered_with_lookup () =
  match render_task_prompt (AR.Producer_tree [ marker "root_layout" ]) request
  with
  | Ok text -> text
  | Error detail -> failf "task prompt render failed: %s" detail
;;

(* A first review has nothing to confirm, and its prompt says nothing of
   earlier flaws. *)
let test_a_first_review_has_no_confirmation () =
  init ();
  check bool "no confirmation block" false
    (Astring.String.is_infix ~affix:"<confirmation_review>" (rendered_with_lookup ()))
;;

(* An operator override of the verification prompt written before it placed
   the confirmation still applies. A review with flaws to confirm does not
   render through it; a review with nothing to confirm still does. *)
let test_an_override_without_the_confirmation_stops_a_review_with_flaws () =
  init ();
  let placeholder = "{{confirmation_section}}" in
  let shipped = Prompt_registry.get_prompt Prompt_names.verification in
  check bool "the shipped prompt places the confirmation" true
    (Astring.String.is_infix ~affix:placeholder shipped);
  (match
     Prompt_registry.set_override
       Prompt_names.verification
       (String.concat "" (Astring.String.cuts ~sep:placeholder shipped))
   with
   | Ok () -> ()
   | Error detail -> failf "override: %s" detail);
  Fun.protect
    ~finally:(fun () -> Prompt_registry.clear_prompt_override Prompt_names.verification)
    (fun () ->
       check bool "a review with nothing to confirm renders" true
         (Result.is_ok (render_review None));
       match render_review (Some (confirmation ~new_flaws:[ new_flaw ])) with
       | Ok _ -> fail "a review with flaws to confirm rendered without them"
       | Error detail ->
         check bool "the refusal names the variable the override left out" true
           (Astring.String.is_infix ~affix:"confirmation_section" detail))
;;

(* With no new flaws the slot that lists them is left out, not rendered with
   an empty list. *)
let test_no_new_flaws_leave_their_slot_out () =
  init ();
  let slot =
    match
      Prompt_registry.render_prompt_template
        Prompt_names.verification_confirmation_new_flaws
        [ "new_flaws", "" ]
    with
    | Ok text -> String.trim text
    | Error detail -> failf "new flaws slot: %s" detail
  in
  match render_review (Some (confirmation ~new_flaws:[])) with
  | Error detail -> failf "render: %s" detail
  | Ok text ->
    check bool "the baseline reached the model" true
      (Astring.String.is_infix ~affix:(marker "baseline_id") text);
    check bool "the new flaws slot is left out" false (Astring.String.is_infix ~affix:slot text)
;;

let test_lookup_section_reaches_the_task_prompt () =
  init ();
  let text = rendered_with_lookup () in
  check bool "the lookup section is rendered" true
    (Astring.String.is_infix ~affix:"<live_lookup>" text);
  check bool "the root listing inside it is rendered" true
    (Astring.String.is_infix ~affix:(marker "root_layout") text);
  check bool "the initial lookup success state reaches the judge" true
    (Astring.String.is_infix
       ~affix:{|"evidence_lookup_succeeded":false|}
       text)
;;

(* A workspace producer with no playground renders its own lookup section:
   the absent-root status and the root it names, and none of the producer-tree
   section. *)
let test_absent_root_renders_its_own_lookup_section () =
  init ();
  match render_task_prompt (AR.Producer_root_absent { root = marker "root" }) request with
  | Error detail -> failf "task prompt render failed: %s" detail
  | Ok text ->
    check bool "the absent-root status reaches the judge" true
      (Astring.String.is_infix ~affix:(lookup_status "producer_root_absent") text);
    check bool "the missing root is named" true
      (Astring.String.is_infix ~affix:(marker "root") text);
    check bool "the held tools are named" true
      (Astring.String.is_infix ~affix:"tool_read_file" text);
    check bool "the producer-tree section is absent" false
      (Astring.String.is_infix ~affix:(lookup_status "producer_tree") text)
;;

let test_supplied_evidence_refs_reach_the_task_prompt () =
  init ();
  check bool "the submitted evidence refs are rendered" true
    (Astring.String.is_infix ~affix:(marker "evidence_refs") (rendered_with_lookup ()))
;;

(* A review with image artifacts names them in the prompt
    with their reference and hash — the text a text-only evaluator is degraded
    to — and a review without none renders no section at all, so the prompt of
    an imageless review is byte-identical to before this channel existed. *)
let test_image_evidence_section_reaches_the_task_prompt () =
  init ();
  let image_request =
    { request with
      evidence_images =
        [ { AR.image_reference = marker "image_reference"
          ; image_sha256 = marker "image_sha256"
          ; image_bytes = 42
          ; image_media_type = "image/png"
          ; image_body_base64 = "aGk="
          }
        ]
    }
  in
  let text =
    match render_task_prompt (AR.Producer_tree []) image_request with
    | Ok text -> text
    | Error detail -> failf "task prompt render failed: %s" detail
  in
  check bool "the image evidence section is rendered" true
    (Astring.String.is_infix ~affix:"<image_evidence>" text);
  check bool "the reference line names the artifact" true
    (Astring.String.is_infix ~affix:(marker "image_reference") text);
  check bool "the reference line carries the hash" true
    (Astring.String.is_infix ~affix:(marker "image_sha256") text);
  check bool "an imageless review renders no image section" true
    (not
       (Astring.String.is_infix
          ~affix:"<image_evidence>"
          (rendered_with_lookup ())))
;;

(* Every section template the code can select must exist and render. A section
   that cannot render is an error rather than an empty string, so a renamed or
   deleted template stops the review instead of quietly shrinking its prompt —
   but only if something exercises each branch. *)
let test_every_section_template_renders () =
  init ();
  let cases =
    (* Anchored on each fragment's own tag, not on a sentence inside it. The
       English sentences these once pinned stopped existing when the prompts
       were translated (#32133) and the check went silently stale: it had been
       asserting prose no template could produce. A tag is what the section is
       called, so it survives an edit to what the section says. *)
    [ "evidence only", AR.Producer_evidence_only, lookup_status "producer_evidence_only"
    ; "an unobserved namespace", AR.Producer_namespace {root="/owned/root"}, lookup_status "producer_namespace"
    ; "one producer tree", AR.Producer_tree [ "repos/masc" ], lookup_status "producer_tree"
    ; "an absent producer root",
      AR.Producer_root_absent { root = "playground/mcp-client" },
      lookup_status "producer_root_absent"
    ]
  in
  List.iter
    (fun (label, lookup_root, affix) ->
       match
         AR.build_prompt
           ~lookup
           ~lookup_root
           ~question:
             { AR.completion_contract = Some [ marker "contract_item" ]
             ; required_evidence = [ marker "evidence_item" ]
             ; evidence_posture = AR.Usable_artifacts 2
             ; few_shot_block = marker "few_shot_block"
             ; confirmation = Some (confirmation ~new_flaws:[ new_flaw ])
             }
           request
       with
       | Error detail -> failf "%s: prompt render failed: %s" label detail
       | Ok text ->
         check bool (label ^ ": its lookup template rendered") true
           (Astring.String.is_infix ~affix text);
         check bool (label ^ ": the contract section rendered") true
           (Astring.String.is_infix ~affix:(marker "contract_item") text);
         check bool (label ^ ": the required-evidence section rendered") true
           (Astring.String.is_infix ~affix:(marker "evidence_item") text);
         (* The calibration slot. It rode as a separate argument and nothing
            pinned that it landed; a template that stopped naming the variable
            would have dropped it in silence. *)
         check bool (label ^ ": the calibration block rendered") true
           (Astring.String.is_infix ~affix:(marker "few_shot_block") text);
         check bool (label ^ ": the evidence posture tag rendered") true
           (Astring.String.is_infix ~affix:"<evidence_posture>" text);
         List.iter
           (fun name ->
              check bool (label ^ ": the confirmation's " ^ name ^ " reached the model") true
                (Astring.String.is_infix ~affix:(marker name) text))
           [ "baseline_id"; "baseline_description"; "new_id"; "new_description" ];
         check bool (label ^ ": the evidence posture count reached the model")
           true (Astring.String.is_infix ~affix:"2개" text))
    cases
;;

(* The Goal proof template renders the goal's own declaration and the surface
   the judge holds. A variable it stops placing would leave the judge asked to
   compare a measure it was never shown, or holding read tools nobody described
   to it. *)
let test_goal_proof_prompt_renders_its_variables () =
  init ();
  match
    Prompt_registry.render_prompt_template
      Prompt_names.goal_verification_proof
      [ "goal_title", marker "goal_title"
      ; "measure", marker "measure"
      ; "procedure", marker "procedure"
      ; "reported_measurement", marker "reported_measurement"
      ; "lookup_section", marker "lookup_section"
      ]
  with
  | Error detail -> failf "goal proof prompt render failed: %s" detail
  | Ok text ->
    List.iter
      (fun name ->
         check bool (name ^ " is rendered") true
           (Astring.String.is_infix ~affix:(marker name) text))
      [ "goal_title"; "measure"; "procedure"; "reported_measurement"; "lookup_section" ]
;;

(* The Goal lookup template describes the tools and the root they resolve
   against. It is the Goal's own: the task template's prose names a producer
   sandbox and a submitter, neither of which a Goal has. *)
let test_goal_lookup_template_renders_the_surface () =
  init ();
  match
    Prompt_registry.render_prompt_template
      Prompt_names.goal_verification_lookup
      [ "lookup_tools", marker "lookup_tools"
      ; "lookup_root_layout", marker "root_layout"
      ; "submitted_sources", marker "submitted_sources"
      ]
  with
  | Error detail -> failf "goal lookup prompt render failed: %s" detail
  | Ok text ->
    check bool "the tools are named" true
      (Astring.String.is_infix ~affix:(marker "lookup_tools") text);
    check bool "the root listing is placed" true
      (Astring.String.is_infix ~affix:(marker "root_layout") text);
    check bool "the submitted sources are placed" true
      (Astring.String.is_infix ~affix:(marker "submitted_sources") text)
;;

(* Two code comments (completion_authority_agent.ml, workspace_verification_store.ml)
   cite the producer-tree slot as the place the judge is told to prefix a
   checkout-relative path before calling a file absent. The slot carries the
   sentence or the comments are wrong. *)
let test_the_producer_tree_slot_teaches_the_checkout_prefix () =
  init ();
  let text = rendered_with_lookup () in
  List.iter
    (fun (part, affix) ->
       check bool part true (Astring.String.is_infix ~affix text))
    [ "names the checkout prefix", "체크아웃의 접두 경로"
    ; "says the root is the sandbox root, not the repo", "저장소가 아니라"
    ]
;;

(* The producer-tree slot asks a completion for the snapshot and for an
   execution receipt behind a build claim. *)
let test_the_completion_lookup_asks_for_evidence () =
  init ();
  let text =
    match render_task_prompt (AR.Producer_tree [ marker "root_layout" ]) request with
    | Ok text -> text
    | Error detail -> failf "completion prompt render failed: %s" detail
  in
  List.iter
    (fun (what, affix) ->
       check bool (what ^ ": still asked of a completion") true
         (Astring.String.is_infix ~affix text))
    [ "the submitted snapshot", "제출될 때 참이었던"
    ; "an execution receipt", "실행 영수증"
    ]
;;

let () =
  Alcotest.run
    "review_prompt_sections"
    [ ( "sections reach the model"
      , [ test_case
            "lookup_section is rendered by the task review prompt"
            `Quick
            test_lookup_section_reaches_the_task_prompt
        ; test_case
            "an absent producer root renders its own lookup section"
            `Quick
            test_absent_root_renders_its_own_lookup_section
        ; test_case
            "evidence_refs is rendered where evidence is judged"
            `Quick
            test_supplied_evidence_refs_reach_the_task_prompt
        ; test_case
            "image evidence carries its reference and hash into the prompt"
            `Quick
            test_image_evidence_section_reaches_the_task_prompt
        ; test_case
            "every section template renders"
            `Quick
            test_every_section_template_renders
        ; test_case
            "a first review has no confirmation"
            `Quick
            test_a_first_review_has_no_confirmation
        ; test_case
            "an override without the confirmation stops a review with flaws"
            `Quick
            test_an_override_without_the_confirmation_stops_a_review_with_flaws
        ; test_case
            "no new flaws leave their slot out"
            `Quick
            test_no_new_flaws_leave_their_slot_out
        ; test_case
            "the producer-tree slot teaches the checkout prefix"
            `Quick
            test_the_producer_tree_slot_teaches_the_checkout_prefix
        ; test_case
            "the completion lookup asks for evidence"
            `Quick
            test_the_completion_lookup_asks_for_evidence
        ; test_case
            "the goal proof prompt renders its variables"
            `Quick
            test_goal_proof_prompt_renders_its_variables
        ; test_case
            "the goal lookup template renders the surface"
            `Quick
            test_goal_lookup_template_renders_the_surface
        ] )
    ]
;;
