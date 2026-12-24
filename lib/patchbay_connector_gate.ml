(* ------------------------------------------------------------------------- *)
(* A connector user's message, and the answer to it                             *)
(* ------------------------------------------------------------------------- *)

type connector_path_shut =
  | Connector_path_not_wired
  | Connector_path_unread
  | Connector_path_off of { patch_id : string }
  | Connector_path_not_vouched of {
      patch_id : string;
      reason : Patchbay_passage.not_delivered;
    }

(* Why the patch does not authorize the Keeper's channel path now. A save asked the
   same, but whose Keeper it is and whether the patch's owner is active can
   change after it. An operator's patch opens every Keeper, and the accounts
   are not read for one. *)
let withheld_from_connector (patch : Patchbay_toml.patch_doc) ~keeper_name =
  let reading = lazy (Runtime_account_access.read_once ()) in
  match
    Patchbay_toml.admission
      ~owner_standing:(fun owner -> Patchbay_group_rosters.owner_standing_in (Lazy.force reading) owner)
      ~receiver:(fun name -> Patchbay_keeper_delivery.keeper_receiver_in (Lazy.force reading) name)
      patch keeper_name
  with
  | Patchbay_loop_laws.Recipients.Allow true -> None
  | Allow false -> Some Patchbay_passage.Operator_patch_required
  | Withhold reason -> Some (fst (Patchbay_keeper_delivery.withheld_because reason))
  | Await -> Some Patchbay_passage.Keeper_owner_unread

(* The account decision precedes this selection. A cable cannot grant access.
   Only a condition about a group pays for a directory and roster scan. *)
let connector_gate ~(config : Workspace.config) condition =
  let groups = lazy (
    let owner_of =
      Runtime_account_access.engine_keeper_admission_of
        (Runtime_account_access.read_once ())
    in
    let members, unread =
      Patchbay_group_rosters.read_group_members ~owner_of ~base_path:config.base_path
        ~config_root:(Patchbay_routing.config_root_of config)
    in
    (Patchbay_group_rosters.rosters_of ~base_path:config.base_path members, Patchbay_group_rosters.members_unread_of unread,
     Patchbay_group_rosters.group_scan unread, List.map fst unread.Patchbay_group_rosters.declarations))
  in
  match Patchbay_routing.gate_reader ~config ~groups ~assuming:None condition with
  | Patchbay_engine.Gate_opens -> None
  | Gate_shuts -> Some Patchbay_passage.Gate_shut
  | Gate_unread -> Some Patchbay_passage.Gate_unread

let connector_path ~keeper_name ~required ~writer ~gate path =
  match Patchbay_connector_path.choose ~required ~writer path with
  | Outside_text_laws.Ordinary_route -> Ok None
  | (Path_required | Test_gate) as decision -> (
      match path with
      | Not_wired -> Error Connector_path_not_wired
      | Turned_off patch -> Error (Connector_path_off { patch_id = patch.id })
      | Carried { patch; cable } ->
          let withheld =
            match decision with
            | Path_required -> Some Patchbay_passage.Writer_filtered
            | Test_gate -> (
                match withheld_from_connector patch ~keeper_name with
                | Some reason -> Some reason
                | None -> Option.bind cable.gate gate)
            | Ordinary_route -> None
          in
          Ok (Some (patch, cable, withheld)))

let not_vouched (patch : Patchbay_toml.patch_doc) reason =
  Connector_path_not_vouched { patch_id = patch.id; reason }

(* The guest list reflects the wiring, both writer selections and the
   authority over this Keeper. A dynamic gate is sampled at passage time. *)
let connector_path_shut ~keeper_name patches =
  let closed path =
    match connector_path ~keeper_name ~required:true ~writer:Guest
            ~gate:(fun _ -> None) (path ~keeper_name patches) with
    | Error shut -> Some shut
    | Ok None -> None
    | Ok (Some (patch, _, withheld)) -> Option.map (not_vouched patch) withheld
  in
  match closed Patchbay_connector_path.message_path with
  | Some shut -> Some shut
  | None -> closed Patchbay_connector_path.answer_path

let changes_connector_paths = function
  (* A held person acts for no patch, and the publication does not name who is
     held. *)
  | Authz_zone.Held -> true
  | Authz_zone.Recorded kind -> (
      let module K = Authz_record.Kind in
      match kind with
      (* A code grant belongs to its owner's registration. Unlinking or
         replacing it can hide every guest without writing a guest record. *)
      | K.Slack_guest | K.Slack_link -> true
      (* Whether the owner of a patch acts. A cancel lifts a hold, and so does
         the end of an Admin assignment that is written again after its first
         try was given up. A deletion ends the guests of the person's Keepers
         too. *)
      | K.Principal | K.Revocation_cancel | K.Admin_assignment -> true
      (* A Keeper is on record before its first guest, and keeps its owner. *)
      | K.Keeper | K.Operator_keeper -> false
      (* A person who joins owns no patch yet. *)
      | K.Admission -> false
      (* Who may read the list, not what it holds. *)
      | K.Invite | K.Registration | K.Session | K.Pat | K.Permission_set
      | K.Permission_set_attachment ->
          false
      (* Provider accounts and Runtimes. *)
      | K.Provider_account | K.Purge | K.Runtime | K.Runtime_grant
      | K.Permission_revocation
      | K.Internal_service_credential | K.Player_credential ->
          false
      (* No zone of a serving server publishes these
         ({!Provider_accounts_view.changes_the_list}). *)
      | K.Mode_event | K.Delegate_policy | K.Trigger_evidence
      | K.Lease_terminal_evidence | K.Preauthorized_expiry | K.Local_recovery ->
          false)

let subscribe_connector_paths_changed changed =
  Authz_zone.subscribe (fun publication ->
      if changes_connector_paths publication then changed ())

let read_connector_path ~config ~keeper_name ~writer side =
  Patchbay_connector_path.read ~config_root:(Patchbay_routing.config_root_of config) ~keeper_name ~writer side
  |> Result.map_error (fun () -> Connector_path_unread)

let selected_connector_path ~config ~keeper_name ~writer side =
  Result.bind (read_connector_path ~config ~keeper_name ~writer side)
    (connector_path ~keeper_name ~required:true ~writer ~gate:(connector_gate ~config))

let follows_connector_message ~config ~keeper_name ~writer =
  read_connector_path ~config ~keeper_name ~writer `Message
  |> Result.map (fun path ->
         Patchbay_connector_path.choose ~required:false ~writer path = Outside_text_laws.Test_gate)

let follow_connector_message ~writer ~(config : Workspace.config)
    ~keeper_name ~arrived =
  match selected_connector_path ~config ~keeper_name ~writer `Message with
  | Error shut -> Error shut
  | Ok None -> Error Connector_path_not_wired
  | Ok (Some (patch, cable, withheld)) ->
      let now = Time_compat.now () in
      let record operation_id =
        Patchbay_keeper_delivery.record_passage ~config ~now ~patch_id:patch.id ~cable_id:cable.id
          ~ends:(Patchbay_signal.ends_of_cable cable)
          ~envelope:(Patchbay_connector_path.message_event ~writer ~keeper_name ~operation_id)
          ~receiver:(Patchbay_passage.Connector_turn { keeper = keeper_name })
          (match withheld with
          | None -> Patchbay_passage.Delivered { row_id = Some operation_id }
          | Some reason -> Patchbay_passage.Not_delivered reason)
      in
      (match arrived with
      | [] -> ()
      | _ :: _ ->
          List.iter record arrived;
          Workspace_dataset_event.announce Workspace_dataset_event.Patchbay);
      (match withheld with
      | None -> Ok ()
      | Some reason -> Error (not_vouched patch reason))

let owner_mention_cable ~config ~keeper_name ~channel_id =
  Patchbay_connector_path.read_owner_mention ~config_root:(Patchbay_routing.config_root_of config)
    ~keeper_name ~channel_id
  |> Result.map_error (fun () -> Connector_path_unread)

let owner_mention_withheld ~config ({ cable; _ } : Patchbay_connector_path.owner_mention) =
  Option.bind cable.gate (connector_gate ~config)

let record_owner_mention ~(config : Workspace.config) ~keeper_name ~channel_id ~event_id
    ({ patch; cable; channels = _ } : Patchbay_connector_path.owner_mention) outcome =
  Patchbay_keeper_delivery.record_passage ~config ~now:(Time_compat.now ()) ~patch_id:patch.id ~cable_id:cable.id
    ~ends:(Patchbay_signal.ends_of_cable cable)
    ~envelope:(Patchbay_connector_path.owner_mention_event ~keeper_name ~channel_id ~event_id)
    ~receiver:(Patchbay_passage.Keeper { name = keeper_name; wake = cable.wake })
    outcome;
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

type connector_answer_refusal =
  | Review_blocked of Patch_walk_laws.block_reason
  | Review_failed of Patch_walk_laws.failure
  | Connector_review_changed
  | Connector_not_receiving
  | Connector_standing_unread

type connector_answer_held =
  | Connector_answer_path_shut of connector_path_shut
  | Connector_answer_refused of connector_answer_refusal

type connector_standing = Connector_let_in | Connector_let_out | Connector_unread

(* What the cable's passage line says of a refused answer, in the words the
   log has for a walk's end. It holds nothing of the answer: the whole
   workspace reads the line. *)
let connector_answer_refusal_ko = function
  | Review_blocked reason -> "검토 차단: " ^ Patchbay_event_words.walk_block_reason_ko reason
  | Review_failed failure -> "검토 실패: " ^ Patchbay_event_words.walk_failure_ko failure
  | Connector_review_changed -> "검토 중 답장 경로가 바뀜"
  | Connector_not_receiving -> "받는 사람의 권한이 바뀜"
  | Connector_standing_unread -> "받는 사람의 권한을 읽지 못함"

let guards_connector_answer ~config ~keeper_name ~writer =
  read_connector_path ~config ~keeper_name ~writer `Answer
  |> Result.map (fun path ->
         match Patchbay_connector_path.choose ~required:false ~writer path, path with
         | Test_gate, Carried { patch; cable } ->
             Option.is_some cable.gate
             || Option.is_some (Patchbay_first_class.connector_review cable.from_jack)
             || Option.is_some (withheld_from_connector patch ~keeper_name)
         | (Ordinary_route | Path_required), _
         | Test_gate, (Not_wired | Turned_off _) -> false)

let follow_connector_answer ~writer ~ground ~(config : Workspace.config) ~keeper_name
    ~operation_id ~event ~draft ~standing =
  (* Once held, the draft needs a matching cable on release, including when
     this writer would ordinarily have streamed without one. *)
  let current () = selected_connector_path ~config ~keeper_name ~writer `Answer in
  match current () with
  | Error shut -> Error (Connector_answer_path_shut shut)
  | Ok None -> Error (Connector_answer_path_shut Connector_path_not_wired)
  | Ok (Some (patch, cable, withheld)) ->
      let settled outcome result =
        Patchbay_keeper_delivery.record_passage ~config ~now:(Time_compat.now ()) ~patch_id:patch.id
          ~cable_id:cable.id
          ~ends:(Patchbay_signal.ends_of_cable cable)
          ~envelope:(Patchbay_connector_path.answer_event ~writer ~keeper_name ~operation_id)
          ~receiver:(Patchbay_passage.Connector_reply { keeper = keeper_name })
          outcome;
        Workspace_dataset_event.announce Workspace_dataset_event.Patchbay;
        result
      in
      let refused refusal =
        settled
          (Patchbay_passage.Refused { detail = connector_answer_refusal_ko refusal })
          (Error (Connector_answer_refused refusal))
      in
      let denied reason =
        settled
          (Patchbay_passage.Not_delivered reason)
          (Error (Connector_answer_path_shut (not_vouched patch reason)))
      in
      let admitted action =
        match standing () with
        | Connector_let_in -> action ()
        | Connector_let_out -> refused Connector_not_receiving
        | Connector_unread -> refused Connector_standing_unread
      in
      let release () =
        admitted (fun () ->
            settled
              (Patchbay_passage.Delivered { row_id = Some operation_id })
              (Ok ()))
      in
      let before_review reviewer action =
        match reviewer with
        | Patchbay_walks.Not_reviewed -> action ()
        | Reviewed_by _ -> admitted action
      in
      match (withheld, Patchbay_connector_path.answer_reviewer patch cable) with
      | Some reason, _ -> denied reason
      | None, Error (_ : Patchbay_first_class.slug) ->
          refused (Review_failed Patch_walk_laws.Review_error)
      | None, Ok reviewer -> before_review reviewer (fun () ->
          match
            Patchbay_walk_host.connector_answer ~ground ~config ~patch_id:patch.id
              ~reviewer ~operation_id ~event ~draft
          with
          | Patch_walk_laws.Blocked reason -> refused (Review_blocked reason)
          | Patch_walk_laws.Failed failure -> refused (Review_failed failure)
          | Patch_walk_laws.Answered (_ : string) -> release ()
          | Patch_walk_laws.Answered_reviewed (_ : string) -> (
              (* A walk may suspend. Read the gate and reviewer again after
                 it returns. No earlier approval applies to a different walk. *)
              match current () with
              | Error _ | Ok None -> refused Connector_review_changed
              | Ok (Some (_, _, Some reason)) -> denied reason
              | Ok (Some (now, link, None)) ->
                  if String.equal patch.id now.id && String.equal cable.id link.id
                     && Patchbay_connector_path.answer_reviewer now link = Ok reviewer
                  then release ()
                  else refused Connector_review_changed))
