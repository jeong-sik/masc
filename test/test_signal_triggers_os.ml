(* lib/signal_triggers OS readers and diffs (Wi-Fi, devices, git, processes,
   power, http_poll) against what the Python signal-triggers bridge read
   from the same command output and emitted
   (fixtures/signal_triggers/README.md names the commit). Files are in
   Test_signal_triggers_fs. *)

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
let bool = function `Bool value -> value | _ -> Alcotest.fail "a bool"
let items = function `List values -> values | _ -> Alcotest.fail "a list"
let dumps value = match S.Json.to_string value with Ok text -> text | Error _ -> Alcotest.fail "unwritable"

let hex value =
  String.init (String.length value / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub value (2 * i) 2)))

(* Command output: "raw" when it is UTF-8, else "raw_hex". *)
let raw row = match optional "raw" row with `String value -> value | _ -> hex (text (field "raw_hex" row))

let check_signal what want (kind, fields) =
  Alcotest.(check (pair string string)) what
    (text (field "kind" want), text (field "fields" want))
    (S.Kind.to_string kind, dumps (`Assoc fields))

let check_signals what want got =
  let want = items want in
  Alcotest.(check int) (what ^ " signals") (List.length want) (List.length got);
  List.iteri (fun i (w, g) -> check_signal (Printf.sprintf "%s signal %d" what i) w g) (List.combine want got)

let rows name file = items (field name file)

(* ---------------------------------------------------------------- Wi-Fi *)

let test_wifi () =
  let file = fixture "wifi.json" in
  let check name read =
    List.iteri
      (fun i row -> Alcotest.(check (option string)) (Printf.sprintf "%s %d" name i) (text_opt (field "ssid" row)) (read (raw row)))
      (rows name file) in
  check "macos" S.Wifi.of_macos;
  check "nmcli" S.Wifi.of_nmcli;
  check "nmcli_differ" S.Wifi.of_nmcli;
  check "iwgetid" S.Wifi.of_iwgetid;
  (* _probe_wifi_ssid on macOS: whether it ran ipconfig, and its answer. *)
  List.iteri
    (fun i row ->
      let ran, ssid =
        match S.Wifi.of_networksetup (text (field "networksetup" row)) with
        | S.Wifi.Named ssid -> (false, Some ssid)
        | S.Wifi.Not_associated -> (false, None)
        | S.Wifi.Unnamed -> (true, S.Wifi.of_macos (text (field "ipconfig" row))) in
      let what = Printf.sprintf "airport %d" i in
      Alcotest.(check bool) (what ^ " ran ipconfig") (bool (field "ran_ipconfig" row)) ran;
      Alcotest.(check (option string)) what (text_opt (field "ssid" row)) ssid)
    (rows "airport" file)

(* -------------------------------------------------------------- devices *)

let device_reader = function
  | "macos_bluetooth" -> fun raw -> Result.to_option (S.Device.of_macos_bluetooth raw)
  | "macos_hardware" -> fun raw -> Result.to_option (S.Device.of_macos_hardware raw)
  | "bluetoothctl" -> fun raw -> Some (S.Device.of_bluetoothctl raw)
  | "lsusb" -> fun raw -> Some (S.Device.of_lsusb raw)
  | source -> Alcotest.failf "no reader %s" source

let device_sources = [ "macos_bluetooth"; "macos_hardware"; "bluetoothctl"; "lsusb" ]

(* What the watcher emitted when the devices appeared after none. *)
let test_device_reads () =
  let file = fixture "device.json" in
  List.iter
    (fun source ->
      List.iteri
        (fun i row ->
          let what = Printf.sprintf "%s %d" source i in
          match field "signals" row, device_reader source (raw row) with
          | `Null, None -> ()
          | `Null, Some _ -> Alcotest.failf "%s read a row the file refuses" what
          | _, None -> Alcotest.failf "%s refused a row the file reads" what
          | want, Some devices ->
            check_signals what want
              (List.map S.Device.signal (S.Device.diff ~name_filter:None ~previous:S.Device.empty devices)))
        (rows source file))
    device_sources

let test_device_diffs () =
  let file = fixture "device.json" in
  List.iteri
    (fun i row ->
      let source = text (field "source" row) in
      let read index =
        match device_reader source (raw (List.nth (rows source file) (int index))) with
        | Some devices -> devices
        | None -> Alcotest.failf "diff %d reads a refused row" i in
      let previous = read (field "previous" row) and current = read (field "current" row) in
      check_signals (Printf.sprintf "diff %d" i) (field "signals" row)
        (List.map S.Device.signal (S.Device.diff ~name_filter:(text_opt (field "filter" row)) ~previous current)))
    (rows "diffs" file)

(* ------------------------------------------------------------------ git *)

let git_failure = function
  | S.Git.Not_a_work_tree -> "not_a_work_tree"
  | Head_failed code -> Printf.sprintf "head_failed %d" code
  | Branch_failed code -> Printf.sprintf "branch_failed %d" code
  | Tags_failed code -> Printf.sprintf "tags_failed %d" code

let tags_of names =
  match S.Git.tags ~exit_code:0 (String.concat "\n" (List.map text (items names))) with
  | Ok tags -> tags
  | Error _ -> Alcotest.fail "tags"

let git_state value =
  { S.Git.head = text_opt (field "head" value); branch = text_opt (field "branch" value); tags = tags_of (field "tags" value) }

(* The tags of a state, as the signal of a change from no tags lists them. *)
let tag_names tags =
  match S.Git.diff ~previous:{ S.Git.head = None; branch = None; tags = tags_of (`List []) } { S.Git.head = None; branch = None; tags } with
  | [ S.Git.Tags_changed { added; _ } ] -> added
  | [] -> []
  | _ -> Alcotest.fail "a tags change"

let test_git_probe () =
  List.iteri
    (fun i row ->
      let what = Printf.sprintf "probe %d" i in
      let outputs = List.map (fun output -> (int (field "exit_code" output), raw output)) (items (field "outputs" row)) in
      let got =
        match outputs with
        | [ (check_code, check); (head_code, head); (branch_code, branch); (tags_code, tags) ] ->
          Result.bind (S.Git.check_work_tree ~exit_code:check_code check) (fun () ->
              Result.bind (S.Git.head ~exit_code:head_code head) (fun head ->
                  Result.bind (S.Git.branch ~exit_code:branch_code branch) (fun branch ->
                      Result.map (fun tags -> (head, branch, tag_names tags)) (S.Git.tags ~exit_code:tags_code tags))))
        | _ -> Alcotest.fail "four outputs" in
      match optional "failure" row, got with
      | `String failure, Error got -> Alcotest.(check string) what failure (git_failure got)
      | `String failure, Ok _ -> Alcotest.failf "%s read a state where Python failed: %s" what failure
      | _, Error got -> Alcotest.failf "%s failed where Python read a state: %s" what (git_failure got)
      | _, Ok (head, branch, tags) ->
        let state = field "state" row in
        Alcotest.(check (triple (option string) (option string) (list string))) what
          (text_opt (field "head" state), text_opt (field "branch" state), List.map text (items (field "tags" state)))
          (head, branch, tags))
    (rows "probe" (fixture "git.json"))

let test_git_diffs () =
  List.iteri
    (fun i row ->
      let previous = git_state (field "previous" row) and current = git_state (field "current" row) in
      check_signals (Printf.sprintf "diff %d" i) (field "signals" row)
        (List.map (S.Git.signal ~repo:(text (field "repo" row))) (S.Git.diff ~previous current)))
    (rows "diffs" (fixture "git.json"))

(* ------------------------------------------------------------ processes *)

let filter_of what value = match S.Process.filter (text value) with Some filter -> filter | None -> Alcotest.failf "%s filter" what

let test_process_parse () =
  let file = fixture "process.json" in
  let check name =
    List.iteri
      (fun i row ->
        let what = Printf.sprintf "%s %d" name i in
        match S.Process.filter (text (field "filter" row)), optional "refused" row with
        | None, `Bool true -> ()
        | Some _, `Bool true -> Alcotest.failf "%s took a filter Python refused" what
        | None, _ -> Alcotest.failf "%s refused a filter" what
        | Some filter, _ ->
          let exclude = List.map int (items (field "exclude" row)) in
          let found = S.Process.of_ps filter ~exclude (raw row) in
          let want = List.map (fun pair -> match items pair with [ pid; name ] -> (int pid, text name) | _ -> Alcotest.fail "a pair") (items (field "processes" row)) in
          let names = List.sort_uniq String.compare (List.map snd want) in
          let got =
            match S.Process.diff ~previous:(S.Process.of_ps filter ~exclude:[] "") found with
            | [ S.Process.Started { pids; commands; active } ] -> (pids, commands, active)
            | [] -> ([], [], 0)
            | _ -> Alcotest.failf "%s: a start only" what in
          Alcotest.(check (triple (list int) (list string) int)) what (List.map fst want, names, List.length want) got)
      (rows name file) in
  check "parse";
  check "parse_differ"

let test_process_diffs () =
  List.iteri
    (fun i row ->
      let what = Printf.sprintf "diff %d" i in
      let filter = filter_of what (field "filter" row) in
      let read key = S.Process.of_ps filter ~exclude:[] (raw (field key row)) in
      check_signals what (field "signals" row)
        (List.map (S.Process.signal filter) (S.Process.diff ~previous:(read "previous") (read "current"))))
    (rows "diffs" (fixture "process.json"))

(* ---------------------------------------------------------------- power *)

let source_name = function S.Power.Ac -> "ac" | Battery -> "battery" | Unknown -> "unknown"

let charging_name = function
  | S.Power.Charging -> "charging"
  | Discharging -> "discharging"
  | Charged -> "charged"
  | Not_charging -> "not_charging"

let check_power what want (state : S.Power.t) =
  Alcotest.(check (triple string (option int) (option string))) what
    (text (field "source" want), int_opt (field "percent" want), text_opt (field "charging" want))
    (source_name state.source, state.percent, Option.map charging_name state.charging)

let file_bytes = function `Null -> None | value -> Some (raw value)

let test_power_reads () =
  let file = fixture "power.json" in
  List.iteri (fun i row -> check_power (Printf.sprintf "pmset %d" i) (field "state" row) (S.Power.of_pmset (raw row))) (rows "pmset" file);
  List.iteri
    (fun i row ->
      let supply value =
        {
          S.Power.name = text (field "name" value);
          kind = file_bytes (field "type" value);
          scope = file_bytes (field "scope" value);
          online = file_bytes (field "online" value);
          capacity = file_bytes (field "capacity" value);
          status = file_bytes (field "status" value);
        } in
      check_power (Printf.sprintf "supplies %d" i) (field "state" row) (S.Power.of_supplies (List.map supply (items (field "supplies" row)))))
    (rows "supplies" file)

let test_power_watch () =
  let file = fixture "power.json" in
  List.iter
    (fun value -> Alcotest.(check bool) (Printf.sprintf "threshold %d" (int value)) true (Option.is_none (S.Power.threshold (int value))))
    (rows "threshold_refused" file);
  List.iteri
    (fun i row ->
      let what = Printf.sprintf "watch %d" i in
      let threshold =
        Option.map (fun value -> match S.Power.threshold value with Some t -> t | None -> Alcotest.failf "%s threshold" what) (int_opt (field "threshold" row)) in
      let _, signals =
        List.fold_left
          (fun (watch, signals) step ->
            let watch, events = S.Power.observe watch (S.Power.of_pmset (text step)) in
            (watch, signals @ List.map S.Power.signal events))
          (S.Power.watch threshold, []) (items (field "pmset" row)) in
      check_signals what (field "signals" row) signals)
    (rows "watch" file)

(* ------------------------------------------------------------ http_poll *)

let http_state chunks what step =
  let headers value = (text_opt (field "etag" value), text_opt (field "content_type" value)) in
  match optional "fetched" step, optional "refused" step, optional "failed" step with
  | (`Assoc _ as value), `Null, `Null ->
    let body =
      List.fold_left (fun reading index -> S.Http_poll.feed reading chunks.(int index)) S.Http_poll.reading (items (field "chunks" value)) in
    let etag, content_type = headers value in
    S.Http_poll.fetched ~status:(int (field "status" value)) ~etag ~content_type (S.Http_poll.body body)
  | `Null, (`Assoc _ as value), `Null -> S.Http_poll.refused ~status:(int (field "status" value))
  | `Null, `Null, `String error -> S.Http_poll.failed error
  | _ -> Alcotest.failf "%s: one kind of step" what

let empty_sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

let test_http_poll () =
  let file = fixture "http_poll.json" in
  let chunks = Array.of_list (List.map (fun value -> hex (text value)) (rows "chunks" file)) in
  (* A body is seen through the change from an empty one: its SHA-256 and
     length, or no change when it is empty too. *)
  let empty = S.Http_poll.(fetched ~status:200 ~etag:None ~content_type:None (body reading)) in
  List.iteri
    (fun i row ->
      let what = Printf.sprintf "body %d" i in
      let reading = List.fold_left (fun reading chunk -> S.Http_poll.feed reading (hex (text chunk))) S.Http_poll.reading (items (field "chunks" row)) in
      let now = S.Http_poll.fetched ~status:200 ~etag:None ~content_type:None (S.Http_poll.body reading) in
      let got =
        match S.Http_poll.diff ~previous:empty now with
        | None -> (empty_sha256, 0)
        | Some event ->
          let _, fields = S.Http_poll.signal ~url:"" ~describe:Fun.id event in
          (text (field "body_sha256" (`Assoc fields)), int (field "body_bytes" (`Assoc fields))) in
      Alcotest.(check (pair string int)) what (text (field "sha256" row), int (field "length" row)) got)
    (rows "bodies" file);
  List.iteri
    (fun i row ->
      let what = Printf.sprintf "diff %d" i in
      let url = text (field "url" row) in
      let signals =
        match List.map (http_state chunks what) (items (field "steps" row)) with
        | [] -> []
        | first :: rest ->
          snd
            (List.fold_left
               (fun (previous, signals) now ->
                 let found = Option.to_list (S.Http_poll.diff ~previous now) in
                 (now, signals @ List.map (S.Http_poll.signal ~url ~describe:Fun.id) found))
               (first, []) rest) in
      check_signals what (field "signals" row) signals)
    (rows "diffs" file)

let () =
  Alcotest.run "signal_triggers os"
    ([ ("wifi", [ Alcotest.test_case "reads" `Quick test_wifi ]);
       ( "devices",
         [ Alcotest.test_case "reads" `Quick test_device_reads; Alcotest.test_case "diffs" `Quick test_device_diffs ] );
       ("git", [ Alcotest.test_case "probe" `Quick test_git_probe; Alcotest.test_case "diffs" `Quick test_git_diffs ]);
       ( "processes",
         [ Alcotest.test_case "parse" `Quick test_process_parse; Alcotest.test_case "diffs" `Quick test_process_diffs ] );
       ("power", [ Alcotest.test_case "reads" `Quick test_power_reads; Alcotest.test_case "watch" `Quick test_power_watch ]);
       ("http_poll", [ Alcotest.test_case "bodies and diffs" `Quick test_http_poll ]) ]
    @ Test_signal_triggers_fs.tests)
