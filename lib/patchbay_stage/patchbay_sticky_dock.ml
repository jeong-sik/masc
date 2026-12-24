module FC = Patchbay_first_class

type session_state =
  | Session_idle
  | Session_dragging of {
      subject : Patchbay_drop_board.drag_subject;
      latch : Patchbay_drop_board.sticky_latch option;
      last_refused : (Patchbay_drop_board.snap_target * float * Patchbay_drop_board.refusal_reason) option;
    }
  | Session_awaiting_intake of {
      subject : Patchbay_drop_board.drag_subject;
      latch : Patchbay_drop_board.sticky_latch;
      questions : Patchbay_drop_intake.intake_question list;
      draft_answers : (string * Patchbay_drop_intake.intake_answer) list;
    }

type drop_outcome =
  | Drop_no_target
  | Drop_committed of Patchbay_drop_intake.dock_commit
  | Drop_awaiting_intake of {
      latch : Patchbay_drop_board.sticky_latch;
      questions : Patchbay_drop_intake.intake_question list;
    }

(* ------------------------------------------------------------------------- *)
(* Public finite-state machine transitions & JSON projection                 *)
(* ------------------------------------------------------------------------- *)

let start_drag subject =
  Session_dragging { subject; latch = None; last_refused = None }

let move_drag ~(ctx : Patchbay_drop_board.patch_context) ~(thresholds : Patchbay_drop_board.snap_thresholds)
    ~(pointer : Patchbay_drop_board.point2d) ~(candidates : Patchbay_drop_board.snap_candidate list) = function
  | Session_idle -> Session_idle
  | Session_awaiting_intake _ as frozen -> frozen
  | Session_dragging { subject; latch; last_refused = _ } -> (
      match
        Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds ~subject ~current_latch:latch
          ~pointer ~candidates
      with
      | Patchbay_drop_board.Snap_free ->
          Session_dragging { subject; latch = None; last_refused = None }
      | Patchbay_drop_board.Snap_latched next_latch ->
          Session_dragging
            { subject; latch = Some next_latch; last_refused = None }
      | Patchbay_drop_board.Snap_near_refused { target; distance; reason } ->
          Session_dragging
            {
              subject;
              latch = None;
              last_refused = Some (target, distance, reason);
            })

let drop_drag ~(ctx : Patchbay_drop_board.patch_context) = function
  | Session_idle -> Error Patchbay_drop_intake.No_latched_target
  | Session_awaiting_intake { latch; questions; _ } as s ->
      Ok (s, Drop_awaiting_intake { latch; questions })
  | Session_dragging { latch = None; _ } -> Ok (Session_idle, Drop_no_target)
  | Session_dragging { subject; latch = Some latch; last_refused = _ } -> (
      match Patchbay_drop_target.evaluate_target_compatibility ~ctx ~subject latch.Patchbay_drop_board.target with
      | Error reason -> Error (Patchbay_drop_intake.Commit_refused reason)
      | Ok () -> (
          match Patchbay_drop_questions.questions_for_drop ~ctx ~subject latch.Patchbay_drop_board.target with
          | [] -> (
              match
                Patchbay_drop_commit.commit_drop ~ctx ~asked_fields:[] ~subject ~target:latch.Patchbay_drop_board.target
                  ~answers:[]
              with
              | Patchbay_drop_commit.Committed commit -> Ok (Session_idle, Drop_committed commit)
              | Patchbay_drop_commit.Commit_failed err -> Error err
              | Patchbay_drop_commit.Need_feedback_questions fb_qs ->
                  let next_state =
                    Session_awaiting_intake
                      {
                        subject;
                        latch;
                        questions = fb_qs;
                        draft_answers = [];
                      }
                  in
                  Ok
                    ( next_state,
                      Drop_awaiting_intake { latch; questions = fb_qs } ))
          | questions ->
              let next_state =
                Session_awaiting_intake
                  { subject; latch; questions; draft_answers = [] }
              in
              Ok (next_state, Drop_awaiting_intake { latch; questions })))

let submit_intake ~(ctx : Patchbay_drop_board.patch_context)
    ~(answers : (string * Patchbay_drop_intake.intake_answer) list) = function
  | (Session_idle | Session_dragging _) as s ->
      Error (s, Patchbay_drop_intake.No_active_intake_session)
  | Session_awaiting_intake { subject; latch; questions; draft_answers } -> (
      let merged = Patchbay_drop_intake.merge_answers ~prev:draft_answers ~incoming:answers in
      let preserved =
        Session_awaiting_intake
          { subject; latch; questions; draft_answers = merged }
      in
      let asked_fields =
        List.map (fun (q : Patchbay_drop_intake.intake_question) -> q.Patchbay_drop_intake.field_id) questions
      in
      match
        Patchbay_drop_commit.commit_drop ~ctx ~asked_fields ~subject ~target:latch.Patchbay_drop_board.target
          ~answers:merged
      with
      | Patchbay_drop_commit.Committed commit -> Ok (Session_idle, commit)
      | Patchbay_drop_commit.Commit_failed err -> Error (preserved, err)
      | Patchbay_drop_commit.Need_feedback_questions fb_qs ->
          let updated =
            Session_awaiting_intake
              {
                subject;
                latch;
                questions = questions @ fb_qs;
                draft_answers = merged;
              }
          in
          Error (updated, Patchbay_drop_intake.Missing_required_answer "exclude_actor"))

let cancel_session = function
  | Session_idle | Session_dragging _ | Session_awaiting_intake _ -> Session_idle

let snap_target_to_yojson = function
  | Patchbay_drop_board.Snap_bay_gap { insert_index } ->
      `Assoc [ ("kind", `String "bay_gap"); ("insert_index", `Int insert_index) ]
  | Patchbay_drop_board.Snap_bay_slot { bay_index; slot_index } ->
      `Assoc
        [
          ("kind", `String "bay_slot");
          ("bay_index", `Int bay_index);
          ("slot_index", `Int slot_index);
        ]
  | Patchbay_drop_board.Snap_cable_splice { cable_id } ->
      `Assoc [ ("kind", `String "cable_splice"); ("cable_id", `String cable_id) ]
  | Patchbay_drop_board.Snap_in_jack j ->
      `Assoc
        [ ("kind", `String "in_jack"); ("jack", `String (FC.in_jack_to_string j)) ]
  | Patchbay_drop_board.Snap_in_card a ->
      `Assoc
        [
          ("kind", `String "in_card");
          ("module", `String (FC.module_addr_to_string a));
        ]

let latch_to_yojson (l : Patchbay_drop_board.sticky_latch) =
  `Assoc
    [
      ("target", snap_target_to_yojson l.Patchbay_drop_board.target);
      ("x", `Float l.Patchbay_drop_board.anchor.Patchbay_drop_board.x);
      ("y", `Float l.Patchbay_drop_board.anchor.Patchbay_drop_board.y);
      ("distance", `Float l.Patchbay_drop_board.distance);
    ]

let subject_to_yojson = function
  | Patchbay_drop_board.Drag_module_bound a ->
      `Assoc
        [
          ("kind", `String "module_bound");
          ("module", `String (FC.module_addr_to_string a));
        ]
  | Patchbay_drop_board.Drag_module_template tpl ->
      `Assoc
        [
          ("kind", `String "module_template");
          ("template", `String (Patchbay_drop_board.module_template_to_string tpl));
        ]
  | Patchbay_drop_board.Drag_cable_from_jack j ->
      `Assoc
        [
          ("kind", `String "cable_from_jack");
          ("jack", `String (FC.out_jack_to_string j));
        ]
  | Patchbay_drop_board.Drag_cable_from_card a ->
      `Assoc
        [
          ("kind", `String "cable_from_card");
          ("module", `String (FC.module_addr_to_string a));
        ]

let question_kind_to_yojson = function
  | Patchbay_drop_intake.Q_ident { placeholder; suggestions } ->
      `Assoc
        [
          ("kind", `String "ident");
          ("placeholder", `String placeholder);
          ("suggestions", `List (List.map (fun s -> `String s) suggestions));
        ]
  | Patchbay_drop_intake.Q_slug { placeholder; suggestions } ->
      `Assoc
        [
          ("kind", `String "slug");
          ("placeholder", `String placeholder);
          ("suggestions", `List (List.map (fun s -> `String s) suggestions));
        ]
  | Patchbay_drop_intake.Q_select_one { options; default_key } ->
      `Assoc
        [
          ("kind", `String "select_one");
          ( "options",
            `List
              (List.map
                 (fun (o : Patchbay_drop_intake.intake_option) ->
                   `Assoc [ ("key", `String o.Patchbay_drop_intake.key); ("label", `String o.Patchbay_drop_intake.label) ])
                 options) );
          ( "default_key",
            match default_key with None -> `Null | Some k -> `String k );
        ]
  | Patchbay_drop_intake.Q_positive_int { min_value; default_value } ->
      `Assoc
        [
          ("kind", `String "positive_int");
          ("min_value", `Int min_value);
          ("default_value", `Int default_value);
        ]
  | Patchbay_drop_intake.Q_string_list { min_items; default_items } ->
      `Assoc
        [
          ("kind", `String "string_list");
          ("min_items", `Int min_items);
          ("default_items", `List (List.map (fun s -> `String s) default_items));
        ]
  | Patchbay_drop_intake.Q_bool { default_value } ->
      `Assoc [ ("kind", `String "bool"); ("default_value", `Bool default_value) ]
  | Patchbay_drop_intake.Q_confirm_operator_authority { detail } ->
      `Assoc
        [
          ("kind", `String "confirm_operator_authority");
          ("detail", `String detail);
        ]

let answer_to_yojson = function
  | Patchbay_drop_intake.Ans_string s -> `String s
  | Patchbay_drop_intake.Ans_int n -> `Int n
  | Patchbay_drop_intake.Ans_bool b -> `Bool b
  | Patchbay_drop_intake.Ans_string_list xs -> `List (List.map (fun s -> `String s) xs)

let session_to_yojson = function
  | Session_idle -> `Assoc [ ("state", `String "idle") ]
  | Session_dragging { subject; latch; last_refused } ->
      `Assoc
        [
          ("state", `String "dragging");
          ("subject", subject_to_yojson subject);
          ( "latch",
            match latch with None -> `Null | Some l -> latch_to_yojson l );
          ( "last_refused",
            match last_refused with
            | None -> `Null
            | Some (t, d, r) ->
                `Assoc
                  [
                    ("target", snap_target_to_yojson t);
                    ("distance", `Float d);
                    ("reason", `String (Patchbay_drop_board.refusal_reason_to_string r));
                  ] );
        ]
  | Session_awaiting_intake { subject; latch; questions; draft_answers } ->
      `Assoc
        [
          ("state", `String "awaiting_intake");
          ("subject", subject_to_yojson subject);
          ("latch", latch_to_yojson latch);
          ( "questions",
            `List
              (List.map
                 (fun (q : Patchbay_drop_intake.intake_question) ->
                   `Assoc
                     [
                       ("field_id", `String q.Patchbay_drop_intake.field_id);
                       ("prompt_ko", `String q.Patchbay_drop_intake.prompt_ko);
                       ("required", `Bool q.Patchbay_drop_intake.required);
                       ("spec", question_kind_to_yojson q.Patchbay_drop_intake.kind);
                     ])
                 questions) );
          ( "draft_answers",
            `Assoc
              (List.map (fun (k, v) -> (k, answer_to_yojson v)) draft_answers) );
        ]
