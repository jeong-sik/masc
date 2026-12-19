(* lib/signal_triggers codecs against what the Python signal-triggers bridge
   decoded and built (fixtures/signal_triggers/README.md names the commit). *)

module S = Signal_triggers

let fixture name = Yojson.Safe.from_file (Filename.concat "fixtures/signal_triggers" name)

let field name = function
  | `Assoc fields -> (
    match List.assoc_opt name fields with Some value -> value | None -> Alcotest.failf "no %s" name)
  | _ -> Alcotest.failf "%s of a non-object" name

let optional name = function
  | `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null
  | _ -> `Null

let text = function `String value -> value | _ -> Alcotest.fail "a string"
let text_opt = function `Null -> None | value -> Some (text value)
let int = function `Int value -> value | _ -> Alcotest.fail "an int"
let int_opt = function `Null -> None | value -> Some (int value)
let number = function `Float value -> value | `Int value -> Float.of_int value | _ -> Alcotest.fail "a number"
let bool = function `Bool value -> value | _ -> Alcotest.fail "a bool"
let items = function `List values -> values | _ -> Alcotest.fail "a list"
let bits list = String.concat "" (List.map (fun b -> if b then "1" else "0") list)
let dumps value = match S.Json.to_string value with Ok text -> text | Error _ -> Alcotest.fail "unwritable"

let hex value =
  String.init (String.length value / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub value (2 * i) 2)))

let to_hex bytes =
  String.concat "" (List.init (String.length bytes) (fun i -> Printf.sprintf "%02x" (Char.code bytes.[i])))

let bytes_of name v = hex (text (field name v))

(* A signal as the fixture has it: its kind and its fields' JSON, or null. *)
let check_signal what want got =
  let shown = Option.map (fun (kind, fields) -> (S.Kind.to_string kind, dumps (`Assoc fields))) got in
  let want = match want with `Null -> None | v -> Some (text (field "kind" v), text (field "fields" v)) in
  Alcotest.(check (option (pair string string))) what want shown

let expected ~ok ~reason v =
  match text_opt (optional ok v) with Some value -> Ok value | None -> Error (text (field reason v))

let test_wol () =
  let cases = fixture "wol.json" in
  List.iter (fun v ->
    Alcotest.(check (option string)) (text (field "hex" v)) (text_opt (field "mac" v))
      (Option.map S.Wol.to_string (S.Wol.detect (bytes_of "hex" v))))
    (items (field "detect" cases));
  List.iter (fun v ->
    let input = text (field "text" v) in
    Alcotest.(check (option string)) (Printf.sprintf "%S" input) (text_opt (field "packet" v))
      (Option.map (fun mac -> to_hex (S.Wol.packet mac)) (S.Wol.of_string input)))
    (items (field "build" cases))

let osc_reason = function
  | S.Osc.Not_a_message -> "not_a_message"
  | Unterminated_string -> "unterminated_string"
  | Not_utf8 -> "not_utf8"
  | Truncated_string_padding -> "truncated_string_padding"
  | Bad_type_tags -> "bad_type_tags"
  | Too_many_args -> "too_many_args"
  | Truncated_int32 -> "truncated_int32"
  | Truncated_float32 -> "truncated_float32"
  | Not_finite_float32 -> "not_finite_float32"
  | Truncated_blob_length -> "truncated_blob_length"
  | Bad_blob_length -> "bad_blob_length"
  | Truncated_blob_padding -> "truncated_blob_padding"
  | Unsupported_type_tag _ -> "unsupported_type_tag"
  | Bundle_too_deep -> "bundle_too_deep"
  | Truncated_bundle_header -> "truncated_bundle_header"
  | Truncated_element_header -> "truncated_element_header"
  | Bad_element_length -> "bad_element_length"
  | Too_many_elements -> "too_many_elements"

let osc_encode_reason = function
  | S.Osc.Address_not_slash -> "address_not_slash"
  | Not_a_string _ -> "not_a_string"
  | Not_finite _ -> "not_finite"
  | Float32_overflow _ -> "float32_overflow"
  | Blob_too_long -> "blob_too_long"

let osc_arg = function
  | `List [ `String "i"; n ] -> S.Osc.Int (Int32.of_int (int n))
  | `List [ `String "f"; x ] -> S.Osc.Float (float_of_string (text x))
  | `List [ `String "s"; s ] -> S.Osc.String (text s)
  | `List [ `String "b"; b ] -> S.Osc.Blob (hex (text b))
  | `List [ `String "T" ] -> S.Osc.True
  | `List [ `String "F" ] -> S.Osc.False
  | `List [ `String "N" ] -> S.Osc.Nil
  | _ -> Alcotest.fail "an OSC argument"

let osc_encoded v =
  match S.Osc.encode (text (field "address" v)) (List.map osc_arg (items (field "args" v))) with
  | Ok bytes -> Ok (to_hex bytes)
  | Error e -> Error (osc_encode_reason e)

let test_osc () =
  let cases = fixture "osc.json" in
  Alcotest.(check (list int)) "limits"
    (List.map (fun n -> int (field n cases)) [ "max_args"; "max_bundle_elements"; "max_bundle_depth" ])
    [ S.Osc.max_args; S.Osc.max_bundle_elements; S.Osc.max_bundle_depth ];
  (* A refused type tag also carries the character Python named. *)
  let named reason = function `Null -> reason | tag -> reason ^ " " ^ text tag in
  List.iter (fun v ->
    let got =
      match S.Osc.decode_packet (bytes_of "hex" v) with
      | Ok messages -> Ok (dumps (`List (List.map S.Osc.message_json messages)))
      | Error (S.Osc.Unsupported_type_tag tag as e) -> Error (osc_reason e ^ " " ^ tag)
      | Error e -> Error (osc_reason e) in
    let want =
      Result.map_error (fun reason -> named reason (optional "tag" v)) (expected ~ok:"messages" ~reason:"reason" v)
    in
    Alcotest.(check (result string string)) (text (field "name" v)) want got)
    (items (field "decode" cases));
  List.iter (fun v ->
    Alcotest.(check (result string string)) (text (field "address" v)) (expected ~ok:"hex" ~reason:"reason" v)
      (osc_encoded v))
    (items (field "encode" cases) @ items (field "differ" cases))

let test_udp () =
  let cases = fixture "udp.json" in
  List.iter (fun v ->
    Alcotest.(check string) (text (field "hex" v)) (text (field "fields" v))
      (dumps (`Assoc (S.Udp_payload.fields (S.Udp_payload.decode (bytes_of "hex" v))))))
    (items (field "decode" cases) @ items (field "differ" cases));
  let peer = text (field "peer" cases) in
  List.iter (fun v ->
    let listen =
      match text (field "listen" v) with
      | "any" -> S.Udp_payload.Any
      | _ -> S.Udp_payload.Osc_only (Option.get (S.Udp_payload.osc_prefix (Option.value (text_opt (field "prefix" v)) ~default:""))) in
    check_signal (text (field "hex" v)) (field "signal" v) (S.Udp_payload.signal listen ~peer (bytes_of "hex" v)))
    (items (field "signal" cases));
  (* Python read a prefix that is not UTF-8 from argv with surrogate
     escapes, so no address started with it. As bytes, "/\xc3" starts
     "/\xc3\xa9", the address "/é": such a prefix is refused up front. *)
  let address = "/\xc3\xa9" in
  let packet = address ^ "\000,\000\000\000" in
  Alcotest.(check bool) "UTF-8 prefix keeps it" true
    (Option.is_some (S.Udp_payload.signal (S.Udp_payload.Osc_only (Option.get (S.Udp_payload.osc_prefix address))) ~peer packet));
  Alcotest.(check bool) "a prefix that is not UTF-8 is refused" true
    (Option.is_none (S.Udp_payload.osc_prefix "/\xc3"))

let test_call () =
  let cases = fixture "call.json" in
  let decoded v =
    S.Call_payload.decode ~content_type:(bytes_of "content_type" v) ~query:(bytes_of "query" v) (bytes_of "body" v)
  in
  List.iter (fun v ->
    Alcotest.(check string) (text (field "body" v)) (text (field "fields" v))
      (dumps (`Assoc (S.Call_payload.fields (decoded v)))))
    (items (field "decode" cases) @ items (field "differ" cases));
  List.iter (fun v ->
    check_signal (text (field "path" v)) (field "signal" v)
      (Some (S.Call_payload.signal ~path:(bytes_of "path" v) (decoded v))))
    (items (field "http" cases))

let knock_reason = function
  | S.Knock.Sequence_length _ -> "sequence_length"
  | Port_out_of_range _ -> "port_out_of_range"
  | Bad_window _ -> "bad_window"
  | Bad_max_peers _ -> "bad_max_peers"

let ports v = List.map int (items (field "ports" v))

let tracker ?window ?max_peers v =
  match S.Knock.create ?window ?max_peers (ports v) with Ok t -> t | Error _ -> Alcotest.fail "tracker"

let knocks v =
  List.map (function `List [ p; port; now ] -> (text p, int port, number now) | _ -> Alcotest.fail "knock")
    (items (field "knocks" v))

let test_knock () =
  let cases = fixture "knock.json" in
  List.iter (fun v ->
    Alcotest.(check (option string)) (text (field "text" v)) (text_opt (field "protocol" v))
      (Option.map S.Knock.protocol_to_string (S.Knock.protocol_of_string (text (field "text" v)))))
    (items (field "protocols" cases));
  List.iter (fun v ->
    let window = float_of_string (text (field "window" v)) in
    let got = S.Knock.create ~window ~max_peers:(int (field "max_peers" v)) (ports v) in
    Alcotest.(check (option string)) (text (field "window" v)) (text_opt (field "reason" v))
      (match got with Ok _ -> None | Error e -> Some (knock_reason e)))
    (items (field "create" cases));
  List.iter (fun v ->
    let start = tracker ~window:(number (field "window" v)) ~max_peers:(int (field "max_peers" v)) v in
    let _, results =
      List.fold_left (fun (t, acc) (peer, port, now) ->
        let t, finished = S.Knock.record t ~peer ~port ~now in
        (t, finished :: acc))
        (start, []) (knocks v) in
    Alcotest.(check string) (String.concat "," (List.map string_of_int (ports v))) (text (field "results" v))
      (bits (List.rev results)))
    (items (field "runs" cases));
  List.iter (fun v ->
    Alcotest.(check bool) (text (field "hex" v)) (bool (field "probe" v))
      (S.Knock.looks_like_browser_probe (bytes_of "hex" v)))
    (items (field "probe" cases));
  List.iter (fun v ->
    let protocol = Option.get (S.Knock.protocol_of_string (text (field "protocol" v))) in
    ignore
      (List.fold_left2 (fun t (peer, port, now) want ->
         let t, finished = S.Knock.record t ~peer ~port ~now in
         check_signal peer want (if finished then Some (S.Knock.signal protocol ~peer t) else None);
         t)
         (tracker v) (knocks v) (items (field "signals" v))))
    (items (field "signal" cases))

let test_midi () =
  let cases = fixture "midi.json" in
  List.iter (fun v ->
    Alcotest.(check string) (text (field "hex" v)) (text (field "messages" v))
      (dumps (`List (List.map S.Midi.message_json (S.Midi.decode (bytes_of "hex" v))))))
    (items (field "decode" cases));
  List.iter (fun v ->
    let got =
      match S.Midi.command_of_string (text (field "kind" v)) with
      | None -> Error "kind"
      | Some command ->
        S.Midi.encode command ~channel:(int (field "channel" v)) ~data1:(int (field "data1" v))
          ~data2:(int (field "data2" v))
        |> Result.map to_hex
        |> Result.map_error (fun _ -> "channel") in
    Alcotest.(check (result string string)) (Printf.sprintf "%S" (text (field "kind" v)))
      (expected ~ok:"hex" ~reason:"reason" v) got)
    (items (field "encode" cases));
  let filter v = S.Midi.filter ?channel:(int_opt (field "channel" v)) ?note:(int_opt (field "note" v)) () in
  List.iter (fun v ->
    Alcotest.(check (option string)) "filter refused" (Some (text (field "reason" v)))
      (match filter v with
       | Ok _ -> None
       | Error (S.Midi.Bad_channel _) -> Some "channel"
       | Error (S.Midi.Bad_note _) -> Some "note"))
    (items (field "filter_refuse" cases));
  List.iter (fun v ->
    let filter = match filter v with Ok f -> f | Error _ -> Alcotest.fail "filter" in
    check_signal (text (field "hex" v)) (field "signal" v)
      (S.Midi.signal filter ~peer:"127.0.0.1:50000" (bytes_of "hex" v)))
    (items (field "signal" cases))

let cron_reason = function
  | S.Cron.Field_count _ -> "field_count"
  | Empty_element _ -> "empty_element"
  | Bad_step _ -> "bad_step"
  | Bad_range _ -> "bad_range"
  | Out_of_bounds _ -> "out_of_bounds"
  | Bad_token _ -> "bad_token"
  | Range_out_of_bounds _ -> "range_out_of_bounds"
  | Too_many_digits _ -> "too_many_digits"

let local = function
  | `List [ y; mo; d; h; mi; off ] ->
    S.Cron.Local_time.make ~year:(int y) ~month:(int mo) ~day:(int d) ~hour:(int h) ~minute:(int mi)
      ~utc_offset:(int off)
  | _ -> Alcotest.fail "a local time"

let short input = String.sub input 0 (min 40 (String.length input))

let test_cron () =
  let cases = fixture "cron.json" in
  let times =
    List.map (fun t -> match local t with Some t -> t | None -> Alcotest.fail "time") (items (field "times" cases))
  in
  List.iter (fun v ->
    let what = short (text (field "text" v)) in
    match S.Cron.parse (text (field "text" v)) with
    | Error e -> Alcotest.failf "%S refused: %s" what (cron_reason e)
    | Ok cron ->
      Alcotest.(check string) (what ^ " expression") (text (field "expression" v)) (S.Cron.expression cron);
      List.iter (fun (name, got) ->
        Alcotest.(check (list int)) (what ^ " " ^ name) (List.map int (items (field name v))) got)
        [ ("minutes", S.Cron.minutes cron); ("hours", S.Cron.hours cron);
          ("days_of_month", S.Cron.days_of_month cron); ("months", S.Cron.months cron);
          ("days_of_week", S.Cron.days_of_week cron) ];
      Alcotest.(check (pair bool bool)) (what ^ " wildcards")
        (bool (field "dom_wildcard" v), bool (field "dow_wildcard" v))
        (S.Cron.day_of_month_wildcard cron, S.Cron.day_of_week_wildcard cron);
      Alcotest.(check string) (what ^ " matches") (text (field "matches" v))
        (bits (List.map (S.Cron.matches cron) times)))
    (items (field "accept" cases));
  (* A refusal without a reason is one Python's int() made, where OCaml
     names the cron check; a differ is one Python accepted. *)
  List.iter (fun v ->
    let input = match optional "hex" v with `Null -> text (field "text" v) | h -> hex (text h) in
    match (S.Cron.parse input, text_opt (optional "reason" v)) with
    | Ok _, _ -> Alcotest.failf "%S accepted" (short input)
    | Error e, Some reason -> Alcotest.(check string) (short input) reason (cron_reason e)
    | Error _, None -> ())
    (items (field "refuse" cases) @ items (field "differ" cases));
  List.iter (fun v ->
    Alcotest.(check bool) "a datetime holds it" (bool (field "valid" v)) (Option.is_some (local (field "fields" v))))
    (items (field "local_time" cases))

type event = Emit of string | Wait of float * int

(* run_cron_pulse_watcher's clock in the generator: time moves on only in
   wait (the step plus the run's jitter) and emit (the run's cost); the
   wall clock is the whole seconds since the run's start, at the offset in
   force then. *)
let pulse v =
  let floats name = Array.of_list (List.map number (items (field name v))) in
  let jitter = floats "jitter" and cost = floats "emit_cost" in
  let offsets =
    List.map (function `List [ s; o ] -> (number s, int o) | _ -> Alcotest.fail "offset") (items (field "offsets" v)) in
  let rounds = int (field "rounds" v) and start = number (field "monotonic" v) and wall = int (field "wall" v) in
  let t = ref 0. and n = ref 0 and emits = ref 0 and events = ref [] in
  let local_time () =
    let offset = List.fold_left (fun offset (from, later) -> if from <= !t then later else offset) 0 offsets in
    let tm = Unix.gmtime (Float.of_int (wall + Float.to_int (Float.floor !t) + offset)) in
    Option.get
      (S.Cron.Local_time.make ~year:(tm.tm_year + 1900) ~month:(tm.tm_mon + 1) ~day:tm.tm_mday ~hour:tm.tm_hour
         ~minute:tm.tm_min ~utc_offset:offset) in
  let effects =
    { S.Cron_pulse.stopped = (fun () -> !n >= rounds);
      monotonic = (fun () -> start +. !t);
      local_time;
      emit =
        (fun fields ->
           events := Emit (dumps (`Assoc fields)) :: !events;
           t := !t +. cost.(!emits mod Array.length cost);
           incr emits;
           Ok ());
      delivery_failed = (fun () -> Alcotest.fail "no failed delivery");
      wait =
        (fun step ->
           events := Wait (step, 1) :: !events;
           t := !t +. (step +. jitter.(!n mod Array.length jitter));
           incr n) } in
  let every () = Option.get (S.Cron_pulse.interval (number (field "interval" v))) in
  let schedule =
    match (text_opt (field "cron" v), field "interval" v) with
    | Some cron, `Null -> S.Cron_pulse.Cron (Result.get_ok (S.Cron.parse cron))
    | None, _ -> S.Cron_pulse.Every (every ())
    | Some cron, _ -> S.Cron_pulse.Cron_and_every (Result.get_ok (S.Cron.parse cron), every ()) in
  S.Cron_pulse.run schedule effects;
  List.rev
    (List.fold_left (fun packed event ->
       match (event, packed) with
       | Wait (step, _), Wait (last, count) :: rest when Float.equal step last -> Wait (last, count + 1) :: rest
       | _ -> event :: packed)
       [] (List.rev !events))

let test_cron_pulse () =
  let cases = fixture "cron_pulse.json" in
  Alcotest.(check (float 0.)) "MIN_CRON_INTERVAL_SEC" (number (field "min_interval" cases)) S.Cron_pulse.min_interval;
  let show = function Emit e -> e | Wait (s, c) -> Printf.sprintf "wait %h x%d" s c in
  List.iter (fun v ->
    let want =
      List.map (function
        | `List [ `String "emit"; e ] -> Emit (text e)
        | `List [ `String "wait"; s; c ] -> Wait (number s, int c)
        | _ -> Alcotest.fail "event")
        (items (field "events" v)) in
    Alcotest.(check (list string)) (text (field "name" v)) (List.map show want) (List.map show (pulse v)))
    (items (field "runs" cases));
  Alcotest.(check (list bool)) "interval bounds" [ false; true; false; false ]
    (List.map (fun s -> Option.is_some (S.Cron_pulse.interval s)) [ 0.0099999; 0.01; Float.nan; Float.infinity ]);
  (* A failed delivery is reported and the pulses go on, each with its tick:
     Python's emit logged the failure and returned. *)
  let waits = ref 0 and failed = ref [] in
  let effects =
    { S.Cron_pulse.stopped = (fun () -> !waits >= 3);
      monotonic = (fun () -> Float.of_int !waits);
      local_time = (fun () -> Alcotest.fail "no cron");
      emit =
        (fun fields ->
           match List.assoc_opt "tick" fields with
           | Some (`Int tick) -> Error (Printf.sprintf "delivery %d failed" tick)
           | Some _ | None -> Alcotest.fail "tick");
      delivery_failed = (fun e -> failed := e :: !failed);
      wait = (fun _ -> incr waits) } in
  let every = Option.get (S.Cron_pulse.interval 1.) in
  S.Cron_pulse.run (S.Cron_pulse.Every every) effects;
  Alcotest.(check (list string)) "every failed delivery is reported and the next pulse still comes"
    [ "delivery 1 failed"; "delivery 2 failed" ] (List.rev !failed)

let () =
  Alcotest.run "signal_triggers_codecs"
    [ ( "python",
        [ Alcotest.test_case "Wake-on-LAN" `Quick test_wol;
          Alcotest.test_case "OSC" `Quick test_osc;
          Alcotest.test_case "UDP datagrams" `Quick test_udp;
          Alcotest.test_case "call payload" `Quick test_call;
          Alcotest.test_case "port knock" `Quick test_knock;
          Alcotest.test_case "MIDI" `Quick test_midi;
          Alcotest.test_case "cron" `Quick test_cron;
          Alcotest.test_case "cron pulse" `Quick test_cron_pulse ] ) ]
