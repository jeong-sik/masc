(* The host-attached speaker of a User message.

   Pinned here:
   1. Codec totality: every speaker round-trips; an unknown kind, an extra
      field or a non-canonical Keeper id is Invalid, never a default.
   2. Classification: no entry is Absent (a message from before the speaker
      existed), two entries are Duplicate.
   3. The entry survives an AGENT_CORE checkpoint round trip unchanged.
   4. An Ask answer's speaker comes from its responder's surface.
   5. The owner's account and a guest keep their own kinds through JSON and the
      Librarian header, so a stored line of either is never read back as an
      ordinary chat speaker. *)

open Alcotest

module S = Masc.Keeper_input_speaker

let speaker : S.t testable =
  testable
    (fun fmt t -> Format.pp_print_string fmt (Yojson.Safe.to_string (S.to_json t)))
    S.equal

let keeper_id name =
  match Masc.Keeper_identity.Keeper_id.of_string name with
  | Some id -> id
  | None -> fail "keeper id fixture"

let external_speaker =
  S.External
    { S.channel = "slack"; user_id = Some "U042"; user_name = Some "Kim Lee" }

let account = { S.channel = "slack"; user_id = Some "U042"; user_name = Some "Kim Lee" }

let all_speakers =
  [ S.Person S.Owner
  ; S.Person (S.Keeper (keeper_id "beta"))
  ; S.Person external_speaker
  ; S.Person (S.External { S.channel = "discord"; user_id = None; user_name = None })
  ; S.Person (S.Owner_account account)
  ; S.Person (S.Owner_account { S.channel = "slack"; user_id = Some "U043"; user_name = None })
  ; S.Person (S.Guest account)
  ; S.Person (S.Guest { S.channel = "slack"; user_id = Some "U043"; user_name = None })
  ; S.Person (S.Agent_session "codex-session")
  ; S.Host_prompt (S.Autonomous_wake { answered_asks = [] })
  ; S.Host_prompt S.Official_client_resume
  ; S.Host_prompt (S.Request_sent_again { requested_by = S.Owner; request = None })
  ; S.sent_again ~requested_by:(S.Guest account) ~request:"요청\n\n본문"
  ; S.Host_prompt
      (S.Autonomous_wake
         { answered_asks =
             [ S.Owner; S.Owner_account account; S.Keeper (keeper_id "beta"); external_speaker ]
         })
  ]

let test_json_round_trip () =
  List.iter
    (fun value ->
       match S.of_json (S.to_json value) with
       | Ok decoded -> check speaker "round trip" value decoded
       | Error error -> fail (S.decode_error_to_string error))
    all_speakers

let test_invalid_json_is_rejected () =
  let rejected label json =
    match S.of_json json with
    | Ok _ -> failf "%s was accepted" label
    | Error _ -> ()
  in
  rejected "unknown kind" (`Assoc [ "kind", `String "operator" ]);
  rejected "extra field" (`Assoc [ "kind", `String "owner"; "note", `String "x" ]);
  rejected "non-canonical keeper id"
    (`Assoc [ "kind", `String "keeper"; "keeper_id", `String "Beta" ]);
  rejected "missing external user fields"
    (`Assoc [ "kind", `String "external"; "channel", `String "slack" ]);
  rejected "missing owner's account user fields"
    (`Assoc [ "kind", `String "owner_account"; "channel", `String "slack" ]);
  rejected "missing guest user fields"
    (`Assoc [ "kind", `String "guest"; "channel", `String "slack" ]);
  rejected "agent session without a name" (`Assoc [ "kind", `String "agent_session" ]);
  rejected "unknown host prompt"
    (`Assoc
        [ "kind", `String "host_prompt"
        ; "host_prompt", `String "scheduled_wake"
        ; "answered_asks", `List []
        ]);
  rejected "host prompt quoting a host prompt"
    (`Assoc
        [ "kind", `String "host_prompt"
        ; "host_prompt", `String "autonomous_wake"
        ; "answered_asks", `List [ S.to_json (S.Host_prompt (S.Autonomous_wake { answered_asks = [] })) ]
        ]);
  rejected "request sent again without who asked"
    (`Assoc [ "kind", `String "host_prompt"; "host_prompt", `String "request_sent_again" ]);
  let replay fields =
    `Assoc
      ([ "kind", `String "host_prompt"
       ; "host_prompt", `String "request_sent_again"
       ; "requested_by", S.to_json (S.Person S.Owner)
       ] @ fields)
  in
  let digest =
    let valid = S.to_json (S.sent_again ~requested_by:S.Owner ~request:"x") in
    "request_sha256", Yojson.Safe.Util.member "request_sha256" valid
  in
  rejected "missing prefix digest" (replay [ "request_bytes", `Int 1 ]);
  rejected "missing prefix length" (replay [ digest ]);
  rejected "negative prefix length" (replay [ "request_bytes", `Int (-1); digest ]);
  rejected "invalid prefix digest" (replay [ "request_bytes", `Int 1; "request_sha256", `String "" ]);
  rejected "request sent again for a host prompt"
    (`Assoc
        [ "kind", `String "host_prompt"
        ; "host_prompt", `String "request_sent_again"
        ; "requested_by", S.to_json (S.Host_prompt S.Official_client_resume)
        ]);
  rejected "not an object" (`String "owner")

let classification_label = function
  | S.Absent -> "absent"
  | S.Present _ -> "present"
  | S.Invalid _ -> "invalid"
  | S.Duplicate -> "duplicate"

let test_classify () =
  let owner = S.Person S.Owner in
  check string "no entry" "absent" (classification_label (S.classify []));
  check string "other keys only" "absent"
    (classification_label (S.classify [ "agent_core.agent_run_boundary.v1", `Bool true ]));
  (match S.classify (S.metadata owner) with
   | S.Present decoded -> check speaker "stamped" owner decoded
   | other -> failf "expected present, got %s" (classification_label other));
  check string "two entries" "duplicate"
    (classification_label (S.classify (S.metadata owner @ S.metadata owner)));
  check string "undecodable payload" "invalid"
    (classification_label
       (S.classify [ Agent_core.Types.Input_speaker.entry (`String "owner") ]))

let test_checkpoint_round_trip () =
  let wake =
    S.Host_prompt (S.Autonomous_wake { answered_asks = [ S.Owner ] })
  in
  let stamped =
    Agent_core.Types.make_message ~metadata:(S.metadata wake) ~role:Agent_core.Types.User
      [ Agent_core.Types.Text "wake" ]
  in
  let checkpoint : Agent_core.Checkpoint.t =
    { (Masc.Keeper_context_runtime.checkpoint_of_context
         (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"system"))
      with messages = [ stamped; Agent_core.Types.user_msg "before the speaker existed" ] }
  in
  match
    checkpoint |> Agent_core.Checkpoint.to_json |> Yojson.Safe.to_string
    |> Yojson.Safe.from_string |> Agent_core.Checkpoint.of_json
  with
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok reloaded ->
    (match reloaded.messages with
     | [ first; second ] ->
       check bool "stamped message is unchanged" true (first = stamped);
       (match S.classify first.metadata with
        | S.Present decoded -> check speaker "speaker survives" wake decoded
        | other -> failf "expected present, got %s" (classification_label other));
       check string "old message stays unknown" "absent"
         (classification_label (S.classify second.metadata))
     | messages -> failf "expected two messages, got %d" (List.length messages))

(* One account as the owner's, as a guest's and as an ordinary chat speaker's
   is three different speakers, on the wire and in the header the model reads. *)
let test_an_account_keeps_its_kind () =
  let kinds =
    [ "owner_account", S.Person (S.Owner_account account)
    ; "guest", S.Person (S.Guest account)
    ; "external", S.Person (S.External account)
    ]
  in
  List.iter
    (fun (kind, value) ->
      check string "wire kind" kind
        Yojson.Safe.Util.(S.to_json value |> member "kind" |> to_string);
      check string "header" (kind ^ {|{channel="slack",user_id="U042",user_name="Kim Lee"}|})
        (S.header_value (S.Present value));
      check (list string) (kind ^ " is no other speaker") [ kind ]
        (List.filter_map
           (fun (other, compared) -> if S.equal value compared then Some other else None)
           kinds))
    kinds

let test_ask_responder () =
  let responder surface =
    { Masc.Keeper_ask.surface; actor_id = Some "actor-1"; display_name = Some "Park" }
  in
  check bool "dashboard answer is the owner" true
    (S.equal (S.Person S.Owner)
       (S.Person (S.of_ask_responder (responder (Masc.Surface_ref.Dashboard { session_id = None })))));
  let answered = { S.channel = "slack"; user_id = Some "actor-1"; user_name = Some "Park" } in
  check speaker "a Slack answer is the owner's account, the only one that can give it"
    (S.Person (S.Owner_account answered))
    (S.Person
       (S.of_ask_responder
          (responder
             (Masc.Surface_ref.Slack
                { team_id = Some "T1"; channel_id = "D1"; channel_name = None; thread_ts = None }))));
  check speaker "a Discord answer is from whoever opened the turn"
    (S.Person (S.External { answered with S.channel = "discord" }))
    (S.Person
       (S.of_ask_responder
          (responder
             (Masc.Surface_ref.Discord
                { guild_id = Some "G1"
                ; channel_id = "C1"
                ; channel_name = None
                ; parent_channel_id = None
                ; thread_id = None
                }))));
  check bool "agent-surface answer is external, never a guessed Keeper" true
    (S.equal
       (S.Person
          (S.External { S.channel = "agent"; user_id = Some "actor-1"; user_name = Some "Park" }))
       (S.Person (S.of_ask_responder (responder Masc.Surface_ref.Agent))))

let () =
  run "keeper_input_speaker"
    [ ( "codec"
      , [ test_case "every speaker round-trips" `Quick test_json_round_trip
        ; test_case "invalid payloads are rejected" `Quick test_invalid_json_is_rejected
        ; test_case "classify" `Quick test_classify
        ; test_case "an account keeps its kind" `Quick test_an_account_keeps_its_kind
        ] )
    ; ( "checkpoint"
      , [ test_case "the entry survives a checkpoint round trip" `Quick
            test_checkpoint_round_trip
        ] )
    ; ( "ask", [ test_case "responder surface decides the person" `Quick test_ask_responder ] )
    ]
