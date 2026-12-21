(* Checks for the body of a Slack guest record: the bytes it writes, that it
   reads back what it wrote, every way a body fails to be one, the Slack
   channel ids it accepts, and a record that carries it. No files, clock, or
   network. *)

open Authz_types
module E = Authz_slack_guest_event

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture id rejected"
;;

let grant_of text = get (Slack_guest_grant_id.of_string text)
let first = grant_of "guest-1"
let luna = get (Engine_name.of_string "luna")
let team = get (Slack_team_id.of_string "T0TEAM1")
let slack_guest = get (Slack_user_id.of_string "U0GUEST1")
let general = get (Slack_channel_id.of_string "C0GENERAL")
let person = E.Person { team_id = team; slack_user_id = slack_guest }
let channel = E.Channel { team_id = team; channel_id = general }

let granted ?(grant_id = first) ?(engine_name = luna) ?(subject = person) () =
  E.Granted { grant_id; engine_name; subject }
;;

let revoked = E.Revoked { grant_id = first }

let body_of_json json =
  match Authz_body.of_yojson json with
  | Ok body -> body
  | Error error -> Alcotest.failf "fixture body refused: %s" (Authz_body.error_to_string error)
;;

let to_body_exn t =
  match E.to_body t with
  | Ok body -> body
  | Error error -> Alcotest.failf "the body was refused: %s" (Authz_body.error_to_string error)
;;

(* Two events are the same when they write the same bytes: the body names
   every member of the event. *)
let same a b = String.equal (Authz_body.to_string (to_body_exn a)) (Authz_body.to_string (to_body_exn b))

let id_error_name : Authz_id.error -> string = function
  | Authz_id.Empty -> "empty"
  | Authz_id.Too_long -> "too long"
  | Authz_id.Invalid_byte { index } -> Printf.sprintf "invalid byte %d" index
  | Authz_id.Path_segment -> "path segment"
;;

(* ---- the Slack channel id ---- *)

(* A channel id reads as a team id and a user id do: capital ASCII letters
   and digits, up to 64 bytes. *)
let channel_ids () =
  let read text =
    match Slack_channel_id.of_string text with
    | Ok _ -> "ok"
    | Error error -> id_error_name error
  in
  List.iter
    (fun (name, text, expected) -> Alcotest.(check string) name expected (read text))
    [ "a public channel", "C0GENERAL", "ok"
    ; "a private channel", "G0SECRET", "ok"
    ; "a direct message", "D0DIRECT", "ok"
    ; "the longest", String.make 64 'C', "ok"
    ; "empty", "", "empty"
    ; "one byte too long", String.make 65 'C', "too long"
    ; "lower case", "c0general", "invalid byte 0"
    ; "a hash mark", "#general", "invalid byte 0"
    ; "a path segment", "..", "invalid byte 0"
    ];
  Alcotest.(check string) "the id reads back" "C0GENERAL" (Slack_channel_id.to_string general)
;;

(* ---- the body ---- *)

let bytes_of_the_body () =
  Alcotest.(check string)
    "granted to a person"
    {|{"event":"granted","grant_id":"guest-1","engine_name":"luna","team_id":"T0TEAM1","slack_user_id":"U0GUEST1"}|}
    (Authz_body.to_string (to_body_exn (granted ())));
  Alcotest.(check string)
    "granted to a channel"
    {|{"event":"granted_channel","grant_id":"guest-1","engine_name":"luna","team_id":"T0TEAM1","channel_id":"C0GENERAL"}|}
    (Authz_body.to_string (to_body_exn (granted ~subject:channel ())));
  Alcotest.(check string)
    "revoked"
    {|{"event":"revoked","grant_id":"guest-1"}|}
    (Authz_body.to_string (to_body_exn revoked))
;;

let a_body_reads_back () =
  let bodies =
    [ granted ()
    ; granted ~subject:channel ()
    ; granted ~grant_id:(grant_of "A.b_c:d-e") ()
    ; granted ~grant_id:(grant_of (String.make Authz_id.max_length 'g')) ()
    ; granted ~engine_name:(get (Engine_name.of_string "worker-keeper")) ()
    ; granted
        ~subject:
          (E.Channel
             { team_id = get (Slack_team_id.of_string "E0ORG1")
             ; channel_id = get (Slack_channel_id.of_string (String.make 64 'G'))
             })
        ()
    ; revoked
    ; E.Revoked { grant_id = grant_of "guest-2" }
    ]
  in
  List.iter
    (fun t ->
      match E.of_body (to_body_exn t) with
      | Ok back -> Alcotest.(check bool) (Authz_body.to_string (to_body_exn t)) true (same t back)
      | Error error -> Alcotest.failf "refused: %s" (E.error_to_string error))
    bodies
;;

(* The duplicate check of a grant compares subjects: a person and a channel
   differ even when their ids read the same, and every id counts. *)
let subjects_are_told_apart () =
  Alcotest.(check bool) "itself" true (E.equal_subject person person);
  Alcotest.(check bool) "a channel itself" true (E.equal_subject channel channel);
  List.iter
    (fun (name, a, b) -> Alcotest.(check bool) name false (E.equal_subject a b))
    [ ( "another workspace"
      , person
      , E.Person { team_id = get (Slack_team_id.of_string "T0TEAM2"); slack_user_id = slack_guest } )
    ; ( "another Slack user"
      , person
      , E.Person { team_id = team; slack_user_id = get (Slack_user_id.of_string "U0OTHER1") } )
    ; ( "another channel"
      , channel
      , E.Channel { team_id = team; channel_id = get (Slack_channel_id.of_string "C0RANDOM") } )
    ; ( "a channel of another workspace"
      , channel
      , E.Channel { team_id = get (Slack_team_id.of_string "T0TEAM2"); channel_id = general } )
    ; ( "a person and a channel of the same text"
      , E.Person { team_id = team; slack_user_id = get (Slack_user_id.of_string "C0GENERAL") }
      , channel )
    ]
;;

(* ---- the bodies that are not Slack guest records ---- *)

let error_name : E.error -> string = function
  | E.Not_an_object -> "not an object"
  | E.Unknown_event label -> Printf.sprintf "unknown event %S" label
  | E.Wrong_members -> "wrong members"
  | E.Invalid_grant_id error -> "invalid grant id: " ^ id_error_name error
  | E.Invalid_engine_name error -> "invalid engine name: " ^ id_error_name error
  | E.Invalid_team_id error -> "invalid team id: " ^ id_error_name error
  | E.Invalid_owner_link error -> "invalid owner link: " ^ id_error_name error
  | E.Invalid_slack_user_id error -> "invalid slack user id: " ^ id_error_name error
  | E.Invalid_channel_id error -> "invalid channel id: " ^ id_error_name error
;;

let granted_members
  ?(event = "granted")
  ?(grant = `String "guest-1")
  ?(keeper = `String "luna")
  ?(team = `String "T0TEAM1")
  ?(last = "slack_user_id")
  ?(guest = `String "U0GUEST1")
  ()
  =
  [ "event", `String event; "grant_id", grant; "engine_name", keeper; "team_id", team; last, guest ]
;;

let channel_members ?grant ?keeper ?team ?(channel = `String "C0GENERAL") () =
  granted_members ~event:"granted_channel" ?grant ?keeper ?team ~last:"channel_id" ~guest:channel ()
;;

let without name members = List.filter (fun (member, _) -> member <> name) members

let refusals =
  [ "null", `Null, "not an object"
  ; "a string", `String "granted", "not an object"
  ; "a list", `List [ `String "granted" ], "not an object"
  ; "an empty object", `Assoc [], "wrong members"
  ; ( "event is not first"
    , `Assoc [ "grant_id", `String "guest-1"; "event", `String "revoked" ]
    , "wrong members" )
  ; "event is not a string", `Assoc [ "event", `Int 1; "grant_id", `String "guest-1" ], "wrong members"
  ; ( "an unknown event"
    , `Assoc [ "event", `String "regranted"; "grant_id", `String "guest-1" ]
    , {|unknown event "regranted"|} )
  ; ( "an event of a Slack link"
    , `Assoc [ "event", `String "unlinked"; "link_id", `String "link-1" ]
    , {|unknown event "unlinked"|} )
  ; "an event label in another case", `Assoc [ "event", `String "Granted" ], {|unknown event "Granted"|}
  ; "revoked with no grant", `Assoc [ "event", `String "revoked" ], "wrong members"
  ; ( "revoked with a Keeper"
    , `Assoc [ "event", `String "revoked"; "grant_id", `String "guest-1"; "engine_name", `String "luna" ]
    , "wrong members" )
  ; "revoked with a grant that is a number", `Assoc [ "event", `String "revoked"; "grant_id", `Int 1 ], "wrong members"
  ; ( "revoked with an empty grant"
    , `Assoc [ "event", `String "revoked"; "grant_id", `String "" ]
    , "invalid grant id: empty" )
  ; "granted with no Slack user", `Assoc (without "slack_user_id" (granted_members ())), "wrong members"
  ; "granted with no Keeper", `Assoc (without "engine_name" (granted_members ())), "wrong members"
  ; "granted with its members in another order", `Assoc (List.rev (granted_members ())), "wrong members"
  ; "granted with a channel id", `Assoc (granted_members ~last:"channel_id" ()), "wrong members"
  ; ( "granted_channel with a Slack user id"
    , `Assoc (granted_members ~event:"granted_channel" ())
    , "wrong members" )
  ; ( "granted with the Keeper and the team swapped"
    , `Assoc
        [ "event", `String "granted"
        ; "grant_id", `String "guest-1"
        ; "team_id", `String "T0TEAM1"
        ; "engine_name", `String "luna"
        ; "slack_user_id", `String "U0GUEST1"
        ]
    , "wrong members" )
  ; "granted with another member", `Assoc (granted_members () @ [ "kind", `String "person" ]), "wrong members"
  ; "granted with a team that is a number", `Assoc (granted_members ~team:(`Int 1) ()), "wrong members"
  ; "granted with a Slack user that is null", `Assoc (granted_members ~guest:`Null ()), "wrong members"
  ; "granted with a Keeper that is a list", `Assoc (granted_members ~keeper:(`List []) ()), "wrong members"
  ; "granted_channel with a channel that is a bool", `Assoc (channel_members ~channel:(`Bool true) ()), "wrong members"
  ; "granted with a grant that is a path segment", `Assoc (granted_members ~grant:(`String "..") ()), "invalid grant id: path segment"
  ; "granted with an empty Keeper", `Assoc (granted_members ~keeper:(`String "") ()), "invalid engine name: empty"
  ; "granted with a lower case team", `Assoc (granted_members ~team:(`String "t0team1") ()), "invalid team id: invalid byte 0"
  ; ( "granted with a lower case Slack user"
    , `Assoc (granted_members ~guest:(`String "U0guest1") ())
    , "invalid slack user id: invalid byte 2" )
  ; ( "granted_channel with a channel of 65 bytes"
    , `Assoc (channel_members ~channel:(`String (String.make 65 'C')) ())
    , "invalid channel id: too long" )
  ; ( "granted_channel with a channel named by its name"
    , `Assoc (channel_members ~channel:(`String "#general") ())
    , "invalid channel id: invalid byte 0" )
  ; ( "an invalid grant comes before an invalid Keeper"
    , `Assoc (granted_members ~grant:(`String "") ~keeper:(`String "") ())
    , "invalid grant id: empty" )
  ; ( "an invalid Keeper comes before an invalid team"
    , `Assoc (granted_members ~keeper:(`String "") ~team:(`String "") ())
    , "invalid engine name: empty" )
  ; ( "an invalid team comes before an invalid channel"
    , `Assoc (channel_members ~team:(`String "") ~channel:(`String "") ())
    , "invalid team id: empty" )
  ]
;;

let a_body_that_is_not_a_slack_guest_record_is_refused () =
  List.iter
    (fun (name, json, expected) ->
      match E.of_body (body_of_json json) with
      | Ok _ -> Alcotest.failf "%s was read as a Slack guest record" name
      | Error error -> Alcotest.(check string) name expected (error_name error))
    refusals
;;

(* ---- the body in a record ---- *)

module R = Authz_record

let a_record_carries_the_body () =
  let author = Authz_records.Author.Authenticated (Principal.Human (get (User_id.of_string "alice"))) in
  List.iter
    (fun t ->
      match R.make ~head:R.genesis ~at_ms:1000 ~author ~kind:R.Kind.Slack_guest ~body:(to_body_exn t) with
      | Error (R.Author_not_admitted _) -> Alcotest.fail "a principal may write a Slack guest record"
      | Ok record ->
        (match R.of_line ~head:R.genesis (R.to_line record) with
         | Error error -> Alcotest.failf "the line is not read back: %s" (R.decode_error_to_string error)
         | Ok read ->
           Alcotest.(check string) "the kind" "slack_guest" (R.Kind.to_string read.R.kind);
           (match E.of_body read.R.body with
            | Ok back -> Alcotest.(check bool) "the body" true (same t back)
            | Error error -> Alcotest.failf "refused: %s" (E.error_to_string error))))
    [ granted (); granted ~subject:channel (); revoked ]
;;

(* A grant belongs to the person who may change its Keeper; no system author
   and not the local operator writes one. *)
let no_other_author_may_write_one () =
  List.iter
    (fun (name, author) ->
      match R.make ~head:R.genesis ~at_ms:1000 ~author ~kind:R.Kind.Slack_guest ~body:(to_body_exn revoked) with
      | Error (R.Author_not_admitted _) -> ()
      | Ok _ -> Alcotest.failf "%s wrote a Slack guest record" name)
    [ "the local operator", Authz_records.Author.Local_operator
    ; "system cron", Authz_records.Author.System_cron
    ; "system maintenance", Authz_records.Author.System_maintenance
    ]
;;

let () =
  Alcotest.run
    "authz_slack_guest_event"
    [ "slack channel ids", [ Alcotest.test_case "alphabet and length" `Quick channel_ids ]
    ; ( "body"
      , [ Alcotest.test_case "bytes" `Quick bytes_of_the_body
        ; Alcotest.test_case "reads back" `Quick a_body_reads_back
        ; Alcotest.test_case "subjects" `Quick subjects_are_told_apart
        ; Alcotest.test_case "refused" `Quick a_body_that_is_not_a_slack_guest_record_is_refused
        ] )
    ; ( "record"
      , [ Alcotest.test_case "carries the body" `Quick a_record_carries_the_body
        ; Alcotest.test_case "other authors" `Quick no_other_author_may_write_one
        ] )
    ]
;;
