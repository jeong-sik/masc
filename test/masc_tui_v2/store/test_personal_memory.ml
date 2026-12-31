(* The personal-Memory view: what the client takes from the two private routes,
   and which states the rows and a retraction may reach. Nothing here pins
   wording or layout. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
module W = Wire_personal_memory
module S = Personal_memory_store

let keeper = "alpha"
let account_id = "900000000000000001"
let claim = "reply to this account in Korean"

let contains ~needle haystack =
  let wanted = String.length needle and length = String.length haystack in
  let rec at index =
    index + wanted <= length
    && (String.equal (String.sub haystack index wanted) needle || at (index + 1))
  in
  at 0

(* ---------- Wire fixtures ---------- *)

let account_json : Yojson.Safe.t =
  `Assoc
    [ ("kind", `String "discord_user")
    ; ("version", `Int 1)
    ; ("user_id", `String account_id)
    ]

let conversation_json : Yojson.Safe.t =
  `Assoc
    [ ("kind", `String "discord")
    ; ("guild_id", `String "g-1")
    ; ("channel_id", `String "c-1")
    ]

let fact_json ?(memory_id = "mem-a") () : Yojson.Safe.t =
  `Assoc
    [ ("memory_id", `String memory_id)
    ; ("account", account_json)
    ; ("account_name", `String "person one")
    ; ("conversation", conversation_json)
    ; ("server_name", `Null)
    ; ("channel_name", `String "general")
    ; ("claim", `String claim)
    ; ("first_seen", `Float 1000.)
    ; ("last_seen", `Int 2000)
    ; ("evidence_message_ids", `List [ `String "msg-1" ])
    ]

let snapshot_json ?(answering = keeper) ?(revision = 7) facts : Yojson.Safe.t =
  `Assoc
    [ ("keeper", `String answering)
    ; ("present", `Bool true)
    ; ("revision", `Int revision)
    ; ("facts", `List facts)
    ]

let fields : Yojson.Safe.t -> (string * Yojson.Safe.t) list = function
  | `Assoc fields -> fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.fail "fixture is not an object"

let set name value json : Yojson.Safe.t =
  `Assoc
    (List.map
       (fun (key, old) ->
         if String.equal key name then (key, value) else (key, old))
       (fields json))

let without name json : Yojson.Safe.t =
  `Assoc (List.remove_assoc name (fields json))

let with_extra json : Yojson.Safe.t =
  `Assoc (fields json @ [ ("surprise", `Null) ])

let within name change json =
  set name (change (List.assoc name (fields json))) json

let decode json = W.decode_inventory ~keeper json

let facts_of = function
  | Ok (W.Snapshot { facts; revision = _ }) -> facts
  | Ok W.No_snapshot -> Alcotest.fail "decoded as no snapshot"
  | Error error -> Alcotest.fail error

let ids facts = List.map (fun (fact : W.fact) -> fact.memory_id) facts

(* ---------- The read ---------- *)

let test_a_snapshot_keeps_the_server_order () =
  let guildless =
    fact_json ~memory_id:"mem-b" ()
    |> set "account_name" `Null
    |> within "conversation" (set "guild_id" `Null)
  in
  let facts =
    facts_of (decode (snapshot_json [ guildless; fact_json () ]))
  in
  Alcotest.(check (list string)) "order" [ "mem-b"; "mem-a" ] (ids facts);
  match facts with
  | [ first; second ] ->
      Alcotest.(check string) "account" account_id first.account_id;
      Alcotest.(check (option string)) "unseen name" None first.account_name;
      Alcotest.(check (option string)) "no guild" None first.guild_id;
      Alcotest.(check (option string)) "guild" (Some "g-1") second.guild_id;
      Alcotest.(check string) "claim" claim second.claim;
      Alcotest.(check (float 0.)) "integer instant" 2000. second.last_seen
  | [] | [ _ ] | _ :: _ :: _ :: _ -> Alcotest.fail "two facts"

let test_no_snapshot_and_no_facts_differ () =
  let absent : Yojson.Safe.t =
    `Assoc [ ("keeper", `String keeper); ("present", `Bool false) ]
  in
  Alcotest.(check bool) "no snapshot" true
    (match decode absent with
     | Ok W.No_snapshot -> true
     | Ok (W.Snapshot _) | Error _ -> false);
  Alcotest.(check bool) "empty snapshot" true
    (match decode (snapshot_json []) with
     | Ok (W.Snapshot { revision = 7; facts = [] }) -> true
     | Ok (W.Snapshot _ | W.No_snapshot) | Error _ -> false)

let test_a_shape_the_client_does_not_know_is_refused () =
  let one change = snapshot_json [ change (fact_json ()) ] in
  List.iter
    (fun (label, json) ->
      Alcotest.(check bool) label true (Result.is_error (decode json)))
    [ ("a fact without its claim", one (without "claim"))
    ; ("a fact without a nullable field", one (without "server_name"))
    ; ("a fact with an unknown field", one with_extra)
    ; ("an account with an unknown field", one (within "account" with_extra))
    ; ( "another kind of account"
      , one (within "account" (set "kind" (`String "slack_user"))) )
    ; ( "another account version"
      , one (within "account" (set "version" (`Int 2))) )
    ; ( "an empty account id"
      , one (within "account" (set "user_id" (`String ""))) )
    ; ( "another kind of conversation"
      , one (within "conversation" (set "kind" (`String "slack"))) )
    ; ( "a conversation without its guild"
      , one (within "conversation" (without "guild_id")) )
    ; ("no evidence", one (set "evidence_message_ids" (`List [])))
    ; ("a claim that is not text", one (set "claim" (`Int 3)))
    ; ("a time that is not a number", one (set "first_seen" (`String "now")))
    ; ( "two rows with one id"
      , snapshot_json [ fact_json (); fact_json () ] )
    ; ("another Keeper's answer", snapshot_json ~answering:"beta" [])
    ; ("a negative revision", snapshot_json ~revision:(-1) [])
    ; ("a snapshot without facts", without "facts" (snapshot_json []))
    ; ( "facts on an absent snapshot"
      , set "present" (`Bool false) (snapshot_json []) )
    ; ("an unknown top-level field", with_extra (snapshot_json []))
    ]

let read ~status body = W.read_of_response ~keeper ~status ~body

let test_a_decode_error_carries_no_row_value () =
  let rows =
    snapshot_json
      [ fact_json ()
        |> set "claim" (`List [ `String claim ])
        |> within "account" (set "user_id" (`Int 900000000000000001))
      ]
  in
  List.iter
    (fun (label, body) ->
      match read ~status:200 body with
      | Error (W.Unreadable_answer detail) ->
          Alcotest.(check bool) (label ^ ": no claim") false
            (contains ~needle:claim detail);
          Alcotest.(check bool) (label ^ ": no account") false
            (contains ~needle:account_id detail)
      | Ok _ | Error (W.Refused _ | W.Http_status _ | W.Unreachable _) ->
          Alcotest.fail (label ^ ": not reported as unreadable"))
    [ ("wrong types", Yojson.Safe.to_string rows)
    ; ("cut off JSON", "{\"claim\": \"" ^ claim)
    ]

let test_a_refused_read_keeps_only_its_status () =
  let body = "{\"read_error\": \"" ^ claim ^ "\"}" in
  let is expected status =
    Alcotest.(check bool) (string_of_int status) true
      (match (read ~status body, expected) with
       | Error (W.Refused W.Not_authenticated), `Not_authenticated -> true
       | Error (W.Refused W.Not_permitted), `Not_permitted -> true
       | Error (W.Refused W.Rate_limited), `Rate_limited -> true
       | Error (W.Http_status seen), `Status -> seen = status
       | (Ok _ | Error _), _ -> false)
  in
  is `Not_authenticated 401;
  is `Not_permitted 403;
  is `Rate_limited 429;
  is `Status 500;
  is `Status 409

let graphql_fact_json ?(memory_id = "mem-a") ?(account_name = `String "person one")
    ?(guild_id = `String "g-1") () : Yojson.Safe.t =
  `Assoc
    [ ("memoryId", `String memory_id)
    ; ( "account"
      , `Assoc
          [ ("kind", `String "discord_user")
          ; ("version", `Int 1)
          ; ("userId", `String account_id)
          ] )
    ; ("accountName", account_name)
    ; ( "conversation"
      , `Assoc
          [ ("kind", `String "discord")
          ; ("guildId", guild_id)
          ; ("channelId", `String "c-1")
          ] )
    ; ("serverName", `Null)
    ; ("channelName", `String "general")
    ; ("claim", `String claim)
    ; ("firstSeen", `Float 1000.)
    ; ("lastSeen", `Float 2000.)
    ; ("evidenceMessageIds", `List [ `String "msg-1" ])
    ]

let read_graphql ~status json =
  W.read_of_graphql_response ~keeper ~status ~body:(Yojson.Safe.to_string json)

let test_graphql_personal_memory_read () =
  Alcotest.(check string) "POST endpoint" "/graphql" W.graphql_path;
  let req_body = W.graphql_query_body ~keeper in
  Alcotest.(check bool) "operation and keeper variable" true
    (let open Yojson.Safe.Util in
     member "operationName" req_body = `String "TuiKeeperPersonalMemoryQuery"
     && member "variables" req_body = `Assoc [ ("keeper", `String keeper) ]);
  let wrap payload =
    `Assoc [ ("data", `Assoc [ ("keeperPersonalMemory", payload) ]) ]
  in
  let absent =
    wrap
      (`Assoc
         [ ("__typename", `String "KeeperPersonalMemoryAbsent")
         ; ("keeper", `String keeper)
         ; ("present", `Bool false)
         ])
  in
  Alcotest.(check bool) "GraphQL absent decodes to No_snapshot" true
    (match read_graphql ~status:200 absent with
     | Ok W.No_snapshot -> true
     | Ok (W.Snapshot _) | Error _ -> false);
  let guildless =
    graphql_fact_json ~memory_id:"mem-b" ~account_name:`Null ~guild_id:`Null ()
  in
  let present ?(answering = keeper) ?(revision = 7) facts =
    wrap
      (`Assoc
         [ ("__typename", `String "KeeperPersonalMemoryPresent")
         ; ("keeper", `String answering)
         ; ("present", `Bool true)
         ; ("revision", `Int revision)
         ; ("facts", `List facts)
         ])
  in
  (match read_graphql ~status:200 (present [ guildless; graphql_fact_json () ]) with
   | Ok (W.Snapshot { revision = 7; facts = [ first; second ] }) ->
       Alcotest.(check (list string)) "server order" [ "mem-b"; "mem-a" ]
         (ids [ first; second ]);
       Alcotest.(check (option string)) "no guild" None first.guild_id;
       Alcotest.(check (option string)) "guild" (Some "g-1") second.guild_id;
       Alcotest.(check string) "claim" claim second.claim
   | Ok (W.Snapshot _) | Ok W.No_snapshot | Error _ ->
       Alcotest.fail "expected two GraphQL personal memory facts");
  let read_err =
    wrap
      (`Assoc
         [ ("__typename", `String "KeeperPersonalMemoryReadError")
         ; ("keeper", `String keeper)
         ; ("readError", `String claim)
         ])
  in
  Alcotest.(check bool) "ReadError maps to Http_status 500 without leaking text" true
    (match read_graphql ~status:200 read_err with
     | Error (W.Http_status 500) -> true
     | Ok _ | Error (W.Refused _ | W.Http_status _ | W.Unreachable _ | W.Unreadable_answer _) ->
         false);
  let forbidden =
    `Assoc
      [ ("data", `Null)
      ; ( "errors"
        , `List
            [ `Assoc
                [ ("message", `String claim)
                ; ("extensions", `Assoc [ ("code", `String "FORBIDDEN") ])
                ]
            ] )
      ]
  in
  Alcotest.(check bool) "GraphQL FORBIDDEN maps to Not_permitted" true
    (match read_graphql ~status:200 forbidden with
     | Error (W.Refused W.Not_permitted) -> true
     | Ok _
     | Error
         ( W.Refused (W.Not_authenticated | W.Rate_limited)
         | W.Http_status _
         | W.Unreachable _
         | W.Unreadable_answer _ ) ->
         false);
  let is_refusal status expected =
    read_graphql ~status absent = Error (W.Refused expected)
  in
  Alcotest.(check bool) "HTTP 401/403/429 keep refusal codes" true
    (is_refusal 401 W.Not_authenticated
     && is_refusal 403 W.Not_permitted
     && is_refusal 429 W.Rate_limited);
  let bad_payloads =
    [ ( "GraphQL non-forbidden error"
      , Yojson.Safe.to_string
          (`Assoc
             [ ("data", `Null)
             ; ("errors", `List [ `Assoc [ ("message", `String claim) ] ])
             ]) )
    ; ("wrong keeper", Yojson.Safe.to_string (present ~answering:"beta" []))
    ; ("negative revision", Yojson.Safe.to_string (present ~revision:(-1) []))
    ; ( "duplicate memoryId"
      , Yojson.Safe.to_string
          (present [ graphql_fact_json (); graphql_fact_json () ]) )
    ; ( "wrong field type"
      , Yojson.Safe.to_string
          (present [ set "claim" (`List [ `String claim ]) (graphql_fact_json ()) ]) )
    ; ("truncated JSON", "{\"claim\": \"" ^ claim ^ "\", \"userId\": \"" ^ account_id)
    ]
  in
  List.iter
    (fun (label, body) ->
      match W.read_of_graphql_response ~keeper ~status:200 ~body with
      | Error (W.Unreadable_answer detail) ->
          Alcotest.(check bool) (label ^ ": no claim leak") false
            (contains ~needle:claim detail);
          Alcotest.(check bool) (label ^ ": no account leak") false
            (contains ~needle:account_id detail)
      | Ok _ | Error (W.Refused _ | W.Http_status _ | W.Unreachable _) ->
          Alcotest.fail (label ^ ": expected Unreadable_answer"))
    bad_payloads

(* ---------- The retraction wire ---------- *)

let reason text =
  match W.reason_of_input text with
  | Some reason -> reason
  | None -> Alcotest.fail "the reason was refused"

let request : W.retraction_request =
  { keeper
  ; plan_id = "tui-retract-1"
  ; memory_id = "mem-a"
  ; reason = reason "  wrong account  "
  }

let test_the_retraction_names_one_exact_fact () =
  Alcotest.(check bool) "a blank reason is no reason" true
    (Option.is_none (W.reason_of_input " \t "));
  Alcotest.(check string) "body"
    {|{"plan_id":"tui-retract-1","retractions":[{"memory_id":"mem-a","reason":"wrong account"}]}|}
    (Yojson.Safe.to_string (W.retraction_body request))

let retracted_row : Yojson.Safe.t =
  `Assoc
    [ ("memory_id", `String "mem-a")
    ; ("outcome", `String "retracted")
    ; ("revision", `Int 8)
    ; ("removed_memory_ids", `List [ `String "mem-a"; `String "mem-c" ])
    ; ( "support_invalidations"
      , `List
          [ `Assoc
              [ ("memory_id", `String "mem-c")
              ; ("missing_premise_ids", `List [ `String "mem-a" ])
              ]
          ] )
    ]

let not_current_row : Yojson.Safe.t =
  `Assoc
    [ ("memory_id", `String "mem-a"); ("outcome", `String "not_current") ]

let receipt rows : Yojson.Safe.t =
  `Assoc
    [ ("ok", `Bool true)
    ; ("keeper", `String keeper)
    ; ("plan_id", `String "tui-retract-1")
    ; ("retractions", `List rows)
    ]

let unwritable ?(code = "keeper_not_registered") ?(stopped_at = "mem-a")
    ?(answered = []) () : Yojson.Safe.t =
  `Assoc
    [ ("ok", `Bool false)
    ; ("code", `String "memory_unwritable")
    ; ("unwritable", `String code)
    ; ("keeper", `String keeper)
    ; ("plan_id", `String "tui-retract-1")
    ; ("stopped_at_memory_id", `String stopped_at)
    ; ("retractions", `List answered)
    ]

let answered ~status json =
  W.retraction_of_response request ~status ~body:(Yojson.Safe.to_string json)

let recovery_receipt code disposition extra : Yojson.Safe.t =
  `Assoc
    (fields (unwritable ~code ())
     @ [ "effect_disposition", `String disposition
       ; "what_committed", `String "diagnostic only" ]
     @ extra)

let deferred =
  recovery_receipt "snapshot_pending" "proven_post_effect"
    [ "commit_seq", `Int 9; "revision", `Int 8 ]

let uncertain =
  recovery_receipt "append_unconfirmed" "effect_outcome_unknown" []

let test_a_matching_receipt_is_read () =
  (match answered ~status:200 (receipt [ retracted_row ]) with
   | W.Retracted { revision; removed_memory_ids; support_invalidations } ->
       Alcotest.(check int) "revision" 8 revision;
       Alcotest.(check (list string)) "removed" [ "mem-a"; "mem-c" ]
         removed_memory_ids;
       Alcotest.(check int) "lost support" 1
         (List.length support_invalidations)
   | W.Recovery_required _ | W.Not_current | W.Rejected _ | W.Not_taken _ | W.Unconfirmed _ ->
       Alcotest.fail "not read as retracted");
  Alcotest.(check bool) "not current" true
    (match answered ~status:200 (receipt [ not_current_row ]) with
     | W.Not_current -> true
     | W.Recovery_required _ | W.Retracted _ | W.Rejected _ | W.Not_taken _ | W.Unconfirmed _ -> false)

let unconfirmed = function
  | W.Unconfirmed _ -> true
  | W.Recovery_required _ | W.Retracted _ | W.Not_current | W.Rejected _ | W.Not_taken _ -> false

let test_recovery_requires_matching_evidence () =
  let read = answered ~status:503 in
  Alcotest.(check bool) "the line is durable" true
    (read deferred = W.Recovery_required (W.Snapshot_pending { commit_seq = 9; revision = 8 }));
  Alcotest.(check bool) "the line is uncertain" true
    (read uncertain = W.Recovery_required W.Append_unconfirmed);
  List.iter (fun bad -> Alcotest.(check bool) "no matched recovery evidence" true
      (unconfirmed (read bad)))
    [ with_extra deferred; without "revision" deferred
    ; set "commit_seq" (`Int 0) deferred; set "revision" (`Float 8.) deferred
    ; set "effect_disposition" (`String "effect_outcome_unknown") deferred
    ; set "effect_disposition" (`String "proven_post_effect") uncertain
    ; set "stopped_at_memory_id" (`String "mem-b") deferred
    ; set "keeper" (`String "beta") uncertain
    ; set "plan_id" (`String "another") deferred
    ; set "retractions" (`List [ retracted_row ]) deferred
    ; `Assoc (("revision", `Int 8) :: fields uncertain)
    ; `Assoc (("revision", `Int 7) :: fields deferred) ];
  Alcotest.(check bool) "unexpected status" true
    (unconfirmed (answered ~status:500 deferred))

let test_a_receipt_that_does_not_match_confirms_nothing () =
  let good = receipt [ retracted_row ] in
  let removed ids =
    receipt [ set "removed_memory_ids" (`List (List.map (fun id -> `String id) ids)) retracted_row ]
  in
  let loss id premises =
    `Assoc [ "memory_id", `String id
           ; "missing_premise_ids", `List (List.map (fun p -> `String p) premises) ]
  in
  let losses rows = receipt [ set "support_invalidations" (`List rows) retracted_row ] in
  (match answered ~status:200 (removed [ "mem-c"; "mem-a" ]) with
   | W.Retracted { removed_memory_ids; _ } ->
       Alcotest.(check (list string)) "order is immaterial and preserved"
         [ "mem-c"; "mem-a" ] removed_memory_ids
   | _ -> Alcotest.fail "permuted receipt was not recognized");
  List.iter
    (fun (label, status, json) ->
      Alcotest.(check bool) label true (unconfirmed (answered ~status json)))
    [ ( "another fact"
      , 200
      , receipt [ set "memory_id" (`String "mem-b") retracted_row ] )
    ; ("no revision committed", 200, receipt [ set "revision" (`Int 0) retracted_row ])
    ; ("target absent", 200, removed [ "mem-c" ])
    ; ("no removals", 200, removed [])
    ; ("target twice", 200, removed [ "mem-a"; "mem-c"; "mem-a" ])
    ; ("extra removal", 200, removed [ "mem-a"; "mem-c"; "mem-extra" ])
    ; ("loss not removed", 200, removed [ "mem-a" ])
    ; ("unrelated loss", 200, losses [ loss "mem-extra" [ "mem-a" ] ])
    ; ("target marked as collateral", 200, losses [ loss "mem-a" [ "mem-c" ] ])
    ; ("empty premise list", 200, losses [ loss "mem-c" [] ])
    ; ("repeated premise", 200, losses [ loss "mem-c" [ "mem-a"; "mem-a" ] ])
    ; ("repeated loss", 200, losses [ loss "mem-c" [ "mem-a" ]; loss "mem-c" [ "mem-a" ] ])
    ; ("another Keeper", 200, set "keeper" (`String "beta") good)
    ; ("another plan", 200, set "plan_id" (`String "tui-retract-2") good)
    ; ("not ok", 200, set "ok" (`Bool false) good)
    ; ("no row", 200, receipt [])
    ; ("two rows", 200, receipt [ retracted_row; not_current_row ])
    ; ( "an outcome the client does not know"
      , 200
      , receipt [ set "outcome" (`String "queued") not_current_row ] )
    ; ("malformed summary state", 200,
       receipt [ `Assoc (("working_state_retained", `String "true") :: fields retracted_row) ])
    ; ("summary on an absent target", 200,
       receipt [ `Assoc (("working_state_retained", `Bool true) :: fields not_current_row) ])
    ; ("an unknown field", 200, with_extra good)
    ; ("a receipt under another status", 201, good)
    ; ("an error without a writer's shape", 500, `Assoc [])
    ; ( "a writer that stopped elsewhere"
      , 503
      , unwritable ~stopped_at:"mem-b" () )
    ; ( "a writer that answered a row first"
      , 503
      , unwritable ~answered:[ not_current_row ] () )
    ];
  Alcotest.(check bool) "a body that is not JSON" true
    (unconfirmed
       (W.retraction_of_response request ~status:502 ~body:"<html>"))

let test_refusals_are_not_success () =
  List.iter
    (fun status ->
      Alcotest.(check bool) (string_of_int status) true
        (match answered ~status (`Assoc []) with
         | W.Rejected seen -> seen = status
         | W.Recovery_required _ | W.Retracted _ | W.Not_current | W.Not_taken _ | W.Unconfirmed _ ->
             false))
    [ 400; 401; 403; 404; 409; 413; 429 ];
  Alcotest.(check bool) "the writer did not take it" true
    (match answered ~status:503 (unwritable ()) with
     | W.Not_taken W.Keeper_not_registered -> true
     | W.Not_taken W.No_writer_in_process
     | W.Recovery_required _ | W.Retracted _ | W.Not_current | W.Rejected _ | W.Unconfirmed _ -> false)

let test_only_a_write_no_writer_got_is_not_taken () =
  Alcotest.(check bool) "no writer in this process" true
    (match
       answered ~status:503 (unwritable ~code:"no_writer_in_process" ())
     with
     | W.Not_taken W.No_writer_in_process -> true
     | W.Not_taken W.Keeper_not_registered
     | W.Recovery_required _ | W.Retracted _ | W.Not_current | W.Rejected _ | W.Unconfirmed _ -> false);
  List.iter
    (fun (status, code) ->
      Alcotest.(check bool) code true
        (match answered ~status (unwritable ~code ()) with
         | W.Unconfirmed (W.Unsettled_write seen) -> String.equal seen code
         | W.Unconfirmed
             (W.No_answer _ | W.Unexpected_status _ | W.Unreadable_receipt _)
         | W.Recovery_required _ | W.Retracted _ | W.Not_current | W.Rejected _ | W.Not_taken _ ->
             false))
    [ (503, "store_stopped_raised")
    ; (503, "store_stopped_store_unwritable")
    ; (503, "store_stopped_log_unreadable")
    ; (503, "store_stopped_log_diverged")
    ; (503, "store_stopped_memory_unreadable")
    ; (500, "answer_of_another_write")
    ; (500, "not_a_snapshot_revision_not_next")
    ; (503, "keeper_not_registered_after_append")
    ; (503, "a_code_this_client_has_never_seen")
    ]

(* ---------- The store ---------- *)

let fact memory_id : W.fact =
  { memory_id
  ; account_id
  ; account_name = None
  ; guild_id = None
  ; channel_id = "c-1"
  ; server_name = None
  ; channel_name = None
  ; claim
  ; first_seen = 1000.
  ; last_seen = 2000.
  ; evidence_message_ids = [ "msg-1" ]
  }

let snapshot memory_ids =
  Ok (W.Snapshot { revision = 7; facts = List.map fact memory_ids })

let view t =
  match S.view t with
  | Some view -> view
  | None -> Alcotest.fail "no view is open"

let loaded memory_ids =
  let t, generation = S.open_reading ~keeper S.empty in
  S.observe ~keeper ~generation (snapshot memory_ids) t

let selected_id t =
  Option.map
    (fun (fact : W.fact) -> fact.memory_id)
    (S.selected (view t))

let down t = S.move ~direction:Keymap.Down ~page_rows:10 t

let is_reading t =
  match (view t).listing with
  | S.Reading -> true
  | S.Awaiting_recovery _ | S.Not_sent _ | S.Failed _ | S.Loaded _ -> false

let is_idle t =
  match (view t).retraction with
  | S.Idle -> true
  | S.Confirming _ | S.Withdrawn | S.Sending _ | S.Answered _ -> false

let confirming_id t =
  match (view t).retraction with
  | S.Confirming { fact; reason_input = _ } -> Some fact.memory_id
  | S.Idle | S.Withdrawn | S.Sending _ | S.Answered _ -> None

let reason_input t =
  match (view t).retraction with
  | S.Confirming { reason_input; fact = _ } -> Some reason_input
  | S.Idle | S.Withdrawn | S.Sending _ | S.Answered _ -> None

let send t = S.send ~plan_id:"tui-retract-1" t

let sent t =
  match send (S.edit_reason (fun typed -> typed ^ "wrong") (S.begin_confirmation t)) with
  | Some sent -> sent
  | None -> Alcotest.fail "nothing was sent"

let test_a_late_reply_changes_nothing () =
  let t, first = S.open_reading ~keeper S.empty in
  let t, second = S.open_reading ~keeper (S.close t) in
  let late = S.observe ~keeper ~generation:first (snapshot [ "mem-a" ]) t in
  Alcotest.(check bool) "the earlier view's reply" true (is_reading late);
  let other =
    S.observe ~keeper:"beta" ~generation:second (snapshot [ "mem-a" ]) t
  in
  Alcotest.(check bool) "another Keeper's reply" true (is_reading other);
  let t = S.observe ~keeper ~generation:second (snapshot [ "mem-a" ]) t in
  Alcotest.(check (option string)) "its own reply" (Some "mem-a")
    (selected_id t);
  let again = S.observe ~keeper ~generation:second (snapshot []) t in
  Alcotest.(check (option string)) "a second reply" (Some "mem-a")
    (selected_id again)

let test_closing_drops_the_rows () =
  let t = loaded [ "mem-a" ] in
  Alcotest.(check bool) "holds rows" true (S.holds_rows t);
  let t = S.close t in
  Alcotest.(check bool) "no view" true (Option.is_none (S.view t));
  Alcotest.(check bool) "no rows" false (S.holds_rows t)

let test_a_confirmation_needs_a_loaded_list_and_a_reason () =
  let waiting, _ = S.open_reading ~keeper S.empty in
  Alcotest.(check bool) "nothing to confirm while reading" true
    (is_idle (S.begin_confirmation waiting));
  let t = S.begin_confirmation (down (loaded [ "mem-a"; "mem-b" ])) in
  Alcotest.(check (option string)) "the chosen fact" (Some "mem-b")
    (confirming_id t);
  Alcotest.(check bool) "no reason, nothing sent" true
    (Option.is_none (send t));
  Alcotest.(check bool) "a blank reason, nothing sent" true
    (Option.is_none (send (S.edit_reason (fun typed -> typed ^ "   ") t)));
  let t, sent_request =
    match send (S.edit_reason (fun typed -> typed ^ "wrong") t) with
    | Some sent -> sent
    | None -> Alcotest.fail "nothing was sent"
  in
  Alcotest.(check string) "exact id" "mem-b" sent_request.memory_id;
  Alcotest.(check string) "plan" "tui-retract-1" sent_request.plan_id;
  Alcotest.(check string) "keeper" keeper sent_request.keeper;
  Alcotest.(check bool) "unanswered" true (S.has_unanswered t);
  Alcotest.(check bool) "one send at a time" true
    (Option.is_none (send (S.edit_reason (fun typed -> typed ^ "x") (S.begin_confirmation t))))

let reread t =
  match S.read_again t with
  | Some (t, _, generation) -> (t, generation)
  | None -> Alcotest.fail "no view to read again"

let test_a_reread_drops_the_rows_and_the_confirmation () =
  let t =
    S.begin_confirmation (loaded [ "mem-a" ]) |> S.edit_reason (fun typed -> typed ^ "wrong")
  in
  let t, _ = reread t in
  Alcotest.(check bool) "reading" true (is_reading t);
  Alcotest.(check bool) "no rows" false (S.holds_rows t);
  Alcotest.(check bool) "withdrawn" true
    (match (view t).retraction with
     | S.Withdrawn -> true
     | S.Idle | S.Confirming _ | S.Sending _ | S.Answered _ -> false);
  Alcotest.(check bool) "nothing to send" true (Option.is_none (send t))

let test_a_chosen_fact_that_left_is_not_replaced () =
  let t, generation = reread (down (loaded [ "mem-a"; "mem-b" ])) in
  let t = S.observe ~keeper ~generation (snapshot [ "mem-a" ]) t in
  Alcotest.(check (option string)) "nothing selected" None (selected_id t);
  Alcotest.(check bool) "nothing to confirm" true
    (is_idle (S.begin_confirmation t));
  Alcotest.(check (option string)) "until the operator moves" (Some "mem-a")
    (selected_id (down t))

let outcome_of t =
  match (view t).retraction with
  | S.Answered { outcome; memory_id = _ } -> Some outcome
  | S.Idle | S.Confirming _ | S.Withdrawn | S.Sending _ -> None

let test_an_answer_belongs_to_the_request_that_asked () =
  let t, mine = sent (loaded [ "mem-a" ]) in
  let other =
    S.answer { mine with plan_id = "tui-retract-9" } W.Not_current t
  in
  Alcotest.(check bool) "another plan's answer" true
    (Option.is_none (outcome_of other));
  Alcotest.(check bool) "still unanswered" true (S.has_unanswered other);
  let answered = S.answer mine W.Not_current t in
  Alcotest.(check bool) "its own answer" true
    (Option.is_some (outcome_of answered));
  Alcotest.(check bool) "answered" false (S.has_unanswered answered);
  let closed = S.answer mine W.Not_current (S.close t) in
  Alcotest.(check bool) "no view comes back" true
    (Option.is_none (S.view closed));
  Alcotest.(check bool) "forgotten" false (S.has_unanswered closed)

let test_read_back_reports_only_the_list () =
  let t, mine = sent (loaded [ "mem-a" ]) in
  let t =
    S.answer mine (W.Unconfirmed (W.Unexpected_status 502)) t
  in
  let t, generation = reread t in
  let read_back t = S.read_back ~memory_id:"mem-a" (view t) in
  let observed result = S.observe ~keeper ~generation result t in
  Alcotest.(check bool) "not read yet" true (read_back t = S.Not_read);
  Alcotest.(check bool) "still listed" true
    (read_back (observed (snapshot [ "mem-a" ])) = S.Still_listed);
  Alcotest.(check bool) "no longer listed" true
    (read_back (observed (snapshot [])) = S.No_longer_listed);
  Alcotest.(check bool) "a failed read says nothing" true
    (read_back (observed (Error (W.Http_status 500))) = S.Not_read);
  Alcotest.(check bool) "the outcome stays unknown" true
    (match outcome_of (observed (snapshot [])) with
     | Some outcome -> unconfirmed outcome
     | None -> false)

let test_only_a_refused_write_keeps_the_list () =
  Alcotest.(check bool) "refused" false (S.rereads_after (W.Rejected 400));
  List.iter
    (fun outcome ->
      Alcotest.(check bool) "read again" true (S.rereads_after outcome))
    [ W.Not_current
    ; W.Not_taken W.Keeper_not_registered
    ; W.Unconfirmed (W.Unexpected_status 502)
    ; W.Retracted
        { revision = 8
        ; removed_memory_ids = [ "mem-a" ]
        ; support_invalidations = []
        }
    ]

let test_recovery_invalidates_stale_selections () =
  let before, mine = sent (loaded [ "mem-a" ]) in
  List.iter (fun body ->
      let outcome = answered ~status:503 body in
      let t = S.answer mine outcome before in
      Alcotest.(check bool) "no immediate reconciliation by GET" false (S.rereads_after outcome);
      Alcotest.(check bool) "drop the old list" false (S.holds_rows t);
      Alcotest.(check bool) "cannot retry old selection" true
        (Option.is_none (confirming_id (S.begin_confirmation t))))
    [ uncertain; deferred ];
  let delayed = answered ~status:503 deferred in
  let other, generation = S.open_reading ~keeper:"beta" (S.close before) in
  let other = S.answer mine delayed other in
  let other = S.observe ~keeper:"beta" ~generation (snapshot [ "mem-b" ]) other in
  Alcotest.(check (option string)) "a different Keeper keeps its own list" (Some "mem-b")
    (confirming_id (S.begin_confirmation other));
  let waiting, generation = S.open_reading ~keeper (S.close before) in
  let waiting = S.answer mine delayed waiting in
  let late = S.observe ~keeper ~generation (snapshot [ "mem-a" ]) waiting in
  Alcotest.(check bool) "a read started before recovery cannot replace the warning"
    false (S.holds_rows late);
  let t = S.answer mine delayed (S.close before) in
  let reopened, generation = S.open_reading ~keeper t in
  let missing = S.observe ~keeper ~generation (Ok W.No_snapshot) reopened in
  Alcotest.(check bool) "absence cannot clear the revision" false (S.holds_rows missing);
  let stale = S.observe ~keeper ~generation (snapshot [ "mem-a" ]) reopened in
  Alcotest.(check bool) "a stale snapshot remains hidden" false (S.holds_rows stale);
  let again, next = reread stale in
  let confirmed = S.observe ~keeper ~generation:next
      (Ok (W.Snapshot { revision = 8; facts = [ fact "mem-b" ] })) again in
  Alcotest.(check (option string)) "a new revision can be used" (Some "mem-b")
    (confirming_id (S.begin_confirmation confirmed));
  let opened, generation = S.open_reading ~keeper (S.forget_recovery t) in
  Alcotest.(check bool) "another session starts without an old revision" true
    (S.holds_rows (S.observe ~keeper ~generation (snapshot [ "mem-a" ]) opened))

let test_no_confirmation_while_an_answer_is_out () =
  let t, mine = sent (loaded [ "mem-a" ]) in
  let t, generation = S.open_reading ~keeper (S.close t) in
  let t = S.observe ~keeper ~generation (snapshot [ "mem-a" ]) t in
  Alcotest.(check bool) "a new view waits too" true
    (is_idle (S.begin_confirmation t));
  let t = S.answer mine W.Not_current t in
  Alcotest.(check (option string)) "after the answer" (Some "mem-a")
    (confirming_id (S.begin_confirmation t))

let test_a_withdrawn_confirmation_sends_nothing () =
  let t =
    S.begin_confirmation (loaded [ "mem-a" ])
    |> S.edit_reason (fun typed -> typed ^ "wrong")
    |> S.withdraw_confirmation
  in
  Alcotest.(check bool) "withdrawn" true
    (match (view t).retraction with
     | S.Withdrawn -> true
     | S.Idle | S.Confirming _ | S.Sending _ | S.Answered _ -> false);
  Alcotest.(check (option string)) "no reason is kept" None (reason_input t);
  Alcotest.(check bool) "nothing to send" true (Option.is_none (send t));
  Alcotest.(check bool) "nothing to withdraw leaves the view as it is" true
    (is_idle (S.withdraw_confirmation (loaded [ "mem-a" ])))

(* ---------- Through Update.step ---------- *)

let now = Clock.Mono.of_ns 1_000_000_000L

let worker : Rbac.auth_session = Rbac.worker_session

let memory_tab ?(auth_session = Rbac.admin_session) () =
  let base = Model.initial ~auth_session () in
  { base with
    fleet =
      base.fleet
      |> Fleet_roster.select_keeper keeper
      |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory
  ; nav =
      { base.nav with
        workspace = Nav.Keepers
      ; zoomed = true
      ; sidebar_focused = false
      }
  }

let press ?(ctrl = false) m key =
  Update.step ~now m
    (Msg.Key_event { key; mods = { ctrl; alt = false; shift = false } })

let after m key = fst (press m key)
let letter m text = after m (Keymap.Input.Char text)
let typed m text =
  String.fold_left (fun m c -> letter m (String.make 1 c)) m text

let reply (m : Model.t) response =
  Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply = response })

let reads cmds =
  List.filter_map
    (function
      | Cmd.Http_get
          { req = Cmd.Get_keeper_personal_memory { keeper = asked; generation }
          ; _
          } ->
          Some (asked, generation)
      | _ -> None)
    cmds

let retractions cmds =
  List.filter_map
    (function
      | Cmd.Http_post
          { req = Cmd.Post_keeper_personal_memory_retraction request; _ } ->
          Some request
      | _ -> None)
    cmds

let personal (m : Model.t) = m.personal_memory
let is_open m = Option.is_some (S.view (personal m))

let opened () =
  let m, cmds = press (memory_tab ()) (Keymap.Input.Char "E") in
  match reads cmds with
  | [ (asked, generation) ] ->
      Alcotest.(check string) "asked for the selected Keeper" keeper asked;
      (m, generation)
  | [] | _ :: _ :: _ -> Alcotest.fail "opening asks once"

let rows_reply ~generation result =
  Msg.Reply_personal_memory
    { keeper; generation; answer = Msg.Route_answered result }

let with_rows memory_ids =
  let m, generation = opened () in
  fst (reply m (rows_reply ~generation (snapshot memory_ids)))

(* [c] on the loaded list, then a reason. *)
let ready_to_send memory_ids =
  typed (letter (with_rows memory_ids) "c") "wrong account"

let submitted memory_ids =
  let m, cmds = press (ready_to_send memory_ids) Keymap.Input.Enter in
  match retractions cmds with
  | [ request ] -> (m, request)
  | [] | _ :: _ :: _ -> Alcotest.fail "Enter sends once"

let outcome_reply request outcome =
  Msg.Reply_personal_memory_retraction
    { request; answer = Msg.Route_answered outcome }

let test_open_chosen_postcard () =
  let m = after (with_rows [ "mem-a"; "mem-b" ]) Keymap.Input.Down in
  let commands model =
    let _, cmds = press model (Keymap.Input.Char "o") in
    List.filter_map (function
      | Cmd.Open_memory_postcard { keeper; memory_id } -> Some (keeper, memory_id)
      | _ -> None) cmds
  in
  Alcotest.(check (list (pair string string))) "selected fact"
    [keeper, "mem-b"] (commands m);
  Alcotest.(check int) "no postcard without a selected fact" 0
    (List.length (commands (with_rows [])))

let test_nothing_is_read_before_the_view_opens () =
  let _, cmds = press (memory_tab ()) Keymap.Input.Down in
  Alcotest.(check int) "no read" 0 (List.length (reads cmds));
  Alcotest.(check bool) "rows arrive in the open view" true
    (S.holds_rows (personal (with_rows [ "mem-a" ])))

(* The tab key plans the Memory tab's own reads. The personal rows are not
   one of them. *)
let test_entering_the_tab_reads_no_personal_rows () =
  let base = memory_tab () in
  let before =
    { base with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace base.fleet
    }
  in
  let m, cmds = press before (Keymap.Input.Char "]") in
  Alcotest.(check bool) "on the Memory tab" true
    (Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory);
  Alcotest.(check bool) "the tab planned its reads" true
    (match cmds with [] -> false | _ :: _ -> true);
  Alcotest.(check int) "no personal read" 0 (List.length (reads cmds));
  Alcotest.(check bool) "no view" false (is_open m)

let test_closing_the_view_drops_the_rows () =
  List.iter
    (fun (label, key) ->
      let m = after (with_rows [ "mem-a" ]) key in
      Alcotest.(check bool) label false (is_open m))
    [ ("E", Keymap.Input.Char "E"); ("Esc", Keymap.Input.Escape) ]

let test_leaving_the_tab_or_keeper_drops_the_rows () =
  let m = letter (with_rows [ "mem-a" ]) "]" in
  Alcotest.(check bool) "another tab" false
    (Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory);
  Alcotest.(check bool) "dropped with the tab" false (is_open m);
  let m, generation = opened () in
  let loaded_m = fst (reply m (rows_reply ~generation (snapshot [ "mem-a" ]))) in
  let moved =
    { loaded_m with
      fleet = Fleet_roster.select_keeper "beta" loaded_m.fleet
    }
  in
  let moved, _ = reply moved (rows_reply ~generation (snapshot [])) in
  Alcotest.(check bool) "dropped with the Keeper" false (is_open moved)

let test_a_session_that_may_not_read_asks_nothing () =
  let m, cmds =
    press (memory_tab ~auth_session:worker ()) (Keymap.Input.Char "E")
  in
  Alcotest.(check int) "no read" 0 (List.length (reads cmds));
  Alcotest.(check bool) "the view says why" true
    (match S.view (personal m) with
     | Some { listing = S.Not_sent _; _ } -> true
     | Some { listing = S.Awaiting_recovery _ | S.Reading | S.Failed _ | S.Loaded _; _ } | None ->
         false);
  let demoted = { (with_rows [ "mem-a" ]) with auth_session = worker } in
  let demoted = after demoted Keymap.Input.Down in
  Alcotest.(check bool) "rows held before are dropped" false
    (S.holds_rows (personal demoted))

let test_typing_a_reason_reaches_no_hotkey_and_no_composer () =
  let before = with_rows [ "mem-a" ] in
  let m = letter before "c" in
  let m, cmds =
    List.fold_left
      (fun (m, cmds) text ->
        let m, more = press m (Keymap.Input.Char text) in
        (m, cmds @ more))
      (m, [])
      [ "q"; "r"; "E"; "c"; "i"; "]" ]
  in
  Alcotest.(check (option string)) "every key is text" (Some "qrEci]")
    (reason_input (personal m));
  Alcotest.(check int) "no command" 0 (List.length cmds);
  let m, cmds = Update.step ~now m (Msg.Paste_text " pasted\nline") in
  Alcotest.(check (option string)) "paste goes to the reason"
    (Some "qrEci] pasted line")
    (reason_input (personal m));
  Alcotest.(check int) "paste sends nothing" 0
    (List.length cmds);
  Alcotest.(check string) "the composer draft is untouched"
    (Drafts.current_draft before.drafts).text
    (Drafts.current_draft m.drafts).text;
  let m = after m Keymap.Input.Escape in
  Alcotest.(check bool) "Esc cancels the confirmation first" true
    (is_idle (personal m))

let test_enter_sends_the_chosen_fact_once () =
  let m = after (with_rows [ "mem-a"; "mem-b" ]) Keymap.Input.Down in
  let m, cmds = press m Keymap.Input.Enter in
  Alcotest.(check int) "the first Enter only confirms" 0
    (List.length (retractions cmds));
  let m, cmds = press (typed m "  wrong account ") Keymap.Input.Enter in
  (match retractions cmds with
   | [ request ] ->
       Alcotest.(check string) "exact id" "mem-b" request.memory_id;
       Alcotest.(check string) "trimmed reason" "wrong account"
         (request.reason :> string)
   | [] | _ :: _ :: _ -> Alcotest.fail "the second Enter sends once");
  let _, cmds = press m Keymap.Input.Enter in
  Alcotest.(check int) "not twice" 0 (List.length (retractions cmds))

let test_a_blank_reason_sends_nothing () =
  let m = letter (with_rows [ "mem-a" ]) "c" in
  let m, cmds = press m Keymap.Input.Enter in
  Alcotest.(check int) "nothing sent" 0 (List.length (retractions cmds));
  Alcotest.(check (option string)) "still confirming" (Some "mem-a")
    (confirming_id (personal m))

let test_an_unknown_outcome_stays_unknown_and_reads_again () =
  let m, request = submitted [ "mem-a" ] in
  let m, cmds =
    reply m
      (outcome_reply request (W.Unconfirmed (W.No_answer Health.Timeout)))
  in
  Alcotest.(check bool) "unknown" true
    (match outcome_of (personal m) with
     | Some outcome -> unconfirmed outcome
     | None -> false);
  Alcotest.(check bool) "reading again" true (is_reading (personal m));
  Alcotest.(check int) "one read" 1 (List.length (reads cmds));
  Alcotest.(check bool) "not announced as success" false
    (match m.toast with
     | Some { level = Model.Toast_success; _ } -> true
     | Some
         { level = Model.Toast_info | Model.Toast_warning | Model.Toast_error
         ; _
         }
     | None -> false)

let test_a_refused_retraction_keeps_the_list () =
  let m, request = submitted [ "mem-a" ] in
  let m, cmds = reply m (outcome_reply request (W.Rejected 400)) in
  Alcotest.(check int) "no read" 0 (List.length (reads cmds));
  Alcotest.(check bool) "rows stay" true (S.holds_rows (personal m))

(* Every outcome, with a marker in each value that came from outside the
   client. A toast repeats none of them. *)
let test_a_toast_carries_no_row_value () =
  let marker = "zz-from-the-server" in
  List.iter
    (fun (label, outcome) ->
      let m, request = submitted [ "mem-a" ] in
      let m = after m Keymap.Input.Escape in
      Alcotest.(check bool) (label ^ ": closed while waiting") false
        (is_open m);
      let m, cmds = reply m (outcome_reply request outcome) in
      Alcotest.(check int) (label ^ ": a closed view reads nothing") 0
        (List.length (reads cmds));
      match m.toast with
      | None -> Alcotest.fail (label ^ ": the answer is not announced")
      | Some { message; _ } ->
          List.iter
            (fun needle ->
              Alcotest.(check bool) (label ^ ": not in either language") false
                (contains ~needle message.ko || contains ~needle message.en))
            [ claim; account_id; "mem-a"; marker ])
    [ ( "retracted"
      , W.Retracted
          { revision = 8
          ; removed_memory_ids = [ "mem-a"; marker ]
          ; support_invalidations = []
          } )
    ; ("snapshot pending", W.Recovery_required (W.Snapshot_pending { commit_seq = 9; revision = 8 }))
    ; ("append unconfirmed", W.Recovery_required W.Append_unconfirmed)
    ; ("not current", W.Not_current)
    ; ("rejected", W.Rejected 400)
    ; ("not taken", W.Not_taken W.No_writer_in_process)
    ; ("unsettled write", W.Unconfirmed (W.Unsettled_write marker))
    ; ("unreadable receipt", W.Unconfirmed (W.Unreadable_receipt marker))
    ; ( "no answer"
      , W.Unconfirmed (W.No_answer (Health.Other_io marker)) )
    ]

let test_a_failed_read_records_no_incident () =
  let m, generation = opened () in
  let after_failure, _ =
    reply m (rows_reply ~generation (Error (W.Http_status 500)))
  in
  Alcotest.(check bool) "incidents unchanged" true
    (after_failure.incidents == m.incidents);
  Alcotest.(check bool) "the view holds the failure" true
    (match S.view (personal after_failure) with
     | Some { listing = S.Failed (W.Http_status 500); _ } -> true
     | Some _ | None -> false)

let test_a_new_connection_drops_the_rows () =
  let m, _ = submitted [ "mem-a" ] in
  let m, _ =
    reply m
      (Msg.Reply_personal_memory
         { keeper
         ; generation = 0
         ; answer =
             Msg.Refused_other_workspace
               { expected_instance = Some "one"
               ; observed_instance = Some "two"
               ; message = "workspace_mismatch"
               }
         })
  in
  Alcotest.(check bool) "no view" false (is_open m);
  Alcotest.(check bool) "the lost answer is forgotten" false
    (S.has_unanswered (personal m))

(* A new epoch that announces nothing of its own, so a warning here can only be
   the lost answer's. *)
let test_a_lost_answer_is_reported () =
  let new_epoch m =
    fst (Update.step ~now m (Msg.Server_start_result (Ok ())))
  in
  let quiet = with_rows [ "mem-a" ] in
  Alcotest.(check bool) "no toast before" true (Option.is_none quiet.toast);
  let quiet = new_epoch quiet in
  Alcotest.(check bool) "nothing out, nothing said" true
    (Option.is_none quiet.toast);
  Alcotest.(check bool) "the view is dropped all the same" false
    (is_open quiet);
  let waiting, _ = submitted [ "mem-a" ] in
  Alcotest.(check bool) "no toast while waiting" true
    (Option.is_none waiting.toast);
  let waiting = new_epoch waiting in
  Alcotest.(check bool) "warned" true
    (match waiting.toast with
     | Some { level = Model.Toast_warning; _ } -> true
     | Some
         { level = Model.Toast_info | Model.Toast_success | Model.Toast_error
         ; _
         }
     | None -> false);
  Alcotest.(check bool) "and forgotten" false
    (S.has_unanswered (personal waiting))

let test_a_late_answer_finds_no_confirmation_to_take () =
  let m, request = submitted [ "mem-a" ] in
  let m = after m Keymap.Input.Escape in
  let m, cmds = press m (Keymap.Input.Char "E") in
  let m =
    match reads cmds with
    | [ (_, generation) ] ->
        fst
          (reply m
             (rows_reply ~generation (snapshot [ "mem-a"; "mem-b" ])))
    | [] | _ :: _ :: _ -> Alcotest.fail "reopening asks once"
  in
  let m = letter (after m Keymap.Input.Down) "c" in
  Alcotest.(check bool) "no confirmation while the answer is out" true
    (is_idle (personal m));
  let m, cmds = reply m (outcome_reply request W.Not_current) in
  let m =
    match reads cmds with
    | [ (_, generation) ] ->
        fst
          (reply m
             (rows_reply ~generation (snapshot [ "mem-a"; "mem-b" ])))
    | [] | _ :: _ :: _ -> Alcotest.fail "the answer reads the list again once"
  in
  Alcotest.(check (option string)) "after the answer" (Some "mem-b")
    (confirming_id (personal (letter m "c")))

let test_a_confirmation_leaves_with_the_keyboard () =
  let composer_click (m : Model.t) =
    match Pane_layout.composer_rect m with
    | Some rect ->
        (* The mouse counts cells from 1. *)
        Msg.Mouse_event
          (Keymap.Input.Left_press { col = rect.x + 2; row = rect.y + 1 })
    | None -> Alcotest.fail "this layout has no composer"
  in
  let micro = Msg.Resize { cols = 70; rows = 20 } in
  List.iter
    (fun (label, message) ->
      let m = ready_to_send [ "mem-a" ] in
      let m, cmds = Update.step ~now m (message m) in
      Alcotest.(check bool) (label ^ ": no confirmation is left") true
        (match S.view (personal m) with
         | Some { retraction = S.Withdrawn; _ } -> true
         | Some
             { retraction =
                 S.Idle | S.Confirming _ | S.Sending _ | S.Answered _
             ; _
             }
         | None -> false);
      Alcotest.(check int) (label ^ ": nothing sent") 0
        (List.length (retractions cmds));
      let _, cmds = press m Keymap.Input.Enter in
      Alcotest.(check int) (label ^ ": Enter sends no retraction") 0
        (List.length (retractions cmds)))
    [ ("a click on the composer", composer_click)
    ; ("a viewport too small for the tab", fun _ -> micro)
    ]

let test_the_window_focus_does_not_move_a_reason () =
  let before = ready_to_send [ "mem-a" ] in
  let m = fst (Update.step ~now before (Msg.Terminal_focus false)) in
  Alcotest.(check (option string)) "still confirming" (Some "mem-a")
    (confirming_id (personal m));
  let m = fst (Update.step ~now m (Msg.Paste_text " pasted")) in
  Alcotest.(check (option string)) "the paste is the reason's"
    (Some "wrong account pasted")
    (reason_input (personal m));
  Alcotest.(check bool) "the composer takes no focus" false
    (Drafts.is_focused m.drafts);
  Alcotest.(check string) "the composer draft is untouched"
    (Drafts.current_draft before.drafts).text
    (Drafts.current_draft m.drafts).text

let test_a_voice_transcript_takes_no_key_from_a_reason () =
  let m = ready_to_send [ "mem-a" ] in
  let m =
    fst
      (Update.step ~now m
         (Msg.Voice_event (Msg.Voice_transcript "spoken words")))
  in
  Alcotest.(check bool) "the composer takes no focus" false
    (Drafts.is_focused m.drafts);
  Alcotest.(check (option string)) "the next key is still the reason's"
    (Some "wrong accountx")
    (reason_input (personal (letter m "x")))

let test_a_retraction_refused_for_another_workspace_is_answered () =
  let before, request = submitted [ "mem-a" ] in
  let m, cmds =
    reply before
      (Msg.Reply_personal_memory_retraction
         { request
         ; answer =
             Msg.Refused_other_workspace
               { expected_instance = Some "one"
               ; observed_instance = Some "two"
               ; message = "workspace_mismatch"
               }
         })
  in
  Alcotest.(check bool) "a new epoch" false (Epoch.equal before.epoch m.epoch);
  Alcotest.(check bool) "no view" false (is_open m);
  Alcotest.(check bool) "answered, so nothing is left waiting" false
    (S.has_unanswered (personal m));
  Alcotest.(check int) "not sent again" 0 (List.length (retractions cmds));
  Alcotest.(check bool) "not announced as success" false
    (match m.toast with
     | Some { level = Model.Toast_success; _ } -> true
     | Some
         { level = Model.Toast_info | Model.Toast_warning | Model.Toast_error
         ; _
         }
     | None -> false)

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "TUI personal memory"
    [ ( "read wire"
      , [ case "a snapshot keeps the server order"
            test_a_snapshot_keeps_the_server_order
        ; case "no snapshot and no facts differ"
            test_no_snapshot_and_no_facts_differ
        ; case "an unknown shape is refused"
            test_a_shape_the_client_does_not_know_is_refused
        ; case "a decode error carries no row value"
            test_a_decode_error_carries_no_row_value
        ; case "a refused read keeps only its status"
            test_a_refused_read_keeps_only_its_status
        ; case "GraphQL personal memory read preserves privacy and errors"
            test_graphql_personal_memory_read
        ] )
    ; ( "retraction wire"
      , [ case "one exact fact is named"
            test_the_retraction_names_one_exact_fact
        ; case "a recovery receipt needs exact evidence" test_recovery_requires_matching_evidence
        ; case "a matching receipt is read" test_a_matching_receipt_is_read
        ; case "a receipt that does not match confirms nothing"
            test_a_receipt_that_does_not_match_confirms_nothing
        ; case "refusals are not success" test_refusals_are_not_success
        ; case "only a write no writer got is not taken"
            test_only_a_write_no_writer_got_is_not_taken
        ] )
    ; ( "store"
      , [ case "a late reply changes nothing" test_a_late_reply_changes_nothing
        ; case "recovery invalidates stale selections" test_recovery_invalidates_stale_selections
        ; case "closing drops the rows" test_closing_drops_the_rows
        ; case "confirming needs a loaded list and a reason"
            test_a_confirmation_needs_a_loaded_list_and_a_reason
        ; case "a reread drops rows and confirmation"
            test_a_reread_drops_the_rows_and_the_confirmation
        ; case "a chosen fact that left is not replaced"
            test_a_chosen_fact_that_left_is_not_replaced
        ; case "an answer belongs to its request"
            test_an_answer_belongs_to_the_request_that_asked
        ; case "read back reports only the list"
            test_read_back_reports_only_the_list
        ; case "only a refused write keeps the list"
            test_only_a_refused_write_keeps_the_list
        ; case "no confirmation while an answer is out"
            test_no_confirmation_while_an_answer_is_out
        ; case "a withdrawn confirmation sends nothing"
            test_a_withdrawn_confirmation_sends_nothing
        ] )
    ; ( "update"
      , [ case "nothing is read before the view opens"
            test_nothing_is_read_before_the_view_opens
        ; case "open the selected postcard" test_open_chosen_postcard
        ; case "entering the tab reads no personal rows"
            test_entering_the_tab_reads_no_personal_rows
        ; case "closing the view drops the rows"
            test_closing_the_view_drops_the_rows
        ; case "leaving the tab or Keeper drops the rows"
            test_leaving_the_tab_or_keeper_drops_the_rows
        ; case "a session that may not read asks nothing"
            test_a_session_that_may_not_read_asks_nothing
        ; case "typing a reason reaches no hotkey and no composer"
            test_typing_a_reason_reaches_no_hotkey_and_no_composer
        ; case "Enter sends the chosen fact once"
            test_enter_sends_the_chosen_fact_once
        ; case "a blank reason sends nothing" test_a_blank_reason_sends_nothing
        ; case "an unknown outcome stays unknown"
            test_an_unknown_outcome_stays_unknown_and_reads_again
        ; case "a refused retraction keeps the list"
            test_a_refused_retraction_keeps_the_list
        ; case "a toast carries no row value" test_a_toast_carries_no_row_value
        ; case "a failed read records no incident"
            test_a_failed_read_records_no_incident
        ; case "a new connection drops the rows"
            test_a_new_connection_drops_the_rows
        ; case "a lost answer is reported" test_a_lost_answer_is_reported
        ; case "a late answer finds no confirmation to take"
            test_a_late_answer_finds_no_confirmation_to_take
        ; case "a confirmation leaves with the keyboard"
            test_a_confirmation_leaves_with_the_keyboard
        ; case "the window focus does not move a reason"
            test_the_window_focus_does_not_move_a_reason
        ; case "a voice transcript takes no key from a reason"
            test_a_voice_transcript_takes_no_key_from_a_reason
        ; case "a retraction refused for another workspace is answered"
            test_a_retraction_refused_for_another_workspace_is_answered
        ] )
    ]
