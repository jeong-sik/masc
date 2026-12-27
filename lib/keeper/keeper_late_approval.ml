module Registry = Keeper_tool_approval_registry
module String_map = Map.Make (String)

(* What one timed-out ask was about. The wait itself is gone — the registry
   does not hold it (registry.mli: a call whose waiter is gone is not held
   for later) — but the question's description is kept so an answer that
   arrives late can still be attributed to the exact call it was shown
   for. The window captured with the question also bounds the one retry. *)

(* Structured origin scope of a late approval. Carried explicitly on every
   journal row and in-memory record so Slack vs non-Slack and outside-text
   isolation never depend on string prefixes or free-form actor labels. *)
type ask_scope =
  | Plain
  | Outside_text
  | Slack
  | Outside_text_slack
[@@deriving enumerate]

let ask_scope_to_string = function
  | Plain -> "plain"
  | Outside_text -> "outside_text"
  | Slack -> "slack"
  | Outside_text_slack -> "outside_text_slack"
;;

let ask_scope_of_string raw =
  List.find_opt (fun scope -> String.equal (ask_scope_to_string scope) raw) all_of_ask_scope
;;

let equal_ask_scope left right =
  match left, right with
  | Plain, Plain
  | Outside_text, Outside_text
  | Slack, Slack
  | Outside_text_slack, Outside_text_slack -> true
  | (Plain | Outside_text | Slack | Outside_text_slack),
    (Plain | Outside_text | Slack | Outside_text_slack) -> false
;;

let ask_scope_of_inputs ~scope ~slack_registration =
  match scope, slack_registration with
  | None, None -> Plain
  | Some _, None -> Outside_text
  | None, Some _ -> Slack
  | Some _, Some _ -> Outside_text_slack
;;

(* Mandatory owner binding for Slack asks; invalid Slack-without-owner or
   non-Slack-with-owner states are unrepresentable. *)
type ask_binding =
  | Plain_ask
  | Outside_text_ask
  | Slack_ask of { owner_fingerprint : string }
  | Outside_text_slack_ask of { owner_fingerprint : string }

let ask_scope_of_binding = function
  | Plain_ask -> Plain
  | Outside_text_ask -> Outside_text
  | Slack_ask _ -> Slack
  | Outside_text_slack_ask _ -> Outside_text_slack
;;

type window = { since : float; seconds : float }

let deadline window = window.since +. window.seconds
let configured_window_sec () = File_setting.(read approval_late_window_sec)

let valid_window window =
  Float.is_finite window.since
  && Float.is_finite window.seconds && window.seconds > 0.0
  && Float.is_finite (deadline window)
;;

type expired_ask =
  { expired_base_path : string
  ; expired_keeper_name : string
  ; expired_tool_call_id : string
  ; expired_approval_id : string
  ; expired_tool_name : string
  ; expired_binding : ask_binding
  ; expired_args_fingerprint : string
  ; question_window : window
  }

(* An answer names one physical question. A retry has a fresh call id,
   but must still have exactly the target, scope and arguments of that
   question, including its original Slack registration. *)
type journal_identity =
  { row_base_path : string
  ; row_keeper : string
  ; row_tool : string
  ; row_scope : ask_scope
  ; row_fingerprint : string
  }

let same_identity left right =
  String.equal left.row_base_path right.row_base_path
  && String.equal left.row_keeper right.row_keeper
  && String.equal left.row_tool right.row_tool
  && equal_ask_scope left.row_scope right.row_scope
  && String.equal left.row_fingerprint right.row_fingerprint
;;

let identity_of_ask ask =
  { row_base_path = ask.expired_base_path
  ; row_keeper = ask.expired_keeper_name
  ; row_tool = ask.expired_tool_name
  ; row_scope = ask_scope_of_binding ask.expired_binding
  ; row_fingerprint = ask.expired_args_fingerprint }
;;

let same_ask (ask : expired_ask) ~base_path ~keeper_name ~tool_call_id ~approval_id =
  String.equal ask.expired_base_path base_path
  && String.equal ask.expired_keeper_name keeper_name
  && String.equal ask.expired_tool_call_id tool_call_id
  && String.equal ask.expired_approval_id approval_id
;;

type remembered = {
  remembered_identity : journal_identity
; remembered_decision : Registry.decision
  (* The authenticated caller who made the decision, recorded at the HTTP
     boundary (task-1662). *)
; remembered_decision_actor : string
; remembered_reviewer : Outside_text_writer.identity option
; retry_window : window
}

let without_answer identity =
  List.filter (fun entry -> not (same_identity identity entry.remembered_identity))
;;

(* Closing a question also supersedes any older answer for the same
   retry, even if the new answer's timestamp makes it unusable. *)
let close_question ask ~expired ~remembered =
  let another other =
    not (same_ask other ~base_path:ask.expired_base_path ~keeper_name:ask.expired_keeper_name
           ~tool_call_id:ask.expired_tool_call_id ~approval_id:ask.expired_approval_id)
  in
  List.filter another expired, without_answer (identity_of_ask ask) remembered
;;

let record_answer ask ~decision ~actor ~reviewer ~at ~expired ~remembered =
  let pending, others = close_question ask ~expired ~remembered in
  let entry =
    { remembered_identity = identity_of_ask ask
    ; remembered_decision = decision
    ; remembered_decision_actor = actor
    ; remembered_reviewer = reviewer
    ; retry_window = { ask.question_window with since = at } }
  in
  pending, entry :: others
;;

(* A caller can sample the clock before another caller writes, yet
   acquire the mutex later. Keep a newer entry for its own callers, but never use
   it early. Recovery checks the very same interval at the answer's time. *)
type age = Before_record | In_window | Expired

let age_at ~now window =
  if not (Float.is_finite now) || now < window.since then Before_record
  else if valid_window window && now <= deadline window then In_window
  else Expired
;;

type journal_error = Corrupt_journal of string | Journal_unavailable of string
type uncertain_attempt =
  { consume_id : string; base_path : string; keeper_name : string
  ; tool_name : string; args_fingerprint : string; consumed_at : float }
type tracked_uncertain =
  { attempt : uncertain_attempt
  ; scope : ask_scope
  }
let window_field = "window_sec"

(* The journal's row kinds. Every row is written and replayed in this module;
   [journal_op_to_string] is the "op" value on disk. *)
type journal_op =
  | Note_timed_out
  | Remember_late
  | Consume
  | Deliver
  | Ack_uncertain
[@@deriving enumerate]

let journal_op_to_string = function
  | Note_timed_out -> "note_timed_out"
  | Remember_late -> "remember_late"
  | Consume -> "consume"
  | Deliver -> "deliver"
  | Ack_uncertain -> "ack_uncertain"
;;

let journal_op_of_string raw =
  List.find_opt (fun op -> String.equal (journal_op_to_string op) raw) all_of_journal_op
;;

(* Permission to retry and evidence of an execution have different
   lifetimes. The latter remains actionable even without any question. *)
let permission_schema = "masc.late_approval.v4"
let execution_schema = "masc.late_approval.v3"
let retired_schemas = [ "masc.late_approval.v1"; "masc.late_approval.v2" ]

let journal_schema = function
  | Note_timed_out | Remember_late -> permission_schema
  | Consume | Deliver | Ack_uncertain -> execution_schema
;;

let current_record fields =
  match List.assoc_opt "schema" fields with
  | Some (`String tag) when String.equal tag permission_schema -> true
  | Some (`String tag) when String.equal tag execution_schema ->
    (* A permission under a different contract cannot authorize a retry.
       Unrecognized or ambiguous receipts still reach strict validation. *)
    (match List.filter_map (function "op", value -> Some value | _ -> None) fields with
     | [`String name] when not (List.mem_assoc "consume_id" fields) ->
       (match journal_op_of_string name with
        | Some op -> String.equal (journal_schema op) tag
        | None -> true)
     | _ -> true)
  | _ -> false
;;

type skipped_row_kind =
  | Retired_schema
  | Malformed

(* Classify a row declined by [current_record]: known retired schemas (v1, v2,
   retired v3 permission rows, and pre-schema-tag rows carrying a known op) vs.
   malformed JSON or unrecognized rows. *)
let classify_non_current_row = function
  | Some (`Assoc fields) ->
    (match List.assoc_opt "schema" fields with
     | Some (`String tag) ->
       if List.exists (String.equal tag) retired_schemas || String.equal tag execution_schema
       then Retired_schema
       else Malformed
     | None ->
       (match List.assoc_opt "op" fields with
        | Some (`String op) when Option.is_some (journal_op_of_string op) -> Retired_schema
        | Some _ | None -> Malformed)
     | Some _ -> Malformed)
  | Some _ | None -> Malformed
;;

type t =
  { mutable expired : expired_ask list
  ; read_window_sec : unit -> float
  ; mutable remembered : remembered list
  ; mutable uncertain : tracked_uncertain list
  ; mutable journal_error : journal_error option
  ; mutable journal_path : string option
  ; mutable skipped_rows : int
  ; mutex : Stdlib.Mutex.t
  }

let create ?(read_window_sec = configured_window_sec) () =
  { expired = []
  ; read_window_sec
  ; remembered = []
  ; uncertain = []
  ; journal_error = None
  ; journal_path = None
  ; skipped_rows = 0
  ; mutex = Stdlib.Mutex.create ()
  }

(* The entire blocking lock and file transaction runs off the scheduler.
   Nested Fs/Eio_guard calls execute inline in this non-Eio worker. *)
let with_store t f = Eio_guard.run_in_systhread ~label:"late-approval-store" (fun () ->
  Stdlib.Mutex.protect t.mutex f)

(* Created at load, so there is no moment where a timeout or a late answer
   arrives before the store exists — the same argument the registry makes
   for its own [shared]. *)
let shared_store = create ()
let shared () = shared_store

let pending_deadline t ~base_path ~keeper_name ~tool_call_id ~approval_id =
  with_store t (fun () ->
    if Option.is_some t.journal_error then None
    else
      List.find_opt
        (fun ask -> same_ask ask ~base_path ~keeper_name ~tool_call_id ~approval_id)
        t.expired
      |> Option.map (fun ask -> deadline ask.question_window))
;;

(* Keep the private registration off disk and out of operator-facing
   uncertainty records. Scope isolation is enforced structurally via
   [ask_scope] in addition to incorporating the scope/registration inputs
   into the canonical digest. *)
let owner_fingerprint registration =
  Keeper_approval_request_fingerprint.request_fingerprint
    (`Assoc [ "slack_owner", `String registration ])

let fingerprint_of ?scope ~slack_registration (args : Yojson.Safe.t) =
  let fingerprint = Keeper_approval_request_fingerprint.request_fingerprint in
  match scope, slack_registration with
  | None, None -> fingerprint args
  | None, Some registration ->
    fingerprint (`Assoc [ "slack_registration", `String registration; "args", args ])
  | Some scope, None ->
    fingerprint (`Assoc [ "outside_text_scope", scope; "args", args ])
  | Some scope, Some registration ->
    fingerprint
      (`Assoc
         [ "outside_text_scope", scope
         ; "slack_registration", `String registration
         ; "args", args
         ])

(* Journal plumbing (design D2). The store itself stays the in-memory
   authority it was; the journal is the crash boundary under it. [bind] is
   synchronous at boot, before any turn can reach [take], so a restored
   remembered answer is already standing when the first identical retry
   arrives — a restore that happened lazily on first use could answer an
   ask the operator already settled. All file work goes through
   [Eio_guard.run_in_systhread], the same blocking-I/O pattern the approval
   queue uses, so the call is correct from an Eio fiber and from tests
   outside the runtime alike. An unbound store keeps the pre-journal
   behavior: the server binds the shared store at boot, and tests that
   exercise durability bind their own temp-dir store. *)

(* Closing an exact consume only changes whether it is still uncertain.
   It can never issue another decision. *)
type journal_row =
  | Row_note_timed_out of
      { identity : journal_identity
      ; binding : ask_binding
      ; tool_call_id : string
      ; approval_id : string
      ; question_window : window
      }
  | Row_remember_late of
      { line_number : int
      ; identity : journal_identity
      ; tool_call_id : string
      ; approval_id : string
      ; decision : Registry.decision
      ; actor : string
      ; reviewer : Outside_text_writer.identity option
      ; at : float
      }
  | Row_consume of
      { identity : journal_identity
      ; consume_id : string
      ; at : float
      }

type attempt_state = Awaiting_closure of journal_identity | Closed

(* Rows are decoded oldest first. Keep closed IDs to detect duplicates
   without retaining their entire retry keys in this index. *)
let decode_records records =
  let attempts = ref String_map.empty in
  let bad detail = raise (Yojson.Json_error detail) in
  let decode (line_number, fields) =
    let string name = match List.assoc_opt name fields with
      | Some (`String value) when value <> "" -> value
      | _ -> bad ("missing or invalid " ^ name) in
    let op = match journal_op_of_string (string "op") with
      | Some op -> op
      | None -> bad "unknown late approval operation" in
    let scope = match ask_scope_of_string (string "scope") with
      | Some scope -> scope
      | None -> bad "invalid late approval scope" in
    let required, optional = match op with
      | Note_timed_out ->
        ( ["tool_call_id"; "approval_id"; window_field]
          @ (match scope with
             | Plain | Outside_text -> []
             | Slack | Outside_text_slack -> ["slack_owner_fingerprint"])
        , [] )
      | Remember_late ->
        let keys = ["tool_call_id";"approval_id";"decision";"actor"] in
        (match scope with
         | Plain | Outside_text -> keys, ["reviewer"]
         | Slack | Outside_text_slack -> "reviewer" :: keys, [])
      | Consume | Deliver | Ack_uncertain -> ["consume_id"], [] in
    (match
       Json_decode_fields.object_members ~context:"late approval journal row"
         ~required:(["schema";"op";"base_path";"keeper";"tool";"scope";"fingerprint";"at"] @ required)
         ~optional fields
     with
     | Ok () -> ()
     | Error detail -> bad detail);
    if string "schema" <> journal_schema op then bad "wrong schema for journal operation";
    let base_path, keeper, tool, fingerprint =
      string "base_path", string "keeper", string "tool", string "fingerprint" in
    let identity =
      { row_base_path = base_path; row_keeper = keeper; row_tool = tool
      ; row_scope = scope; row_fingerprint = fingerprint } in
    let at = match List.assoc "at" fields with
      | `Float value when Float.is_finite value -> value
      | `Int value -> float_of_int value
      | _ -> bad "invalid journal timestamp" in
    let close_consume () =
      let id = string "consume_id" in
      (match String_map.find_opt id !attempts with
       | Some (Awaiting_closure expected) when same_identity expected identity ->
           attempts := String_map.add id Closed !attempts
       | Some (Awaiting_closure _ | Closed) | None ->
           bad "closure does not name an open exact consume");
      None in
    match op with
    | Note_timed_out ->
        let binding =
          match scope with
          | Plain -> Plain_ask
          | Outside_text -> Outside_text_ask
          | Slack -> Slack_ask { owner_fingerprint = string "slack_owner_fingerprint" }
          | Outside_text_slack ->
            Outside_text_slack_ask { owner_fingerprint = string "slack_owner_fingerprint" }
        in
        let seconds =
          match List.assoc_opt window_field fields with
          | Some (`Float value) -> value
          | Some (`Int value) -> float_of_int value
          | None | Some _ -> bad "invalid late approval window"
        in
        let question_window = { since = at; seconds } in
        if not (valid_window question_window) then bad "invalid late approval window";
        Some (Row_note_timed_out
          { identity; binding; tool_call_id = string "tool_call_id"
          ; approval_id = string "approval_id"; question_window })
    | Remember_late ->
        let tool_call_id = string "tool_call_id" in
        let actor = string "actor" in
        let reviewer =
          Option.map (fun value ->
            match Outside_text_writer.identity_of_json value with
            | Ok identity -> identity
            | Error detail -> bad detail)
            (List.assoc_opt "reviewer" fields)
        in
        let decision = match Registry.decision_of_string (string "decision") with
          | Some decision -> decision
          | None -> bad "invalid decision" in
        Some (Row_remember_late
          { line_number; identity; tool_call_id; approval_id = string "approval_id"; decision; actor; reviewer; at })
    | Consume ->
        let id = string "consume_id" in
        if String_map.mem id !attempts then bad "duplicate consume attempt";
        attempts := String_map.add id (Awaiting_closure identity) !attempts;
        Some (Row_consume { identity; consume_id = id; at })
    | Deliver | Ack_uncertain -> close_consume () in
  let rows = List.filter_map decode records in
  let still_open id =
    match String_map.find_opt id !attempts with
    | Some (Awaiting_closure _) -> true
    | Some Closed | None -> false
  in
  rows, still_open

(* Entries older than the TTL leave on every write and every read, so the
   lists cannot grow on nothing but time: an unattended keeper whose asks
   keep timing out leaves entries that the next operation reaps, and a
   remembered answer nobody's retry ever claims does not outlive its
   moment. The journal is deliberately left alone: it is the crash
   history, and the store re-derives its view from it at boot (the design's
   "the journal is never cleaned"). Under the mutex; callers already hold
   it. *)
let reap_locked t ~now =
  let keep at = match age_at ~now at with
    | Before_record | In_window -> true
    | Expired -> false
  in
  t.expired <-
    List.filter
      (fun ask -> keep ask.question_window)
      t.expired;
  t.remembered <-
    List.filter (fun entry -> keep entry.retry_window) t.remembered

let bind_to_journal ?now ~base_path t =
  let path = Keeper_gate_path.late_approval_log ~base_path in
  let now = match now with Some now -> now | None -> Unix.gettimeofday () in
  let restore () =
    match Fs_compat.recover_private_jsonl_durable_locked_result path with
    | Error error -> t.journal_error <- Some (Journal_unavailable
        (Fs_compat.private_jsonl_transaction_error_to_string error))
    | Ok snapshot when snapshot.Fs_compat.bytes = "" -> ()
    | Ok snapshot ->
        (* Oldest-first replay, the order the rows were appended in: the
           view is re-derived by letting the same rules that produced the
           rows act on them again, so the store cannot disagree with its
           own history. Only complete rows are returned; a torn tail was
           already cut by the recovery read. A complete row this schema
           cannot read is replayed as nothing: one foreign or future-schema
           line must not fence the whole store. Its contents stay in the
           journal. [decode_records] checks every current row before
           replay, including execution receipts without any live question. *)
        let retired_skipped = ref 0 in
        let malformed_skipped = ref 0 in
        let records =
          snapshot.Fs_compat.bytes
          |> String.split_on_char '\n'
          (* Number the physical file before skipping blank or older rows.
             A diagnostic can point there without printing private IDs. *)
          |> List.filter_mapi (fun index line ->
                 if line = "" then None else
                 let parsed =
                   try Some (Yojson.Safe.from_string line)
                   with Yojson.Json_error _ -> None
                 in
                 match parsed with
                 | Some (`Assoc fields) when current_record fields ->
                     Some (index + 1, fields)
                 | _ ->
                     (match classify_non_current_row parsed with
                      | Retired_schema -> incr retired_skipped
                      | Malformed -> incr malformed_skipped);
                     None)
        in
        t.skipped_rows <- !retired_skipped + !malformed_skipped;
        if !malformed_skipped > 0 then
          Log.Keeper.warn
            "late_approval_journal: skipped %d retired-schema, %d malformed"
            !retired_skipped !malformed_skipped
        else if !retired_skipped > 0 then
          Log.Keeper.info
            "late_approval_journal: skipped %d retired-schema, %d malformed"
            !retired_skipped !malformed_skipped;
        let rows, still_open = decode_records records in
        let live_asks = ref [] in
        let remembered = ref [] in
        let uncertain = ref [] in
        List.iter
          (function
            | Row_note_timed_out { identity; binding; tool_call_id; approval_id; question_window } ->
                live_asks :=
                  { expired_base_path = identity.row_base_path
                  ; expired_keeper_name = identity.row_keeper
                  ; expired_tool_call_id = tool_call_id
                  ; expired_approval_id = approval_id
                  ; expired_tool_name = identity.row_tool
                  ; expired_binding = binding
                  ; expired_args_fingerprint = identity.row_fingerprint
                  ; question_window
                  }
                  :: !live_asks
            | Row_remember_late { line_number; identity; tool_call_id; approval_id; decision; actor; reviewer; at } ->
                (* An answer cannot create its own permission, change the
                   question or revive a decision a previous call spent. *)
                let matches ask =
                  same_ask ask ~base_path:identity.row_base_path
                    ~keeper_name:identity.row_keeper ~tool_call_id ~approval_id
                in
                (match List.find_opt matches !live_asks with
                 | Some ask when same_identity (identity_of_ask ask) identity ->
                   let pending, answers =
                     match age_at ~now:at ask.question_window with
                     | In_window ->
                         record_answer ask ~decision ~actor ~reviewer ~at
                           ~expired:!live_asks ~remembered:!remembered
                     | Before_record | Expired ->
                         (* An older server could sample the answer's time
                            before the wait timed out. It still closed that
                            wait. Never reissue it or hide other attempts. *)
                         Log.Keeper.emit Log.Warn
                           ~details:(`Assoc [ "late_approval_journal_line", `Int line_number ])
                           (Printf.sprintf
                              "late_approval_journal: discarded answer outside question lifetime at line %d"
                              line_number);
                         close_question ask ~expired:!live_asks ~remembered:!remembered
                   in
                   live_asks := pending;
                   remembered := answers
                 | Some _ | None ->
                   raise (Yojson.Json_error "late answer does not name an open exact question"))
            | Row_consume { identity; consume_id; at } ->
                remembered := without_answer identity !remembered;
                (* A delivery or operator acknowledgement closes the warning
                   for just this attempt. It never restores the answer. A
                   consume-only tail is evidence even after the TTL. *)
                if still_open consume_id then
                  uncertain :=
                    { attempt =
                        { consume_id; base_path = identity.row_base_path
                        ; keeper_name = identity.row_keeper; tool_name = identity.row_tool
                        ; args_fingerprint = identity.row_fingerprint; consumed_at = at }
                    ; scope = identity.row_scope }
                    :: !uncertain)
          rows;
        t.uncertain <- !uncertain;
        (* Newest-first, matching the order [note_timed_out] and
           [remember_late] keep in memory. *)
        t.expired <- !live_asks;
        t.remembered <- !remembered
  in
  with_store t (fun () ->
      t.expired <- []; t.remembered <- []; t.uncertain <- []; t.journal_error <- None;
      t.skipped_rows <- 0;
      (try Eio_guard.run_in_systhread ~label:"late-approval-journal-restore" restore
       with Yojson.Json_error detail -> t.journal_error <- Some (Corrupt_journal detail));
      (* Bound after restore the way every other operation reaps: a record
         older than the authorization ceiling is restored as nothing, not
         as a credential. *)
      reap_locked t ~now;
      t.journal_path <- Some path)

let restore ?now ~base_path t = bind_to_journal ?now ~base_path t

let journal_stats t = with_store t (fun () ->
    match t.journal_path with
    | None -> None
    | Some path -> (
      match Eio_guard.run_in_systhread
              ~label:"late-approval-journal-stats"
              (fun () ->
                 match Unix.stat path with
                 | { st_size; _ } ->
                   let rows =
                     let ic = open_in_bin path in
                     Fun.protect
                       ~finally:(fun () -> close_in ic)
                       (fun () ->
                          let n = ref 0 in
                          (try
                             while ignore (input_line ic); true do
                               incr n
                             done
                           with End_of_file -> ());
                          !n)
                   in
                   Some (Int64.of_int st_size, rows)
                 | exception (Unix.Unix_error _ | Sys_error _) -> None)
      with
      | stats -> stats
      | exception (Eio.Cancel.Cancelled _ as e) -> raise e
      | exception (Unix.Unix_error _ | Sys_error _) -> None))
let journal_uncertain t = with_store t (fun () -> List.length t.uncertain)
let journal_error t = with_store t (fun () -> t.journal_error)
let journal_skipped t = with_store t (fun () -> t.skipped_rows)
let uncertain_attempts t ~base_path = with_store t (fun () ->
  match t.journal_error with
  | Some error -> Error error
  | None ->
    Ok
      (List.filter_map
         (fun ({ attempt; scope = _ } : tracked_uncertain) ->
           if String.equal attempt.base_path base_path then Some attempt else None)
         t.uncertain))

let append_record_locked t op record =
  if Option.is_some t.journal_error then Error ()
  else match t.journal_path with
  (* An unbound store keeps the pre-journal behavior (the same contract
     [bind_to_journal] documents): there is no crash boundary to
     acknowledge, so nothing has to stand or fall with a file and the
     in-memory state is the whole authority. *)
  | None -> Ok ()
  | Some path -> (
      let fields =
        ("schema", `String (journal_schema op))
        :: ("op", `String (journal_op_to_string op))
        :: record
      in
      let line = Yojson.Safe.to_string (`Assoc fields) ^ "\n" in
      match
        Eio_guard.run_in_systhread
          ~label:"late-approval-journal-append"
          (fun () ->
            Fs_compat.append_private_jsonl_durable_stable_result path line
            |> Fs_compat.private_jsonl_cursor_success_receipt)
      with
      | Ok receipt ->
          (* Settlement can fail after the append has durably committed. Its
             success receipt is authoritative; adding another closure would
             corrupt the exact-attempt history. *)
          Option.iter (fun error -> Log.Keeper.warn
            "late_approval_journal: committed append cleanup failed: %s"
            (Fs_compat.private_jsonl_transaction_error_to_string error))
            receipt.Fs_compat.settlement_error;
          Ok ()
      | Error error ->
          (* No known commit receipt: refuse further mutations until an
             explicit restore re-establishes the durable history. *)
          t.journal_error <- Some (Journal_unavailable
            (Fs_compat.private_jsonl_transaction_error_to_string error));
          Error ())

(* NDT-OK: wall-clock default at this boundary; the gate passes its own
   clock's reading so ages are measured against the same clock family the
   wait ran on, and tests inject [~now]. *)
let note_timed_out t ?scope ?(now = Unix.gettimeofday ()) ?slack_registration
    ?slack_owner_registration ~base_path ~keeper_name ~tool_call_id ~approval_id ~tool_name ~args () =
  (* The writer of a guest request and its reviewer have distinct bindings. *)
  let binding_opt =
    match scope, slack_registration, slack_owner_registration with
    | None, None, None -> Some Plain_ask
    | Some _, None, None -> Some Outside_text_ask
    | None, Some _, Some owner ->
      Some (Slack_ask { owner_fingerprint = owner_fingerprint owner })
    | Some _, Some _, Some owner ->
      Some (Outside_text_slack_ask { owner_fingerprint = owner_fingerprint owner })
    | (None | Some _), Some _, None | (None | Some _), None, Some _ -> None
  in
  let question_window = { since = now; seconds = t.read_window_sec () } in
  match binding_opt with
  | None ->
    Log.Keeper.warn ~keeper_name "Skipped a late approval without paired Slack registrations"
  | Some _ when not (valid_window question_window) -> ()
  | Some binding ->
    let entry =
      { expired_base_path = base_path
      ; expired_keeper_name = keeper_name
      ; expired_tool_call_id = tool_call_id
      ; expired_approval_id = approval_id
      ; expired_tool_name = tool_name
      ; expired_binding = binding
      ; expired_args_fingerprint = fingerprint_of ?scope ~slack_registration args
      ; question_window
      }
    in
    let scope_name = ask_scope_to_string (ask_scope_of_binding binding) in
    let owner_fields =
      match binding with
      | Plain_ask | Outside_text_ask -> []
      | Slack_ask { owner_fingerprint }
      | Outside_text_slack_ask { owner_fingerprint } ->
        [ "slack_owner_fingerprint", `String owner_fingerprint ]
    in
    with_store t (fun () ->
        reap_locked t ~now;
        let appended =
          append_record_locked t Note_timed_out
            ([ ("base_path", `String base_path)
            ; ("keeper", `String keeper_name)
            ; ("tool_call_id", `String tool_call_id)
            ; ("approval_id", `String approval_id)
            ; ("tool", `String tool_name)
            ; ("scope", `String scope_name)
            ; ("fingerprint", `String entry.expired_args_fingerprint)
            ; (window_field, `Float question_window.seconds)
            ; ("at", `Float now)
            ] @ owner_fields)
        in
        (* The memory holds only what the journal acknowledged: a failed
           append means the ask survives restarts as nothing, so the retry is
           asked about again — losing a re-ask is the cheap failure, keeping
           an unjournaled one is not (a crash could then resurrect an ask the
           journal never acknowledged). *)
        if appended = Ok () then t.expired <- entry :: t.expired)

type remember_outcome =
  | Reviewer_unauthorized
  | Review_pending
  | Remembered of { tool_name : string }
  | No_matching_ask

let check_late_reviewer ask reviewer =
  match ask.expired_binding, reviewer with
  | (Plain_ask | Outside_text_ask), (Some _ | None) -> Ok ()
  | (Slack_ask _ | Outside_text_slack_ask _), None -> Error Reviewer_unauthorized
  | (Slack_ask { owner_fingerprint = expected }
    | Outside_text_slack_ask { owner_fingerprint = expected }), Some reviewer ->
    let keeper = ask.expired_keeper_name in
    let module Writer = Outside_text_writer in
    let facts = Writer.read_facts (Runtime_account_access.keeper_access_environment ()) ~keeper in
    match Writer.slack_review_authority facts ~keeper reviewer with
    | Slack_app_verifying | Authority_unavailable -> Error Review_pending
    | Not_slack_owner -> Error Reviewer_unauthorized
    | Slack_owner registration ->
      if String.equal expected (owner_fingerprint registration) then Ok ()
      else Error No_matching_ask
;;

let remember_late t ?reviewer ?(claim = fun () -> true) ?(now = Unix.gettimeofday ())
    ~base_path ~keeper_name ~tool_call_id ~approval_id ~actor decision () =
  let pending () =
    List.find_opt
      (fun ask -> same_ask ask ~base_path ~keeper_name ~tool_call_id ~approval_id)
      t.expired
  in
  let candidate = with_store t (fun () ->
    reap_locked t ~now;
    pending ())
  in
  (* Authority reads can yield. Neither the account lookup nor a Slack
     prompt claim belongs inside the journal transaction. *)
  match candidate with
  | Some ask when age_at ~now ask.question_window <> In_window -> No_matching_ask
  | None -> No_matching_ask
  | Some ask ->
    match check_late_reviewer ask reviewer with
    | Error refusal -> refusal
    | Ok () when not (claim ()) -> No_matching_ask
    | Ok () ->
      with_store t (fun () ->
        if not (Option.exists (fun current -> current == ask) (pending ())) then No_matching_ask
        else (
          let scope = ask_scope_of_binding ask.expired_binding in
          let record =
            [ ("base_path", `String base_path)
            ; ("keeper", `String keeper_name)
            ; ("tool_call_id", `String tool_call_id)
            ; ("approval_id", `String approval_id)
            ; ("tool", `String ask.expired_tool_name)
            ; ("scope", `String (ask_scope_to_string scope))
            ; ("fingerprint", `String ask.expired_args_fingerprint)
            ; ("decision", `String (Registry.decision_to_string decision))
            ; ("actor", `String actor)
            ; ("at", `Float now)
            ]
            @ (match reviewer with
               | None -> []
               | Some person -> ["reviewer", Outside_text_writer.identity_to_json person])
          in
          match append_record_locked t Remember_late record with
          | Error () ->
              (* Nothing stands without its journal row: the operator's
                 answer is lost across a restart, but a remembered entry
                 the journal never acknowledged could not be told apart
                 from one that survived. The ask is kept so a retry re-asks
                 instead of silently consuming an unwritten answer. *)
              No_matching_ask
          | Ok () ->
              let expired, remembered =
                record_answer ask ~decision ~actor ~reviewer ~at:now
                  ~expired:t.expired ~remembered:t.remembered
              in
              t.expired <- expired;
              t.remembered <- remembered;
              Remembered { tool_name = ask.expired_tool_name }))

let take_reviewed t ?scope ?(now = Unix.gettimeofday ()) ?slack_registration ~base_path ~keeper_name ~tool_name
    ~args () =
  let scope_tag = ask_scope_of_inputs ~scope ~slack_registration in
  let args_fingerprint = fingerprint_of ?scope ~slack_registration args in
  let identity =
    { row_base_path = base_path; row_keeper = keeper_name; row_tool = tool_name
    ; row_scope = scope_tag; row_fingerprint = args_fingerprint }
  in
  with_store t (fun () ->
      reap_locked t ~now;
      match
        if Option.is_some t.journal_error then None else
          List.find_opt (fun entry -> same_identity identity entry.remembered_identity) t.remembered
      with
      | None -> None
      | Some entry when age_at ~now entry.retry_window <> In_window -> None
      | Some entry -> (
          let consume_id = Random_id.uuid_v7 () in
          let scope_name = ask_scope_to_string scope_tag in
          (* Consume-before-return (design D2, reviewer boundary 2): the
             decision is durably spent before it reaches the caller. If the
             append fails, nothing changes in memory — the restart
             re-offers this decision instead of silently dropping it, and
             the call is asked about live. *)
          match
            append_record_locked t Consume
              [ ("consume_id", `String consume_id)
              ; ("base_path", `String base_path)
              ; ("keeper", `String keeper_name)
              ; ("tool", `String tool_name)
              ; ("scope", `String scope_name)
              ; ("fingerprint", `String args_fingerprint)
              ; ("at", `Float now)
              ]
          with
          | Error () -> None
          | Ok () ->
              (* Consumed by the one call it settles: the next identical
                 call is asked about again, because the operator said yes
                 to this call, not to every call that looks like it. The
                 actor stamp is the only consumer-visible trace of who made
                 the decision, so it is read here rather than left to rot
                 unread in the record. *)
              Log.Keeper.info
                "keeper_late_approval: consumed remembered decision workspace=%s keeper=%s tool=%s decision=%s actor=%s"
                base_path keeper_name tool_name
                (Registry.decision_to_string entry.remembered_decision)
                entry.remembered_decision_actor;
              t.remembered <- without_answer identity t.remembered;
              (* Record delivery intent before returning. This is not external
                 effect completion. If this append fails the decision still
                 returns, so the exact consume remains outcome-unknown. *)
              (match
                 append_record_locked t Deliver
                   [ ("consume_id", `String consume_id)
                   ; ("base_path", `String base_path)
                   ; ("keeper", `String keeper_name)
                   ; ("tool", `String tool_name)
                   ; ("scope", `String scope_name)
                   ; ("fingerprint", `String args_fingerprint)
                   ; ("at", `Float now)
                   ]
               with
              | Ok () -> ()
              | Error () -> t.uncertain <-
                  { attempt = { consume_id; base_path; keeper_name; tool_name; args_fingerprint; consumed_at = now }
                  ; scope = scope_tag
                  }
                  :: t.uncertain);
              Some (entry.remembered_decision, entry.remembered_reviewer)))

let take t ?now ?slack_registration ~base_path ~keeper_name ~tool_name ~args () =
  take_reviewed t ?now ?slack_registration ~base_path ~keeper_name ~tool_name ~args () |> Option.map fst

(* The D4/§7 operator acknowledgement of one consume-only tail. Nothing is
   re-applied and nothing is restored — the ack only closes the warning, so
   the count it drops is a count of acknowledged warnings, not of
   re-authorized calls. The ack row is durably appended before the count
   drops, so it survives restarts the same way the consume it answers
   does. *)
type ack_outcome =
  | Acked
  | Ack_not_journaled
  | Not_uncertain

let ack_uncertain t ?(now = Unix.gettimeofday ()) ~base_path ~keeper_name
    ~consume_id () : ack_outcome =
  let matches ({ attempt; scope = _ } : tracked_uncertain) =
    attempt.consume_id = consume_id
    && attempt.base_path = base_path
    && attempt.keeper_name = keeper_name
  in
  with_store t (fun () ->
    if Option.is_some t.journal_error then Ack_not_journaled
    else match List.find_opt matches t.uncertain with
    | None -> Not_uncertain
    | Some { attempt; scope } ->
        match append_record_locked t Ack_uncertain
          ["consume_id", `String consume_id;
           "base_path", `String base_path; "keeper", `String keeper_name;
           "tool", `String attempt.tool_name; "scope", `String (ask_scope_to_string scope);
           "fingerprint", `String attempt.args_fingerprint;
           "at", `Float now] with
        | Error () -> Ack_not_journaled
        | Ok () ->
            t.uncertain <- List.filter (fun tracked -> not (matches tracked)) t.uncertain;
            Acked)
