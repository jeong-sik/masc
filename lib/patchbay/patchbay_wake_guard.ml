open Patchbay_strict_json

type key = {
  patch_id : string;
  cable_id : string;
  subject_key : string;
  actor : string option;
}

type awaiting =
  | Awaiting_turn of {
      event_id : string;
      keeper : string;
      others : string list;
    }
  | Awaiting_inbox of {
      group_id : Patchbay_first_class.slug;
      item_id : string;
    }

type wake_fate =
  | Wake_waits
  | Wake_taken
  | Wake_gone

type wake_fates = keeper_name:string -> event_id:string -> wake_fate

type held = {
  value : string;
  announced : bool;
}

let compare_key a b =
  let c = String.compare a.patch_id b.patch_id in
  if c <> 0 then
    c
  else
    let c = String.compare a.cable_id b.cable_id in
    if c <> 0 then
      c
    else
      let c = String.compare a.subject_key b.subject_key in
      if c <> 0 then c else Option.compare String.compare a.actor b.actor

let equal_key a b = compare_key a b = 0

module Key_map = Map.Make (struct
  type t = key

  let compare = compare_key
end)

let key_of ~patch_id ~cable_id (env : Patchbay_signal.trigger_envelope) =
  { patch_id; cable_id; subject_key = env.subject_key; actor = env.actor }

let describe_key k =
  Printf.sprintf "(%s, %s, %s, %s)" k.patch_id k.cable_id k.subject_key
    (match k.actor with
    | Some actor -> actor
    | None -> "no actor")

(* A sent wake has the hold's key: a cable that carries several subjects
   (Tasks into dispatch_one) or envelopes from several senders still wakes
   for each of them, while a loop, whose subject and sender never change,
   waits on its one wake. Whether it still waits is asked of the caller
   each time ({!pending}); nothing here clears it. *)
type t = {
  holds : held Key_map.t;
  sent : awaiting Key_map.t;
}

let empty = { holds = Key_map.empty; sent = Key_map.empty }

(* --- Compared values --- *)

let ref_less_origin progress ~group_members
    (env : Patchbay_signal.trigger_envelope) =
  let actor_progress () =
    match env.actor with
    | Some keeper_name -> Patchbay_progress.keeper_digest progress ~keeper_name
    | None -> Patchbay_progress.empty_digest
  in
  let group_progress gid =
    Patchbay_progress.group_digest progress ~members:(group_members gid)
  in
  match env.fact with
  | Patchbay_signal.Group_all_idle -> (
      match env.source with
      | Patchbay_first_class.Mod_group gid -> group_progress gid
      | Patchbay_first_class.Mod_keeper _
      | Patchbay_first_class.Mod_goal _
      | Patchbay_first_class.Mod_tasks
      | Patchbay_first_class.Mod_verifier
      | Patchbay_first_class.Mod_fusion _
      | Patchbay_first_class.Mod_board _
      | Patchbay_first_class.Mod_schedule _
      | Patchbay_first_class.Mod_connector _
      | Patchbay_first_class.Mod_addon _
      | Patchbay_first_class.Mod_tool _
      | Patchbay_first_class.Mod_artifacts
      | Patchbay_first_class.Mod_candle
      | Patchbay_first_class.Mod_utility _ ->
          actor_progress ())
  | Patchbay_signal.Turn_opened
  | Patchbay_signal.Tool_called _
  | Patchbay_signal.Tool_succeeded _
  | Patchbay_signal.Tool_failed _
  | Patchbay_signal.Turn_closed
  | Patchbay_signal.Task_submitted
  | Patchbay_signal.Task_transitioned _
  | Patchbay_signal.Goal_phase_changed _
  | Patchbay_signal.Verification_verdict _
  | Patchbay_signal.Artifact_published
  | Patchbay_signal.Addon_output_committed _
  | Patchbay_signal.Addon_action_completed _
  | Patchbay_signal.Patch_stalled
  | Patchbay_signal.Barrier_released
  | Patchbay_signal.Quorum_settled ->
      actor_progress ()

let origin progress ~group_members (env : Patchbay_signal.trigger_envelope) =
  match env.refs with
  | _ :: _ -> Patchbay_signal.envelope_revision_digest env
  | [] -> ref_less_origin progress ~group_members env

let join_origin slots =
  slots
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  |> List.concat_map (fun (slot, slot_origin) -> [ slot; slot_origin ])
  |> List.cons "patchbay-join-origin"
  |> Patchbay_progress.digest_parts

let turn_bearing_value ~origin ~target_progress =
  Patchbay_progress.digest_parts
    [ "patchbay-turn-bearing"; origin; target_progress ]

let turnless_value env = Patchbay_signal.envelope_revision_digest env

(* --- Deciding and remembering --- *)

let wake_mode = function
  | Patchbay_first_class.Wake_now -> Patchbay_wake_laws.Wake_now
  | Patchbay_first_class.Wake_at_tick -> Patchbay_wake_laws.Wake_at_tick
  | Patchbay_first_class.Wake_carry -> Patchbay_wake_laws.Wake_carry

let hold_of t key ~value =
  match Key_map.find_opt key t.holds with
  | None -> Patchbay_wake_laws.No_hold
  | Some held ->
      if String.equal held.value value then
        Patchbay_wake_laws.Held_same held.announced
      else
        Patchbay_wake_laws.Held_other

let awaiting_pending (fates : wake_fates) ~item_queued = function
  | Awaiting_turn { event_id; keeper; others } ->
      let each =
        List.map (fun keeper_name -> fates ~keeper_name ~event_id) (keeper :: others)
      in
      (not (List.mem Wake_taken each)) && List.mem Wake_waits each
  | Awaiting_inbox { group_id; item_id } -> item_queued ~group_id ~item_id

let pending t key fates ~item_queued =
  match Key_map.find_opt key t.sent with
  | None -> false
  | Some awaiting -> awaiting_pending fates ~item_queued awaiting

let judge t key ~pending ~wake ~target ~value =
  Patchbay_wake_laws.decide (wake_mode wake) target pending
    (hold_of t key ~value)

type delivered =
  | Woke of awaiting
  | Reached_turnless

type withheld =
  | Coalesced
  | Blocked_with_notice
  | Blocked_quietly

(* Store what [decision] says, both parts in the one returned value.
   [pending] is what {!pending} read for the decision. [mark_on] is what a
   wake the laws turn on waits on. *)
let store t key ~pending ~wake ~target ~value decision ~mark_on =
  let holds =
    match Patchbay_wake_laws.hold_update_of decision with
    | Patchbay_wake_laws.Store_new_value ->
        Key_map.add key { value; announced = false } t.holds
    | Patchbay_wake_laws.Keep_hold -> t.holds
    | Patchbay_wake_laws.Mark_announced ->
        Key_map.update key
          (Option.map (fun held -> { held with announced = true }))
          t.holds
  in
  let now_pending =
    Patchbay_wake_laws.pending_after (wake_mode wake) target decision pending
  in
  let sent =
    match (pending, now_pending, mark_on) with
    | true, true, (Some _ | None) -> t.sent
    | (true | false), false, (Some _ | None) ->
        (* The laws keep no wake, or the one written waits no more: either
           way its row goes. *)
        Key_map.remove key t.sent
    | false, true, Some awaiting -> Key_map.add key awaiting t.sent
    | false, true, None ->
        (* The laws turn a mark on only when they deliver to a turn-bearing
           target with [now] or [at_tick] (proof 5 of RFC §7.14), and that
           delivery is a [Woke], which names what it waits on. *)
        t.sent
  in
  { holds; sent }

let settle_delivered t key ~pending ~wake ~value delivered =
  let target, mark_on =
    match delivered with
    | Woke awaiting -> (Patchbay_wake_laws.Turn_bearing, Some awaiting)
    | Reached_turnless -> (Patchbay_wake_laws.Turnless, None)
  in
  store t key ~pending ~wake ~target ~value Patchbay_wake_laws.Deliver ~mark_on

let settle_withheld t key ~pending ~wake ~target ~value withheld =
  let decision =
    match withheld with
    | Coalesced -> Patchbay_wake_laws.Coalesce
    | Blocked_with_notice -> Patchbay_wake_laws.Block_announce
    | Blocked_quietly -> Patchbay_wake_laws.Block_quiet
  in
  store t key ~pending ~wake ~target ~value decision ~mark_on:None

let inbox_drained t key ~item_id ~event_id ~keeper =
  match Key_map.find_opt key t.sent with
  | Some (Awaiting_inbox { group_id = _; item_id = waiting_on })
    when String.equal waiting_on item_id ->
      {
        t with
        sent =
          Key_map.add key
            (Awaiting_turn { event_id; keeper; others = [] })
            t.sent;
      }
  | Some (Awaiting_inbox _ | Awaiting_turn _) | None -> t

let inbox_waits t =
  Key_map.fold
    (fun key awaiting acc ->
      match awaiting with
      | Awaiting_inbox { group_id; item_id } -> (key, group_id, item_id) :: acc
      | Awaiting_turn _ -> acc)
    t.sent []

let held_value t key =
  Option.map (fun held -> held.value) (Key_map.find_opt key t.holds)

(* --- State file fields --- *)

let holds_field = "sample_hold_digests"
let sent_field = "sent_wakes"
let field_names = [ holds_field; sent_field ]
let awaiting_turn_kind = "turn"
let awaiting_inbox_kind = "inbox"

let awaiting_to_yojson = function
  | Awaiting_turn { event_id; keeper; others } ->
      `Assoc
        [
          ("kind", `String awaiting_turn_kind);
          ("event_id", `String event_id);
          ( "keepers",
            `List (List.map (fun name -> `String name) (keeper :: others)) );
        ]
  | Awaiting_inbox { group_id; item_id } ->
      `Assoc
        [
          ("kind", `String awaiting_inbox_kind);
          ("group_id", `String (Patchbay_first_class.slug_to_string group_id));
          ("item_id", `String item_id);
        ]

let actor_to_yojson = function
  | Some actor -> `String actor
  | None -> `Null

let to_fields t =
  let holds =
    Key_map.bindings t.holds
    |> List.map (fun (k, held) ->
           `Assoc
             [
               ("patch_id", `String k.patch_id);
               ("cable_id", `String k.cable_id);
               ("subject_key", `String k.subject_key);
               ("actor", actor_to_yojson k.actor);
               ("digest", `String held.value);
               ("announced", `Bool held.announced);
             ])
  in
  let sent =
    Key_map.bindings t.sent
    |> List.map (fun (k, awaiting) ->
           `Assoc
             [
               ("patch_id", `String k.patch_id);
               ("cable_id", `String k.cable_id);
               ("subject_key", `String k.subject_key);
               ("actor", actor_to_yojson k.actor);
               ("awaiting", awaiting_to_yojson awaiting);
             ])
  in
  [ (holds_field, `List holds); (sent_field, `List sent) ]

let decode_key ~ctx fields =
  let* patch_id = require_patch_id ~ctx fields "patch_id" in
  let* cable_id = require_non_blank_string ~ctx fields "cable_id" in
  let* subject_key = require_non_blank_string ~ctx fields "subject_key" in
  let+ actor = require_non_blank_string_opt ~ctx fields "actor" in
  { patch_id; cable_id; subject_key; actor }

let decode_hold_row i row =
  let ctx = Printf.sprintf "%s[%d]" holds_field i in
  let* fields = expect_assoc ~ctx row in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:
        [ "patch_id"; "cable_id"; "subject_key"; "actor"; "digest"; "announced" ]
      fields
  in
  let* key = decode_key ~ctx fields in
  let* value = require_non_blank_string ~ctx fields "digest" in
  let+ announced = require_bool ~ctx fields "announced" in
  (key, { value; announced })

let decode_keepers ~ctx ~event_id rows =
  let* names =
    map_result_indexed
      (fun j v ->
        let ctx = Printf.sprintf "%s[%d]" ctx j in
        match v with
        | `String name when String.trim name <> "" -> Ok name
        | `String _ -> Error (Printf.sprintf "%s: blank keeper name" ctx)
        | `Null | `Bool _ | `Int _ | `Float _ | `Assoc _ | `List _ | `Intlit _ ->
            Error (Printf.sprintf "%s: expected a keeper name" ctx))
      rows
  in
  match names with
  | [] -> Error (Printf.sprintf "%s: a sent wake went to nobody" ctx)
  | keeper :: others ->
      if List.length (List.sort_uniq String.compare names) <> List.length names
      then
        Error (Printf.sprintf "%s: duplicate keeper" ctx)
      else
        Ok (Awaiting_turn { event_id; keeper; others })

let decode_awaiting ~ctx json =
  let* fields = expect_assoc ~ctx json in
  let* kind = require_string ~ctx fields "kind" in
  if String.equal kind awaiting_turn_kind then
    let* () =
      check_allowed_fields ~ctx ~allowed:[ "kind"; "event_id"; "keepers" ] fields
    in
    let* event_id = require_non_blank_string ~ctx fields "event_id" in
    let* rows = require_list ~ctx fields "keepers" in
    decode_keepers ~ctx:(ctx ^ ".keepers") ~event_id rows
  else if String.equal kind awaiting_inbox_kind then
    let* () =
      check_allowed_fields ~ctx ~allowed:[ "kind"; "group_id"; "item_id" ] fields
    in
    let* group_id = require_slug ~ctx fields "group_id" in
    let+ item_id = require_non_blank_string ~ctx fields "item_id" in
    Awaiting_inbox { group_id; item_id }
  else
    Error (Printf.sprintf "%s.kind: unknown kind '%s'" ctx kind)

let decode_sent_row i row =
  let ctx = Printf.sprintf "%s[%d]" sent_field i in
  let* fields = expect_assoc ~ctx row in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:[ "patch_id"; "cable_id"; "subject_key"; "actor"; "awaiting" ]
      fields
  in
  let* key = decode_key ~ctx fields in
  let* awaiting_json = require_field ~ctx fields "awaiting" in
  let+ awaiting = decode_awaiting ~ctx:(ctx ^ ".awaiting") awaiting_json in
  (key, awaiting)

let of_fields fields =
  let ctx = "patchbay_state" in
  let* hold_rows = require_list ~ctx fields holds_field in
  let* hold_entries = map_result_indexed decode_hold_row hold_rows in
  let* sent_rows = require_list ~ctx fields sent_field in
  let* sent_entries = map_result_indexed decode_sent_row sent_rows in
  let* holds =
    List.fold_left
      (fun acc (k, held) ->
        let* map = acc in
        if Key_map.mem k map then
          Error
            (Printf.sprintf "%s: duplicate key %s" holds_field (describe_key k))
        else
          Ok (Key_map.add k held map))
      (Ok Key_map.empty) hold_entries
  in
  let+ sent =
    List.fold_left
      (fun acc (k, awaiting) ->
        let* map = acc in
        if Key_map.mem k map then
          Error
            (Printf.sprintf "%s: duplicate key %s" sent_field (describe_key k))
        else if not (Key_map.mem k holds) then
          (* A wake is only ever sent with the value it delivered. *)
          Error
            (Printf.sprintf "%s: %s was sent with no held value" sent_field
               (describe_key k))
        else
          Ok (Key_map.add k awaiting map))
      (Ok Key_map.empty) sent_entries
  in
  { holds; sent }
