(* The text of a reading question (RFC librarian-call-only-proposes §6.1).
   The same inputs give the same bytes, with the two halves on the line after
   the prompt and on the last line. A change to Memory alone moves the front
   half and leaves the back half. A range whose items are all missing makes
   no question and keeps what is missing for the commit line. *)

open Alcotest
module Question = Masc.Librarian_question
module Question_id = Masc.Librarian_question_id
module Read_result = Masc.Librarian_read_result
module Read_unit = Masc.Librarian_read_unit
module Missing = Masc.Librarian_unit
module Log = Masc.Librarian_log
module Lane = Masc.Librarian_memory_lane
module Current = Masc.Keeper_memory_os_current_types
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Digest = Agent_core.Checkpoint_objects
module Agent = Agent_core.Types

let lane : Lane.question_side =
  { prompt = "Read the units and answer with one JSON document."
  ; answer_schemas =
      { range = `Assoc [ "type", `String "object"; "title", `String "range" ]
      ; item_alone = `Assoc [ "type", `String "object"; "title", `String "item_alone" ]
      ; room = `Assoc [ "type", `String "object"; "title", `String "room" ]
      }
  ; max_output_tokens = 4096
  }
;;

let turn_log =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let mark closed_messages : Turn_log.mark =
  { trace = "trace-1"
  ; closed_messages
  ; session = "session-1"
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

let from : Log.line =
  Log.Committed
    { seq = 1
    ; at = 1_763_500_000.0
    ; basis = Digest.digest_of_bytes "before"
    ; after = Digest.digest_of_bytes "after"
    ; revision = 2
    ; cause = Log.Adopt { by = "operator"; observed = Digest.digest_of_bytes "after" }
    ; effects = Masc.Librarian_effects.empty
    ; turn_log
    ; turn_log_offset = 0
    ; covers_through = Log.Before_first
    ; covered = mark 0
    ; working_state = Some "triage the release blockers"
    }
;;

let reach : Read_result.reach =
  { line = 300
  ; within = Log.Whole
  ; covered = mark 3
  ; turn_log_offset = 360
  ; conversation = Goes_on
  }
;;

let authored : Types.origin = { kind = Types.Authored; trace_id = "trace-1" }

let observed claim =
  Types.observed ~claim ~category:Types.Constraint ~now:1_763_510_400.0 ~origin:authored
;;

let memory facts : Current.t =
  { revision = 2
  ; updated_at = 1_763_510_400.0
  ; source = { kind = Current.Librarian; trace_id = "trace-1" }
  ; facts
  ; change = { added = []; removed = []; retained = 0; invalidated = [] }
  }
;;

(* Built again at each call, so equal bytes come from equal values. *)
let facts () =
  let frozen = observed "the release branch is frozen on Fridays" in
  match
    Types.derived
      ~claim:"no deploy goes out on a Friday"
      ~category:Types.Lesson
      ~now:1_763_510_400.0
      ~origin:authored
      ~derivations:[ { rule_id = "rule"; premise_ids = [ Types.memory_id frozen ] } ]
  with
  | Ok derived -> [ frozen; derived ]
  | Error detail -> fail detail
;;

let opened : Read_unit.opened_line =
  Opened_read { runtime = "glm"; task = Turn_log.No_task; stimuli = [] }
;;

let units () : Read_unit.t list =
  [ { line = 120
    ; at = 1_763_600_000.0
    ; kind =
        Read_unit.Turn
          { turn = 40
          ; outcome = Turn_log.Completed
          ; opened
          ; unattributed = []
          ; own =
              [ { index = 0
                ; name = { store = Agent_core; at = 0 }
                ; body = Read_unit.Message (Agent.user_msg "ship the fix before Friday")
                }
              ; { index = 1
                ; name = { store = Agent_core; at = 1 }
                ; body =
                    Read_unit.Message
                      (Agent.make_message
                         ~role:Agent.Assistant
                         [ Agent.ToolUse { id = "call-1"; name = "board_read"; input = `Null } ])
                }
              ; { index = 2
                ; name = { store = Agent_core; at = 2 }
                ; body =
                    Read_unit.Message
                      (Agent.tool_result_msg ~tool_use_id:"call-1" ~content:"two posts" ())
                }
              ]
          }
    ; missing = []
    }
  ; { line = 300
    ; at = 1_763_600_060.0
    ; kind = Read_unit.Reset { cause = Turn_log.Cleared; items = [] }
    ; missing = []
    }
  ]
;;

let made ?world_index ~shows units =
  match
    Question.make ?world_index ~lane ~from ~shows ~reach ~trace:"trace-1" ~offered:{ units = 1; head_items = 3 }
      units
  with
  | Question.Made { question; text; schema = (_ : Yojson.Safe.t) } -> question, text
  | Question.Nothing_readable _ -> fail "a range with items made no question"
;;

let ask held units = made ~shows:(With_memory { memory = memory held; promoted = Some [] }) units

let first_unit text =
  let prefix = "units: " in
  let line = List.find (String.starts_with ~prefix) (String.split_on_char '\n' text) in
  String.sub line (String.length prefix) (String.length line - String.length prefix)
  |> Yojson.Safe.from_string |> Yojson.Safe.Util.index 0
;;

let first_reset_item unit =
  let open Yojson.Safe.Util in
  let _, text = ask [] [ unit ] in
  first_unit text |> member "items" |> index 0
;;

let earlier_speech_keeps_its_record_time () =
  let module Answer = Masc.Librarian_answer in
  let module Fragments = Masc.Keeper_turn_fragments in
  let open Yojson.Safe.Util in
  let closed_at = 1_763_600_000. in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:7 in
  let report = "Today it is a draft. Apply the new rule only after approval." in
  let prepare ts =
    let chat =
      Masc.Keeper_chat_store_row_codec.encode_line ~role:User ~content:report ~ts
        ~message_id:"earlier" ()
      |> Masc.Keeper_chat_store_line_decode.parse_line_decoded ~file_path:"test"
    in
    let history : Fragments.line =
      Fragment (Message { turn_ref; recorded_at = 201.75; source = None; message = Agent.user_msg report })
    in
    let tool : Fragments.line =
      Fragment (Tool_observation
        { turn_ref; recorded_at = 202.
        ; observation = { tool_name = "read"; outcome = Succeeded; command_result = None } })
    in
    let unit : Read_unit.t =
      { line = 120; at = closed_at; missing = []
      ; kind = Turn
          { turn = 40; outcome = Turn_log.Completed; opened
          ; unattributed = [ { index = 0; name = { store = Chat; at = 0 }; body = Chat_row chat } ]
          ; own =
              [ { index = 1; name = { store = History; at = 0 }; body = Fragment { file = Main; line = history } }
              ; { index = 2; name = { store = Internal; at = 0 }; body = Fragment { file = Internal; line = tool } }
              ]
          }
      }
    in
    ask [] [ unit ]
  in
  let earlier, text = prepare 2. in
  let unit = first_unit text in
  let clock line = List.assoc "recorded_at" (to_assoc line) in
  let stamp seconds = `String (Masc_domain.iso8601_of_unix_seconds seconds) in
  let chat unit = unit |> member "unattributed" |> index 0 in
  let items = unit |> member "own" in
  check bool "close, chat and history have their own timestamps" true
    (member "closed_at" unit = stamp closed_at && clock (chat unit) = stamp 2.
     && clock (index 0 items) = stamp 201.75);
  check bool "tool receipt does not date the report" false
    (List.mem_assoc "recorded_at" (to_assoc (index 1 items)));
  let changed, _ = prepare 99. in
  let answer = Answer.to_json { question = earlier.id; ops = []; working_state = Keep } in
  check bool "changing only the report time invalidates a stale answer" true
    (Answer.of_json ~asked:changed.id answer = Error Answer.Echo_mismatch);
  let _, historical = prepare 1e18 in
  check bool "no fallback to a later unit time" true
    (clock (chat (first_unit historical)) = `Null);
  let _, unclocked = ask [] (units ()) in
  check bool "an Agent-Core message has no independent clock" false
    (first_unit unclocked |> member "own" |> index 0 |> to_assoc |> List.mem_assoc "recorded_at")
;;

let command_evidence_is_bound_to_the_question () =
  let module Command = Masc.Keeper_command_result in
  let module Fragments = Masc.Keeper_turn_fragments in
  let module Answer = Masc.Librarian_answer in
  let open Yojson.Safe.Util in
  let prepare fields expected =
    let row =
      `Assoc ([ "ts_unix", `Float 2.; "turn_ref", `String "trace-1#7"
              ; "kind", `String "tool_observation"; "tool_name", `String "tool_execute"
              ; "outcome", `String "ok" ] @ fields)
    in
    let line =
      match Fragments.decode_line (Yojson.Safe.to_string row) with
      | Ok line -> line
      | Error error -> fail (Fragments.read_error_to_string error)
    in
    let unit : Read_unit.t =
      { line = 120; at = 3.; missing = []
      ; kind = Turn
          { turn = 40; outcome = Turn_log.Completed; opened; unattributed = []
          ; own = [ { index = 0; name = { store = Internal; at = 0 }
                    ; body = Fragment { file = Internal; line } } ] } }
    in
    let question, text = ask [] [ unit ] in
    let observed = first_unit text |> member "own" |> index 0 in
    check string "call outcome stays separate" "succeeded" (member "outcome" observed |> to_string);
    check bool "the question carries only the decoded command fact" true
      (member Command.key observed |> Yojson.Safe.equal (Command.to_json expected));
    question
  in
  let observed result = prepare [ Command.evidence_field result ] result in
  let exited = observed (Process (Unix.WEXITED 124)) in
  let expired = observed (Timed_out (Named_by_caller 2.5)) in
  let answer = Answer.to_json { question = exited.id; ops = []; working_state = Keep } in
  check bool "a timeout cannot reuse the answer for an exit with code 124" true
    (Answer.of_json ~asked:expired.id answer = Error Answer.Echo_mismatch);
  ignore (prepare [] Command.Unknown);
  let damaged = `Assoc [ "kind", `String "started"; "request_id", `String "private payload" ] in
  ignore (prepare [ Command.key, damaged ] Command.Unknown)
;;

let post_receipt_is_bound_to_the_outbound_row () =
  let module Codec = Masc.Keeper_chat_store_row_codec in
  let module Decode = Masc.Keeper_chat_store_line_decode in
  let surface =
    Masc.Surface_ref.Slack
      { team_id = Some "T1"; channel_id = "C1"; channel_name = None; thread_ts = Some "1.0" }
  in
  let open Yojson.Safe.Util in
  let receipt ?surface ?external_message_id role =
    let line =
      Codec.encode_line ~role ~content:"posted_message: done" ~ts:2. ~message_id:"local-row"
        ?surface ?external_message_id ()
      |> Decode.parse_line_decoded ~file_path:"test"
    in
    let item : Read_unit.item =
      { index = 0; name = { store = Chat; at = 0 }; body = Chat_row line }
    in
    let observed =
      first_reset_item
        { line = 10; at = 3.; kind = Reset { cause = Turn_log.Recovered; items = [ item ] }
        ; missing = [] }
    in
    check string "the chat row was readable" (Masc.Keeper_chat_store.Role.to_label role)
      (observed |> member "role" |> to_string);
    member "posted_message" observed
  in
  let external_message_id = "1.1" in
  let posted = receipt ~surface ~external_message_id Assistant in
  check string "the post's id, not the local row or the parent" external_message_id
    (posted |> member "external_message_id" |> to_string);
  check bool "the post's workspace, channel and thread" true
    (posted |> member "surface" |> Yojson.Safe.equal (Masc.Surface_ref.to_json surface));
  List.iter
    (fun value -> check bool "no outbound receipt" true (Yojson.Safe.equal `Null value))
    [ receipt ~surface Assistant
    ; receipt ~external_message_id Assistant
    ; receipt ~surface ~external_message_id User
    ; receipt ~surface:Masc.Surface_ref.Agent ~external_message_id Assistant
    ]
;;

let external_person_observation_keeps_its_scope () =
  let module Attention = Masc.Keeper_external_attention in
  let account_id = "900000000000000001" in
  let account_ref = Option.get (Masc.Connector_account_ref.discord_user account_id) in
  let guild_id = "910000000000000001" in
  let thread_id = "920000000000000001" in
  let parent_channel_id = "920000000000000002" in
  let message_id = "930000000000000001" in
  let surface =
    Masc.Surface_ref.Discord
      { guild_id = Some guild_id
      ; channel_id = thread_id
      ; channel_name = Some "Thread title"
      ; parent_channel_id = Some parent_channel_id
      ; thread_id = Some thread_id
      }
  in
  let item : Masc.Keeper_external_attention.item =
    { event_id = "event"
    ; dedupe_key = "dedupe"
    ; keeper_name = "luna"
    ; conversation = { conversation_id = "discord:guild:channel:thread"; surface }
    ; external_message = Some { surface; message_id; reply_to_message_id = None }
    ; source_label = "discord"
    ; actor =
        { actor_id = Some account_id
        ; display_name = Some "Nickname"
        ; authority = External
        ; account = Some (Attention.Account_of_original_message account_ref)
        }
    ; urgency = Mention
    ; content_preview = "I prefer summaries in Korean."
    ; content_ref = None
    ; received_at = 1_763_600_000.0
    ; metadata = []
    ; attachments = None
    }
  in
  let unit (item : Attention.item) : Read_unit.t =
    { line = 120
    ; at = item.received_at +. 86_400.
    ; kind = Reset { cause = Turn_log.Cleared; items =
        [ { index = 0; name = { store = External; at = 0 }; body = External_row item } ]
      }
    ; missing = []
    }
  in
  let open Yojson.Safe.Util in
  let observation item = first_reset_item (unit item) in
  let current = observation item in
  check string "external row keeps its own admission time"
    (Masc_domain.iso8601_of_unix_seconds item.received_at)
    (current |> member "recorded_at" |> to_string);
  check string "actor id" account_id
    (current |> member "actor" |> member "id" |> to_string);
  let account = current |> member "actor" |> member "account" in
  check string "account kind" "discord_user" (account |> member "kind" |> to_string);
  check int "account version" 1 (account |> member "version" |> to_int);
  check string "account user id" account_id (account |> member "user_id" |> to_string);
  check string "observed name" "Nickname"
    (current |> member "actor" |> member "name" |> to_string);
  check string "message id" message_id
    (current |> member "external_message_id" |> to_string);
  check string "conversation id" "discord:guild:channel:thread"
    (current |> member "conversation_id" |> to_string);
  check bool "complete connector coordinates" true
    (current |> member "surface" |> Yojson.Safe.equal (Masc.Surface_ref.to_json surface));
  let scope = current |> member "account_scope" in
  check string "scope uses the thread destination" thread_id
    (scope |> member "channel_id" |> to_string);
  check string "scope retains the observed guild" guild_id (scope |> member "guild_id" |> to_string);
  check bool "scope excludes display and parent metadata" true
    (scope |> to_assoc |> List.map fst |> List.sort String.compare = [ "channel_id"; "guild_id"; "kind" ]);
  let older = { item with actor = { item.actor with
    account = Some (Attention.Account_without_original_proof account_ref) } } in
  let older_actor = observation older |> member "actor" in
  check string "older observation still shows the actor" account_id
    (older_actor |> member "id" |> to_string);
  check bool "older observation supplies no account proof" false
    (List.mem_assoc "account" (to_assoc older_actor));
  let invalid_origin = { item with external_message =
      Some { surface; message_id = "not-a-snowflake"; reply_to_message_id = None } } in
  let incomplete = observation invalid_origin in
  check bool "invalid source address supplies no scoped evidence" false
    (List.mem_assoc "account_scope" (to_assoc incomplete));
  check string "invalid source address still shows the actor" account_id
    (incomplete |> member "actor" |> member "id" |> to_string);
  let module Answer = Masc.Librarian_answer in
  let module Plan = Masc.Librarian_plan in
  let other_id = "900000000000000002" in
  let other_account = Option.get (Masc.Connector_account_ref.discord_user other_id) in
  let other_message_id = "930000000000000002" in
  let other =
    { item with
      actor = { item.actor with actor_id = Some other_id;
                                account = Some (Attention.Account_of_original_message other_account) }
    ; external_message = Some { surface; message_id = other_message_id; reply_to_message_id = None }
    }
  in
  let row index item : Read_unit.item =
    { index; name = { store = External; at = index }; body = External_row item }
  in
  let held = observed "available status" in
  let question, _ =
    ask [ held ] [ { (unit item) with
                kind = Reset { cause = Turn_log.Cleared; items = [ row 0 older; row 1 item; row 2 other ] }
              }
           ; { (unit older) with line = 240 } ]
  in
  let consent_claim =
    "prefers Korean summaries here " ^ "sk" ^ "-ant-api03-" ^ "SECRETTOKEN1234567890ABCDEFGH"
  in
  let select item_index : Answer.op =
    Remember_personal { unit_name = "u1"; item_index; claim = consent_claim; category = Preference }
  in
  let answer : Answer.t =
    { question = question.id
    ; working_state = Set consent_claim
    ; ops =
        List.map select [ 0; 1; 2; 3 ]
        @ [ Add { claim = consent_claim; category = Preference;
                  basis = Observed Transcript; from_units = [ "u1" ] }
          ; Add { claim = consent_claim; category = Preference;
                  basis = Observed Transcript; from_units = [ "u2" ] } ]
    }
  in
  let parsed =
    match Answer.of_json ~asked:question.id (Answer.to_json answer) with
    | Ok parsed -> parsed
    | Error _ -> fail "the personal proposal did not round trip"
  in
  let plan =
    Plan.of_answer ~keeper:"keeper-a" ~shown:(Read question.shown)
      ~personal_sources:question.personal_sources
      ~facts:[] ~removed_since:[] ~at:item.received_at ~trace_id:"trace-1" parsed
  in
  check int "both attested items write distinct facts" 2 (List.length plan.facts);
  check bool "unattested, unshown and unscoped proposals are refused" true
    (List.map (fun (op, why, _) -> op, why) plan.effects.not_applied =
       [ 0, Masc.Librarian_effects.Source_outside_question
       ; 3, Masc.Librarian_effects.Source_outside_question
       ; 4, Masc.Librarian_effects.Source_reserved_for_personal_memory
       ; 5, Masc.Librarian_effects.Source_reserved_for_personal_memory ]);
  check bool "private storage also redacts the claimed secret" true
    (List.for_all (fun (fact : Types.fact) -> fact.claim <> consent_claim) plan.facts);
  check bool "refusal bodies and working state do not copy the personal claim" true
    (plan.working_state = Kept
     && List.for_all (fun (_, _, fact) -> Option.is_none fact) plan.effects.not_applied);
  let withdrawn =
    Plan.of_answer ~keeper:"keeper-a" ~shown:(Read question.shown)
      ~personal_sources:question.personal_sources
      ~facts:[] ~removed_since:(List.map (fun fact -> Types.memory_id fact, 17) plan.facts)
      ~at:item.received_at ~trace_id:"trace-1" parsed
  in
  check int "withdrawn personal claims cannot return as ordinary facts" 0
    (List.length withdrawn.facts);
  check bool "the refused personal proposal still reserves its source" true
    (withdrawn.working_state = Kept
     && List.for_all (fun (_, _, fact) -> Option.is_none fact) withdrawn.effects.not_applied
     && List.map (fun (n, why, _) -> n, why) withdrawn.effects.not_applied =
       [ 0, Masc.Librarian_effects.Source_outside_question
       ; 1, Removed_during_flight { seq = 17 }
       ; 2, Removed_during_flight { seq = 17 }
       ; 3, Source_outside_question
       ; 4, Source_reserved_for_personal_memory
       ; 5, Source_reserved_for_personal_memory ]);
  let first = List.hd plan.facts in
  let ordinary claim unit_name : Answer.op =
    Add { claim; category = Preference; basis = Observed Transcript; from_units = [ unit_name ] }
  in
  let mixed =
    { parsed with
      ops = [ ordinary first.claim "u2"; ordinary "same offset" "u1"
            ; ordinary "independent" "u2"; select 1; select 2 ] }
  in
  let one =
    Plan.of_answer ~keeper:"keeper-a" ~shown:(Read question.shown)
      ~personal_sources:question.personal_sources
      ~facts:[] ~removed_since:[ Types.memory_id first, 17 ]
      ~at:item.received_at ~trace_id:"trace-1" mixed
  in
  check bool "offset and redacted alias are held even for earlier ordinary ops" true
    (List.map (fun (n, why, _) -> n, why) one.effects.not_applied =
       [ 0, Masc.Librarian_effects.Source_reserved_for_personal_memory
       ; 1, Source_reserved_for_personal_memory
       ; 3, Removed_during_flight { seq = 17 } ]);
  check (list string) "a separate observation and the other account are independent"
    (List.sort String.compare
       [ Types.memory_id_of_claim "independent"; Types.memory_id (List.nth plan.facts 1) ])
    (List.map Types.memory_id one.facts |> List.sort String.compare);
  let seen name : Answer.op = Seen { ref_ = "m1"; from_units = [ name ] } in
  let confirmed =
    Plan.of_answer ~keeper:"keeper-a" ~shown:(Read question.shown)
      ~personal_sources:question.personal_sources
      ~facts:[ held ] ~removed_since:[ Types.memory_id first, 17 ]
      ~at:item.received_at ~trace_id:"trace-1"
      { parsed with ops = [ seen "u1"; seen "u2"; select 1; seen "u9" ] }
  in
  check (list string) "only the independent citation spends the name"
    [ Types.memory_id held ] confirmed.effects.touched;
  check bool "the reserved citation does not spend a name before a valid one" true
    (List.map (fun (n, why, _) -> n, why) confirmed.effects.not_applied =
       [ 0, Masc.Librarian_effects.Source_reserved_for_personal_memory
       ; 2, Removed_during_flight { seq = 17 }
       ; 3, Ref_used_twice ]);
  check (list (pair string (list int))) "the credited unit is u2 alone"
    [ Types.memory_id held, [ 240 ] ] confirmed.effects.sources;
  let promote n : Answer.op =
    Promote_to_world
      { refs = [ "m1" ]; replaces = []; claim = string_of_int n; scope = "workspace"
      ; category = Preference; facets = [] }
  in
  let test_promotions =
    Plan.of_answer ~keeper:"keeper-a" ~shown:(Read question.shown)
      ~personal_sources:question.personal_sources
      ~facts:[ held ] ~removed_since:[ Types.memory_id first, 17 ]
      ~at:item.received_at ~trace_id:"trace-1"
      { parsed with ops = List.init 5 promote @ [ select 1 ] }
  in
  check bool "reserved promotions spend no capacity" true
    (List.is_empty test_promotions.effects.promotions
     && List.map (fun (_, why, _) -> why) test_promotions.effects.not_applied =
          List.init 5 (fun _ -> Masc.Librarian_effects.Source_reserved_for_personal_memory)
          @ [ Removed_during_flight { seq = 17 } ]);
  let evidence_for source =
    let scope = Option.get (Attention.original_message_scope source) in
    match List.filter (Types.in_personal_scope scope) plan.facts with
    | [ { basis = Observed (Personal evidence); _ } ] -> evidence.message_ids
    | _ -> fail "expected one fact scoped to the selected author"
  in
  check (list string) "first account cites its own message" [ message_id ] (evidence_for item);
  check (list string) "same nickname cites a different message" [ other_message_id ] (evidence_for other)
;;

let unavailable_times_do_not_drop_the_question () =
  let fact = { (observed "Monday") with first_seen = 1e18; last_seen = 201.75 } in
  let old_units = List.map (fun (unit : Read_unit.t) -> { unit with at = 1e18 }) (units ()) in
  let question, text = ask [fact] old_units in
  let label prefix =
    let line = List.find (String.starts_with ~prefix) (String.split_on_char '\n' text) in
    String.sub line (String.length prefix) (String.length line - String.length prefix)
    |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_list
  in
  let row = List.hd (label "memory: ") |> Yojson.Safe.Util.to_assoc in
  check bool "unavailable insertion" true (List.assoc "first_seen" row = `Null);
  check bool "valid observation" true
    (List.assoc "last_seen" row = `String (Masc_domain.iso8601_of_unix_seconds 201.75));
  let sent = label "units: " in
  check int "all units" (List.length old_units) (List.length sent);
  List.iter (fun unit ->
     check bool "unavailable close" true
       (List.assoc "closed_at" (Yojson.Safe.Util.to_assoc unit) = `Null)) sent;
  let again, _ = ask [fact] old_units in
  check bool "repeatable question" true (Question_id.equal question.id again.id)
;;

let same_inputs_same_bytes () =
  let question, text = ask (facts ()) (units ()) in
  let again, text_again = ask (facts ()) (units ()) in
  check string "the text" text text_again;
  check bool "the id" true (Question_id.equal question.id again.id);
  let lines = String.split_on_char '\n' text in
  check string "the line after the prompt" ("question: " ^ question.id.front) (List.nth lines 1);
  check
    string
    "the last line"
    ("question-end: " ^ question.id.back)
    (List.nth lines (List.length lines - 2))
;;

let memory_alone_moves_the_front_half () =
  let question, text = ask (facts ()) (units ()) in
  let revised, revised_text =
    ask [ observed "the release branch is frozen on Fridays and Saturdays" ] (units ())
  in
  check bool "the text changed" false (String.equal text revised_text);
  check bool "the front half changed" false (String.equal question.id.front revised.id.front);
  check string "the back half" question.id.back revised.id.back
;;

let with_missing_head items =
  let slice : Turn_log.slice = { bundle = Digest.digest_of_bytes "bundle"; skip = 0; take = 2 } in
  let lost_chat = Missing.Chat_bytes { from = 10; until = 90 } in
  let rows : Read_unit.t list =
    [ { line = 120
      ; at = 1_763_600_000.0
      ; kind =
          Read_unit.Turn
            { turn = 40; outcome = Turn_log.Completed; opened; unattributed = []; own = [] }
      ; missing = [ Missing.Bundle slice ]
      }
    ; { line = 300
      ; at = 1_763_600_060.0
      ; kind = Read_unit.Reset { cause = Turn_log.Cleared; items }
      ; missing = [ lost_chat ]
      }
    ]
  in
  let missing : Missing.missing_at list =
    [ { line = 120; parts = [ Missing.Bundle slice ] }; { line = 300; parts = [ lost_chat ] } ]
  in
  let offered : Masc.Librarian_width.offered = { units = 2; head_items = 0 } in
  let result =
    Question.make ~lane ~from ~shows:(With_memory { memory = memory (facts ()); promoted = Some [] }) ~reach ~trace:"trace-1"
      ~offered rows
  in
  offered, missing, result
;;

let all_missing_asks_nothing () =
  match with_missing_head [] with
  | _, _, Question.Made _ -> fail "a range with no item made a question"
  | _, expected, Question.Nothing_readable { reach = through; missing } ->
    check bool "the reader's reach" true (through = reach);
    check bool "each unit's missing parts" true (missing = expected)
;;

let readable_after_missing_head () =
  let later : Read_unit.item =
    { index = 0; name = { store = Agent_core; at = 2 }
    ; body = Read_unit.Message (Agent.user_msg "still readable") }
  in
  match with_missing_head [ later ] with
  | _, _, Question.Nothing_readable _ -> fail "a missing head hid the later message"
  | offered, expected, Question.Made { question; _ } ->
    check bool "same offer" true (question.offered = offered);
    check bool "same reach" true (question.reach = reach);
    check bool "all missing parts survive" true (question.missing = expected);
    (match question.shown with
     | Range { units; _ } ->
       check (list (pair string int)) "the missing head keeps its position"
         [ "u1", 120; "u2", 300 ] units
     | Item_alone _ -> fail "expected both units in a range")
;;

(* A turn with no item and no missing part, and all that woke it. *)
let turn_without_items ~outcome line : Read_unit.t =
  let opened : Read_unit.opened_line =
    Opened_read
      { runtime = "glm"
      ; task = Turn_log.No_task
      ; stimuli =
          List.init 32 (fun n -> Turn_log.Tool_result { receipt = Printf.sprintf "receipt-%d" n })
      }
  in
  { line
  ; at = 1_763_600_000.0
  ; kind = Read_unit.Turn { turn = line - 10; outcome; opened; unattributed = []; own = [] }
  ; missing = []
  }
;;

let shown_units (question : Read_result.question) =
  match question.shown with
  | Range { units; _ } | Item_alone { units } -> units
;;

(* The width narrows by the units that hold items (§7.6), so a run of turns
   that hold nothing must not add to the question at any width: the text is
   the one without them. *)
let turns_that_say_nothing_are_not_shown () =
  let without, text_without = ask (facts ()) (units ()) in
  List.iter
    (fun outcome ->
       let empty = turn_without_items ~outcome in
       let question, text =
         ask (facts ()) ((empty 20 :: empty 60 :: units ()) @ [ empty 340 ])
       in
       check string "the text is the one without them" text_without text;
       check string "the back half is the same" without.id.back question.id.back;
       check (list (pair string int)) "the units shown are named in order"
         [ "u1", 120; "u2", 300 ] (shown_units question))
    [ Turn_log.Completed; Errored; Cancelled; Close_missing; Process_exited; Rolled_over ]
;;

(* §5.2: after a failed save the next turn's items hold this turn's
   messages, and only this turn's line says so. *)
let a_turn_whose_save_failed_is_shown () =
  List.iter
    (fun outcome ->
       let question, (_ : string) =
         ask (facts ()) (turn_without_items ~outcome 20 :: units ())
       in
       check (list (pair string int)) "it is named before the next turn"
         [ "u1", 20; "u2", 120; "u3", 300 ] (shown_units question))
    [ Turn_log.Save_failed; Stale_save ]
;;

(* §5.6: past a history clear the units are of another conversation than the
   working state the tail holds, so the question shows none of it. *)
let a_cleared_conversation_is_not_shown () =
  let working_state_line ?(from = from) conversation =
    match
      Question.make ~lane ~from ~shows:(With_memory { memory = memory (facts ()); promoted = Some [] })
        ~reach:{ reach with conversation } ~trace:"trace-1"
        ~offered:{ units = 1; head_items = 3 } (units ())
    with
    | Made { text; question = (_ : Read_result.question); schema = (_ : Yojson.Safe.t) } ->
      List.find (String.starts_with ~prefix:"working_state:") (String.split_on_char '\n' text)
    | Nothing_readable _ -> fail "the units hold items"
  in
  let held = {|working_state: "triage the release blockers"|} in
  let cleared =
    match from with
    | Committed c -> Log.Committed { c with working_state = Some "" }
    | Started _ -> fail "fixture needs a commit"
  in
  check string "a cleared summary is absent just as after reset"
    (working_state_line Starts_over) (working_state_line ~from:cleared Goes_on);
  check string "the same conversation" held (working_state_line Goes_on);
  check string "after a clear" "working_state: null" (working_state_line Starts_over);
  check string "up to a clear" held (working_state_line Ended)
;;

let world_index ?(scope = Masc.World_memory_types.Shared "workspace") claims =
  let module W = Masc.World_memory_types in
  let canonical i claim : W.world_fact =
    { fact_id = W.fact_id_of_claim ~scope ~claim
    ; claim; category = Fact; facets = []; scope
    ; provenance = Proposed_by { keeper_id = "writer"; source_fact_ids = [ "original" ]; board_threads = [] }
    ; lifecycle = Canonical; revision = 1; created_seq = i + 1; updated_seq = i + 1
    }
  in
  Masc.World_memory_snapshot.visible ~reads_keeper:(Fun.const true)
    ~facts:(List.mapi canonical claims) ~entries:[]
  |> Masc.World_memory_librarian_index.of_visible |> Option.get
;;

let world_preview_bounds_and_identity () =
  let module Answer = Masc.Librarian_answer in
  let module Index = Masc.World_memory_librarian_index in
  let answer (question : Read_result.question) =
    Answer.to_json { question = question.id; ops = []; working_state = Keep }
  in
  let older = "Older " ^ String.make 1_750 'a' in
  let latest = "최신 " ^ String.make 1_100 '"' in
  let small = world_index [ older ] and changed = world_index [ older; latest ] in
  let shows = Question.With_memory { memory = memory (facts ()); promoted = Some [] } in
  let before, _ = made ~world_index:small ~shows (units ()) in
  let after, text = made ~world_index:changed ~shows (units ()) in
  let prefix = "world_index: " in
  let preview text =
    let line = List.find (String.starts_with ~prefix) (String.split_on_char '\n' text) in
    check bool "the line fits with JSON escaping and its final newline" true
      (String.length line + 1 <= Index.max_bytes);
    String.sub line (String.length prefix) (String.length line - String.length prefix)
    |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_string
  in
  let decoded = preview text in
  check bool "the last complete row survives without the earlier one" true
    (String_util.contains_substring decoded latest
     && not (String_util.contains_substring decoded older));
  let huge = String.make Masc.World_memory_types.max_claim_bytes '"' in
  let _, whole = made ~world_index:(world_index [ huge ]) ~shows (units ()) in
  let omitted = preview whole in
  check bool "when no row fits, the omission is explicit and no partial claim escapes" true
    (not (String.contains omitted '"')
     && String_util.contains_substring omitted "(+1 ");
  check bool "a reply for the earlier World view is rejected" true
    (Answer.of_json ~asked:after.id (answer before) = Error Answer.Echo_mismatch);
  let other = world_index ~scope:(Masc.World_memory_types.Shared "release") [ older ] in
  let other_scope, _ = made ~world_index:other ~shows (units ()) in
  check bool "identical claims from a different scope cannot reuse an answer" true
    (Answer.of_json ~asked:other_scope.id (answer before) = Error Answer.Echo_mismatch);
  let alone, _ = made ~shows:Item_alone (units ()) in
  let isolated, _ = made ~world_index:changed ~shows:Item_alone (units ()) in
  check bool "World updates cannot invalidate an isolated item's reply" true
    (Option.is_none isolated.shown_memory && Result.is_ok (Answer.of_json ~asked:isolated.id (answer alone)))
;;

(* §7.4: the item alone shows neither Memory nor the working state, so its
   id is the same under every Memory version. *)
let the_item_alone_shows_no_memory () =
  let alone, text = made ~shows:Item_alone (units ()) in
  let lines = String.split_on_char '\n' text in
  let labelled label = List.exists (String.starts_with ~prefix:label) lines in
  check bool "no memory line" false (labelled "memory:");
  check bool "no working state line" false (labelled "working_state:");
  check bool "the units line" true (labelled "units:");
  check bool "no fact is named" true
    (match alone.shown with
     | Item_alone _ -> true
     | Range _ -> false);
  let with_memory, (_ : string) = ask (facts ()) (units ()) in
  check bool "the front half is not the one with Memory" false
    (String.equal alone.id.front with_memory.id.front);
  check string "the back half is the units' either way" with_memory.id.back alone.id.back
;;

(* §7.4 「자리 내기」: Memory and the working state, then one sentence where
   the units were. The front half carries the room schema, so the id is not
   the reading question's under the same Memory. *)
let the_room_question_reads_no_unit () =
  let room = Question.make_room ~lane ~from ~memory:(memory (facts ())) ~promoted:(Some []) ~trace:"trace-1" () in
  let lines = String.split_on_char '\n' room.text in
  let labels =
    [ "question: "; "memory: "; "working_state: "; "units: "; "make_room: "; "question-end: " ]
  in
  check (list string) "the lines after the prompt"
    [ "question: "; "memory: "; "working_state: "; "make_room: "; "question-end: " ]
    (List.filter_map
       (fun line -> List.find_opt (fun label -> String.starts_with ~prefix:label line) labels)
       lines);
  check bool "the working state of the line it follows" true
    (List.mem {|working_state: "triage the release blockers"|} lines);
  check (list string) "every fact named" [ "m1"; "m2" ] (List.map fst room.question.memory);
  check string "the trace of the item read alone" "trace-1" room.question.trace;
  check bool "the room schema" true (Yojson.Safe.equal lane.answer_schemas.room room.schema);
  let reading, (_ : string) = ask (facts ()) (units ()) in
  check bool "the front half is not the reading question's" false
    (String.equal reading.id.front room.question.id.front)
;;

let molt_room_question_carries_trigger_and_world_index () =
  let trigger =
    Masc.Librarian_lifecycle.Memory_growth_molt_requested
      { current_bytes = 600_000; threshold_bytes = 524_288 }
  in
  let room =
    Question.make_room
      ~world_index:(world_index [ "sqlite WAL busy_timeout=5000" ])
      ~molt_trigger:trigger
      ~lane
      ~from
      ~memory:(memory (facts ())) ~promoted:(Some [])
      ~trace:"trace-molt"
      ()
  in
  let lines = String.split_on_char '\n' room.text in
  let labels =
    [ "question: "
    ; "memory: "
    ; "working_state: "
    ; "world_index: "
    ; "units: "
    ; "make_room: "
    ; "molt_trigger: "
    ; "question-end: "
    ]
  in
  check (list string) "molt room lines include world_index and molt_trigger in fixed order"
    [ "question: "; "memory: "; "working_state: "; "world_index: "; "molt_trigger: "; "question-end: " ]
    (List.filter_map
       (fun line -> List.find_opt (fun label -> String.starts_with ~prefix:label line) labels)
       lines);
  check bool "molt_trigger JSON matches trigger codec" true
    (List.mem
       ("molt_trigger: " ^ Yojson.Safe.to_string (Masc.Librarian_lifecycle.molt_trigger_to_json trigger))
       lines);
  let contains_sub ~needle haystack =
    let nlen = String.length needle in
    let hlen = String.length haystack in
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    nlen = 0 || loop 0
  in
  check bool "world_index line carries explicit untrusted workspace notes framing" true
    (List.exists
       (fun line ->
          String.starts_with ~prefix:"world_index: " line
          && contains_sub ~needle:"[UNTRUSTED WORKSPACE NOTES" line)
       lines);
  let plain_room =
    Question.make_room ~lane ~from ~memory:(memory (facts ())) ~promoted:(Some []) ~trace:"trace-molt" ()
  in
  check bool "world_index changes front half" false
    (String.equal plain_room.question.id.front room.question.id.front);
  check bool "molt_trigger changes back half" false
    (String.equal plain_room.question.id.back room.question.id.back);
  (* Per-category chunked room question filters memory facts while preserving canonical IDs *)
  let all_facts = facts () in
  let cat_room =
    Question.make_room
      ~molt_trigger:trigger
      ~category_filter:Types.Constraint
      ~lane
      ~from
      ~memory:(memory all_facts) ~promoted:(Some [])
      ~trace:"trace-molt-cat"
      ()
  in
  let expected_constraint_ids =
    List.filter_map
      (fun (f : Types.fact) ->
         if f.category = Types.Constraint then Some (Types.memory_id f) else None)
      all_facts
  in
  check (list string) "category_filter keeps only matching category canonical IDs"
    expected_constraint_ids
    (List.map snd cat_room.question.memory)
;;

let () =
  run
    "librarian_question"
    [ ( "question"
      , [ test_case "earlier speech and the unit boundary" `Quick earlier_speech_keeps_its_record_time
        ; test_case "legacy dates" `Quick unavailable_times_do_not_drop_the_question
        ; test_case "the same inputs give the same bytes" `Quick same_inputs_same_bytes
        ; test_case "command evidence belongs to the exact question" `Quick
            command_evidence_is_bound_to_the_question
        ; test_case "a post receipt belongs to one outbound message" `Quick
            post_receipt_is_bound_to_the_outbound_row
        ; test_case "an external person's observation keeps its scope" `Quick
            external_person_observation_keeps_its_scope
        ; test_case "a cleared conversation's working state is not shown" `Quick
            a_cleared_conversation_is_not_shown
        ; test_case "the World preview fits and binds the reply" `Quick world_preview_bounds_and_identity
        ; test_case "the item alone shows no Memory" `Quick the_item_alone_shows_no_memory
        ; test_case "the room question reads no unit" `Quick the_room_question_reads_no_unit
        ; test_case
            "the molt room question carries trigger and world index"
            `Quick
            molt_room_question_carries_trigger_and_world_index
        ; test_case
            "a change to Memory alone moves the front half"
            `Quick
            memory_alone_moves_the_front_half
        ; test_case
            "a range whose items are all missing asks nothing"
            `Quick
            all_missing_asks_nothing
        ; test_case "an empty head does not hide a later message" `Quick readable_after_missing_head
        ; test_case
            "turns that hold nothing are not shown"
            `Quick
            turns_that_say_nothing_are_not_shown
        ; test_case
            "a turn whose save failed is shown though it holds no item"
            `Quick
            a_turn_whose_save_failed_is_shown
        ] )
    ]
;;
