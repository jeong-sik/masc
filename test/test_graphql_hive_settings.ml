(* RFC the-registry-knows-who-reads-each-field §3.1: [graphql_hive] has no
   defaults. A missing or non-UUID target turns every Hive feature off; a
   missing or non-positive feature key turns that feature alone off and
   names the key. *)

module S = Graphql_hive_settings

let target = "0b6c0a4e-8f0e-4f7a-9d1c-3e2b1a0f9c8d"

let valid_keys =
  [ S.Registry_url, {|"https://api.graphql-hive.com/graphql"|}
  ; S.Publish_retry_seconds, "300"
  ; S.Publish_timeout_seconds, "55"
  ; S.Usage_url, {|"https://app.graphql-hive.com/usage"|}
  ; S.Usage_interval_seconds, "60"
  ; S.Usage_buffer_records, "50000"
  ; S.Usage_buffer_bytes, "67108864"
  ; S.Usage_client_max_bytes, "256"
  ; S.Usage_timeout_seconds, "10"
  ; S.Cdn_timeout_seconds, "5"
  ; S.Cdn_found_entries, "256"
  ; S.Cdn_missing_entries, "1024"
  ]
;;

let valid_lines = List.map (fun (k, v) -> S.key_name k, v) valid_keys

let section ?(target_line = Printf.sprintf "target = %S" target) lines =
  String.concat
    "\n"
    ("[graphql_hive]" :: target_line :: List.map (fun (k, v) -> k ^ " = " ^ v) lines)
  ^ "\n"
;;

let configured text =
  match S.of_text text with
  | S.Configured c -> c
  | S.Absent -> Alcotest.fail "expected a configured table, got Absent"
  | S.Refused _ -> Alcotest.failf "expected a configured table, got %s" (String.concat "; " (S.problems (S.of_text text)))
;;

let refused text =
  match S.of_text text with
  | S.Refused refusal -> refusal
  | S.Absent | S.Configured _ -> Alcotest.fail "expected every feature off"
;;

let is_on = function
  | S.On _ -> true
  | S.Off _ -> false
;;

let off_keys = function
  | S.On _ -> []
  | S.Off (first, rest) -> List.map (fun (p : S.key_problem) -> S.key_name p.key) (first :: rest)
;;

let contains ~sub text =
  let n = String.length sub in
  let rec at i = i + n <= String.length text && (String.sub text i n = sub || at (i + 1)) in
  at 0
;;

let test_absent () =
  Alcotest.(check bool) "no table is Absent" true (S.of_text "[otel]\n" = S.Absent);
  Alcotest.(check (list string)) "and says nothing" [] (S.problems S.Absent)
;;

let test_all_valid () =
  let c = configured (section valid_lines) in
  Alcotest.(check string) "target" target (S.Target.to_string c.target);
  let on = function
    | S.On value -> value
    | S.Off _ as off -> Alcotest.failf "feature off: %s" (String.concat ", " (off_keys off))
  in
  let p = on c.publish and u = on c.usage and l = on c.cdn_lookup in
  Alcotest.(check string) "registry url" "https://api.graphql-hive.com/graphql"
    (S.Http_url.to_string p.registry_url);
  Alcotest.(check (list int)) "publish" [ 300; 55 ] [ p.retry_seconds; p.timeout_seconds ];
  Alcotest.(check string) "usage url" "https://app.graphql-hive.com/usage"
    (S.Http_url.to_string u.usage_url);
  Alcotest.(check (list int)) "usage" [ 60; 50000; 67108864; 256; 10 ]
    [ u.interval_seconds; u.buffer_records; u.buffer_bytes; u.client_max_bytes; u.send_timeout_seconds ];
  Alcotest.(check (list int)) "cdn lookup" [ 5; 256; 1024 ]
    [ l.fetch_timeout_seconds; l.found_entries; l.missing_entries ];
  Alcotest.(check (list string)) "no problems" [] (S.problems (S.Configured c))
;;

let test_target_refusals () =
  Alcotest.(check bool) "missing target" true
    (refused ("[graphql_hive]\n" ^ String.concat "\n" (List.map (fun (k, v) -> k ^ " = " ^ v) valid_lines))
     = S.Target_missing);
  List.iter
    (fun target_line ->
       Alcotest.(check bool) target_line true
         (refused (section ~target_line valid_lines) = S.Target_not_uuid))
    [ {|target = "acme/project/production"|}
    ; {|target = "0b6c0a4e8f0e4f7a9d1c3e2b1a0f9c8d"|}
    ; {|target = "0b6c0a4e-8f0e-4f7a-9d1c-3e2b1a0f9c8g"|}
      (* 36 characters, all hex or '-', four hyphens, each one place off *)
    ; {|target = "0b6c0a4e8-f0e4-f7a9-d1c3-e2b1a0f9c8d"|}
    ; {|target = " 0b6c0a4e-8f0e-4f7a-9d1c-3e2b1a0f9c8d"|}
    ; {|target = ""|}
    ; "target = 1"
    ];
  Alcotest.(check bool) "upper-case hex is a UUID" true
    (is_on (configured (section ~target_line:(Printf.sprintf "target = %S" (String.uppercase_ascii target)) valid_lines)).publish);
  Alcotest.(check bool) "not a table" true (refused "graphql_hive = 1\n" = S.Not_a_table);
  (match S.of_text "[graphql_hive\n" with
   | S.Refused (S.Unreadable _) -> ()
   | S.Absent | S.Refused _ | S.Configured _ -> Alcotest.fail "unparsable text is Unreadable");
  let problems = S.problems (S.of_text (section ~target_line:"target = 1" valid_lines)) in
  Alcotest.(check bool) "the refusal names target" true
    (List.exists (contains ~sub:"graphql_hive.target") problems)
;;

(* Each key, each kind of bad value: only the feature that owns the key is
   off, it names that key, and the other two stay on. *)
let test_one_bad_key_turns_off_its_feature_alone () =
  let owner (c : S.configured) = function
    | S.Registry_url | S.Publish_retry_seconds | S.Publish_timeout_seconds ->
      off_keys c.publish, [ is_on c.usage; is_on c.cdn_lookup ]
    | S.Usage_url | S.Usage_interval_seconds | S.Usage_buffer_records | S.Usage_buffer_bytes
    | S.Usage_client_max_bytes | S.Usage_timeout_seconds ->
      off_keys c.usage, [ is_on c.publish; is_on c.cdn_lookup ]
    | S.Cdn_timeout_seconds | S.Cdn_found_entries | S.Cdn_missing_entries ->
      off_keys c.cdn_lookup, [ is_on c.publish; is_on c.usage ]
  in
  List.iter
    (fun (typed_key, _) ->
       let key = S.key_name typed_key in
       List.iter
         (fun bad ->
            let lines =
              List.filter_map
                (fun (k, v) ->
                   if String.equal k key then Option.map (fun b -> k, b) bad else Some (k, v))
                valid_lines
            in
            let label = Printf.sprintf "%s = %s" key (Option.value bad ~default:"(missing)") in
            let c = configured (section lines) in
            let named, others_on = owner c typed_key in
            Alcotest.(check (list string)) (label ^ ": names the key") [ key ] named;
            Alcotest.(check (list bool)) (label ^ ": others on") [ true; true ] others_on;
            Alcotest.(check bool) (label ^ ": a problem names it") true
              (List.exists (contains ~sub:("graphql_hive." ^ key)) (S.problems (S.Configured c))))
         [ None; Some "0"; Some "-5"; Some {|"60"|}; Some "1.5" ])
    valid_keys
;;

let test_every_refused_key_is_named () =
  let c =
    configured
      (section
         (List.filter
            (fun (k, _) -> not (String.equal k "usage_interval_seconds" || String.equal k "usage_timeout_seconds"))
            valid_lines))
  in
  Alcotest.(check (list string)) "both usage keys, in key order"
    [ "usage_interval_seconds"; "usage_timeout_seconds" ] (off_keys c.usage)
;;

let test_ignored_key_is_listed () =
  let c = configured (section (("usage_interval_second", "60") :: valid_lines)) in
  Alcotest.(check (list string)) "listed" [ "usage_interval_second" ] c.ignored_keys;
  Alcotest.(check bool) "features unchanged" true (is_on c.usage)
;;

(* registry_url is https, or http to this machine; anything else turns the
   publish off and names registry_url. *)
let test_registry_url_shape () =
  List.iter
    (fun good ->
       let lines =
         List.map
           (fun (k, v) -> if String.equal k "registry_url" then k, good else k, v)
           valid_lines
       in
       Alcotest.(check bool) (good ^ ": publish on") true
         (is_on (configured (section lines)).publish))
    [ {|"http://127.0.0.1:4000/graphql"|}; {|"http://localhost:4000/graphql"|} ];
  List.iter
    (fun bad ->
       let lines =
         List.map
           (fun (k, v) -> if String.equal k "registry_url" then k, bad else k, v)
           valid_lines
       in
       let c = configured (section lines) in
       Alcotest.(check (list string)) (bad ^ ": names the key") [ "registry_url" ]
         (off_keys c.publish))
    [ {|"api.graphql-hive.com/graphql"|}
    ; {|"ftp://api.graphql-hive.com/graphql"|}
    ; {|"https://"|}
    ; {|"http://api.graphql-hive.com/graphql"|}
    ]
;;

let test_current_until_installed () =
  Alcotest.(check bool) "nothing before the server reads it" true (S.current () = None);
  S.install S.Absent;
  Alcotest.(check bool) "what was installed" true (S.current () = Some S.Absent)
;;

let () =
  Alcotest.run
    "graphql_hive_settings"
    [ ( "parse"
      , [ Alcotest.test_case "no table is off" `Quick test_absent
        ; Alcotest.test_case "every key valid" `Quick test_all_valid
        ; Alcotest.test_case "target missing or not a UUID" `Quick test_target_refusals
        ; Alcotest.test_case "one bad key turns off its feature alone" `Quick
            test_one_bad_key_turns_off_its_feature_alone
        ; Alcotest.test_case "every refused key is named" `Quick test_every_refused_key_is_named
        ; Alcotest.test_case "registry_url is https or loopback http" `Quick test_registry_url_shape
        ; Alcotest.test_case "an unknown key is listed" `Quick test_ignored_key_is_listed
        ] )
    ; "state", [ Alcotest.test_case "read once at start" `Quick test_current_until_installed ]
    ]
;;
