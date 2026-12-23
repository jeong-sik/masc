module FC = Patchbay_first_class
module BL = Patchbay_bay_layout
module Patchbay_drop_board = Patchbay_drop_board
module Patchbay_drop_intake = Patchbay_drop_intake
module Patchbay_drop_target = Patchbay_drop_target
module Patchbay_sticky_dock = Patchbay_sticky_dock

open Result.Syntax

type catalog =
  { addons : Patchbay_drop_board.addon_catalog_entry list
  ; keepers : string list
  ; groups : FC.slug list
  ; goals : string list
  ; fusions : FC.slug list
  ; sub_boards : FC.slug list
  ; schedules : string list
  ; tools : string list
  }

type rejection =
  | Answer_missing of string
  | Answer_invalid of
      { field_id : string
      ; detail : string
      }
  | Answers_refused of Patchbay_drop_board.refusal_reason

let rejection_to_string = function
  | Answer_missing field_id ->
      Patchbay_drop_intake.intake_error_to_string (Patchbay_drop_intake.Missing_required_answer field_id)
  | Answer_invalid { field_id; detail } ->
      Patchbay_drop_intake.intake_error_to_string (Patchbay_drop_intake.Invalid_answer { field_id; detail })
  | Answers_refused reason -> Patchbay_drop_board.refusal_reason_to_string reason

type outcome =
  | Docked of
      { doc : Patchbay_toml.patch_doc
      ; focus : FC.module_addr option
      }
  | Needs_answers of
      { questions : Patchbay_drop_intake.intake_question list
      ; rejected : rejection option
      }
  | Refused of Patchbay_drop_board.refusal_reason

let utility_decl ((id, spec) : FC.slug * Patchbay_signal.utility_spec) :
    Patchbay_drop_board.utility_decl =
  match spec with
  | `Fusion_seat _ -> { id; kind = FC.Util_fusion_seat; gate_expr = None }
  | `Gate condition ->
      { id
      ; kind = FC.Util_gate
      ; gate_expr = Some (Patchbay_toml.gate_to_string condition)
      }
  | `Switch branches ->
      { id; kind = FC.Util_switch (List.map fst branches); gate_expr = None }

let cable_edge (cable : Patchbay_signal.cable) : BL.cable_edge =
  { id = cable.id; from_jack = cable.from_jack; to_jack = cable.to_jack }

let walk_decl (walk : Patchbay_walks.walk) : Patchbay_drop_board.walk_decl =
  { walk_id = walk.id }

(* An owned patch never becomes an operator's, so on one the operator gets
   no operator choices: the dock offers only what the save takes. *)
let context ~is_admin ~catalog ~peers (doc : Patchbay_toml.patch_doc) :
    Patchbay_drop_board.patch_context =
  { patch_id = doc.id
  ; is_admin =
      (match doc.authority with
       | Patchbay_toml.Owned _ -> false
       | Patchbay_toml.Operator_authority | Patchbay_toml.Shared -> is_admin)
  ; operator_authority = Patchbay_toml.has_operator_authority doc
  ; utilities = List.map utility_decl doc.utilities
  ; walks = List.map walk_decl doc.walks
  ; mounted = doc.mounted
  ; bays = doc.bays
  ; cables = List.map cable_edge doc.cables
  ; peer_patches =
      List.map
        (fun (peer : Patchbay_toml.patch_doc) ->
          Patchbay_signal.patch_edges ~patch_id:peer.id peer.cables)
        peers
  ; addon_catalog = catalog.addons
  ; known_keepers = catalog.keepers
  ; known_groups = catalog.groups
  ; known_goals = catalog.goals
  ; known_fusions = catalog.fusions
  ; known_sub_boards = catalog.sub_boards
  ; known_schedules = catalog.schedules
  ; known_tools = catalog.tools
  }

let check_targets ~is_admin ~catalog ~peers ~subject ~targets doc =
  let ctx = context ~is_admin ~catalog ~peers doc in
  List.map
    (fun target -> Patchbay_drop_target.evaluate_target_compatibility ~ctx ~subject target)
    targets

let collect f items =
  List.fold_right
    (fun item acc ->
      let* rest = acc in
      let* value = f item in
      Ok (value :: rest))
    items (Ok [])

(* A utility the patch already declares keeps its spec: the dock engine sees
   only a switch's branch names and a gate's text. A switch the drop creates
   routes every branch on any signal until its filters are edited. *)
let utility_after ~(doc : Patchbay_toml.patch_doc) (decl : Patchbay_drop_board.utility_decl) =
  match
    List.find_opt (fun (id, _) -> FC.equal_slug id decl.id) doc.utilities
  with
  | Some declared -> Ok declared
  | None -> (
      match decl.kind with
      | FC.Util_fusion_seat -> Error "a Fusion seat must come from its configured preset"
      | FC.Util_switch branches ->
          Ok
            ( decl.id
            , `Switch
                (List.map
                   (fun branch -> (branch, Patchbay_signal.Filter_any))
                   branches) )
      | FC.Util_gate -> (
          match decl.gate_expr with
          | None ->
              Error
                (Printf.sprintf "docked gate '%s' has no condition"
                   (FC.slug_to_string decl.id))
          | Some text ->
              Result.map
                (fun condition -> (decl.id, `Gate condition))
                (Patchbay_toml.parse_gate text)))

let same_out_jack (a : FC.out_jack) (b : FC.out_jack) =
  FC.equal_module_addr a.owner b.owner && FC.equal_out_port a.port b.port

let same_in_jack (a : FC.in_jack) (b : FC.in_jack) =
  FC.equal_module_addr a.target b.target && FC.equal_in_port a.port b.port

let cable_after ~(doc : Patchbay_toml.patch_doc) ~(commit : Patchbay_drop_intake.dock_commit)
    (edge : BL.cable_edge) =
  let unchanged =
    List.find_opt
      (fun (cable : Patchbay_signal.cable) ->
        String.equal cable.id edge.id
        && same_out_jack cable.from_jack edge.from_jack
        && same_in_jack cable.to_jack edge.to_jack)
      doc.cables
  in
  match unchanged with
  | Some cable -> Ok cable
  | None -> (
      match
        List.find_opt
          (fun (added : Patchbay_drop_intake.committed_cable_meta) ->
            String.equal added.cable.id edge.id)
          commit.added_cables
      with
      | None ->
          Error
            (Printf.sprintf "dock result has cable '%s' with no wake mode"
               edge.id)
      | Some added ->
          (* The half of a spliced cable that leaves the old cable's jack. *)
          let replaced =
            List.filter
              (fun (cable : Patchbay_signal.cable) ->
                List.exists (String.equal cable.id) commit.removed_cable_ids
                && same_out_jack cable.from_jack edge.from_jack)
              doc.cables
          in
          let filter, gate =
            match replaced with
            | [ old ] -> (old.filter, old.gate)
            | [] | _ :: _ :: _ -> (Patchbay_signal.Filter_any, None)
          in
          Ok
            { Patchbay_signal.id = edge.id
            ; from_jack = edge.from_jack
            ; to_jack = edge.to_jack
            ; wake = added.wake
            ; filter
            ; exclude_actor = added.exclude_actor
            ; gate
            })

(* The dock turns the operator flag on or off; an owner stays when it is off.
   An owned patch the dock turns operator is refused when it is saved. *)
let authority_after (before : Patchbay_toml.authority) operator =
  match operator, before with
  | true, (Operator_authority | Owned _ | Shared) -> Patchbay_toml.Operator_authority
  | false, Operator_authority -> Shared
  | false, ((Owned _ | Shared) as kept) -> kept

(* Read back through the parser, so a document the parser would refuse is
   never handed out as docked. *)
let apply (doc : Patchbay_toml.patch_doc) (commit : Patchbay_drop_intake.dock_commit) =
  let* utilities = collect (utility_after ~doc) commit.utilities in
  let* cables = collect (cable_after ~doc ~commit) commit.cables in
  let next =
    { doc with
      authority = authority_after doc.authority commit.operator_authority
    ; mounted = commit.mounted
    ; bays = commit.bays
    ; utilities
    ; cables
    }
  in
  Result.map_error Patchbay_toml.parse_error_to_string
    (Patchbay_toml.parse_toml ~id:doc.id (Patchbay_toml.to_toml_string next))

let questions_of ~(asked : Patchbay_drop_intake.intake_question list) = function
  | Patchbay_sticky_dock.Session_awaiting_intake { questions; _ } -> questions
  | Patchbay_sticky_dock.Session_idle | Patchbay_sticky_dock.Session_dragging _ -> asked

(* When the answers close a loop the engine adds its feedback questions and
   reports the first of them as missing; they come back with the rest. *)
let submit ~ctx ~answers ~docked ~(asked : Patchbay_drop_intake.intake_question list) session =
  match Patchbay_sticky_dock.submit_intake ~ctx ~answers session with
  | Ok (_, commit) -> docked commit
  | Error (next, error) -> (
      let waiting rejection =
        Ok
          (Needs_answers
             { questions = questions_of ~asked next; rejected = Some rejection })
      in
      match error with
      | Patchbay_drop_intake.Missing_required_answer field_id -> waiting (Answer_missing field_id)
      | Patchbay_drop_intake.Invalid_answer { field_id; detail } ->
          waiting (Answer_invalid { field_id; detail })
      | Patchbay_drop_intake.Commit_refused reason -> waiting (Answers_refused reason)
      | Patchbay_drop_intake.Layout_failed _ | Patchbay_drop_intake.No_active_intake_session
      | Patchbay_drop_intake.No_latched_target ->
          Error (Patchbay_drop_intake.intake_error_to_string error))

let dock ~is_admin ~catalog ~peers ~subject ~target ~answers
    (doc : Patchbay_toml.patch_doc) =
  let ctx = context ~is_admin ~catalog ~peers doc in
  let docked (commit : Patchbay_drop_intake.dock_commit) =
    Result.map
      (fun doc -> Docked { doc; focus = commit.focus_module })
      (apply doc commit)
  in
  match Patchbay_drop_target.evaluate_target_compatibility ~ctx ~subject target with
  | Error reason -> Ok (Refused reason)
  | Ok () -> (
      let latch : Patchbay_drop_board.sticky_latch =
        { target; anchor = { x = 0.; y = 0. }; distance = 0. }
      in
      let dragging =
        Patchbay_sticky_dock.Session_dragging { subject; latch = Some latch; last_refused = None }
      in
      match Patchbay_sticky_dock.drop_drag ~ctx dragging with
      | Error (Patchbay_drop_intake.Commit_refused reason) -> Ok (Refused reason)
      | Error
          (( Patchbay_drop_intake.Missing_required_answer _ | Patchbay_drop_intake.Invalid_answer _
           | Patchbay_drop_intake.Layout_failed _ | Patchbay_drop_intake.No_active_intake_session
           | Patchbay_drop_intake.No_latched_target ) as error) ->
          Error (Patchbay_drop_intake.intake_error_to_string error)
      | Ok (_, Patchbay_sticky_dock.Drop_no_target) -> Error "dock dropped with no target"
      | Ok (_, Patchbay_sticky_dock.Drop_committed commit) -> docked commit
      | Ok (session, Patchbay_sticky_dock.Drop_awaiting_intake { questions; latch = _ }) -> (
          match answers with
          | [] -> Ok (Needs_answers { questions; rejected = None })
          | _ :: _ -> submit ~ctx ~answers ~docked ~asked:questions session))
