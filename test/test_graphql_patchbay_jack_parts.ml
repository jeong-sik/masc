(* The parts the patchbay GraphQL shows for a jack come from the grammar's
   parse, never from splitting the jack string again.

   One row per grammar constructor: every out port, every in port and every
   module kind with each of its address forms. The rows are read back through
   a schema built from [make_types], so a wrong mapping and a wrong resolver
   both fail. A new constructor needs a row: the coverage checks compare the
   names in the rows with every enum value. *)

module Parts = Masc.Graphql_patchbay_jack_parts
module FC = Patchbay_first_class
module Schema = Masc.Gql_field_error.Schema

type module_seen = {
  kind : string;
  name : string option;
  addon : (string * string) option;
}

let keeper = { kind = "KEEPER"; name = Some "alice"; addon = None }
let group = { kind = "GROUP"; name = Some "builders"; addon = None }
let one_goal = { kind = "GOAL"; name = Some "g-1"; addon = None }
let every_goal = { kind = "GOAL"; name = None; addon = None }
let tasks = { kind = "TASKS"; name = None; addon = None }
let verifier = { kind = "VERIFIER"; name = None; addon = None }
let fusion = { kind = "FUSION"; name = Some "joj"; addon = None }
let sub_board = { kind = "BOARD"; name = Some "ops"; addon = None }
let every_board = { kind = "BOARD"; name = None; addon = None }
let schedule = { kind = "SCHEDULE"; name = Some "radio-clock"; addon = None }
let addon = { kind = "ADDON"; name = None; addon = Some ("run-1", "inst-1") }
let tool = { kind = "TOOL"; name = Some "masc_transition"; addon = None }
let pick = { kind = "UTILITY"; name = Some "pick"; addon = None }
let imp_guest = { kind = "WALK"; name = Some "imp-guest"; addon = None }

type out_row = {
  out_jack : string;
  out_module : module_seen;
  out_port : string;
  out_argument : string option;
}

let out_row ?argument out_jack out_module out_port =
  { out_jack; out_module; out_port; out_argument = argument }

let out_rows =
  [
    out_row "keeper:alice.out.all" keeper "ALL";
    out_row "keeper:alice.out.turn_closed" keeper "TURN_CLOSED";
    out_row "keeper:alice.out.approval_requested" keeper "APPROVAL_REQUESTED";
    out_row "group:builders.out.approval_approved" group "APPROVAL_APPROVED";
    out_row "keeper:alice.out.approval_rejected" keeper "APPROVAL_REJECTED";
    out_row "domain:tasks.out.task_submitted" tasks "TASK_SUBMITTED";
    out_row "domain:tasks.out.task_created" tasks "TASK_CREATED";
    out_row "domain:tasks.out.task_claimed" tasks "TASK_CLAIMED";
    out_row "domain:tasks.out.task_started" tasks "TASK_STARTED";
    out_row "domain:tasks.out.task_done" tasks "TASK_DONE";
    out_row "domain:tasks.out.task_cancelled" tasks "TASK_CANCELLED";
    out_row "domain:verifier.out.verdict_approved" verifier "VERDICT_APPROVED";
    out_row "domain:verifier.out.verdict_rejected" verifier "VERDICT_REJECTED";
    out_row "domain:verifier.out.verdict_stopped" verifier "VERDICT_STOPPED";
    out_row "group:builders.out.all_idle" group "GROUP_ALL_IDLE";
    out_row "goal:g-1.out.phase_changed" one_goal "GOAL_PHASE_CHANGED";
    out_row "goal:g-1.out.executing" one_goal "GOAL_EXECUTING";
    out_row "goal:g-1.out.verifying" one_goal "GOAL_VERIFYING";
    out_row "goal:g-1.out.awaiting_confirmation" one_goal
      "GOAL_AWAITING_CONFIRMATION";
    out_row "domain:goals.out.completed" every_goal "GOAL_COMPLETED";
    out_row "goal:g-1.out.blocked" one_goal "GOAL_BLOCKED";
    out_row "goal:g-1.out.paused" one_goal "GOAL_PAUSED";
    out_row "goal:g-1.out.dropped" one_goal "GOAL_DROPPED";
    out_row "goal:g-1.out.criterion_reviewed" one_goal
      "GOAL_CRITERION_REVIEWED";
    out_row "fusion:joj.out.settled" fusion "FUSION_SETTLED";
    out_row "fusion:joj.out.degraded" fusion "FUSION_DEGRADED";
    out_row "board:ops.out.post_published" sub_board "BOARD_POST_PUBLISHED";
    out_row "domain:board.out.comment_published" every_board
      "BOARD_COMMENT_PUBLISHED";
    out_row "board:ops.out.upvoted" sub_board "BOARD_UPVOTED";
    out_row "schedule:radio-clock.out.tick" schedule "SCHEDULE_TICK";
    out_row "addon:run-1/inst-1.out.digest" addon "ADDON_OUTPUT"
      ~argument:"digest";
    out_row "addon:run-1/inst-1.out.action_completed:send" addon
      "ADDON_ACTION_COMPLETED" ~argument:"send";
    out_row "tool:masc_transition.out.called" tool "TOOL_CALLED";
    out_row "tool:masc_transition.out.succeeded" tool "TOOL_SUCCEEDED";
    out_row "tool:masc_transition.out.failed" tool "TOOL_FAILED";
    out_row "utility:pick.out.fire" pick "UTILITY_FIRE";
    out_row "utility:pick.out.branch:yes" pick "SWITCH_BRANCH" ~argument:"yes";
    out_row "walk:imp-guest.out.answered" imp_guest "WALK_ANSWERED";
    out_row "walk:imp-guest.out.blocked" imp_guest "WALK_BLOCKED";
    out_row "walk:imp-guest.out.failed" imp_guest "WALK_FAILED";
    out_row "group:builders.out.check_passed" group "CHECK_PASSED";
    out_row "keeper:alice.out.check_failed" keeper "CHECK_FAILED";
    out_row "group:builders.out.check_stopped" group "CHECK_STOPPED";
    out_row "keeper:alice.out.check_invalid" keeper "CHECK_INVALID";
    out_row "keeper:alice.out.connector_message" keeper "CONNECTOR_MESSAGE";
    out_row "keeper:alice.out.owner_mention" keeper "OWNER_MENTION";
    out_row "keeper:alice.out.connector_answer" keeper "CONNECTOR_ANSWER";
    out_row "keeper:alice.out.tool_input" keeper "TOOL_INPUT";
  ]

type in_row = {
  in_jack : string;
  in_module : module_seen;
  in_port : string;
  in_argument : string option;
  quorum : int option;
}

let in_row ?argument ?quorum in_jack in_module in_port =
  { in_jack; in_module; in_port; in_argument = argument; quorum }

let in_rows =
  [
    in_row "keeper:alice.in.inbox" keeper "KEEPER_INBOX";
    in_row "group:builders.in.dispatch_one" group "GROUP_DISPATCH_ONE";
    in_row "group:builders.in.route_owner" group "GROUP_ROUTE_OWNER";
    in_row "group:builders.in.broadcast" group "GROUP_BROADCAST";
    in_row "group:builders.in.quorum:2" group "GROUP_QUORUM" ~quorum:2;
    in_row "fusion:joj.in.deliberate" fusion "FUSION_DELIBERATE";
    in_row "addon:run-1/inst-1.in.refresh" addon "ADDON_REFRESH";
    in_row "addon:run-1/inst-1.in.act:send" addon "ADDON_ACT"
      ~argument:"send";
    in_row "utility:pick.in.trigger" pick "UTILITY_TRIGGER";
    in_row "walk:imp-guest.in.run" imp_guest "WALK_RUN";
    in_row "keeper:alice.in.connector_turn" keeper "CONNECTOR_TURN";
    in_row "keeper:alice.in.connector_reply" keeper "CONNECTOR_REPLY";
    in_row "keeper:alice.in.tool_run" keeper "TOOL_RUN";
  ]

let parse_out raw =
  match FC.parse_out_jack raw with
  | Ok jack -> jack
  | Error e -> Alcotest.failf "grammar refused %s: %s" raw e

let parse_in raw =
  match FC.parse_in_jack raw with
  | Ok jack -> jack
  | Error e -> Alcotest.failf "grammar refused %s: %s" raw e

let sorted names = List.sort_uniq String.compare names

let check_names_cover ~what ~rows ~all =
  Alcotest.(check (list string))
    (what ^ ": the rows name every enum value")
    (sorted all) (sorted rows);
  Alcotest.(check int)
    (what ^ ": enum values are distinct")
    (List.length all)
    (List.length (sorted all))

let test_rows_cover_every_constructor () =
  check_names_cover ~what:"out port"
    ~rows:(List.map (fun r -> r.out_port) out_rows)
    ~all:(List.map Parts.out_port_kind_name Parts.all_of_out_port_kind);
  check_names_cover ~what:"in port"
    ~rows:(List.map (fun r -> r.in_port) in_rows)
    ~all:
      (List.map Parts.in_port_kind_name
         Masc.Patchbay_offered_in_jacks.all_of_in_port_kind);
  check_names_cover ~what:"module kind"
    ~rows:
      (List.map (fun r -> r.out_module.kind) out_rows
      @ List.map (fun r -> r.in_module.kind) in_rows)
    ~all:(List.map Parts.module_kind_name Parts.all_of_module_kind)

let schema =
  let types : unit Parts.types = Parts.make_types () in
  Schema.schema
    [
      Schema.field "outJacks"
        ~typ:
          (Schema.non_null
             (Schema.list (Schema.non_null types.Parts.out_jack_parts_typ)))
        ~args:Schema.Arg.[]
        ~resolve:(fun _ () -> List.map (fun r -> parse_out r.out_jack) out_rows);
      Schema.field "inJacks"
        ~typ:
          (Schema.non_null
             (Schema.list (Schema.non_null types.Parts.in_jack_parts_typ)))
        ~args:Schema.Arg.[]
        ~resolve:(fun _ () -> List.map (fun r -> parse_in r.in_jack) in_rows);
    ]

let query =
  {|{
      outJacks { module { kind address name runId installationId } port argument }
      inJacks { module { kind address name runId installationId } port argument quorum }
    }|}

let execute () =
  match Graphql_parser.parse query with
  | Error e -> Alcotest.failf "query does not parse: %s" e
  | Ok doc -> (
      match Schema.execute schema () doc with
      | Ok (`Response json) -> json
      | Ok (`Stream _) -> Alcotest.fail "query answered with a stream"
      | Error e -> Alcotest.failf "query failed: %s" (Yojson.Basic.to_string e))

let member key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with Some v -> v | None -> `Null)
  | other ->
      Alcotest.failf "expected an object for %s, got %s" key
        (Yojson.Basic.to_string other)

let string_opt = function
  | `Null -> None
  | `String s -> Some s
  | other -> Alcotest.failf "expected a string, got %s" (Yojson.Basic.to_string other)

let int_opt = function
  | `Null -> None
  | `Int n -> Some n
  | other -> Alcotest.failf "expected an int, got %s" (Yojson.Basic.to_string other)

let list = function
  | `List items -> items
  | other -> Alcotest.failf "expected a list, got %s" (Yojson.Basic.to_string other)

(* The address is the jack up to its direction marker. *)
let address_of ~marker jack =
  let rec find i =
    if i + String.length marker > String.length jack then
      Alcotest.failf "%s has no %s" jack marker
    else if String.equal (String.sub jack i (String.length marker)) marker then i
    else find (i + 1)
  in
  String.sub jack 0 (find 0)

let check_module ~jack ~marker expected seen =
  let field key = string_opt (member key seen) in
  Alcotest.(check (option string))
    (jack ^ " kind") (Some expected.kind) (field "kind");
  Alcotest.(check (option string))
    (jack ^ " address")
    (Some (address_of ~marker jack))
    (field "address");
  Alcotest.(check (option string)) (jack ^ " name") expected.name (field "name");
  Alcotest.(check (option string))
    (jack ^ " runId")
    (Option.map fst expected.addon)
    (field "runId");
  Alcotest.(check (option string))
    (jack ^ " installationId")
    (Option.map snd expected.addon)
    (field "installationId")

let check_rows ~what rows seen check =
  Alcotest.(check int)
    (what ^ " rows answered") (List.length rows) (List.length seen);
  List.iter2 check rows seen

let test_every_row_reads_back_through_the_schema () =
  let data = member "data" (execute ()) in
  check_rows ~what:"out" out_rows
    (list (member "outJacks" data))
    (fun row seen ->
      check_module ~jack:row.out_jack ~marker:".out." row.out_module
        (member "module" seen);
      Alcotest.(check (option string))
        (row.out_jack ^ " port") (Some row.out_port)
        (string_opt (member "port" seen));
      Alcotest.(check (option string))
        (row.out_jack ^ " argument") row.out_argument
        (string_opt (member "argument" seen)));
  check_rows ~what:"in" in_rows
    (list (member "inJacks" data))
    (fun row seen ->
      check_module ~jack:row.in_jack ~marker:".in." row.in_module
        (member "module" seen);
      Alcotest.(check (option string))
        (row.in_jack ^ " port") (Some row.in_port)
        (string_opt (member "port" seen));
      Alcotest.(check (option string))
        (row.in_jack ^ " argument") row.in_argument
        (string_opt (member "argument" seen));
      Alcotest.(check (option int))
        (row.in_jack ^ " quorum") row.quorum
        (int_opt (member "quorum" seen)))

let () =
  Alcotest.run "Graphql_patchbay_jack_parts"
    [
      ( "parts",
        [
          Alcotest.test_case "the rows cover every constructor" `Quick
            test_rows_cover_every_constructor;
          Alcotest.test_case "every row reads back through the schema" `Quick
            test_every_row_reads_back_through_the_schema;
        ] );
    ]
