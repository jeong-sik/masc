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

let () =
  Alcotest.run
    "review_prompt_sections"
    [ ( "sections reach the model"
      , [ test_case
            "lookup_section is rendered by the task review prompt"
            `Quick
            test_lookup_section_reaches_the_task_prompt
        ; test_case
            "evidence_refs is rendered where evidence is judged"
            `Quick
            test_supplied_evidence_refs_reach_the_task_prompt
        ; test_case
            "image evidence carries its reference and hash into the prompt"
            `Quick
            test_image_evidence_section_reaches_the_task_prompt
        ; test_case
            "an override without the confirmation stops a review with flaws"
            `Quick
            test_an_override_without_the_confirmation_stops_a_review_with_flaws
        ] )
    ]
;;
