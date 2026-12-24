module Address = Signal_bridge_address
module Delivery = Signal_bridge_delivery
module Kind = Signal_triggers.Kind
module Laws = Signal_watch_laws
module Programs = Signal_bridge_programs
module Readings = Signal_bridge_readings
module Text = Signal_triggers.Text
module Trouble = Signal_bridge_trouble
module Web = Signal_bridge_web

(* -- Looking again and again. -- *)

let order compare one other =
  let sign = compare one other in
  if sign < 0 then Laws.Lt else if sign > 0 then Laws.Gt else Laws.Eq

let each t ~every act =
  let rec go () = act (); Eio.Time.sleep (Eio.Stdenv.clock (Delivery.env t)) every; go () in
  go ()

(* What the look gives, or [None] when it fails. *)
let looking t look =
  let trouble = Delivery.troubles t in
  fun () -> match Trouble.attempt look with
    | Ok seen -> trouble None; Some seen
    | Error why -> trouble (Some why); None

(* [say] turns the news into signals, each with the things that it is about.
   What masc does not take is told again after the next look, against what masc
   knows by then. *)
let watch t ~every ~compare ~same look say =
  let look = looking t look in
  let offer = Delivery.offers t in
  let told = ref None and turn = ref None and unanswered = ref None in
  let settle takes seen = told := Laws.settle (order compare) takes !told seen in
  (* masc may have taken this one without saying so. Until that is known, there
     is no telling what else it has to hear. *)
  let clear_up (about, letter, seen) =
    let { Delivery.refused; waiting; unanswered = _ } = offer [ about, Delivery.Again letter ] in
    if List.is_empty waiting then begin
      unanswered := None;
      if List.is_empty refused then settle (fun key -> List.mem key about) seen
    end in
  let tell now =
    let news = Laws.in_turn (order compare) !turn (Laws.to_tell (order compare) same !told now) in
    let { Delivery.refused; waiting; unanswered = letter } =
      offer (List.map (fun (about, signal) -> about, Delivery.New signal) (say news)) in
    (match waiting with
     | (first :: _ as about) :: _ ->
       turn := Some first;
       unanswered := Option.map (fun letter -> about, letter, now) letter
     | [] :: _ | [] -> ());
    let missed = Hashtbl.create 8 in
    List.iter (List.iter (fun key -> Hashtbl.replace missed key ())) (refused @ waiting);
    settle (fun key -> not (Hashtbl.mem missed key)) now in
  each t ~every (fun () ->
      let now = Option.map (List.sort_uniq (fun (one, _) (other, _) -> compare one other)) (look ()) in
      Option.iter clear_up !unanswered;
      if Option.is_none !unanswered then tell now)

let text_or_null = function Some text -> `String text | None -> `Null
let number_or_null = function Some number -> `Int number | None -> `Null

(* The kinds that the bridge looked at from the start name themselves twice. *)
let event kind name fields =
  kind, ("transport", `String (Kind.to_string kind)) :: ("event", `String name) :: fields

(* -- Devices. -- *)

let devices_every = 2.

let devices t kind part look =
  let is_wanted (device : Readings.device) =
    let holds = Readings.holding part in
    holds device.name || holds device.id in
  let signal name (device : Readings.device) =
    Some ([ device.id ], (kind, [ "event", `String name; "device", `Assoc device.about ])) in
  watch t ~every:devices_every ~compare:String.compare ~same:(fun _ _ -> true)
    (fun () -> List.map (fun (device : Readings.device) -> device.id, device) (List.filter is_wanted (look ())))
    (List.filter_map (function
         | Laws.Appeared (_, device) -> signal "connected" device
         | Laws.Gone (_, device) -> signal "disconnected" device
         | Laws.Changed (_, _, _) -> None))

let bluetooth t part =
  devices t Kind.Bluetooth part (fun () ->
      Programs.one_of (Delivery.env t) "Bluetooth needs system_profiler or bluetoothctl"
        [ [ "system_profiler"; "SPBluetoothDataType"; "-json" ], Readings.bluetooth_of_system_profiler;
          [ "bluetoothctl"; "devices"; "Connected" ], Readings.bluetooth_of_bluetoothctl ])

let thunderbolt_usb t part =
  devices t Kind.Thunderbolt_usb part (fun () ->
      Programs.one_of (Delivery.env t) "Thunderbolt and USB need system_profiler or lsusb"
        [ [ "system_profiler"; "SPThunderboltDataType"; "SPUSBDataType"; "SPUSBHostDataType"; "-json" ],
          Readings.ports_of_system_profiler;
          [ "lsusb" ], Readings.ports_of_lsusb ])

(* -- Files. -- *)

let files_every = 1.

(* [None] for what is not a file, or no longer there. *)
let file folder name = match Unix.lstat (Filename.concat folder name) with
  | { Unix.st_kind = Unix.S_REG; st_mtime; st_size; _ } -> Some (name, (st_mtime, st_size))
  | { Unix.st_kind = Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } -> None
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None

let files t folder =
  let look () = List.filter_map (file folder) (Array.to_list (Sys.readdir folder)) in
  (* A folder that is not there from the start is a mistake in the route. *)
  let _ : (string * (float * int)) list = look () in
  let signal name path size =
    [ path ], (Kind.Fs_watch, [ "directory", `String folder; "event", `String name; "path", `String path ] @ size) in
  watch t ~every:files_every ~compare:String.compare look
    ~same:(fun (time, size) (time', size') -> Float.equal time time' && Int.equal size size')
    (List.map (function
         | Laws.Appeared (path, (_, size)) -> signal "created" path [ "size", `Int size ]
         | Laws.Changed (path, _, (_, size)) -> signal "modified" path [ "size", `Int size ]
         | Laws.Gone (path, _) -> signal "deleted" path []))

(* -- The network. -- *)

let presence_every = 5.
let answers_within = 2.

(* One thing that is there or not. *)
let watch_one t ~every ~same look signal =
  let about before now = Option.map (fun signal -> [ () ], signal) (signal before now) in
  watch t ~every ~compare:Unit.compare ~same (fun () -> List.map (fun seen -> (), seen) (Option.to_list (look ())))
    (List.filter_map (function
         | Laws.Appeared ((), now) -> about None (Some now)
         | Laws.Gone ((), before) -> about (Some before) None
         | Laws.Changed ((), before, now) -> about (Some before) (Some now)))

let answers t (address : Address.t) () =
  let net = Eio.Stdenv.net (Delivery.env t) in
  match Trouble.attempt (fun () ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock (Delivery.env t)) answers_within (fun () ->
          Eio.Switch.run (fun sw ->
              Address.first (Trouble.or_fail (Address.stands_for ~net address)) (fun ip ->
                  ignore (Eio.Net.connect ~sw net (`Tcp (ip, address.port))))))) with
  | Ok () -> Some ()
  | Error _ -> None

let wifi t () =
  let env = Delivery.env t in
  match Programs.text env [ "networksetup"; "-listallhardwareports" ] with
  | Some ports ->
    (match Readings.wifi_interface ports with
     | None -> failwith "this computer has no Wi-Fi"
     | Some interface ->
       (match Programs.one_of env "Wi-Fi needs ipconfig"
                [ [ "ipconfig"; "getsummary"; interface ], Readings.wifi_of_ipconfig ] with
        | Some "<redacted>" -> failwith "macOS hides the name of the Wi-Fi from this program"
        | name -> name))
  | None ->
    Programs.one_of env "Wi-Fi needs networksetup or nmcli"
      (* nmcli writes yes in the language of the user. *)
      [ [ "env"; "LC_ALL=C"; "nmcli"; "-t"; "-f"; "active,ssid"; "dev"; "wifi" ], Readings.wifi_of_nmcli ]

let presence t address =
  let signal fields = Some (Kind.Net_presence, fields) in
  let network () = watch_one t ~every:presence_every ~same:String.equal (wifi t) (fun before now ->
      signal [ "event", `String "ssid_changed"; "previous_ssid", text_or_null before; "ssid", text_or_null now ]) in
  match address with
  | None -> network ()
  | Some address ->
    Eio.Fiber.both network (fun () ->
        watch_one t ~every:presence_every ~same:Unit.equal (answers t address) (fun _ now ->
            signal [ "event", `String (if Option.is_some now then "online" else "offline");
                     "target", `String (Address.to_string address) ]))

(* -- Git. -- *)

type part = Branch | Head | Tag of string

let most_tags = 50

let git t folder ~every =
  let ask ?ends arguments =
    match Programs.text (Delivery.env t) ?ends ([ "git"; "--no-optional-locks"; "-C"; folder ] @ arguments) with
    | None -> failwith "it needs git"
    | Some said -> said in
  (* git ends with 1, and says nothing, when there is no commit or no branch. *)
  let maybe part arguments = match ask ~ends:(fun status -> status = 0 || status = 1) arguments with
    | "" -> []
    | said -> [ part, said ] in
  let look () =
    maybe Branch [ "symbolic-ref"; "--short"; "-q"; "HEAD" ]
    @ maybe Head [ "rev-parse"; "--verify"; "-q"; "HEAD" ]
    @ List.filter_map (fun tag -> if String.equal tag "" then None else Some (Tag tag, ""))
      (String.split_on_char '\n' (ask [ "tag"; "--list" ])) in
  (* A folder without a repository is a mistake in the route. *)
  let current = ref (look ()) in
  let repo = Filename.basename (Unix.realpath folder) in
  watch t ~every ~compare:Stdlib.compare ~same:String.equal (fun () -> current := look (); !current) (fun news ->
      let now part = text_or_null (List.assoc_opt part !current) in
      let signal about name fields = about, event Kind.Git_watch name (fields @ [ "repo", `String repo ]) in
      let changed part before = match part with
        | Branch ->
          [ signal [ Branch ] "branch_changed" [ "previous_branch", before; "branch", now Branch; "head", now Head ] ]
        | Head ->
          [ signal [ Head ] "commit_changed" [ "previous_head", before; "head", now Head; "branch", now Branch ] ]
        | Tag _ -> [] in
      let added = List.filter_map (function
          | Laws.Appeared (Tag tag, _) -> Some tag
          | Laws.Appeared ((Branch | Head), _) | Laws.Gone (_, _) | Laws.Changed (_, _, _) -> None) news in
      let removed = List.filter_map (function
          | Laws.Gone (Tag tag, _) -> Some tag
          | Laws.Gone ((Branch | Head), _) | Laws.Appeared (_, _) | Laws.Changed (_, _, _) -> None) news in
      let some tags = `List (List.map (fun tag -> `String tag) (List.take most_tags tags)) in
      List.concat_map (function
          | Laws.Appeared (part, _) -> changed part `Null
          | Laws.Gone (part, before) | Laws.Changed (part, before, _) -> changed part (`String before)) news
      @ match added @ removed with
      | [] -> []
      | tags ->
        [ signal (List.map (fun tag -> Tag tag) tags) "tags_changed"
            [ "added", some added; "removed", some removed; "added_count", `Int (List.length added);
              "removed_count", `Int (List.length removed); "branch", now Branch; "head", now Head ] ])

(* -- A page. -- *)

let longest_get = 10.
let agent = "masc-signal-bridge"

type page = { status : int option; ok : bool; error : string option; body : body option }
and body = { sha256 : string; bytes : int; etag : string option; kind : string option }

let digest source =
  let space = Cstruct.create 65_536 in
  let rec go hash bytes = match Eio.Flow.single_read source space with
    | length ->
      let hash = Digestif.SHA256.feed_bigstring hash (Cstruct.to_bigarray (Cstruct.sub space 0 length)) in
      go hash (bytes + length)
    | exception End_of_file -> Digestif.SHA256.(to_hex (get hash)), bytes in
  go Digestif.SHA256.empty 0

let page t url own () =
  match Trouble.attempt (fun () ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock (Delivery.env t)) longest_get (fun () ->
          Web.get (Delivery.web t) url ~headers:[ "User-Agent", agent ] ~own (fun (answer : Web.answer) ->
              let status = Some answer.status in
              if answer.status < 200 || answer.status >= 400 then
                { status; ok = false; error = Some (Printf.sprintf "HTTP %d" answer.status); body = None }
              else
                let header name = Option.map Text.of_latin1 (Http.Header.get answer.headers name) in
                let sha256, bytes = digest answer.body in
                { status; ok = true; error = None;
                  body = Some { sha256; bytes; etag = header "etag"; kind = header "content-type" } }))) with
  | Ok page -> page
  | Error why -> { status = None; ok = false; error = Some (Text.decode_replace why); body = None }

let same_page one other =
  Option.equal Int.equal one.status other.status && Bool.equal one.ok other.ok
  && Option.equal (fun one other -> String.equal one.sha256 other.sha256) one.body other.body

let http t url ~token ~every =
  let own = Option.to_list (Option.map (fun token -> "Authorization", "Bearer " ^ token) token) in
  let shown = "url", `String (Web.shown url) in
  let signal name fields = Some (event Kind.Http_poll name (shown :: fields)) in
  let trouble = Delivery.troubles t in
  let look () =
    let page = page t url own () in
    trouble page.error;
    Some page in
  watch_one t ~every ~same:same_page look (fun before now ->
      match before, now with
      | Some { body = Some before; status = before_status; ok = _; error = _ },
        Some { body = Some body; status; ok = _; error = _ } when Option.equal Int.equal before_status status ->
        signal "content_changed"
          [ "status", number_or_null status; "previous_sha256", `String before.sha256;
            "body_sha256", `String body.sha256; "body_bytes", `Int body.bytes;
            "etag", text_or_null body.etag; "content_type", text_or_null body.kind ]
      | Some before, Some now ->
        signal "status_changed"
          [ "previous_status", number_or_null before.status; "status", number_or_null now.status; "ok", `Bool now.ok;
            "error", text_or_null now.error ]
      | None, _ | _, None -> None)

(* -- Programs. -- *)

let most_pids = 50
let most_names = 20

let processes t name ~every =
  let own = Unix.getpid () in
  let running = ref 0 in
  let look () = match Programs.text (Delivery.env t) Readings.ps with
    | None -> failwith "it needs ps"
    | Some said ->
      let found = Readings.processes ~own ~name said in
      running := List.length found;
      found in
  watch t ~every ~compare:Int.compare ~same:(fun _ _ -> true) look (fun news ->
      let started, ended = List.fold_right (fun news (started, ended) -> match news with
          | Laws.Appeared (pid, name) -> (pid, name) :: started, ended
          | Laws.Gone (pid, name) -> started, (pid, name) :: ended
          | Laws.Changed (_, _, _) -> started, ended) news ([], []) in
      let signal event_name some more = match some with
        | [] -> []
        | _ :: _ ->
          let pids = List.map fst some in
          let names = List.sort_uniq String.compare (List.map snd some) in
          [ pids, event Kind.Process_watch event_name
              ([ "target", `String name; "pids", `List (List.map (fun pid -> `Int pid) (List.take most_pids pids));
                 "commands", `List (List.map (fun name -> `String name) (List.take most_names names));
                 "active_count", `Int !running ] @ more) ] in
      signal "process_started" started [] @ signal "process_exited" ended [ "all_exited", `Bool (!running = 0) ])

(* -- Power. -- *)

(* The charge must rise by this many percent before another warning. *)
let recovery = 5
let supplies = "/sys/class/power_supply"

let supply name field =
  let path = Filename.concat (Filename.concat supplies name) field in
  match In_channel.with_open_bin path In_channel.input_all with
  | text -> Some (String.trim text)
  | exception Sys_error _ -> None

let power_now t () =
  let seen =
    if Sys.file_exists supplies then Readings.power_of_sysfs (List.map supply (Array.to_list (Sys.readdir supplies)))
    else Programs.one_of (Delivery.env t) "it needs pmset or /sys/class/power_supply"
        [ [ "pmset"; "-g"; "batt" ], Readings.power_of_pmset ] in
  match seen.Readings.mains with
  | Some mains -> mains, seen
  | None -> failwith "this computer does not tell what it runs on"

let source mains = `String (if mains then "ac" else "battery")

type power_part = Mains | Low

let power t ~low ~every =
  let is_low = ref false in
  let look () =
    let mains, (seen : Readings.power) = power_now t () in
    is_low := Laws.battery_low low (low + recovery) !is_low { Laws.plugged_in = mains; charge = seen.percent };
    (Mains, (mains, seen)) :: (if !is_low then [ Low, (mains, seen) ] else []) in
  let signal about name fields (mains, (seen : Readings.power)) =
    Some ([ about ], event Kind.Power_battery name
            (fields @ [ "source", source mains; "percent", number_or_null seen.percent;
                        "charging_status", text_or_null seen.charging ])) in
  watch t ~every ~compare:Stdlib.compare ~same:(fun (mains, _) (mains', _) -> Bool.equal mains mains') look
    (List.filter_map (function
         | Laws.Changed (Mains, (before, _), now) ->
           signal Mains "power_source_changed" [ "previous_source", source before ] now
         | Laws.Appeared (Low, now) -> signal Low "battery_low" [ "threshold", `Int low ] now
         | Laws.Changed (Low, _, _) | Laws.Appeared (Mains, _) | Laws.Gone ((Mains | Low), _) -> None))
