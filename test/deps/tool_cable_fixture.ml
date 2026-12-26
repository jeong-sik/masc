module Laws = Tool_cable_laws

let patch_id = "calls"
let cable_id = "calls-to-run"

let patch
      ?(enabled = true)
      ?takes
      ?gate
      ?(judge = "first-judge")
      ?(instructions = "Let a call run when somebody asked for it.")
      ~keeper
      ()
  =
  let declared id = Printf.sprintf "[[judges]]\nid = %S\ninstructions = %S\n" id instructions in
  let line key = Option.fold ~none:"" ~some:(Printf.sprintf "%s = %S\n" key) in
  String.concat
    ""
    [ Printf.sprintf
        "[patch]\nname = \"calls\"\nenabled = %b\noperator_authority = true\n"
        enabled
    ; declared "first-judge"
    ; declared "second-judge"
    ; Printf.sprintf
        "[[cables]]\nid = %S\nfrom = \"keeper:%s.out.tool_input\"\nto = \"keeper:%s.in.tool_run\"\n"
        cable_id
        keeper
        keeper
    ; line "when" takes
    ; line "gate" gate
    ; line "judge" (Some judge)
    ]
;;

let write ~base_path ?(file = patch_id ^ ".toml") text =
  let dir =
    Patchbay_toml.patches_dir
      ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
  in
  Fs_compat.mkdir_p dir;
  match Fs_compat.save_file_atomic (Filename.concat dir file) text with
  | Ok () -> ()
  | Error detail -> failwith detail
;;

type heard =
  { mutable judged : (string * string) list
  ; mutable tells_place : bool list
  ; mutable tells_results : bool list
  ; mutable ends : string list
  }

let lets_run = Laws.Said Laws.Run_it
let stops ~note = Laws.Said (Laws.Stop_it (Patch_walk_laws.Off_instructions, note))

let shown heard field =
  match heard.judged with
  | [] -> failwith "no judge was shown a call"
  | ((_ : string), call) :: _ -> Yojson.Safe.Util.member field (Yojson.Safe.from_string call)
;;

let end_name (ended : Masc.Keeper_gate_cable.ended) =
  match ended with
  | Laws.Runs_judged -> "ran"
  | Laws.Asks_person (_ : string) -> "asked a person"
  | Laws.Waits_already (Ok _) -> "waited already"
  | Laws.Waits_already (Error _) -> "queue unread"
  | Laws.Call_stops
      ( Laws.Stop_closed _
      | Laws.Stop_judged _
      | Laws.Stop_unjudged _
      | Laws.Stop_path_changed
      | Laws.Stop_path_unread ) -> "stopped"
;;

let with_host ?(closed = fun () -> None) judge f =
  let heard = { judged = []; tells_place = []; tells_results = []; ends = [] } in
  let remove =
    Masc.Keeper_gate_cable.install
      { closed = (fun ~base_path:_ ~keeper_name:_ (_ : Patchbay_tool_path.t) -> closed ())
      ; judge =
          (fun ~base_path:_ ~keeper_name:_ ~patch_id:_ ~judge:_ ~call_id:_ ~tells_place
               ~tells_results ~turn ~call ->
            heard.judged <- (turn, call) :: heard.judged;
            heard.tells_place <- tells_place :: heard.tells_place;
            heard.tells_results <- tells_results :: heard.tells_results;
            judge ())
      ; record =
          (fun ~base_path:_ ~keeper_name:_ (_ : Masc.Keeper_gate_cable.cable) _ ended ->
            heard.ends <- end_name ended :: heard.ends)
      }
  in
  Fun.protect ~finally:remove (fun () -> f heard)
;;
