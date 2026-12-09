(* The parts the patchbay GraphQL shows for a jack come from the grammar's
   parse, never from splitting the jack string again. *)

module Parts = Masc.Graphql_patchbay_jack_parts
module FC = Patchbay_first_class

let parse_out raw =
  match FC.parse_out_jack raw with
  | Ok jack -> jack
  | Error e -> Alcotest.failf "grammar refused %s: %s" raw e

let parse_in raw =
  match FC.parse_in_jack raw with
  | Ok jack -> jack
  | Error e -> Alcotest.failf "grammar refused %s: %s" raw e

let distinct_names ~what names =
  Alcotest.(check int)
    (what ^ " names are distinct")
    (List.length names)
    (List.length (List.sort_uniq String.compare names))

let test_enum_names_are_distinct () =
  distinct_names ~what:"module kind"
    (List.map Parts.module_kind_name Parts.all_of_module_kind);
  distinct_names ~what:"out port"
    (List.map Parts.out_port_kind_name Parts.all_of_out_port_kind);
  distinct_names ~what:"in port"
    (List.map Parts.in_port_kind_name Parts.all_of_in_port_kind)

type out_seen = {
  kind : string;
  name : string option;
  addon : (string * string) option;
  port : string;
  argument : string option;
}

let out_seen raw =
  let jack = parse_out raw in
  {
    kind = Parts.module_kind_name (Parts.module_kind_of_addr jack.FC.owner);
    name = Parts.module_name jack.FC.owner;
    addon = Parts.addon_ids jack.FC.owner;
    port = Parts.out_port_kind_name (Parts.out_port_kind jack.FC.port);
    argument = Parts.out_port_argument jack.FC.port;
  }

let check_out raw ~kind ?name ?addon ~port ?argument () =
  let seen = out_seen raw in
  Alcotest.(check string) (raw ^ " module kind") kind seen.kind;
  Alcotest.(check (option string)) (raw ^ " module name") name seen.name;
  Alcotest.(check (option (pair string string)))
    (raw ^ " add-on ids") addon seen.addon;
  Alcotest.(check string) (raw ^ " port") port seen.port;
  Alcotest.(check (option string)) (raw ^ " argument") argument seen.argument

(* [completed] ends a Goal jack and a schedule jack alike; the parts tell the
   two apart because they come from the parsed port, not its spelling. *)
let test_out_jacks_come_out_in_parts () =
  check_out "goal:g-1.out.executing" ~kind:"GOAL" ~name:"g-1"
    ~port:"GOAL_EXECUTING" ();
  check_out "domain:goals.out.completed" ~kind:"GOAL" ~port:"GOAL_COMPLETED"
    ();
  check_out "schedule:nightly.out.completed" ~kind:"SCHEDULE" ~name:"nightly"
    ~port:"SCHEDULE_COMPLETED" ();
  check_out "domain:tasks.out.task_submitted" ~kind:"TASKS"
    ~port:"TASK_SUBMITTED" ();
  check_out "addon:run-1/inst-1.out.action_completed:send" ~kind:"ADDON"
    ~addon:("run-1", "inst-1") ~port:"ADDON_ACTION_COMPLETED" ~argument:"send"
    ();
  check_out "addon:run-1/inst-1.out.digest" ~kind:"ADDON"
    ~addon:("run-1", "inst-1") ~port:"ADDON_OUTPUT" ~argument:"digest" ();
  check_out "utility:pick.out.branch:yes" ~kind:"UTILITY" ~name:"pick"
    ~port:"SWITCH_BRANCH" ~argument:"yes" ()

let check_in raw ~kind ?name ~port ?argument ?quorum () =
  let jack = parse_in raw in
  Alcotest.(check string)
    (raw ^ " module kind") kind
    (Parts.module_kind_name (Parts.module_kind_of_addr jack.FC.target));
  Alcotest.(check (option string))
    (raw ^ " module name") name (Parts.module_name jack.FC.target);
  Alcotest.(check string)
    (raw ^ " port") port
    (Parts.in_port_kind_name (Parts.in_port_kind jack.FC.port));
  Alcotest.(check (option string))
    (raw ^ " argument") argument
    (Parts.in_port_argument jack.FC.port);
  Alcotest.(check (option int))
    (raw ^ " quorum") quorum
    (Parts.in_port_quorum jack.FC.port)

let test_in_jacks_come_out_in_parts () =
  check_in "keeper:alice.in.inbox" ~kind:"KEEPER" ~name:"alice"
    ~port:"KEEPER_INBOX" ();
  check_in "group:builders.in.quorum:2" ~kind:"GROUP" ~name:"builders"
    ~port:"GROUP_QUORUM" ~quorum:2 ();
  check_in "addon:run-1/inst-1.in.act:send" ~kind:"ADDON" ~port:"ADDON_ACT"
    ~argument:"send" ();
  check_in "utility:join.in.slot:left" ~kind:"UTILITY" ~name:"join"
    ~port:"UTILITY_SLOT" ~argument:"left" ()

let () =
  Alcotest.run "Graphql_patchbay_jack_parts"
    [
      ( "parts",
        [
          Alcotest.test_case "enum names are distinct" `Quick
            test_enum_names_are_distinct;
          Alcotest.test_case "out jacks come out in parts" `Quick
            test_out_jacks_come_out_in_parts;
          Alcotest.test_case "in jacks come out in parts" `Quick
            test_in_jacks_come_out_in_parts;
        ] );
    ]
