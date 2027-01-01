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

(* The patch first: a cable that may not carry for the Keeper asks no
   condition. *)
let withheld_at_cable ~keeper_name ~gate patch (cable : Patchbay_signal.cable) =
  match withheld_from_connector patch ~keeper_name with
  | Some reason -> Some reason
  | None -> Option.bind cable.gate gate

let followed_cable_withheld ~config ~keeper_name patch cable =
  withheld_at_cable ~keeper_name ~gate:(connector_gate ~config) patch cable

let connector_path ~keeper_name ~required ~writer ~gate path =
  match Patchbay_connector_path.choose ~required ~writer path with
  | Outside_text_laws.Ordinary_route -> Ok None
  | (Path_required | Test_gate) as decision -> (
      match path with
      | Not_wired -> Error Connector_path_not_wired
      | Filtered patch ->
          Error (Connector_path_not_vouched { patch_id = patch.id; reason = Writer_filtered })
      | Turned_off patch -> Error (Connector_path_off { patch_id = patch.id })
      | Carried { patch; cable } ->
          let withheld =
            match decision with
            | Path_required -> Some Patchbay_passage.Writer_filtered
            | Test_gate -> withheld_at_cable ~keeper_name ~gate patch cable
            | Ordinary_route -> None
          in
          Ok (Some (patch, cable, withheld)))

let not_vouched (patch : Patchbay_toml.patch_doc) reason =
  Connector_path_not_vouched { patch_id = patch.id; reason }

(* The guest list reflects the wiring, both writer selections and the
   authority over this Keeper. A dynamic gate is sampled at passage time. *)
type guest_path = {
  request_patch_id : string;
  request : Patchbay_signal.cable;
  answer : Patchbay_signal.cable;
}

let guest_path ~keeper_name message answer =
  let open Result.Syntax in
  let carried path =
    let* selected = connector_path ~keeper_name ~required:true ~writer:Guest
        ~gate:(fun _ -> None) path in
    match selected with
    | None -> Error Connector_path_not_wired
    | Some (patch, _, Some reason) -> Error (not_vouched patch reason)
    | Some (patch, cable, None) -> Ok (patch.Patchbay_toml.id, cable)
  in
  let* request_patch_id, request = carried message in
  let+ _, answer = carried answer in
  { request_patch_id; request; answer }

let read_guest_path ~keeper_name scan =
  let open Result.Syntax in
  let read side =
    Patchbay_connector_path.read ~scan ~keeper_name ~writer:Guest side
    |> Result.map_error (fun (_ : Patchbay_toml.cable_read_error) -> Connector_path_unread)
  in
  let* message = read `Message in
  let* answer = read `Answer in
  guest_path ~keeper_name message answer

let connector_path_shut ~keeper_name patches =
  let read path = path ~keeper_name ~writer:Outside_text_laws.Guest patches in
  guest_path ~keeper_name
    (read Patchbay_connector_path.message_path) (read Patchbay_connector_path.answer_path)
  |> Result.fold ~ok:(fun _ -> None) ~error:Option.some

let changes_connector_paths = function
  (* A held person acts for no patch, and the publication does not name who is
     held. *)
  | Authz_zone.Held -> true
  | Authz_zone.Stopped (_ : Authz_zone.uncertain) -> false
  | Authz_zone.Recorded kind -> (
      let module K = Authz_record.Kind in
      match kind with
      (* A code grant belongs to its owner's registration. Unlinking or
         replacing it can hide every guest without writing a guest record. *)
      | K.Slack_guest | K.Slack_link -> true
      (* Whether the owner of a patch acts. A cancel lifts a hold, and so do
         the end of an Admin assignment and a permission set that are written
         again after their first try was given up. A deletion ends the guests of
         the person's Keepers too. *)
      | K.Principal | K.Revocation_cancel | K.Admin_assignment
      | K.Permission_set_attachment ->
          true
      (* A Keeper is on record before its first guest, and keeps its owner. *)
      | K.Keeper | K.Operator_keeper -> false
      (* A person who joins owns no patch yet. *)
      | K.Admission -> false
      (* Who may read the list, not what it holds. *)
      | K.Invite | K.Registration | K.Session | K.Pat | K.Permission_set -> false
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
  let scan = Patchbay_toml.scan_cables ~config_root:(Patchbay_routing.config_root_of config) in
  Patchbay_connector_path.read ~scan ~keeper_name ~writer side
  |> Result.map_error (fun (_ : Patchbay_toml.cable_read_error) -> Connector_path_unread)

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
      let patch_revision = Some (Patchbay_toml.revision patch) in
      let record operation_id =
        Patchbay_keeper_delivery.record_passage ~config ~now ~patch_id:patch.id ~patch_revision ~cable_id:cable.id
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
    ~patch_revision:(Some (Patchbay_toml.revision patch))
    ~ends:(Patchbay_signal.ends_of_cable cable)
    ~envelope:(Patchbay_connector_path.owner_mention_event ~keeper_name ~channel_id ~event_id)
    ~receiver:(Patchbay_passage.Keeper { name = keeper_name; wake = cable.wake })
    outcome;
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

let connector_answer_route ~config ~keeper_name ~required ~writer =
  let route =
    Patchbay_connector_path.answer_route ~required ~writer
      ~authorized:(fun patch ->
        Option.is_none (withheld_from_connector patch ~keeper_name))
  in
  (* A writer who always needs a cable gets the same route on every wiring
     ([an_answer_that_needs_a_cable_never_goes_direct]), so theirs is read only
     when the answer goes. *)
  if required then Ok (route Patchbay_connector_path.Not_wired)
  else Result.map route (read_connector_path ~config ~keeper_name ~writer `Answer)

type connector_answer_held =
  | Connector_answer_path_shut of connector_path_shut
  | Connector_answer_stays of {
      patch_id : string;
      why : (Patchbay_passage.not_delivered, float) Patch_walk_laws.held_answer;
    }

(* What the cable's passage line says of an answer that stays, in the words the
   log has for a walk's end. It holds nothing of the answer: the whole
   workspace reads the line. *)
let held_answer_outcome why : Patchbay_passage.outcome =
  let refused detail = Patchbay_passage.Refused { detail } in
  match (why : (Patchbay_passage.not_delivered, float) Patch_walk_laws.held_answer) with
  | Held_closed reason -> Patchbay_passage.Not_delivered reason
  | Held_blocked reason -> refused ("검토 차단: " ^ Patchbay_event_words.walk_block_reason_ko reason)
  | Held_failed failure -> refused ("검토 실패: " ^ Patchbay_event_words.walk_failure_ko failure)
  | Held_path_changed -> refused "검토 중 답장 경로가 바뀜"
  | Held_let_out -> refused "받는 사람의 권한이 바뀜"
  | Held_access_unread -> refused "받는 사람의 권한을 읽지 못함"

(* The answer cable as one reading found it. A cable is its patch and its id,
   since two patches may use one id. A reviewer the patch does not declare is
   one that gives no verdict. *)
let answer_cable ((patch : Patchbay_toml.patch_doc), (cable : Patchbay_signal.cable), withheld) =
  {
    Patch_walk_laws.ac_id = (patch.id, cable.id);
    ac_reviewer =
      (match Patchbay_connector_path.answer_reviewer patch cable with
      | Ok Patchbay_walks.Not_reviewed -> None
      | Ok (Patchbay_walks.Reviewed_by walk) -> Some (Ok walk)
      | Error undeclared -> Some (Error undeclared));
    ac_closed = withheld;
  }

let follow_connector_answer ~writer ~ground ~(config : Workspace.config) ~keeper_name
    ~operation_id ~event ~draft ~access =
  (* Once held, the draft needs a matching cable on release, including when
     this writer would ordinarily have streamed without one. *)
  let current () = selected_connector_path ~config ~keeper_name ~writer `Answer in
  match current () with
  | Error shut -> Error (Connector_answer_path_shut shut)
  | Ok None -> Error (Connector_answer_path_shut Connector_path_not_wired)
  | Ok (Some ((patch, cable, (_ : Patchbay_passage.not_delivered option)) as reading)) ->
      let first = answer_cable reading in
      let review () =
        let read_by reviewer =
          Patchbay_walk_host.connector_answer ~ground ~config ~patch_id:patch.id
            ~reviewer ~operation_id ~event ~draft
        in
        match first.Patch_walk_laws.ac_reviewer with
        | None -> read_by Patchbay_walks.Not_reviewed
        | Some (Ok walk) -> read_by (Patchbay_walks.Reviewed_by walk)
        | Some (Error (_ : Patchbay_first_class.slug)) ->
            Patch_walk_laws.Failed Patch_walk_laws.Review_error
      in
      (* A walk may suspend. Read the gate and reviewer again after it
         returns. No earlier approval applies to a different walk. *)
      let second () =
        match current () with
        | Ok reading -> Option.map answer_cable reading
        | Error (_ : connector_path_shut) -> None
      in
      let decision =
        match Patch_walk_laws.held_before_review first access with
        | Some why -> Patch_walk_laws.Stays why
        | None -> Patch_walk_laws.release ( = ) ( = ) first (review ()) second access
      in
      let outcome, answer =
        match decision with
        | Patch_walk_laws.Goes_out (_ : string) ->
            (Patchbay_passage.Delivered { row_id = Some operation_id }, Ok ())
        | Patch_walk_laws.Stays why ->
            ( held_answer_outcome why,
              Error (Connector_answer_stays { patch_id = patch.id; why }) )
      in
      Patchbay_keeper_delivery.record_passage ~config ~now:(Time_compat.now ()) ~patch_id:patch.id
        ~patch_revision:(Some (Patchbay_toml.revision patch))
        ~cable_id:cable.id
        ~ends:(Patchbay_signal.ends_of_cable cable)
        ~envelope:(Patchbay_connector_path.answer_event ~writer ~keeper_name ~operation_id)
        ~receiver:(Patchbay_passage.Connector_reply { keeper = keeper_name })
        outcome;
      Workspace_dataset_event.announce Workspace_dataset_event.Patchbay;
      answer
