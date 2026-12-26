module Registry = Keeper_tool_approval_registry
module String_map = Map.Make (String)

(* What one timed-out ask was about. The wait itself is gone — the registry
   does not hold it (registry.mli: a call whose waiter is gone is not held
   for later) — but the question's description is kept so an answer that
   arrives late can still be attributed to the exact call it was shown
   for. [expired_noted_at] bounds that courtesy: an ask older than [ttl_sec]
   is reaped before it can be answered, because an answer that late is not
   about the moment the operator was shown. *)

(* Structured origin scope of a late approval. Carried explicitly on every v3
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

type expired_ask =
  { expired_base_path : string
  ; expired_keeper_name : string
  ; expired_tool_call_id : string
  ; expired_approval_id : string
  ; expired_tool_name : string
  ; expired_binding : ask_binding
  ; expired_args_fingerprint : string
  ; expired_noted_at : float
  }

(* An operator's answer to an expired ask, keyed by the call rather than the
   call id: the retry carries a fresh tool_call_id, so identity here is
   workspace, Keeper, tool, scope and the fingerprint of the canonical
   arguments scoped to the original owner registration for Slack.

   [remembered_answered_at] is what keeps a 180-second-window human decision
   from becoming a permanent credential: past [ttl_sec] the entry is stale
   and treated as no memory. *)

type remembered = {
  remembered_base_path : string
; remembered_keeper_name : string
; remembered_tool_name : string
; remembered_scope : ask_scope
; remembered_args_fingerprint : string
; remembered_decision : Registry.decision
  (* The authenticated caller who made the decision, recorded at the HTTP
     boundary (task-1662). *)
; remembered_decision_actor : string
; remembered_reviewer : Outside_text_writer.identity option
; remembered_answered_at : float
}

(* How long a remembered answer still counts as the decision the operator
   just made.

   The live wait gives an operator 180s to answer (the server's
   [approval.wait_sec]); a remembered answer extends that same
   moment to the retry the operator already knows is coming. Fifteen minutes
   is that order — minutes past the live window, nowhere near days: inside
   it, the identical call arriving is recognizably the retry that prompted
   the answer; past it, the conversation has moved on and the answer was
   about a call in a context that no longer holds, so the call is asked
   about again.

   This is a safety bound on how long one human decision can authorize, not
   a budget on keeper flow — the class of bound the constitution's
   budget_gate prohibition explicitly exempts. It is also what makes the
   yolo stance safe to flip: while a keeper stands in [Yolo] the gate never
   asks and never consumes, and without an age bound a memory banked before
   the flip would fire on the first gated call after the flip back. *)
let ttl_sec = 900.0

type journal_error = Corrupt_journal of string | Journal_unavailable of string
type uncertain_attempt =
  { consume_id : string; base_path : string; keeper_name : string
  ; tool_name : string; args_fingerprint : string; consumed_at : float }
type tracked_uncertain =
  { attempt : uncertain_attempt
  ; scope : ask_scope
  }
let journal_schema = "masc.late_approval.v3"

(* The journal's row kinds. Every row is written and replayed in this module;
   [journal_op_to_string] is the "op" value on disk. *)
type journal_op =
  | Note_timed_out
  | Asked_again
  | Remember_late
  | Consume
  | Deliver
  | Ack_uncertain
[@@deriving enumerate]

let journal_op_to_string = function
  | Note_timed_out -> "note_timed_out"
  | Asked_again -> "asked_again"
  | Remember_late -> "remember_late"
  | Consume -> "consume"
  | Deliver -> "deliver"
  | Ack_uncertain -> "ack_uncertain"
;;

let journal_op_of_string raw =
  List.find_opt (fun op -> String.equal (journal_op_to_string op) raw) all_of_journal_op
;;

type elsewhere =
  { take :
      Keeper_tool_question.call
      -> (Registry.decision * Outside_text_writer.identity option) option
  ; timed_out : Keeper_tool_question.ask -> unit
  }

type t =
  { mutable expired : expired_ask list
  ; mutable remembered : remembered list
  ; mutable uncertain : tracked_uncertain list
  ; mutable journal_error : journal_error option
  ; mutable journal_path : string option
  ; mutable skipped_rows : int
  ; mutable elsewhere : elsewhere option
  ; mutex : Stdlib.Mutex.t
  }

let create () =
  { expired = []
  ; remembered = []
  ; uncertain = []
  ; journal_error = None
  ; journal_path = None
  ; skipped_rows = 0
  ; elsewhere = None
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
let hold_elsewhere t elsewhere = t.elsewhere <- Some elsewhere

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

(* One journal row as the replay uses it. [decode_records] proves every field
   present and well formed; these keep what it proved, so the replay never
   reads a field a second time. *)
type journal_identity =
  { row_base_path : string
  ; row_keeper : string
  ; row_tool : string
  ; row_scope : ask_scope
  ; row_fingerprint : string
  }

type journal_row =
  | Row_note_timed_out of
      { identity : journal_identity
      ; binding : ask_binding
      ; tool_call_id : string
      ; approval_id : string
      ; at : float
      }
  | Row_asked_again of journal_identity
  | Row_remember_late of
      { identity : journal_identity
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
  | Row_deliver of
      { identity : journal_identity
      ; consume_id : string
      }
  | Row_ack_uncertain of
      { identity : journal_identity
      ; consume_id : string
      ; at : float
      }

(* Rows are decoded oldest first, the order they were appended in: a deliver
   or ack is accepted only after the consume it closes. *)
let decode_records records =
  let attempts = ref String_map.empty in
  let bad detail = raise (Yojson.Json_error detail) in
  let decode fields =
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
        ( ["tool_call_id"; "approval_id"]
          @ (match scope with
             | Plain | Outside_text -> []
             | Slack | Outside_text_slack -> ["slack_owner_fingerprint"])
        , [] )
      | Asked_again -> [], []
      | Remember_late -> ["tool_call_id";"approval_id";"decision";"actor"], ["reviewer"]
      | Consume | Deliver | Ack_uncertain -> ["consume_id"], [] in
    (match
       Json_decode_fields.object_members ~context:"late approval journal row"
         ~required:(["schema";"op";"base_path";"keeper";"tool";"scope";"fingerprint";"at"] @ required)
         ~optional fields
     with
     | Ok () -> ()
     | Error detail -> bad detail);
    if string "schema" <> journal_schema then bad "unknown journal schema";
    let base_path, keeper, tool, fingerprint =
      string "base_path", string "keeper", string "tool", string "fingerprint" in
    let identity_key = (base_path, keeper, tool, scope, fingerprint) in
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
       | Some (expected, false) when expected = identity_key ->
           attempts := String_map.add id (identity_key, true) !attempts
       | _ -> bad "closure does not name an open exact consume");
      id in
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
        Row_note_timed_out
          { identity; binding; tool_call_id = string "tool_call_id"
          ; approval_id = string "approval_id"; at }
    | Asked_again -> Row_asked_again identity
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
        Row_remember_late { identity; tool_call_id; approval_id = string "approval_id"; decision; actor; reviewer; at }
    | Consume ->
        let id = string "consume_id" in
        if String_map.mem id !attempts then bad "duplicate consume attempt";
        attempts := String_map.add id (identity_key, false) !attempts;
        Row_consume { identity; consume_id = id; at }
    | Deliver -> Row_deliver { identity; consume_id = close_consume () }
    | Ack_uncertain -> Row_ack_uncertain { identity; consume_id = close_consume (); at } in
  List.fold_left (fun rows fields -> decode fields :: rows) [] records |> List.rev

let about identity ask =
  String.equal ask.expired_base_path identity.row_base_path
  && String.equal ask.expired_keeper_name identity.row_keeper
  && String.equal ask.expired_tool_name identity.row_tool
  && equal_ask_scope (ask_scope_of_binding ask.expired_binding) identity.row_scope
  && String.equal ask.expired_args_fingerprint identity.row_fingerprint
;;

(* Entries older than the TTL leave on every write and every read, so the
   lists cannot grow on nothing but time: an unattended keeper whose asks
   keep timing out leaves entries that the next operation reaps, and a
   remembered answer nobody's retry ever claims does not outlive its
   moment. The journal is deliberately left alone: it is the crash
   history, and the store re-derives its view from it at boot (the design's
   "the journal is never cleaned"). Under the mutex; callers already hold
   it. *)
let reap_locked t ~now =
  let fresh noted_at = now -. noted_at <= ttl_sec in
  t.expired <-
    List.filter
      (fun ask -> fresh ask.expired_noted_at)
      t.expired;
  t.remembered <-
    List.filter (fun entry -> fresh entry.remembered_answered_at) t.remembered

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
           line must not fence the whole store. It stays in the journal
           (never cleaned) and lands in the log, so skipping loses no
           evidence. Only rows carrying this schema's tag reach
           [decode_records] — an unverifiable v3 row cannot be told
           apart from a tampered one, so those still fail the restore. *)
        let skipped = ref 0 in
        let records =
          snapshot.Fs_compat.bytes
          |> String.split_on_char '\n'
          |> List.filter (fun line -> line <> "")
          |> List.filter_map (fun line ->
                 let parsed =
                   try Some (Yojson.Safe.from_string line)
                   with Yojson.Json_error _ -> None
                 in
                 match parsed with
                 | Some (`Assoc fields)
                   when List.assoc_opt "schema" fields
                        = Some (`String journal_schema) ->
                     (match List.assoc_opt "op" fields with
                      | Some (`String raw) ->
                          (match journal_op_of_string raw with
                           | Some (Consume | Deliver | Ack_uncertain) ->
                               (match List.assoc_opt "consume_id" fields with
                                | Some (`String id) when id <> "" -> ()
                                | _ ->
                                    raise
                                      (Yojson.Json_error
                                         "missing consume attempt identity"))
                           | Some (Note_timed_out | Asked_again | Remember_late) | None -> ())
                      | _ -> ());
                     Some fields
                 | _ ->
                     incr skipped;
                     Log.Keeper.warn
                       "late_approval_journal: restore skipped an unreadable \
                        row: %s"
                       line;
                     None)
        in
        t.skipped_rows <- !skipped;
        let rows = decode_records records in
        (* The replay state: live asks (recorded, not yet answered or
           consumed), remembered answers, the consumed identities whose
           deliver row has not closed them, and the consume-only tails an
           operator has already acknowledged. *)
        let live_asks = ref [] in
        let remembered = ref [] in
        let consumed = ref [] in
        let acked = ref [] in
        let same_remembered identity existing =
          String.equal existing.remembered_base_path identity.row_base_path
          && String.equal existing.remembered_keeper_name identity.row_keeper
          && String.equal existing.remembered_tool_name identity.row_tool
          && equal_ask_scope existing.remembered_scope identity.row_scope
          && String.equal existing.remembered_args_fingerprint identity.row_fingerprint
        in
        List.iter
          (function
            | Row_note_timed_out { identity; binding; tool_call_id; approval_id; at } ->
                live_asks :=
                  { expired_base_path = identity.row_base_path
                  ; expired_keeper_name = identity.row_keeper
                  ; expired_tool_call_id = tool_call_id
                  ; expired_approval_id = approval_id
                  ; expired_tool_name = identity.row_tool
                  ; expired_binding = binding
                  ; expired_args_fingerprint = identity.row_fingerprint
                  ; expired_noted_at = at
                  }
                  :: !live_asks
            | Row_asked_again identity ->
                live_asks := List.filter (fun ask -> not (about identity ask)) !live_asks
            | Row_remember_late { identity; tool_call_id; approval_id; decision; actor; reviewer; at } ->
                (* The ask leaves [live] — it was answered — and any
                   earlier memory of the same identity is the operator's
                   superseded answer, exactly what [remember_late]
                   replaces in memory. *)
                live_asks :=
                  List.filter
                    (fun ask ->
                      not
                        (String.equal ask.expired_base_path identity.row_base_path
                        && String.equal ask.expired_keeper_name identity.row_keeper
                        && String.equal ask.expired_tool_call_id tool_call_id
                        && String.equal ask.expired_approval_id approval_id))
                    !live_asks;
                remembered :=
                  { remembered_base_path = identity.row_base_path
                  ; remembered_keeper_name = identity.row_keeper
                  ; remembered_tool_name = identity.row_tool
                  ; remembered_scope = identity.row_scope
                  ; remembered_args_fingerprint = identity.row_fingerprint
                  ; remembered_decision = decision
                  ; remembered_decision_actor = actor
                  ; remembered_reviewer = reviewer
                  ; remembered_answered_at = at
                  }
                  :: List.filter
                       (fun existing -> not (same_remembered identity existing))
                       !remembered
            | Row_consume { identity; consume_id; at } ->
                (* The remembered answer is durably spent: dropping it
                   here mirrors the in-memory path, so a replayed
                   consume can never hand the same decision to a second
                   call. A later [deliver] closes the window; a crash
                   before it leaves this consume uncertain. Not yet
                   TTL-reaped here — the bound-time reap below decides
                   what still counts. *)
                remembered :=
                  List.filter
                    (fun existing -> not (same_remembered identity existing))
                    !remembered;
                consumed :=
                  ( consume_id, identity.row_base_path, identity.row_keeper
                  , identity.row_tool, identity.row_scope, identity.row_fingerprint, at )
                  :: !consumed
            | Row_deliver { identity; consume_id } ->
                consumed :=
                  List.filter
                    (fun (cid, cbp, ck, ctl, csc, cf, _) ->
                      not
                        (String.equal cbp identity.row_base_path
                        && String.equal ck identity.row_keeper
                        && String.equal ctl identity.row_tool
                        && equal_ask_scope csc identity.row_scope
                        && String.equal cf identity.row_fingerprint
                        && String.equal cid consume_id))
                    !consumed
            | Row_ack_uncertain { identity; consume_id; at } ->
                (* The operator's acknowledgement that they have seen this
                   consume-only tail (design D4/§7): a warning
                   acknowledgement, never a re-authorization — nothing is
                   re-applied, no memory is restored, and no new attempt is
                   authorized. The acked consume leaves the count. *)
                acked :=
                  ( consume_id, identity.row_base_path, identity.row_keeper
                  , identity.row_tool, identity.row_scope, identity.row_fingerprint, at )
                  :: !acked)
          rows;
        (* An ack closes only its exact consume attempt under the same scope.
           Its timestamp cannot settle another attempt of the same input. *)
        let acked_consumes =
          List.filter
            (fun (cid, cbp, ck, ctl, csc, cf, _) ->
               List.exists
                 (fun (aid, abp, ak, atl, asc, af, _) ->
                    String.equal cbp abp
                    && String.equal ck ak
                    && String.equal ctl atl
                    && equal_ask_scope csc asc
                    && String.equal cf af
                    && String.equal cid aid)
                 !acked)
            !consumed
        in
        let open_consumes =
          List.filter
            (fun consume -> not (List.mem consume acked_consumes))
            !consumed
        in
        (* A consume without a later deliver is the outcome-unknown window
           the design names: the decision may have returned to its caller, so the
           tool may have dispatched already — the journal alone cannot
           separate "never delivered" from "delivered, outcome unwritten".
           It is surfaced as [late_uncertain] until its exact attempt is
           acknowledged. Authorization TTL does not expire uncertain evidence. *)
        t.uncertain <- List.map (fun (consume_id, base_path, keeper_name, tool_name, scope, args_fingerprint, consumed_at) ->
          { attempt = { consume_id; base_path; keeper_name; tool_name; args_fingerprint; consumed_at }
          ; scope
          }) open_consumes;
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

let append_record_locked t record =
  if Option.is_some t.journal_error then Error ()
  else match t.journal_path with
  (* An unbound store keeps the pre-journal behavior (the same contract
     [bind_to_journal] documents): there is no crash boundary to
     acknowledge, so nothing has to stand or fall with a file and the
     in-memory state is the whole authority. *)
  | None -> Ok ()
  | Some path -> (
      let line = Yojson.Safe.to_string (`Assoc (("schema", `String journal_schema) :: record)) ^ "\n" in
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

let note t ~now ~base_path ~keeper_name
      ({ call = { scope; slack_registration; tool_name; args }
       ; slack_owner_registration
       ; tool_call_id
       ; approval_id
       } :
        Keeper_tool_question.ask)
  =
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
  match binding_opt with
  | None ->
    Log.Keeper.warn ~keeper_name "Skipped a late approval without paired Slack registrations"
  | Some binding ->
    let entry =
      { expired_base_path = base_path
      ; expired_keeper_name = keeper_name
      ; expired_tool_call_id = tool_call_id
      ; expired_approval_id = approval_id
      ; expired_tool_name = tool_name
      ; expired_binding = binding
      ; expired_args_fingerprint = fingerprint_of ?scope ~slack_registration args
      ; expired_noted_at = now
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
          append_record_locked t
            ([ ("op", `String (journal_op_to_string Note_timed_out))
            ; ("base_path", `String base_path)
            ; ("keeper", `String keeper_name)
            ; ("tool_call_id", `String tool_call_id)
            ; ("approval_id", `String approval_id)
            ; ("tool", `String tool_name)
            ; ("scope", `String scope_name)
            ; ("fingerprint", `String entry.expired_args_fingerprint)
            ; ("at", `Float now)
            ] @ owner_fields)
        in
        (* The memory holds only what the journal acknowledged: a failed
           append means the ask survives restarts as nothing, so the retry is
           asked about again — losing a re-ask is the cheap failure, keeping
           an unjournaled one is not (a crash could then resurrect an ask the
           journal never acknowledged). *)
        if appended = Ok () then t.expired <- entry :: t.expired)

(* NDT-OK: wall-clock default at this boundary; the gate passes its own
   clock's reading so ages are measured against the same clock family the
   wait ran on, and tests inject [~now]. *)
let note_timed_out t ?scope ?(now = Unix.gettimeofday ()) ?slack_registration
    ?slack_owner_registration ~base_path ~keeper_name ~tool_call_id ~approval_id ~tool_name ~args () =
  let ask : Keeper_tool_question.ask =
    { call = { scope; slack_registration; tool_name; args }
    ; slack_owner_registration
    ; tool_call_id
    ; approval_id
    }
  in
  match t.elsewhere with
  | Some elsewhere -> elsewhere.timed_out ask
  | None -> note t ~now ~base_path ~keeper_name ask

(* Asked anew, the call is settled by the answer to the new question. An answer
   to the old one would wait for the next identical call, which nobody was
   shown. *)
let withdraw_earlier_asks t ~now ~base_path ~keeper_name
      ({ scope; slack_registration; tool_name; args } : Keeper_tool_question.call)
  =
  let identity =
    { row_base_path = base_path
    ; row_keeper = keeper_name
    ; row_tool = tool_name
    ; row_scope = ask_scope_of_inputs ~scope ~slack_registration
    ; row_fingerprint = fingerprint_of ?scope ~slack_registration args
    }
  in
  with_store t (fun () ->
    reap_locked t ~now;
    match List.partition (about identity) t.expired with
    | [], _ -> ()
    | _ :: _, others ->
      (match
         append_record_locked t
           [ "op", `String (journal_op_to_string Asked_again)
           ; "base_path", `String base_path
           ; "keeper", `String keeper_name
           ; "tool", `String tool_name
           ; "scope", `String (ask_scope_to_string identity.row_scope)
           ; "fingerprint", `String identity.row_fingerprint
           ; "at", `Float now
           ]
       with
       | Ok () -> t.expired <- others
       | Error () -> ()))
;;

let asked_again t ~now ~base_path ~keeper_name call =
  match t.elsewhere with
  | Some _ -> ()
  | None -> withdraw_earlier_asks t ~now ~base_path ~keeper_name call
;;

type remember_outcome =
  | Reviewer_unauthorized
  | Review_pending
  | Remembered of { tool_name : string }
  | No_matching_ask

let same_ask (ask : expired_ask) ~base_path ~keeper_name ~tool_call_id ~approval_id =
  String.equal ask.expired_base_path base_path
  && String.equal ask.expired_keeper_name keeper_name
  && String.equal ask.expired_tool_call_id tool_call_id
  && String.equal ask.expired_approval_id approval_id

let same_identity (left : remembered) ~base_path ~keeper_name ~tool_name
    ~scope ~args_fingerprint =
  String.equal left.remembered_base_path base_path
  && String.equal left.remembered_keeper_name keeper_name
  && String.equal left.remembered_tool_name tool_name
  && equal_ask_scope left.remembered_scope scope
  && String.equal left.remembered_args_fingerprint args_fingerprint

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
  let candidate = with_store t (fun () ->
    reap_locked t ~now;
    List.find_opt
      (fun ask -> same_ask ask ~base_path ~keeper_name ~tool_call_id ~approval_id)
      t.expired)
  in
  (* Authority reads can yield. Neither the account lookup nor a Slack
     prompt claim belongs inside the journal transaction. *)
  match candidate with
  | None -> No_matching_ask
  | Some ask ->
    match check_late_reviewer ask reviewer with
    | Error refusal -> refusal
    | Ok () when not (claim ()) -> No_matching_ask
    | Ok () ->
      with_store t (fun () ->
        if not (List.exists (fun current -> current == ask) t.expired) then No_matching_ask
        else (
          let scope = ask_scope_of_binding ask.expired_binding in
          let record =
            [ ("op", `String (journal_op_to_string Remember_late))
            ; ("base_path", `String base_path)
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
          match append_record_locked t record with
          | Error () ->
              (* Nothing stands without its journal row: the operator's
                 answer is lost across a restart, but a remembered entry
                 the journal never acknowledged could not be told apart
                 from one that survived. The ask is kept so a retry re-asks
                 instead of silently consuming an unwritten answer. *)
              No_matching_ask
          | Ok () ->
              t.expired <-
                List.filter
                  (fun expired ->
                    not
                      (same_ask expired ~base_path ~keeper_name ~tool_call_id ~approval_id))
                  t.expired;
              let entry =
                { remembered_base_path = base_path
                ; remembered_keeper_name = ask.expired_keeper_name
                ; remembered_tool_name = ask.expired_tool_name
                ; remembered_scope = scope
                ; remembered_args_fingerprint = ask.expired_args_fingerprint
                ; remembered_decision = decision
                ; remembered_decision_actor = actor
                ; remembered_reviewer = reviewer
                ; remembered_answered_at = now
                }
              in
              (* One identity keeps one standing answer, the operator's
                 latest: answering twice is a change of mind, not two
                 answers. *)
              t.remembered <-
                entry
                :: List.filter
                     (fun existing ->
                       not
                         (same_identity existing ~base_path
                            ~keeper_name:entry.remembered_keeper_name
                            ~tool_name:entry.remembered_tool_name
                            ~scope:entry.remembered_scope
                            ~args_fingerprint:entry.remembered_args_fingerprint))
                     t.remembered;
              Remembered { tool_name = ask.expired_tool_name }))

let take_here t ~now ~base_path ~keeper_name
      ({ scope; slack_registration; tool_name; args } : Keeper_tool_question.call)
  =
  let scope_tag = ask_scope_of_inputs ~scope ~slack_registration in
  let args_fingerprint = fingerprint_of ?scope ~slack_registration args in
  with_store t (fun () ->
      (* A stale entry is reaped before the lookup, so an aged memory reads
         as no memory and the call is asked about again. *)
      reap_locked t ~now;
      match
        if Option.is_some t.journal_error then None else List.find_opt
          (fun entry ->
            same_identity entry ~base_path ~keeper_name ~tool_name
              ~scope:scope_tag ~args_fingerprint)
          t.remembered
      with
      | None -> None
      | Some entry -> (
          let consume_id = Random_id.uuid_v7 () in
          let scope_name = ask_scope_to_string scope_tag in
          (* Consume-before-return (design D2, reviewer boundary 2): the
             decision is durably spent before it reaches the caller. If the
             append fails, nothing changes in memory — the restart
             re-offers this decision instead of silently dropping it, and
             the call is asked about live. *)
          match
            append_record_locked t
              [ ("op", `String (journal_op_to_string Consume))
              ; ("consume_id", `String consume_id)
              ; ("base_path", `String base_path)
              ; ("keeper", `String keeper_name)
              ; ("tool", `String entry.remembered_tool_name)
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
                base_path keeper_name entry.remembered_tool_name
                (Registry.decision_to_string entry.remembered_decision)
                entry.remembered_decision_actor;
              t.remembered <-
                List.filter
                  (fun existing ->
                    not
                      (same_identity existing ~base_path ~keeper_name
                         ~tool_name ~scope:scope_tag ~args_fingerprint))
                  t.remembered;
              (* Record delivery intent before returning. This is not external
                 effect completion. If this append fails the decision still
                 returns, so the exact consume remains outcome-unknown. *)
              (match
                 append_record_locked t
                   [ ("op", `String (journal_op_to_string Deliver))
                   ; ("consume_id", `String consume_id)
                   ; ("base_path", `String base_path)
                   ; ("keeper", `String keeper_name)
                   ; ("tool", `String entry.remembered_tool_name)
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

let take_reviewed t ?scope ?(now = Unix.gettimeofday ()) ?slack_registration ~base_path ~keeper_name ~tool_name
    ~args () =
  let call : Keeper_tool_question.call = { scope; slack_registration; tool_name; args } in
  match t.elsewhere with
  | Some elsewhere -> elsewhere.take call
  | None -> take_here t ~now ~base_path ~keeper_name call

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
        match append_record_locked t
          ["op", `String (journal_op_to_string Ack_uncertain); "consume_id", `String consume_id;
           "base_path", `String base_path; "keeper", `String keeper_name;
           "tool", `String attempt.tool_name; "scope", `String (ask_scope_to_string scope);
           "fingerprint", `String attempt.args_fingerprint;
           "at", `Float now] with
        | Error () -> Ack_not_journaled
        | Ok () ->
            t.uncertain <- List.filter (fun tracked -> not (matches tracked)) t.uncertain;
            Acked)
