module R = Login_routes
module T = Patchbay_toml
module Plan = Server_patch_plan
module Sample = Server_patch_plan_sample
module Runtime = Server_patch_plan_runtime
module Store = Patchbay_patch_store
module Offered = Patchbay_offered_jacks

open Result.Syntax

let path = "/api/v1/auth/patch-plans"
let choices_path = path ^ "/runtimes"
let review_path = path ^ "/review"
let rehearse_path = path ^ "/rehearse"

let error status message = R.json status ["error", `String message]

type follow_up = { history : Plan.exchange list; proposal_toml : string option }

let sorted fields = List.sort (fun (a, _) (b, _) -> String.compare a b) fields

(* Only the visible exchanges of this sheet and a candidate document. An
   exchange cannot specify a runtime, tool, grant, or authoritative role. *)
let follow_up fields =
  let bad = error R.Bad_request_400 "Invalid patch planning follow-up." in
  let rec exchanges acc = function
    | [] -> Ok (List.rev acc)
    | `Assoc row :: rest ->
        (match sorted row with
         | ["answer", `String answer; "request", `String request]
           when String.trim request <> "" && String.trim answer <> "" ->
             exchanges ({Plan.request; answer} :: acc) rest
         | _ -> Error bad)
    | _ -> Error bad
  in
  match fields with
  | [] -> Ok None
  | [_, `Assoc values] ->
      (match sorted values with
       | ["history", `List (_ :: _ as rows); "proposal_toml", previous] ->
           let* history = exchanges [] rows in
           let* proposal_toml = match previous with
             | `Null -> Ok None
             | `String toml -> Ok (Some toml)
             | _ -> Error bad
           in
           Ok (Some {history; proposal_toml})
       | _ -> Error bad)
  | _ -> Error bad

let draft_request body =
  let bad = error R.Bad_request_400 "Provide a patch_id, draft_toml and expected_revision." in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error bad
  | `Assoc fields ->
      let common, action = List.partition (fun (key, _) ->
        List.mem key ["draft_toml"; "expected_revision"; "patch_id"]) fields in
      (match sorted common with
       | ["draft_toml", `String draft_toml; "expected_revision", revision;
          "patch_id", `String patch_id] ->
           let* expected_revision = match revision with
             | `Null -> Ok None
             | `String text ->
                 Agent_core_sha256.of_hex text
                 |> Result.map Option.some
                 |> Result.map_error (fun _ ->
                      error R.Bad_request_400
                        "expected_revision must be a saved patch revision or null for a new patch.")
             | _ -> Error bad
           in
           Ok (patch_id, draft_toml, expected_revision, sorted action)
       | _ -> Error bad)
  | _ -> Error bad

let request body =
  let* patch_id, draft_toml, revision, fields = draft_request body in
  let bad = error R.Bad_request_400 "Provide a runtime_id for the patch plan." in
  match List.partition (fun (key, _) -> String.equal key "runtime_id") fields with
  | [_, `String runtime], action ->
      let* runtime_id = Authz_types.Runtime_id.of_string runtime |> Result.map_error (fun _ -> bad) in
      Ok (runtime_id, patch_id, draft_toml, revision, action)
  | _ -> Error bad

let check ~config ~replaces ~id (caller : Runtime.caller) toml =
  let writer = Patchbay_caller.writer caller.who in
  match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Store.check_with_base ~config ~caller:writer ~replaces ~id ~toml) with
  | Store.Saved pair -> Ok pair
  | Save_validation_failure reason | Save_jack_refused reason -> Error (R.Bad_request_400, reason)
  | Save_walk_law_failure refusals ->
      Error (R.Bad_request_400, String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
  | Save_authority_denied reason -> Error (R.Forbidden_403, reason)
  | Save_already_exists _ | Save_revision_conflict _ ->
      Error (R.Conflict_409, "The stored patch changed. Open its current revision to plan again.")
  | Save_storage_failure _ -> Error (R.Service_unavailable_503, "Could not check the stored patch.")

(* A canonical stored document omits empty tables. A submission must keep
   the user's explicit instruction to clear a previously nonempty table. *)
let submission (sections : T.sections) (doc : T.patch_doc) =
  (if sections.has_rules && List.is_empty doc.outside_text then "outside_text = []\n" else "")
  ^ (if sections.has_judges && List.is_empty doc.judges then "judges = []\n" else "")
  ^ T.to_toml_string doc

(* The same panel name can be wired differently in two patches. Only the
   panel's ports belong in the planning tools, never the seats or prompts. *)
let draft_panels (base : T.patch_doc) (offer : Offered.t) =
  match Patchbay_fusion_wiring.presets ~utilities:base.utilities with
  | [] -> offer
  | presets ->
      let rings = Patchbay_jack_rings.can_ring ~installed:offer.installed
        (In_patch { patch = base; others = [] }) in
      List.fold_right (fun preset (acc : Offered.t) ->
        let module_addr = Patchbay_first_class.Mod_fusion preset in
        let module_out_jacks = Offered.offered_out_jacks_of_owner ~rings module_addr in
        let panel = { Offered.module_addr; finished = false; module_out_jacks } in
        { acc with modules = panel :: acc.modules; out_jacks = module_out_jacks @ acc.out_jacks })
        presets offer

let catalog ~config ~current ~base () =
  let* (caller : Runtime.caller) = current () in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let access, offer = Server_person_patches.offered ~config caller.who in
    let* offer =
      if Patchbay_caller.can_read ~access base then Ok (draft_panels base offer)
      else Error "You cannot read this patch."
    in
    let at = Patchbay_offered_in_jacks.jacks_at offer in
    let module F = Patchbay_first_class in
    let schedule (id, target) =
      match target with
      | Some keeper when Option.is_some (at (F.Mod_keeper keeper)) ->
          Some (`Assoc ["schedule", `String (F.module_addr_to_string (F.Mod_schedule id));
                        "recipient", `String (F.module_addr_to_string (F.Mod_keeper keeper))])
      | Some _ | None -> None
    in
    let schedules = offer.schedules in
    (* Only the Keepers this person can see are named. *)
    let groups =
      Patchbay_group_rosters.load_group_members ~base_path:config.Workspace.base_path
        ~config_root:(Store.config_root_of config)
      |> List.map (fun (group, names) ->
           group, List.filter (fun name -> Option.is_some (at (F.Mod_keeper name))) names)
    in
    let members group =
      List.find_opt (fun (id, _) -> F.equal_slug id group) groups
      |> Option.fold ~none:[] ~some:snd
    in
    let group_members (group, names) =
      let address = F.Mod_group group in
      Option.map (fun _ ->
        `Assoc ["group", `String (F.module_addr_to_string address);
                "members", `List (List.map (fun name -> `String name) names)]) (at address)
    in
    let index = `Assoc (("schedule_targets", `List (List.filter_map schedule schedules)) ::
      ("group_members", `List (List.filter_map group_members groups)) ::
      Server_person_patches.catalog_fields ~config ~access offer) in
    Ok {Plan.index; schedules; at; members; finished_goals = Patchbay_offered_in_jacks.finished_goals offer})

let delivery ~config ~caller ~(base : T.patch_doc) (doc : T.patch_doc) =
  let reading = Runtime_account_access.reading_of_trusted caller.Runtime.trusted in
  let undelivered = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Patchbay_keeper_delivery.undelivered_cables ~config ~reading doc)
  in
  let is_new (u : Patchbay_keeper_delivery.undelivered_cable) =
    not (List.exists (fun (c : Patchbay_signal.cable) -> String.equal u.cable_id c.id) base.cables)
  in
  match List.find_opt is_new undelivered with
  | None -> Ok doc
  | Some row ->
      Error (Patchbay_first_class.in_jack_to_string row.to_jack ^ ": "
             ^ Patchbay_passage.not_delivered_to_string row.reason)

let ids cables = `List (List.map (fun (c : Patchbay_signal.cable) -> `String c.id) cables)

let change_ids (changes : Patchbay_cable_changes.t) =
  ["added", ids changes.added; "removed", ids changes.removed]

(* A review has the same edit, credential and activation boundaries as a
   model proposal. Only the model path receives a function to run a turn. *)
let with_draft ~base_path ~current ~patch_id ~expected_revision ~draft_toml decide =
  let answer =
    let config = Workspace.default_config base_path in
    let replaces = match expected_revision with None -> Store.Nothing | Some r -> Store.Revision r in
    let verify = check ~config ~replaces ~id:patch_id in
    let checked caller text = Result.map fst (verify caller text) in
    let recheck () = current () |> Result.map_error (fun s -> R.Forbidden_403, s) in
    let* caller = recheck () in
    let parse text = T.parse_submission ~id:patch_id text
      |> Result.map_error (fun e -> R.Bad_request_400, T.parse_error_to_string e) in
    let* initial, sections = parse draft_toml in
    let submit = submission sections in
    let input = if Option.is_none expected_revision && initial.enabled
      then submit {initial with enabled = false} else draft_toml in
    let* base, stored = verify caller input in
    let check candidate =
      let* caller = current () in
      let* doc = checked caller (submit candidate) |> Result.map_error snd in
      delivery ~config ~caller ~base doc
    in
    let read = catalog ~config ~current ~base in
    let result = decide ~base ~parse ~read ~check in
    let* caller = recheck () in
    (* A conflict or a lost grant during preview checks or a tool call
       must take precedence over a bad preview or client failure. *)
    let* _ = checked caller input in
    let* answer = result in
    let activation (draft : T.patch_doc) =
      (* Even a disabled edit may not be safe to switch on. The selection
         may have left out the removal that made activation possible. *)
      if draft.enabled then Ok (`Allowed draft)
      else match checked caller (submit {draft with enabled = true}) with
        | Ok candidate -> Ok (`Allowed candidate)
        | Error (status, why) when status = R.Bad_request_400 -> Ok (`Blocked why)
        | Error failure -> Error failure
    in
    let checked_fields draft changes =
      let* activation = activation draft in
      let blocked = match activation with `Allowed _ -> `Null | `Blocked why -> `String why in
      Ok (activation, ["toml", `String (submit draft); "activation_blocked", blocked] @ change_ids changes)
    in
    let trial ~mode candidate input =
      let* catalog = read () |> Result.map_error (fun e -> R.Bad_request_400, e) in
      let preview = Sample.preview ~config ~caller ~catalog ~draft:candidate ~trial:mode input in
      let* caller = recheck () in
      let* _ = checked caller (submit candidate) in
      preview |> Result.map_error (fun e -> R.Bad_request_400, e)
    in
    match answer with
    | `Turn (Plan.Replied message) -> Ok ["kind", `String "reply"; "message", `String message]
    | `Turn (Plan.Restored message) -> Ok ["kind", `String "restored"; "message", `String message]
    | `Turn (Plan.Proposed {proposal = {draft; changes; since_previous; explanation; evidence}; note; catalog}) ->
        let* _, fields = checked_fields draft changes in
        let since_previous = match since_previous with
          | None -> `Null
          | Some step -> `Assoc (change_ids step)
        in
        Ok (["kind", `String "proposed"; "explanation", `String explanation;
             "note", (match note with None -> `Null | Some note -> `String note);
             "evidence", Server_patch_plan_sources.to_json evidence;
             "examples", Sample.choices ~catalog draft changes;
             "since_previous", since_previous] @ fields)
    | `Selection (draft, changes, sample) ->
        let* activation, fields = checked_fields draft changes in
        let* result = match activation, sample with
          | `Blocked _, _ | `Allowed _, None -> Ok `Null
          | `Allowed candidate, Some input ->
              Result.map fst (trial ~mode:Sample.Selection candidate input)
        in
        Ok (["kind", `String "checked"; "sample", result] @ fields)
    | `Rehearsal (input, kind) ->
        (* Only the revision from the checked write can supply the other
           side. Never trust a second document supplied by the browser. *)
        let* before = match kind, stored with
          | `Draft, _ | `Compare, None -> Ok None
          | `Compare, Some doc ->
              let reader = Lane_addon_visibility.reader_of_request caller.who in
              if not (Patchbay_caller.can_read ~access:reader.access doc) then
                Error (R.Forbidden_403, "You cannot read the stored patch.")
              else
                let* previous = activation doc in
                (match previous with
                 | `Allowed saved -> Ok (Some saved)
                 | `Blocked why -> Error (R.Bad_request_400, "Stored patch: " ^ why))
        in
        let uses_source doc = Sample.uses_source doc input in
        let* () =
          if uses_source base || Option.fold ~none:false ~some:uses_source before then Ok ()
          else Error (R.Bad_request_400, "Choose an event wired in this trial.")
        in
        let* enabled = activation base in
        (match enabled with
         | `Blocked why -> Ok ["kind", `String "blocked"; "reason", `String why]
         | `Allowed candidate ->
             let mode = match kind with `Draft -> Sample.Rehearsal | `Compare -> Sample.Compare before in
             let* sample, other = trial ~mode candidate input in
             match kind with
             | `Draft -> Ok ["kind", `String "rehearsed"; "sample", sample; "without_goal", other]
             | `Compare -> Ok ["kind", `String "compared"; "sample", sample; "before", other])
  in
  match answer with Ok fields -> R.json R.Ok_200 fields | Error (status, reason) -> error status reason

let plan ~base_path ~current ~turn ~patch_id ~expected_revision ~draft_toml ~follow_up ~plan =
  with_draft ~base_path ~current ~patch_id ~expected_revision ~draft_toml
    (fun ~base ~parse ~read ~check ->
      let* edit = match follow_up with
        | None -> Ok (Plan.start base)
        | Some {history; proposal_toml} ->
            let* preview = match proposal_toml with
              | None -> Ok None
              | Some text ->
                  let* (previous : T.patch_doc), _ = parse text in
                  Ok (Some previous.cables)
            in
            Plan.resume ~read ~check ~history ~preview base
            |> Result.map_error (fun message -> R.Bad_request_400, message)
      in
      Plan.ask ~read ~check ~turn ~plan edit
      |> Result.map (fun answer -> `Turn answer)
      |> Result.map_error (fun reason -> R.Bad_gateway_502, reason))

let with_account ~current ~body f =
  let current () = current () |> Result.map_error (fun _ -> "The original session is no longer authorized.") in
  match request body with
  | Error answer -> answer
  | Ok (runtime_id, patch_id, draft_toml, expected_revision, action) ->
      match Runtime.admit ~current ~runtime_id with
      | Error reason -> error R.Forbidden_403 reason
      | Ok authorized ->
          f ~authorized ~current:(fun () -> Runtime.refresh authorized)
            ~patch_id ~expected_revision ~draft_toml action

let run ~env ~base_path ~current ~body =
  with_account ~current ~body (fun ~authorized ~current ~patch_id ~expected_revision ~draft_toml fields ->
    let previous, fields = List.partition (fun (key, _) -> String.equal key "follow_up") fields in
    match follow_up previous, fields with
    | Error answer, _ -> answer
    | Ok follow_up, ["plan", `String instruction] when String.trim instruction <> "" ->
        plan ~base_path ~current ~turn:(Runtime.turn ~env ~base_path authorized)
          ~patch_id ~expected_revision ~draft_toml ~follow_up ~plan:instruction
    | Ok _, _ -> error R.Bad_request_400 "Provide a plan.")

let review ~base_path ~current ~body =
  with_account ~current ~body (fun ~authorized:_ ~current ~patch_id ~expected_revision ~draft_toml ->
    function
    | (["selection_toml", `String text]
      | ["sample", _; "selection_toml", `String text]) as fields ->
        with_draft ~base_path ~current ~patch_id ~expected_revision ~draft_toml
          (fun ~base ~parse ~read ~check ->
            let* sample = match List.assoc_opt "sample" fields with
              | None -> Ok None
              | Some value -> Sample.read value |> Result.map Option.some
                              |> Result.map_error (fun message -> R.Bad_request_400, message)
            in
            let* (selection : T.patch_doc), _ = parse text in
            let* draft, changes = Plan.review_selection ~read ~check base selection.cables
              |> Result.map_error (fun message -> R.Bad_request_400, message) in
            Ok (`Selection (draft, changes, sample)))
    | _ -> error R.Bad_request_400 "Provide only the connections to review.")

(* Rehearse an editor's whole draft, including its utilities and existing
   routes. No Runtime, model grant, invocation or publication is involved. *)
let rehearse ~base_path ~current ~body =
  let editor () =
    let* (caller : Runtime.caller) = current () in
    match Auth_gate.holds caller.who Masc_domain.CanBroadcast with
    | Ok _ -> Ok caller
    | Error _ -> Error (error R.Forbidden_403 "Patch editing permission is required.")
  in
  let as_admin (caller : Runtime.caller) =
    Result.is_ok (Auth_gate.holds caller.who Masc_domain.CanAdmin)
  in
  let request =
    let* initial = editor () in
    let* fields = draft_request body in
    Ok (initial, fields)
  in
  match request with
  | Error answer -> answer
  | Ok (initial, (patch_id, draft_toml, expected_revision,
                 ((["sample", value] | ["compare_saved", `Bool true; "sample", value]) as action))) ->
      let current () =
        match editor () with
        | Ok caller when Authz_types.User_id.equal caller.person.user_id initial.person.user_id
                         && Bool.equal (as_admin initial) (as_admin caller) ->
            Ok caller
        | Ok _ | Error _ -> Error "The original editor is no longer authorized."
      in
      with_draft ~base_path ~current ~patch_id ~expected_revision ~draft_toml
        (fun ~base:_ ~parse:_ ~read:_ ~check:_ ->
           let* sample = Sample.read value |> Result.map_error (fun e -> R.Bad_request_400, e) in
           Ok (`Rehearsal (sample, if List.mem_assoc "compare_saved" action then `Compare else `Draft)))
  | Ok _ -> error R.Bad_request_400 "Provide one example event for the draft."
