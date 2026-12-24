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
  List.map (function `List [ p; port; now ] -> (text p, int port, Float.to_int (Float.round (number now *. 1e9))) | _ -> Alcotest.fail "knock")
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

(* The clock of a local date and time. The date's own weekday does not depend
   on the time zone that this test runs in. *)
let local = function
  | `List [ y; mo; d; h; mi; _offset ] ->
    let date =
      { Unix.tm_year = int y - 1900; tm_mon = int mo - 1; tm_mday = int d; tm_hour = 12; tm_min = 0; tm_sec = 0;
        tm_wday = 0; tm_yday = 0; tm_isdst = false } in
    let noon = snd (Unix.mktime date) in
    S.Cron.Local_time.make ~minute:0 { noon with tm_hour = int h; tm_min = int mi }
  | _ -> Alcotest.fail "a local time"

let short input = String.sub input 0 (min 40 (String.length input))

let test_cron () =
  let cases = fixture "cron.json" in
  let times =
    List.map local (items (field "times" cases))
  in
  List.iter (fun v ->
    let what = short (text (field "text" v)) in
    match S.Cron.parse (text (field "text" v)) with
    | Error e -> Alcotest.failf "%S refused: %s" what (cron_reason e)
    | Ok cron ->
      let schedule = S.Cron.schedule cron in
      Alcotest.(check string) (what ^ " expression") (text (field "expression" v)) (S.Cron.expression cron);
      List.iter (fun (name, got) ->
        Alcotest.(check (list int)) (what ^ " " ^ name) (List.map int (items (field name v))) got)
        [ ("minutes", schedule.Signal_pulse_laws.minutes); ("hours", schedule.hours); ("days_of_month", schedule.days_of_month);
          ("months", schedule.months); ("days_of_week", schedule.days_of_week) ];
      Alcotest.(check (pair bool bool)) (what ^ " wildcards")
        (bool (field "dom_wildcard" v), bool (field "dow_wildcard" v))
        (schedule.every_day_of_month, schedule.every_day_of_week);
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
    (items (field "refuse" cases) @ items (field "differ" cases))

(* The pulses of a run whose time moves on in each wait, and by [slow] in each
   delivery. [shown] is the minute that the
   wall clock shows at a time. All in nanoseconds. *)
let pulses ?(slow = 0) ?(shown = fun now -> now / 60_000_000_000) ~until schedule =
  let now = ref 0 and rung = ref [] and failed = ref 0 in
  S.Cron_pulse.run schedule
    { S.Cron_pulse.stopped = (fun () -> !now >= until);
      monotonic = (fun () -> !now);
      local_time =
        (fun () ->
           let minute = shown !now in
           S.Cron.Local_time.make ~minute (Unix.gmtime (Float.of_int (minute * 60))));
      emit =
        (fun fields ->
           rung := (!now / 1_000_000, text (field "mode" (`Assoc fields)), int (field "tick" (`Assoc fields))) :: !rung;
           now := !now + slow;
           Error ());
      delivery_failed = (fun () -> incr failed);
      wait = (fun ns -> now := !now + ns) };
  Alcotest.(check int) "each failed delivery is reported" (List.length !rung) !failed;
  List.rev !rung

(* Read before any other local time, so that it holds for all of them. *)
let () = Unix.putenv "TZ" "EST5EDT,M3.2.0,M11.1.0"

(* On 1 November 2026 this zone shows 01:30 at 05:30 and again at 06:30 UTC. *)
let test_an_hour_that_comes_twice () =
  let first = S.Cron.Local_time.at 1793511030. and second = S.Cron.Local_time.at 1793514630. in
  let half_past_one = Result.get_ok (S.Cron.parse "30 1 1 11 *") in
  Alcotest.(check (list bool)) "both are 01:30" [ true; true ] (List.map (S.Cron.matches half_past_one) [ first; second ]);
  Alcotest.(check int) "they are different minutes" 60 S.Cron.Local_time.(minute second - minute first)

let test_cron_pulse () =
  let rung = Alcotest.(check (list (triple int string int))) in
  let cron text = Result.get_ok (S.Cron.parse text) and every seconds = Option.get (S.Cron_pulse.interval seconds) in
  let seconds n = n * 1_000_000_000 in
  rung "each minute once, though no delivery arrives" [ (0, "cron", 1); (60_000, "cron", 2); (120_000, "cron", 3) ]
    (pulses ~until:(seconds 170) (Cron (cron "* * * * *")));
  rung "a clock that goes back into a minute without a ring does not ring the next one again" [ (60_000, "cron", 1) ]
    (pulses ~until:(seconds 100) (Cron (cron "1 * * * *"))
       ~shown:(fun now -> let second = now / 1_000_000_000 in if second >= 61 && second < 63 then 0 else second / 60));
  rung "an interval skips what a slow delivery missed" [ (1_000, "interval", 1); (4_000, "interval", 2); (7_000, "interval", 3) ]
    (pulses ~until:(seconds 8) ~slow:(seconds 5 / 2) (Every (every 1.)));
  rung "both, with one count" [ (0, "cron", 1); (40_000, "interval", 2); (60_000, "cron", 3); (80_000, "interval", 4) ]
    (pulses ~until:(seconds 90) (Cron_and_every (cron "* * * * *", every 40.)));
  Alcotest.(check (list bool)) "interval bounds" [ false; true; false; false ]
    (List.map (fun s -> Option.is_some (S.Cron_pulse.interval s)) [ 0.0099999; 0.01; Float.nan; Float.infinity ])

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
          Alcotest.test_case "an hour that comes twice" `Quick test_an_hour_that_comes_twice;
          Alcotest.test_case "cron pulse" `Quick test_cron_pulse ] ) ]
