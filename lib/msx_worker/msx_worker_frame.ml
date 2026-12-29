(* "who is at the machine": each keeper's most-recent key within a window of the
   current frame, newest first, projected from the shared ledger. The lane is one
   machine anyone may press, so this reports presence -- it does not reserve the
   slot. A turn in a turn-based game can run long, so the window is a full
   minute of machine time at the machine's frame rate. *)
let players_window_sec = 60
let players_window_frames = players_window_sec * Msx_lane.frames_per_second

module String_map = Map.Make (String)

let recent_players_of ~now entries =
  let last =
    List.fold_left
      (fun acc (e : Msx_lane.entry) ->
        String_map.add e.Msx_lane.who e.Msx_lane.at_frame acc)
      String_map.empty entries
  in
  String_map.fold
    (fun who f acc ->
      if now - f <= players_window_frames then (who, f) :: acc else acc)
    last []
  |> List.sort (fun (w1, a) (w2, b) ->
       let c = Int.compare b a in
       if c <> 0 then c else String.compare w1 w2)
;;

(* The lane owns immutable RGB snapshots and reuses their identity until a
   machine mutation. Cache only pixel encoding: clock and player metadata must
   remain live. One entry bounds retained memory across load/restore/eject.
   Stdlib mutex: neither the protected lookup nor Base64 encoding performs I/O
   or yields. *)
let encoded_pixels_mutex = Mutex.create ()
let encoded_pixels : (string * string) option ref = ref None

let frame_rgb_base64 rgb =
  Mutex.lock encoded_pixels_mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock encoded_pixels_mutex) (fun () ->
    match !encoded_pixels with
    | Some (previous, encoded) when previous == rgb -> encoded
    | None | Some _ ->
        let encoded = Base64.encode_string rgb in
        encoded_pixels := Some (rgb, encoded);
        encoded)
;;

let tick_frame_json (frame : Msx_lane.frame) entries (mark : Msx_lane.change_mark) =
  `Assoc
    (["loaded", `Bool true; "number", `Int frame.number;
      "change_count", `Int mark.count; "incarnation", `String mark.incarnation;
      "width", `Int frame.width; "height", `Int frame.height;
      "mode", `String (Msx_lane.display_mode_to_string frame.mode);
      "cartridge", (match frame.cartridge with Some s -> `String s | None -> `Null);
      "disk", (match frame.disk with Some s -> `String s | None -> `Null);
      "players", `List (List.map (fun (who, last) ->
        `Assoc ["who", `String who; "last_frame", `Int last;
                "frames_ago", `Int (frame.number - last)])
          (recent_players_of ~now:frame.number entries));
      "rgb_base64", `String (frame_rgb_base64 frame.rgb)])

(* The worker checked [arguments] against the step schema, so [frames] is an
   integer when present, read as the plain step reads it. The lane refuses a
   count outside 1..max_frames_per_call. *)
let step ~arguments =
  let tool_name = Msx_tool.name Msx_tool.Step and start_time = Tool_timing.start () in
  let frames = Tool_defaults.read Tool_args.get_int arguments Tool_defaults.Masc_msx_step.frames in
  match Msx_lane.step_frame ~frames with
  | Ok (frame, entries, mark) ->
      (* The frames were run, so declare the progress the sibling step path
         declares: without it the repeat guard reads five identical
         include_frame steps as a repeated input and defers the reply. *)
      Tool_result.make_ok ~tool_name ~start_time
        ~metadata:Msx_machine_tools.moved_the_machine
        ~data:(tick_frame_json frame entries mark) ()
  (* No machine is the same pre-effect refusal the sibling step path answers:
     requesting a frame must not turn a failed advance into a successful one. *)
  | Error error -> Msx_machine_tools.of_lane ~tool_name ~start_time (Error error)
