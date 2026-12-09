open Patchbay_strict_json

type key = {
  patch_id : string;
  cable_id : string;
  subject_key : string;
  actor : string option;
}

type wake = {
  keeper : string;
  wake_id : string;
}

type awaiting =
  | Awaiting_turn of {
      first : wake;
      others : wake list;
    }
  | Awaiting_inbox of {
      group_id : Patchbay_first_class.slug;
      event_id : string;
    }

type wake_fate =
  | Wake_waits
  | Wake_taken
  | Wake_never_sent
  | Wake_ended_without_turn

type wake_fates = keeper_name:string -> wake_id:string -> wake_fate

let wake_holds = function
  | Wake_waits | Wake_taken -> true
  | Wake_never_sent | Wake_ended_without_turn -> false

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

let forget_keys t ~drop =
  {
    holds = Key_map.filter (fun key _ -> not (drop key)) t.holds;
    sent = Key_map.filter (fun key _ -> not (drop key)) t.sent;
  }

let forget_cables t ~keep =
  let kept (k : key) _ = keep ~patch_id:k.patch_id ~cable_id:k.cable_id in
  { holds = Key_map.filter kept t.holds; sent = Key_map.filter kept t.sent }

(* --- Compared values --- *)

(* A group's all_idle compares the group's progress, whatever refs it
   carries: the refs say what the members were woken for, and whether they
   moved since is the progress. *)
let origin progress ~group_members (env : Patchbay_signal.trigger_envelope) =
  match Patchbay_signal.all_idle_group env with
  | Some gid ->
      Patchbay_progress.group_digest progress ~members:(group_members gid)
  | None -> (
      match (env.refs, env.actor) with
      | _ :: _, (Some _ | None) -> Patchbay_signal.envelope_revision_digest env
      | [], Some keeper_name ->
          Patchbay_progress.keeper_digest progress ~keeper_name
      | [], None -> Patchbay_progress.empty_digest)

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
  | Awaiting_turn { first; others } ->
      let each =
        List.map
          (fun w -> fates ~keeper_name:w.keeper ~wake_id:w.wake_id)
          (first :: others)
      in
      (not (List.mem Wake_taken each)) && List.mem Wake_waits each
  | Awaiting_inbox { group_id; event_id } -> item_queued ~group_id ~event_id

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

let inbox_drained t key ~group_id ~event_id ~woke =
  match Key_map.find_opt key t.sent with
  | Some (Awaiting_inbox { group_id = waiting_in; event_id = waiting_on })
    when Patchbay_first_class.equal_slug waiting_in group_id
         && String.equal waiting_on event_id ->
      {
        t with
        sent = Key_map.add key (Awaiting_turn { first = woke; others = [] }) t.sent;
      }
  | Some (Awaiting_inbox _ | Awaiting_turn _) | None -> t

let inbox_dropped t ~group_id ~event_id =
  let waited_on key =
    match Key_map.find_opt key t.sent with
    | Some (Awaiting_inbox { group_id = waiting_in; event_id = waiting_on }) ->
        Patchbay_first_class.equal_slug waiting_in group_id
        && String.equal waiting_on event_id
    | Some (Awaiting_turn _) | None -> false
  in
  {
    holds = Key_map.filter (fun key _ -> not (waited_on key)) t.holds;
    sent = Key_map.filter (fun key _ -> not (waited_on key)) t.sent;
  }

let sent_with_envelope t key ~event_id ~carries =
  match Key_map.find_opt key t.sent with
  | Some (Awaiting_inbox { group_id = _; event_id = waiting_on }) ->
      String.equal waiting_on event_id
  | Some (Awaiting_turn { first; others }) ->
      List.exists (fun (w : wake) -> carries w.wake_id) (first :: others)
  | None -> false

let inbox_waits t =
  Key_map.fold
    (fun key awaiting acc ->
      match awaiting with
      | Awaiting_inbox { group_id; event_id } -> (key, group_id, event_id) :: acc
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

let wake_to_yojson w =
  `Assoc [ ("keeper", `String w.keeper); ("wake_id", `String w.wake_id) ]

let awaiting_to_yojson = function
  | Awaiting_turn { first; others } ->
      `Assoc
        [
          ("kind", `String awaiting_turn_kind);
          ("wakes", `List (List.map wake_to_yojson (first :: others)));
        ]
  | Awaiting_inbox { group_id; event_id } ->
      `Assoc
        [
          ("kind", `String awaiting_inbox_kind);
          ("group_id", `String (Patchbay_first_class.slug_to_string group_id));
          ("event_id", `String event_id);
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

let decode_wake ~ctx json =
  let* fields = expect_assoc ~ctx json in
  let* () = check_allowed_fields ~ctx ~allowed:[ "keeper"; "wake_id" ] fields in
  let* keeper = require_non_blank_string ~ctx fields "keeper" in
  let+ wake_id = require_non_blank_string ~ctx fields "wake_id" in
  { keeper; wake_id }

let decode_wakes ~ctx rows =
  let* wakes =
    map_result_indexed
      (fun j row -> decode_wake ~ctx:(Printf.sprintf "%s[%d]" ctx j) row)
      rows
  in
  match wakes with
  | [] -> Error (Printf.sprintf "%s: a sent wake went to nobody" ctx)
  | first :: others ->
      let keepers = List.map (fun w -> w.keeper) wakes in
      if
        List.length (List.sort_uniq String.compare keepers)
        <> List.length keepers
      then
        Error (Printf.sprintf "%s: duplicate keeper" ctx)
      else
        Ok (Awaiting_turn { first; others })

let decode_awaiting ~ctx json =
  let* fields = expect_assoc ~ctx json in
  let* kind = require_string ~ctx fields "kind" in
  if String.equal kind awaiting_turn_kind then
    let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "wakes" ] fields in
    let* rows = require_list ~ctx fields "wakes" in
    decode_wakes ~ctx:(ctx ^ ".wakes") rows
  else if String.equal kind awaiting_inbox_kind then
    let* () =
      check_allowed_fields ~ctx ~allowed:[ "kind"; "group_id"; "event_id" ] fields
    in
    let* group_id = require_slug ~ctx fields "group_id" in
    let+ event_id = require_non_blank_string ~ctx fields "event_id" in
    Awaiting_inbox { group_id; event_id }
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
