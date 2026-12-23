(** A change of the standing approval rules is announced as
    [approval_rules_changed]. A rule write that leaves the rules as they were
    sends nothing. *)

open Masc
module Rules = Keeper_approval_queue_rules

let temp_dir () =
  let dir = Filename.temp_file "gate-rules-announce-" ".dir" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  dir
;;

let is_rules_changed frame =
  match Sse.data_payload_of_frame frame with
  | Error Sse.Missing_data_payload -> false
  | Ok payload ->
    (match Yojson.Safe.from_string payload with
     | `Assoc fields ->
       List.assoc_opt "type" fields
       = Some (`String Keeper_gate_broadcast.approval_rules_changed_event)
     | _ -> false
     | exception Yojson.Json_error _ -> false)
;;

let input = `Assoc [ "path", `String "/tmp/announced" ]

let upsert ~base_path ~approval_id ~resolution_sequence ~expires_at =
  Rules.upsert_rule ~base_path ~keeper_name:"keeper" ~tool_name:"external-effect" ~input
    ~source_approval_id:approval_id ~resolution_sequence ~expires_at ()
;;

let test_rule_writes_are_announced () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let subscriber_id = Printf.sprintf "gate-rules-announce-%d" (Unix.getpid ()) in
  Fun.protect
    ~finally:(fun () ->
      Sse.unsubscribe_external subscriber_id;
      Fs_compat.remove_tree base_path)
    (fun () ->
       let heard = ref 0 in
       Sse.subscribe_external ~may_read:(fun _ -> true) ~id:subscriber_id
         ~callback:(fun (ev : Sse.external_event) ->
           if is_rules_changed ev.Sse.ext_frame then incr heard)
         ();
       let expect label count =
         Alcotest.(check int) label count !heard;
         heard := 0
       in
       let ok label = function
         | Ok _ -> ()
         | Error error ->
           Alcotest.failf "%s: %s" label (Rules.rule_store_error_to_string error)
       in
       ok "create" (upsert ~base_path ~approval_id:"approval-1" ~resolution_sequence:1 ~expires_at:None);
       expect "a new rule is announced" 1;
       ok "repeat" (upsert ~base_path ~approval_id:"approval-1" ~resolution_sequence:1 ~expires_at:None);
       expect "a repeated approval is not" 0;
       ok "renew"
         (upsert ~base_path ~approval_id:"approval-2" ~resolution_sequence:2
            ~expires_at:(Some 4_102_444_800.0));
       expect "a renewed expiry is announced" 1;
       let rule_id =
         match Rules.list_rules ~base_path () with
         | Ok [ rule ] -> rule.Rules.id
         | Ok rules -> Alcotest.failf "expected one rule, found %d" (List.length rules)
         | Error error ->
           Alcotest.fail (Rules.rule_store_error_to_string error)
       in
       ok "delete" (Rules.delete_rule ~base_path ~id:rule_id ());
       expect "a deleted rule is announced" 1;
       (match Rules.delete_rule ~base_path ~id:rule_id () with
        | Ok _ -> Alcotest.fail "a missing rule was deleted"
        | Error _ -> ());
       expect "a refused delete is not" 0)
;;

let () =
  Alcotest.run "gate_rules_announce"
    [ ( "rules"
      , [ Alcotest.test_case "a rule write that changed the rules is announced" `Quick
            test_rule_writes_are_announced
        ] )
    ]
;;
